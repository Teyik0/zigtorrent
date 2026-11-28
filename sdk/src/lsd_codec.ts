import { validate_bytes } from "./codec";
import { bounded_text } from "./engine_codec";
import { native_error } from "./result";
import type { LsdOptions, LsdSnapshot } from "./types";

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const phases = ["stopped", "running", "disabled", "failed"] as const;
const counters = [
    "received_packets",
    "malformed_packets",
    "sent_packets",
    "failed_sends",
    "delivered_contacts",
    "dropped_contacts",
    "poll_cycles",
] as const;
const header_bytes = 112;

function interfaces(options: LsdOptions | null = {}): readonly Uint8Array[] {
    if (
        options === null ||
        typeof options !== "object" ||
        (options.enabled !== undefined && typeof options.enabled !== "boolean") ||
        (options.interfaces !== undefined && !Array.isArray(options.interfaces)) ||
        (options.interfaces?.length ?? 0) > 16
    ) {
        throw new TypeError("InvalidLsdOptions");
    }
    return (options.interfaces ?? []).map((value) => {
        if (value === null || typeof value !== "object") {
            throw new TypeError("InvalidLsdInterface");
        }
        const text = bounded_text(value.listen_address, 128);
        const ipv6 = value.listen_address.startsWith("[");
        const index = value.interface_index ?? 0;
        if (
            !Number.isInteger(value.prefix_bits) ||
            value.prefix_bits < 1 ||
            value.prefix_bits > (ipv6 ? 128 : 32) ||
            !Number.isInteger(index) ||
            index < 0 ||
            index > 0xff_ff_ff_ff ||
            (ipv6 ? index === 0 : index !== 0) ||
            value.listen_address.includes("%")
        ) {
            throw new TypeError("InvalidLsdNetwork");
        }
        const bytes = new Uint8Array(16 + text.length);
        const view = new DataView(bytes.buffer);
        view.setUint32(0, text.length, true);
        view.setUint32(4, value.prefix_bits, true);
        view.setUint32(8, index, true);
        bytes.set(text, 16);
        return bytes;
    });
}

export function encode_lsd_command(
    operation: 45 | 46 | 47,
    session_id: number,
    options?: LsdOptions
): Uint8Array {
    if (!Number.isInteger(session_id) || session_id < 1 || session_id > 0xff_ff_ff_ff) {
        throw new Error("InvalidEngineSession");
    }
    if (operation !== 45 && operation !== 46 && operation !== 47) {
        throw new Error("InvalidEngineOperation");
    }
    if (operation !== 45 && options !== undefined) {
        throw new TypeError("InvalidLsdOptions");
    }
    const fields = operation === 45 ? interfaces(options) : [];
    const bytes = new Uint8Array(40 + fields.reduce((sum, field) => sum + field.length, 0));
    bytes.set(encoder.encode("ZTE1"));
    const view = new DataView(bytes.buffer);
    view.setUint32(4, operation, true);
    view.setUint32(12, operation === 45 && options?.enabled !== false ? 1 : 0, true);
    view.setUint32(16, fields.length, true);
    view.setUint32(36, session_id, true);
    let cursor = 40;
    for (const field of fields) {
        bytes.set(field, cursor);
        cursor += field.length;
    }
    return bytes;
}

export function decode_lsd_snapshot(bytes: Uint8Array): Readonly<{
    session_id: number;
    snapshot: LsdSnapshot;
}> {
    validate_bytes(bytes, header_bytes + 384);
    if (bytes.length < header_bytes || decoder.decode(bytes.subarray(0, 4)) !== "ZTLD") {
        throw new Error("InvalidLsdSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const session_id = view.getUint32(4, true);
    if (session_id === 0) {
        throw new Error("InvalidEngineSession");
    }
    const phase = phases[view.getUint32(8, true)];
    const interfaces_active = view.getUint32(12, true);
    if (
        phase === undefined ||
        interfaces_active > 16 ||
        (phase === "running" ? interfaces_active === 0 : interfaces_active !== 0) ||
        [28, 100, 104, 108].some((offset) => view.getUint32(offset, true) !== 0)
    ) {
        throw new Error("InvalidLsdSnapshot");
    }
    let cursor = header_bytes;
    const failures = [0, 1, 2].map((index) => {
        const code = view.getUint32(16 + index * 4, true);
        const length = view.getUint32(88 + index * 4, true);
        if (length > 128 || cursor + length > bytes.length || (code === 0) !== (length === 0)) {
            throw new Error("InvalidLsdSnapshot");
        }
        const text = decoder.decode(bytes.subarray(cursor, cursor + length));
        cursor += length;
        return code === 0 ? null : native_error(code, text);
    });
    if (cursor !== bytes.length || (phase === "failed") !== (failures[0] !== null)) {
        throw new Error("InvalidLsdSnapshot");
    }
    const values = Object.fromEntries(
        counters.map((name, index) => [name, view.getBigUint64(32 + index * 8, true)])
    ) as Pick<LsdSnapshot, (typeof counters)[number]>;
    return Object.freeze({
        session_id,
        snapshot: Object.freeze({
            ...values,
            error: failures[0] ?? null,
            interfaces_active,
            last_peer_error: failures[2] ?? null,
            last_send_error: failures[1] ?? null,
            phase,
        }),
    });
}
