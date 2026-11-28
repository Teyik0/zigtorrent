import { expect, test } from "bun:test";
import { decode_engine_metadata } from "../src/stream_codec.ts";

function packet(empty = false): Uint8Array {
    const bytes = new Uint8Array(24 + 33 + 128);
    const view = new DataView(bytes.buffer);
    bytes.set(new TextEncoder().encode("ZTM2"));
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, 3, true);
    view.setUint32(16, 33, true);
    view.setUint32(20, 128, true);
    bytes[24] = 0x61;
    bytes.fill(0xab, 25, 57);
    const records = bytes.subarray(57);
    records.set(new TextEncoder().encode("ZT02"));
    const record = new DataView(records.buffer, records.byteOffset, records.byteLength);
    record.setUint32(4, 1, true);
    record.setUint32(8, empty ? 0 : 1, true);
    record.setUint32(16, 1, true);
    record.setUint32(20, 1, true);
    record.setBigUint64(24, empty ? 0n : 3n, true);
    record.setBigUint64(32, 16_384n, true);
    records.fill(0xcd, 40, 72);
    record.setBigUint64(80, empty ? 0n : 3n, true);
    record.setUint32(100, 1, true);
    record.setUint32(108, empty ? 0 : 1, true);
    record.setUint32(112, empty ? 0 : 1, true);
    record.setUint32(116, empty ? 0 : 33, true);
    record.setUint32(124, 1, true);
    return bytes;
}

test("v2 metadata admits native large geometry and rejects geometry above sixty four MiB", () => {
    for (const length of [2_097_152n, 4_194_304n, 16_777_216n, 67_108_864n]) {
        const bytes = packet();
        new DataView(bytes.buffer).setBigUint64(57 + 32, length, true);
        expect(decode_engine_metadata(bytes).metadata.piece_length_bytes).toBe(length);
    }
    for (const length of [67_108_865n, 134_217_728n]) {
        const bytes = packet();
        new DataView(bytes.buffer).setBigUint64(57 + 32, length, true);
        expect(() => decode_engine_metadata(bytes)).toThrow("InvalidEngineMetadata");
    }
});

test("v2 metadata owns full SHA256 roots paths and explicit format after buffer reuse", () => {
    const bytes = packet();
    const result = decode_engine_metadata(bytes);
    bytes.fill(0);
    expect(result.session_id).toBe(17);
    expect(result.handle).toBe(2);
    const { metadata } = result;
    expect(metadata.meta_version).toBe(2);
    if (metadata.meta_version !== 2) {
        throw new Error("ExpectedV2Metadata");
    }
    expect(metadata.info_hash_algorithm).toBe("sha256");
    expect(metadata.info_hash).toBe("cd".repeat(32));
    expect(metadata.private_torrent).toBe(true);
    expect(metadata.multi_file).toBe(true);
    expect(metadata.name).toBe("a");
    expect(metadata.piece_length_bytes).toBe(16_384n);
    expect(metadata.length_bytes).toBe(3n);
    expect(metadata.files).toEqual([
        {
            length_bytes: 3n,
            offset_bytes: 0n,
            path: ["a"],
            piece_count: 1,
            piece_start: 0,
            pieces_root: "ab".repeat(32),
        },
    ]);
    for (const value of [
        result,
        metadata,
        metadata.files,
        metadata.files[0],
        metadata.files[0]?.path,
    ]) {
        expect(Object.isFrozen(value)).toBe(true);
    }
    const empty = decode_engine_metadata(packet(true)).metadata;
    expect(empty.meta_version).toBe(2);
    if (empty.meta_version === 2) {
        expect(empty.files[0]?.pieces_root).toBeNull();
        expect(empty.piece_count).toBe(0);
    }
});

test("v2 metadata rejects every truncation malformed header span count and offset", () => {
    const bytes = packet();
    for (let end = 0; end < bytes.byteLength; end += 1) {
        expect(() => decode_engine_metadata(bytes.subarray(0, end))).toThrow();
    }
    for (const [offset, value] of [
        [12, 0],
        [12, 2],
        [12, 5],
        [16, 1_048_577],
        [20, 35_409],
        [57, 0],
        [61, 0],
        [61, 65],
        [65, 65_537],
        [77, 4097],
        [145, 1],
        [153, 2],
        [157, 0],
        [161, 1],
        [165, 2],
        [169, 2],
        [173, 34],
        [177, 2],
        [181, 34],
    ] as const) {
        const changed = packet();
        new DataView(changed.buffer).setUint32(offset, value, true);
        expect(() => decode_engine_metadata(changed)).toThrow();
    }
    for (const length of [0n, 16_383n, 16_385n, 1_048_577n]) {
        const changed = packet();
        new DataView(changed.buffer).setBigUint64(57 + 32, length, true);
        expect(() => decode_engine_metadata(changed)).toThrow();
    }
    const huge = packet();
    const view = new DataView(huge.buffer);
    view.setBigUint64(57 + 24, 9_007_199_254_740_993n, true);
    view.setBigUint64(57 + 80, 9_007_199_254_740_993n, true);
    expect(() => decode_engine_metadata(huge)).toThrow("InvalidEngineMetadata");
});

test("v2 metadata rejects shared detached and unsafe path bytes", () => {
    for (const byte of [0, 0x2e, 0x2f, 0x3a, 0x5c, 0xff]) {
        const changed = packet();
        changed[24] = byte;
        expect(() => decode_engine_metadata(changed)).toThrow();
    }
    const shared = new Uint8Array(new SharedArrayBuffer(packet().byteLength));
    shared.set(packet());
    expect(() => decode_engine_metadata(shared)).toThrow();
    const detached = packet();
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    expect(() => decode_engine_metadata(detached)).toThrow("DetachedArrayBuffer");
});

function paths_packet(count: number, component_bytes: number): Uint8Array {
    const records_length = 80 + 40 + count * 8;
    const bytes = new Uint8Array(24 + 4096 + records_length);
    bytes.set(packet().subarray(0, 24));
    bytes.fill(0x61, 24, 24 + 4096);
    const view = new DataView(bytes.buffer);
    view.setUint32(16, 4096, true);
    view.setUint32(20, records_length, true);
    bytes.set(packet().subarray(57, 57 + 120), 24 + 4096);
    view.setUint32(24 + 4096 + 20, count, true);
    for (let index = 0; index < count; index += 1) {
        view.setUint32(24 + 4096 + 120 + index * 8 + 4, component_bytes, true);
    }
    return bytes;
}

test("v2 metadata bounds expanded paths globally and per file", () => {
    expect(decode_engine_metadata(paths_packet(1, 4095)).metadata.files[0]?.path[0]?.length).toBe(
        4095
    );
    expect(() => decode_engine_metadata(paths_packet(1, 4096))).toThrow("InvalidEngineMetadata");
    expect(() => decode_engine_metadata(paths_packet(4096, 4095))).toThrow("InvalidEngineMetadata");
});

function hybrid_packet(length = 3n): Uint8Array {
    const pure = packet();
    const bytes = new Uint8Array(pure.length + 28);
    bytes.set(pure.subarray(0, 137));
    bytes.set(pure.subarray(137), 165);
    const view = new DataView(bytes.buffer);
    view.setUint32(20, 156, true);
    bytes[60] = 0x33;
    bytes.fill(0xef, 137, 157);
    view.setBigUint64(157, length, true);
    return bytes;
}

test("hybrid metadata owns both identities while retaining the payload-only file catalogue", () => {
    const bytes = hybrid_packet();
    const { metadata } = decode_engine_metadata(bytes);
    bytes.fill(0);
    expect(metadata.meta_version).toBe(2);
    if (metadata.meta_version !== 2 || !metadata.hybrid) {
        throw new Error("ExpectedHybridMetadata");
    }
    expect(metadata.hybrid).toBe(true);
    expect(metadata.info_hash).toBe("cd".repeat(32));
    expect(metadata.info_hash_v1).toBe("ef".repeat(20));
    expect(metadata.v1_length_bytes).toBe(3n);
    expect(metadata.files[0]?.path).toEqual(["a"]);
    expect(metadata.files[0]?.offset_bytes).toBe(0n);
    expect(Object.isFrozen(metadata)).toBe(true);
    const padded = decode_engine_metadata(hybrid_packet(16_384n)).metadata;
    expect(padded.meta_version === 2 && padded.v1_length_bytes).toBe(16_384n);
    expect("hybrid" in decode_engine_metadata(packet()).metadata).toBe(false);
});

test("hybrid metadata rejects truncated headers unsupported versions and invalid padding totals", () => {
    const bytes = hybrid_packet();
    for (let length = 0; length < bytes.length; length += 1) {
        expect(() => decode_engine_metadata(bytes.subarray(0, length))).toThrow();
    }
    for (const length of [0n, 2n, 16_385n, 9_007_199_254_740_993n]) {
        expect(() => decode_engine_metadata(hybrid_packet(length))).toThrow(
            "InvalidEngineMetadata"
        );
    }
    const unknown = hybrid_packet();
    unknown[60] = 0x34;
    expect(() => decode_engine_metadata(unknown)).toThrow("InvalidEngineMetadata");
});
