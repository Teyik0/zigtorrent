import { validate_bytes } from "./codec";
import { native_error } from "./result";
import type { FilePolicySnapshot, FilePriorityOptions } from "./types";

const header_bytes = 104;
export const file_priorities_max = 65_536;
const all_bits = 2n ** 64n - 1n;

export function encode_file_policy_command(
    opcode: 21 | 22,
    session: number,
    handle: number,
    priorities?: readonly number[],
    options?: FilePriorityOptions
): Uint8Array {
    const first_last = options?.first_last;
    if (first_last !== undefined && typeof first_last !== "boolean") {
        throw new TypeError("InvalidFilePriority");
    }
    if (opcode === 22 && (priorities !== undefined || first_last !== undefined)) {
        throw new Error("InvalidEngineOperation");
    }
    const count = opcode === 22 ? 0 : priority_count(priorities);
    const bytes = new Uint8Array(40 + count);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, opcode, true);
    view.setUint32(8, handle, true);
    view.setUint32(24, first_last ? 1 : 0, true);
    view.setUint32(28, count, true);
    view.setUint32(36, session, true);
    for (let index = 0; index < count; index += 1) {
        const priority = priorities?.[index];
        if (
            typeof priority !== "number" ||
            !Number.isInteger(priority) ||
            priority < 0 ||
            priority > 7
        ) {
            throw new RangeError("InvalidFilePriority");
        }
        bytes[40 + index] = priority;
    }
    return bytes;
}

function priority_count(values: readonly number[] | undefined): number {
    if (!Array.isArray(values)) {
        throw new TypeError("FilePriorityCountMismatch");
    }
    const count = values.length;
    if (!Number.isInteger(count) || count < 1 || count > file_priorities_max) {
        throw new RangeError("FilePriorityCountMismatch");
    }
    return count;
}

function vector(bytes: Uint8Array): readonly number[] {
    const values = Array.from(bytes);
    for (const value of values) {
        if (value > 7) {
            throw new Error("InvalidFilePolicySnapshot");
        }
    }
    return Object.freeze(values);
}

function mask(values: readonly number[]): bigint {
    let bits = 0n;
    const inline = Math.min(values.length, 64);
    for (let index = 0; index < inline; index += 1) {
        if (values[index] !== 0) {
            bits += 2n ** BigInt(index);
        }
    }
    if (values.length <= 64) {
        return bits;
    }
    if (values.every((value) => value !== 0)) {
        return all_bits;
    }
    return bits === all_bits ? bits / 2n : bits;
}

export function decode_file_policy(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    policy: FilePolicySnapshot;
}> {
    validate_bytes(bytes, header_bytes + 2 * file_priorities_max);
    if (
        bytes.length < header_bytes ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x50 ||
        bytes[3] !== 0x31
    ) {
        throw new Error("InvalidFilePolicySnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const count = view.getUint32(12, true);
    const flags = view.getUint32(80, true);
    if (
        count < 1 ||
        count > file_priorities_max ||
        bytes.length !== header_bytes + count * 2 ||
        flags > 15
    ) {
        throw new Error("InvalidFilePolicySnapshot");
    }
    const policy = fields(view, flags, count, bytes);
    validate_policy(policy);
    return Object.freeze({
        handle: view.getUint32(8, true),
        policy,
        session_id: view.getUint32(4, true),
    });
}

function fields(
    view: DataView,
    flags: number,
    count: number,
    bytes: Uint8Array
): FilePolicySnapshot {
    const code = view.getUint32(84, true);
    return Object.freeze({
        applied_generation: view.getBigUint64(24, true),
        applied_priorities: vector(bytes.subarray(header_bytes + count)),
        applying: Math.floor(flags / 2) % 2 !== 0,
        completed_generation: view.getBigUint64(32, true),
        created_files: view.getBigUint64(88, true),
        error: code === 0 ? null : native_error(code, ""),
        file_count: count,
        first_last: Math.floor(flags / 4) % 2 !== 0,
        invalidated_pieces: view.getUint32(96, true),
        pending: flags % 2 !== 0,
        priorities: vector(bytes.subarray(header_bytes, header_bytes + count)),
        recovered_pieces: view.getUint32(100, true),
        requested_files: view.getBigUint64(48, true),
        requested_first_last: Math.floor(flags / 8) % 2 !== 0,
        requested_generation: view.getBigUint64(16, true),
        selected_files: view.getBigUint64(40, true),
        selected_piece_count: view.getUint32(72, true),
        target_bytes: view.getBigUint64(56, true),
        verified_selected_piece_count: view.getUint32(76, true),
        verified_target_bytes: view.getBigUint64(64, true),
    });
}

function validate_policy(policy: FilePolicySnapshot): void {
    if (
        policy.requested_generation < 1n ||
        policy.applied_generation < 1n ||
        policy.completed_generation > policy.applied_generation ||
        policy.applied_generation > policy.requested_generation ||
        policy.verified_target_bytes > policy.target_bytes ||
        policy.selected_piece_count > 65_536 ||
        policy.verified_selected_piece_count > policy.selected_piece_count ||
        policy.invalidated_pieces > 65_536 ||
        policy.recovered_pieces > 65_536 ||
        policy.requested_files !== mask(policy.priorities) ||
        policy.selected_files !== mask(policy.applied_priorities) ||
        policy.created_files >= 2n ** BigInt(Math.min(policy.file_count, 64)) ||
        (policy.applying && !policy.pending) ||
        (policy.pending && policy.requested_generation === policy.applied_generation) ||
        (policy.pending && policy.error !== null)
    ) {
        throw new Error("InvalidFilePolicySnapshot");
    }
}
