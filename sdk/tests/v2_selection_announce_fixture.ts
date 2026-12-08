import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createServer as create_http, type IncomingMessage, type ServerResponse } from "node:http";
import { createConnection, createServer, type Socket } from "node:net";
import { bounded } from "./v2_peer_fixture.ts";
import { type Session, Tracker } from "./v2_selection_tracker.ts";

export type Kind = "udp" | "http";
export type Announcer = {
    url: string;
    sessions: Session[];
    failure: unknown;
    listen(): Promise<void>;
    close(): Promise<void>;
};

export async function dispose(tasks: readonly (() => Promise<unknown>)[]): Promise<void> {
    const failures: unknown[] = [];
    for (const task of tasks) {
        try {
            await task();
        } catch (error) {
            failures.push(error);
        }
    }
    if (failures.length > 0) {
        throw new AggregateError(failures, "SelectionTrackerCleanupFailed");
    }
}
const binary_pattern = /^(?:%[\da-f]{2}){20}$/iu;

function parameter(raw: string, name: string): string {
    const fields = raw.slice(raw.indexOf("?") + 1).split("&");
    assert(fields.length <= 16);
    const values = fields.filter((field) => field.startsWith(`${name}=`));
    assert.equal(values.length, 1, name);
    return values[0]?.slice(name.length + 1) ?? "";
}

function binary(raw: string, name: string): Buffer {
    const value = parameter(raw, name);
    assert.match(value, binary_pattern);
    return Buffer.from(value.replaceAll("%", ""), "hex");
}

export function tracker(
    kind: Kind,
    hash: Buffer,
    peer_port: number,
    completed: () => void,
    mirror: Buffer | null = null
): Announcer {
    if (kind === "http") {
        return new HttpTracker(hash, peer_port, completed, mirror);
    }
    const result = new Tracker(hash, peer_port, mirror);
    result.socket.prependListener("message", (bytes: Buffer) => {
        if (bytes.length >= 98 && bytes.readUInt32BE(8) === 1 && bytes.readUInt32BE(80) === 1) {
            try {
                completed();
            } catch (error) {
                result.failure ??= error;
            }
        }
    });
    return result;
}

class HttpTracker {
    readonly server = create_http((request, response) => {
        try {
            this.receive(request, response);
        } catch (error) {
            this.failure ??= error;
            response.destroy();
        }
    });
    readonly hash: Buffer;
    readonly mirror: Buffer | null;
    readonly peer_port: number;
    readonly completed: () => void;
    readonly sessions: Session[] = [];
    readonly mirror_sessions: Session[] = [];
    failure: unknown = null;
    requests = 0;
    url = "";

    constructor(
        hash: Buffer,
        peer_port: number,
        completed: () => void,
        mirror: Buffer | null = null
    ) {
        this.hash = hash;
        this.mirror = mirror;
        this.peer_port = peer_port;
        this.completed = completed;
    }

    async listen(): Promise<void> {
        await bounded(
            new Promise<void>((ready, reject) => {
                this.server.once("error", reject);
                this.server.listen(0, "127.0.0.1", ready);
            })
        );
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.url = `http://127.0.0.1:${address.port}/selected/announce`;
    }

    private tracked(hash: Buffer): Session[] {
        if (this.mirror?.equals(hash)) {
            return this.mirror_sessions;
        }
        assert.deepEqual(hash, this.hash);
        return this.sessions;
    }

    private receive(request: IncomingMessage, response: ServerResponse): void {
        assert(++this.requests <= 32);
        assert.equal(request.method, "GET");
        const raw = request.url ?? "";
        assert(raw.length <= 2048 && raw.startsWith("/selected/announce?"));
        const sessions = this.tracked(binary(raw, "info_hash"));
        assert.equal(parameter(raw, "uploaded"), "0");
        const events: Record<string, number> = { completed: 1, started: 2, stopped: 3 };
        const event = events[new URL(raw, "http://localhost").searchParams.get("event") ?? ""] ?? 0;
        const identity = binary(raw, "peer_id");
        const key = Number(parameter(raw, "key"));
        const port = Number(parameter(raw, "port"));
        assert(Number.isInteger(key) && key >= 0 && key <= 0xff_ff_ff_ff);
        assert(Number.isInteger(port) && port > 0 && port <= 65_535);
        let session = sessions.at(-1);
        if (!session || session.events.at(-1)?.event === 3) {
            assert.equal(event, 2);
            assert(sessions.length < 2);
            session = { events: [], identity, key, port };
            sessions.push(session);
        }
        assert.deepEqual(identity, session.identity);
        assert.equal(key, session.key);
        assert.equal(port, session.port);
        assert(session.events.length < 8);
        if (event === 1) {
            this.completed();
        }
        session.events.push({
            downloaded: BigInt(parameter(raw, "downloaded")),
            event,
            left: BigInt(parameter(raw, "left")),
        });
        const compact = Buffer.from([127, 0, 0, 1, 0, 0]);
        compact.writeUInt16BE(this.peer_port, 4);
        const body = Buffer.concat([
            Buffer.from("d8:intervali1e5:peers6:"),
            compact,
            Buffer.from("e"),
        ]);
        response.writeHead(200, { "Content-Length": String(body.length) });
        response.end(body);
    }

    async close(): Promise<void> {
        if (this.server.listening) {
            this.server.closeAllConnections();
            await bounded(new Promise<void>((closed) => this.server.close(() => closed())));
        }
    }
}

export class HydrationGate {
    readonly server = createServer((client) => {
        try {
            this.connect(client);
        } catch (error) {
            this.failure ??= error;
            client.destroy();
        }
    });
    readonly sockets = new Set<Socket>();
    readonly held: { client: Socket; bytes: Buffer }[] = [];
    readonly upstream: number;
    readonly target: "metadata" | "layers";
    requests = 0;
    connections = 0;
    released = Boolean(false);
    failure: unknown = null;
    address = "";

    constructor(upstream: number, target: "metadata" | "layers" = "layers") {
        this.upstream = upstream;
        this.target = target;
    }

    async listen(): Promise<void> {
        await bounded(
            new Promise<void>((ready, reject) => {
                this.server.once("error", reject);
                this.server.listen(0, "127.0.0.1", ready);
            })
        );
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.address = `127.0.0.1:${address.port}`;
    }

    private connect(client: Socket): void {
        assert(++this.connections <= 4);
        const gated = this.connections === (this.target === "metadata" ? 1 : 2);
        const source = createConnection({ host: "127.0.0.1", port: this.upstream });
        this.sockets.add(client);
        this.sockets.add(source);
        for (const socket of [client, source]) {
            socket.on("error", (error: NodeJS.ErrnoException) => {
                if (error.code !== "ECONNRESET" && error.code !== "EPIPE") {
                    this.failure ??= error;
                }
            });
            socket.on("close", () => {
                this.sockets.delete(socket);
                client.destroy();
                source.destroy();
            });
        }
        let client_bytes = 0;
        client.on("data", (bytes: Buffer) => {
            try {
                client_bytes += bytes.length;
                assert(client_bytes <= 131_072);
                source.write(bytes);
            } catch (error) {
                this.failure ??= error;
                client.destroy();
                source.destroy();
            }
        });
        const state = { bytes: Buffer.alloc(0), hello: false, received: 0 };
        source.on("data", (bytes: Buffer) => {
            try {
                state.received += bytes.length;
                assert(state.received <= 262_144);
                if (!gated) {
                    client.write(bytes);
                    return;
                }
                assert(state.bytes.length + bytes.length <= 65_536);
                state.bytes = Buffer.concat([state.bytes, bytes]);
                this.consume(client, state);
            } catch (error) {
                this.failure ??= error;
                client.destroy();
                source.destroy();
            }
        });
    }

    private consume(client: Socket, state: { bytes: Buffer; hello: boolean }): void {
        if (!state.hello) {
            if (state.bytes.length < 68) {
                return;
            }
            client.write(state.bytes.subarray(0, 68));
            state.bytes = state.bytes.subarray(68);
            state.hello = true;
        }
        for (let count = 0; state.bytes.length >= 4; count += 1) {
            assert(count < 32);
            const length = state.bytes.readUInt32BE();
            assert(length <= 18_033);
            if (state.bytes.length < length + 4) {
                return;
            }
            const message = state.bytes.subarray(0, length + 4);
            state.bytes = state.bytes.subarray(length + 4);
            const metadata = this.target === "metadata" && message[4] === 20 && message[5] === 1;
            const layers = this.target === "layers" && message[4] === 22;
            if ((metadata || layers) && !this.released) {
                assert(this.held.length < 2);
                this.requests += 1;
                this.held.push({ bytes: Buffer.from(message), client });
            } else {
                client.write(message);
            }
        }
    }

    release(): void {
        this.released = true;
        for (const item of this.held.splice(0)) {
            assert(!item.client.destroyed);
            item.client.write(item.bytes);
        }
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        if (this.server.listening) {
            await bounded(new Promise<void>((closed) => this.server.close(() => closed())));
        }
    }
}

export class EmptyPeer {
    readonly server = createServer((socket) => {
        try {
            this.connect(socket);
        } catch (error) {
            this.failure ??= error;
            socket.destroy();
        }
    });
    readonly sockets = new Set<Socket>();
    readonly info: Buffer;
    readonly hash_v1: Buffer;
    readonly hash_v2: Buffer;
    requests = 0;
    connections = 0;
    address = "";
    failure: unknown = null;

    constructor(hybrid: boolean) {
        this.info = Buffer.from(
            "d9:file treed5:emptyd0:d6:lengthi0eeee" +
                (hybrid ? "5:filesld6:lengthi0e4:pathl5:emptyeee" : "") +
                "12:meta versioni2e4:name5:empty12:piece lengthi16384e" +
                (hybrid ? "6:pieces0:" : "") +
                "e"
        );
        this.hash_v1 = createHash("sha1").update(this.info).digest();
        this.hash_v2 = createHash("sha256").update(this.info).digest();
    }

    async listen(): Promise<void> {
        await bounded(
            new Promise<void>((ready, reject) => {
                this.server.once("error", reject);
                this.server.listen(0, "127.0.0.1", ready);
            })
        );
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.address = `127.0.0.1:${address.port}`;
    }

    private connect(socket: Socket): void {
        assert(++this.connections <= 2);
        this.sockets.add(socket);
        let bytes = Buffer.alloc(0);
        let hello = false;
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET" && error.code !== "EPIPE") {
                this.failure ??= error;
            }
        });
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("data", (chunk: Buffer) => {
            try {
                assert(bytes.length + chunk.length <= 4096);
                bytes = Buffer.concat([bytes, chunk]);
                if (!hello) {
                    if (bytes.length < 68) {
                        return;
                    }
                    this.hello(socket, bytes.subarray(0, 68));
                    bytes = bytes.subarray(68);
                    hello = true;
                }
                for (let count = 0; bytes.length >= 4; count += 1) {
                    assert(count < 16);
                    const length = bytes.readUInt32BE();
                    assert(length > 0 && length <= 1024);
                    if (bytes.length < length + 4) {
                        break;
                    }
                    this.message(socket, bytes.subarray(4, length + 4));
                    bytes = bytes.subarray(length + 4);
                }
            } catch (error) {
                this.failure ??= error;
                socket.destroy();
            }
        });
    }

    private hello(socket: Socket, bytes: Buffer): void {
        assert.equal(bytes.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        const topic = bytes.subarray(28, 48);
        assert(topic.equals(this.hash_v1) || topic.equals(this.hash_v2.subarray(0, 20)));
        const response = Buffer.from(bytes);
        response.fill(0, 20, 28);
        response[25] = 16;
        response.fill(0x65, 48, 68);
        socket.write(response);
        socket.write(
            frame(
                Buffer.from(`\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${this.info.length}ee`)
            )
        );
    }

    private message(socket: Socket, payload: Buffer): void {
        assert.equal(payload[0], 20);
        if (payload[1] === 0) {
            return;
        }
        assert.equal(payload[1], 7);
        assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
        assert(++this.requests <= 1);
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from(
                        `\x14\x01d8:msg_typei1e5:piecei0e10:total_sizei${this.info.length}ee`
                    ),
                    this.info,
                ])
            )
        );
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        if (this.server.listening) {
            await bounded(new Promise<void>((closed) => this.server.close(() => closed())));
        }
    }
}

function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}
