import { validate_bytes, validated_bytes_length } from "./codec";
import {
    bounded_text,
    discovery_flag,
    download_transport_flag,
    dynamic_flag,
    global_timeout,
    storage_admission_flag,
    timeout,
} from "./engine_codec";
import { tls_root_bytes } from "./tls_codec";
import type { DownloadOptions } from "./types";

const envelope_overhead_bytes = 35_305;
export const torrent_bytes_max = 1_048_576 + envelope_overhead_bytes;
export const torrent_staged_bytes_max = 33_554_432 + envelope_overhead_bytes + 65_536 * 32 + 4096;
export const stage_chunk_bytes = 1_048_576;
const operation_stage = 120;
const operation_export_chunk = 121;
const flag_staged_torrent = 128;
const export_chunk_header_bytes = 32;

function staging_header(operation: number, session: number, first: number, second: number) {
    const bytes = new Uint8Array(40);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, operation, true);
    view.setUint32(8, first, true);
    view.setUint32(12, second, true);
    view.setUint32(36, session, true);
    return bytes;
}

export function torrent_requires_staging(torrent: Uint8Array): boolean {
    const length = validated_bytes_length(torrent, torrent_staged_bytes_max);
    return length > torrent_bytes_max;
}

export function encode_stage_commands(session: number, torrent: Uint8Array): Uint8Array[] {
    const total = validated_bytes_length(torrent, torrent_staged_bytes_max);
    if (total === 0) {
        throw new Error("InvalidEngineRequest");
    }
    const commands: Uint8Array[] = [];
    for (let offset = 0; offset < total; offset += stage_chunk_bytes) {
        const chunk = torrent.subarray(offset, Math.min(total, offset + stage_chunk_bytes));
        const bytes = new Uint8Array(40 + chunk.byteLength);
        bytes.set(staging_header(operation_stage, session, offset, total));
        bytes.set(chunk, 40);
        commands.push(bytes);
    }
    return commands;
}

export function encode_export_chunk_command(
    session: number,
    handle: number,
    offset: number
): Uint8Array {
    if (!Number.isInteger(offset) || offset < 0 || offset > torrent_staged_bytes_max) {
        throw new RangeError("InvalidEngineRequest");
    }
    return staging_header(operation_export_chunk, session, handle, offset);
}

export function decode_export_chunk(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    format: number;
    total: number;
    offset: number;
    chunk: Uint8Array<ArrayBuffer>;
}> {
    validate_bytes(bytes, export_chunk_header_bytes + torrent_staged_bytes_max);
    if (
        bytes.byteLength < export_chunk_header_bytes ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x54 ||
        bytes[3] !== 0x32
    ) {
        throw new Error("InvalidEngineMetadata");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const total = view.getUint32(16, true);
    const offset = view.getUint32(20, true);
    const length = view.getUint32(24, true);
    if (
        view.getUint32(12, true) > 1 ||
        view.getUint32(28, true) !== 0 ||
        total === 0 ||
        total > torrent_staged_bytes_max ||
        offset + length > total ||
        (length === 0 && offset !== total)
    ) {
        throw new Error("InvalidEngineMetadata");
    }
    if (bytes.byteLength !== export_chunk_header_bytes + length) {
        throw new Error("InvalidEngineLength");
    }
    const session_id = view.getUint32(4, true);
    const handle = view.getUint32(8, true);
    if (session_id === 0 || handle === 0 || handle === 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineMetadata");
    }
    return Object.freeze({
        chunk: new Uint8Array(bytes.subarray(export_chunk_header_bytes)),
        format: view.getUint32(12, true),
        handle,
        offset,
        session_id,
        total,
    });
}

type Imported = {
    session: number;
    flags: number;
    torrent: Uint8Array;
    source_length: number;
    uri: Uint8Array;
    path: Uint8Array;
    bootstrap: Uint8Array;
    root: Uint8Array;
    listen: Uint8Array;
    timeouts: readonly number[];
};

export function decode_exported_torrent(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    torrent: Uint8Array<ArrayBuffer>;
}> {
    validate_bytes(bytes, 24 + torrent_bytes_max);
    if (
        bytes.byteLength < 24 ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x54 ||
        bytes[3] !== 0x31
    ) {
        throw new Error("InvalidEngineMetadata");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const length = view.getUint32(16, true);
    if (
        view.getUint32(12, true) > 1 ||
        view.getUint32(20, true) !== 0 ||
        length === 0 ||
        length > torrent_bytes_max
    ) {
        throw new Error("InvalidEngineMetadata");
    }
    if (bytes.byteLength !== 24 + length) {
        throw new Error("InvalidEngineLength");
    }
    const session_id = view.getUint32(4, true);
    const handle = view.getUint32(8, true);
    if (session_id === 0 || handle === 0 || handle === 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineMetadata");
    }
    return Object.freeze({ handle, session_id, torrent: new Uint8Array(bytes.subarray(24)) });
}

function seed_fields(seed: DownloadOptions["seed_after_download"]) {
    if (seed === undefined) {
        return { flag: 0, listen: new Uint8Array(), peer: 0, tracker: 0 };
    }
    if (typeof seed !== "object" || seed === null || Array.isArray(seed)) {
        throw new TypeError("InvalidSeedOptions");
    }
    const { listen_address, peer_timeout_ms, tracker_timeout_ms } = seed;
    return {
        flag: 8,
        listen: bounded_text(listen_address ?? "127.0.0.1:0", 128),
        peer: timeout(peer_timeout_ms, 30_000),
        tracker: timeout(tracker_timeout_ms, 3000),
    };
}

export function encode_import_command(
    session: number,
    options: DownloadOptions,
    torrent: Uint8Array,
    default_roots?: Uint8Array
): Uint8Array {
    const {
        magnet,
        output_path,
        dht_bootstrap,
        tls_root_der,
        resume_existing,
        transport,
        dynamic_selection,
        defer_storage,
        keep_discovering,
        timeout_ms,
        peer_timeout_ms,
        source_timeout_ms,
        seed_after_download,
    } = options;
    if (resume_existing !== undefined && typeof resume_existing !== "boolean") {
        throw new TypeError("InvalidResumeFlag");
    }
    const seed = seed_fields(seed_after_download);
    const root = new Uint8Array(tls_root_bytes(tls_root_der, default_roots));
    const staged = torrent_requires_staging(torrent);
    const source_length = staged ? 0 : validated_bytes_length(torrent, torrent_bytes_max);
    if (source_length === 0 && !staged) {
        throw new Error("InvalidEngineRequest");
    }
    return serialize_import({
        bootstrap:
            dht_bootstrap === undefined ? new Uint8Array() : bounded_text(dht_bootstrap, 128),
        flags:
            (resume_existing ? 1 : 0) +
            download_transport_flag(transport) +
            dynamic_flag(dynamic_selection) +
            seed.flag +
            storage_admission_flag(defer_storage) +
            discovery_flag(keep_discovering) +
            (staged ? flag_staged_torrent : 0),
        listen: seed.listen,
        path: bounded_text(output_path, 4096),
        root,
        session,
        source_length,
        timeouts: [
            global_timeout(timeout_ms, 30_000),
            timeout(peer_timeout_ms, 3000),
            timeout(source_timeout_ms, 3000),
            seed.peer,
            seed.tracker,
        ],
        torrent: staged ? new Uint8Array() : torrent,
        uri: bounded_text(magnet, 65_536),
    });
}

function serialize_import(value: Imported): Uint8Array {
    const parts = [value.uri, value.torrent, value.path, value.listen, value.bootstrap, value.root];
    const length =
        72 +
        value.source_length +
        value.uri.length +
        value.path.length +
        value.listen.length +
        value.bootstrap.length +
        value.root.length;
    const bytes = new Uint8Array(length);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    const fields = [
        31,
        0,
        value.timeouts[0] ?? 0,
        value.timeouts[1] ?? 0,
        value.timeouts[2] ?? 0,
        value.flags,
        value.uri.length,
        value.path.length,
        value.session,
        value.source_length,
        value.listen.length,
        value.bootstrap.length,
        value.root.length,
        value.timeouts[3] ?? 0,
        value.timeouts[4] ?? 0,
        0,
        0,
    ];
    fields.forEach((field, index) => {
        view.setUint32(4 + index * 4, field, true);
    });
    let offset = 72;
    for (const part of parts) {
        bytes.set(part, offset);
        offset += part === value.torrent ? value.source_length : part.byteLength;
    }
    return bytes;
}
