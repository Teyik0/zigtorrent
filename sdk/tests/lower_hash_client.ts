import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createConnection, type Socket } from "node:net";
import { join } from "node:path";

const piece_pattern = /12:piece lengthi(?<bytes>\d+)e/u;
const [, , address = "", directory = "", mode = "proofs"] = process.argv;
assert(address && directory);
const info = await readFile(join(directory, "expected.info"));
const info_hash = createHash("sha256").update(info).digest();
const roots = (await readFile(join(directory, "v2.roots"), "utf8"))
    .split(",")
    .map((value) => Buffer.from(value, "hex"));
const piece_bytes = Number(info.toString().match(piece_pattern)?.groups?.bytes);
assert(piece_bytes >= 16_384 && piece_bytes <= 1_048_576);
const digest = (bytes: Buffer): Buffer => createHash("sha256").update(bytes).digest();
type Tree = { root: Buffer; levels: Buffer[][] };
type Request = { root: Buffer; base: number; index: number; length: number; proof: number };

async function bounded<T>(operation: Promise<T>): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
        return await Promise.race([
            operation,
            new Promise<never>((_resolve, reject) => {
                timer = setTimeout(() => reject(new Error("LowerHashClientDeadline")), 6000);
            }),
        ]);
    } finally {
        clearTimeout(timer);
    }
}

function tree(bytes: Buffer, root: Buffer): Tree {
    assert(bytes.length > 0 && bytes.length <= 8_388_609);
    const leaves: Buffer[] = [];
    for (let offset = 0; offset < bytes.length; offset += 16_384) {
        leaves.push(digest(bytes.subarray(offset, offset + 16_384)));
    }
    let width = 1;
    while (width < leaves.length) {
        width *= 2;
    }
    while (leaves.length < width) {
        leaves.push(Buffer.alloc(32));
    }
    const levels: Buffer[][] = [leaves];
    while (levels.at(-1)?.length !== 1) {
        const prior = levels.at(-1);
        assert(prior && levels.length <= 10);
        const next: Buffer[] = [];
        for (let index = 0; index < prior.length; index += 2) {
            const left: Buffer | undefined = prior[index];
            const right: Buffer | undefined = prior[index + 1];
            assert(left && right);
            next.push(digest(Buffer.concat([left, right])));
        }
        levels.push(next);
    }
    assert.deepEqual(levels.at(-1)?.[0], root);
    return { levels, root };
}

function request(tree: Tree, base: number, index: number, length: number): Request {
    return { base, index, length, proof: tree.levels.length - base - 2, root: tree.root };
}

function encode(value: Request): Buffer {
    const bytes = Buffer.alloc(53);
    bytes.writeUInt32BE(49);
    bytes[4] = 21;
    value.root.copy(bytes, 5);
    bytes.writeUInt32BE(value.base, 37);
    bytes.writeUInt32BE(value.index, 41);
    bytes.writeUInt32BE(value.length, 45);
    bytes.writeUInt32BE(value.proof, 49);
    return bytes;
}

function expected(tree: Tree, value: Request): Buffer[] {
    const level = tree.levels[value.base];
    assert(level);
    const hashes = level.slice(value.index, value.index + value.length);
    assert.equal(hashes.length, value.length);
    for (let layer = Math.log2(value.length); layer <= value.proof; layer++) {
        const index = Math.floor(value.index / 2 ** layer);
        const sibling = index % 2 === 0 ? index + 1 : index - 1;
        const hash = tree.levels[value.base + layer]?.[sibling];
        assert(hash);
        hashes.push(hash);
    }
    return hashes;
}

function reconstruct(hashes: Buffer[], value: Request): void {
    let values = hashes.slice(0, value.length);
    while (values.length > 1) {
        const next: Buffer[] = [];
        for (let index = 0; index < values.length; index += 2) {
            const left = values[index];
            const right = values[index + 1];
            assert(left && right);
            next.push(digest(Buffer.concat([left, right])));
        }
        values = next;
    }
    let [current] = values;
    assert(current);
    let position = value.index / value.length;
    for (const sibling of hashes.slice(value.length)) {
        current = digest(
            Buffer.concat(position % 2 === 0 ? [current, sibling] : [sibling, current])
        );
        position = Math.floor(position / 2);
    }
    assert.deepEqual(current, value.root);
}

class Client {
    readonly socket: Socket;
    readonly iterator: AsyncIterator<string | Buffer>;
    pending: Buffer = Buffer.alloc(0);
    frames = 0;
    chunks = 0;
    unchoked = false;

    constructor(socket: Socket) {
        this.socket = socket;
        this.iterator = socket[Symbol.asyncIterator]();
    }

    async read(length: number): Promise<Buffer> {
        assert(length > 0 && length <= 18_037);
        while (this.pending.length < length) {
            const next = await bounded(this.iterator.next());
            assert(!next.done, "UnexpectedEndOfHashStream");
            assert(++this.chunks <= 512);
            const bytes = typeof next.value === "string" ? Buffer.from(next.value) : next.value;
            assert(this.pending.length + bytes.length <= 65_536);
            this.pending = Buffer.concat([this.pending, bytes]);
        }
        const result = this.pending.subarray(0, length);
        this.pending = this.pending.subarray(length);
        return result;
    }

    async message(): Promise<Buffer> {
        assert(++this.frames <= 128);
        const length = (await this.read(4)).readUInt32BE(0);
        assert(length > 0 && length <= 18_033);
        return this.read(length);
    }

    async hello(): Promise<void> {
        this.socket.write(
            Buffer.concat([
                Buffer.from("\x13BitTorrent protocol"),
                Buffer.alloc(8),
                info_hash.subarray(0, 20),
                Buffer.alloc(20, 0x5c),
            ])
        );
        const hello = await this.read(68);
        assert.equal(hello.subarray(0, 20).toString(), "\x13BitTorrent protocol");
        assert.deepEqual(hello.subarray(28, 48), info_hash.subarray(0, 20));
        const a = (await readFile(join(directory, "expected", "a"))).length;
        const c = (await readFile(join(directory, "expected", "nested", "c"))).length;
        const count = Math.ceil(a / piece_bytes) + Math.ceil(c / piece_bytes);
        const bits = Buffer.alloc(Math.ceil(count / 8));
        for (let index = 0; index < count; index++) {
            const byte = Math.floor(index / 8);
            bits[byte] = bits.readUInt8(byte) + 2 ** (7 - (index % 8));
        }
        assert.deepEqual(await this.message(), Buffer.concat([Buffer.from([5]), bits]));
    }

    async proof(tree: Tree, value: Request): Promise<void> {
        const bytes = encode(value);
        this.socket.write(bytes);
        const response = await this.message();
        const hashes = expected(tree, value);
        assert.deepEqual(
            response,
            Buffer.concat([Buffer.from([22]), bytes.subarray(5), ...hashes])
        );
        const received: Buffer[] = [];
        for (let offset = 49; offset < response.length; offset += 32) {
            received.push(response.subarray(offset, offset + 32));
        }
        reconstruct(received, value);
    }

    async interested(): Promise<void> {
        if (this.unchoked) {
            return;
        }
        this.socket.write(Buffer.from([0, 0, 0, 1, 2]));
        assert.deepEqual(await this.message(), Buffer.from([1]));
        this.unchoked = true;
    }

    async chunk(expected: Buffer): Promise<void> {
        await this.interested();
        const bytes = Buffer.alloc(17);
        bytes.writeUInt32BE(13);
        bytes[4] = 6;
        bytes.writeUInt32BE(16_384, 13);
        this.socket.write(bytes);
        const response = await this.message();
        assert.deepEqual(response.subarray(0, 9), Buffer.from([7, 0, 0, 0, 0, 0, 0, 0, 0]));
        assert.deepEqual(response.subarray(9), expected);
    }

    async eof(): Promise<void> {
        assert.equal(this.pending.length, 0);
        assert((await bounded(this.iterator.next())).done, "UnexpectedPartialHashProof");
    }
}

async function proofs(client: Client): Promise<void> {
    const missing: Request = {
        base: 0,
        index: 0,
        length: 2,
        proof: 1,
        root: Buffer.alloc(32, 0xee),
    };
    const bytes = encode(missing);
    client.socket.write(bytes);
    assert.deepEqual(await client.message(), Buffer.concat([Buffer.from([23]), bytes.subarray(5)]));
    for (const [index, name] of ["a", "nested/c"].entries()) {
        const root = roots[index];
        assert(root);
        const value = tree(await readFile(join(directory, "expected", name)), root);
        for (let base = 0; base < value.levels.length - 1; base++) {
            const width = value.levels[base]?.length;
            assert(width);
            const length = Math.min(512, width);
            await client.proof(value, request(value, base, 0, length));
            if (width > length) {
                await client.proof(value, request(value, base, width - length, length));
            }
            if (width >= 4) {
                await client.proof(value, request(value, base, 2, 2));
            }
        }
    }
}

async function scenario(client: Client): Promise<void> {
    if (mode !== "hold") {
        await client.interested();
    }
    if (mode === "proofs") {
        return proofs(client);
    }

    if (mode === "after_piece") {
        const [root] = roots;
        assert(root);
        const source = await readFile(join(directory, "expected", "a"));
        const value = tree(source, root);
        const query = request(value, 0, 0, 2);
        await client.chunk(source.subarray(0, 16_384));
        await client.proof(value, query);
        return;
    }
    if (mode === "hold") {
        process.stdout.write("ready\n");
        return client.eof();
    }
    const [root] = roots;
    assert(root);
    const value: Request = {
        base: 0,
        index: 0,
        length: mode === "invalid" ? 1 : 2,
        proof: 1,
        root,
    };
    if (mode === "quota") {
        const data = tree(await readFile(join(directory, "expected", "a")), root);
        const query = request(data, 0, 0, 2);
        for (let index = 0; index < 64; index++) {
            await client.proof(data, query);
        }
        client.socket.write(encode(query));
    } else {
        client.socket.write(encode(value));
    }
    await client.eof();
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
    await client.hello();
    await scenario(client);
    process.stdout.write(`passed:lower_hash_${mode}\n`);
} catch (error) {
    console.error(error);
    process.exitCode = 1;
} finally {
    socket.destroy();
}
