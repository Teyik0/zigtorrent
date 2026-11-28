import { ipv6_text_at, validate_bytes } from "./codec";
import { bounded_text } from "./engine_codec";
import { decode_proxy_association } from "./proxy_association_codec";
import { native_error } from "./result";
import type { DhtListenerOptions, DhtListenerSnapshot } from "./types";

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const phases = ["stopped", "starting", "listening", "stopping", "failed"] as const;
const header_bytes = 288;
const proxy_offset = 272;
const routing_nodes_max = 2576;
const torrents_max = 64;
const counters = [
    "received",
    "sent",
    "received_bytes",
    "sent_bytes",
    "truncated",
    "protocol_dropped",
    "amplification_dropped",
    "network_errors",
    "quota_admitted",
    "quota_global_denied",
    "quota_source_denied",
    "quota_sources_full",
    "routing_sent",
    "routing_sent_bytes",
    "routing_responses",
    "routing_ignored",
    "routing_verified",
    "routing_failed",
    "routing_requests",
    "routing_capacity_denied",
] as const;

type ListenerResult = Readonly<{ session_id: number; snapshot: DhtListenerSnapshot }>;

function start_fields(options: DhtListenerOptions | undefined): readonly Uint8Array[] {
    if (options === null || typeof options !== "object") {
        throw new TypeError("InvalidDhtListenerOptions");
    }
    validate_public_options(options);
    return [
        bounded_text(options.listen_address, 128),
        options.bootstrap === undefined ? new Uint8Array() : bounded_text(options.bootstrap, 128),
        options.listen_address_ip6 === undefined
            ? new Uint8Array()
            : bounded_text(options.listen_address_ip6, 128),
        options.public_bootstrap === undefined
            ? new Uint8Array()
            : bounded_text(options.public_bootstrap.resolver, 128),
        options.public_address === undefined
            ? new Uint8Array()
            : bounded_text(options.public_address, 128),
    ];
}

function validate_public_options(options: DhtListenerOptions): void {
    if (options.read_only !== undefined && typeof options.read_only !== "boolean") {
        throw new TypeError("InvalidDhtListenerOptions");
    }
    const bootstrap = options.public_bootstrap;
    if (bootstrap === undefined) {
        return;
    }
    if (bootstrap === null || typeof bootstrap !== "object") {
        throw new TypeError("InvalidDhtListenerOptions");
    }
    const timeout = bootstrap.timeout_ms === undefined ? 1000 : bootstrap.timeout_ms;
    if (!Number.isInteger(timeout) || timeout < 1 || timeout > 1000) {
        throw new TypeError("InvalidDhtListenerOptions");
    }
}

export function encode_dht_listener_command(
    operation: 18 | 19 | 20,
    session_id: number,
    options?: DhtListenerOptions
): Uint8Array {
    if (!Number.isInteger(session_id) || session_id < 1 || session_id > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
    if (operation !== 18 && operation !== 19 && operation !== 20) {
        throw new Error("InvalidEngineOperation");
    }
    if (operation !== 18 && options !== undefined) {
        throw new TypeError("InvalidDhtListenerOptions");
    }
    const fields = operation === 18 ? start_fields(options) : [];
    const bytes = new Uint8Array(40 + fields.reduce((sum, field) => sum + field.byteLength, 0));
    const view = new DataView(bytes.buffer);
    bytes.set(encoder.encode("ZTE1"));
    view.setUint32(4, operation, true);
    view.setUint32(36, session_id, true);
    if (operation === 18) {
        view.setUint32(8, options?.read_only === true ? 1 : 0, true);
        view.setUint32(
            32,
            options?.public_bootstrap?.timeout_ms ??
                (options?.public_bootstrap === undefined ? 0 : 1000),
            true
        );
    }
    let offset = 40;
    for (const [index, field] of fields.entries()) {
        view.setUint32(12 + index * 4, field.byteLength, true);
        bytes.set(field, offset);
        offset += field.byteLength;
    }
    return bytes;
}

function read_address(
    bytes: Uint8Array,
    view: DataView,
    offset: number,
    present: boolean
): string | null {
    const port = view.getUint32(offset, true);
    const family = view.getUint32(offset + 4, true);
    const address = bytes.subarray(offset + 8, offset + 24);
    if (!present) {
        if (port !== 0 || family !== 0 || address.some((byte) => byte !== 0)) {
            throw new Error("InvalidEngineSnapshot");
        }
        return null;
    }
    if (port < 1 || port > 65_535 || (family !== 4 && family !== 6)) {
        throw new Error("InvalidEngineSnapshot");
    }
    if (family === 4) {
        if (address.subarray(4).some((byte) => byte !== 0)) {
            throw new Error("InvalidEngineSnapshot");
        }
        return `${address.subarray(0, 4).join(".")}:${port}`;
    }
    return `[${ipv6_text_at(view, offset + 8)}]:${port}`;
}

function read_counters(view: DataView): Pick<DhtListenerSnapshot, (typeof counters)[number]> {
    const result = Object.fromEntries(
        counters.map((name, index) => [name, view.getBigUint64(88 + index * 8, true)])
    );
    return result as Pick<DhtListenerSnapshot, (typeof counters)[number]>;
}

export function decode_dht_listener_snapshot(bytes: Uint8Array): ListenerResult {
    validate_bytes(bytes, header_bytes + 128);
    if (bytes.byteLength < header_bytes || decoder.decode(bytes.subarray(0, 4)) !== "ZTD1") {
        throw new Error("InvalidEngineHeader");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const session_id = view.getUint32(4, true);
    if (session_id === 0) {
        throw new Error("InvalidEngineSession");
    }
    const phase = phases[view.getUint32(8, true)];
    const flags = view.getUint32(12, true);
    const status = view.getUint32(60, true);
    const error_length = view.getUint32(64, true);
    const routing_nodes = view.getUint32(68, true);
    const queued = view.getUint32(72, true);
    const active = view.getUint32(76, true);
    const torrents = view.getUint32(80, true);
    const association = decode_proxy_association(view, proxy_offset);
    if (
        association === null ||
        view.getUint32(proxy_offset + 12, true) !== 0 ||
        !phase ||
        flags > 3 ||
        error_length > 128 ||
        bytes.byteLength !== header_bytes + error_length ||
        view.getUint32(84, true) !== 0 ||
        routing_nodes > routing_nodes_max ||
        queued > 64 ||
        active > 3 ||
        queued + active > 64 ||
        torrents > torrents_max ||
        (status === 0) !== (error_length === 0) ||
        (phase === "failed") !== (status !== 0)
    ) {
        throw new Error("InvalidEngineSnapshot");
    }
    const bound_address = read_address(bytes, view, 16, flags % 2 !== 0);
    const bound_address_ip6 = read_address(bytes, view, 248, flags >= 2);
    if (phase === "listening" && bound_address === null) {
        throw new Error("InvalidEngineSnapshot");
    }
    if (bound_address_ip6 !== null && !bound_address_ip6.startsWith("[")) {
        throw new Error("InvalidEngineSnapshot");
    }
    const node_id = Array.from(bytes.subarray(40, 60), (byte) =>
        byte.toString(16).padStart(2, "0")
    ).join("");
    const message = decoder.decode(bytes.subarray(header_bytes));
    const snapshot: DhtListenerSnapshot = Object.freeze({
        ...read_counters(view),
        ...association,
        active,
        bound_address,
        bound_address_ip6,
        error: status === 0 ? null : native_error(status, message),
        node_id,
        phase,
        queued,
        routing_nodes,
        torrents,
    });
    return Object.freeze({ session_id, snapshot });
}
