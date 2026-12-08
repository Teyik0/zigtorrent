import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";

const payload_bytes = 2 * 1024 * 1024;
const piece_bytes = 16_384;
const piece_count = payload_bytes / piece_bytes;
const download_limit_bytes_s = 1024 * 1024;
const finished_ms_max = 15_000;
const child_ms_max = 600_000;
const script = fileURLToPath(import.meta.url);

type Context = { runtime: string; sdk: string; addon: string | undefined; shared: string };
type Outcome<T> = { data: T; error: null } | { data: null; error: { message: string } };
type AnyEngine = {
    readonly [Name in keyof Engine]: (...values: never[]) => Promise<Outcome<never>>;
};
type Status = {
    state: string;
    is_finished: boolean;
    pieces_verified: number;
    total_download_bytes: bigint;
    total_wanted_done_bytes: bigint;
};
type Storm = { accepted: number; busy: number };

function argument(name: string): string | undefined {
    return process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
}

function json(value: unknown): string {
    return JSON.stringify(value, (_, item) => (typeof item === "bigint" ? item.toString() : item));
}

function log(role: string, text: string): void {
    process.stdout.write(`[retarget-storm ${role}] ${text}\n`);
}

async function call<T>(role: string, label: string, work: Promise<Outcome<T>>): Promise<T> {
    const result = await work;
    if (result.error !== null) {
        log(role, `${label} failed: ${result.error.message}`);
        throw new Error(`${label}: ${result.error.message}`);
    }
    return result.data;
}

async function open_engine(context: Context, role: string): Promise<[AnyEngine, string]> {
    const sdk = await import(context.sdk);
    const engine = (await call(
        role,
        "create_engine",
        sdk.create_engine({
            capacity: {
                active_transfers_max: 32,
                download_peers_max: 64,
                seed_peers_max: 128,
                transfers_max: 4096,
            },
            network_autostart: false,
            ...(context.addon ? { native_path: context.addon } : {}),
        })
    )) as AnyEngine;
    await call(
        role,
        "apply_settings",
        engine.apply_settings({
            enable_dht: false,
            enable_lsd: false,
            enable_natpmp: false,
            enable_upnp: false,
            in_enc_policy: "enabled",
            out_enc_policy: "enabled",
            zt_enable_pcp: false,
        } as never)
    );
    const listening = (await call(
        role,
        "listen_tcp",
        engine.listen_tcp({ listen_address: "127.0.0.1:0" } as never)
    )) as { bound_address: string | null };
    assert(listening.bound_address, "RetargetStormListenerUnbound");
    return [engine, listening.bound_address];
}

function info_hash(torrent: Uint8Array): string {
    const text = Buffer.from(torrent).toString("latin1");
    const start = text.indexOf("4:infod") + 6;
    assert(start >= 6 && torrent.at(-1) === 0x65);
    return createHash("sha1")
        .update(torrent.subarray(start, torrent.length - 1))
        .digest("hex");
}

async function seed(context: Context): Promise<void> {
    const [engine, address] = await open_engine(context, "seed");
    const source = join(context.shared, "source.bin");
    await writeFile(source, randomBytes(payload_bytes));
    const torrent = (await call(
        "seed",
        "create_torrent",
        engine.create_torrent({ path: source, piece_length_bytes: piece_bytes } as never)
    )) as Uint8Array;
    await call(
        "seed",
        "start_seed",
        engine.start_seed({ announce_trackers: false, source_path: source, torrent } as never)
    );
    await writeFile(join(context.shared, "torrent.bin"), torrent);
    await writeFile(join(context.shared, "peer"), address);
    await writeFile(join(context.shared, "seed-ready"), "1");
    await new Promise<void>((done) => {
        process.stdin.once("end", done);
        process.stdin.resume();
    });
    await engine.close();
}

async function start_download(engine: AnyEngine, context: Context, index: number) {
    const torrent = new Uint8Array(await readFile(join(context.shared, "torrent.bin")));
    const handle = (await call(
        "leech",
        "start",
        engine.start({
            defer_storage: true,
            dynamic_selection: true,
            keep_discovering: true,
            magnet: `magnet:?xt=urn:btih:${info_hash(torrent)}`,
            output_path: join(context.shared, `output${index}.bin`),
            resume_existing: true,
            seed_after_download: {},
            sequential_download: true,
            swarm: { peers_max: 40 },
            timeout_ms: 0xff_ff_ff_ff,
            torrent,
        } as never)
    )) as number;
    const limits = { download_limit_bytes_s, upload_limit_bytes_s: -1 };
    await call(
        "leech",
        "set_rate_limits",
        engine.set_rate_limits(limits as never, handle as never)
    );
    await call(
        "leech",
        "set_auto_managed",
        engine.set_auto_managed(handle as never, true as never)
    );
    await call("leech", "admit_storage", engine.admit_storage(handle as never));
    const peer = await readFile(join(context.shared, "peer"), "utf8");
    await call("leech", "connect_peer", engine.connect_peer(handle as never, peer as never));
    return handle;
}

async function storm(engine: AnyEngine, handle: number, running: () => boolean): Promise<Storm> {
    const counts: Storm = { accepted: 0, busy: 0 };
    for (let turn = 0; running(); turn += 1, await delay(1)) {
        const priorities = [turn % 2 === 0 ? 4 : 7];
        const applied = await engine.set_file_priorities(
            handle as never,
            priorities as never,
            { first_last: false } as never
        );
        const code = (applied.error as { code?: string } | null)?.code;
        if (applied.error === null) {
            counts.accepted += 1;
        } else if (code === "FilePolicyBusy") {
            counts.busy += 1;
        } else {
            await call("leech", "set_file_priorities", Promise.resolve(applied));
        }
    }
    return counts;
}

async function wait_finished(engine: AnyEngine, handle: number): Promise<Status> {
    const started = performance.now();
    for (; ; await delay(20)) {
        const status = (await call(
            "leech",
            "torrent_status",
            engine.torrent_status(handle as never)
        )) as Status;
        if (status.is_finished || performance.now() - started > finished_ms_max) {
            return status;
        }
    }
}

async function round(engine: AnyEngine, context: Context, index: number): Promise<boolean> {
    const handle = await start_download(engine, context, index);
    try {
        let finished = false;
        const counts = storm(engine, handle, () => !finished);
        const status = await wait_finished(engine, handle);
        finished = true;
        const { accepted, busy } = await counts;
        const complete = status.is_finished && status.pieces_verified === piece_count;
        const applied = accepted > busy;
        const detail = json({ accepted, busy, status });
        log("leech", `round ${index}: ${complete && applied ? "passed" : "FAILED"} ${detail}`);
        if (!complete) {
            const peers = await engine.peer_info(handle as never);
            log("leech", `peers ${json(peers.data)}`);
        }
        return complete && applied;
    } finally {
        await call("leech", "remove", engine.remove(handle as never));
    }
}

async function main(context: Context, rounds: number): Promise<number> {
    const seeder = spawn(
        process.execPath,
        [
            script,
            context.runtime,
            `--sdk=${context.sdk}`,
            "--role=seed",
            `--shared=${context.shared}`,
        ].concat(context.addon ? [`--addon=${context.addon}`] : []),
        { stdio: ["pipe", "inherit", "inherit"] }
    );
    const killer = setTimeout(() => seeder.kill("SIGKILL"), child_ms_max);
    try {
        for (const finish = performance.now() + 30_000; ; await delay(50)) {
            assert(performance.now() < finish, "RetargetStormSeedDeadline");
            const ready = await readFile(join(context.shared, "seed-ready")).then(
                () => true,
                () => false
            );
            if (ready) {
                break;
            }
            assert(seeder.exitCode === null, `RetargetStormSeedExited_${seeder.exitCode}`);
        }
        const [engine] = await open_engine(context, "leech");
        let passed = 0;
        for (let index = 1; index <= rounds; index += 1) {
            passed += (await round(engine, context, index)) ? 1 : 0;
        }
        await engine.close();
        return passed;
    } finally {
        seeder.stdin?.end("stop\n");
        await new Promise((done) => seeder.once("exit", done));
        clearTimeout(killer);
    }
}

const runtime = process.argv[2] ?? "";
assert(runtime === "bun" || runtime === "node");
const addon = argument("addon");
const base = {
    addon: addon === undefined ? undefined : resolve(addon),
    runtime,
    sdk: argument("sdk") ?? (runtime === "bun" ? "../src/index.ts" : "../dist/index.js"),
};
if (argument("role") === "seed") {
    await seed({ ...base, shared: argument("shared") ?? "" });
} else {
    const rounds = Number(argument("rounds") ?? "5");
    assert(Number.isInteger(rounds) && rounds > 0 && rounds <= 100, "RetargetStormRounds");
    const shared = await mkdtemp(join(tmpdir(), "zt-retarget-storm-"));
    let passed = 0;
    try {
        passed = await main({ ...base, shared }, rounds);
    } finally {
        await rm(shared, { force: true, recursive: true });
    }
    process.stdout.write(`SDK retarget storm ${runtime}: ${passed}/${rounds} passed\n`);
    process.exit(passed === rounds ? 0 : 1);
}
