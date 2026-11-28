import { ipv6_text_at, validate_bytes } from "./codec";
import { bounded_text } from "./engine_codec";
import { decode_proxy_association } from "./proxy_association_codec";
import { native_error } from "./result";
import type { TcpListenerOptions, TcpListenerSnapshot } from "./types";

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const header_bytes = 80;

function start_address(options?: TcpListenerOptions): Uint8Array {
    if (options === null || typeof options !== "object") {
        throw new TypeError("InvalidTcpListenerOptions");
    }
    return bounded_text(options.listen_address, 128);
}

export function encode_tcp_listener_command(
    operation: 48 | 49 | 50,
    session_id: number,
    options?: TcpListenerOptions
): Uint8Array {
    if (!Number.isInteger(session_id) || session_id < 1 || session_id > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
    if (operation !== 48 && operation !== 49 && operation !== 50) {
        throw new Error("InvalidEngineOperation");
    }
    if (operation !== 48 && options !== undefined) {
        throw new TypeError("InvalidTcpListenerOptions");
    }
    const address = operation === 48 ? start_address(options) : null;
    const bytes = new Uint8Array(40 + (address?.byteLength ?? 0));
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, operation, true);
    view.setUint32(12, address?.byteLength ?? 0, true);
    view.setUint32(36, session_id, true);
    if (address !== null) {
        bytes.set(address, 40);
    }
    return bytes;
}

function read_address(bytes: Uint8Array, view: DataView): string | null {
    const present = view.getUint32(8, true);
    const port = view.getUint32(16, true);
    const family = view.getUint32(20, true);
    const address = bytes.subarray(24, 40);
    if (present === 0) {
        if (port !== 0 || family !== 0 || address.some((byte) => byte !== 0)) {
            throw new Error("InvalidTcpListenerSnapshot");
        }
        return null;
    }
    if (present !== 1 || port < 1 || port > 65_535 || (family !== 4 && family !== 6)) {
        throw new Error("InvalidTcpListenerSnapshot");
    }
    if (family === 4) {
        if (address.subarray(4).some((byte) => byte !== 0)) {
            throw new Error("InvalidTcpListenerSnapshot");
        }
        return `${address.subarray(0, 4).join(".")}:${port}`;
    }
    return `[${ipv6_text_at(view, 24)}]:${port}`;
}

export function decode_tcp_listener_snapshot(bytes: Uint8Array): Readonly<{
    session_id: number;
    snapshot: TcpListenerSnapshot;
}> {
    validate_bytes(bytes, header_bytes + 128);
    if (bytes.length < header_bytes || decoder.decode(bytes.subarray(0, 4)) !== "ZTLC") {
        throw new Error("InvalidTcpListenerSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const session_id = view.getUint32(4, true);
    if (session_id === 0) {
        throw new Error("InvalidEngineSession");
    }
    const status = view.getUint32(12, true);
    const error_length = view.getUint32(64, true);
    const utp_relay = decode_proxy_association(view, 68);
    if (
        utp_relay === null ||
        error_length > 128 ||
        bytes.length !== header_bytes + error_length ||
        (status === 0) !== (error_length === 0)
    ) {
        throw new Error("InvalidTcpListenerSnapshot");
    }
    const bound_address = read_address(bytes, view);
    const connections_accepted = view.getBigUint64(40, true);
    const connections_routed = view.getBigUint64(48, true);
    const connections_rejected = view.getBigUint64(56, true);
    if (connections_routed + connections_rejected > connections_accepted) {
        throw new Error("InvalidTcpListenerSnapshot");
    }
    const error = status === 0 ? null : native_error(status, decoder.decode(bytes.subarray(80)));
    let phase: TcpListenerSnapshot["phase"] = "stopped";
    if (error !== null) {
        phase = "failed";
    } else if (bound_address !== null) {
        phase = "running";
    }
    return Object.freeze({
        session_id,
        snapshot: Object.freeze({
            bound_address,
            connections_accepted,
            connections_rejected,
            connections_routed,
            error,
            phase,
            utp_relay,
        }),
    });
}
