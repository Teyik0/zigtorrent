import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket, type Socket as Datagram, type RemoteInfo } from "node:dgram";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { until } from "./auto_seed_fixture.ts";
import { is_data_handshake } from "./data_handshake.ts";
import { fill, proof, tree } from "./large_v2_fixture.ts";
import { report_socket_errors } from "./udp_errors.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";
import { dispose } from "./v2_selection_announce_fixture.ts";
import type { Session } from "./v2_selection_tracker.ts";
import { DownloadControls } from "./v2_upload_controls.ts";

export { until } from "./auto_seed_fixture.ts";
export { dispose } from "./v2_selection_announce_fixture.ts";
export const piece_bytes = 131_072;
export const file_bytes = 262_145;
export const names = ["a", "nested/c", "nested/empty"] as const;
export type Route = "direct" | "btmh" | "btih" | "dual";
export type Request = { connection: number; piece: number; begin: number; length: number };
const protocol = Buffer.from("\x13BitTorrent protocol");
const metadata_request = Buffer.from("d8:msg_typei0e5:piecei0ee");

function bytes(offset: number): Buffer {
    const value = Buffer.alloc(file_bytes);
    for (let begin = 0; begin < value.length; begin += 16_384) {
        fill(value.subarray(begin, Math.min(begin + 16_384, value.length)), offset + begin);
    }
    return value;
}

export function fixture(hybrid: boolean) {
    const data = [bytes(0), bytes(file_bytes)] as const;
    const trees = [tree(file_bytes, 0), tree(file_bytes, file_bytes)] as const;
    const layers = trees
        .map((value) => ({
            bytes: value.nodes.subarray(4 * 32, 7 * 32),
            root: value.root,
        }))
        .sort((left, right) => Buffer.compare(left.root, right.root));
    const entry = (index: number) =>
        Buffer.concat([
            Buffer.from(`d0:d6:lengthi${file_bytes}e11:pieces root32:`),
            trees[index]?.root ?? Buffer.alloc(0),
            Buffer.from("ee"),
        ]);
    const sha1: Buffer[] = [];
    for (const [index, file] of data.entries()) {
        for (let offset = 0; offset < file.length; offset += piece_bytes) {
            const hash = createHash("sha1").update(file.subarray(offset, offset + piece_bytes));
            if (index === 0 && offset === piece_bytes * 2) {
                hash.update(Buffer.alloc(piece_bytes - 1));
            }
            sha1.push(hash.digest());
        }
    }
    const files =
        `5:filesld6:lengthi${file_bytes}e4:pathl1:aee` +
        `d4:attr1:p6:lengthi${piece_bytes - 1}e4:pathl4:.pad6:131071ee` +
        `d6:lengthi${file_bytes}e4:pathl6:nested1:cee` +
        "d6:lengthi0e4:pathl6:nested5:emptyeee";
    const info = Buffer.concat([
        Buffer.from("d9:file treed1:a"),
        entry(0),
        Buffer.from("6:nestedd1:c"),
        entry(1),
        Buffer.from("5:emptyd0:d6:lengthi0eeeee"),
        Buffer.from(hybrid ? files : ""),
        Buffer.from(`12:meta versioni2e4:name6:policy12:piece lengthi${piece_bytes}e`),
        ...(hybrid ? [Buffer.from("6:pieces120:"), Buffer.concat(sha1)] : []),
        Buffer.from("e"),
    ]);
    return {
        data,
        hash: createHash("sha256").update(info).digest(),
        hash_v1: createHash("sha1").update(info).digest(),
        hybrid,
        info,
        torrent: Buffer.concat([
            Buffer.from("d4:info"),
            info,
            Buffer.from("12:piece layersd"),
            ...layers.flatMap((layer) => [
                Buffer.from("32:"),
                layer.root,
                Buffer.from("96:"),
                layer.bytes,
            ]),
            Buffer.from("ee"),
        ]),
        trees,
    };
}
export type Fixture = ReturnType<typeof fixture>;

export function frame(payload: Uint8Array): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.byteLength);
    return Buffer.concat([header, payload]);
}

class Decoder {
    readonly bytes = Buffer.alloc(131_072);
    readonly hello: (bytes: Buffer) => void;
    readonly message: (bytes: Buffer) => void;
    used = 0;
    greeted = Boolean(false);
    frames = 0;

    constructor(hello: (bytes: Buffer) => void, message: (bytes: Buffer) => void) {
        this.hello = hello;
        this.message = message;
    }

    push(bytes: Buffer): void {
        assert(this.used + bytes.length <= this.bytes.length);
        bytes.copy(this.bytes, this.used);
        this.used += bytes.length;
        if (!this.greeted) {
            if (this.used < 68) {
                return;
            }
            assert.deepEqual(this.bytes.subarray(0, 20), protocol);
            this.hello(this.bytes.subarray(0, 68));
            this.consume(68);
            this.greeted = true;
        }
        for (let count = 0; this.used >= 4; count += 1) {
            assert(count < 64 && ++this.frames <= 8192);
            const length = this.bytes.readUInt32BE();
            assert(length <= 18_033);
            if (this.used < length + 4) {
                return;
            }
            this.message(this.bytes.subarray(4, length + 4));
            this.consume(length + 4);
        }
    }

    private consume(length: number): void {
        this.bytes.copyWithin(0, length, this.used);
        this.used -= length;
    }
}

export class Watch {
    readonly value: Fixture;
    readonly requests: Request[] = [];
    readonly masks: Buffer[] = [];
    readonly controls: string[] = [];
    readonly allowed = new Set<number>();
    connections = 0;
    attempts = 0;
    metadata_requests = 0;
    layer_requests = 0;
    upload_bytes = 0;
    upload_proofs = 0;
    failure: unknown = null;
    probe = Boolean(false);
    readonly started_ms = Date.now();

    constructor(value: Fixture) {
        this.value = value;
    }

    attempt(): void {
        assert(++this.attempts <= 512);
    }

    control(direction: string, port: number, bytes: Buffer): void {
        if (bytes[0] === 1) {
            return;
        }
        if (this.controls.length === 96) {
            this.controls.shift();
        }
        this.controls.push(
            `${Date.now() - this.started_ms}/${direction}/${port}/` +
                `${bytes[0]}/${bytes.readUInt16BE(2)}/${bytes.readUInt16BE(16)}/` +
                `${bytes.readUInt16BE(18)}`
        );
    }

    hello(bytes: Buffer): number {
        assert(++this.connections <= 128);
        const hash = bytes.subarray(28, 48);
        assert(hash.equals(this.value.hash.subarray(0, 20)) || hash.equals(this.value.hash_v1));
        return this.connections;
    }

    receive(id: number, payload: Buffer): Request | null {
        if (payload[0] === 5) {
            assert.equal(payload.length, 2);
            assert(this.masks.length < 128);
            this.masks.push(Buffer.from(payload.subarray(1)));
        } else if (
            payload[0] === 20 &&
            payload[1] !== 0 &&
            payload.subarray(2).equals(metadata_request)
        ) {
            assert(++this.metadata_requests <= 16);
        } else if (payload[0] === 21) {
            assert(++this.layer_requests <= 32);
        } else if (payload[0] === 7) {
            this.upload(payload);
        } else if (payload[0] === 22) {
            assert.deepEqual(payload, expected_proof(this.value));
            assert(++this.upload_proofs <= 4);
        }
        if (payload[0] !== 6) {
            return null;
        }
        assert.equal(payload.length, 13);
        const request = {
            begin: payload.readUInt32BE(5),
            connection: id,
            length: payload.readUInt32BE(9),
            piece: payload.readUInt32BE(1),
        };
        assert(request.piece < 6 && request.begin % 16_384 === 0);
        assert(request.length > 0 && request.length <= 16_384);
        const piece_length = request.piece % 3 === 2 ? 1 : piece_bytes;
        assert(request.begin + request.length <= piece_length);
        assert(this.requests.length < 4096);
        this.requests.push(request);
        return request;
    }

    private upload(payload: Buffer): void {
        assert.equal(payload.length, 266);
        assert.equal(payload.readUInt32BE(1), 3);
        assert.equal(payload.readUInt32BE(5), 0);
        assert.deepEqual(payload.subarray(9), this.value.data[1].subarray(0, 257));
        this.upload_bytes += 257;
        assert(this.upload_bytes <= 1028);
    }
}

function probe_request(value: Fixture): Buffer {
    const request = Buffer.alloc(49);
    request[0] = 21;
    value.trees[1].root.copy(request, 1);
    request.writeUInt32BE(2, 41);
    request.writeUInt32BE(4, 45);
    return request;
}

function expected_proof(value: Fixture): Buffer {
    const response = proof(value.trees[1], probe_request(value));
    assert(response);
    return response;
}

type Waiting = { socket: Socket; request: Request };
type Client = { id: number; announced: boolean; probe: boolean; controls: DownloadControls };

class TcpSource {
    readonly watch: Watch;
    readonly waiting: Waiting[] = [];
    readonly sockets = new Set<Socket>();
    readonly server = createServer((socket) => {
        try {
            this.connect(socket);
        } catch (error) {
            this.watch.failure ??= error;
            socket.destroy();
        }
    });
    address = "";
    denied = Boolean(false);

    constructor(watch: Watch) {
        this.watch = watch;
    }

    async listen(): Promise<void> {
        await new Promise<void>((ready, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", ready);
        });
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.address = `127.0.0.1:${address.port}`;
    }

    private connect(socket: Socket): void {
        this.watch.attempt();
        if (this.denied) {
            socket.destroy();
            return;
        }
        assert(this.sockets.size < 4);
        this.sockets.add(socket);
        const client: Client = {
            announced: false,
            controls: new DownloadControls(6),
            id: 0,
            probe: false,
        };
        const decoder = new Decoder(
            (hello) => {
                client.id = this.watch.hello(hello);
                const response = Buffer.from(hello);
                response.fill(0, 20, 28);
                response[25] = 16;
                response.fill(0x71, 48, 68);
                socket.write(response);
            },
            (payload) => this.message(socket, client, payload)
        );
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET" && error.code !== "EPIPE") {
                this.watch.failure ??= error;
            }
        });
        socket.on("close", () => {
            this.sockets.delete(socket);
            for (let index = this.waiting.length - 1; index >= 0; index -= 1) {
                if (this.waiting[index]?.socket === socket) {
                    this.waiting.splice(index, 1);
                }
            }
        });
        socket.on("data", (bytes) => {
            try {
                decoder.push(Buffer.from(bytes));
            } catch (error) {
                this.watch.failure ??= error;
                socket.destroy();
            }
        });
    }

    private message(socket: Socket, client: Client, payload: Buffer): void {
        const request = this.watch.receive(client.id, payload);
        if ((is_data_handshake(payload) || payload[0] === 5) && !client.announced) {
            client.announced = true;
            socket.write(Buffer.concat([frame(Buffer.from([5, 0xfc])), frame(Buffer.from([1]))]));
            if (this.watch.probe) {
                socket.write(frame(Buffer.from([2])));
            }
        }
        if (payload[0] === 5 || payload[0] === 4) {
            client.controls.receive(payload);
        }
        if (payload[0] === 20 && !is_data_handshake(payload)) {
            this.metadata(socket, payload);
        } else if (payload[0] === 21) {
            const tree = this.watch.value.trees.find((value) =>
                value.root.equals(payload.subarray(1, 33))
            );
            assert(tree);
            const response = proof(tree, payload);
            assert(response);
            socket.write(frame(response));
        } else if (payload[0] === 1 && this.watch.probe && !client.probe) {
            client.probe = true;
            const query = Buffer.alloc(13);
            query[0] = 6;
            query.writeUInt32BE(3, 1);
            query.writeUInt32BE(257, 9);
            socket.write(Buffer.concat([frame(query), frame(probe_request(this.watch.value))]));
        } else if (request) {
            if (this.watch.allowed.has(request.piece)) {
                this.reply(socket, request);
            } else {
                assert(this.waiting.length < 32);
                this.waiting.push({ request, socket });
            }
        } else if (payload[0] === 8) {
            this.cancel(socket, payload);
        }
    }

    private metadata(socket: Socket, payload: Buffer): void {
        const { info } = this.watch.value;
        if (payload[1] === 0) {
            socket.write(
                frame(
                    Buffer.from(`\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${info.length}ee`)
                )
            );
            return;
        }
        assert.equal(payload[1], 7);
        assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from(`\x14\x01d8:msg_typei1e5:piecei0e10:total_sizei${info.length}ee`),
                    info,
                ])
            )
        );
    }

    private reply(socket: Socket, request: Request): void {
        if (socket.destroyed) {
            return;
        }
        const header = Buffer.alloc(9);
        header[0] = 7;
        header.writeUInt32BE(request.piece, 1);
        header.writeUInt32BE(request.begin, 5);
        const file = this.watch.value.data[request.piece < 3 ? 0 : 1];
        const offset = (request.piece % 3) * piece_bytes + request.begin;
        assert(socket.writableLength <= 1024 * 1024);
        socket.write(
            frame(Buffer.concat([header, file.subarray(offset, offset + request.length)]))
        );
    }

    private cancel(socket: Socket, payload: Buffer): void {
        for (let index = this.waiting.length - 1; index >= 0; index -= 1) {
            const item = this.waiting[index];
            if (
                item?.socket === socket &&
                item.request.piece === payload.readUInt32BE(1) &&
                item.request.begin === payload.readUInt32BE(5)
            ) {
                this.waiting.splice(index, 1);
            }
        }
    }

    release(): void {
        for (let index = this.waiting.length - 1; index >= 0; index -= 1) {
            const item = this.waiting[index];
            if (item && this.watch.allowed.has(item.request.piece)) {
                this.waiting.splice(index, 1);
                this.reply(item.socket, item.request);
            }
        }
    }

    async close(): Promise<void> {
        this.offline();
        if (this.server.listening) {
            await new Promise<void>((closed) => this.server.close(() => closed()));
        }
    }

    offline(): void {
        this.denied = true;
        for (const socket of this.sockets) {
            socket.destroy();
        }
    }
}

type Reorder = { sequence: number; bytes?: Buffer };

class Flow {
    readonly socket = createSocket("udp4");
    readonly decoder: Decoder;
    readonly waiting: Buffer[] = [];
    readonly reordered: Reorder[] = Array.from({ length: 64 }, () => ({ sequence: 0 }));
    client_port = 0;
    receive_id = 0;
    sequence = 0;
    piece: number | undefined;
    active = Boolean(false);
    id = 0;

    constructor(watch: Watch) {
        this.decoder = new Decoder(
            (hello) => {
                this.id = watch.hello(hello);
            },
            (payload) => {
                const request = watch.receive(this.id, payload);
                if (request) {
                    this.piece = request.piece;
                }
            }
        );
    }

    initialize(port: number, bytes: Buffer): void {
        this.client_port = port;
        this.receive_id = (bytes.readUInt16BE(2) + 1) % 65_536;
        this.sequence = (bytes.readUInt16BE(16) + 1) % 65_536;
        this.active = true;
        this.piece = undefined;
        this.decoder.used = 0;
        this.decoder.greeted = false;
        this.decoder.frames = 0;
        this.waiting.length = 0;
        for (const item of this.reordered) {
            item.bytes = undefined;
        }
    }

    observe(bytes: Buffer): void {
        const sequence = bytes.readUInt16BE(16);
        const distance = (sequence - this.sequence + 65_536) % 65_536;
        if (distance >= 32_768) {
            return;
        }
        assert(distance < 64);
        const slot = this.reordered[sequence % 64];
        assert(slot);
        if (slot.bytes) {
            assert.equal(slot.sequence, sequence);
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
        slot.sequence = sequence;
        slot.bytes = Buffer.from(bytes.subarray(offset));
        for (let count = 0; count < 64; count += 1) {
            const next = this.reordered[this.sequence % 64];
            if (!next?.bytes || next.sequence !== this.sequence) {
                return;
            }
            this.decoder.push(next.bytes);
            next.bytes = undefined;
            this.sequence = (this.sequence + 1) % 65_536;
        }
    }
}

class UtpSource {
    readonly watch: Watch;
    readonly socket = createSocket("udp4");
    readonly flows: Flow[];
    readonly bound = new Set<Datagram>();
    address = "";
    upstream = 0;
    packets = 0;

    constructor(watch: Watch) {
        this.watch = watch;
        this.flows = Array.from({ length: 8 }, () => new Flow(watch));
    }

    async listen(upstream: number): Promise<void> {
        this.upstream = upstream;
        const port = await this.bind(this.socket);
        this.address = `127.0.0.1:${port}`;
        for (const flow of this.flows) {
            await this.bind(flow.socket);
            flow.socket.on("message", (bytes, remote) => {
                try {
                    assert.equal(remote.address, "127.0.0.1");
                    assert.equal(remote.port, upstream);
                    this.admit(bytes);
                    this.watch.control("server", flow.client_port, bytes);
                    if (
                        bytes[0] === 1 &&
                        flow.piece !== undefined &&
                        !this.watch.allowed.has(flow.piece)
                    ) {
                        assert(flow.waiting.length < 512);
                        flow.waiting.push(Buffer.from(bytes));
                    } else {
                        this.socket.send(bytes, flow.client_port, "127.0.0.1");
                    }
                } catch (error) {
                    this.watch.failure ??= error;
                }
            });
        }
        this.socket.on("message", (bytes, remote) => {
            try {
                this.receive(bytes, remote.port, remote.address);
            } catch (error) {
                this.watch.failure ??= error;
            }
        });
    }

    private async bind(socket: Datagram): Promise<number> {
        report_socket_errors(socket, (error) => {
            this.watch.failure ??= error;
        });
        await bounded(
            new Promise<void>((ready, reject) => {
                socket.once("error", reject);
                socket.bind(0, "127.0.0.1", ready);
            })
        );
        this.bound.add(socket);
        return socket.address().port;
    }

    private receive(bytes: Buffer, port: number, address: string): void {
        assert.equal(address, "127.0.0.1");
        this.admit(bytes);
        this.watch.control("client", port, bytes);
        const id = bytes.readUInt16BE(2);
        const syn = bytes[0] === 0x41;
        if (syn) {
            this.watch.attempt();
        }
        let flow = this.find_flow(port, id, syn);
        if (!flow && syn) {
            flow = this.flows.find((item) => !item.active);
            assert(flow);
            flow.initialize(port, bytes);
        }
        assert(flow);
        if (bytes[0] === 1) {
            flow.observe(bytes);
        }
        if (bytes[0] === 0x11 || bytes[0] === 0x31) {
            flow.active = false;
            flow.waiting.length = 0;
        }
        flow.socket.send(bytes, this.upstream, "127.0.0.1");
    }

    private find_flow(port: number, id: number, syn: boolean): Flow | undefined {
        const receive_id = syn ? (id + 1) % 65_536 : id;
        return this.flows.find(
            (flow) => flow.client_port === port && flow.receive_id === receive_id
        );
    }

    private admit(bytes: Buffer): void {
        assert(++this.packets <= 65_536);
        assert(bytes.length >= 20 && bytes.length <= 1500);
    }

    release(): void {
        for (const flow of this.flows) {
            if (flow.active && flow.piece !== undefined && this.watch.allowed.has(flow.piece)) {
                for (const bytes of flow.waiting.splice(0)) {
                    this.socket.send(bytes, flow.client_port, "127.0.0.1");
                }
            }
        }
    }

    async close(): Promise<void> {
        await dispose(
            [...this.bound].map((socket) => async () => {
                await new Promise<void>((closed) => socket.close(closed));
            })
        );
        this.bound.clear();
    }
}

export class Source {
    readonly value: Fixture;
    readonly watch: Watch;
    readonly tcp: TcpSource;
    readonly udp: UtpSource;
    readonly transport: "tcp" | "utp";
    api: Engine | undefined;
    seed_handle: number | undefined;
    directory = "";
    address = "";

    constructor(hybrid: boolean, transport: "tcp" | "utp") {
        this.value = fixture(hybrid);
        this.watch = new Watch(this.value);
        this.tcp = new TcpSource(this.watch);
        this.udp = new UtpSource(this.watch);
        this.transport = transport;
    }

    async listen(api: Engine): Promise<void> {
        this.api = api;
        this.directory = await mkdtemp(join(tmpdir(), "zt-v2-file-policy-"));
        if (this.transport === "tcp") {
            await this.tcp.listen();
            this.address = this.tcp.address;
            return;
        }
        const output = join(this.directory, "source");
        await mkdir(join(output, "nested"), { recursive: true });
        for (const [index, name] of names.entries()) {
            await writeFile(join(output, name), this.value.data[index] ?? Buffer.alloc(0));
        }
        const handle = unwrap(
            await api.start_seed({
                announce_trackers: false,
                listen_address: "127.0.0.1:0",
                source_path: output,
                torrent: this.value.torrent,
                transport: "utp",
            })
        );
        this.seed_handle = handle;
        const ready = await until(
            async () => unwrap(await api.snapshot(handle)),
            (snapshot) => {
                assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "SeedFailed");
                return snapshot.listening;
            }
        );
        assert(ready.bound_address);
        await this.udp.listen(Number(ready.bound_address.split(":").at(-1)));
        this.address = this.udp.address;
    }

    magnet(route: Route): string {
        const first =
            route === "btih"
                ? `btih:${this.value.hash_v1.toString("hex")}`
                : `btmh:1220${this.value.hash.toString("hex")}`;
        const second = route === "dual" ? `&xt=urn:btih:${this.value.hash_v1.toString("hex")}` : "";
        return `magnet:?xt=urn:${first}${second}&x.pe=${this.address}`;
    }

    allow(pieces: readonly number[]): void {
        this.watch.allowed.clear();
        for (const piece of pieces) {
            this.watch.allowed.add(piece);
        }
        this.tcp.release();
        this.udp.release();
    }

    healthy(): void {
        assert.equal(this.watch.failure, null);
    }

    async seed_snapshot(): Promise<TransferSnapshot | null> {
        if (!this.api || this.seed_handle === undefined) {
            return null;
        }
        return unwrap(await this.api.snapshot(this.seed_handle));
    }

    async offline(): Promise<void> {
        this.tcp.offline();
        if (this.seed_handle !== undefined) {
            assert(this.api);
            const handle = this.seed_handle;
            this.seed_handle = undefined;
            unwrap(await this.api.remove(handle));
        }
    }

    async close(): Promise<void> {
        await dispose([
            () => this.offline(),
            () => this.tcp.close(),
            () => this.udp.close(),
            () => rm(this.directory, { force: true, recursive: true }),
        ]);
    }
}

export class PolicyTracker {
    readonly socket = createSocket("udp4");
    readonly sessions: Session[] = [];
    readonly mirror_sessions: Session[] = [];
    readonly hash: Buffer;
    readonly mirror: Buffer | undefined;
    readonly peer_port: number;
    readonly completed: () => void;
    callbacks = 0;
    failure: unknown = null;
    url = "";

    constructor(hash: Buffer, peer_port: number, completed: () => void, mirror?: Buffer) {
        this.hash = hash;
        this.mirror = mirror;
        this.peer_port = peer_port;
        this.completed = completed;
    }

    private announced_sessions(hash: Buffer): Session[] {
        if (hash.equals(this.hash)) {
            return this.sessions;
        }
        assert(this.mirror?.equals(hash), "UnexpectedAnnouncedHash");
        return this.mirror_sessions;
    }

    async listen(): Promise<void> {
        this.socket.on("message", (bytes, remote) => {
            try {
                this.receive(bytes, remote);
            } catch (error) {
                this.failure ??= error;
            }
        });
        report_socket_errors(this.socket, (error) => {
            this.failure ??= error;
        });
        await bounded(
            new Promise<void>((ready, reject) => {
                this.socket.once("error", reject);
                this.socket.bind(0, "127.0.0.1", ready);
            })
        );
        this.url = `udp://127.0.0.1:${this.socket.address().port}/selected`;
    }

    private receive(bytes: Buffer, remote: RemoteInfo): void {
        assert(++this.callbacks <= (this.mirror ? 128 : 64));
        assert.equal(remote.address, "127.0.0.1");
        assert(bytes.length >= 16 && bytes.length <= 110);
        const transaction = bytes.readUInt32BE(12);
        if (bytes.readUInt32BE(8) === 0) {
            assert.equal(bytes.length, 16);
            assert.equal(bytes.readBigUInt64BE(), 0x41727101980n);
            const response = Buffer.alloc(16);
            response.writeUInt32BE(transaction, 4);
            response.writeBigUInt64BE(1234n, 8);
            this.socket.send(response, remote.port, remote.address);
            return;
        }
        assert.equal(bytes.length, 110);
        assert.deepEqual(
            bytes.subarray(98),
            Buffer.concat([Buffer.from([2, 9]), Buffer.from("/selected"), Buffer.from([0])])
        );
        assert.equal(bytes.readUInt32BE(8), 1);
        assert.equal(bytes.readBigUInt64BE(), 1234n);
        const sessions = this.announced_sessions(bytes.subarray(16, 36));
        assert(bytes.readBigUInt64BE(72) <= 1028n);
        const event = bytes.readUInt32BE(80);
        assert(event <= 3);
        let session = sessions.at(-1);
        if (!session || session.events.at(-1)?.event === 3) {
            assert.equal(event, 2);
            assert(sessions.length < 2);
            session = {
                events: [],
                identity: Buffer.from(bytes.subarray(36, 56)),
                key: bytes.readUInt32BE(88),
                port: bytes.readUInt16BE(96),
            };
            sessions.push(session);
        }
        assert.deepEqual(bytes.subarray(36, 56), session.identity);
        assert.equal(bytes.readUInt32BE(88), session.key);
        assert.equal(bytes.readUInt16BE(96), session.port);
        assert(session.port > 0 && session.events.length < 8);
        if (event === 1) {
            this.completed();
        }
        session.events.push({
            downloaded: bytes.readBigUInt64BE(56),
            event,
            left: bytes.readBigUInt64BE(64),
        });
        const response = Buffer.alloc(26);
        response.writeUInt32BE(1);
        response.writeUInt32BE(transaction, 4);
        response.writeUInt32BE(1, 8);
        response.set([127, 0, 0, 1], 20);
        response.writeUInt16BE(this.peer_port, 24);
        this.socket.send(response, remote.port, remote.address);
    }

    async close(): Promise<void> {
        if (this.url !== "") {
            await bounded(new Promise<void>((closed) => this.socket.close(closed)));
            this.url = "";
        }
    }
}
