import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const data = Buffer.from("native-pex-discovered-data");
const data_extension = /11:ut_metadatai0e|13:metadata_sizei/u;
const local_pex = /6:ut_pexi2e/u;
type Mode = "success" | "invalid" | "paused" | "private";
type Connection = {
    role: "relay" | "provider";
    phase: "hello" | "extension" | "metadata" | "data";
    pending: Buffer;
};
type Options = { name: string; mode: Mode; rendezvous?: () => Promise<void> };

function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

function advertise(socket: Socket): void {
    socket.write(Buffer.concat([frame(Buffer.from([5, 0x80])), frame(Buffer.from([1]))]));
}

function metainfo(private_source: boolean): Buffer {
    return Buffer.concat([
        Buffer.from(`d6:lengthi${data.length}e4:name3:pex12:piece lengthi32768e6:pieces20:`),
        createHash("sha1").update(data).digest(),
        Buffer.from(private_source ? "7:privatei1ee" : "e"),
    ]);
}

class Network {
    readonly relay = createServer((socket) => this.connect(socket, "relay"));
    readonly provider = createServer((socket) => this.connect(socket, "provider"));
    readonly sockets = new Set<Socket>();
    readonly info: Buffer;
    readonly info_hash: Buffer;
    readonly mode: Mode;
    failure: unknown = null;
    relay_data?: Socket;
    provider_data?: Socket;
    pending_data?: { socket: Socket; payload: Buffer };
    pex_updates = 0;
    connections = 0;
    provider_connections = 0;
    metadata_connections = 0;
    data_connections = 0;
    requests = 0;
    provider_port = 0;
    relay_port = 0;
    messages = 0;

    constructor(mode: Mode) {
        this.mode = mode;
        this.info = metainfo(mode === "private");
        this.info_hash = createHash("sha1").update(this.info).digest();
    }

    get uri(): string {
        const hash = this.info_hash.toString("hex");
        return `magnet:?xt=urn:btih:${hash}&x.pe=127.0.0.1:${this.relay_port}`;
    }

    async listen(): Promise<void> {
        for (const server of [this.relay, this.provider]) {
            await new Promise<void>((resolve, reject) => {
                server.once("error", reject);
                server.listen(0, "127.0.0.1", resolve);
            });
        }
        const relay = this.relay.address();
        const provider = this.provider.address();
        assert(relay && typeof relay === "object");
        assert(provider && typeof provider === "object");
        this.relay_port = relay.port;
        this.provider_port = provider.port;
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        for (const server of [this.relay, this.provider]) {
            if (server.listening) {
                await new Promise<void>((resolve) => server.close(() => resolve()));
            }
        }
    }

    private connect(socket: Socket, role: Connection["role"]): void {
        assert(++this.connections <= 4);
        this.sockets.add(socket);
        const connection: Connection = { pending: Buffer.alloc(0), phase: "hello", role };
        if (role === "provider") {
            assert(this.relay_data && !this.relay_data.destroyed);
            assert.equal(++this.provider_connections, 1);
        }
        socket.on("close", () => this.sockets.delete(socket));
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET") {
                this.failure ??= error;
            }
        });
        socket.on("data", (bytes) => {
            try {
                this.receive(socket, connection, Buffer.from(bytes));
            } catch (error) {
                this.failure ??= error;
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
            assert(++this.messages <= 64);
            this.message(socket, connection, connection.pending.subarray(4, 4 + length));
            connection.pending = connection.pending.subarray(4 + length);
        }
    }

    private handshake(socket: Socket, connection: Connection, hello: Buffer): void {
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), this.info_hash);
        const supports_extensions = (hello[25] ?? 0) % 32 >= 16;
        const reserved = Buffer.alloc(8);
        if (connection.role === "relay" && supports_extensions) {
            reserved[5] = 16;
        }
        socket.write(
            Buffer.concat([hello.subarray(0, 20), reserved, this.info_hash, Buffer.alloc(20, 0x71)])
        );
        connection.phase = "extension";
        if (connection.role === "provider" || !supports_extensions) {
            assert(connection.role === "provider" || this.mode === "private");
            connection.phase = "data";
            advertise(socket);
            if (connection.role === "relay") {
                this.data_connections++;
                this.relay_data = socket;
            } else {
                this.provider_data = socket;
            }
        }
    }

    private message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (payload[0] === 20 && payload[1] === 0) {
            this.extension(socket, connection, payload.subarray(2));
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
        if (payload[0] === 20) {
            assert.equal(connection.role, "relay");
            assert.equal(connection.phase, "data");
            assert.equal(payload[1], 9);
            this.outgoing_pex(payload.subarray(2));
            return;
        }
        if (connection.phase === "data" && payload[0] === 6) {
            this.request(socket, payload);
        }
    }

    private outgoing_pex(payload: Buffer): void {
        assert(this.mode === "success" || this.mode === "paused");
        assert(this.relay_data && !this.relay_data.destroyed);
        assert(this.provider_data && !this.provider_data.destroyed);
        assert.equal(this.provider_connections, 1);
        assert.equal(++this.pex_updates, 1);
        const address = Buffer.from([127, 0, 0, 1, 0, 0]);
        address.writeUInt16BE(this.provider_port, 4);
        assert.notEqual(this.provider_port, this.provider_data.remotePort);
        assert.deepEqual(
            payload,
            Buffer.concat([Buffer.from("d5:added6:"), address, Buffer.from("7:added.f1:\x10e")])
        );
        const waiting = this.pending_data;
        if (waiting && this.mode === "success") {
            this.pending_data = undefined;
            Network.respond(waiting.socket, waiting.payload);
        }
    }

    private extension(socket: Socket, connection: Connection, payload: Buffer): void {
        assert.equal(connection.role, "relay");
        assert.equal(connection.phase, "extension");
        const text = payload.toString();
        if (data_extension.test(text)) {
            assert.notEqual(this.mode, "private");
            assert(local_pex.test(text));
            connection.phase = "data";
            this.data_connections++;
            this.relay_data = socket;
            socket.write(frame(Buffer.from("\x14\x00d1:md6:ut_pexi9eee")));
            socket.write(frame(this.pex()));
            return;
        }
        assert.equal(text, "d1:md11:ut_metadatai1eee");
        assert(!text.includes("ut_pex"));
        connection.phase = "metadata";
        this.metadata_connections++;
        socket.write(
            frame(
                Buffer.from(`\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${this.info.length}ee`)
            )
        );
    }

    private pex(): Buffer {
        const address = Buffer.from([127, 0, 0, 1, 0, 0]);
        address.writeUInt16BE(this.provider_port, 4);
        return Buffer.concat([
            Buffer.from("\x14\x02d5:added6:"),
            address,
            Buffer.from(this.mode === "invalid" ? "7:added.f0:e" : "e"),
        ]);
    }

    private request(socket: Socket, payload: Buffer): void {
        assert.equal(payload.length, 13);
        assert.equal(payload.readUInt32BE(1), 0);
        const begin = payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        assert(length > 0 && length <= 16_384 && begin + length <= data.length);
        assert(++this.requests <= 2);
        if (this.mode === "paused") {
            return;
        }
        if (this.mode === "success" && this.pex_updates === 0) {
            assert.equal(this.pending_data, undefined);
            this.pending_data = { payload: Buffer.from(payload), socket };
            return;
        }
        Network.respond(socket, payload);
    }

    private static respond(socket: Socket, payload: Buffer): void {
        const begin = payload.readUInt32BE(5);
        const length = payload.readUInt32BE(9);
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([7]),
                    payload.subarray(1, 9),
                    data.subarray(begin, begin + length),
                ])
            )
        );
    }
}

async function observe<T>(
    network: Network,
    read: () => T | Promise<T>,
    accepts: (value: T) => boolean
): Promise<T> {
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
        assert.equal(network.failure, null);
        const value = await read();
        if (accepts(value)) {
            return value;
        }
        await delay(5);
    }
    throw new Error("PexNetworkDeadline");
}

async function verify(
    engine: Engine,
    handle: number,
    network: Network,
    path: string,
    options: Options
): Promise<void> {
    if (options.mode === "invalid") {
        const dropped = await observe(
            network,
            async () => unwrap(await engine.snapshot(handle)),
            (value) => value.peer_errors >= 1
        );
        assert.equal(dropped.state, "running");
        assert.equal(dropped.error, null);
        assert.equal(dropped.verified_bytes, 0n);
        assert.equal(network.metadata_connections, 1);
        assert(network.data_connections >= 1);
        assert.equal(network.provider_connections, 0);
        assert.equal(network.pex_updates, 0);
        assert.deepEqual(await readFile(path), Buffer.alloc(0));
        return;
    }
    if (options.mode === "paused") {
        await observe(
            network,
            () => network.requests > 0 && network.pex_updates === 1,
            (ready) => ready
        );
        await options.rendezvous?.();
        const snapshot = unwrap(await engine.pause(handle));
        assert.equal(snapshot.state, "paused");
        assert.equal(snapshot.verified_bytes, 0n);
    } else {
        const snapshot: TransferSnapshot = await observe(
            network,
            async () => unwrap(await engine.snapshot(handle)),
            (value) => value.state !== "running"
        );
        assert.equal(snapshot.state, "complete");
        assert.equal(snapshot.verified_bytes, BigInt(data.length));
        assert.deepEqual(await readFile(path), data);
    }
    await observe(
        network,
        () => network.sockets.size,
        (count) => count === 0
    );
    assert.equal(network.metadata_connections, 1);
    assert.equal(network.data_connections, 1);
    if (options.mode === "success" || options.mode === "paused") {
        assert.equal(network.provider_connections, 1);
        assert.equal(network.pex_updates, 1);
    } else {
        assert.equal(network.provider_connections, 0);
        assert.equal(network.pex_updates, 0);
    }
}

async function run(engine: Engine, directory: string, options: Options): Promise<void> {
    const network = new Network(options.mode);
    const path = join(directory, options.name);
    let handle: number | undefined;
    try {
        await network.listen();
        handle = unwrap(
            await engine.start({
                magnet: network.uri,
                output_path: path,
                peer_timeout_ms: 3000,
                timeout_ms: 5000,
            })
        );
        await verify(engine, handle, network, path, options);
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

export async function check_pex(engine: Engine, directory: string): Promise<void> {
    await run(engine, directory, { mode: "success", name: "pex-download" });
    await run(engine, directory, { mode: "invalid", name: "pex-invalid" });
    await run(engine, directory, { mode: "private", name: "pex-private" });
    let ready = 0;
    const rendezvous = async (): Promise<void> => {
        assert(++ready <= 2);
        const deadline = Date.now() + 3000;
        while (ready < 2) {
            assert(Date.now() < deadline, "PexParallelDeadline");
            await delay(5);
        }
    };
    const parallel = await Promise.allSettled([
        run(engine, directory, { mode: "paused", name: "pex-pause-a", rendezvous }),
        run(engine, directory, { mode: "paused", name: "pex-pause-b", rendezvous }),
    ]);
    for (const result of parallel) {
        if (result.status === "rejected") {
            throw result.reason;
        }
    }
}
