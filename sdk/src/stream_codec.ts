import { decode_metadata, validate_bytes } from "./codec";
import type { PriorityRange, ReadRange, ResolvedTorrentMetadata } from "./types";
import { decode_v2_metadata, v2_records_bytes_max } from "./v2_metadata_codec";

const decoder = new TextDecoder("utf-8", { fatal: true });
const u64_max = 0xff_ff_ff_ff_ff_ff_ff_ffn;
const metadata_bytes_max = 24 + 1_048_576 + v2_records_bytes_max;

export type MetadataResult = Readonly<{
    session_id: number;
    handle: number;
    metadata: ResolvedTorrentMetadata;
}>;

export type ReadResult = Readonly<{
    session_id: number;
    handle: number;
    file_index: number;
    offset_bytes: bigint;
    data: Uint8Array<ArrayBuffer>;
}>;

function range_fields(range: unknown, reading: boolean): PriorityRange {
    if (typeof range !== "object" || range === null) {
        throw new TypeError("InvalidRange");
    }
    if (!("file_index" in range && "offset_bytes" in range && "length_bytes" in range)) {
        throw new TypeError("InvalidRange");
    }
    const { file_index, offset_bytes, length_bytes } = range;
    if (
        typeof file_index !== "number" ||
        !Number.isInteger(file_index) ||
        file_index < 0 ||
        file_index > 0xff_ff_ff_ff
    ) {
        throw new RangeError("InvalidFileIndex");
    }
    if (typeof offset_bytes !== "bigint" || offset_bytes < 0n || offset_bytes > u64_max) {
        throw new RangeError("InvalidRange");
    }
    let length: bigint;
    if (reading) {
        if (
            typeof length_bytes !== "number" ||
            !Number.isInteger(length_bytes) ||
            length_bytes < 1 ||
            length_bytes > 65_536
        ) {
            throw new RangeError("InvalidReadLength");
        }
        length = BigInt(length_bytes);
    } else {
        if (typeof length_bytes !== "bigint" || length_bytes < 1n || length_bytes > u64_max) {
            throw new RangeError("InvalidRange");
        }
        length = length_bytes;
    }
    if (length > u64_max - offset_bytes) {
        throw new RangeError("InvalidRange");
    }
    return { file_index, length_bytes: length, offset_bytes };
}

export function encode_range_command(
    opcode: 8 | 9,
    session_id: number,
    handle: number,
    range: PriorityRange | ReadRange
): Uint8Array {
    const { file_index, offset_bytes, length_bytes } = range_fields(range, opcode === 9);
    const bytes = new Uint8Array(64);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, opcode, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, 30_000, true);
    view.setUint32(16, 3000, true);
    view.setUint32(20, 3000, true);
    view.setUint32(36, session_id, true);
    view.setUint32(40, file_index, true);
    view.setBigUint64(48, offset_bytes, true);
    view.setBigUint64(56, length_bytes, true);
    return bytes;
}

function packet_view(bytes: Uint8Array, magic: string, minimum: number, maximum: number): DataView {
    validate_bytes(bytes, maximum);
    if (bytes.byteLength < minimum || decoder.decode(bytes.subarray(0, 4)) !== magic) {
        throw new Error("InvalidEngineHeader");
    }
    return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

export function decode_engine_metadata(bytes: Uint8Array): MetadataResult {
    validate_bytes(bytes, metadata_bytes_max);
    const v2 = bytes.byteLength >= 4 && bytes[3] === 0x32;
    const view = packet_view(bytes, v2 ? "ZTM2" : "ZTM1", 24, metadata_bytes_max);
    const flags = view.getUint32(12, true);
    const source_len = view.getUint32(16, true);
    const records_len = view.getUint32(20, true);
    const flags_valid = v2 ? flags === 1 || flags === 3 : flags <= 1;
    if (
        !flags_valid ||
        source_len > 1_048_576 ||
        records_len > (v2 ? v2_records_bytes_max : 229_444)
    ) {
        throw new Error("InvalidEngineMetadata");
    }
    if (bytes.byteLength !== 24 + source_len + records_len) {
        throw new Error("InvalidEngineLength");
    }
    const source = bytes.subarray(24, 24 + source_len);
    const records = bytes.subarray(24 + source_len);
    const metadata = v2
        ? decode_v2_metadata(source, records, flags === 3)
        : Object.freeze({ ...decode_metadata(source, records), multi_file: flags === 1 });
    if (!(metadata.files.length > 0) || (!v2 && flags === 0 && metadata.files.length !== 1)) {
        throw new Error("InvalidEngineMetadata");
    }
    return Object.freeze({
        handle: view.getUint32(8, true),
        metadata,
        session_id: view.getUint32(4, true),
    });
}

export function decode_engine_read(bytes: Uint8Array): ReadResult {
    const view = packet_view(bytes, "ZTR1", 32, 32 + 65_536);
    const length = view.getUint32(12, true);
    if (length < 1 || length > 65_536 || view.getUint32(28, true) !== 0) {
        throw new Error("InvalidEngineRead");
    }
    if (bytes.byteLength !== 32 + length) {
        throw new Error("InvalidEngineLength");
    }
    const offset_bytes = view.getBigUint64(16, true);
    if (BigInt(length) > u64_max - offset_bytes) {
        throw new Error("InvalidEngineRead");
    }
    return Object.freeze({
        data: new Uint8Array(bytes.subarray(32)),
        file_index: view.getUint32(24, true),
        handle: view.getUint32(8, true),
        offset_bytes,
        session_id: view.getUint32(4, true),
    });
}
