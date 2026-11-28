import { validate_bytes } from "./codec";
import { native_error, type SdkError } from "./result";
import { tls_root_bytes, tls_root_bytes_max } from "./tls_codec";

const roots_max = 256;
export type TrustRecord = Readonly<{ start: number; length: number; error: SdkError | null }>;
export type TrustInspection = Readonly<{ session_id: number; records: readonly TrustRecord[] }>;

export function encode_trust(session: number, roots: Uint8Array): Uint8Array {
    const root = tls_root_bytes(roots);
    const bytes = new Uint8Array(40 + root.byteLength);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, 37, true);
    view.setUint32(12, root.byteLength, true);
    view.setUint32(36, session, true);
    bytes.set(root, 40);
    return bytes;
}

export function decode_trust(bytes: Uint8Array, source: Uint8Array): TrustInspection {
    validate_bytes(bytes, 16 + 16 * roots_max);
    validate_bytes(source, tls_root_bytes_max);
    if (bytes.byteLength < 16 || new TextDecoder().decode(bytes.subarray(0, 4)) !== "ZTA1") {
        throw new Error("InvalidNativeResult");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const session_id = view.getUint32(4, true);
    const count = view.getUint32(8, true);
    if (
        session_id === 0 ||
        count === 0 ||
        count > roots_max ||
        view.getUint32(12, true) !== 16 ||
        bytes.byteLength !== 16 + 16 * count
    ) {
        throw new Error("InvalidNativeResult");
    }
    const records: TrustRecord[] = [];
    let expected_start = 0;
    for (let index = 0; index < count; index += 1) {
        const offset = 16 + 16 * index;
        const start = view.getUint32(offset, true);
        const length = view.getUint32(offset + 4, true);
        const status = view.getUint32(offset + 8, true);
        if (
            start !== expected_start ||
            length === 0 ||
            length > 16_384 ||
            start + length > source.byteLength ||
            view.getUint32(offset + 12, true) !== 0
        ) {
            throw new Error("InvalidNativeResult");
        }
        records.push(
            Object.freeze({ error: status === 0 ? null : native_error(status, ""), length, start })
        );
        expected_start += length;
    }
    if (expected_start !== source.byteLength) {
        throw new Error("InvalidNativeResult");
    }
    return Object.freeze({ records: Object.freeze(records), session_id });
}
