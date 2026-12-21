import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createConnection, type Socket } from "node:net";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import type { Engine, Inspector, TransferSnapshot } from "../src/types.ts";
import { check_dht_seed } from "./dht_seed.ts";
import { plaintext } from "./plaintext_engine.ts";
import { check_seed_concurrency } from "./seed_concurrency.ts";
import { check_seed_tracker } from "./seed_tracker.ts";
import { unwrap } from "./unwrap.ts";

const input_too_large = /InputTooLarge/u;
const detached_error = /Detached/u;
const capacity_error = /Capacity/u;
const stale_handle = /InvalidTransferHandle/u;
const engine_closed = /EngineClosed/u;
const metadata_id_field = /11:ut_metadatai(?<id>\d+)e/u;
const metadata_size_field = /13:metadata_sizei(?<size>\d+)e/u;
const piece_bytes = 32_768;
const data = Buffer.from(Array.from({ length: 40_001 }, (_, index) => index % 251));
const hashes = Buffer.concat([
    createHash("sha1").update(data.subarray(0, piece_bytes)).digest(),
    createHash("sha1").update(data.subarray(piece_bytes)).digest(),
]);
const info = Buffer.concat([
    Buffer.from("d5:filesld6:lengthi5000e4:pathl1:aeed6:lengthi7000e4:pathl6:nested1:bee"),
    Buffer.from("d6:lengthi0e4:pathl5:emptyeed6:lengthi28001e4:pathl6:nested1:ceee"),
    Buffer.from("4:name6:bundle12:piece lengthi32768e6:pieces40:"),
    hashes,
    Buffer.from("e"),
]);
const info_hash = createHash("sha1").update(info).digest();
const torrent = Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]);
const sockets = new Set<Socket>();
const addon = resolve(
    process.argv.find((value) => value.startsWith("--addon="))?.slice(8) ??
        fileURLToPath(new URL("../../zig-out/lib/zigtorrent.node", import.meta.url))
);

function frame(payload: Uint8Array): Buffer {
    const bytes = Buffer.alloc(4);
    bytes.writeUInt32BE(payload.length);
    return Buffer.concat([bytes, payload]);
}

function endpoint(address: string): { host: string; port: number } {
    const separator = address.lastIndexOf(":");
    assert(separator > 0);
    const literal = address.slice(0, separator);
    const host = literal.startsWith("[") ? literal.slice(1, -1) : literal;
    const port = Number(address.slice(separator + 1));
    assert(Number.isInteger(port) && port > 0 && port <= 65_535);
    return { host, port };
}

async function connect(address: string): Promise<Socket> {
    const socket = createConnection(endpoint(address));
    sockets.add(socket);
    socket.setNoDelay(true);
    socket.on("close", () => sockets.delete(socket));
    socket.on("error", () => undefined);
    const timeout = setTimeout(() => socket.destroy(new Error("ConnectDeadline")), 2000);
    try {
        await new Promise<void>((connected, reject) => {
            socket.once("connect", connected);
            socket.once("error", reject);
        });
        return socket;
    } finally {
        clearTimeout(timeout);
    }
}

async function closed(socket: Socket): Promise<void> {
    if (socket.closed) {
        return;
    }
    socket.resume();
    await new Promise<void>((finished, reject) => {
        const timeout = setTimeout(() => {
            socket.destroy();
            reject(new Error("CloseDeadline"));
        }, 3000);
        socket.once("close", () => {
            clearTimeout(timeout);
            finished();
        });
    });
}

class Client {
    readonly socket: Socket;
    readonly iterator: AsyncIterator<string | Buffer>;
    pending = Buffer.alloc(0);
    metadata_id = 0;

    constructor(socket: Socket) {
        this.socket = socket;
        this.iterator = socket[Symbol.asyncIterator]();
    }

    async read(length: number): Promise<Buffer> {
        assert(length > 0 && length <= 65_536);
        while (this.pending.length < length) {
            const timeout = setTimeout(() => {
                this.socket.destroy(new Error("ReadDeadline"));
            }, 3000);
            let result: IteratorResult<string | Buffer>;
            try {
                result = await this.iterator.next();
            } finally {
                clearTimeout(timeout);
            }
            assert(!result.done, "UnexpectedEndOfStream");
            const bytes =
                typeof result.value === "string" ? Buffer.from(result.value) : result.value;
            this.pending = Buffer.concat([this.pending, bytes]);
            assert(this.pending.length <= 131_072);
        }
        const result = this.pending.subarray(0, length);
        this.pending = this.pending.subarray(length);
        return result;
    }

    async message(): Promise<Buffer> {
        const length = (await this.read(4)).readUInt32BE(0);
        assert(length <= 32_774);
        return length === 0 ? Buffer.alloc(0) : this.read(length);
    }

    async hello(extensions: boolean): Promise<void> {
        const reserved = Buffer.alloc(8);
        reserved[5] = extensions ? 0x10 : 0;
        this.socket.write(
            Buffer.concat([
                Buffer.from("\x13BitTorrent protocol"),
                reserved,
                info_hash,
                Buffer.alloc(20, 0x54),
            ])
        );
        const response = await this.read(68);
        assert.equal(response.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(response.subarray(28, 48), info_hash);
        if (extensions) {
            assert.equal(Math.floor(response.readUInt8(25) / 16) % 2, 1);
            const handshake = await this.message();
            assert.equal(handshake[0], 20);
            assert.equal(handshake[1], 0);
            const fields = handshake.subarray(2).toString();
            const remote_id = Number(fields.match(metadata_id_field)?.groups?.id);
            assert(Number.isInteger(remote_id) && remote_id > 0 && remote_id < 256);
            assert.equal(Number(fields.match(metadata_size_field)?.groups?.size), info.length);
            this.metadata_id = remote_id;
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
        const response = await this.message();
        const prefix = Buffer.from(
            `\x14\x07d8:msg_typei1e5:piecei0e10:total_sizei${info.length}ee`
        );
        assert.deepEqual(response, Buffer.concat([prefix, info]));
    }

    async interested(): Promise<void> {
        this.socket.write(frame(Buffer.from([2])));
        assert.deepEqual(await this.message(), Buffer.from([1]));
    }

    async block(piece: number, begin: number, length: number): Promise<void> {
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(piece, 1);
        request.writeUInt32BE(begin, 5);
        request.writeUInt32BE(length, 9);
        this.socket.write(frame(request));
        const response = await this.message();
        assert.equal(response[0], 7);
        assert.deepEqual(response.subarray(1, 9), request.subarray(1, 9));
        const offset = piece * piece_bytes + begin;
        assert.deepEqual(response.subarray(9), data.subarray(offset, offset + length));
    }

    async close(): Promise<void> {
        const completion = closed(this.socket);
        this.socket.end();
        await completion;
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

function listening(engine: Engine, handle: number): Promise<TransferSnapshot> {
    return until(
        async () => unwrap(await engine.snapshot(handle)),
        (snapshot) => {
            assert.notEqual(
                snapshot.state,
                "failed",
                snapshot.error?.message ?? "UnexpectedFailure"
            );
            return snapshot.listening && snapshot.phase === "seeding";
        }
    );
}

function address(snapshot: TransferSnapshot): string {
    assert(snapshot.bound_address !== null);
    return snapshot.bound_address;
}

async function write_tree(root: string): Promise<void> {
    await mkdir(join(root, "nested"), { recursive: true });
    await writeFile(join(root, "a"), data.subarray(0, 5000));
    await writeFile(join(root, "nested/b"), data.subarray(5000, 12_000));
    await writeFile(join(root, "empty"), Buffer.alloc(0));
    await writeFile(join(root, "nested/c"), data.subarray(12_000));
}

async function assert_tree(root: string): Promise<void> {
    assert.deepEqual(await readFile(join(root, "a")), data.subarray(0, 5000));
    assert.deepEqual(await readFile(join(root, "nested/b")), data.subarray(5000, 12_000));
    assert.equal((await readFile(join(root, "empty"))).length, 0);
    assert.deepEqual(await readFile(join(root, "nested/c")), data.subarray(12_000));
}

async function admission(engine: Engine, source_path: string): Promise<void> {
    const options = { source_path, torrent };
    await assert.rejects(async () =>
        unwrap(await engine.start_seed({ ...options, source_path: "" }))
    );
    await assert.rejects(async () =>
        unwrap(await engine.start_seed({ ...options, peer_timeout_ms: 0 }))
    );
    await assert.rejects(async () =>
        unwrap(await engine.start_seed({ ...options, connections_limit: 129 }))
    );
    await assert.rejects(async () =>
        unwrap(await engine.start_seed({ ...options, listen_address: "invalid" }))
    );
    await assert.rejects(
        async () =>
            unwrap(
                await engine.start_seed({
                    ...options,
                    torrent: new Uint8Array(1_048_577),
                })
            ),
        input_too_large
    );
    await assert.rejects(async () =>
        unwrap(
            await engine.start_seed({
                ...options,
                torrent: new Uint8Array(new SharedArrayBuffer(8)),
            })
        )
    );
    const detached = new Uint8Array(8);
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    await assert.rejects(
        async () => unwrap(await engine.start_seed({ ...options, torrent: detached })),
        detached_error
    );
}

async function serving(engine: Engine, source_path: string): Promise<number> {
    const supplied = Uint8Array.from(torrent);
    const handle = unwrap(
        await engine.start_seed({
            peer_timeout_ms: 1000,
            source_path,
            torrent: supplied,
        })
    );
    supplied.fill(0);
    const ready = await listening(engine, handle);
    assert.equal(ready.mode, "seed");
    assert.equal(ready.phase, "seeding");
    assert.equal(ready.verified_bytes, BigInt(data.length));
    assert.equal(ready.written_bytes, 0n);
    assert.equal(unwrap(await engine.metadata(handle)).multi_file, true);
    assert.deepEqual(
        Buffer.from(
            unwrap(
                await engine.read(handle, {
                    file_index: 1,
                    length_bytes: 100,
                    offset_bytes: 10n,
                })
            )
        ),
        data.subarray(5010, 5110)
    );
    const malformed = await connect(address(ready));
    malformed.write(Buffer.alloc(68));
    await closed(malformed);
    await until(
        async () => unwrap(await engine.snapshot(handle)),
        (value) => value.peer_errors === 1 && value.active_connections === 0
    );
    const client = new Client(await connect(address(ready)));
    try {
        await client.hello(true);
        await client.metadata();
        await client.interested();
        await client.block(0, 4096, 12_000);
        await client.block(1, 0, 7233);
    } finally {
        await client.close();
    }
    const uploaded = await until(
        async () => unwrap(await engine.snapshot(handle)),
        (value) => value.active_connections === 0 && value.connections_accepted === 2
    );
    assert.equal(uploaded.uploaded_bytes, 19_233n);
    assert.equal(uploaded.peer_errors, 1);
    assert.equal(uploaded.state, "running");
    const started = performance.now();
    const stalled = await connect(address(ready));
    await closed(stalled);
    assert(performance.now() - started >= 750);
    const isolated = await until(
        async () => unwrap(await engine.snapshot(handle)),
        (value) => value.peer_errors === 2 && value.active_connections === 0
    );
    assert.equal(isolated.state, "running");
    assert.equal(isolated.listening, true);
    return handle;
}

async function restart(engine: Engine, handle: number): Promise<string> {
    const previous = await listening(engine, handle);
    const client = await connect(address(previous));
    await until(
        async () => unwrap(await engine.snapshot(handle)).active_connections,
        (value) => value === 1
    );
    const paused = unwrap(await engine.pause(handle));
    assert.equal(paused.state, "paused");
    assert.equal(paused.listening, false);
    assert.equal(paused.active_connections, 0);
    assert.equal(paused.bound_address, null);
    await closed(client);
    await assert.rejects(connect(address(previous)), { code: "ECONNREFUSED" });
    assert.equal(unwrap(await engine.metadata(handle)).length_bytes, BigInt(data.length));
    assert.equal(unwrap(await engine.resume(handle)).state, "running");
    const resumed = await listening(engine, handle);
    assert.equal(resumed.uploaded_bytes, 0n);
    assert.equal(resumed.connections_accepted, 0);
    assert.equal(resumed.peer_errors, 0);
    return address(resumed);
}

async function native_pair(
    engine: Engine,
    seed_handle: number,
    bound_address: string,
    directory: string,
    source_path: string
): Promise<void> {
    const output_path = join(directory, "download");
    const magnet =
        `magnet:?xt=urn:btih:${info_hash.toString("hex")}` +
        `&x.pe=${encodeURIComponent(bound_address)}`;
    const download = unwrap(await engine.start({ magnet, output_path }));
    await assert.rejects(
        async () => unwrap(await engine.start_seed({ source_path, torrent })),
        capacity_error
    );
    const complete = await until(
        async () => unwrap(await engine.snapshot(download)),
        (value) => {
            assert.notEqual(value.state, "failed", value.error?.message ?? "DownloadFailed");
            return value.state === "complete";
        }
    );
    assert.equal(complete.mode, "download");
    assert.equal(complete.verified_bytes, BigInt(data.length));
    await assert_tree(output_path);
    await assert_tree(source_path);
    const uploaded = await until(
        async () => unwrap(await engine.snapshot(seed_handle)),
        (value) => value.connections_accepted === 2 && value.active_connections === 0
    );
    assert.equal(uploaded.uploaded_bytes, BigInt(data.length));
    assert.equal(uploaded.peer_errors, 0);
    unwrap(await engine.remove(download));
    await assert.rejects(async () => unwrap(await engine.snapshot(download)), stale_handle);
    unwrap(await engine.remove(seed_handle));
}

async function corrupted_source(engine: Engine, directory: string): Promise<void> {
    const source_path = join(directory, "corrupt");
    await write_tree(source_path);
    await writeFile(join(source_path, "nested/b"), Buffer.alloc(7000, 0xff));
    const handle = unwrap(await engine.start_seed({ source_path, torrent }));
    const failure = await until(
        async () => unwrap(await engine.snapshot(handle)),
        (value) => {
            assert.equal(value.listening, false);
            return value.state === "failed";
        }
    );
    assert.equal(failure.error?.message, "HashMismatch");
    assert.equal(failure.connections_accepted, 0);
    assert.equal(failure.uploaded_bytes, 0n);
    unwrap(await engine.remove(handle));
}

function maximum_torrent(): { bytes: Uint8Array; name_length: number } {
    const head = "d4:infod6:lengthi0e4:name";
    const tail = Buffer.from("12:piece lengthi32768e6:pieces0:ee");
    const name_length = 1_048_576 - head.length - tail.length - 8;
    const prefix = Buffer.from(`${head}${name_length}:`);
    const bytes = Buffer.alloc(1_048_576, 0x78);
    prefix.copy(bytes);
    tail.copy(bytes, prefix.length + name_length);
    assert.equal(prefix.length + name_length + tail.length, bytes.length);
    return { bytes, name_length };
}

async function maximum_packet(engine: Engine, directory: string): Promise<void> {
    const source_path = join(directory, "maximum-empty-source");
    await writeFile(source_path, Buffer.alloc(0));
    const fixture = maximum_torrent();
    const handle = unwrap(await engine.start_seed({ source_path, torrent: fixture.bytes }));
    const ready = await listening(engine, handle);
    assert.equal(ready.verified_bytes, 0n);
    assert.equal(ready.piece_count, 0);
    const metadata = unwrap(await engine.metadata(handle));
    assert.equal(metadata.multi_file, false);
    assert.equal(metadata.name.length, fixture.name_length);
    assert.equal(metadata.files[0]?.path[0]?.length, fixture.name_length);
    assert.equal(metadata.length_bytes, 0n);
    unwrap(await engine.remove(handle));
    assert.equal(metadata.name.length, fixture.name_length);
}

async function limited_service(
    engine: Engine,
    source_path: string,
    listen_address = "127.0.0.1:0"
): Promise<void> {
    const handle = unwrap(
        await engine.start_seed({
            connections_limit: 1,
            listen_address,
            source_path,
            torrent,
        })
    );
    const ready = await listening(engine, handle);
    assert.equal(address(ready).startsWith("["), listen_address.startsWith("["));
    const client = new Client(await connect(address(ready)));
    try {
        await client.hello(false);
        await client.interested();
        await client.block(0, 4096, 12_000);
    } finally {
        await client.close();
    }
    const complete = await until(
        async () => unwrap(await engine.snapshot(handle)),
        (value) => {
            assert.notEqual(value.state, "failed", value.error?.message ?? "SeedFailed");
            return value.state === "complete";
        }
    );
    assert.equal(complete.phase, "complete");
    assert.equal(complete.listening, false);
    assert.equal(complete.connections_accepted, 1);
    assert.equal(complete.active_connections, 0);
    unwrap(await engine.remove(handle));
}

async function shutdown(engine: Engine, source_path: string): Promise<void> {
    const handle = unwrap(await engine.start_seed({ source_path, torrent }));
    const ready = await listening(engine, handle);
    const client = await connect(address(ready));
    await until(
        async () => unwrap(await engine.snapshot(handle)).active_connections,
        (value) => value === 1
    );
    unwrap(await engine.close());
    await closed(client);
    await assert.rejects(connect(address(ready)), { code: "ECONNREFUSED" });
    await assert.rejects(async () => unwrap(await engine.snapshot(handle)), engine_closed);
}

async function example_seed(source_path: string, directory: string): Promise<void> {
    const torrent_path = join(directory, "example.torrent");
    await writeFile(torrent_path, torrent);
    const example = fileURLToPath(new URL("../examples/seed.ts", import.meta.url));
    const child = spawn("bun", [example, torrent_path, source_path], {
        stdio: ["ignore", "pipe", "pipe"],
    });
    let output = "";
    let stderr = "";
    let status: number | null | undefined;
    let stopped_by: NodeJS.Signals | null = null;
    let failure: Error | null = null;
    child.stdout.on("data", (bytes: Buffer) => {
        output = (output + bytes.toString()).slice(0, 512);
    });
    child.stderr.on("data", (bytes: Buffer) => {
        stderr = (stderr + bytes.toString()).slice(0, 8192);
    });
    child.once("error", (error) => {
        failure = error;
    });
    child.once("close", (code, signal) => {
        status = code;
        stopped_by = signal;
    });
    const timeout = setTimeout(() => child.kill("SIGKILL"), 8000);
    try {
        await until(
            () => {
                if (failure) {
                    throw failure;
                }
                assert.equal(status, undefined, stderr);
                return output;
            },
            (value) => value.includes("\n")
        );
        assert(output.startsWith("listening: "));
        const bound = output.slice(11).trim();
        const client = new Client(await connect(bound));
        await client.hello(true);
        await client.metadata();
        await client.interested();
        await client.block(0, 4096, 12_000);
        child.kill("SIGTERM");
        await closed(client.socket);
        await until(
            () => status,
            (value) => value !== undefined
        );
        if (process.platform === "win32") {
            assert.equal(stopped_by, "SIGTERM", stderr);
        } else {
            assert.equal(status, 0, stderr);
        }
        await assert.rejects(connect(bound));
    } finally {
        clearTimeout(timeout);
        child.kill();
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
    const inspect =
        runtime === "bun" ? binding.create_bun_inspector : binding.create_native_inspector;
    const inspector: Inspector = unwrap(inspect(addon));
    const directory = await mkdtemp(join(tmpdir(), "zigtorrent-sdk-seeding-"));
    try {
        const source_path = join(directory, "source");
        await write_tree(source_path);
        await admission(engine, source_path);
        assert.throws(() => unwrap(inspector.inspect(new Uint8Array(1_048_577))), input_too_large);
        const handle = await serving(engine, source_path);
        const bound_address = await restart(engine, handle);
        await native_pair(engine, handle, bound_address, directory, source_path);
        await corrupted_source(engine, directory);
        await maximum_packet(engine, directory);
        await limited_service(engine, source_path);
        await limited_service(engine, source_path, "[::1]:0");
        await check_seed_tracker(engine, source_path, info, info_hash);
        await check_seed_concurrency(engine, directory);
        await check_dht_seed(engine, directory);
        await shutdown(engine, source_path);
        await example_seed(source_path, directory);
        process.stdout.write(`SDK seeding ${runtime}: metadata, upload, restart, cleanup passed\n`);
    } finally {
        unwrap(await engine.close());
        for (const socket of sockets) {
            socket.destroy();
        }
        await rm(directory, { force: true, recursive: true });
    }
}

await main();
