import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket, type Socket as Datagram } from "node:dgram";
import { mkdir, writeFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import { is_data_handshake } from "./data_handshake.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { Process } from "./v2_utp_fixture.ts";

export { until } from "./auto_seed_fixture.ts";
export { bounded } from "./v2_peer_fixture.ts";
export const piece_bytes = 131_072;
export const files = [
    { length: 131_071, name: "a", offset: 0 },
    { length: 1, name: "b", offset: 131_071 },
    { length: 0, name: "empty", offset: 131_072 },
    { length: 262_144, name: "high", offset: 131_072 },
    { length: 131_073, name: "tail", offset: 393_216 },
] as const;
export const data = Buffer.alloc(524_289);
for (let index = 0; index < data.length; index += 1) {
    data[index] = (index * 13 + 7) % 251;
}
const hashes: Buffer[] = [];
for (let offset = 0; offset < data.length; offset += piece_bytes) {
    hashes.push(
        createHash("sha1")
            .update(data.subarray(offset, offset + piece_bytes))
            .digest()
    );
}
export const info = Buffer.concat([
    Buffer.from("d5:filesl"),
    ...files.map((file) =>
        Buffer.from(`d6:lengthi${file.length}e4:pathl${file.name.length}:${file.name}ee`)
    ),
    Buffer.from(`e4:name6:policy12:piece lengthi${piece_bytes}e6:pieces100:`),
    Buffer.concat(hashes),
    Buffer.from("e"),
]);
export const hash = createHash("sha1").update(info).digest();
export const torrent = Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]);
const protocol = Buffer.from("\x13BitTorrent protocol");
const request_header = Buffer.from("d8:msg_typei0e5:piecei0ee");

export type Request = Readonly<{
    connection: number;
    piece: number;
    begin: number;
    length: number;
}>;
type Pending = { socket: Socket; request: Request };
type Callback = {
    hello: (bytes: Buffer, metadata: boolean) => void;
    message: (bytes: Buffer) => void;
};

export function frame(payload: Uint8Array): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.byteLength);
    return Buffer.concat([header, payload]);
}

class Decoder {
    readonly bytes = Buffer.alloc(131_072);
    used = 0;
    hello = Boolean(false);
    frames = 0;
    readonly callbacks: Callback;

    constructor(callbacks: Callback) {
        this.callbacks = callbacks;
    }

    push(bytes: Buffer): void {
        assert(this.used + bytes.length <= this.bytes.length);
        bytes.copy(this.bytes, this.used);
        this.used += bytes.length;
        if (!this.hello) {
            if (this.used < 68) {
                return;
            }
            const hello = this.bytes.subarray(0, 68);
            assert.deepEqual(hello.subarray(0, 20), protocol);
            assert.deepEqual(hello.subarray(28, 48), hash);
            this.callbacks.hello(hello, hello.readUInt8(25) % 32 >= 16);
            this.consume(68);
            this.hello = true;
        }
        for (let count = 0; this.used >= 4; count += 1) {
            assert(count < 64 && ++this.frames <= 4096);
            const length = this.bytes.readUInt32BE(0);
            assert(length <= 16_397);
            if (this.used < length + 4) {
                return;
            }
            this.callbacks.message(this.bytes.subarray(4, length + 4));
            this.consume(length + 4);
        }
    }

    private consume(length: number): void {
        this.bytes.copyWithin(0, length, this.used);
        this.used -= length;
    }
}

export class Model {
    readonly requests: Request[] = [];
    readonly blocked = new Set([0, 1, 2, 3, 4]);
    readonly data_connections = new Set<number>();
    readonly closed_connections = new Set<number>();
    metadata_count = 0;
    connections = 0;
    cancels = 0;
    failure: unknown;
    denied = Boolean(false);

    next(): number {
        this.connections += 1;
        assert(this.connections <= 128);
        return this.connections;
    }

    received(id: number, payload: Buffer): Request | null {
        if (is_data_handshake(payload)) {
            this.data_connections.add(id);
        }
        if (payload[0] === 20 && payload[1] !== 0 && payload.subarray(2).equals(request_header)) {
            this.metadata_count += 1;
            assert(this.metadata_count <= 16);
        }
        if (payload[0] === 8) {
            assert.equal(payload.length, 13);
            this.cancels += 1;
        }
        if (payload[0] !== 6) {
            return null;
        }
        assert.equal(payload.length, 13);
        const piece = payload.readUInt32BE(1);
        const begin = payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        assert(piece < 5 && begin % 16_384 === 0 && length > 0 && length <= 16_384);
        assert(begin + length <= Math.min(piece_bytes, data.length - piece * piece_bytes));
        assert(this.requests.length < 2048);
        this.data_connections.add(id);
        const result = { begin, connection: id, length, piece };
        this.requests.push(result);
        return result;
    }
}

type Connection = { id: number; decoder: Decoder; metadata: boolean };

class TcpPeer {
    readonly model: Model;
    readonly tag: number;
    readonly server = createServer((socket) => {
        try {
            this.connect(socket);
        } catch (error) {
            this.model.failure ??= error;
            socket.destroy();
        }
    });
    readonly sockets = new Set<Socket>();
    readonly pending: Pending[] = [];
    port = Number(0);

    constructor(model: Model, tag: number) {
        this.model = model;
        this.tag = tag;
    }

    async listen(): Promise<void> {
        await new Promise<void>((ready, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", ready);
        });
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.port = address.port;
    }

    private connect(socket: Socket): void {
        const id = this.model.next();
        if (this.model.denied) {
            socket.destroy();
            return;
        }
        assert(this.sockets.size < 8);
        this.sockets.add(socket);
        const state: Connection = {
            decoder: new Decoder({
                hello: (hello, metadata) => this.hello(socket, state, hello, metadata),
                message: (bytes) => this.message(socket, state, bytes),
            }),
            id,
            metadata: true,
        };
        socket.on("close", () => {
            this.sockets.delete(socket);
            this.model.closed_connections.add(id);
            this.discard(id);
        });
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET" && error.code !== "EPIPE") {
                this.model.failure ??= error;
            }
        });
        socket.on("data", (bytes) => {
            try {
                state.decoder.push(typeof bytes === "string" ? Buffer.from(bytes) : bytes);
            } catch (error) {
                this.model.failure ??= error;
                socket.destroy();
            }
        });
    }

    private hello(socket: Socket, state: Connection, hello: Buffer, metadata: boolean): void {
        state.metadata = metadata;
        const reserved = Buffer.alloc(8);
        reserved[5] = metadata ? 16 : 0;
        TcpPeer.send(
            socket,
            Buffer.concat([hello.subarray(0, 20), reserved, hash, Buffer.alloc(20, this.tag)])
        );
        if (!metadata) {
            TcpPeer.announce(socket);
        }
    }

    private static announce(socket: Socket): void {
        TcpPeer.send(
            socket,
            Buffer.concat([frame(Buffer.from([5, 0xf8])), frame(Buffer.from([1]))])
        );
    }

    private message(socket: Socket, state: Connection, payload: Buffer): void {
        const request = this.model.received(state.id, payload);
        if (is_data_handshake(payload)) {
            state.metadata = false;
            TcpPeer.announce(socket);
            return;
        }
        if (state.metadata && payload[0] === 20) {
            TcpPeer.metadata(socket, payload);
        } else if (request) {
            if (this.model.blocked.has(request.piece)) {
                assert(this.pending.length < 32);
                this.pending.push({ request, socket });
            } else {
                TcpPeer.reply(socket, request);
            }
        } else if (payload[0] === 8) {
            const piece = payload.readUInt32BE(1);
            const begin = payload.readUInt32BE(5);
            for (let index = this.pending.length - 1; index >= 0; index -= 1) {
                const item = this.pending[index];
                if (
                    item?.request.connection === state.id &&
                    item.request.piece === piece &&
                    item.request.begin === begin
                ) {
                    this.pending.splice(index, 1);
                }
            }
        }
    }

    private static metadata(socket: Socket, payload: Buffer): void {
        if (payload[1] === 0) {
            TcpPeer.send(
                socket,
                frame(
                    Buffer.from(`\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${info.length}ee`)
                )
            );
        } else {
            assert.equal(payload[1], 7);
            assert(payload.subarray(2).equals(request_header));
            TcpPeer.send(
                socket,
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

    private static reply(socket: Socket, request: Request): void {
        const header = Buffer.alloc(9);
        header[0] = 7;
        header.writeUInt32BE(request.piece, 1);
        header.writeUInt32BE(request.begin, 5);
        const start = request.piece * piece_bytes + request.begin;
        TcpPeer.send(
            socket,
            frame(Buffer.concat([header, data.subarray(start, start + request.length)]))
        );
    }

    private static send(socket: Socket, bytes: Buffer): void {
        if (!socket.destroyed) {
            assert(socket.writableLength + bytes.length <= 1024 * 1024);
            socket.write(bytes);
        }
    }

    private discard(id: number): void {
        for (let index = this.pending.length - 1; index >= 0; index -= 1) {
            if (this.pending[index]?.request.connection === id) {
                this.pending.splice(index, 1);
            }
        }
    }

    release(): void {
        for (let index = this.pending.length - 1; index >= 0; index -= 1) {
            const item = this.pending[index];
            if (item && !this.model.blocked.has(item.request.piece)) {
                this.pending.splice(index, 1);
                TcpPeer.reply(item.socket, item.request);
            }
        }
    }

    disconnect(): void {
        for (const socket of this.sockets) {
            socket.destroy();
        }
    }

    async close(): Promise<void> {
        this.disconnect();
        if (this.server.listening) {
            await new Promise<void>((closed) => this.server.close(() => closed()));
        }
    }
}

type Reorder = { sequence: number; bytes?: Buffer };

class Flow {
    readonly socket = createSocket("udp4");
    readonly decoder: Decoder;
    readonly reordered: Reorder[] = Array.from({ length: 64 }, () => ({ sequence: 0 }));
    readonly pending: Buffer[] = [];
    active = Boolean(false);
    client_port = 0;
    receive_id = 0;
    next_sequence = 0;
    server_bytes = 0;
    id = 0;

    constructor(model: Model) {
        this.decoder = new Decoder({
            hello: () => undefined,
            message: (payload) => {
                model.received(this.id, payload);
            },
        });
    }

    initialize(model: Model, port: number, bytes: Buffer): void {
        this.id = model.next();
        this.active = true;
        this.client_port = port;
        this.receive_id = (bytes.readUInt16BE(2) + 1) % 65_536;
        this.next_sequence = (bytes.readUInt16BE(16) + 1) % 65_536;
        this.server_bytes = 0;
        this.decoder.used = 0;
        this.decoder.hello = Boolean(false);
        this.decoder.frames = 0;
        this.pending.length = 0;
        for (const entry of this.reordered) {
            entry.bytes = undefined;
        }
    }

    observe(bytes: Buffer): void {
        const sequence = bytes.readUInt16BE(16);
        const distance = (sequence - this.next_sequence + 65_536) % 65_536;
        if (distance >= 32_768) {
            return;
        }
        assert(distance < 64);
        const entry = this.reordered[sequence % 64];
        assert(entry);
        if (entry.bytes) {
            assert.equal(entry.sequence, sequence);
            return;
        }
        let [, extension] = bytes;
        let offset = 20;
        for (let depth = 0; extension !== 0; depth += 1) {
            assert(depth < 8 && offset + 2 <= bytes.length);
            extension = bytes[offset];
            const length = bytes[offset + 1];
            assert(length !== undefined && offset + 2 + length <= bytes.length);
            offset += 2 + length;
        }
        entry.sequence = sequence;
        entry.bytes = Buffer.from(bytes.subarray(offset));
        for (let count = 0; count < 64; count += 1) {
            const next = this.reordered[this.next_sequence % 64];
            if (!next?.bytes || next.sequence !== this.next_sequence) {
                return;
            }
            this.decoder.push(next.bytes);
            next.bytes = undefined;
            this.next_sequence = (this.next_sequence + 1) % 65_536;
        }
    }
}

async function bind(socket: Datagram): Promise<number> {
    await new Promise<void>((ready, reject) => {
        socket.once("error", reject);
        socket.bind(0, "127.0.0.1", ready);
    });
    return socket.address().port;
}

class UtpProxy {
    readonly model: Model;
    readonly socket = createSocket("udp4");
    readonly flows: Flow[];
    port = Number(0);
    packets = 0;
    gate = Boolean(true);

    constructor(model: Model) {
        this.model = model;
        this.flows = Array.from({ length: 8 }, () => new Flow(model));
    }

    async listen(upstream: number): Promise<void> {
        this.port = await bind(this.socket);
        report_socket_errors(this.socket, (error) => {
            this.model.failure ??= error;
        });
        for (const flow of this.flows) {
            await bind(flow.socket);
            flow.socket.on("error", (error) => {
                this.model.failure ??= error;
            });
            flow.socket.on("message", (bytes, remote) => {
                if (remote.address !== "127.0.0.1" || remote.port !== upstream) {
                    this.model.failure ??= new Error("UnexpectedSource");
                    return;
                }
                this.receive(flow, bytes);
            });
        }
        this.socket.on("message", (bytes, remote) => {
            try {
                assert.equal(remote.address, "127.0.0.1");
                this.admit(bytes);
                const id = bytes.readUInt16BE(2);
                let flow = this.flows.find(
                    (value) =>
                        value.client_port === remote.port &&
                        (bytes[0] === 0x41
                            ? value.receive_id === (id + 1) % 65_536
                            : value.receive_id === id)
                );
                if (!flow && bytes[0] === 0x41) {
                    flow = this.flows.find((value) => !value.active);
                    assert(flow);
                    flow.initialize(this.model, remote.port, bytes);
                }
                assert(flow);
                if (bytes[0] === 1) {
                    flow.observe(bytes);
                }
                if (bytes[0] === 0x11 || bytes[0] === 0x31) {
                    flow.active = false;
                    flow.pending.length = 0;
                    this.model.closed_connections.add(flow.id);
                }
                flow.socket.send(bytes, upstream, "127.0.0.1");
            } catch (error) {
                this.model.failure ??= error;
            }
        });
    }

    private admit(bytes: Buffer): void {
        this.packets += 1;
        assert(this.packets <= 65_536 && bytes.length >= 20 && bytes.length <= 1500);
    }

    private receive(flow: Flow, bytes: Buffer): void {
        try {
            this.admit(bytes);
            if (bytes[0] === 1) {
                flow.server_bytes += bytes.length - 20;
                if ((this.gate || this.model.denied) && flow.server_bytes > 1000) {
                    assert(flow.pending.length < 64);
                    flow.pending.push(Buffer.from(bytes));
                    return;
                }
            }
            this.socket.send(bytes, flow.client_port, "127.0.0.1");
        } catch (error) {
            this.model.failure ??= error;
        }
    }

    release(): void {
        this.gate = false;
        for (const flow of this.flows) {
            if (flow.active) {
                for (const bytes of flow.pending) {
                    this.socket.send(bytes, flow.client_port, "127.0.0.1");
                }
            }
            flow.pending.length = 0;
        }
    }

    async close(): Promise<void> {
        const results = await Promise.allSettled(
            [this.socket, ...this.flows.map((flow) => flow.socket)].map(
                (socket) =>
                    new Promise<void>((closed, reject) => {
                        try {
                            socket.close(closed);
                        } catch (error) {
                            if (
                                (error as NodeJS.ErrnoException).code ===
                                "ERR_SOCKET_DGRAM_NOT_RUNNING"
                            ) {
                                closed();
                            } else {
                                reject(error);
                            }
                        }
                    })
            )
        );
        assert(results.every((result) => result.status === "fulfilled"));
    }
}

export class Pair {
    readonly model = new Model();
    readonly tcp: TcpPeer[] = [];
    readonly udp: UtpProxy[] = [];
    readonly children: Process[] = [];
    readonly transport: "tcp" | "utp";
    uri = "";

    constructor(transport: "tcp" | "utp") {
        this.transport = transport;
    }

    async listen(directory: string, cli: string): Promise<void> {
        const addresses: string[] = [];
        if (this.transport === "tcp") {
            for (const tag of [0x50, 0x51]) {
                const peer = new TcpPeer(this.model, tag);
                this.tcp.push(peer);
                await peer.listen();
                addresses.push(`127.0.0.1:${peer.port}`);
            }
        } else {
            const source = join(directory, "source");
            await mkdir(source);
            for (const file of files) {
                await writeFile(
                    join(source, file.name),
                    data.subarray(file.offset, file.offset + file.length)
                );
            }
            const torrent_path = join(directory, "source.torrent");
            await writeFile(torrent_path, torrent);
            for (let index = 0; index < 2; index += 1) {
                const child = new Process(cli, [
                    "seed-utp",
                    torrent_path,
                    "127.0.0.1:0",
                    source,
                    "60000",
                    "0",
                ]);
                this.children.push(child);
                const proxy = new UtpProxy(this.model);
                this.udp.push(proxy);
                const endpoint = await child.address();
                await proxy.listen(Number(endpoint.split(":")[1]));
                addresses.push(`127.0.0.1:${proxy.port}`);
            }
        }
        this.uri =
            `magnet:?xt=urn:btih:${hash.toString("hex")}` +
            addresses.map((address) => `&x.pe=${address}`).join("");
    }

    release(piece?: number): void {
        if (piece === undefined) {
            this.model.blocked.clear();
        } else {
            this.model.blocked.delete(piece);
        }
        for (const peer of this.tcp) {
            peer.release();
        }
        for (const proxy of this.udp) {
            proxy.release();
        }
    }

    gate(): void {
        for (let piece = 0; piece < 5; piece += 1) {
            this.model.blocked.add(piece);
        }
        for (const proxy of this.udp) {
            proxy.gate = true;
        }
    }

    offline(value: boolean): void {
        this.model.denied = value;
        if (value) {
            for (const peer of this.tcp) {
                peer.disconnect();
            }
        }
    }

    healthy(): void {
        assert.equal(this.model.failure, undefined);
    }

    async close(): Promise<void> {
        const results = await Promise.allSettled([
            ...this.tcp.map((peer) => peer.close()),
            ...this.children.map((child) => child.stop()),
        ]);
        results.push(...(await Promise.allSettled(this.udp.map((proxy) => proxy.close()))));
        const failures = results.filter((result) => result.status === "rejected");
        if (failures.length !== 0) {
            throw new AggregateError(
                failures.map((result) => result.reason),
                "PairCleanupFailed"
            );
        }
    }
}
