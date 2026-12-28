import assert from "node:assert/strict";
import { createHash } from "node:crypto";

export const block_bytes = 16_384;
export const leaves_max = 4096;
export const request_queue_max = 512;
export type Tree = Readonly<{
    nodes: Buffer;
    width: number;
    depth: number;
    length: number;
    offset: number;
    root: Buffer;
}>;
export function fill(bytes: Uint8Array, offset: number): void {
    assert(bytes.byteLength <= block_bytes && Number.isSafeInteger(offset) && offset >= 0);
    for (let index = 0; index < bytes.byteLength; index += 1) {
        bytes[index] = (offset + index) % 251;
    }
}
export const digest = (bytes: Uint8Array): Buffer => createHash("sha256").update(bytes).digest();
export function tree(length: number, offset: number): Tree {
    const leaves = Math.ceil(length / block_bytes);
    assert(leaves > 0 && leaves <= leaves_max);
    const depth = Math.ceil(Math.log2(leaves));
    const width = 2 ** depth;
    const nodes = Buffer.alloc(width * 64);
    const chunk = Buffer.alloc(block_bytes);
    for (let index = 0; index < leaves; index += 1) {
        const begin = index * block_bytes;
        const bytes = chunk.subarray(0, Math.min(block_bytes, length - begin));
        fill(bytes, offset + begin);
        digest(bytes).copy(nodes, (width + index) * 32);
    }
    for (let index = width - 1; index > 0; index -= 1) {
        digest(nodes.subarray(index * 64, index * 64 + 64)).copy(nodes, index * 32);
    }
    return { depth, length, nodes, offset, root: Buffer.from(nodes.subarray(32, 64)), width };
}
function sha1(length: number, offset: number, padding: number): Buffer {
    const hash = createHash("sha1");
    const chunk = Buffer.alloc(block_bytes);
    for (let begin = 0; begin < length; begin += block_bytes) {
        const bytes = chunk.subarray(0, Math.min(block_bytes, length - begin));
        fill(bytes, offset + begin);
        hash.update(bytes);
    }
    chunk.fill(0);
    for (let begin = 0; begin < padding; begin += block_bytes) {
        hash.update(chunk.subarray(0, Math.min(block_bytes, padding - begin)));
    }
    return hash.digest();
}
function entry(value: Tree): Buffer {
    return Buffer.concat([
        Buffer.from(`d0:d6:lengthi${value.length}e11:pieces root32:`),
        value.root,
        Buffer.from("ee"),
    ]);
}
export function fixture(size_mib: number, hybrid: boolean, bad_sha1 = false) {
    assert([4, 16, 64].includes(size_mib));
    const piece_bytes = size_mib * 1024 * 1024;
    const a_length = piece_bytes - 49_152;
    const a = tree(a_length, 0);
    const c = tree(32_769, a_length);
    assert(Math.ceil(a.length / block_bytes) + Math.ceil(c.length / block_bytes) <= leaves_max);
    assert(a.nodes.length + c.nodes.length <= 8200 * 32);
    const hashes = Buffer.concat([sha1(a_length, 0, 49_152), sha1(c.length, c.offset, 0)]);
    if (bad_sha1) {
        hashes[0] = (hashes.readUInt8(0) + 1) % 256;
    }
    const files =
        `5:filesld6:lengthi${a_length}e4:pathl1:aee` +
        "d4:attr1:p6:lengthi49152e4:pathl4:.pad5:49152ee" +
        "d6:lengthi32769e4:pathl6:nested1:ceed6:lengthi0e4:pathl6:nested5:emptyeee";
    const info = Buffer.concat([
        Buffer.from("d9:file treed1:a"),
        entry(a),
        Buffer.from("6:nestedd1:c"),
        entry(c),
        Buffer.from("5:emptyd0:d6:lengthi0eeeee"),
        Buffer.from(hybrid ? files : ""),
        Buffer.from(`12:meta versioni2e4:name5:large12:piece lengthi${piece_bytes}e`),
        ...(hybrid ? [Buffer.from("6:pieces40:"), hashes] : []),
        Buffer.from("e"),
    ]);
    return {
        hash: digest(info),
        hash_v1: hybrid ? createHash("sha1").update(info).digest() : null,
        info,
        piece_bytes,
        torrent: Buffer.concat([Buffer.from("d4:info"), info, Buffer.from("12:piece layersdee")]),
        total_bytes: a.length + c.length,
        trees: [a, c] as const,
    };
}
export type Fixture = ReturnType<typeof fixture>;
export function proof(value: Tree, request: Buffer): Buffer | null {
    if (request.length !== 49 || !request.subarray(1, 33).equals(value.root)) {
        return null;
    }
    const base = request.readUInt32BE(33);
    const index = request.readUInt32BE(37);
    const length = request.readUInt32BE(41);
    const layers = request.readUInt32BE(45);
    const level = Math.log2(length);
    const width = value.width / 2 ** base;
    if (
        base > value.depth ||
        length < 2 ||
        length > 512 ||
        !Number.isInteger(level) ||
        index % length !== 0 ||
        index + length > width ||
        layers < level - 1 ||
        layers >= value.depth - base
    ) {
        return null;
    }
    const hashes = [value.nodes.subarray((width + index) * 32, (width + index + length) * 32)];
    for (let layer = level; layer <= layers; layer += 1) {
        const position = Math.floor(index / 2 ** layer);
        const sibling = position % 2 === 0 ? position + 1 : position - 1;
        const node = width / 2 ** layer + sibling;
        hashes.push(value.nodes.subarray(node * 32, (node + 1) * 32));
    }
    return Buffer.concat([Buffer.from([22]), request.subarray(1), ...hashes]);
}
