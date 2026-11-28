import { validate_bytes } from "./codec";
import { error_codes } from "./error_codes";
import type { I2pSnapshot } from "./types";

const header_bytes = 40;
const snapshot_bytes = 96;
const nickname_bytes_max = 64;
const peer_bytes_max = 1368;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });

export const i2p_operations = Object.freeze({
    connect: 79,
    snapshot: 77,
    start: 76,
    stop: 78,
});

export function encode_i2p_command(
    operation: number,
    session: number,
    handle: number,
    text = ""
): Uint8Array<ArrayBuffer> {
    if (typeof text !== "string") {
        throw new TypeError("InvalidEngineText");
    }
    const payload = encoder.encode(text);
    const limit = operation === i2p_operations.start ? nickname_bytes_max : peer_bytes_max;
    const needs_text = operation === i2p_operations.start || operation === i2p_operations.connect;
    if (needs_text && (payload.length === 0 || payload.length > limit)) {
        throw new RangeError("InvalidEngineText");
    }
    const bytes = new Uint8Array(header_bytes + payload.length);
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTE1"));
    view.setUint32(4, operation, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, payload.length, true);
    view.setUint32(36, session, true);
    bytes.set(payload, header_bytes);
    return bytes;
}

function failure(view: DataView, offset: number): I2pSnapshot["failure"] {
    const status = view.getUint32(offset, true);
    if (status === 0) {
        return null;
    }
    const code = error_codes[status - 1];
    if (code === undefined) {
        throw new Error("InvalidI2pSnapshot");
    }
    return code;
}

export function decode_i2p_snapshot(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    torrent_is_i2p: boolean | null;
    snapshot: I2pSnapshot;
}> {
    validate_bytes(bytes, snapshot_bytes);
    if (bytes.length !== snapshot_bytes || decoder.decode(bytes.subarray(0, 4)) !== "ZTI2") {
        throw new Error("InvalidI2pSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const flags = view.getUint32(12, true);
    const active = flags % 2 === 1;
    const classified = Math.floor(flags / 2) % 2 === 1;
    const queried = flags >= 4;
    if (flags > 7 || view.getUint32(44, true) !== 0 || (classified && !queried)) {
        throw new Error("InvalidI2pSnapshot");
    }
    const counter = (index: number) => view.getBigUint64(48 + index * 8, true);
    const snapshot: I2pSnapshot = Object.freeze({
        accepted: view.getBigUint64(16, true),
        active,
        failure: failure(view, 24),
        relays: Object.freeze({
            bytes_inbound: counter(5),
            bytes_outbound: counter(4),
            completed: counter(2),
            establishing: view.getUint32(36, true),
            expired: counter(3),
            failed: counter(1),
            last_failure: failure(view, 28),
            piping: view.getUint32(40, true),
            reserved: view.getUint32(32, true),
            started: counter(0),
        }),
    });
    return Object.freeze({
        handle: view.getUint32(8, true),
        session_id: view.getUint32(4, true),
        snapshot,
        torrent_is_i2p: queried ? classified : null,
    });
}
