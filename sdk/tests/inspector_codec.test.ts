import { expect, test } from "bun:test";
import { decode_inspected_metadata } from "../src/inspector_codec.ts";

function packet(hybrid: boolean): Uint8Array {
    const header = hybrid ? 108 : 80;
    const bytes = new Uint8Array(8 + header + 40 + 8);
    bytes.set(new TextEncoder().encode("ZTI2"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 1, true);
    const records = bytes.subarray(8);
    records.set(new TextEncoder().encode(hybrid ? "ZT03" : "ZT02"));
    const record = new DataView(records.buffer, records.byteOffset, records.byteLength);
    record.setUint32(4, 1, true);
    record.setUint32(16, 1, true);
    record.setUint32(20, 1, true);
    record.setBigUint64(32, 16_384n, true);
    records.fill(0xcd, 40, 72);
    record.setUint32(header + 20, 1, true);
    record.setUint32(header + 44, 1, true);
    return bytes;
}

test("inspector codec owns v2 and hybrid records with explicit private flag", () => {
    for (const hybrid of [false, true]) {
        const source = new TextEncoder().encode("a");
        const bytes = packet(hybrid);
        const metadata = decode_inspected_metadata(source, bytes);
        source.fill(0);
        bytes.fill(0);
        expect(metadata.name).toBe("a");
        expect(metadata.info_hash).toBe("cd".repeat(32));
        expect(metadata.files[0]?.path).toEqual(["a"]);
        expect(Object.isFrozen(metadata)).toBe(true);
        if (!("meta_version" in metadata) || metadata.meta_version !== 2) {
            throw new Error("ExpectedV2Metadata");
        }
        expect(metadata.private_torrent).toBe(true);
        expect(metadata.hybrid === true).toBe(hybrid);
        if (metadata.hybrid) {
            expect(metadata.info_hash_v1).toBe("00".repeat(20));
            expect(metadata.v1_length_bytes).toBe(0n);
        }
    }
});

test("inspector codec rejects truncation reserved flags and invalid records", () => {
    const source = new TextEncoder().encode("a");
    for (const hybrid of [false, true]) {
        const bytes = packet(hybrid);
        for (let end = 0; end < bytes.byteLength; end += 1) {
            expect(() => decode_inspected_metadata(source, bytes.subarray(0, end))).toThrow();
        }
        for (const flags of [2, 3, 0xff_ff_ff_ff]) {
            new DataView(bytes.buffer).setUint32(4, flags, true);
            expect(() => decode_inspected_metadata(source, bytes)).toThrow("InvalidAbiHeader");
        }
        new DataView(bytes.buffer).setUint32(4, 0, true);
        const metadata = decode_inspected_metadata(source, bytes);
        expect("private_torrent" in metadata && metadata.private_torrent).toBe(false);
        bytes[8] = 0;
        expect(() => decode_inspected_metadata(source, bytes)).toThrow();
    }
});
