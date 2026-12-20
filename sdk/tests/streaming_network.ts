import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { is_data_handshake } from "./data_handshake.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";

const metadata_not_ready = /MetadataNotReady/u;
const range_not_ready = /RangeNotReady/u;
const storage_closed = /StorageNotReady/u;
const stale_handle = /InvalidTransferHandle/u;
const engine_closed = /EngineClosed/u;
const tail_range = { file_index: 3, length_bytes: 512, offset_bytes: 100n };
const piece_bytes = 32_768;
const data = Buffer.from(Array.from({ length: piece_bytes * 5 }, (_, index) => index % 251));
const hashes = Buffer.concat(
    Array.from({ length: 5 }, (_, index) =>
        createHash("sha1")
            .update(data.subarray(index * piece_bytes, (index + 1) * piece_bytes))
            .digest()
    )
);
const info = Buffer.concat([
    Buffer.from("d5:filesld6:lengthi5000e4:pathl1:aeed6:lengthi126072e4:pathl6:nested1:bee"),
    Buffer.from("d6:lengthi0e4:pathl5:emptyeed6:lengthi32768e4:pathl4:taileee"),
    Buffer.from("4:name6:stream12:piece lengthi32768e6:pieces100:"),
    hashes,
    Buffer.from("e"),
]);
const info_hash = createHash("sha1").update(info).digest();
const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);

function frame(payload: Uint8Array): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.byteLength);
    return Buffer.concat([header, payload]);
}

type Connection = { metadata: boolean; hello: boolean; pending: Buffer; requests: number[] };
type Held = { socket: Socket; connection: Connection; payload: Buffer };

function is_plaintext_hello(input: Buffer): boolean {
    return input.subarray(0, 20).toString("latin1") === "\x13BitTorrent protocol";
}

class Peer {
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly connections: Connection[] = [];
    metadata_requests = 0;
    readonly failures: unknown[] = [];
    readonly blocked_pieces = new Set([0, 1, 4]);
    readonly held_data: Held[] = [];
    readonly held_metadata: Held[] = [];
    readonly metadata_gate = new Set(["blocked"]);
    uri = "";

    async listen(): Promise<void> {
        await new Promise<void>((ready, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", ready);
        });
        const address = this.server.address();
        assert(address && typeof address === "object");
        const hash = info_hash.toString("hex");
        this.uri = `magnet:?xt=urn:btih:${hash}&x.pe=127.0.0.1:${address.port}`;
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        await new Promise<void>((closed) => this.server.close(() => closed()));
        assert.deepEqual(this.failures, []);
    }

    release_metadata(): void {
        this.metadata_gate.clear();
        for (const held of this.held_metadata.splice(0)) {
            if (!held.socket.destroyed) {
                this.message(held.socket, held.connection, held.payload);
            }
        }
    }

    release_piece(index: number): void {
        this.blocked_pieces.delete(index);
        for (const held of this.held_data.splice(0)) {
            if (held.socket.destroyed) {
                continue;
            }
            if (held.payload.readUInt32BE(1) === index) {
                Peer.respond(held.socket, held.payload);
            } else {
                this.held_data.push(held);
            }
        }
    }

    private connect(socket: Socket): void {
        const connection: Connection = {
            hello: false,
            metadata: false,
            pending: Buffer.alloc(0),
            requests: [],
        };
        this.connections.push(connection);
        this.sockets.add(socket);
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET") {
                this.failures.push(error);
            }
        });
        socket.on("data", (bytes) => {
            try {
                this.receive(
                    socket,
                    connection,
                    typeof bytes === "string" ? Buffer.from(bytes) : bytes
                );
            } catch (error) {
                this.failures.push(error);
                socket.destroy();
            }
        });
    }

    private receive(socket: Socket, connection: Connection, bytes: Buffer): void {
        connection.pending = Buffer.concat([connection.pending, bytes]);
        assert(connection.pending.byteLength <= 65_536);
        if (!connection.hello) {
            if (connection.pending.byteLength >= 20 && !is_plaintext_hello(connection.pending)) {
                this.connections.splice(this.connections.indexOf(connection), 1);
                socket.destroy();
                return;
            }
            if (connection.pending.byteLength < 68) {
                return;
            }
            Peer.handshake(socket, connection, connection.pending.subarray(0, 68));
            connection.pending = connection.pending.subarray(68);
            connection.hello = true;
        }
        while (connection.pending.byteLength >= 4) {
            const length = connection.pending.readUInt32BE(0);
            assert(length <= 16_397);
            if (connection.pending.byteLength < length + 4) {
                return;
            }
            this.message(socket, connection, connection.pending.subarray(4, length + 4));
            connection.pending = connection.pending.subarray(length + 4);
        }
    }

    private static handshake(socket: Socket, connection: Connection, hello: Buffer): void {
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), info_hash);
        connection.metadata = hello.readUInt8(25) % 32 >= 16;
        const reserved = Buffer.alloc(8);
        reserved[5] = connection.metadata ? 0x10 : 0;
        socket.write(Buffer.concat([hello.subarray(0, 20), reserved, info_hash, Buffer.alloc(20)]));
        if (!connection.metadata) {
            socket.write(Buffer.concat([frame(Buffer.from([5, 0xf8])), frame(Buffer.from([1]))]));
        }
    }

    private message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (is_data_handshake(payload)) {
            connection.metadata = false;
            socket.write(Buffer.concat([frame(Buffer.from([5, 0xf8])), frame(Buffer.from([1]))]));
            return;
        }
        if (connection.metadata) {
            if (payload[0] === 20 && payload[1] === 7) {
                this.metadata_requests++;
            }
            if (this.metadata_gate.has("blocked")) {
                this.held_metadata.push({ connection, payload: Buffer.from(payload), socket });
            } else {
                Peer.metadata(socket, payload);
            }
            return;
        }
        if (payload[0] !== 6) {
            return;
        }
        assert.equal(payload.length, 13);
        const index = payload.readUInt32BE(1);
        const begin = payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        assert(index < 5 && length > 0 && length <= 16_384);
        assert(begin + length <= piece_bytes);
        connection.requests.push(index);
        if (this.blocked_pieces.has(index)) {
            this.held_data.push({ connection, payload: Buffer.from(payload), socket });
        } else {
            Peer.respond(socket, payload);
        }
    }

    private static metadata(socket: Socket, payload: Buffer): void {
        if (payload[0] === 20 && payload[1] === 0) {
            socket.write(
                frame(
                    Buffer.from(
                        `\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${info.byteLength}ee`
                    )
                )
            );
        } else if (payload[0] === 20 && payload[1] === 7) {
            assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
            socket.write(
                frame(
                    Buffer.concat([
                        Buffer.from(
                            `\x14\x01d8:msg_typei1e5:piecei0e10:total_sizei${info.length}ee`
                        ),
                        info,
                    ])
                )
            );
        }
    }

    private static respond(socket: Socket, payload: Buffer): void {
        const start = payload.readUInt32BE(1) * piece_bytes + payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([7]),
                    payload.subarray(1, 9),
                    data.subarray(start, start + length),
                ])
            )
        );
    }
}

async function until<T>(
    read: () => T | Promise<T>,
    accepts: (value: T) => boolean | Promise<boolean>
): Promise<T> {
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
        const value = await read();
        if (await accepts(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error("StreamingTestDeadlineExceeded");
}

function verified(engine: Engine, handle: number, length: bigint): Promise<TransferSnapshot> {
    return until(
        async () => unwrap(await engine.snapshot(handle)),
        (snapshot) => {
            assert.notEqual(
                snapshot.state,
                "failed",
                snapshot.error?.message ?? "UnexpectedFailure"
            );
            return snapshot.verified_bytes === length;
        }
    );
}

function data_connections(peer: Peer, start = 0): Connection[] {
    return peer.connections.slice(start).filter((connection) => !connection.metadata);
}

function order(connection: Connection | undefined): number[] {
    assert(connection);
    return connection.requests.filter((index, position, all) => index !== all[position - 1]);
}

async function assert_metadata(engine: Engine, handle: number): Promise<void> {
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.multi_file, true);
    assert.equal(metadata.name, "stream");
    assert.equal(metadata.info_hash, info_hash.toString("hex"));
    assert.equal(metadata.length_bytes, BigInt(data.length));
    assert.equal(metadata.piece_count, 5);
    assert.deepEqual(
        metadata.files.map((file) => file.path),
        [["a"], ["nested", "b"], ["empty"], ["tail"]]
    );
    assert(Object.isFrozen(metadata) && Object.isFrozen(metadata.files));
    assert(Object.isFrozen(metadata.files[1]?.path));
    const again = unwrap(await engine.metadata(handle));
    assert.deepEqual(again, metadata);
}

async function assert_range_errors(engine: Engine, handle: number): Promise<void> {
    const unverified = { file_index: 1, length_bytes: 40_000, offset_bytes: 0n };
    await assert.rejects(
        async () => unwrap(await engine.read(handle, unverified)),
        range_not_ready
    );
    const invalid = [
        { file_index: 2, length_bytes: 1, offset_bytes: 0n },
        { file_index: 3, length_bytes: 1, offset_bytes: 32_768n },
        { file_index: 4, length_bytes: 1, offset_bytes: 0n },
        { file_index: 3, length_bytes: 0, offset_bytes: 0n },
    ];
    for (const range of invalid) {
        await assert.rejects(async () => unwrap(await engine.read(handle, range)));
    }
}

async function assert_live_reads(engine: Engine, handle: number): Promise<void> {
    const bytes = unwrap(await engine.read(handle, tail_range));
    const expected = data.subarray(4 * piece_bytes + 100, 4 * piece_bytes + 612);
    assert.deepEqual(Buffer.from(bytes), expected);
    await assert_range_errors(engine, handle);
    const another_range = { file_index: 3, length_bytes: 1024, offset_bytes: 0n };
    const another = unwrap(await engine.read(handle, another_range));
    assert.deepEqual(Buffer.from(bytes), expected);
    assert.deepEqual(Buffer.from(another), data.subarray(4 * piece_bytes, 4 * piece_bytes + 1024));
    bytes.fill(0);
    assert.deepEqual(Buffer.from(unwrap(await engine.read(handle, tail_range))), expected);
}

async function prioritized_read(engine: Engine, peer: Peer, directory: string): Promise<number> {
    const handle = unwrap(await engine.start({ magnet: peer.uri, output_path: directory }));
    await assert.rejects(async () => unwrap(await engine.metadata(handle)), metadata_not_ready);
    peer.release_metadata();
    await until(
        () => data_connections(peer)[0]?.requests.length ?? 0,
        (length) => length > 0
    );
    await assert_metadata(engine, handle);
    unwrap(
        await engine.prioritize(handle, { file_index: 3, length_bytes: 32_768n, offset_bytes: 0n })
    );
    await verified(engine, handle, 65_536n);
    await assert.rejects(
        async () => unwrap(await engine.read(handle, tail_range)),
        range_not_ready
    );
    peer.release_piece(4);
    await verified(engine, handle, 98_304n);
    assert.equal(unwrap(await engine.snapshot(handle)).state, "running");
    await assert_live_reads(engine, handle);
    peer.release_piece(0);
    await verified(engine, handle, 131_072n);
    assert.deepEqual([...new Set(data_connections(peer)[0]?.requests)].sort(), [0, 1, 2, 3, 4]);
    const b_range = { file_index: 1, length_bytes: 100, offset_bytes: 0n };
    assert.deepEqual(
        Buffer.from(unwrap(await engine.read(handle, b_range))),
        data.subarray(5000, 5100)
    );
    assert.equal(unwrap(await engine.pause(handle)).state, "paused");
    await assert.rejects(async () => unwrap(await engine.read(handle, b_range)), storage_closed);
    return handle;
}

async function repair_and_finish(
    engine: Engine,
    peer: Peer,
    handle: number,
    directory: string
): Promise<void> {
    await until(
        () => peer.sockets.size,
        (count) => count === 0
    );
    const original_metadata = unwrap(await engine.metadata(handle));
    const changed = Buffer.from(data.subarray(0, 5000));
    changed[7] = (changed.readUInt8(7) + 1) % 256;
    await writeFile(join(directory, "a"), changed);
    const previous_connections = peer.connections.length;
    const previous_metadata_requests = peer.metadata_requests;
    peer.metadata_gate.add("blocked");
    unwrap(await engine.resume(handle));
    const known = await until(
        async () => await engine.metadata(handle),
        (value) => value.error === null
    );
    assert.deepEqual(unwrap(known), original_metadata);
    await verified(engine, handle, 131_072n);
    await until(
        () => order(data_connections(peer, previous_connections)[0]).at(-1),
        (index) => index === 1
    );
    assert.deepEqual(order(data_connections(peer, previous_connections)[0]), [0, 1]);
    peer.release_piece(1);
    const completed = await until(
        async () => unwrap(await engine.snapshot(handle)),
        (snapshot) => {
            assert.notEqual(
                snapshot.state,
                "failed",
                snapshot.error?.message ?? "UnexpectedFailure"
            );
            return snapshot.state === "complete";
        }
    );
    assert.equal(completed.verified_bytes, BigInt(data.length));
    assert.equal(completed.written_bytes, 65_536n);
    assert.deepEqual(order(data_connections(peer, previous_connections)[0]), [0, 1]);
    assert.equal(peer.connections.length - previous_connections, 1);
    assert.equal(peer.metadata_requests, previous_metadata_requests);
    assert.deepEqual(unwrap(await engine.metadata(handle)), original_metadata);
    assert.deepEqual(
        Buffer.from(
            unwrap(
                await engine.read(handle, {
                    file_index: 1,
                    length_bytes: 65_536,
                    offset_bytes: 1000n,
                })
            )
        ),
        data.subarray(6000, 6000 + 65_536)
    );
    assert.deepEqual(await readFile(join(directory, "tail")), data.subarray(4 * piece_bytes));
    unwrap(await engine.remove(handle));
    await assert.rejects(async () => unwrap(await engine.metadata(handle)), stale_handle);
    await assert.rejects(
        async () =>
            unwrap(
                await engine.read(handle, {
                    file_index: 3,
                    length_bytes: 1,
                    offset_bytes: 0n,
                })
            ),
        stale_handle
    );
}

async function example_stream(peer: Peer, directory: string): Promise<void> {
    peer.release_metadata();
    peer.release_piece(0);
    peer.release_piece(1);
    const example = fileURLToPath(new URL("../examples/stream.ts", import.meta.url));
    const child = spawn("bun", [example, peer.uri, join(directory, "example"), "1"], {
        stdio: ["ignore", "pipe", "pipe"],
    });
    const expected = data.subarray(5000, 4 * piece_bytes);
    const actual = Buffer.alloc(expected.length);
    let received = 0;
    let stderr = "";
    child.stdout.on("data", (bytes: Buffer) => {
        if (bytes.length > actual.length - received) {
            child.kill("SIGKILL");
            return;
        }
        bytes.copy(actual, received);
        received += bytes.length;
    });
    child.stderr.on("data", (bytes: Buffer) => {
        stderr = (stderr + bytes.toString()).slice(0, 8192);
    });
    const timeout = setTimeout(() => child.kill("SIGKILL"), 5000);
    try {
        const status = await new Promise<number | null>((finished, reject) => {
            child.once("error", reject);
            child.once("close", finished);
        });
        assert.equal(status, 0, stderr);
        assert.equal(received, expected.length);
        assert.deepEqual(actual, expected);
    } finally {
        clearTimeout(timeout);
        child.kill();
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const module_path = runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js";
    const binding = await import(module_path);
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    const peer = new Peer();
    const directory = await mkdtemp(join(tmpdir(), "zigtorrent-sdk-streaming-"));
    try {
        await peer.listen();
        const root = join(directory, "output");
        const handle = await prioritized_read(engine, peer, root);
        await repair_and_finish(engine, peer, handle, root);
        unwrap(await engine.close());
        await assert.rejects(async () => unwrap(await engine.metadata(handle)), engine_closed);
        await example_stream(peer, directory);
        process.stdout.write(`SDK streaming ${runtime}: priorities, live reads, repair passed\n`);
    } finally {
        unwrap(await engine.close());
        await peer.close();
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
