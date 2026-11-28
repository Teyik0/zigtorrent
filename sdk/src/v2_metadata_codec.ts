import { decode_text, validate_bytes } from "./codec";
import type { V2TorrentFile, V2TorrentMetadata } from "./types";

export const v2_files_max = 4096;
export const v2_paths_max = 16_384;
export const v2_path_bytes_max = 8_388_608;
export const v2_records_bytes_max = 108 + v2_files_max * 40 + v2_paths_max * 8;

function hex(bytes: Uint8Array): string {
    return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function path_text(source: Uint8Array, start: number, end: number): string {
    if (start > end || end - start > 4096) {
        throw new Error("InvalidEngineMetadata");
    }
    const value = decode_text(source, start, end);
    if (
        value.length === 0 ||
        value === "." ||
        value === ".." ||
        value.includes("\0") ||
        value.includes("/") ||
        value.includes("\\") ||
        value.includes(":")
    ) {
        throw new Error("InvalidEngineMetadata");
    }
    return value;
}

function record_header(view: DataView): number {
    return view.getUint8(3) === 0x33 ? 108 : 80;
}

function paths(source: Uint8Array, bytes: Uint8Array, view: DataView): readonly string[] {
    const first = record_header(view) + view.getUint32(4, true) * 40;
    const count = view.getUint32(20, true);
    if (bytes.byteLength !== first + count * 8) {
        throw new Error("InvalidEngineLength");
    }
    const result: string[] = [];
    let path_bytes = 0;
    for (let index = 0; index < count; index += 1) {
        const offset = first + index * 8;
        const start = view.getUint32(offset, true);
        const end = view.getUint32(offset + 4, true);
        if (start > end || end - start > v2_path_bytes_max - path_bytes) {
            throw new Error("InvalidEngineMetadata");
        }
        path_bytes += end - start;
        result.push(path_text(source, start, end));
    }
    return result;
}

function root(source: Uint8Array, view: DataView, offset: number, length: bigint): string | null {
    const start = view.getUint32(offset + 32, true);
    const end = view.getUint32(offset + 36, true);
    if (length === 0n) {
        if (start !== 0 || end !== 0) {
            throw new Error("InvalidEngineMetadata");
        }
        return null;
    }
    if (start > end || end > source.byteLength || end - start !== 32) {
        throw new Error("InvalidEngineMetadata");
    }
    return hex(source.subarray(start, end));
}

function file_path(
    view: DataView,
    components: readonly string[],
    first: number,
    count: number
): readonly string[] {
    const paths_start = record_header(view) + view.getUint32(4, true) * 40;
    let path_bytes = 0;
    for (let index = first; index < first + count; index += 1) {
        const offset = paths_start + index * 8;
        path_bytes += view.getUint32(offset + 4, true) - view.getUint32(offset, true) + 1;
        if (path_bytes > 4096) {
            throw new Error("InvalidEngineMetadata");
        }
    }
    return Object.freeze(components.slice(first, first + count));
}

function files(source: Uint8Array, bytes: Uint8Array, view: DataView): readonly V2TorrentFile[] {
    const components = paths(source, bytes, view);
    const piece_length = view.getBigUint64(32, true);
    const result: V2TorrentFile[] = [];
    let offset_bytes = 0n;
    let piece_start = 0;
    for (let index = 0; index < view.getUint32(4, true); index += 1) {
        const offset = record_header(view) + index * 40;
        const length_bytes = view.getBigUint64(offset, true);
        const first = view.getUint32(offset + 16, true);
        const count = view.getUint32(offset + 20, true);
        const piece_count = Number((length_bytes + piece_length - 1n) / piece_length);
        if (
            length_bytes > 0x7f_ff_ff_ff_ff_ff_ff_ffn ||
            count === 0 ||
            count > 64 ||
            first + count > components.length ||
            offset_bytes !== view.getBigUint64(offset + 8, true) ||
            piece_start !== view.getUint32(offset + 24, true) ||
            piece_count !== view.getUint32(offset + 28, true) ||
            piece_count > 65_536 - piece_start
        ) {
            throw new Error("InvalidEngineMetadata");
        }
        result.push(
            Object.freeze({
                length_bytes,
                offset_bytes,
                path: file_path(view, components, first, count),
                piece_count,
                piece_start,
                pieces_root: root(source, view, offset, length_bytes),
            })
        );
        offset_bytes += length_bytes;
        piece_start += piece_count;
    }
    if (offset_bytes !== view.getBigUint64(24, true) || piece_start !== view.getUint32(8, true)) {
        throw new Error("InvalidEngineMetadata");
    }
    return Object.freeze(result);
}

export function decode_v2_metadata(
    source: Uint8Array,
    bytes: Uint8Array,
    private_torrent: boolean
): V2TorrentMetadata {
    validate_bytes(source, 1_048_576);
    validate_bytes(bytes, v2_records_bytes_max);
    if (
        bytes.byteLength < 80 ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x30 ||
        (bytes[3] !== 0x32 && bytes[3] !== 0x33)
    ) {
        throw new Error("InvalidEngineMetadata");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    if (bytes.byteLength < record_header(view)) {
        throw new Error("InvalidEngineLength");
    }
    const piece_length_bytes = view.getBigUint64(32, true);
    if (
        view.getUint32(4, true) === 0 ||
        view.getUint32(4, true) > v2_files_max ||
        view.getUint32(20, true) > v2_paths_max ||
        view.getUint32(8, true) > 65_536 ||
        piece_length_bytes < 16_384n ||
        piece_length_bytes > 67_108_864n ||
        !Number.isInteger(Math.log2(Number(piece_length_bytes)))
    ) {
        throw new Error("InvalidEngineMetadata");
    }
    return Object.freeze({
        announce: decode_text(source, view.getUint32(72, true), view.getUint32(76, true)),
        files: files(source, bytes, view),
        info_hash: hex(bytes.subarray(40, 72)),
        info_hash_algorithm: "sha256",
        length_bytes: view.getBigUint64(24, true),
        meta_version: 2,
        multi_file: true,
        name: decode_text(source, view.getUint32(12, true), view.getUint32(16, true)),
        piece_count: view.getUint32(8, true),
        piece_length_bytes,
        private_torrent,
        ...hybrid_fields(view),
    });
}

function hybrid_fields(
    view: DataView
):
    | Readonly<{ hybrid: true; info_hash_v1: string; v1_length_bytes: bigint }>
    | Readonly<{ hybrid?: false; info_hash_v1?: never; v1_length_bytes?: never }> {
    if (record_header(view) === 80) {
        return {};
    }
    const count = view.getUint32(8, true);
    const piece_bytes = view.getBigUint64(32, true);
    const length = view.getBigUint64(100, true);
    let last_length = 0n;
    for (let index = 0; index < view.getUint32(4, true); index += 1) {
        const bytes = view.getBigUint64(108 + index * 40, true);
        if (bytes > 0n) {
            last_length = ((bytes - 1n) % piece_bytes) + 1n;
        }
    }
    const minimum = count === 0 ? 0n : BigInt(count - 1) * piece_bytes + last_length;
    if (length < minimum || length > BigInt(count) * piece_bytes) {
        throw new Error("InvalidEngineMetadata");
    }
    return {
        hybrid: true,
        info_hash_v1: hex(new Uint8Array(view.buffer, view.byteOffset + 80, 20)),
        v1_length_bytes: length,
    };
}
