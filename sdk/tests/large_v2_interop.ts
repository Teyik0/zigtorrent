import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createReadStream } from "node:fs";
import { chmod, copyFile, mkdir, mkdtemp, open, rm, stat, writeFile } from "node:fs/promises";
import { connect, createServer, type Server, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { block_bytes, digest, type Fixture, fill, type Tree, tree } from "./large_v2_fixture.ts";
import { finish, materialize, type Remote, remote } from "./large_v2_remote.ts";
import { unwrap } from "./unwrap.ts";
import { bounded, stop } from "./v2_peer_fixture.ts";

const log_bytes_max = 65_536;
const version_pattern = /^libtorrent: 2\.1\.2\.0$/mu;
const metadata_pattern = /^metadata: 1$/mu;
const hybrid_pattern = /^hybrid: 1$/mu;
const address_pattern = /^listening: (?<address>127\.0\.0\.1:\d+)$/mu;
type Options = {
    size: number;
    hybrid: boolean;
    direction: "download" | "seed" | "btmh" | "btih" | "download-v1" | "seed-v1";
    layout: "single" | "multi";
};
type Exit = { code: number | null; signal: NodeJS.Signals | null };

function reference(binary: string, args: string[], directory: string) {
    const child = spawn(binary, args, { cwd: directory, stdio: ["pipe", "pipe", "pipe"] });
    let stdout = "";
    let stderr = "";
    let failure: Error | null = null;
    let resolve_ready: ((value: string) => void) | undefined;
    let reject_ready: ((cause: unknown) => void) | undefined;
    const ready = new Promise<string>((resolve, reject) => {
        resolve_ready = resolve;
        reject_ready = reject;
    });
    ready.catch(() => undefined);
    const fail = (cause: Error) => {
        failure ??= cause;
        reject_ready?.(failure);
        child.kill("SIGTERM");
    };
    child.once("error", fail);
    child.stdin.on("error", (cause) => {
        if (child.exitCode === null && child.signalCode === null) {
            fail(cause);
        }
    });
    child.stdout.on("data", (bytes: Buffer) => {
        if (Buffer.byteLength(stdout) + bytes.length > log_bytes_max) {
            fail(new Error("ReferenceStdoutLimit"));
            return;
        }
        stdout += bytes.toString();
        const address = address_pattern.exec(stdout)?.groups?.address;
        if (address) {
            resolve_ready?.(address);
        }
    });
    child.stderr.on("data", (bytes: Buffer) => {
        if (Buffer.byteLength(stderr) + bytes.length > log_bytes_max) {
            fail(new Error("ReferenceStderrLimit"));
            return;
        }
        stderr += bytes.toString();
    });
    const closed = new Promise<Exit>((resolve) => {
        child.once("close", (code, signal) => {
            reject_ready?.(failure ?? new Error(`ReferenceClosed:${code}:${signal}:${stderr}`));
            resolve({ code, signal });
        });
    });
    return { child, closed, failure: () => failure, output: () => ({ stderr, stdout }), ready };
}
type Reference = ReturnType<typeof reference>;

function alive(value: Reference): boolean {
    return value.child.exitCode === null && value.child.signalCode === null;
}
async function terminate(value: Reference): Promise<void> {
    if (alive(value)) {
        value.child.kill("SIGTERM");
    }
    try {
        await bounded(value.closed, 1500);
    } catch {
        value.child.kill("SIGKILL");
        await bounded(value.closed, 2000);
    }
}
function successful(value: Reference, exit: Exit): void {
    assert.equal(value.failure(), null, value.failure()?.message ?? "ReferenceFailure");
    assert.equal(exit.code, 0, JSON.stringify(value.output()));
    assert.equal(exit.signal, null);
    assert.match(value.output().stderr, version_pattern);
}
async function stop_seeder(value: Reference): Promise<void> {
    await bounded(
        new Promise<void>((resolve_write, reject) => {
            value.child.stdin.write("stop\n", (cause) => {
                if (cause) {
                    reject(cause);
                } else {
                    resolve_write();
                }
            });
        }),
        1000
    );
    successful(value, await bounded(value.closed, 2000));
}
async function terminal(
    engine: Engine,
    handle: number,
    seeding = false
): Promise<TransferSnapshot> {
    for (const finish_ms = performance.now() + 16_000; performance.now() < finish_ms; ) {
        const snapshot = unwrap(await bounded(engine.snapshot(handle), 2000));
        assert.notEqual(snapshot.state, "failed", JSON.stringify(snapshot.error));
        if (
            seeding ? snapshot.listening && snapshot.bound_address : snapshot.state === "complete"
        ) {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("LargeV2InteropSnapshotDeadline");
}
async function compare(peer: Remote, directory: string): Promise<void> {
    const actual = Buffer.alloc(block_bytes);
    const expected = Buffer.alloc(block_bytes);
    for (const [index, name] of ["a", "nested/c", "nested/empty"].entries()) {
        const tree = peer.data.trees[index];
        const file = await open(join(directory, name), "r");
        try {
            assert.equal((await file.stat()).size, tree?.length ?? 0);
            for (let offset = 0; tree && offset < tree.length; offset += block_bytes) {
                const length = Math.min(block_bytes, tree.length - offset);
                assert.equal((await file.read(actual, 0, length, offset)).bytesRead, length);
                fill(expected.subarray(0, length), tree.offset + offset);
                assert.deepEqual(actual.subarray(0, length), expected.subarray(0, length));
            }
        } finally {
            await file.close();
        }
    }
}
function joined_tree(first: Tree, tail: Tree): Tree {
    const depth = first.depth + 1;
    const width = first.width * 2;
    const nodes = Buffer.alloc(width * 64);
    assert(nodes.length <= 524_288);
    first.nodes.subarray(first.width * 32, first.width * 64).copy(nodes, width * 32);
    const real_tail = Math.ceil(tail.length / block_bytes);
    tail.nodes
        .subarray(tail.width * 32, (tail.width + real_tail) * 32)
        .copy(nodes, (width + first.width) * 32);
    for (let index = width - 1; index > 0; index -= 1) {
        digest(nodes.subarray(index * 64, index * 64 + 64)).copy(nodes, index * 32);
    }
    return {
        depth,
        length: first.length + tail.length,
        nodes,
        offset: 0,
        root: Buffer.from(nodes.subarray(32, 64)),
        width,
    };
}
function padded_root(value: Tree, height: number): Buffer {
    let { root } = value;
    let zeros: Buffer = Buffer.alloc(32);
    for (let level = 0; level < height; level += 1) {
        if (level >= value.depth) {
            root = digest(Buffer.concat([root, zeros]));
        }
        zeros = digest(Buffer.concat([zeros, zeros]));
    }
    return root;
}
function sha1_range(length: number, offset: number, padding: number): Buffer {
    const hash = createHash("sha1");
    const block = Buffer.alloc(block_bytes);
    for (let begin = 0; begin < length; begin += block_bytes) {
        const bytes = block.subarray(0, Math.min(block_bytes, length - begin));
        fill(bytes, offset + begin);
        hash.update(bytes);
    }
    block.fill(0);
    for (let begin = 0; begin < padding; begin += block_bytes) {
        hash.update(block.subarray(0, Math.min(block_bytes, padding - begin)));
    }
    return hash.digest();
}
function file_entry(value: Tree): Buffer {
    return Buffer.concat([
        Buffer.from(`d0:d6:lengthi${value.length}e11:pieces root32:`),
        value.root,
        Buffer.from("ee"),
    ]);
}
function layered_fixture(original: Fixture): Fixture {
    const { piece_bytes } = original;
    const first = tree(piece_bytes, 0);
    const tail = tree(32_769, piece_bytes);
    const a = joined_tree(first, tail);
    const c = tree(32_769, a.length);
    const final_root = padded_root(tail, first.depth);
    assert.deepEqual(a.root, digest(Buffer.concat([first.root, final_root])));
    const hybrid = original.hash_v1 !== null;
    const files =
        `5:filesld6:lengthi${a.length}e4:pathl1:aee` +
        `d4:attr1:p6:lengthi${piece_bytes - tail.length}e4:pathl4:.pad` +
        `${`${piece_bytes - tail.length}`.length}:${piece_bytes - tail.length}ee` +
        "d6:lengthi32769e4:pathl6:nested1:ceed6:lengthi0e4:pathl6:nested5:emptyeee";
    const hashes = hybrid
        ? Buffer.concat([
              sha1_range(piece_bytes, 0, 0),
              sha1_range(tail.length, piece_bytes, piece_bytes - tail.length),
              sha1_range(c.length, c.offset, 0),
          ])
        : Buffer.alloc(0);
    const info = Buffer.concat([
        Buffer.from("d9:file treed1:a"),
        file_entry(a),
        Buffer.from("6:nestedd1:c"),
        file_entry(c),
        Buffer.from("5:emptyd0:d6:lengthi0eeeee"),
        Buffer.from(hybrid ? files : ""),
        Buffer.from(`12:meta versioni2e4:name5:large12:piece lengthi${piece_bytes}e`),
        ...(hybrid ? [Buffer.from("6:pieces60:"), hashes] : []),
        Buffer.from("e"),
    ]);
    const torrent = Buffer.concat([
        Buffer.from("d4:info"),
        info,
        Buffer.from("12:piece layersd32:"),
        a.root,
        Buffer.from("64:"),
        first.root,
        final_root,
        Buffer.from("ee"),
    ]);
    return {
        hash: digest(info),
        hash_v1: hybrid ? createHash("sha1").update(info).digest() : null,
        info,
        piece_bytes,
        torrent,
        total_bytes: a.length + c.length,
        trees: [a, c],
    };
}

async function prepare(options: Options): Promise<Remote> {
    const peer = await remote(options.size, options.hybrid);
    try {
        await finish(peer);
        if (options.layout === "multi") {
            peer.data = layered_fixture(peer.data);
        }
        await materialize(peer);
        await writeFile(join(peer.directory, "large.torrent"), peer.data.torrent);
        return peer;
    } catch (cause) {
        await stop(peer);
        throw cause;
    }
}
async function start_download(
    engine: Engine,
    peer: Remote,
    address: string,
    output_path: string,
    direction: Options["direction"]
): Promise<number> {
    if (direction === "download" || direction === "download-v1") {
        return unwrap(
            await bounded(
                engine.start_v2({
                    output_path,
                    peer_address: address,
                    timeout_ms: 15_000,
                    torrent: new Uint8Array(peer.data.torrent),
                }),
                5000
            )
        );
    }
    assert(direction === "btmh" || (direction === "btih" && peer.data.hash_v1));
    const topic =
        direction === "btmh"
            ? `btmh:1220${peer.data.hash.toString("hex")}`
            : `btih:${peer.data.hash_v1?.toString("hex")}`;
    return unwrap(
        await bounded(
            engine.start({
                magnet: `magnet:?xt=urn:${topic}&x.pe=${encodeURIComponent(address)}`,
                output_path,
                peer_timeout_ms: 3000,
                source_timeout_ms: 3000,
                timeout_ms: 15_000,
            }),
            5000
        )
    );
}

async function download(engine: Engine, binary: string, peer: Remote, options: Options) {
    const path = join(peer.directory, "large.torrent");
    const source = join(peer.directory, "download");
    const args = peer.hybrid ? ["hybrid", path, source] : [path, source];
    const server = reference(binary, args, peer.directory);
    let handle: number | undefined;
    let gate: Awaited<ReturnType<typeof sha1_gate>> | undefined;
    try {
        let address = await bounded(server.ready, 5000);
        if (options.direction === "download-v1") {
            gate = await sha1_gate(address, peer);
            address = `127.0.0.1:${gate.port}`;
        }
        const output_path = join(peer.directory, "sdk-download");
        await assert.rejects(stat(output_path), { code: "ENOENT" });
        handle = await start_download(engine, peer, address, output_path, options.direction);
        const result = await terminal(engine, handle);
        assert.equal(result.verified_bytes, BigInt(peer.data.total_bytes));
        assert.equal(result.written_bytes, BigInt(peer.data.total_bytes));
        assert.equal(result.total_bytes, BigInt(peer.data.total_bytes));
        const metadata = unwrap(await bounded(engine.metadata(handle), 2000));
        assert.equal(metadata.meta_version, 2);
        assert.equal(metadata.piece_length_bytes, BigInt(peer.data.piece_bytes));
        assert.equal(metadata.info_hash, peer.data.hash.toString("hex"));
        await compare(peer, output_path);
        await assert.rejects(stat(join(output_path, ".pad")), { code: "ENOENT" });
        await stop_seeder(server);
        assert(result.received_bytes !== null);
        const wire = gate?.result();
        return { ...server.output(), received_bytes: result.received_bytes.toString(), wire };
    } finally {
        try {
            if (handle !== undefined) {
                unwrap(await bounded(engine.remove(handle), 5000));
            }
        } finally {
            try {
                await gate?.close();
            } finally {
                await terminate(server);
            }
        }
    }
}
type HashRecord = {
    type: number;
    base_layer: number;
    index: number;
    length: number;
    proof_layers: number;
};
type WireStats = {
    frames: number;
    hashes: number;
    metadata: number;
    bytes: number;
    pieces: number;
    info_hash: string | null;
    peer_id: string | null;
    hash_messages: HashRecord[];
};
const metadata_request = Buffer.from("8:msg_typei0e");
const metadata_response = Buffer.from("8:msg_typei1e");
class WireObserver {
    readonly stats: WireStats = {
        bytes: 0,
        frames: 0,
        hash_messages: [],
        hashes: 0,
        info_hash: null,
        metadata: 0,
        peer_id: null,
        pieces: 0,
    };
    readonly hello = Buffer.alloc(68);
    readonly header = Buffer.alloc(64);
    readonly prefix = Buffer.alloc(4);
    readonly response: boolean;
    handshake = 68;
    prefix_used = 0;
    header_used = 0;
    remaining = 0;

    constructor(response: boolean) {
        this.response = response;
    }

    feed(bytes: Buffer): void {
        assert(bytes.length <= 65_536);
        this.stats.bytes += bytes.length;
        assert(this.stats.bytes <= 144 * 1024 * 1024);
        let cursor = 0;
        while (cursor < bytes.length) {
            if (this.handshake > 0) {
                const count = Math.min(this.handshake, bytes.length - cursor);
                bytes.copy(this.hello, 68 - this.handshake, cursor, cursor + count);
                this.handshake -= count;
                cursor += count;
                if (this.handshake === 0) {
                    this.record_handshake();
                }
            } else if (this.prefix_used < 4) {
                const count = Math.min(4 - this.prefix_used, bytes.length - cursor);
                bytes.copy(this.prefix, this.prefix_used, cursor, cursor + count);
                this.prefix_used += count;
                cursor += count;
                if (this.prefix_used === 4) {
                    this.remaining = this.prefix.readUInt32BE();
                    assert(this.remaining <= 65_536);
                    this.header_used = 0;
                    if (this.remaining === 0) {
                        this.prefix_used = 0;
                    }
                }
            } else {
                const count = Math.min(this.remaining, bytes.length - cursor);
                const copied = Math.min(count, this.header.length - this.header_used);
                bytes.copy(this.header, this.header_used, cursor, cursor + copied);
                this.header_used += copied;
                cursor += count;
                this.remaining -= count;
                if (this.remaining === 0) {
                    this.record();
                    this.prefix_used = 0;
                }
            }
        }
    }

    record_handshake(): void {
        assert.equal(this.hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        this.stats.info_hash = this.hello.subarray(28, 48).toString("hex");
        this.stats.peer_id = this.hello.subarray(48, 68).toString("hex");
    }

    record(): void {
        this.stats.frames += 1;
        const [id] = this.header;
        if (id === 7) {
            this.stats.pieces += 1;
        }
        if (id === (this.response ? 22 : 21)) {
            this.stats.hashes += 1;
            assert(this.stats.hashes <= 64 && this.header_used >= 49);
            this.stats.hash_messages.push({
                base_layer: this.header.readUInt32BE(33),
                index: this.header.readUInt32BE(37),
                length: this.header.readUInt32BE(41),
                proof_layers: this.header.readUInt32BE(45),
                type: id,
            });
        }
        const marker = this.response ? metadata_response : metadata_request;
        if (
            id === 20 &&
            this.header_used > 2 &&
            this.header[1] !== 0 &&
            this.header.subarray(2, this.header_used).includes(marker)
        ) {
            this.stats.metadata += 1;
        }
    }
}
async function listen_relay(server: Server, sockets: Set<Socket>): Promise<void> {
    const controller = new AbortController();
    try {
        await bounded(
            new Promise<void>((ready, reject) => {
                server.once("error", reject);
                server.listen({ host: "127.0.0.1", port: 0, signal: controller.signal }, ready);
            }),
            2000
        );
    } catch (cause) {
        controller.abort();
        for (const socket of sockets) {
            socket.destroy();
        }
        await bounded(new Promise<void>((closed) => server.close(() => closed())), 2000);
        throw cause;
    }
}

async function relay(address: string) {
    const port = Number(address.slice(address.lastIndexOf(":") + 1));
    assert(Number.isInteger(port) && port > 0 && port <= 65_535);
    const incoming = new WireObserver(false);
    const outgoing = new WireObserver(true);
    const sockets = new Set<Socket>();
    let failure: Error | null = null;
    let connections = 0;
    let closing = false;
    const fail = (cause: unknown) => {
        if (!closing) {
            failure ??= cause instanceof Error ? cause : new Error("RelayFailure");
        }
        for (const socket of sockets) {
            socket.destroy();
        }
    };
    const observe = (socket: Socket, observer: WireObserver) => {
        sockets.add(socket);
        socket.on("close", () => sockets.delete(socket));
        socket.on("error", fail);
        socket.on("data", (bytes: Buffer) => {
            try {
                observer.feed(bytes);
            } catch (cause) {
                fail(cause);
            }
        });
    };
    const server = createServer({ highWaterMark: block_bytes }, (socket) => {
        connections += 1;
        if (connections > 1) {
            socket.destroy();
            fail(new Error("ReferenceUnexpectedReconnect"));
            return;
        }
        const upstream = connect({ host: "127.0.0.1", port });
        observe(socket, incoming);
        observe(upstream, outgoing);
        socket.pipe(upstream);
        upstream.pipe(socket);
    });
    server.on("error", fail);
    await listen_relay(server, sockets);
    const endpoint = server.address();
    assert(endpoint && typeof endpoint !== "string");
    return {
        close: async () => {
            closing = true;
            for (const socket of sockets) {
                socket.destroy();
            }
            await bounded(new Promise<void>((closed) => server.close(() => closed())), 2000);
        },
        port: `${endpoint.port}`,
        result: () => {
            assert.equal(failure, null, failure?.message ?? "RelayFailure");
            return { connections, from_sdk: outgoing.stats, to_sdk: incoming.stats };
        },
    };
}

type Attempt = { client: WireObserver; server: WireObserver; refused: boolean | null };
class Sha1Gate {
    readonly sockets = new Set<Socket>();
    readonly attempts: Attempt[] = [];
    readonly target_port: number;
    readonly sha1: string;
    readonly sha256: string;
    failure: Error | null = null;
    closing: boolean;

    constructor(address: string, peer: Remote) {
        this.closing = false;
        assert(address.startsWith("127.0.0.1:") && peer.data.hash_v1);
        this.target_port = Number(address.slice(address.lastIndexOf(":") + 1));
        assert(
            Number.isInteger(this.target_port) && this.target_port > 0 && this.target_port <= 65_535
        );
        this.sha1 = peer.data.hash_v1.toString("hex");
        this.sha256 = peer.data.hash.subarray(0, 20).toString("hex");
        assert.notEqual(this.sha1, this.sha256);
    }

    close_sockets(): void {
        this.closing = true;
        for (const socket of this.sockets) {
            socket.destroy();
        }
    }

    fail(cause: unknown): void {
        if (!this.closing) {
            this.failure ??= cause instanceof Error ? cause : new Error("Sha1GateFailure");
        }
        for (const socket of this.sockets) {
            socket.destroy();
        }
    }

    track(socket: Socket): void {
        this.sockets.add(socket);
        socket.on("error", (cause) => this.fail(cause));
        socket.on("close", () => this.sockets.delete(socket));
    }

    feed(observer: WireObserver, bytes: Buffer): void {
        try {
            observer.feed(bytes);
        } catch (cause) {
            this.fail(cause);
        }
    }

    admit(socket: Socket): void {
        if (this.attempts.length >= 2 || this.sockets.size >= 4) {
            socket.destroy();
            this.fail(new Error("Sha1GateAttemptsLimit"));
            return;
        }
        this.track(socket);
        const attempt: Attempt = {
            client: new WireObserver(false),
            refused: null,
            server: new WireObserver(true),
        };
        this.attempts.push(attempt);
        const prelude = (bytes: Buffer) => {
            const before = attempt.client.handshake;
            this.feed(attempt.client, bytes);
            if (this.failure || attempt.client.handshake !== 0) {
                return;
            }
            socket.pause();
            socket.removeListener("data", prelude);
            const hash = attempt.client.stats.info_hash;
            if (hash === this.sha256) {
                attempt.refused = true;
                socket.destroy();
            } else if (hash === this.sha1) {
                attempt.refused = false;
                this.forward(socket, attempt, bytes.subarray(Math.min(before, bytes.length)));
            } else {
                this.fail(new Error(`Sha1GateUnexpectedInfoHash:${hash}`));
            }
        };
        socket.on("data", prelude);
    }

    forward(socket: Socket, attempt: Attempt, extra: Buffer): void {
        const upstream = connect({ host: "127.0.0.1", port: this.target_port });
        this.track(upstream);
        upstream.on("data", (bytes: Buffer) => this.feed(attempt.server, bytes));
        socket.on("data", (bytes: Buffer) => this.feed(attempt.client, bytes));
        upstream.pipe(socket);
        const prefix = Buffer.concat([attempt.client.hello, extra]);
        upstream.once("connect", () => {
            const begin = () => {
                socket.pipe(upstream);
                socket.resume();
            };
            if (upstream.write(prefix)) {
                begin();
            } else {
                upstream.once("drain", begin);
            }
        });
    }

    result() {
        assert.equal(this.failure, null, this.failure?.message ?? "Sha1GateFailure");
        assert.equal(this.attempts.length, 2);
        const [refused, accepted] = this.attempts;
        assert(refused && accepted);
        assert.equal(refused.refused, true);
        assert.equal(refused.client.stats.info_hash, this.sha256);
        assert.equal(refused.client.stats.bytes, 68);
        assert.equal(refused.client.stats.frames, 0);
        assert.equal(refused.server.stats.bytes, 0);
        assert.equal(accepted.refused, false);
        assert.equal(accepted.client.stats.info_hash, this.sha1);
        assert.equal(accepted.server.stats.info_hash, this.sha1);
        assert.equal(accepted.client.stats.metadata, 0);
        assert.equal(accepted.server.stats.metadata, 0);
        assert.equal(refused.client.stats.peer_id, accepted.client.stats.peer_id);
        assert(accepted.server.stats.pieces > 0);
        return this.attempts.map((attempt) => ({
            client_to_server: attempt.client.stats,
            refused: attempt.refused,
            server_to_client: attempt.server.stats,
        }));
    }
}
async function sha1_gate(address: string, peer: Remote) {
    const gate = new Sha1Gate(address, peer);
    const server = createServer({ highWaterMark: block_bytes }, (socket) => gate.admit(socket));
    server.on("error", (cause) => gate.fail(cause));
    await listen_relay(server, gate.sockets);
    const endpoint = server.address();
    assert(endpoint && typeof endpoint !== "string");
    return {
        close: async () => {
            gate.close_sockets();
            await bounded(new Promise<void>((closed) => server.close(() => closed())), 2000);
        },
        port: `${endpoint.port}`,
        result: () => gate.result(),
    };
}

async function seed(engine: Engine, binary: string, peer: Remote, options: Options) {
    const handle = unwrap(
        await bounded(
            engine.start_seed({
                announce_trackers: false,
                listen_address: "127.0.0.1:0",
                peer_timeout_ms: 15_000,
                source_path: join(peer.directory, "download"),
                torrent: new Uint8Array(peer.data.torrent),
            }),
            5000
        )
    );
    let client: Reference | undefined;
    let observer: Awaited<ReturnType<typeof relay>> | undefined;
    try {
        const ready = await terminal(engine, handle, true);
        assert(ready.bound_address);
        observer = await relay(ready.bound_address);
        const { port } = observer;
        const target = join(peer.directory, "reference-download");
        await mkdir(target);
        let command = peer.hybrid ? "download-hybrid" : "download";
        if (options.direction === "seed-v1") {
            command = "download-hybrid-v1";
        }
        client = reference(
            binary,
            [command, join(peer.directory, "large.torrent"), target, port],
            peer.directory
        );
        successful(client, await bounded(client.closed, 18_000));
        assert.match(client.output().stdout, metadata_pattern);
        if (peer.hybrid) {
            assert.match(client.output().stdout, hybrid_pattern);
        }
        await compare(peer, join(target, "large"));
        const completed = unwrap(await bounded(engine.snapshot(handle), 2000));
        assert.notEqual(completed.state, "failed", JSON.stringify(completed.error));
        assert(completed.uploaded_bytes >= BigInt(peer.data.total_bytes));
        const wire = observer.result();
        assert(wire.to_sdk.metadata > 0 && wire.from_sdk.metadata > 0);
        if (options.direction === "seed-v1") {
            assert(peer.data.hash_v1);
            const expected = peer.data.hash_v1.toString("hex");
            assert.equal(wire.to_sdk.info_hash, expected);
            assert.equal(wire.from_sdk.info_hash, expected);
            assert(wire.from_sdk.pieces > 0);
        } else if (peer.data.trees[0].length > peer.data.piece_bytes) {
            assert(wire.to_sdk.hashes > 0 && wire.from_sdk.hashes > 0, JSON.stringify(wire));
        }
        return { ...client.output(), uploaded_bytes: completed.uploaded_bytes.toString(), wire };
    } finally {
        try {
            if (client) {
                await terminate(client);
            }
        } finally {
            try {
                await observer?.close();
            } finally {
                unwrap(await bounded(engine.remove(handle), 5000));
            }
        }
    }
}
function argument(name: string, fallback: string): string {
    return (
        process.argv.find((value) => value.startsWith(`--${name}=`))?.slice(name.length + 3) ??
        fallback
    );
}
function selected(): Options[] {
    const size = argument("size", "all");
    const route = argument("case", "all");
    const direction = argument("direction", "all");
    const layout = argument("layout", "multi");
    assert(["all", "4", "64"].includes(size));
    assert(["all", "pure", "hybrid"].includes(route));
    assert(
        ["all", "download", "seed", "btmh", "btih", "download-v1", "seed-v1", "wire-v1"].includes(
            direction
        )
    );
    assert(layout === "single" || layout === "multi");
    const options: Options[] = [];
    const modes =
        direction === "wire-v1" || direction.endsWith("-v1")
            ? (["download-v1", "seed-v1"] as const)
            : (["download", "seed", "btmh", "btih"] as const);
    for (const value of [4, 64]) {
        for (const hybrid of [false, true]) {
            for (const mode of modes) {
                if (
                    (size === "all" || value === Number(size)) &&
                    (route === "all" || hybrid === (route === "hybrid")) &&
                    (direction === "all" || direction === "wire-v1" || mode === direction) &&
                    (!(mode === "btih" || mode.endsWith("-v1")) || hybrid)
                ) {
                    options.push({ direction: mode, hybrid, layout, size: value });
                }
            }
        }
    }
    assert(options.length > 0, "UnknownLargeV2InteropScenario");
    return options;
}
async function digest_file(path: string): Promise<string> {
    assert((await stat(path)).size <= 128 * 1024 * 1024);
    const hash = createHash("sha256");
    for await (const bytes of createReadStream(path, { highWaterMark: block_bytes })) {
        hash.update(bytes);
    }
    return hash.digest("hex");
}
async function artifacts(directory: string) {
    const original_addon = resolve(
        argument(
            "addon",
            fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
        )
    );
    const original_reference = resolve(argument("reference", "/tmp/zt-large-v2-libtorrent"));
    const addon = join(directory, "zigtorrent.node");
    const binary = join(directory, "libtorrent-reference");
    const bundle = join(directory, "sdk-node.mjs");
    const original_bundle = fileURLToPath(new URL("../dist/node.js", import.meta.url));
    await Promise.all([
        copyFile(original_addon, addon),
        copyFile(original_reference, binary),
        copyFile(original_bundle, bundle),
    ]);
    await chmod(binary, 0o700);
    const [addon_sha256, reference_sha256, sdk_sha256, source_sha256] = await Promise.all(
        [
            addon,
            binary,
            bundle,
            fileURLToPath(new URL("../../tests/reference/v2_libtorrent.cc", import.meta.url)),
        ].map(digest_file)
    );
    return {
        addon,
        artifact_hashes: { addon_sha256, reference_sha256, sdk_sha256, source_sha256 },
        binary,
        bundle,
        original_addon,
        original_reference,
    };
}
async function main(): Promise<void> {
    assert(!process.versions.bun, "Run this Node-API interoperability test under Node.js");
    const directory = await mkdtemp(join(tmpdir(), "zt-large-v2-interop-"));
    let engine: Engine | undefined;
    try {
        const frozen = await artifacts(directory);
        const { addon, binary, bundle } = frozen;
        const binding: Pick<typeof import("../src/node/index.ts"), "create_native_engine"> =
            await import(pathToFileURL(bundle).href);
        engine = unwrap(
            await bounded(binding.create_native_engine(addon, { network_autostart: false }), 5000)
        );
        assert(engine);
        process.stdout.write(
            `${JSON.stringify({
                artifact_hashes: frozen.artifact_hashes,
                node: process.version,
                original_addon: frozen.original_addon,
                original_reference: frozen.original_reference,
                reference: "libtorrent 2.1.2.0 TCP only",
            })}\n`
        );
        for (const options of selected()) {
            const peer = await prepare(options);
            try {
                const result =
                    options.direction === "seed" || options.direction === "seed-v1"
                        ? await seed(engine, binary, peer, options)
                        : await download(engine, binary, peer, options);
                process.stdout.write(
                    `${JSON.stringify({ ...options, ...result, status: "passed" })}\n`
                );
            } finally {
                await stop(peer);
            }
        }
    } finally {
        try {
            if (engine) {
                unwrap(await bounded(engine.close(), 5000));
            }
        } finally {
            await rm(directory, { force: true, recursive: true });
        }
    }
}
await main();
