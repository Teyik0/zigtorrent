import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";

export const digest = (value: Uint8Array): Buffer => createHash("sha256").update(value).digest();
const text = (value: string): Buffer => Buffer.from(value);
const string = (value: Buffer): Buffer => Buffer.concat([text(`${value.length}:`), value]);

function tree(input: Buffer[]): Buffer {
    assert(input.length > 0 && input.length <= 8);
    let width = 1;
    while (width < input.length) {
        width *= 2;
    }
    let values = [
        ...input,
        ...Array.from({ length: width - input.length }, () => Buffer.alloc(32)),
    ];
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
    const [root] = values;
    assert(root);
    return root;
}

function hashes(bytes: Buffer): { root: Buffer; layer: Buffer; leaves: Buffer[] } {
    const leaves: Buffer[] = [];
    for (let offset = 0; offset < bytes.length; offset += 16_384) {
        leaves.push(digest(bytes.subarray(offset, offset + 16_384)));
    }
    const layer: Buffer[] = [];
    for (let index = 0; index < leaves.length; index += 2) {
        layer.push(
            tree([leaves[index] ?? Buffer.alloc(32), leaves[index + 1] ?? Buffer.alloc(32)])
        );
    }
    return { layer: Buffer.concat(layer), leaves, root: tree(leaves) };
}

function file(bytes: Buffer, root: Buffer): Buffer {
    return Buffer.concat([
        text(`d0:d6:lengthi${bytes.length}e11:pieces root32:`),
        root,
        text("ee"),
    ]);
}

type UploadFixture = {
    pieces: Buffer[];
    root: Buffer;
    proof: Buffer;
    a: Buffer;
    total: number;
};

export function fixture(hybrid: boolean, bad_sha1: boolean): UploadFixture {
    const a = Buffer.from(Array.from({ length: 65_537 }, (_, index) => (index * 3 + 11) % 251));
    const c = Buffer.from(Array.from({ length: 40_001 }, (_, index) => (index * 7 + 3) % 251));
    const ah = hashes(a);
    const ch = hashes(c);
    const pieces = [
        a.subarray(0, 32_768),
        a.subarray(32_768, 65_536),
        a.subarray(65_536),
        c.subarray(0, 32_768),
        c.subarray(32_768),
    ];
    const v1 = pieces.map((bytes, index) =>
        createHash("sha1")
            .update(index === 2 ? Buffer.concat([bytes, Buffer.alloc(32_767)]) : bytes)
            .digest()
    );
    if (bad_sha1) {
        assert(v1[0]);
        v1[0][0] = (v1[0].readUInt8(0) + 1) % 256;
    }
    const files =
        "5:filesld6:lengthi65537e4:pathl1:aee" +
        "d4:attr1:p6:lengthi32767e4:pathl4:.pad5:32767ee" +
        "d6:lengthi40001e4:pathl6:nested1:ceed6:lengthi0e4:pathl6:nested5:emptyeee";
    const info = Buffer.concat([
        text("d9:file treed1:a"),
        file(a, ah.root),
        text("6:nestedd1:c"),
        file(c, ch.root),
        text("5:emptyd0:d6:lengthi0eeeee"),
        text(hybrid ? files : ""),
        text("12:meta versioni2e4:name6:upload12:piece lengthi32768e"),
        ...(hybrid ? [text("6:pieces100:"), Buffer.concat(v1)] : []),
        text("e"),
    ]);
    const layers = [ah, ch].sort((left, right) => Buffer.compare(left.root, right.root));
    writeFileSync(
        "v2.torrent",
        Buffer.concat([
            text("d4:info"),
            info,
            text("12:piece layersd"),
            ...layers.flatMap((value) => [string(value.root), string(value.layer)]),
            text("ee"),
        ])
    );
    writeFileSync("expected.info", info);
    writeFileSync("v2.hash", digest(info).toString("hex"));
    mkdirSync("expected/nested", { recursive: true });
    writeFileSync("expected/a", a);
    writeFileSync("expected/nested/c", c);
    writeFileSync("expected/nested/empty", Buffer.alloc(0));
    const padded = [...ah.leaves, Buffer.alloc(32), Buffer.alloc(32), Buffer.alloc(32)];
    const proof = Buffer.concat([
        ah.leaves[0] ?? Buffer.alloc(0),
        ah.leaves[1] ?? Buffer.alloc(0),
        tree(padded.slice(2, 4)),
        tree(padded.slice(4, 8)),
    ]);
    return { a, pieces, proof, root: ah.root, total: a.length + c.length };
}
