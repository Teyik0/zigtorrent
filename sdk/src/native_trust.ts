import { create_engine_with, wrap_engine } from "./engine";
import type { EngineCommand } from "./engine_codec";
import type { ErrorCode } from "./result";
import { type BundledTrust, decode_bundled_trust, encode_bundled_trust } from "./trust_codec";
import type { Engine, EngineCapacity } from "./types";

export type NativeTlsTrust = Readonly<{
    source: "addon-bundled";
    certificate_count: number;
    admitted_count: number;
    bundle_sha256: string;
    rejected: readonly Readonly<{ sha256: string; error: ErrorCode }>[];
}>;
export type NativeEngine = Engine & Readonly<{ tls_trust: NativeTlsTrust }>;

function trust_diagnostics(inspected: BundledTrust): NativeTlsTrust {
    const failures: ErrorCode[] = [];
    for (const record of inspected.records) {
        if (record.error) {
            failures.push(record.error.code);
        }
    }
    const admitted_count = inspected.records.length - failures.length;
    if (admitted_count === 0) {
        throw new Error("TlsTrustRequired");
    }
    const rejected = failures.map((error, index) =>
        Object.freeze({ error, sha256: inspected.rejected_sha256[index] ?? "" })
    );
    return Object.freeze({
        admitted_count,
        bundle_sha256: inspected.admitted_sha256,
        certificate_count: inspected.records.length,
        rejected: Object.freeze(rejected),
        source: "addon-bundled",
    });
}

export async function create_native_engine_with(
    command: EngineCommand,
    capacity?: number | EngineCapacity
): Promise<NativeEngine> {
    let tls_trust: NativeTlsTrust | undefined;
    const backend = await create_engine_with(
        command,
        async (session_id) => {
            const inspected = await command(encode_bundled_trust(session_id), decode_bundled_trust);
            if (inspected.session_id !== session_id) {
                throw new Error("InvalidEngineSession");
            }
            tls_trust = trust_diagnostics(inspected);
        },
        capacity
    );
    if (!tls_trust) {
        throw new Error("InvalidNativeResult");
    }
    return Object.freeze({ ...wrap_engine(backend), tls_trust });
}
