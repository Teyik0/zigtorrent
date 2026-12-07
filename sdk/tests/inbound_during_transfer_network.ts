import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { connect } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine } from "../src/types.ts";

const payload_bytes = 1024 * 1024;
const piece_bytes = 16_384;
const handshake_wait_ms = 10_000;
const hold_ms = 500;
const child_ms_max = 600_000;
const alert_mask_all = 0x01_ff_ef_7f;
const script = fileURLToPath(import.meta.url);
const shown_alerts: ReadonlySet<string> = new Set([
    "incoming_connection",
    "peer_connect",
    "peer_disconnected",
    "peer_error",
    "peer_blocked",
    "torrent_error",
]);

type Context = {
    runtime: string;
    sdk: string;
    addon: string | undefined;
    shared: string;
    paused: boolean;
    relisten: boolean;
    priorities: boolean;
};
type Outcome<T> = { data: T; error: null } | { data: null; error: { message: string } };
type AnyEngine = {
    readonly [Name in keyof Engine]: (...values: never[]) => Promise<Outcome<never>>;
};
type Probe = { answered: boolean; elapsed_ms: number; received_bytes: number; detail: string };

function argument(name: string): string | undefined {
    return process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3);
}

function json(value: unknown): string {
    return JSON.stringify(value, (_, item) => (typeof item === "bigint" ? item.toString() : item));
}

function log(role: string, text: string): void {
    process.stdout.write(`[inbound-transfer ${role}] ${text}\n`);
}

async function call<T>(role: string, label: string, work: Promise<Outcome<T>>): Promise<T> {
    const result = await work;
    if (result.error !== null) {
        log(role, `${label} failed: ${result.error.message}`);
        throw new Error(`${label}: ${result.error.message}`);
    }
    return result.data;
}

const tofu_settings = {
    connections_limit: 200,
    enable_incoming_tcp: true,
    enable_incoming_utp: true,
    enable_outgoing_tcp: true,
    enable_outgoing_utp: true,
    in_enc_policy: "enabled",
    out_enc_policy: "enabled",
};

async function open_network(engine: AnyEngine, role: string, listen: string) {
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
            ...tofu_settings,
        } as never)
    );
    await call(role, "set_ip_filter", engine.set_ip_filter([] as never));
    return (await call(
        role,
        "listen_tcp",
        engine.listen_tcp({ listen_address: listen } as never)
    )) as { bound_address: string | null };
}

async function open_engine(
    context: Context,
    role: string,
    listen: string
): Promise<[AnyEngine, string]> {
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
    let listening = await open_network(engine, role, listen);
    if (context.relisten && role === "leech") {
        log(role, `first listener ${listening.bound_address}`);
        await call(role, "listen_tcp_stop", engine.listen_tcp_stop());
        listening = await open_network(engine, role, listen);
    }
    assert(listening.bound_address, "InboundTransferListenerUnbound");
    log(role, `session listener ${listening.bound_address}`);
    return [engine, listening.bound_address];
}

async function report(engine: AnyEngine, role: string, handle = 0): Promise<number> {
    const batch = (await call(role, "pop_alerts", engine.pop_alerts())) as {
        alerts: readonly Record<string, unknown>[];
    };
    let cancelled = 0;
    for (const alert of batch.alerts) {
        if (!shown_alerts.has(String(alert.type))) {
            continue;
        }
        const { categories: _, timestamp_ms: __, ...shown } = alert;
        log(role, `alert ${json(shown)}`);
        if (alert.handle === handle && alert.error === "Canceled") {
            cancelled += 1;
        }
    }
    return cancelled;
}

function info_hash(torrent: Uint8Array): Buffer {
    const text = Buffer.from(torrent).toString("latin1");
    const start = text.indexOf("4:infod") + 6;
    assert(start >= 6 && torrent.at(-1) === 0x65);
    return createHash("sha1")
        .update(torrent.subarray(start, torrent.length - 1))
        .digest();
}

async function seed(context: Context): Promise<void> {
    const [engine, address] = await open_engine(context, "seed", "127.0.0.1:0");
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

function handshake_frames(hash: Buffer): Buffer {
    const packet = Buffer.alloc(68);
    packet[0] = 19;
    packet.write("BitTorrent protocol", 1);
    packet[25] = 16;
    packet.set(hash, 28);
    packet.set(randomBytes(20), 48);
    const message = Buffer.from("d1:md11:ut_metadatai1ee1:v21:Tofu protocol fixturee");
    const frame = Buffer.alloc(message.length + 6);
    frame.writeUInt32BE(message.length + 2);
    frame[4] = 20;
    frame.set(message, 6);
    return Buffer.concat([packet, frame]);
}

function extension_offered(frames: Buffer): boolean {
    for (let offset = 0; offset + 4 <= frames.length; ) {
        const length = frames.readUInt32BE(offset);
        const body = frames.subarray(offset + 4, offset + 4 + length);
        if (body.length < length) {
            return false;
        }
        if (body[0] === 20 && body[1] === 0 && body.includes("11:ut_metadata")) {
            return true;
        }
        offset += 4 + length;
    }
    return false;
}

function probe(port: number, hash: Buffer): Promise<Probe> {
    const started = performance.now();
    return new Promise<Probe>((done) => {
        const socket = connect(port, "127.0.0.1");
        let received = Buffer.alloc(0);
        let offered_ms = -1;
        const finish = (answered: boolean, detail: string) => {
            clearTimeout(timer);
            socket.destroy();
            const elapsed_ms = Math.round(performance.now() - started);
            done({ answered, detail, elapsed_ms, received_bytes: received.length });
        };
        let timer = setTimeout(
            () => finish(false, "no extension handshake within 10 s"),
            handshake_wait_ms
        );
        socket.once("connect", () => socket.write(handshake_frames(hash)));
        socket.on("data", (bytes: Buffer) => {
            received = Buffer.concat([received, bytes]);
            if (received.length >= 68 && !received.subarray(28, 48).equals(hash)) {
                finish(false, "wrong info hash");
            } else if (offered_ms < 0 && extension_offered(received.subarray(68))) {
                offered_ms = Math.round(performance.now() - started);
                clearTimeout(timer);
                timer = setTimeout(() => finish(true, `extension at ${offered_ms} ms`), hold_ms);
            }
        });
        socket.once("error", (error) => finish(false, `error ${error.message}`));
        socket.once("close", () => finish(false, `closed after ${received.length} bytes`));
    });
}

const limits = { download_limit_bytes_s: 64 * 1024, upload_limit_bytes_s: 32 * 1024 };

async function limit(engine: AnyEngine, handle: number): Promise<void> {
    await call(
        "leech",
        "set_rate_limits",
        engine.set_rate_limits(limits as never, handle as never)
    );
}

async function prioritize(engine: AnyEngine, handle: number): Promise<void> {
    for (const finish = performance.now() + 10_000; ; await delay(25)) {
        const applied = await engine.set_file_priorities(
            handle as never,
            [4] as never,
            { first_last: true } as never
        );
        const code = (applied.error as { code?: string } | null)?.code;
        if (code !== "FilePolicyBusy" || performance.now() > finish) {
            await call("leech", "set_file_priorities", Promise.resolve(applied));
            return;
        }
    }
}

async function resume_limited(engine: AnyEngine, context: Context, handle: number): Promise<void> {
    await limit(engine, handle);
    await call(
        "leech",
        "set_auto_managed",
        engine.set_auto_managed(handle as never, false as never)
    );
    await call("leech", "pause", engine.pause(handle as never));
    await call("leech", "admit_storage", engine.admit_storage(handle as never));
    if (context.priorities) {
        await prioritize(engine, handle);
    }
    await limit(engine, handle);
    await call("leech", "resume", engine.resume(handle as never));
}

async function start_download(engine: AnyEngine, context: Context, round: number) {
    const torrent = new Uint8Array(await readFile(join(context.shared, "torrent.bin")));
    const handle = (await call(
        "leech",
        "start",
        engine.start({
            ...(context.paused ? { defer_storage: true } : {}),
            dynamic_selection: true,
            keep_discovering: true,
            magnet: `magnet:?xt=urn:btih:${info_hash(torrent).toString("hex")}`,
            output_path: join(context.shared, `output${round}.bin`),
            resume_existing: true,
            seed_after_download: {},
            swarm: { peers_max: 64 },
            timeout_ms: 0xff_ff_ff_ff,
            torrent,
        } as never)
    )) as number;
    if (context.paused) {
        await resume_limited(engine, context, handle);
    } else {
        await limit(engine, handle);
    }
    const peer = await readFile(join(context.shared, "peer"), "utf8");
    await call("leech", "connect_peer", engine.connect_peer(handle as never, peer as never));
    if (context.priorities) {
        await prioritize(engine, handle);
    }
    if (context.paused) {
        await call(
            "leech",
            "set_auto_managed",
            engine.set_auto_managed(handle as never, true as never)
        );
    }
    return { handle, hash: info_hash(torrent) };
}

async function wait_progress(engine: AnyEngine, handle: number): Promise<void> {
    for (const finish = performance.now() + 15_000; ; await delay(25)) {
        assert(performance.now() < finish, "InboundTransferNoProgress");
        const status = (await call(
            "leech",
            "torrent_status",
            engine.torrent_status(handle as never)
        )) as {
            total_wanted_done_bytes: bigint;
        };
        if (status.total_wanted_done_bytes > 0n) {
            return;
        }
    }
}

async function round(engine: AnyEngine, context: Context, port: number, index: number) {
    const { handle, hash } = await start_download(engine, context, index);
    try {
        await wait_progress(engine, handle);
        const [result] = await Promise.all([
            probe(port, hash),
            context.priorities ? prioritize(engine, handle) : Promise.resolve(),
        ]);
        const cancelled = await report(engine, "leech", handle);
        const peers = await engine.peer_info(handle as never);
        const count = (peers.data as readonly unknown[] | null)?.length ?? null;
        log("leech", `round ${index}: ${json(result)} peers=${count} cancelled=${cancelled}`);
        if (!result.answered) {
            const listener = await engine.listen_tcp_snapshot();
            log("leech", `listener ${json(listener.data)} peers ${json(peers.data)}`);
        }
        return result.answered && cancelled === 0;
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
            assert(performance.now() < finish, "InboundTransferSeedDeadline");
            if (
                await readFile(join(context.shared, "seed-ready")).then(
                    () => true,
                    () => false
                )
            ) {
                break;
            }
            assert(seeder.exitCode === null, `InboundTransferSeedExited_${seeder.exitCode}`);
        }
        const [engine, address] = await open_engine(context, "leech", "0.0.0.0:0");
        const port = Number(address.split(":").at(-1));
        let answered = 0;
        for (let index = 1; index <= rounds; index += 1) {
            answered += (await round(engine, context, port, index)) ? 1 : 0;
        }
        await engine.close();
        return answered;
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
    paused: process.argv.includes("--paused"),
    priorities: process.argv.includes("--priorities"),
    relisten: process.argv.includes("--relisten"),
    runtime,
    sdk: argument("sdk") ?? (runtime === "bun" ? "../src/index.ts" : "../dist/index.js"),
};
if (argument("role") === "seed") {
    await seed({ ...base, shared: argument("shared") ?? "" });
} else {
    const rounds = Number(argument("rounds") ?? "10");
    assert(Number.isInteger(rounds) && rounds > 0 && rounds <= 200, "InboundTransferRounds");
    const shared = await mkdtemp(join(tmpdir(), "zt-inbound-transfer-"));
    let answered = 0;
    try {
        answered = await main({ ...base, shared }, rounds);
    } finally {
        await rm(shared, { force: true, recursive: true });
    }
    process.stdout.write(
        `SDK inbound during transfer ${runtime}: ${answered}/${rounds} answered\n`
    );
    process.exit(answered === rounds ? 0 : 1);
}
