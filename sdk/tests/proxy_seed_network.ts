import assert from "node:assert/strict";
import { type ChildProcess, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createSocket, type RemoteInfo, type Socket as UdpSocket } from "node:dgram";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer, type Server, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { createInterface } from "node:readline";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Alert } from "../src/alert_types.ts";
import type { Engine } from "../src/types.ts";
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
const piece_bytes = 16_384;
const data = Buffer.from(Array.from({ length: 150_001 }, (_, index) => (index * 29 + 11) % 251));

type Association = {
    control: Socket;
    relay: UdpSocket;
    upstream?: UdpSocket;
    client_port: number;
    callers: Set<string>;
    broken: boolean;
};
type UpstreamMode = "except_callers" | "always";
type ProxyMode = Readonly<{ learn_client?: boolean; upstream?: UpstreamMode }>;
type Counters = {
    associations: number;
    refused: number;
    inbound: number;
    outbound: number;
    dropped: number;
};

class Socks5UdpProxy {
    readonly associations: Association[] = [];
    readonly counters: Counters = {
        associations: 0,
        dropped: 0,
        inbound: 0,
        outbound: 0,
        refused: 0,
    };
    refusing = false;
    port = 0;
    private server?: Server;

    private readonly mode: ProxyMode;

    constructor(mode: ProxyMode = {}) {
        this.mode = mode;
    }

    async listen(port = 0): Promise<void> {
        const server = createServer((socket) => this.accept(socket));
        this.server = server;
        await new Promise<void>((done, fail) => {
            server.once("error", fail);
            server.listen(port, "127.0.0.1", () => done());
        });
        const address = server.address();
        assert(address !== null && typeof address === "object");
        this.port = address.port;
    }

    private accept(socket: Socket): void {
        socket.on("error", () => socket.destroy());
        let stage = 0;
        socket.on("data", (input) => {
            const chunk = Buffer.from(input);
            if (stage === 0) {
                stage = 1;
                socket.write(Buffer.from([5, 0]));
                return;
            }
            if (stage !== 1 || chunk[0] !== 5 || chunk.length < 10) {
                socket.destroy();
                return;
            }
            stage = 2;
            if (chunk[1] !== 3 || this.refusing) {
                this.counters.refused += 1;
                socket.end(Buffer.from([5, 7, 0, 1, 0, 0, 0, 0, 0, 0]));
                return;
            }
            this.associate(socket, chunk.readUInt16BE(8));
        });
    }

    private associate(control: Socket, declared_port: number): void {
        const relay = createSocket("udp4");
        const client_port = this.mode.learn_client ? 0 : declared_port;
        const association: Association = {
            broken: false,
            callers: new Set(),
            client_port,
            control,
            relay,
        };
        this.associations.push(association);
        control.on("close", () => close_association(association));
        relay.on("error", (error) => close_on_fatal(association, error));
        relay.on("message", (bytes, from) => this.forward(association, bytes, from));
        if (this.mode.upstream) {
            const upstream = createSocket("udp4");
            association.upstream = upstream;
            upstream.on("error", (error) => close_on_fatal(association, error));
            upstream.on("message", (bytes, from) => this.deliver(association, bytes, from));
            upstream.bind(0, "127.0.0.1");
        }
        relay.bind(0, "127.0.0.1", () => {
            const reply = Buffer.from([5, 0, 0, 1, 127, 0, 0, 1, 0, 0]);
            reply.writeUInt16BE(relay_port(association), 8);
            this.counters.associations += 1;
            control.write(reply);
        });
    }

    private forward(association: Association, bytes: Buffer, from: RemoteInfo): void {
        if (association.broken) {
            return;
        }
        const framed = bytes.length >= 10 && bytes[0] === 0 && bytes[1] === 0 && bytes[2] === 0;
        if (association.client_port === 0 && from.address === "127.0.0.1" && framed) {
            association.client_port = from.port;
        }
        if (from.address === "127.0.0.1" && from.port === association.client_port) {
            if (!framed || bytes[3] !== 1) {
                return;
            }
            const address = Array.from(bytes.subarray(4, 8)).join(".");
            const port = bytes.readUInt16BE(8);
            const caller =
                this.mode.upstream !== "always" && association.callers.has(`${address}:${port}`);
            const sender = caller ? association.relay : (association.upstream ?? association.relay);
            this.counters.outbound += 1;
            sender.send(bytes.subarray(10), port, address);
            return;
        }
        association.callers.add(`${from.address}:${from.port}`);
        this.deliver(association, bytes, from);
    }

    private deliver(association: Association, bytes: Buffer, from: RemoteInfo): void {
        if (association.broken || association.client_port === 0 || from.family !== "IPv4") {
            this.counters.dropped += 1;
            return;
        }
        const header = Buffer.from([0, 0, 0, 1, ...from.address.split(".").map(Number), 0, 0]);
        header.writeUInt16BE(from.port, 8);
        this.counters.inbound += 1;
        association.relay.send(
            Buffer.concat([header, bytes]),
            association.client_port,
            "127.0.0.1"
        );
    }

    break_all(): void {
        for (const association of this.associations) {
            close_association(association);
        }
    }

    break_matching(port: number): void {
        const found = this.associations.find(
            (value) =>
                !value.broken &&
                (relay_port(value) === port || value.upstream?.address().port === port)
        );
        assert(found, `no association at ${port}`);
        close_association(found);
    }

    async close(): Promise<void> {
        for (const association of this.associations) {
            close_association(association);
        }
        const { server } = this;
        if (server) {
            await new Promise<void>((done) => server.close(() => done()));
        }
    }
}

const icmp_send_errors = new Set(["ECONNREFUSED", "EHOSTUNREACH", "ENETUNREACH"]);

function close_on_fatal(association: Association, error: NodeJS.ErrnoException): void {
    if (icmp_send_errors.has(error.code ?? "")) {
        return;
    }
    close_association(association);
}

function close_association(association: Association): void {
    if (association.broken) {
        return;
    }
    association.broken = true;
    association.control.destroy();
    association.relay.close();
    association.upstream?.close();
}

function relay_port(association: Association): number {
    return association.relay.address().port;
}

type Tracker = { socket: UdpSocket; seeds: string[]; announces: number };

async function recording_tracker(): Promise<Tracker> {
    const tracker: Tracker = { announces: 0, seeds: [], socket: createSocket("udp4") };
    tracker.socket.on("message", (bytes, remote) => {
        if (bytes.length < 16) {
            return;
        }
        const action = bytes.readUInt32BE(8);
        if (action === 0) {
            const reply = Buffer.alloc(16);
            reply.writeUInt32BE(bytes.readUInt32BE(12), 4);
            reply.writeBigUInt64BE(77n, 8);
            tracker.socket.send(reply, remote.port, remote.address);
            return;
        }
        if (action !== 1 || bytes.length < 98) {
            return;
        }
        tracker.announces += 1;
        const seed = `${remote.address}:${bytes.readUInt16BE(96)}`;
        if (bytes.readBigUInt64BE(64) === 0n && !tracker.seeds.includes(seed)) {
            tracker.seeds.push(seed);
        }
        const reply = Buffer.alloc(20 + 6 * tracker.seeds.length);
        reply.writeUInt32BE(1, 0);
        reply.writeUInt32BE(bytes.readUInt32BE(12), 4);
        reply.writeUInt32BE(1800, 8);
        tracker.seeds.forEach((value, index) => {
            const [host = "", port = "0"] = value.split(":");
            Buffer.from(host.split(".").map(Number)).copy(reply, 20 + index * 6);
            reply.writeUInt16BE(Number(port), 24 + index * 6);
        });
        tracker.socket.send(reply, remote.port, remote.address);
    });
    await new Promise<void>((done) => tracker.socket.bind(0, "127.0.0.1", done));
    return tracker;
}

function torrent_for(url: string, name = "data"): Uint8Array {
    const pieces: Buffer[] = [];
    for (let offset = 0; offset < data.length; offset += piece_bytes) {
        pieces.push(
            createHash("sha1")
                .update(data.subarray(offset, offset + piece_bytes))
                .digest()
        );
    }
    const info = Buffer.concat([
        Buffer.from(
            `d6:lengthi${data.length}e4:name${name.length}:${name}12:piece lengthi${piece_bytes}e`
        ),
        Buffer.from(`6:pieces${pieces.length * 20}:`),
        Buffer.concat(pieces),
        Buffer.from("e"),
    ]);
    return Buffer.concat([
        Buffer.from(`d8:announce${Buffer.byteLength(url)}:${url}4:info`),
        info,
        Buffer.from("e"),
    ]);
}

async function open_engine(): Promise<Engine> {
    const engine = unwrap(
        await module.create_engine({ native_path: addon, network_autostart: false })
    );
    unwrap(await engine.apply_settings({ enable_dht: false, enable_lsd: false }));
    return engine;
}

async function require_proxy(engine: Engine, port: number, utp_only = false): Promise<void> {
    unwrap(
        await engine.apply_settings({
            enable_dht: false,
            enable_lsd: false,
            ...(utp_only ? { enable_incoming_tcp: false, enable_outgoing_tcp: false } : {}),
            proxy_hostname: "127.0.0.1",
            proxy_port: port,
            proxy_type: "socks5",
            zt_proxy_require: true,
            zt_proxy_udp_associate: true,
        })
    );
}

async function wait_for<T>(label: string, probe: () => Promise<T | null>): Promise<T> {
    const deadline = Date.now() + 40_000;
    for (;;) {
        const value = await probe();
        if (value !== null) {
            return value;
        }
        assert(Date.now() < deadline, `${label} timed out`);
        await delay(50);
    }
}

async function listening(engine: Engine, handle: number): Promise<string> {
    return await wait_for("relayed seed listening", async () => {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed");
        return snapshot.listening && snapshot.bound_address ? snapshot.bound_address : null;
    });
}

async function finished(engine: Engine, handle: number, reannounce: boolean): Promise<void> {
    await wait_for("download", async () => {
        const status = unwrap(await engine.torrent_status(handle));
        assert.equal(status.error, null, JSON.stringify(status.error));
        if (status.is_finished) {
            return true;
        }
        if (reannounce) {
            await engine.reannounce(handle);
        }
        return null;
    });
}

async function download(engine: Engine, torrent: Uint8Array, output: string): Promise<number> {
    const hash = unwrap(unwrap(await module.create_inspector()).inspect(torrent)).info_hash;
    return unwrap(
        await engine.start({
            magnet: `magnet:?xt=urn:btih:${hash}`,
            output_path: output,
            timeout_ms: unlimited_ms,
            torrent,
            transport: "utp",
        })
    );
}

type Context = Readonly<{
    root: string;
    source: string;
    torrent_path: string;
    torrent: Uint8Array;
    tracker: Tracker;
}>;

async function seed_child(): Promise<void> {
    const values = process.argv.slice(4).filter((arg) => !arg.startsWith("--"));
    const [proxy_port, torrent_path, source_path, topology] = values;
    assert(proxy_port !== undefined && torrent_path && source_path);
    const engine = await open_engine();
    const torrent = new Uint8Array(await readFile(torrent_path));
    const relayed = proxy_port !== "0";
    if (relayed) {
        await require_proxy(engine, Number(proxy_port), topology !== "default");
    }
    if (relayed && topology !== "tofu") {
        const tcp = await engine.listen_tcp({ listen_address: "127.0.0.1:0" });
        assert.notEqual(tcp.error, null);
        const refused = await engine.start_seed({ source_path, torrent, transport: "tcp" });
        assert.notEqual(refused.error, null);
    }
    const seed = unwrap(
        await engine.start_seed({ source_path, torrent, transport: relayed ? "auto" : "utp" })
    );
    process.stdout.write(`${JSON.stringify({ address: await listening(engine, seed) })}\n`);
    const stopping = new AbortController();
    const watching = (async () => {
        while (!stopping.signal.aborted) {
            const snapshot = unwrap(await engine.snapshot(seed));
            if (snapshot.state === "failed" || !snapshot.listening) {
                process.stdout.write(`${JSON.stringify({ stopped: true })}\n`);
                return;
            }
            await delay(50);
        }
    })();
    for await (const line of createInterface({ input: process.stdin })) {
        if (line === "stop") {
            break;
        }
    }
    stopping.abort();
    await watching;
    unwrap(await engine.close());
}

type Child = { process: ChildProcess; lines: AsyncIterator<string> };

function spawn_seed(proxy_port: number, context: Context, topology = "default"): Child {
    const child_process = spawn(
        runtime,
        [
            script,
            runtime,
            "seed",
            String(proxy_port),
            context.torrent_path,
            context.source,
            topology,
            `--addon=${addon}`,
        ],
        { stdio: ["pipe", "pipe", "inherit"] }
    );
    assert(child_process.stdout);
    const reader = createInterface({ input: child_process.stdout });
    return { lines: reader[Symbol.asyncIterator](), process: child_process };
}

async function next_line(child: Child): Promise<Record<string, unknown>> {
    const result = await Promise.race([
        child.lines.next(),
        delay(40_000).then(() => {
            throw new Error("SeedChildTimeout");
        }),
    ]);
    assert(!result.done, "seed child exited");
    return JSON.parse(result.value) as Record<string, unknown>;
}

async function stop_child(child: Child): Promise<void> {
    if (child.process.exitCode !== null || child.process.signalCode !== null) {
        return;
    }
    const exited = new Promise((done) => child.process.once("exit", done));
    child.process.stdin?.end("stop\n");
    await Promise.race([exited, delay(10_000)]);
    child.process.kill("SIGKILL");
}

type Transfer = (output: string) => Promise<void>;

function in_process(downloader: Engine, torrent: Uint8Array): Transfer {
    return async (output) => {
        const handle = await download(downloader, torrent, output);
        await finished(downloader, handle, false);
        unwrap(await downloader.remove(handle));
    };
}

function fetch_process(context: Context): Transfer {
    return async (output) => {
        const fetcher = spawn_role("fetch", [context.torrent_path, output]);
        try {
            assert.equal((await next_line(fetcher)).finished, true);
        } finally {
            await stop_child(fetcher);
        }
    };
}

async function fetch_child(): Promise<void> {
    const values = process.argv.slice(4).filter((arg) => !arg.startsWith("--"));
    const [torrent_path, output_path] = values;
    assert(torrent_path && output_path);
    const engine = await open_engine();
    unwrap(await engine.apply_settings({ enable_incoming_tcp: false, enable_outgoing_tcp: false }));
    const torrent = new Uint8Array(await readFile(torrent_path));
    const handle = await download(engine, torrent, output_path);
    await finished(engine, handle, false);
    unwrap(await engine.remove(handle));
    process.stdout.write(`${JSON.stringify({ finished: true })}\n`);
    for await (const line of createInterface({ input: process.stdin })) {
        if (line === "stop") {
            break;
        }
    }
    unwrap(await engine.close());
}

async function relayed_seed(
    context: Context,
    transfer: Transfer,
    mode: ProxyMode = {},
    topology = "default"
): Promise<void> {
    const proxy = new Socks5UdpProxy(mode);
    await proxy.listen();
    const child = spawn_seed(proxy.port, context, topology);
    try {
        const external = String((await next_line(child)).address);
        const port = Number(external.split(":").at(-1));
        if (mode.upstream === "always") {
            const upstream = proxy.associations.map((value) => value.upstream?.address().port);
            assert(upstream.includes(port), `seed announced ${port}, not an upstream port`);
        }
        await wait_for("relay endpoint recorded", async () =>
            context.tracker.seeds.includes(`127.0.0.1:${port}`) ? true : null
        );
        const output = join(context.root, `relayed-${context.tracker.announces}`);
        await transfer(output);
        assert.deepEqual(await readFile(output), data);
        assert(proxy.counters.inbound > 0 && proxy.counters.outbound > 0);
        proxy.break_matching(port);
        assert.equal((await next_line(child)).stopped, true);
    } finally {
        await stop_child(child);
        await proxy.close();
    }
}

async function tofu_topology(context: Context): Promise<void> {
    const fetch = fetch_process(context);
    await relayed_seed(context, fetch, { upstream: "always" }, "tofu");
    await relayed_seed(context, fetch, { learn_client: true, upstream: "always" }, "tofu");
}

async function free_port(): Promise<number> {
    const server = createServer();
    await new Promise<void>((done) => server.listen(0, "127.0.0.1", () => done()));
    const address = server.address();
    assert(address !== null && typeof address === "object");
    await new Promise<void>((done) => server.close(() => done()));
    return address.port;
}

async function late_proxy(context: Context, downloader: Engine): Promise<void> {
    const proxy = new Socks5UdpProxy();
    const child = spawn_seed(0, context);
    try {
        const address = String((await next_line(child)).address);
        await wait_for("direct seed recorded", async () =>
            context.tracker.seeds.includes(address) ? true : null
        );
        const port = await free_port();
        await require_proxy(downloader, port);
        const output = join(context.root, "late");
        const handle = await download(downloader, context.torrent, output);
        await delay(500);
        assert.equal(unwrap(await downloader.torrent_status(handle)).is_finished, false);
        await proxy.listen(port);
        await finished(downloader, handle, true);
        assert.deepEqual(await readFile(output), data);
        assert(proxy.counters.associations >= 1 && proxy.counters.inbound > 0);
        unwrap(await downloader.remove(handle));
    } finally {
        await stop_child(child);
        await proxy.close();
    }
}

async function wait_count(label: string, read: () => number, above: number): Promise<void> {
    await wait_for(label, async () => (read() > above ? true : null));
}

async function auto_seed_child(): Promise<void> {
    const values = process.argv.slice(4).filter((arg) => !arg.startsWith("--"));
    const [proxy_port, torrent_path, output_path, transport_name] = values;
    assert(proxy_port && torrent_path && output_path);
    const transport = transport_name === "auto" ? "auto" : "utp";
    const engine = await open_engine();
    await require_proxy(engine, Number(proxy_port));
    const torrent = new Uint8Array(await readFile(torrent_path));
    const hash = unwrap(unwrap(await module.create_inspector()).inspect(torrent)).info_hash;
    const handle = unwrap(
        await engine.start({
            magnet: `magnet:?xt=urn:btih:${hash}`,
            output_path,
            seed_after_download: {},
            timeout_ms: unlimited_ms,
            torrent,
            transport,
        })
    );
    await finished(engine, handle, false);
    process.stdout.write(`${JSON.stringify({ finished: true })}\n`);
    process.stdout.write(`${JSON.stringify({ address: await listening(engine, handle) })}\n`);
    for await (const line of createInterface({ input: process.stdin })) {
        if (line === "stop") {
            break;
        }
    }
    const uploaded = unwrap(await engine.snapshot(handle)).uploaded_bytes;
    process.stdout.write(`${JSON.stringify({ uploaded: uploaded.toString() })}\n`);
    unwrap(await engine.close());
}

function spawn_role(role: string, values: readonly string[]): Child {
    const child_process = spawn(runtime, [script, runtime, role, ...values, `--addon=${addon}`], {
        stdio: ["pipe", "pipe", "inherit"],
    });
    assert(child_process.stdout);
    const reader = createInterface({ input: child_process.stdout });
    return { lines: reader[Symbol.asyncIterator](), process: child_process };
}

async function auto_seed_relayed(
    context: Context,
    downloader: Engine,
    transport: "utp" | "auto"
): Promise<void> {
    const proxy = new Socks5UdpProxy({ learn_client: true });
    await proxy.listen();
    const child = spawn_seed(0, context);
    const output = join(context.root, `auto-relayed-${transport}`);
    const relayed = spawn_role("auto", [
        String(proxy.port),
        context.torrent_path,
        output,
        transport,
    ]);
    try {
        const direct = String((await next_line(child)).address);
        await wait_for("direct seed", async () =>
            context.tracker.seeds.includes(direct) ? true : null
        );
        assert.equal((await next_line(relayed)).finished, true);
        await stop_child(child);
        const external = String((await next_line(relayed)).address);
        const port = Number(external.split(":").at(-1));
        await wait_for("relayed auto seed recorded", async () =>
            context.tracker.seeds.includes(`127.0.0.1:${port}`) ? true : null
        );
        const again = join(context.root, `auto-again-${transport}`);
        const handle = await download(downloader, context.torrent, again);
        await finished(downloader, handle, false);
        assert.deepEqual(await readFile(again), data);
        unwrap(await downloader.remove(handle));
        relayed.process.stdin?.write("stop\n");
        const uploaded = BigInt(String((await next_line(relayed)).uploaded));
        assert(uploaded >= BigInt(data.length));
        assert(proxy.counters.inbound > 0);
    } finally {
        await stop_child(child);
        await stop_child(relayed);
        await proxy.close();
    }
}

async function refused_reannounce(context: Context, relayed: Engine): Promise<void> {
    const proxy = new Socks5UdpProxy();
    await proxy.listen();
    await require_proxy(relayed, proxy.port);
    try {
        const announced = context.tracker.announces;
        const handle = await download(relayed, context.torrent, join(context.root, "refused"));
        await wait_count("first announce", () => context.tracker.announces, announced);
        proxy.refusing = true;
        proxy.break_all();
        for (let round = 0; round < 2; round += 1) {
            await delay(1500);
            const { refused } = proxy.counters;
            unwrap(await relayed.reannounce(handle));
            await wait_count("refused re-association", () => proxy.counters.refused, refused);
        }
        proxy.refusing = false;
        const before = context.tracker.announces;
        unwrap(await relayed.reannounce(handle));
        await wait_count("announce after recovery", () => context.tracker.announces, before);
        unwrap(await relayed.remove(handle));
    } finally {
        await proxy.close();
    }
}

async function late_literal_peers(
    context: Context,
    relayed: Engine,
    manual: boolean
): Promise<void> {
    const proxy = new Socks5UdpProxy();
    const child = spawn_seed(0, context);
    const port = await free_port();
    await require_proxy(relayed, port);
    try {
        const address = String((await next_line(child)).address).replace("0.0.0.0", "127.0.0.1");
        const hash = unwrap(
            unwrap(await module.create_inspector()).inspect(context.torrent)
        ).info_hash;
        const output = join(context.root, manual ? "late-manual" : "late-xpe");
        const handle = unwrap(
            await relayed.start({
                magnet: `magnet:?xt=urn:btih:${hash}${manual ? "" : `&x.pe=${address}`}`,
                output_path: output,
                timeout_ms: unlimited_ms,
                transport: "utp",
            })
        );
        if (manual) {
            unwrap(await relayed.connect_peer(handle, address));
        }
        await delay(8000);
        assert.equal(unwrap(await relayed.torrent_status(handle)).is_finished, false);
        await proxy.listen(port);
        await finished(relayed, handle, false);
        assert.deepEqual(await readFile(output), data);
        assert(proxy.counters.inbound > 0);
        unwrap(await relayed.remove(handle));
    } finally {
        await stop_child(child);
        await proxy.close();
    }
}

async function dht_association(engine: Engine, state: "up" | "retrying") {
    return await wait_for(`DHT association ${state}`, async () => {
        const snapshot = unwrap(await engine.dht_snapshot());
        return snapshot.proxy_association === state ? snapshot : null;
    });
}

async function proxy_alert(engine: Engine, alerts: Alert[], state: "up" | "retrying") {
    await wait_for(`DHT socks5 alert ${state}`, async () => {
        alerts.push(...unwrap(await engine.pop_alerts()).alerts);
        const found = alerts.find(
            (alert) =>
                alert.type === "socks5" &&
                alert.source === "dht" &&
                alert.proxy_association === state
        );
        return found ?? null;
    });
}

async function dht_reassociation(engine: Engine): Promise<void> {
    const proxy = new Socks5UdpProxy();
    await proxy.listen();
    proxy.refusing = true;
    try {
        unwrap(
            await engine.apply_settings({
                enable_dht: true,
                enable_lsd: false,
                proxy_hostname: "127.0.0.1",
                proxy_port: proxy.port,
                proxy_type: "socks5",
                zt_proxy_dht: true,
                zt_proxy_require: true,
                zt_proxy_udp_associate: true,
            })
        );
        const alerts: Alert[] = [];
        await engine.pop_alerts();
        const started = unwrap(
            await engine.dht_start({ bootstrap: "127.0.0.1:9", listen_address: "127.0.0.1:0" })
        );
        assert.equal(started.phase, "listening");
        await wait_count("refused DHT associate retried", () => proxy.counters.refused, 1);
        assert.equal(proxy.counters.outbound, 0);
        const refused = await dht_association(engine, "retrying");
        assert.notEqual(refused.proxy_last_error, null);
        assert(refused.proxy_retries >= 2);
        await proxy_alert(engine, alerts, "retrying");
        proxy.refusing = false;
        await wait_count("DHT associate", () => proxy.counters.associations, 0);
        await dht_association(engine, "up");
        await proxy_alert(engine, alerts, "up");
        await wait_count("DHT traffic through relay", () => proxy.counters.outbound, 0);
        const { outbound } = proxy.counters;
        proxy.break_all();
        await wait_count("DHT re-associate", () => proxy.counters.associations, 1);
        await wait_count("DHT traffic after loss", () => proxy.counters.outbound, outbound);
        unwrap(await engine.dht_stop());
        unwrap(await engine.apply_settings({ enable_dht: false }));
    } finally {
        await proxy.close();
    }
}

async function parent(): Promise<void> {
    const root = await mkdtemp(join(tmpdir(), `zt-proxy-seed-${runtime}-`));
    const tracker = await recording_tracker();
    const downloader = await open_engine();
    try {
        const source = join(root, "data");
        await writeFile(source, data);
        const url = `udp://127.0.0.1:${tracker.socket.address().port}/announce`;
        const torrent = torrent_for(url);
        const torrent_path = join(root, "data.torrent");
        await writeFile(torrent_path, torrent);
        const context: Context = { root, source, torrent, torrent_path, tracker };
        await relayed_seed(context, in_process(downloader, torrent));
        await relayed_seed(
            context,
            in_process(downloader, torrent),
            { learn_client: true, upstream: "except_callers" },
            "utp-only"
        );
        await tofu_topology(context);
        const auto_tracker = await recording_tracker();
        try {
            const auto_url = `udp://127.0.0.1:${auto_tracker.socket.address().port}/announce`;
            const auto_torrent = torrent_for(auto_url, "auto");
            const auto_path = join(root, "auto.torrent");
            await writeFile(auto_path, auto_torrent);
            const auto_context = {
                ...context,
                torrent: auto_torrent,
                torrent_path: auto_path,
                tracker: auto_tracker,
            };
            await auto_seed_relayed(auto_context, downloader, "utp");
            auto_tracker.seeds.length = 0;
            await auto_seed_relayed(auto_context, downloader, "auto");
        } finally {
            auto_tracker.socket.close();
        }
        await refused_reannounce(context, downloader);
        await late_literal_peers(context, downloader, false);
        await late_literal_peers(context, downloader, true);
        await dht_reassociation(downloader);
        await late_proxy(context, downloader);
        console.log(`SDK SOCKS5 relayed seeding ${runtime}: passed`);
    } finally {
        unwrap(await downloader.close());
        tracker.socket.close();
        await rm(root, { force: true, recursive: true });
    }
}

const roles: Record<string, () => Promise<void>> = {
    auto: auto_seed_child,
    fetch: fetch_child,
    seed: seed_child,
};
await (roles[role] ?? parent)();
