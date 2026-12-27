import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { is_data_handshake } from "./data_handshake.ts";
import { unwrap } from "./unwrap.ts";

const block_bytes = 16_384;
const data = Buffer.from(Array.from({ length: 10 * block_bytes + 7 }, (_, index) => index % 251));
const info = Buffer.concat([
    Buffer.from(`d6:lengthi${data.length}e4:name8:pipeline12:piece lengthi262144e6:pieces20:`),
    createHash("sha1").update(data).digest(),
    Buffer.from("e"),
]);
const info_hash = createHash("sha1").update(info).digest();

type Request = { begin: number; length: number };
type Connection = { hello: boolean; metadata: boolean; pending: Buffer };

function frame(payload: Uint8Array): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.byteLength);
    return Buffer.concat([header, payload]);
}

class PipelinePeer {
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly requested = new Set<number>();
    readonly pending: Request[] = [];
    failure: unknown = null;
    callbacks = 0;
    connections = 0;
    responses = 0;
    window_max = 0;
    uri = "";

    async listen(): Promise<void> {
        await new Promise<void>((resolve_listen, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", resolve_listen);
        });
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.uri = `magnet:?xt=urn:btih:${info_hash.toString("hex")}`;
        this.uri += `&x.pe=127.0.0.1:${address.port}`;
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        if (this.server.listening) {
            await new Promise<void>((resolve_close) => this.server.close(() => resolve_close()));
        }
    }

    private connect(socket: Socket): void {
        this.sockets.add(socket);
        const connection: Connection = {
            hello: false,
            metadata: false,
            pending: Buffer.alloc(0),
        };
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET") {
                this.failure ??= error;
            }
        });
        socket.on("data", (bytes) => {
            try {
                assert(++this.callbacks <= 256);
                this.receive(
                    socket,
                    connection,
                    typeof bytes === "string" ? Buffer.from(bytes) : bytes
                );
            } catch (error) {
                this.failure ??= error;
                socket.destroy();
            }
        });
        if (++this.connections > 2) {
            this.failure ??= new Error("PipelineConnectionLimitExceeded");
            socket.destroy();
        }
    }

    private receive(socket: Socket, connection: Connection, bytes: Buffer): void {
        assert(connection.pending.length + bytes.length <= 65_536);
        connection.pending = Buffer.concat([connection.pending, bytes]);
        if (!connection.hello) {
            if (connection.pending.length < 68) {
                return;
            }
            PipelinePeer.handshake(socket, connection, connection.pending.subarray(0, 68));
            connection.pending = connection.pending.subarray(68);
            connection.hello = true;
        }
        let frames = 0;
        while (connection.pending.length >= 4) {
            assert(++frames <= 64);
            const length = connection.pending.readUInt32BE(0);
            assert(length <= 16_397);
            if (connection.pending.length < length + 4) {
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
        socket.write(
            Buffer.concat([hello.subarray(0, 20), reserved, info_hash, Buffer.alloc(20, 0x50)])
        );
        if (!connection.metadata) {
            socket.write(Buffer.concat([frame(Buffer.from([5, 0x80])), frame(Buffer.from([1]))]));
        }
    }

    private message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (is_data_handshake(payload)) {
            connection.metadata = false;
            socket.write(Buffer.concat([frame(Buffer.from([5, 0x80])), frame(Buffer.from([1]))]));
            return;
        }
        if (connection.metadata) {
            PipelinePeer.metadata(socket, payload);
        } else if (payload[0] === 6) {
            this.request(socket, payload);
        }
    }

    private static metadata(socket: Socket, payload: Buffer): void {
        if (payload[0] === 20 && payload[1] === 0) {
            socket.write(
                frame(
                    Buffer.from(`\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${info.length}ee`)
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

    private request(socket: Socket, payload: Buffer): void {
        assert.equal(payload.length, 13);
        assert.equal(payload.readUInt32BE(1), 0);
        const begin = payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        assert.equal(begin % block_bytes, 0);
        assert(begin < data.length);
        assert.equal(length, Math.min(block_bytes, data.length - begin));
        assert(!this.requested.has(begin));
        assert(this.requested.size < 11);
        this.requested.add(begin);
        this.pending.push({ begin, length });
        this.window_max = Math.max(this.window_max, this.pending.length);
        assert(this.pending.length <= 8);
        const batch_length = this.responses === 0 ? 8 : 3;
        if (this.pending.length !== batch_length) {
            return;
        }
        setImmediate(() => {
            if (socket.destroyed) {
                return;
            }
            try {
                assert(++this.callbacks <= 256);
                this.flush(socket);
            } catch (error) {
                this.failure ??= error;
                socket.destroy();
            }
        });
    }

    private flush(socket: Socket): void {
        const duplicate = this.pending.at(-1);
        assert(duplicate);
        for (let index = this.pending.length - 1; index >= 0; index--) {
            const request = this.pending[index];
            assert(request);
            PipelinePeer.respond(socket, request, false);
            this.responses++;
        }
        this.pending.length = 0;
        if (this.responses === 8) {
            PipelinePeer.respond(socket, duplicate, true);
        }
    }

    private static respond(socket: Socket, request: Request, corrupted: boolean): void {
        const header = Buffer.alloc(9);
        header[0] = 7;
        header.writeUInt32BE(request.begin, 5);
        const block = Buffer.from(data.subarray(request.begin, request.begin + request.length));
        if (corrupted) {
            block[0] = 255;
        }
        socket.write(frame(Buffer.concat([header, block])));
    }
}

async function complete(
    engine: Engine,
    handle: number,
    peer: PipelinePeer
): Promise<TransferSnapshot> {
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
        if (peer.failure !== null) {
            throw peer.failure;
        }
        const snapshot = unwrap(await engine.snapshot(handle));
        const diagnostic = `${snapshot.error?.message}: ${peer.requested.size} requests, `;
        assert.notEqual(snapshot.state, "failed", `${diagnostic}${peer.responses} responses`);
        if (snapshot.state === "complete") {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("PipelineTestDeadlineExceeded");
}

async function check_output(engine: Engine, handle: number, output: string): Promise<void> {
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.info_hash, info_hash.toString("hex"));
    assert.equal(metadata.name, "pipeline");
    assert.equal(metadata.length_bytes, BigInt(data.length));
    assert.equal(metadata.piece_length_bytes, 262_144n);
    assert.equal(metadata.piece_count, 1);
    assert.equal(metadata.multi_file, false);
    assert.deepEqual(await readFile(output), data);
    const range = { file_index: 0, length_bytes: 65_536, offset_bytes: 16_380n };
    const read = unwrap(await engine.read(handle, range));
    const expected = data.subarray(16_380, 16_380 + range.length_bytes);
    assert.deepEqual(Buffer.from(read), expected);
    const second = unwrap(await engine.read(handle, { ...range, offset_bytes: 0n }));
    second.fill(255);
    unwrap(await engine.metadata(handle));
    assert.deepEqual(Buffer.from(read), expected);
    assert.equal(metadata.name, "pipeline");
}

export async function check_pipeline(engine: Engine, directory: string): Promise<void> {
    const peer = new PipelinePeer();
    const output = join(directory, "pipeline");
    let handle: number | undefined;
    try {
        await peer.listen();
        handle = unwrap(
            await engine.start({
                magnet: peer.uri,
                output_path: output,
                swarm: { max_out_request_queue: 8 },
                timeout_ms: 5000,
            })
        );
        const snapshot = await complete(engine, handle, peer);
        assert.equal(snapshot.phase, "complete");
        assert.equal(snapshot.total_bytes, BigInt(data.length));
        assert.equal(snapshot.verified_bytes, BigInt(data.length));
        assert.equal(snapshot.written_bytes, BigInt(data.length));
        assert.equal(snapshot.piece_count, 1);
        assert.equal(peer.window_max, 8);
        assert.equal(peer.requested.size, 11);
        assert.equal(peer.responses, 11);
        assert.equal(peer.pending.length, 0);
        await check_output(engine, handle, output);
        assert.equal(peer.failure, null);
    } finally {
        try {
            if (handle !== undefined) {
                unwrap(await engine.remove(handle));
            }
        } finally {
            await peer.close();
        }
    }
}
