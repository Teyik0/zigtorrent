import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { RtcWsTracker } from "./rtc_ws_tracker_fixture.ts";

const payload_bytes = 512 * 1024;
const transfer_ms_max = 30_000;
const child_ms_max = 120_000;
const alert_mask_all = 0x01_ff_ef_7f;
const script = fileURLToPath(import.meta.url);
const quiet_alerts: ReadonlySet<string> = new Set([
    "block_downloading",
    "block_finished",
    "piece_finished",
    "stats",
]);

type Context = {
    runtime: string;
    sdk: string;
    addon: string | undefined;
    shared: string;
    tracker: string;
};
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
    process.stdout.write(`[rtc-pair ${role}] ${text}\n`);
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
            enable_incoming_utp: false,
            enable_lsd: false,
            enable_natpmp: false,
            enable_outgoing_utp: false,
            enable_upnp: false,
            zt_enable_pcp: false,
        } as never)
    );
    const listening = (await call(
        role,
        "listen_tcp",
        engine.listen_tcp({ listen_address: "0.0.0.0:0" } as never)
    )) as { bound_address: string | null };
    log(role, `session listener ${listening.bound_address}`);
    const rtc = await call(
        role,
        "set_rtc_trackers",
        engine.set_rtc_trackers({ trackers: [context.tracker] } as never)
    );
    log(role, `rtc ${json(rtc)}`);
    return engine;
}

async function report(engine: AnyEngine, role: string): Promise<void> {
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

async function rtc_status(engine: AnyEngine, role: string): Promise<string> {
    const snapshot = await call(role, "rtc_snapshot", engine.rtc_snapshot());
    return json(snapshot);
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
    const engine = await open_engine(context, "seed");
    const source = join(context.shared, "source.bin");
    await writeFile(source, randomBytes(payload_bytes));
    const torrent = (await call(
        "seed",
        "create_torrent",
        engine.create_torrent({ path: source, piece_length_bytes: 16_384 } as never)
    )) as Uint8Array;
    await call(
        "seed",
        "start_seed",
        engine.start_seed({ announce_trackers: false, source_path: source, torrent } as never)
    );
    await writeFile(join(context.shared, "torrent.bin"), torrent);
    await writeFile(join(context.shared, "seed-ready"), "1");
    const stopped = new Promise<void>((done) => {
        process.stdin.once("end", done);
        process.stdin.resume();
    });
    let running = true;
    stopped.then(() => {
        running = false;
    });
    let ticks = 0;
    while (running) {
        await report(engine, "seed");
        ticks += 1;
        if (ticks % 4 === 0) {
            log("seed", `rtc ${await rtc_status(engine, "seed")}`);
        }
        await Promise.race([delay(250), stopped]);
    }
    await report(engine, "seed");
    log("seed", `rtc final ${await rtc_status(engine, "seed")}`);
    await engine.close();
}

async function download(engine: AnyEngine, context: Context): Promise<boolean> {
    const torrent = new Uint8Array(await readFile(join(context.shared, "torrent.bin")));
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
            transport: "tcp",
        } as never)
    )) as number;
    for (const finish = performance.now() + transfer_ms_max; performance.now() < finish; ) {
        await report(engine, "leech");
        const status = (await call(
            "leech",
            "torrent_status",
            engine.torrent_status(handle as never)
        )) as { state: string };
        if (status.state === "seeding" || status.state === "finished") {
            log("leech", `PASS (${status.state}) rtc ${await rtc_status(engine, "leech")}`);
            return true;
        }
        log("leech", `rtc ${await rtc_status(engine, "leech")}`);
        await delay(1000);
    }
    const peers = await engine.peer_info(handle as never);
    log("leech", `FAIL peers=${json(peers)} rtc ${await rtc_status(engine, "leech")}`);
    return false;
}

function child_arguments(context: Context, role: string): string[] {
    return [
        context.runtime,
        `--sdk=${context.sdk}`,
        ...(context.addon ? [`--addon=${context.addon}`] : []),
        `--role=${role}`,
        `--shared=${context.shared}`,
        `--tracker=${context.tracker}`,
    ];
}

async function wait_seed(context: Context, exit_code: () => number | null): Promise<void> {
    for (const finish = performance.now() + 30_000; ; await delay(50)) {
        assert(performance.now() < finish, "RtcPairSeedDeadline");
        const ready = await readFile(join(context.shared, "seed-ready")).then(
            () => true,
            () => false
        );
        if (ready) {
            return;
        }
        assert(exit_code() === null, `RtcPairSeedExited_${exit_code()}`);
    }
}

async function main(context: Context, tracker: RtcWsTracker): Promise<boolean> {
    const seeder = spawn(process.execPath, [script, ...child_arguments(context, "seed")], {
        stdio: ["pipe", "inherit", "inherit"],
    });
    const killer = setTimeout(() => seeder.kill("SIGKILL"), child_ms_max);
    try {
        await wait_seed(context, () => seeder.exitCode);
        const engine = await open_engine(context, "leech");
        const passed = await download(engine, context);
        await report(engine, "leech");
        await engine.close();
        return passed;
    } finally {
        const { announces, offers_relayed, answers_relayed, candidates } = tracker;
        log("tracker", json({ announces, answers_relayed, offers_relayed }));
        for (const candidate of candidates) {
            log("tracker", candidate);
        }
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
    await seed({ ...base, shared: argument("shared") ?? "", tracker: argument("tracker") ?? "" });
} else {
    const tracker = new RtcWsTracker();
    const context: Context = {
        ...base,
        shared: await mkdtemp(join(tmpdir(), "zt-rtc-pair-")),
        tracker: await tracker.listen(),
    };
    let passed = false;
    try {
        passed = await main(context, tracker);
    } finally {
        await tracker.close();
        await rm(context.shared, { force: true, recursive: true });
    }
    process.stdout.write(`SDK RTC pair ${runtime}: ${passed ? "passed" : "FAILED"}\n`);
    process.exit(passed ? 0 : 1);
}
