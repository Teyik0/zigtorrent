import { validate_bytes } from "./codec";
import type { AvailabilitySnapshot } from "./types";

function invalid(): never {
    throw new Error("InvalidEngineSnapshot");
}

function population(bytes: Uint8Array, piece_count: number): number {
    const remainder = piece_count % 8;
    if (remainder !== 0 && (bytes.at(-1) ?? 0) % 2 ** (8 - remainder) !== 0) {
        invalid();
    }
    let count = 0;
    for (const byte of bytes) {
        let value = byte;
        while (value !== 0) {
            count += value % 2;
            value = Math.floor(value / 2);
        }
    }
    return count;
}

export function decode_availability(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    availability: AvailabilitySnapshot;
}> {
    validate_bytes(bytes, 8240);
    if (
        bytes.byteLength < 48 ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x41 ||
        bytes[3] !== 0x31
    ) {
        invalid();
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const format = view.getUint32(12, true);
    const count = view.getUint32(16, true);
    const length = view.getUint32(20, true);
    const verified_count = view.getUint32(24, true);
    const flags = view.getUint32(28, true);
    const total = view.getBigUint64(32, true);
    const verified = view.getBigUint64(40, true);
    const session_id = view.getUint32(4, true);
    const handle = view.getUint32(8, true);
    if (
        format > 1 ||
        count > 65_536 ||
        length !== Math.ceil(count / 8) ||
        bytes.byteLength !== 48 + length ||
        flags > 1 ||
        verified_count > count ||
        verified > total
    ) {
        invalid();
    }
    if (
        session_id === 0 ||
        handle === 0 ||
        handle === 0xff_ff_ff_ff ||
        (count === 0) !== (total === 0n) ||
        (verified_count === 0) !== (verified === 0n) ||
        (verified_count === count) !== (verified === total)
    ) {
        invalid();
    }
    const bits = bytes.subarray(48);
    if (population(bits, count) !== verified_count) {
        invalid();
    }
    const availability: AvailabilitySnapshot = Object.freeze({
        format: format === 0 ? "v1" : "v2_native",
        piece_bits: new Uint8Array(bits),
        piece_count: count,
        storage_ready: flags === 1,
        total_bytes: total,
        verified_bytes: verified,
        verified_piece_count: verified_count,
    });
    return Object.freeze({
        availability,
        handle,
        session_id,
    });
}
