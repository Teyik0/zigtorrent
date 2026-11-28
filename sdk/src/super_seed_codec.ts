import { validate_bytes } from "./codec";

export function encode_super_seed_mode(
    session: number,
    handle: number,
    enabled?: boolean
): Uint8Array {
    if (enabled !== undefined && typeof enabled !== "boolean") {
        throw new TypeError("InvalidSeedOptions");
    }
    const bytes = new Uint8Array(40);
    bytes.set([0x5a, 0x54, 0x45, 0x31]);
    const view = new DataView(bytes.buffer);
    view.setUint32(4, enabled === undefined ? 43 : 44, true);
    view.setUint32(8, handle, true);
    view.setUint32(12, enabled === true ? 1 : 0, true);
    view.setUint32(36, session, true);
    return bytes;
}

export function decode_super_seed_mode(bytes: Uint8Array): Readonly<{
    session_id: number;
    handle: number;
    enabled: boolean;
}> {
    validate_bytes(bytes, 16);
    if (
        bytes.length !== 16 ||
        bytes[0] !== 0x5a ||
        bytes[1] !== 0x54 ||
        bytes[2] !== 0x53 ||
        bytes[3] !== 0x4d
    ) {
        throw new Error("InvalidEngineSnapshot");
    }
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const enabled = view.getUint32(12, true);
    if (enabled > 1) {
        throw new Error("InvalidEngineSnapshot");
    }
    return {
        enabled: enabled === 1,
        handle: view.getUint32(8, true),
        session_id: view.getUint32(4, true),
    };
}
