import { validate_bytes } from "./codec";
import type { RateLimits, TorrentLimits } from "./types";

function validate_limit(value: number): void {
    if (!Number.isInteger(value) || value < -1 || value > 0x7f_ff_ff_ff) {
        throw new RangeError("InvalidRateLimit");
    }
}

export function encode_rate_limits(
    session: number,
    handle: number,
    limits?: RateLimits
): Uint8Array {
    if (limits !== undefined) {
        validate_limit(limits.download_limit_bytes_s);
        validate_limit(limits.upload_limit_bytes_s);
    }
    const bytes = new Uint8Array(40);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, limits === undefined ? 35 : 36, true);
    view.setUint32(8, handle, true);
    if (limits !== undefined) {
        view.setInt32(12, limits.download_limit_bytes_s, true);
        view.setInt32(16, limits.upload_limit_bytes_s, true);
    }
    view.setUint32(36, session, true);
    return bytes;
}

export function decode_rate_limits(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    limits: RateLimits;
}> {
    validate_bytes(bytes, 24);
    if (
        bytes.length !== 24 ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x4c ||
        bytes[3] !== 0x31
    ) {
        throw new Error("InvalidRateSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const download_limit_bytes_s = view.getInt32(12, true);
    const upload_limit_bytes_s = view.getInt32(16, true);
    if (
        download_limit_bytes_s < -1 ||
        upload_limit_bytes_s < -1 ||
        view.getUint32(20, true) !== 0
    ) {
        throw new Error("InvalidRateSnapshot");
    }
    return {
        handle: view.getUint32(8, true),
        limits: { download_limit_bytes_s, upload_limit_bytes_s },
        session_id: view.getUint32(4, true),
    };
}

const torrent_limits_operation = 122;
const set_torrent_limits_operation = 123;

function validate_torrent_limit(value: number): void {
    if (!Number.isInteger(value) || value < -1 || value > 0x7f_ff_ff_ff) {
        throw new RangeError("InvalidPeerLimit");
    }
}

export function encode_torrent_limits(
    session: number,
    handle: number,
    limits?: TorrentLimits
): Uint8Array {
    if (limits !== undefined) {
        validate_torrent_limit(limits.max_connections);
        validate_torrent_limit(limits.max_uploads);
    }
    const bytes = new Uint8Array(40);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    const operation =
        limits === undefined ? torrent_limits_operation : set_torrent_limits_operation;
    view.setUint32(4, operation, true);
    view.setUint32(8, handle, true);
    if (limits !== undefined) {
        view.setInt32(12, limits.max_connections, true);
        view.setInt32(16, limits.max_uploads, true);
    }
    view.setUint32(36, session, true);
    return bytes;
}

export function decode_torrent_limits(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    limits: TorrentLimits;
}> {
    validate_bytes(bytes, 24);
    if (
        bytes.length !== 24 ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x4e ||
        bytes[3] !== 0x31
    ) {
        throw new Error("InvalidTorrentLimitsSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const max_connections = view.getInt32(12, true);
    const max_uploads = view.getInt32(16, true);
    if (max_connections < -1 || max_uploads < -1 || view.getUint32(20, true) !== 0) {
        throw new Error("InvalidTorrentLimitsSnapshot");
    }
    return {
        handle: view.getUint32(8, true),
        limits: { max_connections, max_uploads },
        session_id: view.getUint32(4, true),
    };
}
