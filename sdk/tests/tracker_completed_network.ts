import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TorrentVersion, TransferSnapshot } from "../src/index.ts";
import { plaintext } from "./plaintext_engine.ts";
import { type Event, type Kind, LogTracker, magnet_topics } from "./tracker_log_fixture.ts";
import { unwrap } from "./unwrap.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
function argument(name: string): string | undefined {
    return process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
}

const module: typeof import("../src/index.ts") = await import(
    runtime === "node" ? "../dist/index.js" : "../src/index.ts"
);
const deadline_ms = 20_000;
const quiet_ms = 400;
const slow_ms = 900;
const known_peer_ms_max = 2500;
const stop_ms_max = 4000;
const files = [Buffer.alloc(150_000, "first"), Buffer.alloc(90_000, "second")] as const;

type Fixture = Readonly<{
    client: Engine;
    root: string;
    source: string;
    torrent: Uint8Array;
    topics: string;
    trackers: readonly LogTracker[];
}>;
type Plan = Readonly<{
    kind: Kind;
    version: TorrentVersion;
    private_torrent?: boolean;
    trackers: readonly LogTracker[];
}>;

async function engine(): Promise<Engine> {
    return await plaintext(unwrap(await module.create_engine({ native_path: addon })));
}

async function until(
    client: Engine,
    handle: number,
    accepts: (value: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const finish_ms = Date.now() + deadline_ms;
    for (;;) {
        const value = unwrap(await client.snapshot(handle));
        assert.notEqual(value.state, "failed", value.error?.code ?? "no code");
        if (accepts(value)) {
            return value;
        }
        assert(
            Date.now() < finish_ms,
            `${value.phase} ${value.verified_bytes}/${value.total_bytes}`
        );
        await delay(5);
    }
}

function seeding(value: TransferSnapshot): boolean {
    const whole = value.total_bytes !== 0n && value.verified_bytes === value.total_bytes;
    return value.listening && whole && (value.phase === "seeding" || value.state === "complete");
}

async function logged(trackers: readonly LogTracker[], accepts: (value: LogTracker) => boolean) {
    const finish_ms = Date.now() + deadline_ms;
    while (!trackers.every(accepts)) {
        assert(Date.now() < finish_ms, logs(trackers));
        await delay(5);
    }
}

function logs(trackers: readonly LogTracker[]): string {
    return JSON.stringify(
        trackers.map((tracker) =>
            tracker.log.map(
                ({ at_ms, event, hash }) => `${Math.round(at_ms)} ${hash.slice(0, 4)} ${event}`
            )
        )
    );
}

async function seed_process(root: string, plan: Plan) {
    const child = spawn(
        process.execPath,
        [
            fileURLToPath(import.meta.url),
            runtime,
            `--addon=${addon}`,
            `--seed=${root}`,
            `--version=${plan.version}`,
            `--private=${plan.private_torrent ?? false}`,
            `--trackers=${plan.trackers.map((tracker) => tracker.url).join(",")}`,
        ],
        { stdio: ["pipe", "pipe", "inherit"] }
    );
    const ended = new Promise<never>((_done, fail) => {
        child.once("exit", (code, signal) => fail(new Error(`seed left: ${code} ${signal}`)));
        child.once("error", fail);
    });
    ended.catch(() => undefined);
    const ready = new Promise<string>((done) => {
        child.stdout.once("data", (bytes: Buffer) => done(bytes.toString().trim()));
    });
    return { address: await Promise.race([ready, ended]), child, ended };
}

async function seed(root: string): Promise<void> {
    const source = await engine();
    const path = join(root, "content");
    const listed = argument("trackers");
    const torrent = unwrap(
        await source.create_torrent({
            path,
            piece_length_bytes: 16_384,
            private_torrent: argument("private") === "true",
            version: argument("version") as TorrentVersion,
            ...(listed ? { trackers: listed.split(",") } : {}),
        })
    );
    await writeFile(join(root, "torrent"), torrent);
    const handle = unwrap(
        await source.start_seed({ announce_trackers: false, source_path: path, torrent })
    );
    console.log((await until(source, handle, seeding)).bound_address);
    await new Promise((done) => process.stdin.resume().once("end", done));
    unwrap(await source.close());
}

async function with_fixture(plan: Plan, run: (fixture: Fixture) => Promise<void>): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), "zt-completed-"));
    const client = await engine();
    try {
        for (const tracker of plan.trackers) {
            await tracker.listen();
        }
        await mkdir(join(root, "content"));
        await writeFile(join(root, "content", "a"), files[0]);
        await writeFile(join(root, "content", "b"), files[1]);
        const source = await seed_process(root, plan);
        try {
            const torrent = await readFile(join(root, "torrent"));
            await run({
                client,
                root,
                source: source.address,
                topics: magnet_topics(torrent, plan.version),
                torrent,
                trackers: plan.trackers,
            });
            assert.deepEqual(
                plan.trackers.flatMap((tracker) => tracker.failures),
                []
            );
        } finally {
            source.child.stdin.end();
            await source.ended.catch(() => undefined);
        }
    } finally {
        await client.close();
        for (const tracker of plan.trackers) {
            await tracker.close();
        }
        await rm(root, { force: true, recursive: true });
    }
}

async function download(
    fixture: Fixture,
    options: Partial<Parameters<Engine["start"]>[0]> = {},
    known = true
): Promise<number> {
    const list = fixture.trackers.map(({ url }) => `&tr=${encodeURIComponent(url)}`).join("");
    const peer = known ? `&x.pe=${fixture.source}` : "";
    return unwrap(
        await fixture.client.start({
            dynamic_selection: true,
            keep_discovering: true,
            magnet: `magnet:?${fixture.topics}${list}${peer}`,
            output_path: join(fixture.root, "output"),
            seed_after_download: { listen_address: "127.0.0.1:0" },
            timeout_ms: 60_000,
            torrent: fixture.torrent,
            ...options,
        })
    );
}

function told(trackers: readonly LogTracker[], event: Event): string[] {
    return trackers.flatMap((tracker, index) =>
        tracker
            .hashes()
            .filter((hash) => tracker.events(hash).includes(event))
            .map((hash) => `${index}:${hash}`)
    );
}

function ordered(trackers: readonly LogTracker[], completed: readonly string[]): void {
    assert.deepEqual(told(trackers, "completed"), completed, logs(trackers));
    for (const tracker of trackers) {
        for (const hash of tracker.hashes()) {
            const events = tracker.events(hash);
            const count = events.filter((event) => event === "completed").length;
            assert(count <= 1, logs(trackers));
            const before = events.slice(0, count === 0 ? 0 : events.indexOf("completed"));
            assert.equal(before.includes("started"), count === 1, logs(trackers));
            assert(!before.includes("stopped"), logs(trackers));
        }
    }
}

async function all_completed(
    trackers: readonly LogTracker[],
    version: TorrentVersion
): Promise<string[]> {
    const swarms = version === "hybrid" ? 2 : 1;
    await logged(trackers, (tracker) =>
        tracker.hashes().every((hash) => tracker.events(hash).includes("completed"))
    );
    const completed = told(trackers, "completed");
    const hashes = new Set(completed.map((entry) => entry.slice(2)));
    assert.equal(hashes.size, swarms, logs(trackers));
    return completed;
}

async function completes_once(
    version: TorrentVersion,
    kind: Kind,
    dynamic_selection: boolean
): Promise<void> {
    const trackers = [new LogTracker(kind, { delay_ms: slow_ms }), new LogTracker(kind)];
    await with_fixture({ kind, trackers, version }, async (fixture) => {
        const { client } = fixture;
        const handle = await download(fixture, { dynamic_selection });
        await until(client, handle, seeding);
        await delay(slow_ms * 2);
        const completed = await all_completed(trackers, version);
        ordered(trackers, completed);
        const sent = trackers.map((tracker) => tracker.log.length);
        await delay(quiet_ms);
        assert.deepEqual(
            trackers.map((tracker) => tracker.log.length),
            sent
        );
        unwrap(await client.pause(handle));
        await logged(trackers, (tracker) => tracker.log.at(-1)?.event === "stopped");
        unwrap(await client.resume(handle));
        await until(client, handle, seeding);
        await delay(quiet_ms);
        unwrap(await client.remove(handle));
        const again = await download(fixture, { dynamic_selection, resume_existing: true });
        await until(client, again, seeding);
        await delay(quiet_ms);
        unwrap(await client.remove(again));
        const imported = unwrap(
            await client.start_seed({
                source_path: join(fixture.root, "output"),
                torrent: fixture.torrent,
            })
        );
        await until(client, imported, seeding);
        unwrap(await client.pause(imported));
        unwrap(await client.force_recheck(imported));
        await until(client, imported, (value) => value.state === "paused");
        unwrap(await client.resume(imported));
        await until(client, imported, seeding);
        await delay(quiet_ms);
        unwrap(await client.remove(imported));
        ordered(trackers, completed);
    });
}

async function stopped_at_the_end(version: TorrentVersion, kind: Kind): Promise<void> {
    const trackers = [new LogTracker(kind, { delay_ms: 50 })];
    await with_fixture({ kind, trackers, version }, async (fixture) => {
        const { client } = fixture;
        const handle = await download(fixture);
        await until(client, handle, seeding);
        const start_ms = performance.now();
        unwrap(await client.pause(handle));
        assert(performance.now() - start_ms < stop_ms_max);
        await logged(trackers, (tracker) => tracker.log.at(-1)?.event === "stopped");
        ordered(trackers, told(trackers, "started"));
    });
}

async function selected_files(version: TorrentVersion, kind: Kind): Promise<void> {
    const trackers = [new LogTracker(kind)];
    await with_fixture({ kind, trackers, version }, async (fixture) => {
        const handle = await download(fixture, { file_priorities: [4, 0] });
        await until(fixture.client, handle, (value) => value.verified_bytes >= files[0].length);
        await delay(quiet_ms);
        unwrap(await fixture.client.pause(handle));
        await logged(trackers, (tracker) => tracker.log.at(-1)?.event === "stopped");
        assert.equal(trackers[0]?.count("completed"), 0, logs(trackers));
    });
}

async function silent_trackers(version: TorrentVersion, kind: Kind, how: "x.pe" | "connect") {
    const silent = Array.from({ length: 3 }, () => new LogTracker(kind, { silent: true }));
    await with_fixture({ kind, trackers: silent, version }, async (fixture) => {
        const { client } = fixture;
        const start_ms = performance.now();
        const handle = await download(fixture, { torrent: undefined }, how === "x.pe");
        if (how === "connect") {
            unwrap(await client.connect_peer(handle, fixture.source));
        }
        await until(client, handle, seeding);
        const elapsed_ms = performance.now() - start_ms;
        assert(elapsed_ms < known_peer_ms_max, `${version} ${kind} ${how} ${elapsed_ms}`);
        assert.deepEqual(await readFile(join(fixture.root, "output", "b")), files[1]);
        const stop_start_ms = performance.now();
        unwrap(await client.pause(handle));
        assert(performance.now() - stop_start_ms < stop_ms_max);
    });
}

async function added_by_hand(version: TorrentVersion, kind: Kind): Promise<void> {
    const added = new LogTracker(kind);
    await added.listen();
    try {
        await with_fixture(
            { kind, trackers: [new LogTracker(kind, { refuse: true })], version },
            async (fixture) => {
                const { client } = fixture;
                const handle = await download(fixture, { dynamic_selection: false }, false);
                unwrap(await client.add_tracker(handle, added.url));
                await logged([added], ({ log }) => log.length !== 0);
                await delay(quiet_ms);
                unwrap(await client.connect_peer(handle, fixture.source));
                await until(client, handle, seeding);
                await delay(quiet_ms * 2);
                unwrap(await client.pause(handle));
                await logged([added], ({ log }) => log.at(-1)?.event === "stopped");
                ordered([added], told([added], "started"));
            }
        );
    } finally {
        await added.close();
    }
}

async function refused_private(version: TorrentVersion, kind: Kind): Promise<void> {
    const tracker = new LogTracker(kind, { delay_ms: quiet_ms, refuse: true });
    const plan = { kind, private_torrent: true, trackers: [tracker], version };
    await with_fixture(plan, async (fixture) => {
        const { client } = fixture;
        const handle = await download(fixture, { dynamic_selection: false }, false);
        await logged([tracker], ({ log }) => log.length !== 0);
        unwrap(await client.connect_peer(handle, fixture.source));
        await until(client, handle, seeding);
        await delay(quiet_ms * 3);
        const [status] = unwrap(await client.trackers(handle));
        assert.equal(status?.last_error, "TrackerFailure");
        assert.equal(status.message, "refused");
        unwrap(await client.pause(handle));
        await delay(quiet_ms * 3);
        assert.equal(tracker.count("completed"), 0, logs([tracker]));
    });
}

async function private_order(version: TorrentVersion, kind: Kind): Promise<void> {
    const trackers = [
        new LogTracker(kind, { delay_ms: slow_ms, refuse: true }),
        new LogTracker(kind),
        new LogTracker(kind),
    ];
    const plan = { kind, private_torrent: true, trackers, version };
    await with_fixture(plan, async (fixture) => {
        const handle = await download(fixture, {}, false);
        const [refuses, answers, spare] = trackers;
        assert(refuses && answers && spare);
        await logged([refuses, answers], (tracker) => tracker.log.length !== 0);
        const [first] = refuses.log;
        const [second] = answers.log;
        assert(first && second);
        assert(second.at_ms - first.at_ms >= slow_ms - 50, logs(trackers));
        await delay(quiet_ms);
        assert(
            spare.log.every((entry) => entry.at_ms >= second.at_ms),
            logs(trackers)
        );
        assert.equal(unwrap(await fixture.client.snapshot(handle)).received_bytes, 0n);
    });
}

async function main(): Promise<void> {
    const only = argument("only")?.split(",");
    for (const version of ["v1", "v2", "hybrid"] as const) {
        for (const kind of ["udp", "http"] as const) {
            const runs: Record<string, () => Promise<void>> = {
                added: () => added_by_hand(version, kind),
                connect: () => silent_trackers(version, kind, "connect"),
                end: () => stopped_at_the_end(version, kind),
                fixed: () => completes_once(version, kind, false),
                known: () => silent_trackers(version, kind, "x.pe"),
                once: () => completes_once(version, kind, true),
                private: () => private_order(version, kind),
                refused: () => refused_private(version, kind),
                selected: () => selected_files(version, kind),
            };
            for (const [name, run] of Object.entries(runs)) {
                if (only && !only.includes(name)) {
                    continue;
                }
                await run().catch((cause: unknown) => {
                    throw new Error(`${version}:${kind}:${name}`, { cause });
                });
            }
        }
    }
    console.log(`SDK tracker events ${runtime}: completed once, known peers, private order passed`);
}

const seed_root = argument("seed");
await (seed_root === undefined ? main() : seed(seed_root));
