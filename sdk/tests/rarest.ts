import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, writeFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { is_data_handshake } from "./data_handshake.ts";
import { unwrap } from "./unwrap.ts";

const piece_bytes = 4096;
const data = Buffer.from(Array.from({ length: 4 * piece_bytes }, (_, index) => index % 251));
const hashes = Buffer.concat(
    Array.from({ length: 4 }, (_, index) =>
        createHash("sha1")
            .update(data.subarray(index * piece_bytes, (index + 1) * piece_bytes))
            .digest()
    )
);
const info = Buffer.concat([
    Buffer.from("d6:lengthi16384e4:name4:data12:piece lengthi4096e6:pieces80:"),
    hashes,
    Buffer.from("e"),
]);
const info_hash = createHash("sha1").update(info).digest();
type Connection = {
    primary: boolean;
    phase: "hello" | "extension" | "metadata" | "data";
    pending: Buffer;
};
type Mode = "normal" | "priority" | "resume" | "withdrawal";

function frame(payload: Buffer): Buffer {
    const length = Buffer.alloc(4);
    length.writeUInt32BE(payload.length);
    return Buffer.concat([length, payload]);
}

class Network {
    readonly primary = createServer((socket) => this.connect(socket, true));
    readonly secondary = createServer((socket) => this.connect(socket, false));
    readonly sockets = new Set<Socket>();
    readonly order: number[] = [];
    primary_data?: Socket;
    secondary_ready = false;
    unchoked = false;
    failure: unknown = null;
    primary_port = 0;
    secondary_port = 0;
    connections = 0;
    metadata_requests = 0;
    messages = 0;
    readonly mode: Mode;
    withdrawal_phase: "initial" | "choke" | "unchoke" | "done" = "initial";

    constructor(mode: Mode) {
        this.mode = mode;
    }

    get uri(): string {
        const hash = info_hash.toString("hex");
        const base = `magnet:?xt=urn:btih:${hash}&x.pe=127.0.0.1:${this.primary_port}`;
        return `${base}&x.pe=127.0.0.1:${this.secondary_port}`;
    }

    async listen(): Promise<void> {
        for (const server of [this.primary, this.secondary]) {
            await new Promise<void>((resolve, reject) => {
                server.once("error", reject);
                server.listen(0, "127.0.0.1", resolve);
            });
        }
        const primary = this.primary.address();
        const secondary = this.secondary.address();
        assert(primary && typeof primary === "object");
        assert(secondary && typeof secondary === "object");
        this.primary_port = primary.port;
        this.secondary_port = secondary.port;
    }

    release(): void {
        assert(this.primary_data && this.secondary_ready && !this.unchoked);
        this.unchoked = true;
        this.primary_data.write(frame(Buffer.from([1])));
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        for (const server of [this.primary, this.secondary]) {
            if (server.listening) {
                await new Promise<void>((resolve) => server.close(() => resolve()));
            }
        }
    }

    private connect(socket: Socket, primary: boolean): void {
        assert(++this.connections <= 3);
        this.sockets.add(socket);
        const connection: Connection = { pending: Buffer.alloc(0), phase: "hello", primary };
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
            if (connection.pending.length < length + 4) {
                return;
            }
            assert(++this.messages <= 128);
            this.message(socket, connection, connection.pending.subarray(4, length + 4));
            connection.pending = connection.pending.subarray(length + 4);
        }
    }

    private handshake(socket: Socket, connection: Connection, hello: Buffer): void {
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), info_hash);
        const reserved = Buffer.alloc(8);
        const extensions = connection.primary || this.mode === "withdrawal";
        reserved[5] = extensions ? 16 : 0;
        socket.write(
            Buffer.concat([hello.subarray(0, 20), reserved, info_hash, Buffer.alloc(20, 0x72)])
        );
        connection.phase = extensions ? "extension" : "data";
        if (!extensions) {
            socket.write(Buffer.concat([frame(Buffer.from([5, 0xc0])), frame(Buffer.from([2]))]));
        }
    }

    private message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (connection.phase === "extension") {
            this.extension(socket, connection, payload);
        } else if (connection.phase === "metadata") {
            this.metadata(socket, payload);
        } else if (!connection.primary) {
            this.secondary_message(socket, payload);
        } else if (payload[0] === 6) {
            this.request(socket, payload);
        }
    }

    private extension(socket: Socket, connection: Connection, payload: Buffer): void {
        assert(payload[0] === 20 && payload[1] === 0);
        if (is_data_handshake(payload)) {
            connection.phase = "data";
            if (connection.primary) {
                this.primary_data = socket;
                socket.write(
                    Buffer.concat([frame(Buffer.from([5, 0xf0])), frame(Buffer.from("\x14\x00de"))])
                );
            } else {
                assert(payload.subarray(2).includes("11:lt_donthavei3e"));
                socket.write(
                    Buffer.concat([frame(Buffer.from([5, 0xc0])), frame(Buffer.from([2]))])
                );
            }
        } else {
            assert.equal(payload.subarray(2).toString(), "d1:md11:ut_metadatai1eee");
            connection.phase = "metadata";
            socket.write(
                frame(
                    Buffer.from(`\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${info.length}ee`)
                )
            );
        }
    }

    private secondary_message(socket: Socket, payload: Buffer): void {
        assert.notEqual(payload[0], 6, "UnexpectedSecondaryRequest");
        if (payload.length !== 1) {
            return;
        }
        if (this.mode !== "withdrawal") {
            if (payload[0] === 1) {
                this.secondary_ready = true;
            }
        } else if (payload[0] === 1 && this.withdrawal_phase === "initial") {
            this.withdrawal_phase = "choke";
            socket.write(
                Buffer.concat([frame(Buffer.from([20, 3, 0, 0, 0, 0])), frame(Buffer.from([3]))])
            );
        } else if (payload[0] === 0 && this.withdrawal_phase === "choke") {
            this.withdrawal_phase = "unchoke";
            socket.write(frame(Buffer.from([2])));
        } else if (payload[0] === 1 && this.withdrawal_phase === "unchoke") {
            this.withdrawal_phase = "done";
            this.secondary_ready = true;
        }
    }

    private metadata(socket: Socket, payload: Buffer): void {
        assert(payload[0] === 20 && payload[1] === 7);
        assert.equal(payload.subarray(2).toString(), "d8:msg_typei0e5:piecei0ee");
        assert.equal(++this.metadata_requests, 1);
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from(`\x14\x01d8:msg_typei1e5:piecei0e10:total_sizei${info.length}ee`),
                    info,
                ])
            )
        );
    }

    private request(socket: Socket, payload: Buffer): void {
        assert.equal(this.unchoked, true);
        assert.equal(this.secondary_ready, true);
        assert.equal(payload.length, 13);
        const index = payload.readUInt32BE(1);
        assert(index < 4 && this.order.length < 4 && !this.order.includes(index));
        assert.equal(payload.readUInt32BE(5), 0);
        assert.equal(payload.readUInt32BE(9), piece_bytes);
        this.order.push(index);
        socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([7]),
                    payload.subarray(1, 9),
                    data.subarray(index * piece_bytes, (index + 1) * piece_bytes),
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
    throw new Error("RarestNetworkDeadline");
}

async function verify(
    engine: Engine,
    handle: number,
    network: Network,
    path: string,
    mode: Mode
): Promise<void> {
    const snapshot: TransferSnapshot = await observe(
        network,
        async () => unwrap(await engine.snapshot(handle)),
        (value) => value.state !== "running"
    );
    assert.equal(snapshot.state, "complete", snapshot.error?.message ?? "");
    assert.equal(snapshot.verified_bytes, BigInt(data.length));
    assert.equal(snapshot.written_bytes, BigInt((mode === "resume" ? 3 : 4) * piece_bytes));
    const expected = {
        normal: [2, 3, 0, 1],
        priority: [3, 2, 0, 1],
        resume: [3, 0, 1],
        withdrawal: [0, 2, 3, 1],
    };
    assert.deepEqual(network.order, expected[mode]);
    assert.deepEqual(await readFile(path), data);
    await observe(
        network,
        () => network.sockets.size,
        (count) => count === 0
    );
}

async function run(engine: Engine, directory: string, mode: Mode): Promise<void> {
    const network = new Network(mode);
    const path = join(directory, `rarest-${mode}`);
    let handle: number | undefined;
    try {
        await network.listen();
        if (mode === "resume") {
            const existing = Buffer.alloc(data.length);
            data.copy(existing, 2 * piece_bytes, 2 * piece_bytes, 3 * piece_bytes);
            await writeFile(path, existing);
        }
        handle = unwrap(
            await engine.start({
                magnet: network.uri,
                output_path: path,
                peer_timeout_ms: 3000,
                resume_existing: mode === "resume",
                timeout_ms: 5000,
            })
        );
        await observe(
            network,
            () => Boolean(network.primary_data && network.secondary_ready),
            Boolean
        );
        if (mode === "priority") {
            unwrap(
                await engine.prioritize(handle, {
                    file_index: 0,
                    length_bytes: 1n,
                    offset_bytes: BigInt(3 * piece_bytes),
                })
            );
        }
        assert.equal(network.order.length, 0);
        network.release();
        await verify(engine, handle, network, path, mode);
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

export async function check_rarest(engine: Engine, directory: string): Promise<void> {
    await run(engine, directory, "normal");
    await run(engine, directory, "priority");
    await run(engine, directory, "resume");
    await run(engine, directory, "withdrawal");
}
