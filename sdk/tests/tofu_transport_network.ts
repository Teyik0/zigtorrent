import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createSocket, type RemoteInfo, type Socket as UdpSocket } from "node:dgram";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer, type Server, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, EngineCapacity } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const runtime = process.argv[2] ?? "bun";
const role = process.argv[3] ?? "parent";
const script = fileURLToPath(import.meta.url);
const addon = resolve(
    process.argv.find((arg) => arg.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);
const entry = runtime === "node" ? "../dist/index.js" : "../src/index.ts";
const module: typeof import("../src/index.ts") = await import(entry);
const unlimited_ms = 4_294_967_295;
const tcp_disabled = { enable_incoming_tcp: false, enable_outgoing_tcp: false } as const;

type Relay = Readonly<{
    port: number;
    counters: { associations: number; refused: number; outbound4: number; outbound6: number };
    close(): Promise<void>;
}>;

function endpoint_bytes(address: string, port: number, family: string): Buffer {
    if (family === "IPv4") {
        return Buffer.from([
            1,
            ...address.split(".").map(Number),
            Math.floor(port / 256),
            port % 256,
        ]);
    }
    const groups = expand_ipv6(address);
    const bytes = Buffer.alloc(19);
    bytes[0] = 4;
    for (const [index, group] of groups.entries()) {
        bytes.writeUInt16BE(group, 1 + index * 2);
    }
    bytes.writeUInt16BE(port, 17);
    return bytes;
}

function expand_ipv6(address: string): number[] {
    const [head = "", tail = ""] = address.split("::");
    const left = head === "" ? [] : head.split(":").map((group) => Number.parseInt(group, 16));
    const right = tail === "" ? [] : tail.split(":").map((group) => Number.parseInt(group, 16));
    return [...left, ...new Array(8 - left.length - right.length).fill(0), ...right];
}

function parse_destination(
    bytes: Buffer
): Readonly<{ address: string; port: number; family: 4 | 6; offset: number }> | null {
    if (bytes.length < 10 || bytes[0] !== 0 || bytes[1] !== 0 || bytes[2] !== 0) {
        return null;
    }
    if (bytes[3] === 1) {
        const address = Array.from(bytes.subarray(4, 8)).join(".");
        return { address, family: 4, offset: 10, port: bytes.readUInt16BE(8) };
    }
    if (bytes[3] === 4 && bytes.length >= 22) {
        const groups = Array.from({ length: 8 }, (_, index) => bytes.readUInt16BE(4 + index * 2));
        const address = groups.map((group) => group.toString(16)).join(":");
        return { address, family: 6, offset: 22, port: bytes.readUInt16BE(20) };
    }
    return null;
}

async function bind(socket: UdpSocket, address: string): Promise<void> {
    await new Promise<void>((done) => socket.bind(0, address, done));
}

async function socks5_udp_relay(): Promise<Relay> {
    const counters = { associations: 0, outbound4: 0, outbound6: 0, refused: 0 };
    const relay4 = createSocket("udp4");
    const relay6 = createSocket("udp6");
    await bind(relay4, "127.0.0.1");
    await bind(relay6, "::1");
    let client: RemoteInfo | null = null;
    const wrap = (data: Buffer, from: RemoteInfo): void => {
        if (client === null) {
            return;
        }
        const header = endpoint_bytes(from.address, from.port, from.family);
        relay4.send(
            Buffer.concat([Buffer.from([0, 0, 0]), header, data]),
            client.port,
            client.address
        );
    };
    relay4.on("message", (data, from) => {
        const destination = from.address === "127.0.0.1" ? parse_destination(data) : null;
        if (destination === null) {
            wrap(data, from);
            return;
        }
        client = from;
        const payload = data.subarray(destination.offset);
        if (destination.family === 4) {
            counters.outbound4 += 1;
            relay4.send(payload, destination.port, destination.address);
        } else {
            counters.outbound6 += 1;
            relay6.send(payload, destination.port, destination.address);
        }
    });
    relay6.on("message", (data, from) => wrap(data, from));
    const controls = new Set<Socket>();
    const server: Server = createServer((socket) => {
        controls.add(socket);
        socket.on("close", () => controls.delete(socket));
        socket.on("error", () => socket.destroy());
        let stage = 0;
        socket.on("data", (chunk) => {
            if (stage === 0) {
                stage = 1;
                socket.write(Buffer.from([5, 0]));
                return;
            }
            if (stage !== 1 || chunk[0] !== 5) {
                socket.destroy();
                return;
            }
            stage = 2;
            if (chunk[1] !== 3) {
                counters.refused += 1;
                socket.end(Buffer.from([5, 5, 0, 1, 0, 0, 0, 0, 0, 0]));
                return;
            }
            counters.associations += 1;
            const { port } = relay4.address();
            socket.write(
                Buffer.from([5, 0, 0, 1, 127, 0, 0, 1, Math.floor(port / 256), port % 256])
            );
        });
    });
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", done));
    const address = server.address();
    assert(address !== null && typeof address === "object");
    return {
        close: async () => {
            for (const socket of controls) {
                socket.destroy();
            }
            relay4.close();
            relay6.close();
            await new Promise<void>((done) => server.close(() => done()));
        },
        counters,
        port: address.port,
    };
}

async function open_engine(capacity?: EngineCapacity): Promise<Engine> {
    return unwrap(
        await module.create_engine({ capacity, native_path: addon, network_autostart: false })
    );
}

async function until_finished(engine: Engine, handle: number, label: string): Promise<void> {
    const deadline = Date.now() + 45_000;
    for (;;) {
        const status = unwrap(await engine.torrent_status(handle));
        assert.equal(status.error, null, `${label}: ${JSON.stringify(status.error)}`);
        if (status.is_finished) {
            return;
        }
        assert(Date.now() < deadline, `${label} stalled: ${status.state}`);
        await delay(50);
    }
}

async function check_capacity(): Promise<void> {
    for (const capacity of [
        {
            active_transfers_max: 32,
            download_peers_max: 64,
            seed_peers_max: 128,
            transfers_max: 64,
        },
        { active_transfers_max: 16, download_peers_max: 128, transfers_max: 32 },
        { active_transfers_max: 8, download_peers_max: 255, transfers_max: 16 },
    ]) {
        const engine = await open_engine(capacity);
        unwrap(await engine.close());
    }
    const refused = await module.create_engine({
        capacity: { active_transfers_max: 8, transfers_max: 2 },
        native_path: addon,
        network_autostart: false,
    });
    assert.equal(refused.error?.code, "ActiveTransfersAboveLoaded");
}

async function check_settings_order(): Promise<void> {
    const engine = await open_engine();
    try {
        unwrap(await engine.apply_settings({ enable_lsd: true }));
        const started = await engine.lsd_start({
            interfaces: [{ listen_address: "127.0.0.1", prefix_bits: 8 }],
        });
        if (process.platform === "win32") {
            assert.equal(started.error?.code, "LsdMulticastUnsupported");
        } else {
            assert(started.error === null || started.error.code === "LsdAlreadyRunning");
            assert.equal(unwrap(await engine.lsd_snapshot()).phase, "running");
        }
        unwrap(
            await engine.apply_settings({
                enable_dht: false,
                enable_lsd: false,
                proxy_hostname: "127.0.0.1",
                proxy_port: 1080,
                proxy_type: "socks5",
                zt_proxy_require: true,
            })
        );
        assert.notEqual(unwrap(await engine.lsd_snapshot()).phase, "running");
    } finally {
        unwrap(await engine.close());
    }
}

async function wait_listening(engine: Engine, handle: number): Promise<string> {
    const deadline = Date.now() + 10_000;
    for (;;) {
        const snapshot = unwrap(await engine.snapshot(handle));
        if (snapshot.bound_address !== null && snapshot.listening) {
            return snapshot.bound_address;
        }
        assert(Date.now() < deadline, "seed did not listen");
        await delay(20);
    }
}

type FetchOptions = Readonly<{ hash: string; peer: string; output: string; torrent: Uint8Array }>;

async function fetch(engine: Engine, options: FetchOptions, transport: "utp" | "auto") {
    const handle = unwrap(
        await engine.start({
            magnet: `magnet:?xt=urn:btih:${options.hash}&x.pe=${options.peer}`,
            output_path: options.output,
            timeout_ms: unlimited_ms,
            torrent: options.torrent,
            transport,
        })
    );
    await until_finished(engine, handle, `${transport} ${options.peer}`);
    unwrap(await engine.remove(handle));
}

async function child(): Promise<void> {
    const values = process.argv.slice(4).filter((arg) => !arg.startsWith("--"));
    const [mode, torrent_path, data_path, listen, hash, peer] = values;
    assert(mode && torrent_path && data_path && listen);
    const engine = await open_engine();
    const torrent = new Uint8Array(await readFile(torrent_path));
    unwrap(await engine.apply_settings({ ...tcp_disabled, enable_dht: false, enable_lsd: false }));
    let address = "";
    if (mode === "seed") {
        const handle = unwrap(
            await engine.start_seed({ listen_address: listen, source_path: data_path, torrent })
        );
        address = await wait_listening(engine, handle);
    } else {
        assert(hash && peer);
        await fetch(engine, { hash, output: data_path, peer, torrent }, "auto");
    }
    process.stdout.write(`${JSON.stringify({ address })}\n`);
    for await (const line of createInterface({ input: process.stdin })) {
        if (line === "stop") {
            break;
        }
    }
    unwrap(await engine.close());
}

function spawn_child(args: readonly string[]): { process: ChildProcess; line: Promise<string> } {
    const child_process = spawn(runtime, [script, runtime, "child", ...args, `--addon=${addon}`], {
        stdio: ["pipe", "pipe", "inherit"],
    });
    assert(child_process.stdout);
    const reader = createInterface({ input: child_process.stdout });
    const line = new Promise<string>((done, fail) => {
        reader.once("line", done);
        child_process.once("exit", (code: number | null) => fail(new Error(`child ${code}`)));
    });
    return { line, process: child_process };
}

async function stop_child(child_process: ChildProcess): Promise<void> {
    const exited = new Promise((done) => child_process.once("exit", done));
    child_process.stdin?.end("stop\n");
    await Promise.race([exited, delay(10_000)]);
    child_process.kill("SIGKILL");
}

async function proxied_fetches(
    paths: Readonly<{ root: string; torrent: Uint8Array }>,
    seeds: {
        hash: string;
        addresses: readonly string[];
        payload: Buffer;
    }
): Promise<void> {
    const relay = await socks5_udp_relay();
    const engine = await open_engine({ active_transfers_max: 4, transfers_max: 4 });
    try {
        unwrap(
            await engine.apply_settings({
                enable_dht: false,
                enable_lsd: false,
                proxy_hostname: "127.0.0.1",
                proxy_port: relay.port,
                proxy_type: "socks5",
                zt_proxy_require: true,
                zt_proxy_udp_associate: true,
            })
        );
        let index = 0;
        for (const peer of seeds.addresses) {
            for (const transport of ["utp", "auto"] as const) {
                const output = join(paths.root, `proxied-${index}`);
                index += 1;
                const options = { hash: seeds.hash, output, peer, torrent: paths.torrent };
                await fetch(engine, options, transport);
                assert.deepEqual(await readFile(output), seeds.payload);
            }
        }
        assert(relay.counters.associations >= 1);
        assert(relay.counters.outbound4 > 0 && relay.counters.outbound6 > 0);
    } finally {
        unwrap(await engine.close());
        await relay.close();
    }
}

async function create(source: string): Promise<Uint8Array> {
    const engine = await open_engine();
    try {
        return unwrap(await engine.create_torrent({ path: source, piece_length_bytes: 16_384 }));
    } finally {
        unwrap(await engine.close());
    }
}

async function parent(): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), `zt-tofu-transport-${runtime}-`));
    const children: ChildProcess[] = [];
    try {
        const payload = Buffer.from(Array.from({ length: 200_003 }, (_, i) => (i * 31 + 7) % 251));
        const source = join(root, "payload.bin");
        await writeFile(source, payload);
        await check_capacity();
        await check_settings_order();
        const torrent = await create(source);
        const torrent_path = join(root, "payload.torrent");
        await writeFile(torrent_path, torrent);
        const hash = unwrap(unwrap(await module.create_inspector()).inspect(torrent)).info_hash;
        const addresses: string[] = [];
        for (const listen of ["127.0.0.1:0", "[::1]:0"]) {
            const seed = spawn_child(["seed", torrent_path, source, listen]);
            children.push(seed.process);
            addresses.push((JSON.parse(await seed.line) as { address: string }).address);
        }
        assert(addresses[1]?.startsWith("[::1]:"), String(addresses[1]));
        for (const [index, peer] of addresses.entries()) {
            const output = join(root, `direct-${index}`);
            const leecher = spawn_child(["download", torrent_path, output, "-", hash, peer]);
            children.push(leecher.process);
            await leecher.line;
            assert.deepEqual(await readFile(output), payload);
            await stop_child(leecher.process);
        }
        await proxied_fetches({ root, torrent }, { addresses, hash, payload });
        console.log(`SDK Tofu transport and capacity ${runtime}: passed`);
    } finally {
        for (const child_process of children) {
            child_process.kill("SIGKILL");
        }
        await rm(root, { force: true, recursive: true });
    }
}

await (role === "child" ? child() : parent());
