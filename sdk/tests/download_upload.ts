import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { open, readFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { is_data_handshake } from "./data_handshake.ts";
import { unwrap } from "./unwrap.ts";

const piece_bytes = 32_768;
const data = Buffer.from(Array.from({ length: 40_001 }, (_, index) => index % 251));
const upload_begin = 1234;
const upload_bytes = 16_384;
type Mode = "success" | "private" | "paused" | "unavailable" | "corrupt";
type Connection = {
    phase: "hello" | "extension" | "metadata" | "data";
    pending: Buffer;
    data_messages: number;
    unchoked: boolean;
    verified: boolean;
    requested_upload: boolean;
};
type Options = { name: string; mode: Mode; rendezvous?: () => Promise<void> };

function frame(payload: Buffer): Buffer {
    const prefix = Buffer.alloc(4);
    prefix.writeUInt32BE(payload.length);
    return Buffer.concat([prefix, payload]);
}

function request(index: number, begin: number, length: number): Buffer {
    const payload = Buffer.alloc(13);
    payload[0] = 6;
    payload.writeUInt32BE(index, 1);
    payload.writeUInt32BE(begin, 5);
    payload.writeUInt32BE(length, 9);
    return payload;
}

function metainfo(private_source: boolean): Buffer {
    const hashes = Buffer.concat([
        createHash("sha1").update(data.subarray(0, piece_bytes)).digest(),
        createHash("sha1").update(data.subarray(piece_bytes)).digest(),
    ]);
    return Buffer.concat([
        Buffer.from("d6:lengthi40001e4:name6:upload12:piece lengthi32768e6:pieces40:"),
        hashes,
        Buffer.from(private_source ? "7:privatei1ee" : "e"),
    ]);
}

class Network {
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly info: Buffer;
    readonly info_hash: Buffer;
    readonly path: string;
    readonly mode: Mode;
    failure: unknown = null;
    pending_piece?: { socket: Socket; payload: Buffer };
    connections = 0;
    metadata_connections = 0;
    data_connections = 0;
    messages = 0;
    requests = 0;
    uploads = 0;
    port = 0;

    constructor(path: string, mode: Mode) {
        this.path = path;
        this.mode = mode;
        this.info = metainfo(mode === "private");
        this.info_hash = createHash("sha1").update(this.info).digest();
    }

    get uri(): string {
        return `magnet:?xt=urn:btih:${this.info_hash.toString("hex")}&x.pe=127.0.0.1:${this.port}`;
    }

    async listen(): Promise<void> {
        await new Promise<void>((resolve, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", resolve);
        });
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.port = address.port;
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        if (this.server.listening) {
            await new Promise<void>((resolve) => this.server.close(() => resolve()));
        }
    }

    finish(): void {
        const waiting = this.pending_piece;
        assert(waiting);
        this.pending_piece = undefined;
        Network.respond(waiting.socket, waiting.payload);
    }

    private connect(socket: Socket): void {
        this.connections += 1;
        if (this.connections > 2) {
            this.failure ??= new Error(
                `DownloadUploadExtraConnection ${this.mode} ${this.connections}`
            );
            socket.destroy();
            return;
        }
        this.sockets.add(socket);
        const connection: Connection = {
            data_messages: 0,
            pending: Buffer.alloc(0),
            phase: "hello",
            requested_upload: false,
            unchoked: false,
            verified: false,
        };
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET") {
                this.failure ??= error;
            }
        });
        socket.on("data", (bytes) => {
            try {
                this.receive(socket, connection, Buffer.from(bytes));
            } catch (cause) {
                this.failure ??= cause;
                socket.destroy();
            }
        });
    }

    private receive(socket: Socket, connection: Connection, bytes: Buffer): void {
        connection.pending = Buffer.concat([connection.pending, bytes]);
        assert(connection.pending.length <= 65_536);
        if (connection.phase === "hello") {
            if (connection.pending.length < 68) {
                return;
            }
            this.handshake(socket, connection, connection.pending.subarray(0, 68));
            connection.pending = connection.pending.subarray(68);
        }
        while (connection.pending.length >= 4) {
            const length = connection.pending.readUInt32BE(0);
            assert(length <= 16_397);
            if (connection.pending.length < 4 + length) {
                return;
            }
            assert(++this.messages <= 128);
            this.message(socket, connection, connection.pending.subarray(4, 4 + length));
            connection.pending = connection.pending.subarray(4 + length);
        }
    }

    private handshake(socket: Socket, connection: Connection, hello: Buffer): void {
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), this.info_hash);
        const extensions = (hello[25] ?? 0) % 32 >= 16;
        const reserved = Buffer.alloc(8);
        if (extensions) {
            reserved[5] = 16;
        }
        socket.write(
            Buffer.concat([hello.subarray(0, 20), reserved, this.info_hash, Buffer.alloc(20, 0x61)])
        );
        connection.phase = "extension";
        if (!extensions) {
            assert.equal(this.mode, "private");
            this.begin_data(socket, connection);
        }
    }

    private message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (payload[0] === 20 && payload[1] === 0) {
            this.extension(socket, connection, payload);
            return;
        }
        if (connection.phase === "metadata") {
            if (payload[0] === 20 && payload[1] === 7) {
                assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
                const header = Buffer.from(
                    `\x14\x01d8:msg_typei1e5:piecei0e10:total_sizei${this.info.length}ee`
                );
                socket.write(frame(Buffer.concat([header, this.info])));
            }
            return;
        }
        assert.equal(connection.phase, "data");
        connection.data_messages++;
        switch (payload[0]) {
            case 1:
                connection.unchoked = true;
                break;
            case 4:
                assert.equal(payload.readUInt32BE(1), 0);
                connection.verified = true;
                break;
            case 5:
                assert.deepEqual(payload, Buffer.from([5, 0x80]));
                assert.equal(connection.data_messages, 1);
                connection.verified = true;
                break;
            case 6:
                this.download_request(socket, payload);
                break;
            case 7:
                this.uploaded(payload);
                break;
            default:
                break;
        }
        this.maybe_upload(socket, connection);
    }

    private extension(socket: Socket, connection: Connection, payload: Buffer): void {
        assert.equal(connection.phase, "extension");
        if (is_data_handshake(payload)) {
            assert.notEqual(this.mode, "private");
            socket.write(frame(Buffer.from("\x14\x00d1:md11:ut_metadatai0eee")));
            this.begin_data(socket, connection);
            return;
        }
        assert.equal(payload.subarray(2).toString(), "d1:md11:ut_metadatai1eee");
        connection.phase = "metadata";
        this.metadata_connections++;
        socket.write(
            frame(
                Buffer.from(`\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${this.info.length}ee`)
            )
        );
    }

    private begin_data(socket: Socket, connection: Connection): void {
        connection.phase = "data";
        assert.equal(++this.data_connections, 1);
        socket.write(
            Buffer.concat([
                frame(Buffer.from([5, 0xc0])),
                frame(Buffer.from([1])),
                frame(Buffer.from([2])),
            ])
        );
    }

    private download_request(socket: Socket, payload: Buffer): void {
        assert.equal(payload.length, 13);
        const index = payload.readUInt32BE(1);
        const begin = payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        assert(++this.requests <= 3);
        assert(index < 2 && length > 0 && length <= 16_384);
        assert(begin + length <= Math.min(piece_bytes, data.length - index * piece_bytes));
        if (index === 0) {
            Network.respond(socket, payload);
        } else {
            assert.equal(this.pending_piece, undefined);
            this.pending_piece = { payload: Buffer.from(payload), socket };
        }
    }

    private maybe_upload(socket: Socket, connection: Connection): void {
        if (!(connection.verified && connection.unchoked) || connection.requested_upload) {
            return;
        }
        connection.requested_upload = true;
        this.request_upload(socket).catch((cause: unknown) => {
            this.failure ??= cause;
            socket.destroy();
        });
    }

    private async request_upload(socket: Socket): Promise<void> {
        if (this.mode === "corrupt") {
            const file = await open(this.path, "r+");
            try {
                await file.write(Buffer.from([((data[0] ?? 0) + 1) % 256]), 0, 1, 0);
            } finally {
                await file.close();
            }
        }
        const index = this.mode === "unavailable" ? 1 : 0;
        socket.write(
            frame(request(index, index === 0 ? upload_begin : 0, index === 0 ? upload_bytes : 1))
        );
    }

    private uploaded(payload: Buffer): void {
        assert(this.mode !== "unavailable" && this.mode !== "corrupt");
        assert.equal(++this.uploads, 1);
        assert.equal(payload.length, 9 + upload_bytes);
        assert.equal(payload.readUInt32BE(1), 0);
        assert.equal(payload.readUInt32BE(5), upload_begin);
        assert.deepEqual(
            payload.subarray(9),
            data.subarray(upload_begin, upload_begin + upload_bytes)
        );
    }

    private static respond(socket: Socket, payload: Buffer): void {
        const offset = payload.readUInt32BE(1) * piece_bytes + payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([7]),
                    payload.subarray(1, 9),
                    data.subarray(offset, offset + length),
                ])
            )
        );
    }
}

async function observe(
    network: Network,
    engine: Engine,
    handle: number,
    accepts: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
        assert.equal(network.failure, null);
        const snapshot = unwrap(await engine.snapshot(handle));
        if (accepts(snapshot)) {
            return snapshot;
        }
        assert.equal(snapshot.state, "running", snapshot.error?.message ?? "");
        await delay(5);
    }
    throw new Error("DownloadUploadDeadline");
}

async function verify(
    network: Network,
    engine: Engine,
    handle: number,
    options: Options
): Promise<void> {
    if (options.mode === "unavailable") {
        const dropped = await observe(network, engine, handle, (value) => value.peer_errors >= 1);
        assert.equal(dropped.state, "running");
        assert.equal(dropped.error, null);
        assert.equal(dropped.uploaded_bytes, 0n);
        assert.equal(network.uploads, 0);
        return;
    }
    if (options.mode === "corrupt") {
        const failed = await observe(network, engine, handle, (value) => value.state === "failed");
        assert.equal(failed.error?.code, "UploadIntegrityMismatch");
        assert.equal(failed.uploaded_bytes, 0n);
        assert.equal(failed.active_connections, 0);
        assert.equal(network.uploads, 0);
        return;
    }
    const snapshot = await observe(
        network,
        engine,
        handle,
        (value) => value.uploaded_bytes === BigInt(upload_bytes) && network.uploads === 1
    );
    assert.equal(snapshot.state, "running");
    assert.equal(snapshot.verified_bytes, BigInt(piece_bytes));
    assert.equal(snapshot.active_connections, 1);
    assert.equal(snapshot.listening, false);
    assert.equal(snapshot.bound_address, null);
    assert.equal(snapshot.connections_accepted, 0);
    await options.rendezvous?.();
    if (options.mode === "paused") {
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.state, "paused");
        assert.equal(paused.uploaded_bytes, BigInt(upload_bytes));
        assert.equal(paused.active_connections, 0);
    } else {
        assert(network.pending_piece);
        network.finish();
        const complete = await observe(
            network,
            engine,
            handle,
            (value) => value.state === "complete"
        );
        assert.equal(complete.verified_bytes, BigInt(data.length));
        assert.equal(complete.uploaded_bytes, BigInt(upload_bytes));
        assert.equal(complete.active_connections, 0);
        assert.deepEqual(await readFile(network.path), data);
    }
}

async function run(engine: Engine, directory: string, options: Options): Promise<void> {
    const network = new Network(join(directory, options.name), options.mode);
    let handle: number | undefined;
    try {
        await network.listen();
        handle = unwrap(
            await engine.start({
                magnet: network.uri,
                output_path: network.path,
                peer_timeout_ms: 3000,
                timeout_ms: 5000,
            })
        );
        await verify(network, engine, handle, options);
        const deadline = Date.now() + 1000;
        while (network.sockets.size !== 0) {
            assert(Date.now() < deadline, "DownloadUploadSocketCleanup");
            await delay(5);
        }
        assert.equal(network.failure, null);
        assert.equal(network.metadata_connections, 1);
        assert.equal(network.data_connections, 1);
    } finally {
        try {
            if (handle !== undefined) {
                unwrap(await engine.remove(handle));
            }
        } finally {
            await network.close();
        }
    }
}

async function aggregate(engine: Engine, directory: string): Promise<void> {
    const path = join(directory, "upload-two-peers");
    const peers = [new Network(path, "paused"), new Network(path, "paused")];
    const [first, second] = peers;
    assert(first && second);
    let handle: number | undefined;
    try {
        await first.listen();
        await second.listen();
        handle = unwrap(
            await engine.start({
                magnet: `${first.uri}&x.pe=127.0.0.1:${second.port}`,
                output_path: path,
                peer_timeout_ms: 3000,
                timeout_ms: 5000,
            })
        );
        const snapshot = await observe(first, engine, handle, (value) => {
            assert.equal(second.failure, null);
            return (
                first.uploads === 1 &&
                second.uploads === 1 &&
                value.uploaded_bytes === BigInt(2 * upload_bytes)
            );
        });
        assert.equal(snapshot.state, "running");
        assert.equal(snapshot.active_connections, 2);
        assert.equal(snapshot.verified_bytes, BigInt(piece_bytes));
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.state, "paused");
        assert.equal(paused.uploaded_bytes, BigInt(2 * upload_bytes));
        assert.equal(paused.active_connections, 0);
        const deadline = Date.now() + 1000;
        while (first.sockets.size + second.sockets.size !== 0) {
            assert(Date.now() < deadline, "DownloadUploadAggregateCleanup");
            await delay(5);
        }
        for (const peer of peers) {
            assert.equal(peer.failure, null);
        }
        assert.equal(first.metadata_connections + second.metadata_connections, 1);
    } finally {
        try {
            if (handle !== undefined) {
                unwrap(await engine.remove(handle));
            }
        } finally {
            await first.close();
            await second.close();
        }
    }
}

export async function check_download_upload(engine: Engine, directory: string): Promise<void> {
    for (const mode of ["success", "private", "unavailable", "corrupt"] as const) {
        await run(engine, directory, { mode, name: `upload-${mode}` });
    }
    await aggregate(engine, directory);
    let ready = 0;
    const rendezvous = async (): Promise<void> => {
        assert(++ready <= 2);
        const deadline = Date.now() + 2000;
        while (ready < 2) {
            assert(Date.now() < deadline, "DownloadUploadParallelDeadline");
            await delay(5);
        }
    };
    const parallel = await Promise.allSettled([
        run(engine, directory, { mode: "paused", name: "upload-pause-a", rendezvous }),
        run(engine, directory, { mode: "paused", name: "upload-pause-b", rendezvous }),
    ]);
    for (const result of parallel) {
        if (result.status === "rejected") {
            throw result.reason;
        }
    }
}
