import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";

const payload_bytes = 512 * 1024;
const transfer_ms_max = 30_000;
const child_ms_max = 120_000;
const alert_mask_all = 0x01_ff_ef_7f;
const script = fileURLToPath(import.meta.url);
const quiet_alerts: ReadonlySet<string> = new Set([
    "block_downloading",
    "block_finished",
    "piece_finished",
]);
type Context = { runtime: string; sdk: string; addon: string | undefined; shared: string };
type Outcome<T> = { data: T; error: null } | { data: null; error: { message: string } };
type AnyEngine = {
    readonly [Name in keyof Engine]: (...values: never[]) => Promise<Outcome<never>>;
};

function argument(name: string): string | undefined {
    return process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
}

function json(value: unknown): string {
    return JSON.stringify(value, (_, item) => (typeof item === "bigint" ? item.toString() : item));
}

function log(role: string, text: string): void {
    process.stdout.write(`[utp-pair ${role}] ${text}\n`);
}

async function call<T>(role: string, label: string, work: Promise<Outcome<T>>): Promise<T> {
    const result = await work;
    if (result.error !== null) {
        log(role, `${label} failed: ${result.error.message}`);
        throw new Error(`${label}: ${result.error.message}`);
    }
    return result.data;
}

async function open_engine(context: Context, role: string): Promise<AnyEngine> {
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
            alert_mask: alert_mask_all,
            enable_dht: false,
            enable_incoming_tcp: false,
            enable_incoming_utp: true,
            enable_lsd: false,
            enable_natpmp: false,
            enable_outgoing_tcp: false,
            enable_outgoing_utp: true,
            enable_upnp: false,
            in_enc_policy: "enabled",
            out_enc_policy: "enabled",
            proxy_type: "none",
            zt_enable_pcp: false,
        } as never)
    );
    return engine;
}

async function listen(engine: AnyEngine, role: string): Promise<string> {
    const listening = (await call(
        role,
        "listen_tcp",
        engine.listen_tcp({ listen_address: "127.0.0.1:0" } as never)
    )) as { bound_address: string | null };
    assert(listening.bound_address, "UtpPairListenerUnbound");
    log(role, `session listener ${listening.bound_address}`);
    return listening.bound_address;
}

async function drain_alerts(engine: AnyEngine, role: string): Promise<void> {
    const batch = (await call(role, "pop_alerts", engine.pop_alerts())) as {
        alerts: readonly Record<string, unknown>[];
    };
    for (const alert of batch.alerts) {
        if (quiet_alerts.has(String(alert.type))) {
            continue;
        }
        const { categories: _, timestamp_ms: __, ...shown } = alert;
        log(role, `alert ${json(shown)}`);
    }
}

function info_hash(torrent: Uint8Array): string {
    const text = Buffer.from(torrent).toString("latin1");
    const start = text.indexOf("4:infod") + 6;
    assert(start >= 6 && torrent.at(-1) === 0x65);
    return createHash("sha1")
        .update(torrent.subarray(start, torrent.length - 1))
        .digest("hex");
}

async function start_seed(engine: AnyEngine, context: Context): Promise<void> {
    const source = join(context.shared, "source.bin");
    await writeFile(source, randomBytes(payload_bytes));
    const torrent = (await call(
        "seed",
        "create_torrent",
        engine.create_torrent({ path: source, piece_length_bytes: 16_384 } as never)
    )) as Uint8Array;
    const handle = (await call(
        "seed",
        "start_seed",
        engine.start_seed({ announce_trackers: false, source_path: source, torrent } as never)
    )) as number;
    for (const finish = performance.now() + 10_000; ; await delay(50)) {
        assert(performance.now() < finish, "UtpPairSeedNotRunning");
        const snapshot = (await call("seed", "snapshot", engine.snapshot(handle as never))) as {
            state: string;
        };
        if (snapshot.state === "running") {
            break;
        }
    }
    await writeFile(join(context.shared, "torrent.bin"), torrent);
}

async function seed(context: Context): Promise<void> {
    const engine = await open_engine(context, "seed");
    const session = await listen(engine, "seed");
    await writeFile(join(context.shared, "peer"), session);
    await start_seed(engine, context);
    await writeFile(join(context.shared, "seed-ready"), "1");
    const stopped = new Promise<void>((done) => {
        process.stdin.once("end", done);
        process.stdin.resume();
    });
    let running = true;
    stopped.then(() => {
        running = false;
    });
    while (running) {
        await drain_alerts(engine, "seed");
        await Promise.race([delay(250), stopped]);
    }
    await drain_alerts(engine, "seed");
    await engine.close();
}

async function download(engine: AnyEngine, context: Context): Promise<boolean> {
    const torrent = new Uint8Array(await readFile(join(context.shared, "torrent.bin")));
    const peer = await readFile(join(context.shared, "peer"), "utf8");
    const handle = (await call(
        "leech",
        "start",
        engine.start({
            dynamic_selection: true,
            keep_discovering: true,
            magnet: `magnet:?xt=urn:btih:${info_hash(torrent)}`,
            output_path: join(context.shared, "output.bin"),
            resume_existing: true,
            seed_after_download: {},
            swarm: { peers_max: 40 },
            timeout_ms: 0xff_ff_ff_ff,
            torrent,
            transport: "utp",
        } as never)
    )) as number;
    const injected = await engine.connect_peer(handle as never, peer as never);
    log("leech", `connect_peer ${peer}: ${injected.error?.message ?? "accepted"}`);
    for (const finish = performance.now() + transfer_ms_max; performance.now() < finish; ) {
        await drain_alerts(engine, "leech");
        const status = (await call(
            "leech",
            "torrent_status",
            engine.torrent_status(handle as never)
        )) as { state: string; pieces_verified: number };
        if (status.state === "seeding" || status.state === "finished") {
            log("leech", `PASS (${status.state})`);
            return true;
        }
        await delay(500);
    }
    const peers = await engine.peer_info(handle as never);
    const status = await engine.torrent_status(handle as never);
    log("leech", `FAIL peers=${json(peers)} status=${json(status)}`);
    return false;
}

async function main(context: Context): Promise<boolean> {
    const seeder = spawn(process.execPath, [script, ...child_arguments(context, "seed")], {
        stdio: ["pipe", "inherit", "inherit"],
    });
    const killer = setTimeout(() => seeder.kill("SIGKILL"), child_ms_max);
    try {
        for (const finish = performance.now() + 30_000; ; await delay(50)) {
            assert(performance.now() < finish, "UtpPairSeedDeadline");
            const ready = await readFile(join(context.shared, "seed-ready")).then(
                () => true,
                () => false
            );
            if (ready) {
                break;
            }
            assert(seeder.exitCode === null, `UtpPairSeedExited_${seeder.exitCode}`);
        }
        const engine = await open_engine(context, "leech");
        await listen(engine, "leech");
        const passed = await download(engine, context);
        await drain_alerts(engine, "leech");
        await engine.close();
        return passed;
    } finally {
        seeder.stdin?.end("stop\n");
        await new Promise((done) => seeder.once("exit", done));
        clearTimeout(killer);
    }
}

function child_arguments(context: Context, role: string): string[] {
    return [
        context.runtime,
        `--sdk=${context.sdk}`,
        ...(context.addon ? [`--addon=${context.addon}`] : []),
        `--role=${role}`,
        `--shared=${context.shared}`,
    ];
}

const runtime = process.argv[2] ?? "";
assert(runtime === "bun" || runtime === "node");
const addon = argument("addon");
const context: Context = {
    addon: addon === undefined ? undefined : resolve(addon),
    runtime,
    sdk: argument("sdk") ?? (runtime === "bun" ? "../src/index.ts" : "../dist/index.js"),
    shared: argument("shared") ?? (await mkdtemp(join(tmpdir(), "zt-utp-pair-"))),
};
if (argument("role") === "seed") {
    await seed(context);
} else {
    let passed = false;
    try {
        passed = await main(context);
    } finally {
        await rm(context.shared, { force: true, recursive: true });
    }
    process.stdout.write(`SDK uTP pair ${runtime}: ${passed ? "passed" : "FAILED"}\n`);
    process.exit(passed ? 0 : 1);
}
