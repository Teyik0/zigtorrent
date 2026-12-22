import assert from "node:assert/strict";
import { open, readFile } from "node:fs/promises";
import { createConnection, type Socket } from "node:net";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { Engine } from "../src/types.ts";
import { settle_ms } from "./deadlines.ts";
import { fill_chunk } from "./large_piece_fixture.ts";
import type { Remote } from "./large_piece_remote.ts";
import { unwrap } from "./unwrap.ts";
import { bounded } from "./v2_peer_fixture.ts";

class Client {
    readonly socket: Socket;
    readonly input: AsyncIterator<string | Buffer>;
    readonly closed: Promise<void>;
    pending: Buffer = Buffer.alloc(0);
    constructor(socket: Socket) {
        this.socket = socket;
        this.input = socket[Symbol.asyncIterator]();
        this.closed = new Promise((resolve) => socket.once("close", resolve));
    }
    async read(length: number): Promise<Buffer> {
        assert(length > 0 && length <= 16_393);
        while (this.pending.length < length) {
            const received = await bounded(this.input.next(), 3000);
            if (received.done) {
                throw new Error("EndOfStream");
            }
            this.pending = Buffer.concat([this.pending, Buffer.from(received.value)]);
            assert(this.pending.length <= 65_536);
        }
        const result = Buffer.from(this.pending.subarray(0, length));
        this.pending = this.pending.subarray(length);
        return result;
    }
    async message(): Promise<Buffer> {
        const length = (await this.read(4)).readUInt32BE();
        assert(length <= 16_393);
        return length === 0 ? Buffer.alloc(0) : this.read(length);
    }
    send(payload: Buffer): void {
        const header = Buffer.alloc(4);
        header.writeUInt32BE(payload.length);
        this.socket.write(Buffer.concat([header, payload]));
    }
    async block(piece: number, begin: number, length: number): Promise<Buffer> {
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(piece, 1);
        request.writeUInt32BE(begin, 5);
        request.writeUInt32BE(length, 9);
        this.send(request);
        const payload = await this.message();
        assert.equal(payload[0], 7);
        assert.deepEqual(payload.subarray(1, 9), request.subarray(1, 9));
        assert.equal(payload.length, length + 9);
        return payload.subarray(9);
    }
    async close(): Promise<void> {
        this.socket.destroy();
        await bounded(this.closed, 1500);
    }
}
async function connect(address: string, hash: Buffer): Promise<Client> {
    const separator = address.lastIndexOf(":");
    const socket = createConnection({
        host: address.slice(0, separator),
        port: Number(address.slice(separator + 1)),
    });
    socket.setNoDelay(true);
    socket.on("error", () => undefined);
    const closed = new Promise<void>((resolve) => socket.once("close", resolve));
    try {
        await bounded(
            new Promise<void>((resolve, reject) => {
                socket.once("connect", resolve);
                socket.once("error", reject);
            }),
            3000
        );
        const client = new Client(socket);
        socket.write(
            Buffer.concat([
                Buffer.from("\x13BitTorrent protocol"),
                Buffer.alloc(8),
                hash,
                Buffer.alloc(20, 76),
            ])
        );
        assert.deepEqual((await client.read(68)).subarray(28, 48), hash);
        assert.deepEqual(await client.message(), Buffer.from([5, 0xc0]));
        client.send(Buffer.from([2]));
        assert.deepEqual(await client.message(), Buffer.from([1]));
        return client;
    } catch (cause) {
        socket.destroy();
        await bounded(closed, 1500);
        throw cause;
    }
}
function expected(bytes: Buffer, offset: number): void {
    const reference = Buffer.alloc(bytes.length);
    fill_chunk(reference, offset);
    assert.deepEqual(bytes, reference);
}
async function ready(engine: Engine, handle: number): Promise<string> {
    for (const end = performance.now() + settle_ms; performance.now() < end; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        assert.notEqual(snapshot.state, "failed", snapshot.error?.code ?? "LargeSeedFailed");
        if (snapshot.listening && snapshot.bound_address) {
            return snapshot.bound_address;
        }
        await delay(5);
    }
    throw new Error("LargeSeedReadyDeadline");
}
async function counters(engine: Engine, handle: number, uploaded: bigint): Promise<void> {
    for (const end = performance.now() + 1000; performance.now() < end; ) {
        const snapshot = unwrap(await engine.snapshot(handle));
        if (
            snapshot.uploaded_bytes === uploaded &&
            (uploaded !== 16_385n || snapshot.error?.code === "HashMismatch")
        ) {
            return;
        }
        await delay(5);
    }
    const snapshot = unwrap(await engine.snapshot(handle));
    assert.equal(snapshot.uploaded_bytes, uploaded);
    if (uploaded === 16_385n) {
        assert.equal(snapshot.error?.code, "HashMismatch");
    }
}
export async function seed(engine: Engine, peer: Remote): Promise<void> {
    const handle = unwrap(
        await engine.start_seed({
            listen_address: "127.0.0.1:0",
            peer_timeout_ms: 3000,
            source_path: join(peer.directory, "download"),
            torrent: new Uint8Array(await readFile(join(peer.directory, "data.torrent"))),
        })
    );
    let client: Client | undefined;
    try {
        client = await connect(await ready(engine, handle), peer.data.info_hash);
        const metadata = unwrap(await engine.metadata(handle));
        assert.equal(metadata.info_hash, peer.data.info_hash.toString("hex"));
        assert.equal(metadata.piece_length_bytes, BigInt(peer.data.piece_bytes));
        const begin = peer.data.piece_bytes - 16_384;
        expected(await client.block(0, begin, 16_384), begin);
        expected(await client.block(1, 32_768, 1), peer.data.piece_bytes + 32_768);
        const source = await open(join(peer.directory, "download"), "r+");
        try {
            const poison = Buffer.alloc(1, ((begin % 251) + 1) % 251);
            assert.equal((await source.write(poison, 0, 1, begin)).bytesWritten, 1);
        } finally {
            await source.close();
        }
        let uploaded = 32_769n;
        try {
            expected(await client.block(0, begin, 16_384), begin);
        } catch (cause) {
            if (!(cause instanceof Error) || cause.message !== "EndOfStream") {
                throw cause;
            }
            assert.equal(client.pending.length, 0);
            uploaded = 16_385n;
        }
        await counters(engine, handle, uploaded);
    } finally {
        await client?.close();
        unwrap(await engine.remove(handle));
    }
}
