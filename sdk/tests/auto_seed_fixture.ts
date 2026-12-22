import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createConnection, createServer, type Socket } from "node:net";
import { setTimeout as delay } from "node:timers/promises";
import { is_data_handshake } from "./data_handshake.ts";
import { settle_ms } from "./deadlines.ts";

export const piece_bytes = 32_768;
export const data = Buffer.from(Array.from({ length: 40_001 }, (_, index) => index % 251));
const hashes = Buffer.concat([
    createHash("sha1").update(data.subarray(0, piece_bytes)).digest(),
    createHash("sha1").update(data.subarray(piece_bytes)).digest(),
]);
export const info = Buffer.concat([
    Buffer.from("d5:filesld6:lengthi5000e4:pathl1:aeed6:lengthi7000e4:pathl6:nested1:bee"),
    Buffer.from("d6:lengthi0e4:pathl5:emptyeed6:lengthi28001e4:pathl6:nested1:ceee"),
    Buffer.from("4:name6:bundle12:piece lengthi32768e6:pieces40:"),
    hashes,
    Buffer.from("e"),
]);
export const info_hash = createHash("sha1").update(info).digest();
export const torrent = Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]);
const clients = new Set<Socket>();
const metadata_id_pattern = /11:ut_metadatai(?<id>\d+)e/u;
const metadata_size_pattern = /13:metadata_sizei(?<size>\d+)e/u;

type Connection = { pending: Buffer; hello: boolean; metadata: boolean; counted: boolean };
type Waiting = { socket: Socket; request: Buffer };

export function frame(payload: Uint8Array): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.byteLength);
    return Buffer.concat([header, payload]);
}

export async function until<T>(
    read: () => T | Promise<T>,
    accepts: (value: T) => boolean | Promise<boolean>
): Promise<T> {
    const deadline = Date.now() + settle_ms;
    while (Date.now() < deadline) {
        const value = await read();
        if (await accepts(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error("AutoSeedDeadline");
}

export class Origin {
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly identities: Buffer[] = [];
    readonly failures: unknown[] = [];
    readonly hash: Buffer;
    readonly metadata_bytes: Buffer;
    private readonly waiting: Waiting[] = [];
    private stopped: boolean;
    blocked: boolean;
    metadata_count = 0;
    data_count = 0;
    requests = 0;
    uri = "";

    constructor(metadata: Buffer = info) {
        this.stopped = false;
        this.blocked = false;
        this.metadata_bytes = Buffer.from(metadata);
        this.hash = createHash("sha1").update(metadata).digest();
    }

    async listen(): Promise<void> {
        await new Promise<void>((resolve, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", resolve);
        });
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.uri = `magnet:?xt=urn:btih:${this.hash.toString("hex")}&x.pe=127.0.0.1:${address.port}`;
    }

    release(): void {
        this.blocked = false;
        for (const waiting of this.waiting.splice(0)) {
            if (!waiting.socket.destroyed) {
                Origin.respond(waiting.socket, waiting.request);
            }
        }
    }

    async close(): Promise<void> {
        if (!this.stopped) {
            this.stopped = true;
            for (const socket of this.sockets) {
                socket.destroy();
            }
            if (this.server.listening) {
                await new Promise<void>((resolve) => this.server.close(() => resolve()));
            }
        }
        assert.deepEqual(this.failures, []);
    }

    private connect(socket: Socket): void {
        this.sockets.add(socket);
        assert(this.identities.length < 16);
        const connection: Connection = {
            counted: false,
            hello: false,
            metadata: true,
            pending: Buffer.alloc(0),
        };
        socket.setNoDelay(true);
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET") {
                this.failures.push(error);
            }
        });
        socket.on("data", (bytes) => {
            try {
                this.receive(socket, connection, Buffer.from(bytes));
            } catch (cause) {
                this.failures.push(cause);
                socket.destroy();
            }
        });
    }

    private receive(socket: Socket, connection: Connection, bytes: Buffer): void {
        assert(connection.pending.byteLength + bytes.byteLength <= 65_536);
        connection.pending = Buffer.concat([connection.pending, bytes]);
        if (!connection.hello) {
            if (connection.pending.length < 68) {
                return;
            }
            this.handshake(socket, connection, connection.pending.subarray(0, 68));
            connection.pending = connection.pending.subarray(68);
            connection.hello = true;
        }
        while (connection.pending.length >= 4) {
            const length = connection.pending.readUInt32BE(0);
            assert(length <= 32_774);
            if (connection.pending.length < length + 4) {
                return;
            }
            this.message(socket, connection, connection.pending.subarray(4, length + 4));
            connection.pending = connection.pending.subarray(length + 4);
        }
    }

    private handshake(socket: Socket, connection: Connection, hello: Buffer): void {
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), this.hash);
        this.identities.push(Buffer.from(hello.subarray(48, 68)));
        connection.metadata = hello.readUInt8(25) % 32 >= 16;
        const reserved = Buffer.alloc(8);
        reserved[5] = connection.metadata ? 16 : 0;
        socket.write(
            Buffer.concat([hello.subarray(0, 20), reserved, this.hash, Buffer.alloc(20, 0x53)])
        );
        if (!connection.metadata) {
            this.data_count += 1;
            socket.write(Buffer.concat([frame(Buffer.from([5, 0xc0])), frame(Buffer.from([1]))]));
        }
    }

    private message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (is_data_handshake(payload)) {
            connection.metadata = false;
            this.data_count += 1;
            socket.write(Buffer.concat([frame(Buffer.from([5, 0xc0])), frame(Buffer.from([1]))]));
        } else if (connection.metadata) {
            this.metadata_message(socket, connection, payload);
        } else if (payload[0] === 6) {
            assert.equal(payload.length, 13);
            this.requests += 1;
            assert(this.requests <= 128);
            if (this.blocked) {
                assert(this.waiting.length < 64);
                this.waiting.push({ request: Buffer.from(payload), socket });
            } else {
                Origin.respond(socket, payload);
            }
        }
    }

    private metadata_message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (payload[0] === 20 && payload[1] === 0) {
            socket.write(
                frame(
                    Buffer.from(
                        `\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${this.metadata_bytes.length}ee`
                    )
                )
            );
        } else if (payload[0] === 20 && payload[1] === 7) {
            assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
            if (!connection.counted) {
                connection.counted = true;
                this.metadata_count += 1;
            }
            socket.write(
                frame(
                    Buffer.concat([
                        Buffer.from(
                            "\x14\x01d8:msg_typei1e5:piecei0e10:total_sizei" +
                                `${this.metadata_bytes.length}ee`
                        ),
                        this.metadata_bytes,
                    ])
                )
            );
        }
    }

    private static respond(socket: Socket, request: Buffer): void {
        const index = request.readUInt32BE(1);
        const begin = request.readUInt32BE(5);
        const length = request.readUInt32BE(9);
        const offset = index * piece_bytes + begin;
        assert(index < 2 && length > 0 && length <= 16_384);
        assert(offset + length <= Math.min((index + 1) * piece_bytes, data.length));
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([7]),
                    request.subarray(1, 9),
                    data.subarray(offset, offset + length),
                ])
            )
        );
    }
}

export class Client {
    read_timeout_ms = 3000;
    readonly socket: Socket;
    readonly iterator: AsyncIterator<string | Buffer>;
    identity = Buffer.alloc(0);
    private pending = Buffer.alloc(0);
    private metadata_id = 0;
    private messages = 0;
    private readonly closure: Promise<void>;

    private constructor(socket: Socket) {
        this.socket = socket;
        this.iterator = socket[Symbol.asyncIterator]();
        this.closure = new Promise((resolve) => socket.once("close", resolve));
    }

    static async connect(address: string): Promise<Client> {
        const separator = address.lastIndexOf(":");
        assert(separator > 0);
        const socket = createConnection({
            host: address.slice(0, separator),
            port: Number(address.slice(separator + 1)),
        });
        clients.add(socket);
        socket.on("close", () => clients.delete(socket));
        socket.on("error", () => undefined);
        socket.setNoDelay(true);
        const timeout = setTimeout(
            () => socket.destroy(new Error("AutoSeedConnectDeadline")),
            2000
        );
        try {
            await new Promise<void>((resolve, reject) => {
                socket.once("connect", resolve);
                socket.once("error", reject);
            });
            return new Client(socket);
        } catch (cause) {
            socket.destroy();
            throw cause;
        } finally {
            clearTimeout(timeout);
        }
    }

    async read(length: number): Promise<Buffer> {
        assert(length > 0 && length <= 65_536);
        while (this.pending.length < length) {
            const timeout = setTimeout(
                () => this.socket.destroy(new Error("AutoSeedReadDeadline")),
                this.read_timeout_ms
            );
            try {
                const result = await this.iterator.next();
                assert(!result.done, "UnexpectedEndOfStream");
                const bytes = Buffer.from(result.value);
                assert(this.pending.length + bytes.length <= 131_072);
                this.pending = Buffer.concat([this.pending, bytes]);
            } finally {
                clearTimeout(timeout);
            }
        }
        const result = this.pending.subarray(0, length);
        this.pending = this.pending.subarray(length);
        return result;
    }

    async message(): Promise<Buffer> {
        assert(++this.messages <= 128);
        const length = (await this.read(4)).readUInt32BE(0);
        assert(length <= 32_774);
        return length === 0 ? Buffer.alloc(0) : this.read(length);
    }

    async hello(extensions = true): Promise<void> {
        const reserved = Buffer.alloc(8);
        reserved[5] = extensions ? 16 : 0;
        const peer_id = Buffer.alloc(20, 0x54);
        assert(this.socket.localPort);
        peer_id.writeUInt16BE(this.socket.localPort, 18);
        this.socket.write(
            Buffer.concat([Buffer.from("\x13BitTorrent protocol"), reserved, info_hash, peer_id])
        );
        const hello = await this.read(68);
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), info_hash);
        this.identity = Buffer.from(hello.subarray(48, 68));
        if (extensions) {
            const response = await this.message();
            assert.equal(response[0], 20);
            assert.equal(response[1], 0);
            const fields = response.subarray(2).toString();
            this.metadata_id = Number(fields.match(metadata_id_pattern)?.groups?.id);
            assert(this.metadata_id > 0 && this.metadata_id < 256);
            assert.equal(Number(fields.match(metadata_size_pattern)?.groups?.size), info.length);
        }
        assert.deepEqual(await this.message(), Buffer.from([5, 0xc0]));
    }

    async metadata(): Promise<void> {
        assert(this.metadata_id > 0);
        this.socket.write(frame(Buffer.from("\x14\x00d1:md11:ut_metadatai7eee")));
        this.socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([20, this.metadata_id]),
                    Buffer.from("d8:msg_typei0e5:piecei0ee"),
                ])
            )
        );
        const prefix = Buffer.from(
            `\x14\x07d8:msg_typei1e5:piecei0e10:total_sizei${info.length}ee`
        );
        assert.deepEqual(await this.message(), Buffer.concat([prefix, info]));
    }

    async interested(): Promise<void> {
        this.socket.write(frame(Buffer.from([2])));
        assert.deepEqual(await this.message(), Buffer.from([1]));
    }

    async block(index: number, begin: number, length: number): Promise<Buffer> {
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(index, 1);
        request.writeUInt32BE(begin, 5);
        request.writeUInt32BE(length, 9);
        this.socket.write(frame(request));
        const response = await this.message();
        assert.equal(response[0], 7);
        assert.deepEqual(response.subarray(1, 9), request.subarray(1, 9));
        assert.equal(response.length, 9 + length);
        assert.deepEqual(
            response.subarray(9),
            data.subarray(index * piece_bytes + begin, index * piece_bytes + begin + length)
        );
        return response.subarray(9);
    }

    async closed(): Promise<void> {
        if (this.socket.closed) {
            return;
        }
        this.socket.resume();
        let timeout: ReturnType<typeof setTimeout> | undefined;
        try {
            await Promise.race([
                this.closure,
                new Promise<never>((_resolve, reject) => {
                    timeout = setTimeout(() => {
                        this.socket.destroy();
                        reject(new Error("AutoSeedCloseDeadline"));
                    }, 3000);
                }),
            ]);
        } finally {
            clearTimeout(timeout);
        }
    }

    async close(): Promise<void> {
        const completion = this.closed();
        this.socket.end();
        await completion;
    }
}

export function cleanup_clients(): void {
    for (const client of clients) {
        client.destroy();
    }
}
