import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";

const piece_bytes = 32_768;
const block_bytes = 16_384;
const zero = Buffer.alloc(32);
const text = (value: string): Buffer => Buffer.from(value);
const sha256 = (value: Uint8Array): Buffer => createHash("sha256").update(value).digest();
const sha1 = (value: Uint8Array): Buffer => createHash("sha1").update(value).digest();
const string = (value: Uint8Array): Buffer => Buffer.concat([text(`${value.length}:`), value]);

function tree(input: Buffer[]): Buffer {
    assert(input.length > 0 && input.length <= 16);
    let width = 1;
    while (width < input.length) {
        width *= 2;
    }
    let values = [...input, ...new Array<Buffer>(width - input.length).fill(zero)];
    while (values.length > 1) {
        const next: Buffer[] = [];
        for (let index = 0; index < values.length; index += 2) {
            const left = values[index];
            const right = values[index + 1];
            assert(left && right);
            next.push(sha256(Buffer.concat([left, right])));
        }
        values = next;
    }
    const [root] = values;
    assert(root);
    return root;
}

function hashes(data: Buffer): { root: Buffer; layer: Buffer } {
    const leaves: Buffer[] = [];
    for (let offset = 0; offset < data.length; offset += block_bytes) {
        leaves.push(sha256(data.subarray(offset, offset + block_bytes)));
    }
    const pieces: Buffer[] = [];
    for (let index = 0; index < leaves.length; index += 2) {
        pieces.push(tree([leaves[index] ?? zero, leaves[index + 1] ?? zero]));
    }
    return { layer: Buffer.concat(pieces), root: tree(leaves) };
}

function file(data: Buffer, root: Buffer): Buffer {
    return Buffer.concat([text(`d0:d6:lengthi${data.length}e11:pieces root32:`), root, text("ee")]);
}

function v1_files(mode: string): Buffer {
    const a_length = mode === "bad_length" ? 32_768 : 32_769;
    const pad_length = mode === "bad_pad" ? 32_766 : 32_767;
    return text(
        `ld6:lengthi${a_length}e4:pathl1:aee` +
            `d4:attr1:p6:lengthi${pad_length}e4:pathl4:.pad5:32767ee` +
            "d6:lengthi40001e4:pathl6:nested1:ceed6:lengthi0e4:pathl6:nested5:emptyeee"
    );
}

export function fixture(mode: string): {
    info: Buffer;
    torrent: Buffer;
    hash_v1: Buffer;
    hash_v2: Buffer;
    pieces: Buffer[];
    layers: { root: Buffer; layer: Buffer }[];
} {
    const a = Buffer.from(Array.from({ length: 32_769 }, (_, index) => index % 251));
    const c = Buffer.from(Array.from({ length: 40_001 }, (_, index) => (index * 7 + 3) % 251));
    const ah = hashes(a);
    const ch = hashes(c);
    const pieces = [
        a.subarray(0, piece_bytes),
        a.subarray(piece_bytes),
        c.subarray(0, piece_bytes),
        c.subarray(piece_bytes),
    ];
    const v1_pieces = pieces.map((piece, index) =>
        sha1(index === 1 ? Buffer.concat([piece, Buffer.alloc(32_767)]) : piece)
    );
    if (mode.includes("wrong_sha1")) {
        const [first] = v1_pieces;
        assert(first);
        first[0] = (first.readUInt8(0) + 1) % 256;
    }
    const info = Buffer.concat([
        text("d9:file treed1:a"),
        file(a, ah.root),
        text("6:nestedd1:c"),
        file(c, ch.root),
        text("5:emptyd0:d6:lengthi0eeeee5:files"),
        v1_files(mode),
        text("12:meta versioni2e4:name6:hybrid12:piece lengthi32768e6:pieces80:"),
        Buffer.concat(v1_pieces),
        text(mode === "btih_private" ? "7:privatei1ee" : "e"),
    ]);
    const layers = [ah, ch].sort((left, right) => Buffer.compare(left.root, right.root));
    const torrent = Buffer.concat([
        text("d4:info"),
        info,
        text("12:piece layersd"),
        ...layers.flatMap((layer) => [string(layer.root), string(layer.layer)]),
        text("ee"),
    ]);
    mkdirSync("expected/nested", { recursive: true });
    writeFileSync("expected/a", a);
    writeFileSync("expected/nested/c", c);
    writeFileSync("expected/nested/empty", Buffer.alloc(0));
    writeFileSync("expected.info", info);
    writeFileSync("hybrid.torrent", torrent);
    writeFileSync("v2.torrent", torrent);
    writeFileSync("v2.hash", sha256(info).toString("hex"));
    writeFileSync("v1.hash", sha1(info).toString("hex"));
    writeFileSync("v2.roots", `${ah.root.toString("hex")},${ch.root.toString("hex")}`);
    return { hash_v1: sha1(info), hash_v2: sha256(info), info, layers, pieces, torrent };
}
