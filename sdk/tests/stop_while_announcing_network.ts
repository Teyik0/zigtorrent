import assert from "node:assert/strict";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, SdkError, TorrentVersion } from "../src/index.ts";
import { type Answer, type Kind, LogTracker, magnet_topics } from "./tracker_log_fixture.ts";
import { unwrap } from "./unwrap.ts";

const runtime = process.argv[2] ?? "bun";
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const module: typeof import("../src/index.ts") = await import(
    runtime === "node" ? "../dist/index.js" : "../src/index.ts"
);
const stop_ms_max = 5000;
const other_ms_max = 2500;
const endless_ms = 4_294_967_295;

type Stop = "pause" | "remove" | "close";
type Plan = Readonly<{
    kind: Kind;
    link?: string;
    shared_port: boolean;
    stop: Stop;
    trackers: readonly LogTracker[];
    version: TorrentVersion;
    wait_ms: number;
}>;
type Reply = Promise<{ error: SdkError | null }>;

async function answered(name: string, reply: Reply, limit_ms: number): Promise<number> {
    const start_ms = performance.now();
    const result = await Promise.race([reply, delay(limit_ms, null, { ref: false })]);
    assert(result !== null, `${name} did not answer in ${limit_ms} ms`);
    assert.equal(result.error, null, name);
    return Math.round(performance.now() - start_ms);
}

async function start(engine: Engine, root: string, name: string, plan: Plan): Promise<number> {
    const path = join(root, name);
    await mkdir(path);
    await writeFile(join(path, "a"), Buffer.alloc(40_000, name));
    await writeFile(join(path, "b"), Buffer.alloc(20_000, `${name}b`));
    const { version } = plan;
    const torrent = unwrap(
        await engine.create_torrent({
            path,
            piece_length_bytes: 16_384,
            trackers: plan.trackers.map(({ url }) => url),
            version,
        })
    );
    const handle = unwrap(
        await engine.start({
            defer_storage: true,
            dynamic_selection: true,
            keep_discovering: true,
            magnet: `magnet:?${magnet_topics(torrent, version)}${plan.link ?? ""}`,
            output_path: join(root, `${name}-output`),
            seed_after_download: {},
            timeout_ms: endless_ms,
            ...(plan.link === undefined ? { resume_existing: true, torrent } : {}),
        })
    );
    if (plan.link === undefined) {
        unwrap(await engine.admit_storage(handle));
    }
    return handle;
}

async function stop_case(name: string, plan: Plan): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), "zt-stop-"));
    const engine = unwrap(
        await module.create_engine({ native_path: addon, network_autostart: false })
    );
    try {
        if (plan.shared_port) {
            unwrap(await engine.listen_tcp({ listen_address: "127.0.0.1:0" }));
        }
        const handle = await start(engine, root, "one", plan);
        const other = await start(engine, root, "two", plan);
        await delay(plan.wait_ms);
        assert.equal(unwrap(await engine.snapshot(handle)).state, "running", name);
        if (plan.stop === "close") {
            await answered(`${name} close`, engine.close(), stop_ms_max);
            return;
        }
        const stopping = answered(name, engine[plan.stop](handle), stop_ms_max);
        const others = [
            answered(`${name} snapshot`, engine.snapshot(other), other_ms_max),
            answered(`${name} session_stats`, engine.session_stats(), other_ms_max),
        ];
        const times = [await stopping, ...(await Promise.all(others))];
        if (process.env.TIMES) {
            console.log(name, ...times);
        }
        if (plan.stop === "pause") {
            assert.equal(unwrap(await engine.snapshot(handle)).state, "paused", name);
        }
        await answered(`${name} close`, engine.close(), stop_ms_max);
    } finally {
        await rm(root, { force: true, recursive: true });
    }
}

const silent: Answer = { silent: true };
const late: Answer = { delay_ms: 1000 };

const only = process.argv.find((arg) => arg.startsWith("--only="))?.slice(7);

async function attempt(name: string, answers: readonly Answer[], plan: Omit<Plan, "trackers">) {
    if (only !== undefined && only !== name) {
        return;
    }
    const trackers = answers.map((answer) => new LogTracker(plan.kind, answer));
    for (const tracker of trackers) {
        await tracker.listen();
    }
    await stop_case(name, { ...plan, trackers });
    for (const tracker of trackers) {
        await tracker.close();
    }
}

for (const version of ["v1", "v2", "hybrid"] as const) {
    for (const kind of ["udp", "http"] as const) {
        for (const shared_port of [false, true]) {
            const base = { kind, shared_port, version };
            const name = `${version} ${kind} ${shared_port ? "shared port" : "own port"}`;
            for (const stop of ["pause", "remove", "close"] as const) {
                await attempt(`${name} silent trackers ${stop}`, [silent, silent], {
                    ...base,
                    stop,
                    wait_ms: 400,
                });
            }
            await attempt(`${name} late tracker pause`, [late], {
                ...base,
                stop: "pause",
                wait_ms: 200,
            });
        }
    }
}
console.log(`SDK stop while announcing ${runtime}: pause, remove and close passed`);
