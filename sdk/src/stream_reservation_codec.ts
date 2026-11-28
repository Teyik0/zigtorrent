import { validate_bytes } from "./codec";
import { native_error } from "./result";
import type {
    ReadFenceSnapshot,
    ReservedRead,
    ReserveRange,
    StreamReservationSnapshot,
} from "./types";

const u64_max = 2n ** 64n - 1n;
const reservation_status = ["pending", "active", "released", "expired", "failed"] as const;
const fence_status = ["pending", "ready", "cancelled", "failed"] as const;
export const stream_readers_max = 64;
export const stream_fences_max = 255;
const stream_files_max = 65_536;

function integer(value: unknown, maximum: number, name: string, minimum = 0): number {
    if (
        typeof value !== "number" ||
        !Number.isInteger(value) ||
        value < minimum ||
        value > maximum
    ) {
        throw new RangeError(name);
    }
    return value;
}

function unsigned(value: unknown, name: string, minimum = 0n): bigint {
    if (typeof value !== "bigint" || value < minimum || value > u64_max) {
        throw new RangeError(name);
    }
    return value;
}

function object(value: unknown): asserts value is Record<string, unknown> {
    if (typeof value !== "object" || value === null) {
        throw new TypeError("InvalidRange");
    }
}

function token(value: unknown, capacity: number, name: string): bigint {
    const result = unsigned(value, name, 1n);
    const slot = Number(result % 256n);
    if (result < 256n || slot < 1 || slot > capacity) {
        throw new RangeError(name);
    }
    return result;
}

function command(opcode: number, session: number, handle: number, length: number): Uint8Array {
    integer(session, 0xff_ff_ff_ff, "InvalidEngineSession", 1);
    integer(handle, 0xff_ff_ff_fe, "InvalidHandle", 1);
    const bytes = new Uint8Array(length);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, opcode, true);
    view.setUint32(8, handle, true);
    view.setUint32(36, session, true);
    return bytes;
}

export function encode_reserve_range(
    session: number,
    handle: number,
    range: ReserveRange
): Uint8Array {
    object(range);
    const { file_index, offset_bytes, length_bytes, lookahead_bytes, ttl_ms } = range;
    const file = integer(file_index, stream_files_max - 1, "InvalidFileIndex");
    const offset = unsigned(offset_bytes, "InvalidRange");
    const length = unsigned(length_bytes, "InvalidRange", 1n);
    if (length > u64_max - offset) {
        throw new RangeError("InvalidRange");
    }
    const ahead = integer(
        lookahead_bytes === undefined ? 16_777_216 : lookahead_bytes,
        16_777_216,
        "InvalidRange"
    );
    const lifetime = integer(ttl_ms === undefined ? 30_000 : ttl_ms, 300_000, "InvalidTimeout", 1);
    const bytes = command(23, session, handle, 48);
    const view = new DataView(bytes.buffer);
    view.setUint32(12, file, true);
    view.setBigUint64(16, offset, true);
    view.setBigUint64(24, length, true);
    view.setUint32(32, ahead, true);
    view.setUint32(40, lifetime, true);
    return bytes;
}

export function encode_reservation_token(
    opcode: 24 | 25 | 26 | 27,
    session: number,
    handle: number,
    value: bigint
): Uint8Array {
    const bytes = command(opcode, session, handle, 48);
    const name = opcode === 27 ? "InvalidStreamFence" : "InvalidStreamReservation";
    new DataView(bytes.buffer).setBigUint64(
        16,
        token(value, opcode === 27 ? stream_fences_max : stream_readers_max, name),
        true
    );
    return bytes;
}

export function encode_reserved_read(
    session: number,
    handle: number,
    range: ReservedRead
): Uint8Array {
    object(range);
    const { reservation, fence, offset_bytes, length_bytes } = range;
    const owner = token(reservation, stream_readers_max, "InvalidStreamReservation");
    const ticket = token(fence, stream_fences_max, "InvalidStreamFence");
    const offset = unsigned(offset_bytes, "InvalidRange");
    const length = unsigned(length_bytes, "InvalidReadLength", 1n);
    if (length > 65_536n) {
        throw new RangeError("InvalidReadLength");
    }
    if (length > u64_max - offset) {
        throw new RangeError("InvalidRange");
    }
    const bytes = command(28, session, handle, 64);
    const view = new DataView(bytes.buffer);
    view.setBigUint64(16, owner, true);
    view.setBigUint64(24, ticket, true);
    view.setBigUint64(48, offset, true);
    view.setBigUint64(56, length, true);
    return bytes;
}

function packet(bytes: Uint8Array, magic: string, length: number): DataView {
    validate_bytes(bytes, length);
    if (bytes.byteLength !== length || String.fromCharCode(...bytes.subarray(0, 4)) !== magic) {
        throw new Error("InvalidNativeResult");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    integer(view.getUint32(4, true), 0xff_ff_ff_ff, "InvalidEngineSession", 1);
    integer(view.getUint32(8, true), 0xff_ff_ff_fe, "InvalidHandle", 1);
    return view;
}

export function decode_reservation(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    reservation: StreamReservationSnapshot;
}> {
    const view = packet(bytes, "ZRS1", 96);
    const status = reservation_status[view.getUint32(80, true)];
    const code = view.getUint32(84, true);
    const revision = view.getBigUint64(24, true);
    const applied = view.getBigUint64(32, true);
    const offset = view.getBigUint64(48, true);
    const length = view.getBigUint64(56, true);
    const first = view.getUint32(64, true);
    const end = view.getUint32(68, true);
    const urgent_first = view.getUint32(72, true);
    const urgent_end = view.getUint32(76, true);
    if (
        !status ||
        view.getBigUint64(88, true) !== 0n ||
        revision === 0n ||
        (status === "pending" && applied !== 0n) ||
        (status === "active" && applied === 0n) ||
        (applied !== 0n && applied < revision) ||
        (status === "failed" && code === 0) ||
        ((status === "pending" || status === "active") && code !== 0) ||
        view.getBigInt64(40, true) <= 0n ||
        view.getUint32(12, true) >= 64 ||
        length === 0n ||
        length > u64_max - offset ||
        first >= end ||
        urgent_first > first ||
        end > urgent_end ||
        urgent_end > 65_536
    ) {
        throw new Error("InvalidNativeResult");
    }
    return Object.freeze({
        handle: view.getUint32(8, true),
        reservation: Object.freeze({
            applied_revision: applied,
            error: code === 0 ? null : native_error(code, ""),
            expires_ms: view.getBigInt64(40, true),
            file_index: view.getUint32(12, true),
            length_bytes: length,
            offset_bytes: offset,
            required_end_piece: end,
            required_first_piece: first,
            revision,
            status,
            token: token(
                view.getBigUint64(16, true),
                stream_readers_max,
                "InvalidStreamReservation"
            ),
            urgent_end_piece: urgent_end,
            urgent_first_piece: urgent_first,
        }),
        session_id: view.getUint32(4, true),
    });
}

export function decode_read_fence(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    fence: ReadFenceSnapshot;
}> {
    const view = packet(bytes, "ZRF1", 48);
    const status = fence_status[view.getUint32(12, true)];
    const code = view.getUint32(40, true);
    const revision = view.getBigUint64(32, true);
    if (
        !status ||
        view.getUint32(44, true) !== 0 ||
        revision === 0n ||
        (status === "failed") !== (code !== 0)
    ) {
        throw new Error("InvalidNativeResult");
    }
    return Object.freeze({
        fence: Object.freeze({
            error: code === 0 ? null : native_error(code, ""),
            owner_reservation: token(
                view.getBigUint64(24, true),
                stream_readers_max,
                "InvalidStreamReservation"
            ),
            revision,
            status,
            ticket: token(view.getBigUint64(16, true), stream_fences_max, "InvalidStreamFence"),
        }),
        handle: view.getUint32(8, true),
        session_id: view.getUint32(4, true),
    });
}

export function decode_release(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    released: boolean;
}> {
    const view = packet(bytes, "ZRR1", 16);
    const value = view.getUint32(12, true);
    if (value > 1) {
        throw new Error("InvalidNativeResult");
    }
    return Object.freeze({
        handle: view.getUint32(8, true),
        released: value === 1,
        session_id: view.getUint32(4, true),
    });
}
