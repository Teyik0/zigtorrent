import {
    decode_metadata as decode_metadata_raw,
    validate_source as validate_source_raw,
} from "./codec";
import { torrent_update_poll_interval_ms as poll_interval_raw } from "./feeds";
import type { Result } from "./result";
import { capture } from "./result";
import type {
    Engine,
    EngineCapacity,
    EngineOptions,
    Inspector,
    InspectorOptions,
    TorrentMetadata,
    TorrentUpdatePollOptions,
} from "./types";
import { create_wasm_inspector } from "./wasm/index";

export { alert_mask } from "./alerts_codec";

export type {
    ErrorCode,
    HandleError,
    MetadataError,
    PriorityError,
    ReadError,
    Result,
    ResumeError,
    SdkError,
    SeedError,
    StartError,
} from "./result";

export function decode_metadata(source: Uint8Array, encoded: Uint8Array): Result<TorrentMetadata> {
    return capture(() => decode_metadata_raw(source, encoded));
}

export function validate_source(source: Uint8Array): Result<void> {
    return capture(() => validate_source_raw(source));
}

export function torrent_update_poll_interval_ms(
    options?: TorrentUpdatePollOptions
): Result<number> {
    return capture(() => poll_interval_raw(options));
}
export type {
    Alert,
    AlertBatch,
    AlertCategory,
    AlertEndpoint,
    AlertListener,
    AlertListenerOptions,
    AlertListeners,
    AlertOf,
    AlertPayloads,
    AlertStreamOptions,
    AlertType,
    AnnounceEvent,
    BlockReason,
    ConnectionType,
    DhtStats,
    PeerFlag,
    PeerInfo,
    PeerSource,
    PerformanceWarning,
    PortmapProtocol,
    PortmapTransport,
    QueueStatus,
    SessionCounter,
    SessionStats,
    SocketType,
    TorrentState,
    TorrentStateUpdate,
    TorrentStatus,
} from "./alert_types";
export type {
    AddedMagnet,
    AddMagnetOptions,
    AddTrackerOptions,
    AnnounceEntry,
    AvailabilitySnapshot,
    BlockState,
    CheckQueuePosition,
    ChokingAlgorithm,
    ChokingOptions,
    CreateTorrentOptions,
    DhtGetItemOptions,
    DhtItem,
    DhtItemSigning,
    DhtPublishMutableTorrentOptions,
    DhtPutItemOptions,
    DhtPutResult,
    DhtRequestOptions,
    DhtResolveMutableTorrentOptions,
    DhtSampleOptions,
    DhtSamples,
    DhtScrapeEstimate,
    DhtScrapeOptions,
    DownloadOptions,
    DownloadQueueEntry,
    EncryptionLevel,
    EncryptionPolicy,
    Engine,
    EngineCapacity,
    EngineOptions,
    FilePathMapping,
    FilePolicySnapshot,
    FilePriorityOptions,
    InspectedTorrentMetadata,
    Inspector,
    InspectorOptions,
    IpFilterRule,
    IpFilterSnapshot,
    LsdInterface,
    LsdOptions,
    LsdSnapshot,
    MoveStorageFlags,
    MoveStorageReport,
    MutableTorrentKnown,
    MutableTorrentPublication,
    MutableTorrentPublisher,
    MutableTorrentResolution,
    MutableTorrentWatch,
    NatPmpMapping,
    NatPmpOptions,
    NatPmpSnapshot,
    PeerClassInfo,
    PeerClassName,
    PeerClassOptions,
    PieceDeadlineOptions,
    PortFilterRule,
    PortMappingEntry,
    PortMappingOptions,
    PortMappingPhase,
    PortMappingProviderStatus,
    PortMappingSnapshot,
    PortMappingStrategy,
    PriorityRange,
    ProxyAssociationSnapshot,
    ProxyAssociationSource,
    ProxyAssociationState,
    ProxyType,
    PublishMutableTorrentOptions,
    RateLimits,
    TorrentLimits,
    ReadFenceSnapshot,
    ReadRange,
    ReservedRead,
    ReserveRange,
    ResolvedTorrentMetadata,
    RssFeed,
    RssItem,
    RssLinkSource,
    RtcOptions,
    RtcSnapshot,
    RtcTurnServer,
    SeedChokingAlgorithm,
    SeedCheckMode,
    SeedOptions,
    SessionSettings,
    SimilarReason,
    SimilarTorrent,
    StorageMode,
    StreamReservationSnapshot,
    SwarmOptions,
    TcpListenerOptions,
    TcpListenerSnapshot,
    TorrentFile,
    TorrentMetadata,
    TorrentUpdateOutcome,
    TorrentUpdatePollOptions,
    TorrentUpdateResponseOptions,
    TorrentUpdateUrl,
    TorrentVersion,
    TrackerEdit,
    TrackerEndpoint,
    TrackerMessageKind,
    TrackerOptions,
    TrackerScrape,
    TrackerSnapshot,
    TrackerSwarm,
    TransferSnapshot,
    WatchMutableTorrentOptions,
    WebSeedEntry,
    WebSeedKind,
    WebSeedListing,
    WebSeedOptions,
    WebseedSource,
} from "./types";
export { create_wasm_inspector };

export async function create_inspector(options: InspectorOptions = {}): Promise<Result<Inspector>> {
    try {
        if (options.wasm !== undefined) {
            return create_wasm_inspector(options.wasm);
        }
        if (typeof Bun !== "undefined") {
            const { create_bun_inspector } = await import("./bun/index");
            return create_bun_inspector(options.native_path);
        }
        const runtime: object = globalThis;
        if (
            "process" in runtime &&
            typeof runtime.process === "object" &&
            runtime.process !== null &&
            "versions" in runtime.process &&
            typeof runtime.process.versions === "object" &&
            runtime.process.versions !== null &&
            "node" in runtime.process.versions &&
            typeof runtime.process.versions.node === "string"
        ) {
            const { create_native_inspector } = await import("./node/index");
            return create_native_inspector(options.native_path);
        }
        throw new Error("WasmBinaryRequired");
    } catch (cause) {
        return capture(() => {
            throw cause;
        });
    }
}

function engine_capacity(options: EngineOptions): EngineCapacity | undefined {
    if (options.capacity === undefined) {
        if (
            options.transfers_limit === undefined &&
            options.dht_autostart === undefined &&
            options.network_autostart === undefined
        ) {
            return undefined;
        }
        return {
            dht_autostart: options.dht_autostart,
            network_autostart: options.network_autostart,
            transfers_limit: options.transfers_limit,
        };
    }
    return {
        ...options.capacity,
        dht_autostart: options.capacity.dht_autostart ?? options.dht_autostart,
        network_autostart: options.capacity.network_autostart ?? options.network_autostart,
        transfers_limit: options.capacity.transfers_limit ?? options.transfers_limit,
    };
}

export async function create_engine(options: EngineOptions = {}): Promise<Result<Engine>> {
    try {
        if (typeof Bun !== "undefined") {
            const { create_bun_engine } = await import("./bun/index");
            return create_bun_engine(options.native_path, engine_capacity(options));
        }
        const runtime: object = globalThis;
        if (
            "process" in runtime &&
            typeof runtime.process === "object" &&
            runtime.process !== null &&
            "versions" in runtime.process &&
            typeof runtime.process.versions === "object" &&
            runtime.process.versions !== null &&
            "node" in runtime.process.versions &&
            typeof runtime.process.versions.node === "string"
        ) {
            const { create_native_engine } = await import("./node/index");
            return create_native_engine(options.native_path, engine_capacity(options));
        }
        throw new Error("NativeEngineRequired");
    } catch (cause) {
        return capture(() => {
            throw cause;
        });
    }
}
