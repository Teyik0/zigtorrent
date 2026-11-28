import type { NativeEngine } from "./native_trust.d.ts";
import type { Result } from "./result.d.ts";
import type { EngineCapacity, Inspector } from "./types.d.ts";

export type { AvailabilitySnapshot, CreateTorrentOptions, FilePathMapping } from "./types.d.ts";

export declare function create_bun_inspector(library_path?: string | URL): Result<Inspector>;
export declare function create_bun_engine(
    library_path?: string | URL,
    capacity?: number | EngineCapacity
): Promise<Result<NativeEngine>>;

export type { NativeEngine, NativeTlsTrust } from "./native_trust.d.ts";
export type { RateLimits, TcpListenerOptions, TcpListenerSnapshot } from "./types.d.ts";
