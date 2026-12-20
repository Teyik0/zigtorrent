import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { is_data_handshake } from "./data_handshake.ts";
import { check_dht } from "./dht_network.ts";
import { check_download_tracker } from "./download_tracker.ts";
import { check_download_upload } from "./download_upload.ts";
import { check_http_tracker } from "./http_tracker.ts";
import { check_pex } from "./pex_network.ts";
import { check_pipeline } from "./pipeline_network.ts";
import { plaintext } from "./plaintext_engine.ts";
import { check_rarest } from "./rarest.ts";
import { unwrap } from "./unwrap.ts";

const data = Buffer.from(Array.from({ length: 40_001 }, (_, index) => index % 251));
const piece_bytes = 32_768;
const hashes = Buffer.concat([
    createHash("sha1").update(data.subarray(0, piece_bytes)).digest(),
    createHash("sha1").update(data.subarray(piece_bytes)).digest(),
]);
const info = Buffer.concat([
    Buffer.from("d6:lengthi40001e4:name4:data12:piece lengthi32768e6:pieces40:"),
    hashes,
    Buffer.from("e"),
]);
const info_hash = createHash("sha1").update(info).digest();
const invalid_handle = /InvalidTransferHandle/u;
const capacity_exceeded = /TransferCapacityExceeded/u;
const engine_closed = /EngineClosed/u;
const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);

function frame(payload: Uint8Array): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.byteLength);
    return Buffer.concat([header, payload]);
}

type Connection = { metadata: boolean; requests: number[]; pending: Buffer; hello: boolean };

class Peer {
    readonly server = createServer((socket) => this.connect(socket));
    readonly sockets = new Set<Socket>();
    readonly connections: Connection[] = [];
    readonly failures: unknown[] = [];
    available = 0xc0;
    drop_data?: (socket: Socket) => void;
    blocked_piece: number | null = null;
    metadata_mode: "serve" | "block" = "serve";
    uri = "";

    async listen(): Promise<void> {
        await new Promise<void>((resolve_listen, reject) => {
            this.server.once("error", reject);
            this.server.listen(0, "127.0.0.1", resolve_listen);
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
        await new Promise<void>((resolve_close) => this.server.close(() => resolve_close()));
        assert.deepEqual(this.failures, []);
    }

    private connect(socket: Socket): void {
        this.sockets.add(socket);
        const connection: Connection = {
            hello: false,
            metadata: false,
            pending: Buffer.alloc(0),
            requests: [],
        };
        this.connections.push(connection);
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
            this.handshake(socket, connection, connection.pending.subarray(0, 68));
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

    private handshake(socket: Socket, connection: Connection, hello: Buffer): void {
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), info_hash);
        connection.metadata = hello.readUInt8(25) % 32 >= 16;
        if (!connection.metadata && this.drop_data) {
            this.drop_data(socket);
            return;
        }
        const reserved = Buffer.alloc(8);
        reserved[5] = connection.metadata ? 0x10 : 0;
        socket.write(
            Buffer.concat([hello.subarray(0, 20), reserved, info_hash, Buffer.alloc(20, 0x53)])
        );
        if (!connection.metadata) {
            socket.write(
                Buffer.concat([frame(Buffer.from([5, this.available])), frame(Buffer.from([1]))])
            );
        }
    }

    private message(socket: Socket, connection: Connection, payload: Buffer): void {
        if (is_data_handshake(payload)) {
            connection.metadata = false;
            if (this.drop_data) {
                this.drop_data(socket);
                return;
            }
            socket.write(
                Buffer.concat([frame(Buffer.from([5, this.available])), frame(Buffer.from([1]))])
            );
            return;
        }
        if (connection.metadata) {
            if (this.metadata_mode === "block") {
                return;
            }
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
        if (piece === this.blocked_piece) {
            return;
        }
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
    throw new Error("TestDeadlineExceeded");
}

function terminal(engine: Engine, handle: number): Promise<TransferSnapshot> {
    return until(
        async () => unwrap(await engine.snapshot(handle)),
        (value) => value.state !== "running"
    );
}

async function pause_and_resume(engine: Engine, peer: Peer, directory: string): Promise<void> {
    peer.blocked_piece = 1;
    const output = join(directory, "paused");
    const handle = unwrap(await engine.start({ magnet: peer.uri, output_path: output }));
    const initial = unwrap(await engine.snapshot(handle));
    let ticks = 0;
    const timer = setInterval(() => ticks++, 2);
    try {
        await until(
            async () => unwrap(await engine.snapshot(handle)),
            (value) => {
                assert.notEqual(value.state, "failed", value.error?.message ?? "UnexpectedFailure");
                return value.verified_bytes === 32_768n;
            }
        );
        await delay(20);
        assert(ticks > 0);
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.state, "paused");
        assert.equal(paused.written_bytes, 32_768n);
        assert.deepEqual(await readFile(output), data.subarray(0, piece_bytes));
        await until(
            () => peer.sockets.size,
            (value) => value === 0
        );
        const previous_connections = peer.connections.length;
        peer.blocked_piece = null;
        assert.equal(unwrap(await engine.resume(handle)).state, "running");
        const complete = await terminal(engine, handle);
        assert.equal(complete.state, "complete", complete.error?.message ?? "UnexpectedFailure");
        assert.equal(complete.phase, "complete");
        assert.equal(complete.total_bytes, 40_001n);
        assert.equal(complete.verified_bytes, 40_001n);
        assert.equal(complete.written_bytes, 7233n);
        assert.equal(complete.piece_count, 2);
        assert.equal(initial.verified_bytes, 0n);
        assert(Object.isFrozen(complete));
        assert.deepEqual(await readFile(output), data);
        const resumed = peer.connections.slice(previous_connections).filter((c) => !c.metadata);
        assert.equal(resumed.length, 1);
        assert.deepEqual(resumed[0]?.requests, [1]);
        unwrap(await engine.remove(handle));
        await assert.rejects(async () => unwrap(await engine.snapshot(handle)), invalid_handle);
        assert.deepEqual(await readFile(output), data);
    } finally {
        clearInterval(timer);
    }
}

async function existing_files(engine: Engine, peer: Peer, directory: string): Promise<void> {
    const output = join(directory, "existing");
    await writeFile(output, "preserve");
    const rejected = unwrap(await engine.start({ magnet: peer.uri, output_path: output }));
    const failure = await terminal(engine, rejected);
    assert.equal(failure.state, "failed");
    assert.equal(failure.error?.message, "PathAlreadyExists");
    assert.equal((await readFile(output)).toString(), "preserve");
    unwrap(await engine.remove(rejected));
    await writeFile(output, data);
    const connections_before = peer.connections.length;
    const resumed = unwrap(
        await engine.start({
            magnet: peer.uri,
            output_path: output,
            resume_existing: true,
        })
    );
    const complete = await terminal(engine, resumed);
    assert.equal(complete.state, "complete", complete.error?.message ?? "UnexpectedFailure");
    assert.equal(complete.written_bytes, 0n);
    assert.equal(complete.verified_bytes, 40_001n);
    assert(peer.connections.slice(connections_before).every((connection) => connection.metadata));
    unwrap(await engine.remove(resumed));
}

async function revalidate_disk(engine: Engine, peer: Peer, directory: string): Promise<void> {
    peer.blocked_piece = 1;
    const output = join(directory, "changed-after-pause");
    const handle = unwrap(await engine.start({ magnet: peer.uri, output_path: output }));
    await until(
        async () => unwrap(await engine.snapshot(handle)),
        (value) => {
            assert.notEqual(value.state, "failed", value.error?.message ?? "UnexpectedFailure");
            return value.verified_bytes === 32_768n;
        }
    );
    assert.equal(unwrap(await engine.pause(handle)).state, "paused");
    const corrupt = Buffer.from(data.subarray(0, piece_bytes));
    corrupt[0] = 255;
    await writeFile(output, corrupt);
    const previous_connections = peer.connections.length;
    peer.blocked_piece = null;
    unwrap(await engine.resume(handle));
    const complete = await terminal(engine, handle);
    assert.equal(complete.state, "complete", complete.error?.message ?? "UnexpectedFailure");
    assert.equal(complete.written_bytes, 40_001n);
    assert.deepEqual(await readFile(output), data);
    const resumed = peer.connections.slice(previous_connections).filter((c) => !c.metadata);
    assert.equal(resumed.length, 1);
    assert.deepEqual(resumed[0]?.requests, [0, 0, 1]);
    unwrap(await engine.remove(handle));
}

async function pause_before_output(engine: Engine, peer: Peer, directory: string): Promise<void> {
    peer.metadata_mode = "block";
    await until(
        () => peer.sockets.size,
        (value) => value === 0
    );
    const output = join(directory, "created-while-paused");
    const handle = unwrap(await engine.start({ magnet: peer.uri, output_path: output }));
    await until(
        () => peer.sockets.size,
        (value) => value === 1
    );
    const paused = unwrap(await engine.pause(handle));
    assert.equal(paused.state, "paused");
    assert.equal(paused.phase, "resolving");
    await writeFile(output, "external");
    peer.metadata_mode = "serve";
    unwrap(await engine.resume(handle));
    const failed = await terminal(engine, handle);
    assert.equal(failed.state, "failed");
    assert.equal(failed.error?.message, "PathAlreadyExists");
    assert.equal((await readFile(output)).toString(), "external");
    unwrap(await engine.remove(handle));
}

async function capacity_and_close(engine: Engine, peer: Peer, directory: string): Promise<void> {
    peer.metadata_mode = "block";
    const first = unwrap(
        await engine.start({ magnet: peer.uri, output_path: join(directory, "capacity1") })
    );
    const second = unwrap(
        await engine.start({ magnet: peer.uri, output_path: join(directory, "capacity2") })
    );
    await until(
        () => peer.sockets.size,
        (value) => value === 2
    );
    await assert.rejects(
        async () =>
            unwrap(
                await engine.start({
                    magnet: peer.uri,
                    output_path: join(directory, "capacity3"),
                })
            ),
        capacity_exceeded
    );
    unwrap(await engine.remove(first));
    await assert.rejects(async () => unwrap(await engine.snapshot(first)), invalid_handle);
    const replacement = unwrap(
        await engine.start({
            magnet: peer.uri,
            output_path: join(directory, "replacement"),
        })
    );
    assert(replacement !== first && replacement !== second);
    await until(
        () => peer.sockets.size,
        (value) => value === 2
    );
    unwrap(await engine.close());
    unwrap(await engine.close());
    await until(
        () => peer.sockets.size,
        (value) => value === 0
    );
    await assert.rejects(async () => unwrap(await engine.snapshot(second)), engine_closed);
    await assert.rejects(readFile(join(directory, "capacity1")), { code: "ENOENT" });
    await assert.rejects(readFile(join(directory, "replacement")), { code: "ENOENT" });
}

async function verify_parallel_output(engine: Engine, handle: number, path: string): Promise<void> {
    const final = await until(
        async () => {
            const snapshot = unwrap(await engine.snapshot(handle));
            assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
            return snapshot;
        },
        (snapshot) => snapshot.state === "complete"
    );
    assert.equal(final.verified_bytes, BigInt(data.length));
    assert.equal(final.written_bytes, BigInt(data.length));
    assert.deepEqual(await readFile(path), data);
    const chunk = unwrap(
        await engine.read(handle, {
            file_index: 0,
            length_bytes: data.length,
            offset_bytes: 0n,
        })
    );
    assert.deepEqual(Buffer.from(chunk), data);
    unwrap(await engine.remove(handle));
}

function peer_magnet(peers: readonly Peer[]): string {
    return peers
        .map((peer, index) => {
            const [, endpoint] = peer.uri.split("&x.pe=");
            assert(endpoint);
            return index === 0 ? peer.uri : `&x.pe=${endpoint}`;
        })
        .join("");
}

async function parallel_downloads(engine: Engine, directory: string): Promise<void> {
    const first = new Peer();
    const second = new Peer();
    first.available = 0x80;
    second.available = 0x40;
    const rejected: Socket[] = [];
    const rejectors = [new Peer(), new Peer(), new Peer()];
    const peers = [...rejectors, first, second];
    for (const [index, peer] of rejectors.entries()) {
        peer.drop_data = (socket) => {
            if (index === 2) {
                socket.destroy();
                return;
            }
            rejected.push(socket);
            assert(rejected.length <= 4);
            if (rejected.length === 4) {
                for (const pending of rejected) {
                    pending.destroy();
                }
            }
        };
    }
    for (const peer of peers) {
        await peer.listen();
    }
    try {
        const magnet = peer_magnet(peers);
        const handles: number[] = [];
        for (const name of ["parallel-a", "parallel-b"]) {
            handles.push(
                unwrap(
                    await engine.start({
                        magnet,
                        output_path: join(directory, name),
                        timeout_ms: 10_000,
                    })
                )
            );
        }
        for (const [index, handle] of handles.entries()) {
            const path = join(directory, index === 0 ? "parallel-a" : "parallel-b");
            await verify_parallel_output(engine, handle, path);
        }
        for (const [peer, index] of [
            [first, 0],
            [second, 1],
        ] as const) {
            const connections = peer.connections.filter((connection) => !connection.metadata);
            assert.equal(connections.length, 2);
            for (const connection of connections) {
                assert(connection.requests.length > 0);
                assert(connection.requests.every((piece) => piece === index));
            }
        }
        const rejections = rejectors.map(
            (rejector) => rejector.connections.filter((connection) => !connection.metadata).length
        );
        assert(rejections.some((count) => count > 0));
        assert(rejections.every((count) => count <= 2));
    } finally {
        for (const peer of peers) {
            await peer.close();
        }
    }
}

async function main(): Promise<void> {
    const [, , runtime] = process.argv;
    assert(runtime === "bun" || runtime === "node");
    const module_path = runtime === "bun" ? "../src/bun/index.ts" : "../dist/node.js";
    const binding = await import(module_path);
    const create = runtime === "bun" ? binding.create_bun_engine : binding.create_native_engine;
    const engine: Engine = await plaintext(unwrap(await create(addon)));
    unwrap(await engine.apply_settings({ min_announce_interval: 0 }));
    const peer = new Peer();
    const directory = await mkdtemp(join(tmpdir(), "zigtorrent-sdk-engine-"));
    try {
        await peer.listen();
        await pause_and_resume(engine, peer, directory);
        await existing_files(engine, peer, directory);
        await revalidate_disk(engine, peer, directory);
        await pause_before_output(engine, peer, directory);
        await parallel_downloads(engine, directory);
        await check_pipeline(engine, directory);
        await check_download_tracker(engine, directory);
        await check_dht(engine, directory);
        await check_pex(engine, directory);
        await check_download_upload(engine, directory);
        await check_rarest(engine, directory);
        await check_http_tracker(engine, directory);
        await capacity_and_close(engine, peer, directory);
        process.stdout.write(
            `SDK engine ${runtime}: network, pause/resume, limits, cleanup passed\n`
        );
    } finally {
        unwrap(await engine.close());
        await peer.close();
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
