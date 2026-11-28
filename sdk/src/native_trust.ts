import { createHash, X509Certificate } from "node:crypto";
import { rootCertificates } from "node:tls";
import { create_engine_with, wrap_engine } from "./engine";
import type { EngineCommand } from "./engine_codec";
import type { ErrorCode } from "./result";
import { tls_root_bytes_max } from "./tls_codec";
import { decode_trust, encode_trust } from "./trust_codec";
import type { Engine, EngineCapacity } from "./types";

export type NativeTlsTrust = Readonly<{
    source: "runtime-bundled";
    certificate_count: number;
    admitted_count: number;
    bundle_sha256: string;
    rejected: readonly Readonly<{ sha256: string; error: ErrorCode }>[];
}>;
export type NativeEngine = Engine & Readonly<{ tls_trust: NativeTlsTrust }>;

function bundled_roots(): Uint8Array {
    if (rootCertificates.length === 0 || rootCertificates.length > 256) {
        throw new Error("TooManyCertificates");
    }
    const roots: Uint8Array[] = [];
    let length = 0;
    for (const pem of rootCertificates) {
        const bytes = new X509Certificate(pem).raw;
        if (bytes.byteLength === 0 || bytes.byteLength > 16_384) {
            throw new Error("CertificateInputTooLarge");
        }
        length += bytes.byteLength;
        if (length > tls_root_bytes_max) {
            throw new Error("InputTooLarge");
        }
        roots.push(bytes);
    }
    return Buffer.concat(roots);
}

export async function create_native_engine_with(
    command: EngineCommand,
    capacity?: number | EngineCapacity
): Promise<NativeEngine> {
    const source = bundled_roots();
    let tls_trust: NativeTlsTrust | undefined;
    const backend = await create_engine_with(
        command,
        async (session_id) => {
            const inspected = await command(encode_trust(session_id, source), (bytes) =>
                decode_trust(bytes, source)
            );
            if (inspected.session_id !== session_id) {
                throw new Error("InvalidEngineSession");
            }
            const accepted: Uint8Array[] = [];
            const rejected: { sha256: string; error: ErrorCode }[] = [];
            for (const record of inspected.records) {
                const certificate = source.subarray(record.start, record.start + record.length);
                if (record.error) {
                    rejected.push(
                        Object.freeze({
                            error: record.error.code,
                            sha256: createHash("sha256").update(certificate).digest("hex"),
                        })
                    );
                } else {
                    accepted.push(certificate);
                }
            }
            if (accepted.length === 0) {
                throw new Error("TlsTrustRequired");
            }
            const roots = Buffer.concat(accepted);
            tls_trust = Object.freeze({
                admitted_count: accepted.length,
                bundle_sha256: createHash("sha256").update(roots).digest("hex"),
                certificate_count: inspected.records.length,
                rejected: Object.freeze(rejected),
                source: "runtime-bundled",
            });
            return roots;
        },
        capacity
    );
    if (!tls_trust) {
        throw new Error("InvalidNativeResult");
    }
    return Object.freeze({ ...wrap_engine(backend), tls_trust });
}
