import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createConnection, type Socket } from "node:net";
import { join } from "node:path";

const metadata_id_pattern = /11:ut_metadatai(?<id>\d+)e/u;
const size_pattern = /13:metadata_sizei(?<size>\d+)e/u;
const [, , address = "", directory = "", mode = "full"] = process.argv;
assert(address && directory);
const info = await readFile(join(directory, "expected.info"));
const sha1 = (bytes: Buffer): Buffer => createHash("sha1").update(bytes).digest();
const v2 = mode === "v2_hold";
const info_hash = createHash(v2 ? "sha256" : "sha1")
    .update(info)
    .digest();

async function bounded<T>(operation: Promise<T>): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
        return await Promise.race([
            operation,
            new Promise<never>((_resolve, reject) => {
                timer = setTimeout(() => reject(new Error("HybridV1ClientDeadline")), 4000);
            }),
        ]);
    } finally {
        clearTimeout(timer);
    }
}

function frame(payload: Buffer): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

class Client {
    readonly socket: Socket;
    readonly iterator: AsyncIterator<string | Buffer>;
    pending: Buffer = Buffer.alloc(0);
    frames = 0;
    chunks = 0;

    constructor(socket: Socket) {
        this.socket = socket;
        this.iterator = socket[Symbol.asyncIterator]();
    }

    async read(length: number): Promise<Buffer> {
        assert(length > 0 && length <= 32_774);
        while (this.pending.length < length) {
            const next = await bounded(this.iterator.next());
            assert(!next.done);
            assert(++this.chunks <= 128);
            const bytes = typeof next.value === "string" ? Buffer.from(next.value) : next.value;
            assert(this.pending.length + bytes.length <= 131_072);
            this.pending = Buffer.concat([this.pending, bytes]);
        }
        const result = this.pending.subarray(0, length);
        this.pending = this.pending.subarray(length);
        return result;
    }

    async message(): Promise<Buffer> {
        assert(++this.frames <= 64);
        const length = (await this.read(4)).readUInt32BE(0);
        assert(length > 0 && length <= 32_774);
        return this.read(length);
    }

    async hello(): Promise<number> {
        const reserved = Buffer.alloc(8);
        reserved[5] = 0x10;
        reserved[7] = mode === "upgrade" ? 0x10 : 0;
        this.socket.write(
            Buffer.concat([
                Buffer.from("\x13BitTorrent protocol"),
                reserved,
                info_hash.subarray(0, 20),
                Buffer.alloc(20, 0x58),
            ])
        );
        const hello = await this.read(68);
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), info_hash.subarray(0, 20));
        if (mode === "upgrade") {
            assert.equal(Math.floor(hello.readUInt8(27) / 16) % 2, 0);
        }
        const extension = await this.message();
        assert.deepEqual(extension.subarray(0, 2), Buffer.from([20, 0]));
        const fields = extension.subarray(2).toString();
        const id = Number(fields.match(metadata_id_pattern)?.groups?.id);
        assert(id > 0 && id < 256);
        assert.equal(Number(fields.match(size_pattern)?.groups?.size), info.length);
        assert.deepEqual(await this.message(), Buffer.from([5, 0xf0]));
        return id;
    }

    async metadata(id: number): Promise<void> {
        this.socket.write(frame(Buffer.from("\x14\x00d1:md11:ut_metadatai7eee")));
        this.socket.write(
            frame(Buffer.concat([Buffer.from([20, id]), Buffer.from("d8:msg_typei0e5:piecei0ee")]))
        );
        const prefix = Buffer.from(
            `\x14\x07d8:msg_typei1e5:piecei0e10:total_sizei${info.length}ee`
        );
        const response = await this.message();
        assert.deepEqual(response, Buffer.concat([prefix, info]));
        assert.deepEqual(
            createHash(v2 ? "sha256" : "sha1")
                .update(response.subarray(prefix.length))
                .digest(),
            info_hash
        );
    }

    async block(piece: number, begin: number, expected: Buffer): Promise<void> {
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(piece, 1);
        request.writeUInt32BE(begin, 5);
        request.writeUInt32BE(expected.length, 9);
        this.socket.write(frame(request));
        const response = await this.message();
        assert.equal(response[0], 7);
        assert.deepEqual(response.subarray(1, 9), request.subarray(1, 9));
        assert.deepEqual(response.subarray(9), expected);
    }

    async bad_request(): Promise<void> {
        this.socket.write(frame(Buffer.from([2])));
        assert.deepEqual(await this.message(), Buffer.from([1]));
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(4, 1);
        request.writeUInt32BE(1, 9);
        this.socket.write(frame(request));
        assert.equal(this.pending.length, 0);
        assert((await bounded(this.iterator.next())).done);
    }

    async data(): Promise<void> {
        this.socket.write(frame(Buffer.from([2])));
        assert.deepEqual(await this.message(), Buffer.from([1]));
        const a = await readFile(join(directory, "expected", "a"));
        const c = await readFile(join(directory, "expected", "nested", "c"));
        const pieces = [
            a.subarray(0, 32_768),
            a.subarray(32_768),
            c.subarray(0, 32_768),
            c.subarray(32_768),
        ];
        const marker = Buffer.from("6:pieces80:");
        const start = info.indexOf(marker) + marker.length;
        assert(start >= marker.length);
        for (let index = 0; index < pieces.length; index++) {
            const actual = pieces[index];
            assert(actual);
            const padded = index === 1 ? Buffer.concat([actual, Buffer.alloc(32_767)]) : actual;
            assert.deepEqual(
                sha1(padded),
                info.subarray(start + index * 20, start + (index + 1) * 20)
            );
            const bytes = v2 ? actual : padded;
            for (let begin = 0; begin < bytes.length; begin += 16_384) {
                await this.block(index, begin, bytes.subarray(begin, begin + 16_384));
            }
        }
    }
}

async function release(): Promise<void> {
    process.stdout.write("ready\n");
    await bounded(
        new Promise<void>((resolve) =>
            process.stdin.once("data", (bytes: Buffer) => {
                assert.equal(bytes.toString(), "release\n");
                resolve();
            })
        )
    );
    process.stdin.destroy();
}

const separator = address.lastIndexOf(":");
const socket = createConnection({
    host: address.slice(0, separator),
    port: Number(address.slice(separator + 1)),
});
socket.on("error", () => undefined);
socket.setNoDelay(true);
try {
    await bounded(
        new Promise<void>((resolve, reject) => {
            socket.once("connect", resolve);
            socket.once("error", reject);
        })
    );
    const client = new Client(socket);
    await client.metadata(await client.hello());
    if (mode === "hold" || mode === "v2_hold") {
        await release();
    }
    if (mode === "bad_request") {
        await client.bad_request();
    } else {
        await client.data();
    }
    process.stdout.write(`passed:hybrid_${mode}\n`);
} catch (error) {
    console.error(error);
    process.exitCode = 1;
} finally {
    socket.destroy();
}
