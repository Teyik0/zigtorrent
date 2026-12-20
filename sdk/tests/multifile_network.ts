import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, stat, writeFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { is_data_handshake } from "./data_handshake.ts";
import { plaintext } from "./plaintext_engine.ts";
import { unwrap } from "./unwrap.ts";

const data = Buffer.from(Array.from({ length: 40_001 }, (_, index) => index % 251));
const piece_bytes = 32_768;
const hashes = Buffer.concat([
    createHash("sha1").update(data.subarray(0, piece_bytes)).digest(),
    createHash("sha1").update(data.subarray(piece_bytes)).digest(),
]);
const info = Buffer.concat([
    Buffer.from("d5:filesld6:lengthi5000e4:pathl1:aeed6:lengthi7000e4:pathl6:nested1:bee"),
    Buffer.from("d6:lengthi0e4:pathl5:emptyeed6:lengthi28001e4:pathl6:nested1:ceee"),
    Buffer.from("4:name6:bundle12:piece lengthi32768e6:pieces40:"),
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

class Peer {
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly connections: Connection[] = [];
    readonly failures: unknown[] = [];
    blocked_piece: number | null = 1;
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
            socket.write(Buffer.concat([frame(Buffer.from([5, 0xc0])), frame(Buffer.from([1]))]));
        }
    }

    private message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (is_data_handshake(payload)) {
            connection.metadata = false;
            socket.write(Buffer.concat([frame(Buffer.from([5, 0xc0])), frame(Buffer.from([1]))]));
            return;
        }
        if (connection.metadata) {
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
            return;
        }
        if (payload[0] !== 6) {
            return;
        }
        assert.equal(payload.length, 13);
        const piece = payload.readUInt32BE(1);
        const begin = payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        assert(piece < 2 && length > 0 && length <= 16_384);
        const start = piece * piece_bytes + begin;
        assert(start + length <= Math.min((piece + 1) * piece_bytes, data.length));
        connection.requests.push(piece);
        if (piece !== this.blocked_piece) {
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
    throw new Error("MultiFileTestDeadlineExceeded");
}

async function assert_tree(root: string, bytes = data): Promise<void> {
    assert.deepEqual(await readFile(join(root, "a")), bytes.subarray(0, 5000));
    assert.deepEqual(await readFile(join(root, "nested", "b")), bytes.subarray(5000, 12_000));
    assert.deepEqual(await readFile(join(root, "nested", "c")), bytes.subarray(12_000));
    assert.equal((await stat(join(root, "empty"))).size, 0);
    await assert.rejects(stat(join(root, "bundle")), { code: "ENOENT" });
}

async function pause_resume(
    engine: Engine,
    peer: Peer,
    directory: string,
    repair: boolean
): Promise<void> {
    peer.blocked_piece = 1;
    const output = join(directory, repair ? "repair" : "resume");
    const handle = unwrap(await engine.start({ magnet: peer.uri, output_path: output }));
    await until(
        async () => unwrap(await engine.snapshot(handle)),
        (snapshot) => {
            assert.notEqual(
                snapshot.state,
                "failed",
                snapshot.error?.message ?? "UnexpectedFailure"
            );
            return snapshot.verified_bytes === 32_768n;
        }
    );
    assert.equal(unwrap(await engine.pause(handle)).state, "paused");
    await until(
        () => peer.sockets.size,
        (count) => count === 0
    );
    await assert_tree(output, data.subarray(0, piece_bytes));
    if (repair) {
        const changed = Buffer.from(data.subarray(5000, 12_000));
        changed[100] = (changed.readUInt8(100) + 1) % 256;
        await writeFile(join(output, "nested", "b"), changed);
    }
    const previous_connections = peer.connections.length;
    peer.blocked_piece = null;
    unwrap(await engine.resume(handle));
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
    assert.equal(completed.phase, "complete");
    assert.equal(completed.total_bytes, 40_001n);
    assert.equal(completed.verified_bytes, 40_001n);
    assert.equal(completed.written_bytes, repair ? 40_001n : 7233n);
    assert.equal(completed.piece_count, 2);
    const resumed = peer.connections.slice(previous_connections).filter((c) => !c.metadata);
    assert.equal(resumed.length, 1);
    assert.deepEqual(resumed[0]?.requests, repair ? [0, 0, 1] : [1]);
    await assert_tree(output);
    unwrap(await engine.remove(handle));
    await assert_tree(output);
}

async function complete_resume(engine: Engine, peer: Peer, directory: string): Promise<void> {
    const previous_connections = peer.connections.length;
    const handle = unwrap(
        await engine.start({
            magnet: peer.uri,
            output_path: join(directory, "resume"),
            resume_existing: true,
        })
    );
    const completed: TransferSnapshot = await until(
        async () => unwrap(await engine.snapshot(handle)),
        (snapshot) => snapshot.state !== "running"
    );
    assert.equal(completed.state, "complete", completed.error?.message ?? "UnexpectedFailure");
    assert.equal(completed.verified_bytes, 40_001n);
    assert.equal(completed.written_bytes, 0n);
    assert(peer.connections.slice(previous_connections).every((connection) => connection.metadata));
    unwrap(await engine.remove(handle));
}

async function selected_complete(engine: Engine, handle: number): Promise<TransferSnapshot> {
    const completed = await until(
        async () => unwrap(await engine.snapshot(handle)),
        (snapshot) => snapshot.state !== "running"
    );
    assert.equal(completed.state, "complete", completed.error?.message ?? "UnexpectedFailure");
    assert.equal(completed.total_bytes, 40_001n);
    assert.equal(completed.verified_bytes, 32_768n);
    return completed;
}

async function selected_tree(engine: Engine, handle: number, output: string): Promise<void> {
    assert.deepEqual(await readFile(join(output, "nested", "b")), data.subarray(5000, 12_000));
    assert.equal((await readFile(join(output, "a"))).toString(), "untouched");
    for (const excluded of ["empty", "nested/c"]) {
        await assert.rejects(stat(join(output, excluded)), { code: "ENOENT" });
    }
    const range = { file_index: 1, length_bytes: 7000, offset_bytes: 0n };
    assert.deepEqual(
        Buffer.from(unwrap(await engine.read(handle, range))),
        data.subarray(5000, 12_000)
    );
    const denied = await engine.read(handle, { ...range, file_index: 0, length_bytes: 1 });
    assert.equal(denied.error?.code, "FileNotSelected");
    const parts = await readFile(join(output, ".zigtorrent.parts"));
    assert.equal(parts.subarray(0, 4).toString(), "ZTP1");
    assert.deepEqual(parts.subarray(4, 24), info_hash);
    assert.equal(parts.readBigUInt64BE(24), 40_001n);
    assert.deepEqual(parts.subarray(32, 5032), data.subarray(0, 5000));
    assert.deepEqual(parts.subarray(12_032), data.subarray(12_000, piece_bytes));
}

async function selected_resume(
    engine: Engine,
    peer: Peer,
    output: string,
    repair: boolean
): Promise<void> {
    if (repair) {
        const path = join(output, ".zigtorrent.parts");
        const parts = await readFile(path);
        parts[32] = (parts.readUInt8(32) + 1) % 256;
        await writeFile(path, parts);
    }
    const before = peer.connections.length;
    const handle = unwrap(
        await engine.start({
            magnet: `${peer.uri}&so=1`,
            output_path: output,
            resume_existing: true,
        })
    );
    try {
        assert.equal(
            (await selected_complete(engine, handle)).written_bytes,
            repair ? 32_768n : 0n
        );
        const requests = peer.connections
            .slice(before)
            .flatMap((connection) => connection.requests);
        assert.deepEqual(requests, repair ? [0, 0] : []);
        await selected_tree(engine, handle, output);
    } finally {
        unwrap(await engine.remove(handle));
    }
}

async function selected_download(engine: Engine, peer: Peer, directory: string): Promise<void> {
    peer.blocked_piece = 0;
    const output = join(directory, "selected");
    const handle = unwrap(await engine.start({ magnet: `${peer.uri}&so=1`, output_path: output }));
    try {
        await until(
            () => peer.connections.at(-1)?.requests.length ?? 0,
            (count) => count === 2
        );
        const range = { file_index: 0, length_bytes: 1n, offset_bytes: 0n };
        assert.equal((await engine.prioritize(handle, range)).error?.code, "FileNotSelected");
        assert.equal(
            (await engine.read(handle, { ...range, length_bytes: 1 })).error?.code,
            "FileNotSelected"
        );
        assert.equal(unwrap(await engine.pause(handle)).state, "paused");
        await until(
            () => peer.sockets.size,
            (count) => count === 0
        );
        await assert.rejects(stat(join(output, "a")), { code: "ENOENT" });
        await writeFile(join(output, "a"), "untouched");
        peer.blocked_piece = null;
        unwrap(await engine.resume(handle));
        assert.equal((await selected_complete(engine, handle)).written_bytes, 32_768n);
        await selected_tree(engine, handle, output);
    } finally {
        unwrap(await engine.remove(handle));
    }
    await selected_resume(engine, peer, output, false);
    await selected_resume(engine, peer, output, true);
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const module_path = runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js";
    const binding = await import(module_path);
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    const peer = new Peer();
    const directory = await mkdtemp(join(tmpdir(), "zigtorrent-sdk-multifile-"));
    try {
        await peer.listen();
        await pause_resume(engine, peer, directory, false);
        await pause_resume(engine, peer, directory, true);
        await complete_resume(engine, peer, directory);
        await selected_download(engine, peer, directory);
        process.stdout.write(`SDK multi-file ${runtime}: download, pause/resume, repair passed\n`);
    } finally {
        unwrap(await engine.close());
        await peer.close();
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
