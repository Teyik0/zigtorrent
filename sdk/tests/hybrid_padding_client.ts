import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, stat } from "node:fs/promises";
import { createConnection } from "node:net";
import { join } from "node:path";

const [, , address = "", directory = ""] = process.argv;
assert(address && directory);
const info = await readFile(join(directory, "expected.info"));
const source = await readFile(join(directory, "expected", "a"));
assert.equal(source.length, 32_769);
const hash = createHash("sha256").update(info).digest().subarray(0, 20);
const separator = address.lastIndexOf(":");
const socket = createConnection({
    host: address.slice(0, separator),
    port: Number(address.slice(separator + 1)),
});
const iterator = socket[Symbol.asyncIterator]();
let pending: Buffer = Buffer.alloc(0);
let chunks = 0;
socket.on("error", () => undefined);
socket.setNoDelay(true);

async function bounded<T>(operation: Promise<T>): Promise<T> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
        return await Promise.race([
            operation,
            new Promise<never>((_resolve, reject) => {
                timer = setTimeout(() => reject(new Error("HybridPaddingDeadline")), 4000);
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

async function read(length: number): Promise<Buffer> {
    assert(length > 0 && length <= 16_393);
    while (pending.length < length) {
        const next = await bounded(iterator.next());
        assert(!next.done);
        assert(++chunks <= 16);
        const bytes = typeof next.value === "string" ? Buffer.from(next.value) : next.value;
        assert(pending.length + bytes.length <= 65_536);
        pending = Buffer.concat([pending, bytes]);
    }
    const result = pending.subarray(0, length);
    pending = pending.subarray(length);
    return result;
}

async function message(): Promise<Buffer> {
    const length = (await read(4)).readUInt32BE(0);
    assert(length > 0 && length <= 16_393);
    return read(length);
}

async function hello(): Promise<void> {
    await bounded(
        new Promise<void>((resolve, reject) => {
            socket.once("connect", resolve);
            socket.once("error", reject);
        })
    );
    socket.write(
        Buffer.concat([
            Buffer.from("\x13BitTorrent protocol"),
            Buffer.alloc(8),
            hash,
            Buffer.alloc(20, 0x5a),
        ])
    );
    const response = await read(68);
    assert.equal(response.subarray(0, 20).toString(), "\x13BitTorrent protocol");
    assert.deepEqual(response.subarray(28, 48), hash);
    assert.deepEqual(await message(), Buffer.from([5, 0xf0]));
    socket.write(frame(Buffer.from([2])));
    assert.deepEqual(await message(), Buffer.from([1]));
}

async function block(begin: number): Promise<Buffer> {
    const request = Buffer.alloc(13);
    request[0] = 6;
    request.writeUInt32BE(1, 1);
    request.writeUInt32BE(begin, 5);
    request.writeUInt32BE(16_384, 9);
    socket.write(frame(request));
    const response = await message();
    assert.equal(response[0], 7);
    assert.deepEqual(response.subarray(1, 9), request.subarray(1, 9));
    assert.equal(response.length, 16_393);
    return response.subarray(9);
}

try {
    await hello();
    await assert.rejects(stat(join(directory, "expected", ".pad")), { code: "ENOENT" });
    const first = await block(0);
    const second = await block(16_384);
    assert.deepEqual(await readFile(join(directory, "expected", "a")), source);
    assert.equal(first[0], source[32_768]);
    assert(first.subarray(1).every((byte) => byte === 0));
    assert(second.every((byte) => byte === 0));
    const marker = Buffer.from("6:pieces80:");
    const offset = info.indexOf(marker);
    assert(offset >= 0);
    const expected = info.subarray(offset + marker.length + 20, offset + marker.length + 40);
    assert.deepEqual(createHash("sha1").update(first).update(second).digest(), expected);
    assert.equal(pending.length, 0);
    process.stdout.write("passed:hybrid_padding\n");
} catch (error) {
    console.error(error);
    process.exitCode = 1;
} finally {
    socket.destroy();
}
