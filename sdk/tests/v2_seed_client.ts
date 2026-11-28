import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createConnection, type Socket } from "node:net";
import { join } from "node:path";

const metadata_id_pattern = /11:ut_metadatai(?<id>\d+)e/u;
const metadata_size_pattern = /13:metadata_sizei(?<size>\d+)e/u;
const [, , address = "", directory = "", mode = "full", expected_identity = ""] = process.argv;
assert(address && directory);
const sockets = new Set<Socket>();
const info = await readFile(join(directory, "expected.info"));
const full_hash = createHash("sha256").update(info).digest();
const roots = (await readFile(join(directory, "v2.roots"), "utf8")).split(",");
const digest = (value: Uint8Array): Buffer => createHash("sha256").update(value).digest();

function frame(payload: Uint8Array): Buffer {
    const header = Buffer.alloc(4);
    header.writeUInt32BE(payload.length);
    return Buffer.concat([header, payload]);
}

async function bounded<T>(operation: Promise<T>): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
        return await Promise.race([
            operation,
            new Promise<never>((_resolve, reject) => {
                timer = setTimeout(() => reject(new Error("V2SeedClientDeadline")), 4000);
            }),
        ]);
    } finally {
        clearTimeout(timer);
    }
}

class Client {
    readonly socket: Socket;
    readonly iterator: AsyncIterator<string | Buffer>;
    pending = Buffer.alloc(0);
    messages = 0;
    metadata_id = 0;

    constructor(socket: Socket) {
        this.socket = socket;
        this.iterator = socket[Symbol.asyncIterator]();
    }

    static async connect(): Promise<Client> {
        assert(address);
        const separator = address.lastIndexOf(":");
        const socket = createConnection({
            host: address.slice(0, separator),
            port: Number(address.slice(separator + 1)),
        });
        sockets.add(socket);
        socket.setNoDelay(true);
        socket.on("error", () => undefined);
        socket.on("close", () => sockets.delete(socket));
        await bounded(
            new Promise<void>((resolve, reject) => {
                socket.once("connect", resolve);
                socket.once("error", reject);
            })
        );
        return new Client(socket);
    }

    async read(length: number): Promise<Buffer> {
        assert(length > 0 && length <= 65_536);
        while (this.pending.length < length) {
            const result = await bounded(this.iterator.next());
            assert(!result.done, "UnexpectedEndOfStream");
            const bytes =
                typeof result.value === "string" ? Buffer.from(result.value) : result.value;
            this.pending = Buffer.concat([this.pending, bytes]);
            assert(this.pending.length <= 131_072);
        }
        const output = this.pending.subarray(0, length);
        this.pending = this.pending.subarray(length);
        return output;
    }

    async message(): Promise<Buffer> {
        assert(++this.messages <= 128);
        const length = (await this.read(4)).readUInt32BE(0);
        assert(length <= 65_536);
        return length === 0 ? Buffer.alloc(0) : this.read(length);
    }

    async hello(extensions: boolean): Promise<void> {
        const reserved = Buffer.alloc(8);
        reserved[5] = extensions ? 0x10 : 0;
        this.socket.write(
            Buffer.concat([
                Buffer.from("\x13BitTorrent protocol"),
                reserved,
                full_hash.subarray(0, 20),
                Buffer.alloc(20, 0x59),
            ])
        );
        const hello = await this.read(68);
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), full_hash.subarray(0, 20));
        if (expected_identity) {
            assert.deepEqual(hello.subarray(48, 68), Buffer.from(expected_identity, "hex"));
        }
        if (extensions) {
            assert.equal(Math.floor(hello.readUInt8(25) / 16) % 2, 1);
            const handshake = await this.message();
            assert.deepEqual(handshake.subarray(0, 2), Buffer.from([20, 0]));
            const fields = handshake.subarray(2).toString();
            this.metadata_id = Number(fields.match(metadata_id_pattern)?.groups?.id);
            assert(this.metadata_id > 0 && this.metadata_id < 256);
            assert.equal(Number(fields.match(metadata_size_pattern)?.groups?.size), info.length);
        }
        assert.deepEqual(await this.message(), Buffer.from([5, 0xf0]));
    }

    metadata_request(): Promise<Buffer> {
        this.socket.write(
            frame(
                Buffer.concat([
                    Buffer.from([20, this.metadata_id]),
                    Buffer.from("d8:msg_typei0e5:piecei0ee"),
                ])
            )
        );
        return this.message();
    }

    async metadata(quota: boolean): Promise<void> {
        this.socket.write(frame(Buffer.from("\x14\x00d1:md11:ut_metadatai7eee")));
        const prefix = Buffer.from(
            `\x14\x07d8:msg_typei1e5:piecei0e10:total_sizei${info.length}ee`
        );
        for (let index = 0; index < (quota ? 4 : 1); index++) {
            const response = await this.metadata_request();
            assert.deepEqual(response, Buffer.concat([prefix, info]));
            assert.deepEqual(digest(response.subarray(prefix.length)), full_hash);
        }
        if (quota) {
            assert.deepEqual(
                await this.metadata_request(),
                Buffer.from("\x14\x07d8:msg_typei2e5:piecei0ee")
            );
        }
    }

    async hashes(unknown = false): Promise<void> {
        for (const encoded of roots) {
            const request = Buffer.alloc(49);
            request[0] = 21;
            const root = Buffer.from(encoded, "hex");
            (unknown ? Buffer.alloc(32, 0x7a) : root).copy(request, 1);
            request.writeUInt32BE(1, 33);
            request.writeUInt32BE(2, 41);
            this.socket.write(frame(request));
            const response = await this.message();
            assert.equal(response[0], unknown ? 23 : 22);
            assert.deepEqual(response.subarray(1, 49), request.subarray(1));
            assert.equal(response.length, unknown ? 49 : 113);
            if (!unknown) {
                assert.deepEqual(digest(response.subarray(49)), root);
            }
        }
    }

    async hash_quota(): Promise<void> {
        const request = Buffer.alloc(49);
        request[0] = 21;
        Buffer.from(roots[0] ?? "", "hex").copy(request, 1);
        request.writeUInt32BE(1, 33);
        request.writeUInt32BE(2, 41);
        for (let index = 0; index < 64; index++) {
            this.socket.write(frame(request));
            const response = await this.message();
            assert.equal(response[0], 22);
            assert.deepEqual(response.subarray(1, 49), request.subarray(1));
        }
        this.socket.write(frame(request));
        await this.remote_close();
    }

    async interested(): Promise<void> {
        this.socket.write(frame(Buffer.from([2])));
        assert.deepEqual(await this.message(), Buffer.from([1]));
    }

    request(piece: number, begin: number, length: number): Buffer {
        const request = Buffer.alloc(13);
        request[0] = 6;
        request.writeUInt32BE(piece, 1);
        request.writeUInt32BE(begin, 5);
        request.writeUInt32BE(length, 9);
        this.socket.write(frame(request));
        return request;
    }

    async data(): Promise<void> {
        let piece = 0;
        for (const name of ["a", "nested/c"]) {
            const file = await readFile(join(directory, "expected", name));
            for (let offset = 0; offset < file.length; offset += 32_768) {
                const end = Math.min(offset + 32_768, file.length);
                for (let begin = 0; begin < end - offset; begin += 16_384) {
                    const length = Math.min(16_384, end - offset - begin);
                    const request = this.request(piece, begin, length);
                    const response = await this.message();
                    assert.equal(response[0], 7);
                    assert.deepEqual(response.subarray(1, 9), request.subarray(1, 9));
                    assert.deepEqual(
                        response.subarray(9),
                        file.subarray(offset + begin, offset + begin + length)
                    );
                }
                piece++;
            }
        }
        assert.equal(piece, 4);
    }

    async remote_close(): Promise<void> {
        assert.equal(this.pending.length, 0);
        const result = await bounded(this.iterator.next());
        assert(result.done, "UnexpectedPayloadBeforeClose");
    }

    close(): void {
        this.socket.destroy();
    }
}

async function full(): Promise<void> {
    const metadata = await Client.connect();
    await metadata.hello(true);
    await metadata.metadata(false);
    metadata.close();
    const hashes = await Client.connect();
    await hashes.hello(false);
    await hashes.hashes();
    hashes.close();
    const data = await Client.connect();
    await data.hello(false);
    await data.interested();
    await data.data();
    data.close();
}

async function scenario(): Promise<void> {
    if (mode === "full") {
        return full();
    }
    const client = await Client.connect();
    if (mode === "capacity") {
        return client.remote_close();
    }
    await client.hello(mode === "metadata_quota");
    if (mode === "metadata_quota") {
        await client.metadata(true);
    } else if (mode === "unknown_hash") {
        await client.hashes(true);
    } else if (mode === "hash_quota") {
        await client.hash_quota();
    } else if (mode === "bad_frame") {
        client.socket.write(Buffer.from([0x7f, 0xff, 0xff, 0xff]));
        await client.remote_close();
    } else {
        await client.interested();
        if (mode === "hold") {
            process.stdout.write("ready\n");
        } else {
            client.request(
                mode === "bad_request" ? 1 : 0,
                mode === "bad_request" ? 1 : 0,
                mode === "bad_request" ? 1 : 16_384
            );
        }
        await client.remote_close();
    }
    client.close();
}

try {
    await scenario();
    process.stdout.write(`passed:${mode}\n`);
} catch (error) {
    console.error(error);
    process.exitCode = 1;
} finally {
    for (const socket of sockets) {
        socket.destroy();
    }
}
