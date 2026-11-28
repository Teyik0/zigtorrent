import { validated_bytes_length } from "./codec";

export const tls_root_bytes_max = 262_144;

export function tls_root_bytes(value: Uint8Array | undefined, fallback?: Uint8Array): Uint8Array {
    const root = value === undefined ? fallback : value;
    if (root === undefined) {
        return new Uint8Array();
    }
    const length = validated_bytes_length(root, tls_root_bytes_max);
    if (length === 0) {
        throw new Error("TlsTrustRequired");
    }
    return root;
}
