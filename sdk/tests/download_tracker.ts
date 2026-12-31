import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { createSocket, type RemoteInfo } from "node:dgram";
import { readFileSync } from "node:fs";
import { createServer, type Socket } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { is_data_handshake } from "./data_handshake.ts";
import { tracker_stopped } from "./tracker_stopped.ts";
import { unwrap } from "./unwrap.ts";

function wanted_peers(event: number, left_bytes: bigint): number {
    if (event === 2) {
        return 64;
    }
    return event === 0 && left_bytes !== 0n ? 200 : 0;
}
const data = Buffer.from("download-tracker-payload");
const info = Buffer.concat([
    Buffer.from(`d6:lengthi${data.length}e4:name4:data12:piece lengthi32768e6:pieces20:`),
    createHash("sha1").update(data).digest(),
    Buffer.from("e"),
]);
const info_hash = createHash("sha1").update(info).digest();
type Session = {
    source_port: number;
    events: number[];
    identity?: Buffer;
    key?: number;
    peer_port?: number;
    transaction?: number;
};
type Connection = { hello: boolean; metadata: boolean; pending: Buffer; requested: boolean };

function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

class Network {
    readonly udp = createSocket("udp4");
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly waiting = new Set<Socket>();
    readonly sessions: Session[] = [];
    output = "";
    failure: unknown = null;
    uri = "";
    peer_port = 0;
    callbacks = 0;
    connections = 0;
    requests = 0;
    release_data = false;
    interval_seconds = 1;
    started_left_bytes = 1n;
    metadata_requests = 0;

    get periodic(): boolean {
        return this.sessions.at(-1)?.events.includes(0) ?? false;
    }

    release(): void {
        this.release_data = true;
        this.flush();
    }

    async listen(): Promise<void> {
        await new Promise<void>((resolve, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", resolve);
        });
        const address = this.server.address();
        assert(address && typeof address === "object");
        this.peer_port = address.port;
        this.udp.on("message", (bytes, remote) => {
            try {
                assert(++this.callbacks <= 128);
                this.track(bytes, remote);
            } catch (error) {
                this.failure ??= error;
            }
        });
        await new Promise<void>((resolve, reject) => {
            this.udp.once("error", reject);
            this.udp.bind(0, "127.0.0.1", resolve);
        });
        this.uri = `magnet:?xt=urn:btih:${info_hash.toString("hex")}`;
        this.uri += `&tr=udp://127.0.0.1:${this.udp.address().port}/a?b=c`;
    }

    async close(): Promise<void> {
        for (const socket of this.sockets) {
            socket.destroy();
        }
        await new Promise<void>((resolve) => this.server.close(() => resolve()));
        await new Promise<void>((resolve) => this.udp.close(resolve));
    }

    private session(remote: RemoteInfo): Session {
        const existing = this.sessions.find(
            (session) => session.source_port === remote.port && session.events.at(-1) !== 3
        );
        if (existing) {
            return existing;
        }
        assert(this.sessions.length < 2);
        const session: Session = { events: [], source_port: remote.port };
        this.sessions.push(session);
        return session;
    }

    private track(bytes: Buffer, remote: RemoteInfo): void {
        assert.equal(remote.address, "127.0.0.1");
        assert(bytes.length >= 16);
        const session = this.session(remote);
        const transaction = bytes.readUInt32BE(12);
        assert.notEqual(transaction, session.transaction);
        session.transaction = transaction;
        if (bytes.readUInt32BE(8) === 0) {
            assert.equal(bytes.length, 16);
            assert.equal(bytes.readBigUInt64BE(0), 0x417_2710_1980n);
            const response = Buffer.alloc(16);
            response.writeUInt32BE(transaction, 4);
            response.writeBigUInt64BE(1234n, 8);
            this.udp.send(response, remote.port, remote.address);
            return;
        }
        this.announce(bytes, session);
        const response = Buffer.alloc(26);
        response.writeUInt32BE(1);
        response.writeUInt32BE(transaction, 4);
        response.writeUInt32BE(this.interval_seconds, 8);
        response.set([127, 0, 0, 1], 20);
        response.writeUInt16BE(this.peer_port, 24);
        this.udp.send(response, remote.port, remote.address);
        if (this.periodic && this.release_data) {
            this.flush();
        }
    }

    private announce(bytes: Buffer, session: Session): void {
        assert.equal(bytes.length, 107);
        assert.equal(bytes.readBigUInt64BE(0), 1234n);
        assert.equal(bytes.readUInt32BE(8), 1);
        assert.deepEqual(bytes.subarray(16, 36), info_hash);
        session.identity ??= Buffer.from(bytes.subarray(36, 56));
        assert.deepEqual(bytes.subarray(36, 56), session.identity);
        session.key ??= bytes.readUInt32BE(88);
        session.peer_port ??= bytes.readUInt16BE(96);
        assert(session.peer_port > 0);
        assert.equal(bytes.readUInt32BE(88), session.key);
        assert.equal(bytes.readUInt16BE(96), session.peer_port);
        assert.equal(bytes.readBigUInt64BE(72), 0n);
        assert.deepEqual(bytes.subarray(98), Buffer.from("\x02\x06/a?b=c\x00"));
        const event = bytes.readUInt32BE(80);
        assert(session.events.length < 8);
        session.events.push(event);
        assert.equal(bytes.readInt32BE(92), wanted_peers(event, bytes.readBigUInt64BE(64)));
        if (event === 2) {
            assert.equal(session.events.length, 1);
            assert.equal(bytes.readBigUInt64BE(56), 0n);
            assert.equal(bytes.readBigUInt64BE(64), this.started_left_bytes);
        } else if (event === 0) {
            const left = bytes.readBigUInt64BE(64);
            assert(left === 0n || left === BigInt(data.length));
            const downloaded = bytes.readBigUInt64BE(56);
            assert(downloaded <= BigInt(data.length));
            assert(downloaded >= BigInt(data.length) - left);
            assert(downloaded === 0n || this.release_data);
        } else if (event === 1 || event === 3) {
            const completed = session.events.includes(1);
            assert.equal(bytes.readBigUInt64BE(56), completed ? BigInt(data.length) : 0n);
            assert.equal(bytes.readBigUInt64BE(64), completed ? 0n : BigInt(data.length));
            if (completed) {
                assert.deepEqual(readFileSync(this.output), data);
            }
        } else {
            assert.fail(`UnexpectedTrackerEvent:${event}`);
        }
    }

    private connect(socket: Socket): void {
        assert(++this.connections <= 4);
        this.sockets.add(socket);
        const connection: Connection = {
            hello: false,
            metadata: false,
            pending: Buffer.alloc(0),
            requested: false,
        };
        socket.on("close", () => {
            this.sockets.delete(socket);
            this.waiting.delete(socket);
        });
        socket.on("error", (error: NodeJS.ErrnoException) => {
            if (error.code !== "ECONNRESET") {
                this.failure ??= error;
            }
        });
        socket.on("data", (bytes) => {
            try {
                assert(++this.callbacks <= 128);
                this.receive(socket, connection, Buffer.from(bytes));
            } catch (error) {
                this.failure ??= error;
                socket.destroy();
            }
        });
    }

    private receive(socket: Socket, connection: Connection, bytes: Buffer): void {
        assert(connection.pending.length + bytes.length <= 4096);
        connection.pending = Buffer.concat([connection.pending, bytes]);
        if (!connection.hello) {
            if (connection.pending.length < 68) {
                return;
            }
            Network.handshake(socket, connection, connection.pending.subarray(0, 68));
            connection.pending = connection.pending.subarray(68);
            connection.hello = true;
        }
        let frames = 0;
        while (connection.pending.length >= 4) {
            assert(++frames <= 64);
            const length = connection.pending.readUInt32BE(0);
            assert(length <= 1024);
            if (connection.pending.length < length + 4) {
                return;
            }
            const payload = connection.pending.subarray(4, length + 4);
            connection.pending = connection.pending.subarray(length + 4);
            this.message(socket, connection, payload);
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
            this.metadata(socket, payload);
        } else if (payload[0] === 6) {
            assert.equal(payload.length, 13);
            assert.equal(payload.readUInt32BE(1), 0);
            assert.equal(payload.readUInt32BE(5), 0);
            assert.equal(payload.readUInt32BE(9), data.length);
            assert.equal(connection.requested, false);
            connection.requested = true;
            assert(++this.requests <= 2);
            this.waiting.add(socket);
            if (this.periodic && this.release_data) {
                this.flush();
            }
        }
    }

    private metadata(socket: Socket, payload: Buffer): void {
        if (payload[0] === 20 && payload[1] === 0) {
            socket.write(
                frame(
                    Buffer.from(`\x14\x00d1:md11:ut_metadatai7ee13:metadata_sizei${info.length}ee`)
                )
            );
        } else if (payload[0] === 20 && payload[1] === 7) {
            this.metadata_requests++;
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

    private flush(): void {
        for (const socket of this.waiting) {
            if (!socket.destroyed) {
                socket.write(
                    frame(Buffer.concat([Buffer.from([7, 0, 0, 0, 0, 0, 0, 0, 0]), data]))
                );
            }
        }
        this.waiting.clear();
    }
}

async function observe(
    engine: Engine,
    handle: number,
    network: Network,
    matches: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
        if (network.failure !== null) {
            throw network.failure;
        }
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
        if (matches(snapshot)) {
            return snapshot;
        }
        await delay(10);
    }
    throw new Error("DownloadTrackerTestDeadlineExceeded");
}

async function run(
    engine: Engine,
    directory: string,
    options: { name: string; pause: boolean; manual?: boolean }
): Promise<void> {
    const { pause } = options;
    const network = new Network();
    network.interval_seconds = options.manual ? 3600 : 1;
    network.output = join(directory, options.name);
    network.release_data = false;
    let handle: number | undefined;
    try {
        await network.listen();
        handle = unwrap(
            await engine.start({
                magnet: network.uri,
                output_path: network.output,
                timeout_ms: 5000,
            })
        );
        if (options.manual) {
            await observe(engine, handle, network, () => network.requests === 1);
            for (const result of await Promise.all([
                engine.reannounce(handle),
                engine.reannounce(handle),
                engine.reannounce(handle),
            ])) {
                unwrap(result);
            }
        }
        await observe(
            engine,
            handle,
            network,
            (snapshot) => snapshot.tracker.announces >= 2 && network.requests === 1
        );
        if (pause) {
            await observe(
                engine,
                handle,
                network,
                () => network.periodic && network.requests === 1
            );
            const paused = unwrap(await engine.pause(handle));
            assert.equal(paused.state, "paused");
            assert.equal(paused.tracker.phase, "stopped");
            await tracker_stopped(() => network.sessions[0]?.events);
            assert.deepEqual(network.sessions[0]?.events, [2, 0, 3]);
            assert.equal(paused.written_bytes, 0n);
            const known = unwrap(await engine.metadata(handle));
            assert.equal(known.length_bytes, BigInt(data.length));
            assert.equal(known.info_hash, info_hash.toString("hex"));
            network.started_left_bytes = known.length_bytes;
            unwrap(await engine.resume(handle));
            if (options.manual) {
                await observe(engine, handle, network, () => network.requests === 2);
                unwrap(await engine.reannounce(handle));
            }
            await observe(
                engine,
                handle,
                network,
                (value) => value.tracker.announces >= 2 && network.requests === 2
            );
        }
        network.release();
        const snapshot = await observe(engine, handle, network, (s) => s.state === "complete");
        assert.equal(snapshot.phase, "complete");
        assert.equal(snapshot.written_bytes, BigInt(data.length));
        assert.equal(snapshot.verified_bytes, BigInt(data.length));
        assert.equal(snapshot.tracker.enabled, true);
        assert.equal(snapshot.tracker.phase, "stopped");
        assert.equal(snapshot.tracker.failures, 0);
        assert.equal(snapshot.tracker.error, null);
        assert.equal(snapshot.tracker.announces, 2);
        await tracker_stopped(() => network.sessions.at(-1)?.events);
        assert.equal(network.sessions.length, pause ? 2 : 1);
        assert.deepEqual(network.sessions.at(-1)?.events, [2, 0, 1, 3]);
        if (pause) {
            assert.notDeepEqual(network.sessions[0]?.identity, network.sessions[1]?.identity);
        }
        assert.equal(network.metadata_requests, 1);
        assert.equal(network.failure, null);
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

export async function check_download_tracker(engine: Engine, directory: string): Promise<void> {
    await run(engine, directory, { name: "tracker-download", pause: false });
    await Promise.all([
        run(engine, directory, { name: "tracker-parallel-a", pause: false }),
        run(engine, directory, { name: "tracker-parallel-b", pause: false }),
    ]);
    await run(engine, directory, { name: "tracker-resume", pause: true });
}

export async function check_manual_download_tracker(
    engine: Engine,
    directory: string
): Promise<void> {
    await run(engine, directory, { manual: true, name: "tracker-manual", pause: false });
    await run(engine, directory, { manual: true, name: "tracker-manual-resume", pause: true });
}
