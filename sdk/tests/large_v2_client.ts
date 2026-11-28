import assert from "node:assert/strict";
import { createConnection, type Socket } from "node:net";
import { digest, type Tree } from "./large_v2_fixture.ts";
import type { Remote } from "./large_v2_remote.ts";
import { bounded } from "./v2_peer_fixture.ts";

export class Client {
    readonly socket: Socket;
    readonly input: AsyncIterator<string | Buffer>;
    readonly closed: Promise<void>;
    pending: Buffer = Buffer.alloc(0);
    frames = 0;
    readonly started_ms = performance.now();
    readonly timeout_ms: number;
    constructor(address: string, options: Readonly<{ timeout_ms?: number }> = {}) {
        this.timeout_ms = options.timeout_ms ?? 3000;
        assert(
            Number.isInteger(this.timeout_ms) && this.timeout_ms > 0 && this.timeout_ms <= 10_000
        );
        const separator = address.lastIndexOf(":");
        this.socket = createConnection({
            host: address.slice(0, separator),
            port: Number(address.slice(separator + 1)),
        });
        this.socket.setNoDelay(true);
        this.socket.on("error", () => undefined);
        this.closed = new Promise((resolve) => this.socket.once("close", resolve));
        this.input = this.socket[Symbol.asyncIterator]();
    }
    async read(length: number): Promise<Buffer> {
        assert(length > 0 && length <= 18_000);
        while (this.pending.length < length) {
            const next = await bounded(this.input.next(), this.timeout_ms);
            if (next.done) {
                throw new Error("EndOfStream");
            }
            this.pending = Buffer.concat([this.pending, Buffer.from(next.value)]);
            assert(this.pending.length <= 262_144);
        }
        const value = Buffer.from(this.pending.subarray(0, length));
        this.pending = this.pending.subarray(length);
        return value;
    }
    async message(): Promise<Buffer> {
        const length = (await this.read(4)).readUInt32BE();
        assert(++this.frames <= 5000);
        return length === 0 ? Buffer.alloc(0) : this.read(length);
    }
    send(payload: Buffer): void {
        const size = Buffer.alloc(4);
        size.writeUInt32BE(payload.length);
        this.socket.write(Buffer.concat([size, payload]));
    }
    private async handshake(hash: Buffer): Promise<void> {
        this.socket.write(
            Buffer.concat([
                Buffer.from("\x13BitTorrent protocol"),
                Buffer.alloc(8),
                hash.subarray(0, 20),
                Buffer.alloc(20, 77),
            ])
        );
        assert.deepEqual((await this.read(68)).subarray(28, 48), hash.subarray(0, 20));
        assert.deepEqual(await this.message(), Buffer.from([5, 0xc0]));
    }
    async hello(peer: Remote): Promise<void> {
        await this.handshake(peer.data.hash);
        assert.deepEqual(await this.message(), Buffer.from([1]));
        this.send(Buffer.from([2]));
    }
    async hello_seed(hash: Buffer): Promise<void> {
        await this.handshake(hash);
        this.send(Buffer.from([2]));
        assert.deepEqual(await this.message(), Buffer.from([1]));
    }
    async block(piece: number, begin: number, length: number): Promise<Buffer> {
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(piece, 1);
        request.writeUInt32BE(begin, 5);
        request.writeUInt32BE(length, 9);
        this.send(request);
        const response = await this.message();
        assert.equal(response[0], 7);
        assert.deepEqual(response.subarray(1, 9), request.subarray(1, 9));
        assert.equal(response.length, length + 9);
        return response.subarray(9);
    }
    async close(): Promise<void> {
        this.socket.destroy();
        await bounded(this.closed, 1500);
    }
}
export function root(bytes: Buffer): Buffer {
    assert(bytes.length >= 32 && Number.isInteger(Math.log2(bytes.length / 32)));
    for (let width = bytes.length / 32; width > 1; width /= 2) {
        for (let index = 0; index < width / 2; index += 1) {
            digest(bytes.subarray(index * 64, index * 64 + 64)).copy(bytes, index * 32);
        }
    }
    return Buffer.from(bytes.subarray(0, 32));
}
export async function hashes(
    client: Client,
    source: Tree,
    base: number,
    index: number,
    length: number,
    valid: boolean
): Promise<void> {
    const request = Buffer.alloc(49);
    request[0] = 21;
    source.root.copy(request, 1);
    request.writeUInt32BE(base, 33);
    request.writeUInt32BE(index, 37);
    request.writeUInt32BE(length, 41);
    request.writeUInt32BE(source.depth - base - 1, 45);
    client.send(request);
    const response = await client.message();
    assert.equal(response[0], 22);
    assert.deepEqual(response.subarray(1, 49), request.subarray(1));
    let hash = root(Buffer.from(response.subarray(49, 49 + length * 32)));
    let position = index / length;
    for (let offset = 49 + length * 32; offset < response.length; offset += 32) {
        const sibling = response.subarray(offset, offset + 32);
        assert.equal(sibling.length, 32);
        hash = digest(Buffer.concat(position % 2 === 0 ? [hash, sibling] : [sibling, hash]));
        position = Math.floor(position / 2);
    }
    if (valid) {
        assert.deepEqual(hash, source.root);
    } else {
        assert.notDeepEqual(hash, source.root);
    }
}
