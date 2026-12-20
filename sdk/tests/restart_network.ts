import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { connect } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const call_ms_max = 10_000;
const child_ms_max = 90_000;
const payload_bytes = 2 * 1024 * 1024;
const torrents = [0, 1] as const;
const script = fileURLToPath(import.meta.url);
const line_break = /\r?\n/u;
const router_cleanup_failures: ReadonlySet<string> = new Set(["DeletionRefused"]);

type Context = { runtime: string; addon: string; shared: string };

async function bounded<T>(label: string, work: Promise<T>): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const expired = new Promise<never>((_, reject) => {
        timer = setTimeout(
            () => reject(new Error(`${label} exceeded ${call_ms_max} ms`)),
            call_ms_max
        );
    });
    try {
        return await Promise.race([work, expired]);
    } finally {
        clearTimeout(timer);
    }
}

async function open_engine(context: Context): Promise<Engine> {
    const sdk = await import(context.runtime === "bun" ? "../src/index.ts" : "../dist/index.js");
    return unwrap(
        await bounded(
            "create_engine",
            sdk.create_engine({
                capacity: {
                    active_transfers_max: 32,
                    download_peers_max: 64,
                    seed_peers_max: 128,
                    transfers_max: 4096,
                },
                native_path: context.addon,
                network_autostart: false,
            })
        )
    ) as Engine;
}

async function open_network(engine: Engine, port: number): Promise<number> {
    unwrap(
        await bounded(
            "apply_settings",
            engine.apply_settings({
                connections_limit: 80,
                enable_dht: true,
                enable_incoming_tcp: true,
                enable_incoming_utp: true,
                enable_lsd: true,
                enable_natpmp: true,
                enable_outgoing_tcp: true,
                enable_outgoing_utp: true,
                enable_upnp: true,
                in_enc_policy: "enabled",
                out_enc_policy: "enabled",
                proxy_type: "none",
                zt_enable_pcp: true,
            })
        )
    );
    unwrap(await bounded("set_ip_filter", engine.set_ip_filter([])));
    const listening = unwrap(
        await bounded("listen_tcp", engine.listen_tcp({ listen_address: `0.0.0.0:${port}` }))
    );
    await bounded(
        "dht_start",
        engine.dht_start({ bootstrap: "127.0.0.1:9", listen_address: "0.0.0.0:0" })
    );
    unwrap(
        await bounded(
            "set_rate_limits",
            engine.set_rate_limits({ download_limit_bytes_s: -1, upload_limit_bytes_s: -1 })
        )
    );
    const bound = Number(listening.bound_address?.split(":").pop() ?? 0);
    assert(bound > 0);
    return bound;
}

async function close_network(engine: Engine, handles: readonly number[]): Promise<void> {
    await bounded("remove", Promise.all(handles.map((handle) => engine.remove(handle))));
    await bounded("dht_stop", engine.dht_stop());
    unwrap(await bounded("listen_tcp_stop", engine.listen_tcp_stop()));
    const closed = await bounded("close", engine.close());
    if (closed.error !== null && !router_cleanup_failures.has(closed.error.message)) {
        unwrap(closed);
    }
}

async function wait_state(engine: Engine, handle: number, state: string): Promise<void> {
    let last = "";
    for (const finish = performance.now() + 30_000; performance.now() < finish; ) {
        const status = unwrap(await bounded("torrent_status", engine.torrent_status(handle)));
        if (status.state === state) {
            return;
        }
        last = `${status.state} ${status.pieces_verified}`;
        await delay(50);
    }
    throw new Error(`RestartTorrentNot_${state}: ${last}`);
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
    const engine = await open_engine(context);
    for (const index of torrents) {
        const source = join(context.shared, `source-${index}.bin`);
        await writeFile(source, randomBytes(payload_bytes));
        const torrent = unwrap(
            await engine.create_torrent({ path: source, piece_length_bytes: 262_144 })
        );
        const handle = unwrap(
            await engine.start_seed({
                announce_trackers: false,
                listen_address: "127.0.0.1:0",
                peer_timeout_ms: 60_000,
                source_path: source,
                torrent,
            })
        );
        let address: string | null = null;
        for (const finish = performance.now() + 10_000; address === null; await delay(20)) {
            assert(performance.now() < finish, "RestartSeedNotListening");
            address = unwrap(await engine.snapshot(handle)).bound_address;
        }
        await writeFile(join(context.shared, `torrent-${index}.bin`), torrent);
        await writeFile(join(context.shared, `peer-${index}`), address);
    }
    await writeFile(join(context.shared, "seed-ready"), "1");
    await new Promise<void>((done) => {
        process.stdin.once("end", done);
        process.stdin.resume();
    });
    unwrap(await engine.close());
}

async function start_torrent(
    engine: Engine,
    context: Context,
    index: number,
    restored: boolean
): Promise<number> {
    const torrent = new Uint8Array(await readFile(join(context.shared, `torrent-${index}.bin`)));
    const peer = await readFile(join(context.shared, `peer-${index}`), "utf8");
    return unwrap(
        await bounded(
            "start",
            engine.start({
                dynamic_selection: true,
                keep_discovering: true,
                magnet: `magnet:?xt=urn:btih:${info_hash(torrent)}&x.pe=${peer}`,
                output_path: join(context.shared, `output-${index}.bin`),
                seed_after_download: {},
                swarm: { peers_max: 40 },
                timeout_ms: 0xff_ff_ff_ff,
                transport: "tcp",
                ...(restored ? { resume_existing: true, torrent } : {}),
            })
        )
    );
}

async function hold_closed_by_listener(port: number): Promise<void> {
    await Promise.all(
        [0, 1, 2, 3].map(
            (index) =>
                new Promise<void>((done, fail) => {
                    const socket = connect({ host: "127.0.0.1", port });
                    socket.setTimeout(call_ms_max, () =>
                        fail(new Error("RestartListenerKeptSocket"))
                    );
                    socket.once("error", () => done());
                    socket.once("close", () => done());
                    socket.once("connect", () => socket.write(Buffer.alloc(68, index + 1)));
                    socket.on("data", () => undefined);
                })
        )
    );
}

async function session(context: Context, role: "first" | "second"): Promise<void> {
    const port =
        role === "first" ? 0 : Number(await readFile(join(context.shared, "listen-port"), "utf8"));
    const engine = await open_engine(context);
    const bound = await open_network(engine, port);
    assert(port === 0 || bound === port);
    const handles: number[] = [];
    for (const index of torrents) {
        handles.push(await start_torrent(engine, context, index, role === "second"));
    }
    for (const handle of handles) {
        await wait_state(engine, handle, "seeding");
    }
    for (const handle of handles) {
        unwrap(await bounded("pause", engine.pause(handle)));
    }
    if (role === "first") {
        await writeFile(join(context.shared, "listen-port"), String(bound));
        await hold_closed_by_listener(bound);
    }
    await close_network(engine, handles);
}

function time_wait_count(port: number): number | null {
    try {
        const table = execFileSync("netstat", ["-an", "-p", "tcp"], { encoding: "utf8" });
        return table
            .split(line_break)
            .filter((line) => line.includes("TIME_WAIT"))
            .filter((line) => line.includes(`.${port} `) || line.includes(`:${port} `)).length;
    } catch {
        return null;
    }
}

async function run_child(context: Context, role: string): Promise<void> {
    const child = spawn(
        process.execPath,
        [
            script,
            context.runtime,
            `--addon=${context.addon}`,
            `--role=${role}`,
            `--shared=${context.shared}`,
        ],
        { stdio: ["ignore", "inherit", "inherit"] }
    );
    const timer = setTimeout(() => child.kill("SIGKILL"), child_ms_max);
    const code = await new Promise<number | null>((done) => child.once("exit", done));
    clearTimeout(timer);
    assert.equal(code, 0, `restart ${role} process exited with ${code}`);
}

async function main(context: Context): Promise<void> {
    const seeder = spawn(
        process.execPath,
        [
            script,
            context.runtime,
            `--addon=${context.addon}`,
            "--role=seed",
            `--shared=${context.shared}`,
        ],
        { stdio: ["pipe", "inherit", "inherit"] }
    );
    try {
        for (const finish = performance.now() + 30_000; ; await delay(50)) {
            assert(performance.now() < finish, "RestartSeedDeadline");
            if (
                await readFile(join(context.shared, "seed-ready")).then(
                    () => true,
                    () => false
                )
            ) {
                break;
            }
        }
        await run_child(context, "first");
        const port = Number(await readFile(join(context.shared, "listen-port"), "utf8"));
        const waiting = time_wait_count(port);
        assert(waiting === null || waiting > 0, "RestartListenerLeftNoTimeWait");
        await run_child(context, "second");
        process.stdout.write(
            `SDK restart ${context.runtime}: second process reopened port ${port} with ${waiting ?? "unknown"} TIME_WAIT sockets\n`
        );
    } finally {
        seeder.stdin?.end("stop\n");
        await new Promise((done) => seeder.once("exit", done));
    }
}

const argument = (name: string) =>
    process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
const runtime = process.argv[2] ?? "";
assert(runtime === "bun" || runtime === "node");
const context: Context = {
    addon: resolve(
        argument("addon") ??
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
    ),
    runtime,
    shared: argument("shared") ?? (await mkdtemp(join(tmpdir(), "zt-restart-"))),
};
const role = argument("role");
if (role === "seed") {
    await seed(context);
} else if (role === "first" || role === "second") {
    await session(context, role);
    process.exit(0);
} else {
    try {
        await main(context);
    } finally {
        await rm(context.shared, { force: true, recursive: true });
    }
}
