import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";

const payload_bytes = 512 * 1024;
const piece_bytes = 16_384;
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
};
type Outcome<T> = { data: T; error: null } | { data: null; error: { message: string } };
type AnyEngine = {
    readonly [Name in keyof Engine]: (...values: never[]) => Promise<Outcome<never>>;
};
type PeerRow = {
    endpoint: { address: string; port: number } | null;
    pieces_count: number;
    seed: boolean;
    interesting: boolean;
    choked: boolean;
    utp: boolean;
    uploaded_bytes: bigint;
    downloaded_bytes: bigint;
};

function argument(name: string): string | undefined {
    return process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
}

function json(value: unknown): string {
    return JSON.stringify(value, (_, item) => (typeof item === "bigint" ? item.toString() : item));
}

function log(role: string, text: string): void {
    process.stdout.write(`[super-seed-pair ${role}] ${text}\n`);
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
            alert_mask: alert_mask_all,
            enable_dht: false,
            enable_lsd: false,
            enable_natpmp: false,
            enable_upnp: false,
            zt_enable_pcp: false,
        } as never)
    );
    const listening = (await call(
        role,
        "listen_tcp",
        engine.listen_tcp({ listen_address: "127.0.0.1:0" } as never)
    )) as { bound_address: string | null };
    assert(listening.bound_address, "SuperSeedPairListenerUnbound");
    log(role, `session listener ${listening.bound_address}`);
    return [engine, listening.bound_address];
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

async function peers(engine: AnyEngine, role: string, handle: number): Promise<string> {
    const rows = (await call(role, "peer_info", engine.peer_info(handle as never))) as PeerRow[];
    return json(
        rows.map((row) => ({
            at: row.endpoint ? `${row.endpoint.address}:${row.endpoint.port}` : null,
            choked: row.choked,
            down: row.downloaded_bytes,
            interesting: row.interesting,
            pieces: row.pieces_count,
            seed: row.seed,
            up: row.uploaded_bytes,
            utp: row.utp,
        }))
    );
}

function info_hash(torrent: Uint8Array): string {
    const text = Buffer.from(torrent).toString("latin1");
    const start = text.indexOf("4:infod") + 6;
    assert(start >= 6 && torrent.at(-1) === 0x65);
    return createHash("sha1")
        .update(torrent.subarray(start, torrent.length - 1))
        .digest("hex");
}

function exists(path: string): Promise<boolean> {
    return readFile(path).then(
        () => true,
        () => false
    );
}

async function wait_file(path: string, alive: () => boolean, label: string): Promise<string> {
    for (const finish = performance.now() + 30_000; ; await delay(50)) {
        assert(performance.now() < finish, `SuperSeedPairDeadline_${label}`);
        if (await exists(path)) {
            return readFile(path, "utf8");
        }
        assert(alive(), `SuperSeedPairExited_${label}`);
    }
}

function stopped_by_parent(): Promise<void> {
    return new Promise<void>((done) => {
        process.stdin.once("end", done);
        process.stdin.resume();
    });
}

async function leech_start(engine: AnyEngine, context: Context, index: number): Promise<number> {
    const torrent = new Uint8Array(await readFile(join(context.shared, "torrent.bin")));
    const handle = (await call(
        `leech${index}`,
        "start",
        engine.start({
            dynamic_selection: true,
            keep_discovering: true,
            magnet: `magnet:?xt=urn:btih:${info_hash(torrent)}`,
            output_path: join(context.shared, `output${index}.bin`),
            resume_existing: true,
            seed_after_download: {},
            swarm: { peers_max: 40 },
            timeout_ms: 0xff_ff_ff_ff,
            torrent,
        } as never)
    )) as number;
    const other = await wait_file(join(context.shared, `leech${1 - index}`), () => true, "other");
    const seed = await readFile(join(context.shared, "seed"), "utf8");
    for (const peer of [other, seed]) {
        const injected = await engine.connect_peer(handle as never, peer as never);
        log(`leech${index}`, `connect_peer ${peer}: ${injected.error?.message ?? "accepted"}`);
    }
    return handle;
}

async function leech(context: Context, index: number): Promise<void> {
    const role = `leech${index}`;
    const [engine, address] = await open_engine(context, role);
    await writeFile(join(context.shared, role), address);
    const handle = await leech_start(engine, context, index);
    const stopped = stopped_by_parent();
    let running = true;
    stopped.then(() => {
        running = false;
    });
    let done = false;
    for (let tick = 0; running; tick += 1) {
        await report(engine, role);
        const status = (await call(
            role,
            "torrent_status",
            engine.torrent_status(handle as never)
        )) as {
            state: string;
            pieces_verified: number;
            total_wanted_done_bytes: bigint;
        };
        if (!done && (status.state === "seeding" || status.state === "finished")) {
            done = true;
            await writeFile(join(context.shared, `${role}-done`), "1");
            log(role, `complete (${status.state})`);
        }
        if (tick % 4 === 0) {
            const peer_rows = await peers(engine, role, handle);
            log(role, `status ${status.state} pieces=${status.pieces_verified} peers=${peer_rows}`);
        }
        await Promise.race([delay(250), stopped]);
    }
    await report(engine, role);
    log(role, `final peers=${await peers(engine, role, handle)}`);
    await engine.close();
}

async function start_seed(engine: AnyEngine, context: Context): Promise<number> {
    const source = join(context.shared, "source.bin");
    await writeFile(source, randomBytes(payload_bytes));
    const torrent = (await call(
        "seed",
        "create_torrent",
        engine.create_torrent({ path: source, piece_length_bytes: piece_bytes } as never)
    )) as Uint8Array;
    const handle = (await call(
        "seed",
        "start_seed",
        engine.start_seed({ announce_trackers: false, source_path: source, torrent } as never)
    )) as number;
    for (const finish = performance.now() + 10_000; ; await delay(50)) {
        assert(performance.now() < finish, "SuperSeedPairSeedNotListening");
        const snapshot = (await call("seed", "snapshot", engine.snapshot(handle as never))) as {
            listening: boolean;
        };
        if (snapshot.listening) {
            break;
        }
    }
    const enabled = await call(
        "seed",
        "set_super_seeding",
        engine.set_super_seeding(handle as never, true as never)
    );
    log("seed", `super seeding ${enabled}`);
    await writeFile(join(context.shared, "torrent.bin"), torrent);
    return handle;
}

function child(context: Context, index: number): ChildProcess {
    return spawn(
        process.execPath,
        [
            script,
            context.runtime,
            `--sdk=${context.sdk}`,
            ...(context.addon ? [`--addon=${context.addon}`] : []),
            "--role=leech",
            `--index=${index}`,
            `--shared=${context.shared}`,
        ],
        { stdio: ["pipe", "inherit", "inherit"] }
    );
}

async function seed_status(engine: AnyEngine, handle: number): Promise<bigint> {
    const snapshot = (await call("seed", "snapshot", engine.snapshot(handle as never))) as {
        uploaded_bytes: bigint;
    };
    log("seed", `uploaded=${snapshot.uploaded_bytes} peers=${await peers(engine, "seed", handle)}`);
    return snapshot.uploaded_bytes;
}

async function transfer(context: Context, engine: AnyEngine, handle: number): Promise<boolean> {
    const children = [child(context, 0), child(context, 1)];
    const killer = setTimeout(() => {
        for (const leecher of children) {
            leecher.kill("SIGKILL");
        }
    }, child_ms_max);
    try {
        let done = false;
        for (let tick = 0, finish = performance.now() + transfer_ms_max; !done; tick += 1) {
            const exited = children.every((leecher) => leecher.exitCode !== null);
            if (performance.now() >= finish || exited) {
                break;
            }
            await report(engine, "seed");
            if (tick % 4 === 0) {
                await seed_status(engine, handle);
            }
            done =
                (await exists(join(context.shared, "leech0-done"))) &&
                (await exists(join(context.shared, "leech1-done")));
            await delay(250);
        }
        const uploaded = await seed_status(engine, handle);
        const once = uploaded < BigInt(Math.round(payload_bytes * 1.5));
        log("seed", `both complete=${done} seed uploaded once=${once}`);
        return done && once;
    } finally {
        for (const leecher of children) {
            leecher.stdin?.end("stop\n");
        }
        await Promise.all(
            children.map((leecher) => new Promise((done) => leecher.once("exit", done)))
        );
        clearTimeout(killer);
    }
}

async function round(base: Omit<Context, "shared">, index: number): Promise<boolean> {
    const context: Context = { ...base, shared: await mkdtemp(join(tmpdir(), "zt-super-seed-")) };
    log("seed", `round ${index}`);
    try {
        const [engine, address] = await open_engine(context, "seed");
        try {
            const handle = await start_seed(engine, context);
            await writeFile(join(context.shared, "seed"), address);
            return await transfer(context, engine, handle);
        } finally {
            await report(engine, "seed");
            await engine.close();
        }
    } finally {
        await rm(context.shared, { force: true, recursive: true });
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
if (argument("role") === "leech") {
    await leech({ ...base, shared: argument("shared") ?? "" }, Number(argument("index")));
} else {
    const rounds = Number(argument("rounds") ?? "3");
    assert(Number.isInteger(rounds) && rounds > 0 && rounds <= 50, "SuperSeedPairRounds");
    let passed = 0;
    for (let index = 1; index <= rounds; index += 1) {
        passed += (await round(base, index)) ? 1 : 0;
    }
    process.stdout.write(`SDK super seed pair ${runtime}: ${passed}/${rounds} rounds passed\n`);
    process.exit(passed === rounds ? 0 : 1);
}
