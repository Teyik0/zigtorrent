import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { writeFile } from "node:fs/promises";
import { createConnection, type Socket } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine, TransferSnapshot } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

const metadata_id_pattern = /11:ut_metadatai(?<id>\d+)e/u;
const piece_bytes = 32_768;
const mse_sync_window_bytes = 96 + 512 + 20 + 1;
const data = Buffer.from(Array.from({ length: 40_001 }, (_, index) => (index * 17 + 3) % 251));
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
const torrent = Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("e")]);

function frame(payload: Buffer): Buffer {
    const length = Buffer.alloc(4);
    length.writeUInt32BE(payload.length);
    return Buffer.concat([length, payload]);
}

async function closed(socket: Socket): Promise<void> {
    if (socket.closed) {
        return;
    }
    socket.resume();
    await new Promise<void>((finished, reject) => {
        const timeout = setTimeout(() => {
            socket.destroy();
            reject(new Error("SeedConcurrentCloseDeadline"));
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
    uploaded = 0n;
    chunks = 0;
    messages = 0;
    metadata_id = 0;
    identity = Buffer.alloc(0);
    readonly peer_id = Buffer.alloc(20, 0x43);

    private constructor(socket: Socket) {
        this.socket = socket;
        this.iterator = socket[Symbol.asyncIterator]();
        assert(socket.localPort);
        this.peer_id.writeUInt16BE(socket.localPort, 18);
    }

    static async connect(address: string): Promise<Client> {
        const separator = address.lastIndexOf(":");
        assert(separator > 0);
        const socket = createConnection({
            host: address.slice(0, separator),
            port: Number(address.slice(separator + 1)),
        });
        socket.on("error", () => undefined);
        socket.setNoDelay(true);
        const timeout = setTimeout(() => socket.destroy(new Error("ConnectDeadline")), 2000);
        try {
            await new Promise<void>((resolve, reject) => {
                socket.once("connect", resolve);
                socket.once("error", reject);
            });
            return new Client(socket);
        } catch (error) {
            socket.destroy();
            throw error;
        } finally {
            clearTimeout(timeout);
        }
    }

    async read(length: number): Promise<Buffer> {
        assert(length > 0 && length <= 65_536);
        while (this.pending.length < length) {
            const timeout = setTimeout(() => {
                this.socket.destroy(new Error("SeedConcurrentReadDeadline"));
            }, 3000);
            let result: IteratorResult<string | Buffer>;
            try {
                result = await this.iterator.next();
            } finally {
                clearTimeout(timeout);
            }
            assert(!result.done, "UnexpectedEndOfStream");
            assert(++this.chunks <= 256);
            const bytes =
                typeof result.value === "string" ? Buffer.from(result.value) : result.value;
            assert(this.pending.length + bytes.length <= 131_072);
            this.pending = Buffer.concat([this.pending, bytes]);
        }
        const bytes = this.pending.subarray(0, length);
        this.pending = this.pending.subarray(length);
        return bytes;
    }

    async message(): Promise<Buffer> {
        assert(++this.messages <= 128);
        const length = (await this.read(4)).readUInt32BE(0);
        assert(length <= 32_774);
        return length === 0 ? Buffer.alloc(0) : this.read(length);
    }

    send_hello(): void {
        const reserved = Buffer.alloc(8);
        reserved[5] = 16;
        this.socket.write(
            Buffer.concat([
                Buffer.from("\x13BitTorrent protocol"),
                reserved,
                info_hash,
                this.peer_id,
            ])
        );
    }

    async hello(already_sent = false): Promise<void> {
        if (!already_sent) {
            this.send_hello();
        }
        const hello = await this.read(68);
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), info_hash);
        this.identity = Buffer.from(hello.subarray(48, 68));
        const handshake = await this.message();
        assert.equal(handshake[0], 20);
        assert.equal(handshake[1], 0);
        const match = handshake.subarray(2).toString().match(metadata_id_pattern);
        this.metadata_id = Number(match?.groups?.id);
        assert(this.metadata_id > 0 && this.metadata_id < 256);
        assert.deepEqual(await this.message(), Buffer.from([5, 0xc0]));
    }

    async metadata(id: number, options: { negotiate?: boolean } = {}): Promise<void> {
        if (options.negotiate !== false) {
            this.socket.write(frame(Buffer.from(`\x14\x00d1:md11:ut_metadatai${id}eee`)));
        }
        this.socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([20, this.metadata_id]),
                    Buffer.from("d8:msg_typei0e5:piecei0ee"),
                ])
            )
        );
        const prefix = Buffer.concat([
            Buffer.from([20, id]),
            Buffer.from(`d8:msg_typei1e5:piecei0e10:total_sizei${info.length}ee`),
        ]);
        assert.deepEqual(await this.message(), Buffer.concat([prefix, info]));
    }

    async interested(): Promise<void> {
        this.socket.write(frame(Buffer.from([2])));
        assert.deepEqual(await this.message(), Buffer.from([1]));
    }

    async block(index: number, begin: number, length: number): Promise<void> {
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(index, 1);
        request.writeUInt32BE(begin, 5);
        request.writeUInt32BE(length, 9);
        this.socket.write(frame(request));
        const response = await this.message();
        assert.equal(response[0], 7);
        assert.deepEqual(response.subarray(1, 9), request.subarray(1, 9));
        const start = index * piece_bytes + begin;
        assert.deepEqual(response.subarray(9), data.subarray(start, start + length));
        this.uploaded += BigInt(length);
    }

    async close(): Promise<void> {
        const closing = closed(this.socket);
        this.socket.end();
        await closing;
    }
}

async function observe(
    engine: Engine,
    handle: number,
    accepts: (snapshot: TransferSnapshot) => boolean
): Promise<TransferSnapshot> {
    const deadline = Date.now() + 5000;
    while (Date.now() < deadline) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.message ?? "");
        if (accepts(snapshot)) {
            return snapshot;
        }
        await delay(5);
    }
    throw new Error("SeedConcurrencySnapshotDeadline");
}

async function start(engine: Engine, source_path: string): Promise<[number, string]> {
    const handle = unwrap(
        await engine.start_seed({
            announce_trackers: false,
            peer_timeout_ms: 4000,
            source_path,
            torrent,
        })
    );
    try {
        const snapshot = await observe(engine, handle, (value) => value.listening);
        assert(snapshot.bound_address);
        return [handle, snapshot.bound_address];
    } catch (error) {
        unwrap(await engine.remove(handle));
        throw error;
    }
}

async function overlap(first: Client, second: Client): Promise<void> {
    for (let index = 0; index < 8; index++) {
        await Promise.all([first.block(0, 123, 8192), second.block(1, 19, 4096)]);
    }
    for (let index = 0; index < 4; index++) {
        await Promise.all([first.block(1, 0, 7233), second.block(0, 16_384, 16_384)]);
    }
}

async function two_peers(engine: Engine, source_path: string): Promise<void> {
    const [handle, address] = await start(engine, source_path);
    const clients: Client[] = [];
    try {
        const first = await Client.connect(address);
        clients.push(first);
        await observe(engine, handle, (value) => value.active_connections === 1);
        const second = await Client.connect(address);
        clients.push(second);
        await second.hello();
        await second.metadata(7);
        await second.interested();
        await second.block(0, 4096, 12_000);
        await observe(engine, handle, (value) => value.active_connections === 2);
        await first.hello();
        await first.metadata(9);
        await first.interested();
        assert.deepEqual(first.identity, second.identity);
        for (let request = 0; request < 3; request++) {
            await second.metadata(7, { negotiate: false });
        }
        await first.metadata(9, { negotiate: false });
        await overlap(first, second);
        const third = await Client.connect(address);
        clients.push(third);
        third.send_hello();
        await delay(100);
        assert.equal(third.socket.bytesRead, 0);
        const full = unwrap(await engine.snapshot(handle));
        assert.equal(full.active_connections, 2);
        assert.equal(full.connections_accepted, 2);
        await first.close();
        await third.hello(true);
        await third.metadata(11);
        await third.interested();
        await third.block(1, 0, 7);
        await observe(engine, handle, (value) => value.connections_accepted === 3);
        const uploaded = first.uploaded + second.uploaded + third.uploaded;
        await observe(engine, handle, (value) => value.uploaded_bytes === uploaded);
        const paused = unwrap(await engine.pause(handle));
        assert.equal(paused.active_connections, 0);
        assert.equal(paused.listening, false);
        assert.equal(paused.uploaded_bytes, uploaded);
        assert.equal(paused.peer_errors, 0);
        await Promise.all(clients.map((client) => closed(client.socket)));
    } finally {
        for (const client of clients) {
            client.socket.destroy();
        }
        unwrap(await engine.remove(handle));
    }
}

async function malformed_isolation(engine: Engine, source_path: string): Promise<void> {
    const [handle, address] = await start(engine, source_path);
    const clients: Client[] = [];
    try {
        const healthy = await Client.connect(address);
        clients.push(healthy);
        await healthy.hello();
        await healthy.interested();
        const hostile = await Client.connect(address);
        clients.push(hostile);
        await observe(engine, handle, (value) => value.active_connections === 2);
        hostile.socket.write(Buffer.alloc(mse_sync_window_bytes));
        await closed(hostile.socket);
        const isolated = await observe(engine, handle, (value) => value.peer_errors === 1);
        assert.equal(isolated.active_connections, 1);
        assert.equal(isolated.listening, true);
        await healthy.block(1, 19, 4096);
        const uploaded = await observe(engine, handle, (value) => value.uploaded_bytes === 4096n);
        assert.equal(uploaded.state, "running");
        await healthy.close();
    } finally {
        for (const client of clients) {
            client.socket.destroy();
        }
        unwrap(await engine.remove(handle));
    }
}

async function parallel_slots(engine: Engine, source_path: string): Promise<void> {
    const handles: number[] = [];
    const clients: Client[] = [];
    try {
        for (let slot = 0; slot < 2; slot++) {
            const [handle, address] = await start(engine, source_path);
            handles.push(handle);
            for (let peer = 0; peer < 2; peer++) {
                const client = await Client.connect(address);
                clients.push(client);
                await client.hello();
                await client.metadata(7 + slot * 2 + peer);
                await client.interested();
            }
            await observe(engine, handle, (value) => value.active_connections === 2);
        }
        await Promise.all(clients.map((client, index) => client.block(index % 2, 0, 4096)));
        for (const handle of handles) {
            await observe(engine, handle, (value) => value.uploaded_bytes === 8192n);
        }
        const paused = await Promise.all(
            handles.map(async (handle) => unwrap(await engine.pause(handle)))
        );
        for (const snapshot of paused) {
            assert.equal(snapshot.active_connections, 0);
            assert.equal(snapshot.uploaded_bytes, 8192n);
            assert.equal(snapshot.listening, false);
        }
        await Promise.all(clients.map((client) => closed(client.socket)));
    } finally {
        for (const client of clients) {
            client.socket.destroy();
        }
        for (const handle of handles) {
            unwrap(await engine.remove(handle));
        }
    }
}

export async function check_seed_concurrency(engine: Engine, directory: string): Promise<void> {
    const source_path = join(directory, "concurrent-seed-source");
    await writeFile(source_path, data);
    await two_peers(engine, source_path);
    await malformed_isolation(engine, source_path);
    await parallel_slots(engine, source_path);
}
