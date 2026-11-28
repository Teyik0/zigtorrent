import { expect, test } from "bun:test";
import { create_engine_with } from "../src/engine.ts";
import {
    decode_engine_metadata,
    decode_engine_read,
    encode_range_command,
} from "../src/stream_codec.ts";

function metadata_packet(source_len = 1): Uint8Array {
    const bytes = new Uint8Array(24 + source_len + 100);
    const view = new DataView(bytes.buffer);
    bytes.set(new TextEncoder().encode("ZTM1"));
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, 1, true);
    view.setUint32(16, source_len, true);
    view.setUint32(20, 100, true);
    bytes[24] = 0x61;
    const records = bytes.subarray(24 + source_len);
    records.set(new TextEncoder().encode("ZT01"));
    const record_view = new DataView(records.buffer, records.byteOffset, records.byteLength);
    record_view.setUint32(4, 1, true);
    record_view.setUint32(8, 1, true);
    record_view.setUint32(16, 1, true);
    record_view.setUint32(20, 1, true);
    record_view.setBigUint64(24, 1n, true);
    record_view.setBigUint64(32, 1n, true);
    record_view.setBigUint64(68, 1n, true);
    record_view.setUint32(88, 1, true);
    record_view.setUint32(96, 1, true);
    return bytes;
}

function read_packet(): Uint8Array {
    const bytes = new Uint8Array(36);
    bytes.set(new TextEncoder().encode("ZTR1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    view.setUint32(12, 4, true);
    view.setBigUint64(16, 9_007_199_254_740_993n, true);
    view.setUint32(24, 3, true);
    bytes.set([1, 2, 3, 4], 32);
    return bytes;
}

function snapshot_packet(): Uint8Array {
    const bytes = new Uint8Array(56);
    bytes.set(new TextEncoder().encode("ZTS1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 17, true);
    view.setUint32(8, 2, true);
    return bytes;
}

test("stream range codec preserves exact bigint offsets and fixed command fields", () => {
    const offset_bytes = 9_007_199_254_740_993n;
    const ranges = [
        [8, { file_index: 3, length_bytes: 9_007_199_254_740_993n, offset_bytes }],
        [9, { file_index: 3, length_bytes: 65_536, offset_bytes }],
    ] as const;
    for (const [opcode, range] of ranges) {
        const bytes = encode_range_command(opcode, 17, 2, range);
        const view = new DataView(bytes.buffer);
        expect(bytes.byteLength).toBe(64);
        expect(view.getUint32(4, true)).toBe(opcode);
        expect(view.getUint32(36, true)).toBe(17);
        expect(view.getUint32(40, true)).toBe(3);
        expect(view.getUint32(44, true)).toBe(0);
        expect(view.getBigUint64(48, true)).toBe(offset_bytes);
        expect(view.getBigUint64(56, true)).toBe(opcode === 9 ? 65_536n : 9_007_199_254_740_993n);
        expect(view.getUint32(24, true) + view.getUint32(28, true)).toBe(0);
        expect(view.getUint32(32, true)).toBe(0);
    }
});

test("stream range codec rejects invalid bounds and types before native calls", () => {
    const range = { file_index: 0, length_bytes: 1n, offset_bytes: 0n };
    for (const file_index of [-1, 0x1_00_00_00_00, 1.5, Number.NaN]) {
        expect(() => encode_range_command(8, 17, 2, { ...range, file_index })).toThrow();
    }
    for (const offset_bytes of [-1n, 0x1_00_00_00_00_00_00_00_00n]) {
        expect(() => encode_range_command(8, 17, 2, { ...range, offset_bytes })).toThrow();
    }
    for (const length_bytes of [0n, -1n, 0x1_00_00_00_00_00_00_00_00n]) {
        expect(() => encode_range_command(8, 17, 2, { ...range, length_bytes })).toThrow();
    }
    expect(() =>
        encode_range_command(8, 17, 2, { ...range, offset_bytes: 0xff_ff_ff_ff_ff_ff_ff_ffn })
    ).toThrow();
    for (const length_bytes of [0, -1, 65_537, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) {
        expect(() => encode_range_command(9, 17, 2, { ...range, length_bytes })).toThrow();
    }
    expect(() => encode_range_command(9, 17, 2, range)).toThrow("InvalidReadLength");
    expect(() => encode_range_command(8, 17, 2, { ...range, length_bytes: 1 })).toThrow();
});

test("resolved metadata decodes source spans and survives native result reuse", () => {
    const bytes = metadata_packet();
    const result = decode_engine_metadata(bytes);
    bytes.fill(0);
    expect(result.session_id).toBe(17);
    expect(result.handle).toBe(2);
    expect(result.metadata.multi_file).toBe(true);
    expect(result.metadata.name).toBe("a");
    expect(result.metadata.files).toEqual([{ length_bytes: 1n, offset_bytes: 0n, path: ["a"] }]);
    expect(Object.isFrozen(result.metadata)).toBe(true);
    expect(Object.isFrozen(result.metadata.files)).toBe(true);
    expect(Object.isFrozen(result.metadata.files[0]?.path)).toBe(true);
    expect(decode_engine_metadata(metadata_packet(1_048_576)).metadata.name).toBe("a");
});

test("resolved metadata rejects truncated and hostile binary records", () => {
    const bytes = metadata_packet();
    for (let length = 0; length < bytes.byteLength; length++) {
        expect(() => decode_engine_metadata(bytes.subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [12, 2],
        [16, 1_048_577],
        [20, 229_445],
    ] as const) {
        const changed = metadata_packet();
        new DataView(changed.buffer).setUint32(offset, value, true);
        expect(() => decode_engine_metadata(changed)).toThrow();
    }
    bytes[24] = 0xff;
    expect(() => decode_engine_metadata(bytes)).toThrow();
    expect(() => decode_engine_metadata(new Uint8Array(new SharedArrayBuffer(124)))).toThrow();
    const detached = metadata_packet();
    structuredClone(detached.buffer, { transfer: [detached.buffer] });
    expect(() => decode_engine_metadata(detached)).toThrow("DetachedArrayBuffer");
});

test("read decoder returns owned bytes and checks lengths and reserved fields", () => {
    const bytes = read_packet();
    const result = decode_engine_read(bytes);
    expect(result.offset_bytes).toBe(9_007_199_254_740_993n);
    expect(result.file_index).toBe(3);
    bytes.fill(0);
    expect(result.data).toEqual(new Uint8Array([1, 2, 3, 4]));
    const node_buffer = Buffer.from(read_packet());
    const node_result = decode_engine_read(node_buffer);
    node_buffer.fill(0);
    expect(node_result.data).toEqual(new Uint8Array([1, 2, 3, 4]));
    for (let length = 0; length < 36; length++) {
        expect(() => decode_engine_read(read_packet().subarray(0, length))).toThrow();
    }
    for (const [offset, value] of [
        [12, 0],
        [12, 65_537],
        [28, 1],
    ] as const) {
        const changed = read_packet();
        new DataView(changed.buffer).setUint32(offset, value, true);
        expect(() => decode_engine_read(changed)).toThrow();
    }
    const overflow = read_packet();
    new DataView(overflow.buffer).setBigUint64(16, 0xff_ff_ff_ff_ff_ff_ff_ffn, true);
    expect(() => decode_engine_read(overflow)).toThrow("InvalidEngineRead");
});

test("stream facade checks response identity and refuses closed or invalid handles", async () => {
    let calls = 0;
    const engine = await create_engine_with((source, decode) => {
        calls += 1;
        const operation = new DataView(source.buffer).getUint32(4, true);
        if (operation === 7) {
            return decode(metadata_packet());
        }
        if (operation === 9) {
            return decode(read_packet());
        }
        return decode(snapshot_packet());
    });
    expect((await engine.metadata(2)).name).toBe("a");
    await engine.prioritize(2, { file_index: 3, length_bytes: 4n, offset_bytes: 0n });
    const range = { file_index: 3, length_bytes: 4, offset_bytes: 9_007_199_254_740_993n };
    expect(await engine.read(2, range)).toEqual(new Uint8Array([1, 2, 3, 4]));
    await expect((async () => await engine.metadata(3))()).rejects.toThrow("InvalidEngineHandle");
    await expect(
        (async () => await engine.read(2, { ...range, offset_bytes: 0n }))()
    ).rejects.toThrow("InvalidEngineRead");
    await expect((async () => await engine.read(2, { ...range, file_index: 1 }))()).rejects.toThrow(
        "InvalidEngineRead"
    );
    await expect(
        (async () => await engine.read(2, { ...range, length_bytes: 2 }))()
    ).rejects.toThrow("InvalidEngineRead");
    const before = calls;
    await expect((async () => await engine.read(0, range))()).rejects.toThrow("InvalidHandle");
    expect(calls).toBe(before);
    await engine.close();
    await expect((async () => await engine.metadata(2))()).rejects.toThrow("EngineClosed");
    await expect((async () => await engine.read(2, range))()).rejects.toThrow("EngineClosed");
});
