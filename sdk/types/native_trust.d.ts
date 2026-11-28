import type { ErrorCode } from "./result.d.ts";
import type { Engine } from "./types.d.ts";

export type NativeTlsTrust = Readonly<{
    source: "runtime-bundled";
    certificate_count: number;
    admitted_count: number;
    bundle_sha256: string;
    rejected: readonly Readonly<{ sha256: string; error: ErrorCode }>[];
}>;
export type NativeEngine = Engine & Readonly<{ tls_trust: NativeTlsTrust }>;
