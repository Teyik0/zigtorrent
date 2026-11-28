import { validate_bytes } from "./codec";
import type { SdkError } from "./result";
import { native_error } from "./result";
import type { NatPmpMapping, NatPmpOptions, NatPmpSnapshot } from "./types";

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const phases = ["stopped", "mapping", "mapped", "failed"] as const;
const header_bytes = 128;
const ipv4_component = /^(?:0|[1-9][0-9]{0,2})$/u;
const port_component = /^(?:0|[1-9][0-9]{0,4})$/u;

function integer(value: number, maximum: number, minimum = 0): number {
    if (!Number.isInteger(value) || value < minimum || value > maximum) {
        throw new TypeError("InvalidNatPmpOptions");
    }
    return value;
}

function endpoint(value: string, gateway: boolean): Uint8Array {
    if (typeof value !== "string" || value.length > 128) {
        throw new TypeError("InvalidNatPmpOptions");
    }
    const parts = value.split(":");
    const host = parts[0]?.split(".") ?? [];
    const port = parts[1] ?? "";
    if (
        parts.length !== 2 ||
        host.length !== 4 ||
        host.some((part) => !ipv4_component.test(part) || Number(part) > 255) ||
        !port_component.test(port) ||
        Number(port) > 65_535 ||
        (gateway && (Number(port) === 0 || Number(host[0]) === 0)) ||
        (Number(host[0]) === 0 && host.some((part) => part !== "0")) ||
        Number(host[0]) >= 224
    ) {
        throw new TypeError("InvalidNatPmpOptions");
    }
    return encoder.encode(value);
}

export function encode_natpmp_command(
    operation: 52 | 53 | 54,
    session_id: number,
    options?: NatPmpOptions
): Uint8Array {
    if (!Number.isInteger(session_id) || session_id < 1 || session_id > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
    if (operation !== 52 && operation !== 53 && operation !== 54) {
        throw new Error("InvalidEngineOperation");
    }
    if (operation !== 52 && options !== undefined) {
        throw new TypeError("InvalidNatPmpOptions");
    }
    let gateway: Uint8Array = new Uint8Array();
    let local: Uint8Array = new Uint8Array();
    let tcp = 0;
    let udp = 0;
    let lifetime = 0;
    if (operation === 52) {
        if (options === null || typeof options !== "object" || Array.isArray(options)) {
            throw new TypeError("InvalidNatPmpOptions");
        }
        gateway = endpoint(options.gateway, true);
        local = endpoint(options.local_address ?? "0.0.0.0:0", false);
        tcp = integer(options.tcp_port ?? 0, 65_535);
        udp = integer(options.udp_port ?? 0, 65_535);
        lifetime = integer(options.lifetime_seconds ?? 7200, 0xff_ff_ff_ff, 1);
        if (tcp === 0 && udp === 0) {
            throw new TypeError("InvalidNatPmpOptions");
        }
    }
    const bytes = new Uint8Array(40 + gateway.length + local.length);
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    for (const [offset, value] of [
        [4, operation],
        [12, gateway.length],
        [16, local.length],
        [20, tcp],
        [24, udp],
        [28, lifetime],
        [36, session_id],
    ] as const) {
        view.setUint32(offset, value, true);
    }
    bytes.set(gateway, 40);
    bytes.set(local, 40 + gateway.length);
    return bytes;
}

function read_failure(bytes: Uint8Array, view: DataView, index: number, cursor: number) {
    const code = view.getUint32(64 + index * 8, true);
    const length = view.getUint32(68 + index * 8, true);
    if (length > 128 || cursor + length > bytes.length || (code === 0) !== (length === 0)) {
        throw new Error("InvalidNatPmpSnapshot");
    }
    let error: SdkError | null = null;
    if (code !== 0) {
        const text = decoder.decode(bytes.subarray(cursor, cursor + length));
        if (text.includes("\0")) {
            throw new Error("InvalidNatPmpSnapshot");
        }
        error = native_error(code, text);
    }
    return { error, next: cursor + length };
}

function read_mapping(view: DataView, index: number): NatPmpMapping | null {
    const offset = 80 + index * 24;
    const present = view.getUint32(offset, true);
    const internal_port = view.getUint32(offset + 4, true);
    const external_port = view.getUint32(offset + 8, true);
    const reserved = view.getUint32(offset + 12, true);
    const expiry = view.getBigInt64(offset + 16, true);
    if (present > 1 || reserved !== 0 || expiry < 0n) {
        throw new Error("InvalidNatPmpSnapshot");
    }
    if (present === 0) {
        if (internal_port !== 0 || external_port !== 0 || expiry !== 0n) {
            throw new Error("InvalidNatPmpSnapshot");
        }
        return null;
    }
    if (
        internal_port === 0 ||
        external_port === 0 ||
        internal_port > 65_535 ||
        external_port > 65_535
    ) {
        throw new Error("InvalidNatPmpSnapshot");
    }
    return Object.freeze({
        expires_at_boot_ms: expiry,
        external_port,
        internal_port,
        protocol: index === 0 ? "udp" : "tcp",
    });
}

export function decode_natpmp_snapshot(bytes: Uint8Array): Readonly<{
    session_id: number;
    snapshot: NatPmpSnapshot;
}> {
    validate_bytes(bytes, header_bytes + 256);
    if (bytes.length < header_bytes || decoder.decode(bytes.subarray(0, 4)) !== "ZTNP") {
        throw new Error("InvalidNatPmpSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const session_id = view.getUint32(4, true);
    const phase = phases[view.getUint32(8, true)];
    const external = view.getUint32(12, true);
    const gateway = view.getUint32(20, true);
    const cleanup_gateway = view.getUint32(24, true);
    if (
        session_id === 0 ||
        !phase ||
        external > 1 ||
        gateway > 65_536 ||
        cleanup_gateway > 65_536 ||
        view.getUint32(28, true) !== 0 ||
        (external === 0 && bytes.subarray(16, 20).some((value) => value !== 0))
    ) {
        throw new Error("InvalidNatPmpSnapshot");
    }
    const failure = read_failure(bytes, view, 0, header_bytes);
    const cleanup = read_failure(bytes, view, 1, failure.next);
    if (cleanup.next !== bytes.length || (phase === "failed" && failure.error === null)) {
        throw new Error("InvalidNatPmpSnapshot");
    }
    const mappings = [read_mapping(view, 0), read_mapping(view, 1)].filter(
        (value): value is NatPmpMapping => value !== null
    );
    if (
        (phase === "stopped" && external !== 0) ||
        ((phase === "stopped" || phase === "failed") && mappings.length !== 0) ||
        (phase === "mapped" && (external === 0 || mappings.length === 0)) ||
        (mappings.length !== 0 && external === 0)
    ) {
        throw new Error("InvalidNatPmpSnapshot");
    }
    return Object.freeze({
        session_id,
        snapshot: Object.freeze({
            cleanup_error: cleanup.error,
            cleanup_gateway_result: cleanup_gateway === 65_536 ? null : cleanup_gateway,
            error: failure.error,
            external_address: external === 0 ? null : Array.from(bytes.subarray(16, 20)).join("."),
            gateway_result: gateway === 65_536 ? null : gateway,
            mappings: Object.freeze(mappings),
            packets_ignored: view.getBigUint64(48, true),
            packets_received: view.getBigUint64(40, true),
            phase,
            requests_sent: view.getBigUint64(32, true),
            restarts: view.getBigUint64(56, true),
        }),
    });
}
