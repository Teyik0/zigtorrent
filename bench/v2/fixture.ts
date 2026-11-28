import { createHash } from "node:crypto";
import { openSync, readSync, writeSync, closeSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const chunk_len = 16384;

export type Variant = "v2" | "hybrid";
export type FileEntry = { path: string; length: number; offset: number };

export type Fixture = {
    layout: FileEntry[],
    total_bytes: number,
    expected_sha256: string,
    info_hash_sha256: string,
    variant: Variant,
};

const zero_leaf = Buffer.alloc(32);

function write_all(descriptor: number, buffer: Uint8Array) {
    let written = 0;
    while (written < buffer.length) {
        const count = writeSync(descriptor, buffer.subarray(written));
        if (count === 0) throw new Error("File write made no progress");
        written += count;
    }
}

function read_all(descriptor: number, buffer: Buffer, position: number) {
    let got = 0;
    while (got < buffer.length) {
        const count = readSync(descriptor, buffer, got, buffer.length - got, position + got);
        if (count <= 0) throw new Error("Truncated fixture read");
        got += count;
    }
}

function bencode_bytes(bytes: Buffer) {
    return Buffer.concat([Buffer.from(`${bytes.length}:`), bytes]);
}

function bencode_int(value: number) {
    return Buffer.from(`i${value}e`);
}

type DictItem = { key: Buffer; value: Buffer };

function sorted_dict(items: DictItem[]) {
    const ordered = items.slice().sort((a, b) => Buffer.compare(a.key, b.key));
    const body = Buffer.concat(ordered.map(item =>
        Buffer.concat([bencode_bytes(item.key), item.value])));
    return Buffer.concat([Buffer.from("d"), body, Buffer.from("e")]);
}

function hash_pair(left: Buffer, right: Buffer) {
    return createHash("sha256").update(Buffer.concat([left, right])).digest();
}

function reduce_row(row: Buffer[]) {
    const level = row.slice();
    while (level.length > 1) {
        if (level.length % 2 === 1) level.push(zero_leaf);
        const next = [];
        for (let index = 0; index < level.length; index += 2) {
            next.push(hash_pair(level[index]!, level[index + 1]!));
        }
        level.length = 0;
        level.push(...next);
    }
    return level[0]!;
}

function subtree_root(leaves: Buffer[], capacity: number) {
    const padded = leaves.slice();
    while (padded.length < capacity) padded.push(zero_leaf);
    return reduce_row(padded);
}

export function build_fixture(
    options: { workspace: string; bytes_len: number; piece_len: number; variant: Variant },
): Fixture {
    const { workspace, bytes_len, piece_len, variant } = options;
    const piece_leaves = piece_len / chunk_len;
    if (bytes_len <= 0 || bytes_len % piece_len !== 0 || piece_len < chunk_len ||
        piece_len % chunk_len !== 0 || !Number.isInteger(Math.log2(piece_leaves))) {
        throw new Error("Fixture sizes must align to pieces and chunks");
    }
    const source_path = join(workspace, "source");
    const piece = Buffer.alloc(piece_len);
    const v1_hashes = [];
    const full_hash = createHash("sha256");
    const writer = openSync(source_path, "wx");
    try {
        for (let offset = 0; offset < bytes_len; offset += piece_len) {
            for (let index = 0; index < piece.length; index++) {
                piece[index] = (offset + index) % 251;
            }
            if (variant === "hybrid") {
                v1_hashes.push(createHash("sha1").update(piece).digest());
            }
            full_hash.update(piece);
            write_all(writer, piece);
        }
    } finally {
        closeSync(writer);
    }
    const reader = openSync(source_path, "r");
    const leaf_buffer = Buffer.alloc(chunk_len);
    const leaves = [];
    try {
        for (let offset = 0; offset < bytes_len; offset += chunk_len) {
            read_all(reader, leaf_buffer, offset);
            leaves.push(createHash("sha256").update(leaf_buffer).digest());
        }
    } finally {
        closeSync(reader);
    }
    const piece_count = bytes_len / piece_len;
    const layer = [];
    for (let index = 0; index < piece_count; index++) {
        layer.push(subtree_root(
            leaves.slice(index * piece_leaves, (index + 1) * piece_leaves), piece_leaves));
    }
    const file_root = reduce_row(layer);
    const attributes = sorted_dict([
        { key: Buffer.from("length"), value: bencode_int(bytes_len) },
        { key: Buffer.from("pieces root"), value: bencode_bytes(file_root) },
    ]);
    const payload_entry = sorted_dict([{ key: Buffer.alloc(0), value: attributes }]);
    const file_tree_value = sorted_dict([{
        key: Buffer.from("payload"),
        value: payload_entry,
    }]);
    const info_items: DictItem[] = [
        { key: Buffer.from("file tree"), value: file_tree_value },
        { key: Buffer.from("meta version"), value: bencode_int(2) },
        { key: Buffer.from("name"), value: bencode_bytes(Buffer.from("payload")) },
        { key: Buffer.from("piece length"), value: bencode_int(piece_len) },
    ];
    if (variant === "hybrid") {
        info_items.splice(1, 0, { key: Buffer.from("length"), value: bencode_int(bytes_len) });
        info_items.splice(5, 0, {
            key: Buffer.from("pieces"),
            value: bencode_bytes(Buffer.concat(v1_hashes)),
        });
    }
    const info = sorted_dict(info_items);
    const layer_hash = bencode_bytes(Buffer.concat(layer));
    const layer_entry = sorted_dict([{ key: file_root, value: layer_hash }]);
    const torrent = sorted_dict([
        { key: Buffer.from("info"), value: info },
        { key: Buffer.from("piece layers"), value: layer_entry },
    ]);
    writeFileSync(join(workspace, "fixture.torrent"), torrent);
    return {
        layout: [{ path: "payload", length: bytes_len, offset: 0 }],
        total_bytes: bytes_len,
        expected_sha256: full_hash.digest("hex"),
        info_hash_sha256: createHash("sha256").update(info).digest("hex"),
        variant,
    };
}
