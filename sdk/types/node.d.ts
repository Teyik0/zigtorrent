import type { NativeEngine } from "./native_trust.d.ts";
import type { Result } from "./result.d.ts";
import type { EngineCapacity, Inspector } from "./types.d.ts";

export declare function create_native_inspector(addon_path?: string): Result<Inspector>;
export declare function create_native_engine(
    addon_path?: string,
    capacity?: number | EngineCapacity
): Promise<Result<NativeEngine>>;

export type { NativeEngine, NativeTlsTrust } from "./native_trust.d.ts";
export type {
    AvailabilitySnapshot,
    CheckQueuePosition,
    ChokingOptions,
    CreateTorrentOptions,
    DhtGetItemOptions,
    DhtItem,
    DhtItemSigning,
    DhtListenerOptions,
    DhtListenerSnapshot,
    DhtPutItemOptions,
    DhtPutResult,
    DhtRequestOptions,
    DhtSampleOptions,
    DhtSamples,
    DhtScrapeEstimate,
    DhtScrapeOptions,
    EncryptionLevel,
    EncryptionPolicy,
    FilePathMapping,
    IpFilterRule,
    IpFilterSnapshot,
    NatPmpMapping,
    NatPmpOptions,
    NatPmpSnapshot,
    PeerClassInfo,
    PeerClassName,
    PeerClassOptions,
    PortFilterRule,
    PortMappingEntry,
    PortMappingOptions,
    PortMappingPhase,
    PortMappingProviderStatus,
    PortMappingSnapshot,
    PortMappingStrategy,
    ProxyType,
    RateLimits,
    SessionSettings,
    SwarmOptions,
    TcpListenerOptions,
    TcpListenerSnapshot,
    TrackerOptions,
} from "./types.d.ts";
