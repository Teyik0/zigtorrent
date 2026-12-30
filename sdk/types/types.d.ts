import type {
    Alert,
    AlertBatch,
    AlertListenerOptions,
    AlertListeners,
    AlertStreamOptions,
    PeerInfo,
    QueueStatus,
    SessionStats,
    TorrentStatus,
} from "./alert_types.d.ts";
import type {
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
} from "./result.d.ts";

export type TorrentFile = Readonly<{
    length_bytes: bigint;
    offset_bytes: bigint;
    path: readonly string[];
}>;

export type TorrentMetadata = Readonly<{
    name: string;
    announce: string;
    info_hash: string;
    length_bytes: bigint;
    piece_length_bytes: bigint;
    piece_count: number;
    files: readonly TorrentFile[];
}>;

export type InspectedTorrentMetadata = TorrentMetadata | V2TorrentMetadata;

export interface Inspector {
    inspect(source: Uint8Array): Result<InspectedTorrentMetadata>;
}

export type InspectorOptions = Readonly<{ native_path?: string; wasm?: BufferSource }>;

export type EngineCapacity = Readonly<{
    transfers_limit?: number;
    transfers_capacity?: number;
    transfers_max?: number;
    active_transfers_max?: number;
    seed_peers_max?: number;
    files_capacity?: number;
    file_pool_size?: number;
    pieces_capacity?: number;
    piece_deadlines_max?: number;
    connections_limit?: number;
    v2_peers_max?: number;
    download_peers_max?: number;
    max_metadata_size?: number;
    creation_jobs?: number;
    dht_autostart?: string;
    network_autostart?: boolean;
}>;

export type EngineOptions = Readonly<{
    native_path?: string;
    transfers_limit?: number;
    capacity?: EngineCapacity;
    dht_autostart?: string;
    network_autostart?: boolean;
}>;

export type MoveStorageFlags =
    | "always_replace_files"
    | "fail_if_exist"
    | "dont_replace"
    | "reset_save_path"
    | "reset_save_path_unchecked";

export type MoveStorageReport = Readonly<{
    moved_files: number;
    copied_files: number;
    kept_files: number;
    missing_files: number;
}>;

export type WebSeedKind = "url_list" | "http_seed";

export type WebSeedOptions = Readonly<{ kind?: WebSeedKind; address?: string }>;

export type WebSeedEntry = Readonly<{
    url: string;
    kind: WebSeedKind;
    provenance: "metainfo" | "explicit_user" | "magnet";
    resolved: boolean;
}>;

export type WebSeedListing = Readonly<{ added: boolean; seeds: readonly WebSeedEntry[] }>;

export type StorageMode = "sparse" | "allocate";

export type TrackerMessageKind = "none" | "warning" | "failure";
export type TrackerEndpoint = Readonly<{ address: string; port: number }>;
export type TrackerScrape = Readonly<{ complete: number; incomplete: number; downloaded: number }>;
export type AnnounceEntry = Readonly<{
    url: string;
    tier: number;
    tracker_index: number | null;
    message: string | null;
    message_kind: TrackerMessageKind;
    last_error: ErrorCode | null;
    next_announce_s: number;
    min_announce_s: number;
    fails: number;
    failed_rounds: number;
    info_hash_version: "v1" | "v2";
    verified: boolean;
    working: boolean;
    updating: boolean;
    retired: boolean;
    completed_sent: boolean;
    announces: number;
    num_peers: number;
    seeders: number;
    leechers: number;
    interval_s: number;
    min_interval_s: number;
    scrape: TrackerScrape | null;
    scrapes: number;
    scrape_failures: number;
    endpoint: TrackerEndpoint | null;
}>;
export type TrackerEdit = Readonly<{ url: string; tier?: number }>;
export type AddTrackerOptions = Readonly<{ tier?: number }>;
export type SimilarReason = "similar" | "collection" | "both";
export type SimilarTorrent = Readonly<{ handle: number; reason: SimilarReason }>;
export type BlockState = "none" | "requested" | "writing" | "finished";
export type DownloadQueueEntry = Readonly<{ piece_index: number; blocks: readonly BlockState[] }>;
export type PieceDeadlineOptions = Readonly<{ alert_when_available?: boolean }>;

export type TorrentVersion = "v1" | "v2" | "hybrid";

export type CreateTorrentOptions = Readonly<{
    path: string;
    version?: TorrentVersion;
    piece_length_bytes?: number;
    private_torrent?: boolean;
    comment?: string;
    created_by?: string;
    trackers?: readonly string[];
}>;

export type WebseedSource = Readonly<{
    url: string;
    address?: string;
    kind?: "url_list" | "http_seed";
}>;

export type FilePathMapping = Readonly<{ file_index: number; path: string }>;

export type DownloadOptions = Readonly<{
    webseeds?: readonly WebseedSource[];
    file_paths?: readonly FilePathMapping[];
    defer_storage?: boolean;
    keep_discovering?: boolean;
    torrent?: Uint8Array;
    dynamic_selection?: boolean;
    transport?: "tcp" | "utp" | "auto";
    seed_after_download?: Readonly<{
        listen_address?: string;
        peer_timeout_ms?: number;
        tracker_timeout_ms?: number;
    }>;
    tls_root_der?: Uint8Array;
    dht_bootstrap?: string;
    magnet: string;
    output_path: string;
    resume_existing?: boolean;
    timeout_ms?: number;
    peer_timeout_ms?: number;
    source_timeout_ms?: number;
    tracker?: TrackerOptions;
    swarm?: SwarmOptions;
    resume_data?: Uint8Array;
    file_priorities?: readonly number[];
    sequential_download?: boolean;
}>;

export type TrackerOptions = Readonly<{
    scrape_interval_ms?: number;
    announce_to_all_tiers?: boolean;
    announce_to_all_trackers?: boolean;
    dns_policy?: boolean;
    dns_policy_server?: string;
}>;

export type ChokingOptions = Readonly<{
    algorithm?: "fixed_slots" | "rate_based";
    seed_algorithm?: "round_robin" | "fastest_upload" | "anti_leech";
    unchoke_slots_limit?: number | null;
    optimistic_slots?: number;
    unchoke_interval_ms?: number;
    optimistic_interval_ms?: number;
    seeding_piece_quota?: number;
}>;

export type SwarmOptions = Readonly<{
    choking?: ChokingOptions;
    request_queue_time_ms?: number;
    max_out_request_queue?: number;
    send_redundant_have?: boolean;
    share_mode?: boolean | Readonly<{ ratio_target?: number }>;
    peers_max?: number;
    enable_holepunch?: boolean;
}>;

export type StartV2Options = Readonly<{
    webseeds?: readonly WebseedSource[];
    file_paths?: readonly FilePathMapping[];
    defer_storage?: boolean;
    keep_discovering?: boolean;
    dynamic_selection?: boolean;
    transport?: "tcp" | "utp" | "auto";
    seed_after_download?: DownloadOptions["seed_after_download"];
    tls_root_der?: Uint8Array;
    dht_bootstrap?: string;
    torrent: Uint8Array;
    peer_address: string;
    output_path: string;
    timeout_ms?: number;
    resume_existing?: boolean;
    selected_files?: readonly number[];
    tracker?: TrackerOptions;
    resume_data?: Uint8Array;
    sequential_download?: boolean;
}>;

export type TrackerSnapshot = Readonly<{
    enabled: boolean;
    phase: "disabled" | "announcing" | "waiting" | "stopped";
    announces: number;
    failures: number;
    error: SdkError | null;
    scrapes: number;
    scrape_failures: number;
    swarm: TrackerSwarm | null;
}>;

export type TrackerSwarm = Readonly<{ complete: number; incomplete: number; downloaded: number }>;

export type FilePriorityOptions = Readonly<{ first_last?: boolean }>;

export type FilePolicySnapshot = Readonly<{
    file_count: number;
    requested_generation: bigint;
    applied_generation: bigint;
    completed_generation: bigint;
    priorities: readonly number[];
    applied_priorities: readonly number[];
    selected_files: bigint;
    requested_files: bigint;
    pending: boolean;
    applying: boolean;
    first_last: boolean;
    requested_first_last: boolean;
    target_bytes: bigint;
    verified_target_bytes: bigint;
    selected_piece_count: number;
    verified_selected_piece_count: number;
    created_files: bigint;
    invalidated_pieces: number;
    recovered_pieces: number;
    error: SdkError | null;
}>;

export type DhtSnapshot = Readonly<{
    enabled: boolean;
    phase: "disabled" | "looking_up" | "announcing" | "waiting" | "stopped";
    lookups: number;
    announces: number;
    failures: number;
    error: SdkError | null;
}>;

export type TransferSnapshot = Readonly<{
    handle: number;
    phase: "resolving" | "verifying" | "transferring" | "flushing" | "complete" | "seeding";
    piece_count: number;
    total_bytes: bigint;
    verified_bytes: bigint;
    written_bytes: bigint;
    mode: "download" | "seed";
    tracker: TrackerSnapshot;
    dht: DhtSnapshot;
    listening: boolean;
    uploaded_bytes: bigint;
    received_bytes: bigint | null;
    connections_accepted: number;
    peer_errors: number;
    active_connections: number;
    bound_address: string | null;
}> &
    (
        | Readonly<{ state: "failed"; error: SdkError }>
        | Readonly<{ state: "empty" | "running" | "paused" | "complete"; error: null }>
    );

export type SeedOptions = Readonly<{
    super_seeding?: boolean;
    file_paths?: readonly FilePathMapping[];
    transport?: "tcp" | "utp" | "auto";
    tls_root_der?: Uint8Array;
    dht_bootstrap?: string;
    dht_timeout_ms?: number;
    announce_trackers?: boolean;
    tracker_timeout_ms?: number;
    torrent: Uint8Array;
    source_path: string;
    listen_address?: string;
    peer_timeout_ms?: number;
    connections_limit?: number;
    tracker?: TrackerOptions;
    seed_mode?: boolean;
    choking?: ChokingOptions;
    resume_data?: Uint8Array;
    check_mode?: SeedCheckMode;
    file_priorities?: readonly number[];
}>;

export type SeedCheckMode = "fast" | "full";

export type V2TorrentFile = TorrentFile &
    Readonly<{
        piece_start: number;
        piece_count: number;
        pieces_root: string | null;
    }>;

export type V2TorrentMetadata = Omit<TorrentMetadata, "files"> &
    Readonly<{
        meta_version: 2;
        info_hash_algorithm: "sha256";
        multi_file: true;
        private_torrent: boolean;
        files: readonly V2TorrentFile[];
    }> &
    (
        | Readonly<{ hybrid: true; info_hash_v1: string; v1_length_bytes: bigint }>
        | Readonly<{ hybrid?: false; info_hash_v1?: never; v1_length_bytes?: never }>
    );

export type ResolvedTorrentMetadata =
    | (TorrentMetadata &
          Readonly<{
              multi_file: boolean;
              meta_version?: 1;
              info_hash_algorithm?: "sha1";
          }>)
    | V2TorrentMetadata;

export type PriorityRange = Readonly<{
    file_index: number;
    offset_bytes: bigint;
    length_bytes: bigint;
}>;

export type ReserveRange = Readonly<{
    file_index: number;
    offset_bytes: bigint;
    length_bytes: bigint;
    lookahead_bytes?: number;
    ttl_ms?: number;
}>;

export type ReservedRead = Readonly<{
    reservation: bigint;
    fence: bigint;
    offset_bytes: bigint;
    length_bytes: bigint;
}>;

export type StreamReservationSnapshot = Readonly<{
    token: bigint;
    revision: bigint;
    applied_revision: bigint;
    expires_ms: bigint;
    file_index: number;
    required_first_piece: number;
    required_end_piece: number;
    urgent_first_piece: number;
    urgent_end_piece: number;
    status: "pending" | "active" | "released" | "expired" | "failed";
    offset_bytes: bigint;
    length_bytes: bigint;
    error: SdkError | null;
}>;

export type ReadFenceSnapshot = Readonly<{
    ticket: bigint;
    owner_reservation: bigint;
    revision: bigint;
    status: "pending" | "ready" | "cancelled" | "failed";
    error: SdkError | null;
}>;

export type ReadRange = Readonly<{
    file_index: number;
    offset_bytes: bigint;
    length_bytes: number;
}>;

export type DhtListenerOptions = Readonly<{
    listen_address: string;
    listen_address_ip6?: string;
    bootstrap?: string;
    read_only?: boolean;
    public_bootstrap?: Readonly<{ resolver: string; timeout_ms?: number }>;
    public_address?: string;
}>;

export type ProxyAssociationState = "none" | "up" | "retrying";

export type ProxyAssociationSource = "dht" | "tracker" | "utp" | "seed";

export type ProxyAssociationSnapshot = Readonly<{
    proxy_association: ProxyAssociationState;
    proxy_last_error: ErrorCode | null;
    proxy_retries: number;
}>;

export type DhtListenerSnapshot = Readonly<{
    proxy_association: ProxyAssociationState;
    proxy_last_error: ErrorCode | null;
    proxy_retries: number;
    phase: "stopped" | "starting" | "listening" | "stopping" | "failed";
    bound_address: string | null;
    bound_address_ip6: string | null;
    node_id: string;
    routing_nodes: number;
    torrents: number;
    queued: number;
    active: number;
    error: SdkError | null;
    received: bigint;
    sent: bigint;
    received_bytes: bigint;
    sent_bytes: bigint;
    truncated: bigint;
    protocol_dropped: bigint;
    amplification_dropped: bigint;
    network_errors: bigint;
    quota_admitted: bigint;
    quota_global_denied: bigint;
    quota_source_denied: bigint;
    quota_sources_full: bigint;
    routing_sent: bigint;
    routing_sent_bytes: bigint;
    routing_responses: bigint;
    routing_ignored: bigint;
    routing_verified: bigint;
    routing_failed: bigint;
    routing_requests: bigint;
    routing_capacity_denied: bigint;
}>;

export type DhtRequestOptions = Readonly<{
    timeout_ms?: number;
    query_timeout_ms?: number;
    bootstrap?: string;
}>;

export type DhtGetItemOptions = DhtRequestOptions &
    Readonly<{ target: string; mutable?: boolean; salt?: Uint8Array; seq_min?: bigint }>;

export type DhtItem = Readonly<{
    value: Uint8Array<ArrayBuffer>;
    seq: bigint | null;
    key: string | null;
    signature: string | null;
}>;

export type DhtItemSigning = Readonly<{
    key: Uint8Array;
    signature: Uint8Array;
    seq: bigint;
    salt?: Uint8Array;
    cas?: bigint;
}>;

export type DhtPutItemOptions = DhtRequestOptions &
    Readonly<{ value: Uint8Array; signing?: DhtItemSigning }>;

export type DhtPutResult = Readonly<{
    attempted: number;
    acknowledged: number;
    rejected: number;
    failure_code: number | null;
}>;

export type DhtScrapeOptions = DhtRequestOptions & Readonly<{ info_hash: string }>;

export type DhtScrapeEstimate = Readonly<{ seeds: number; peers: number; responders: number }>;

export type DhtSampleOptions = DhtRequestOptions &
    Readonly<{ target: string; queries_max?: number; reset?: boolean }>;

export type DhtSamples = Readonly<{
    infohashes: readonly string[];
    queried: number;
    responded: number;
    skipped: number;
    full: boolean;
}>;

export type MutableTorrentKnown = Readonly<{ info_hash: string; seq: bigint }>;

export type DhtResolveMutableTorrentOptions = DhtRequestOptions &
    Readonly<{ uri: string; known?: MutableTorrentKnown }>;

export type MutableTorrentResolution = Readonly<{
    update: "changed" | "republished" | "unchanged";
    info_hash: string;
    seq: bigint;
}>;

export type DhtPublishMutableTorrentOptions = DhtRequestOptions &
    Readonly<{
        seed: Uint8Array;
        salt?: Uint8Array;
        info_hash: string;
        seq?: bigint;
        cas?: bigint;
    }>;

export type MutableTorrentPublication = Readonly<{
    uri: string;
    key: string;
    info_hash: string;
    seq: bigint;
    put: DhtPutResult;
}>;

export type PublishMutableTorrentOptions = Omit<DhtPublishMutableTorrentOptions, "seq" | "cas"> &
    Readonly<{
        interval_ms?: number;
        known?: MutableTorrentKnown;
        on_publish?: (publication: MutableTorrentPublication) => void;
        on_error?: (error: SdkError) => void;
    }>;

export type MutableTorrentPublisher = Readonly<{
    uri: string;
    current(): MutableTorrentPublication;
    update(info_hash: string): Promise<Result<MutableTorrentPublication>>;
    republish(): Promise<Result<MutableTorrentPublication>>;
    stop(): void;
}>;

export type AddMagnetOptions = Omit<DownloadOptions, "magnet"> &
    Readonly<{ resolve?: DhtRequestOptions }>;

export type AddedMagnet = Readonly<{
    handle: number;
    snapshot: TransferSnapshot;
    magnet: string;
    mutable: MutableTorrentKnown | null;
}>;

export type WatchMutableTorrentOptions = DhtRequestOptions &
    Readonly<{
        interval_ms: number;
        known?: MutableTorrentKnown;
        on_update: (resolution: MutableTorrentResolution) => void;
        on_error?: (error: SdkError) => void;
    }>;

export type MutableTorrentWatch = Readonly<{ stop(): void }>;

export type TorrentUpdateUrl = Readonly<{
    info_hash: string;
    url: string | null;
    request_url: string | null;
    originator: Uint8Array<ArrayBuffer> | null;
}>;

export type TorrentUpdateResponseOptions = Readonly<{ status?: number; now_sec?: number }>;

export type TorrentUpdateOutcome =
    | Readonly<{ outcome: "no_update" | "unchanged" }>
    | Readonly<{
          outcome: "update";
          info_hash: string;
          automatic: boolean;
          signer: string | null;
          next_update_url: string | null;
      }>;

export type TorrentUpdatePollOptions = Readonly<{ interval_ms?: number; ttl_sec?: number }>;

export type RssLinkSource = "enclosure" | "media_content" | "magnet_uri" | "link" | "guid";

export type RssItem = Readonly<{
    title: string;
    guid: string;
    link: string;
    enclosure_url: string;
    media_url: string;
    magnet_uri: string;
    file_name: string;
    torrent_link: string;
    link_source: RssLinkSource;
    info_hash: string | null;
    enclosure_length_bytes: bigint | null;
    media_size_bytes: bigint | null;
    content_length_bytes: bigint | null;
}>;

export type RssFeed = Readonly<{
    title: string;
    ttl_sec: number | null;
    items: readonly RssItem[];
    items_total: number;
    items_skipped: number;
}>;

export type FeedSubscriptionState = Readonly<{
    id: number;
    revisions: number;
    seen_items: number;
}>;

export type DistributedFeedItem = Readonly<{
    file_index: number;
    name: string;
    sha1: string;
    length_bytes: bigint;
}>;

export type DistributedFeedUpdate = Readonly<{
    subscription: number;
    archive: boolean;
    items: readonly DistributedFeedItem[];
    update_source: string | null;
    archive_next: string | null;
    revisions: number;
    seen_items: number;
}>;

export type FeedAcceptOptions = Readonly<{ obtained_from?: string }>;

export type AvailabilitySnapshot = Readonly<{
    format: "v1" | "v2_native";
    piece_count: number;
    total_bytes: bigint;
    verified_piece_count: number;
    verified_bytes: bigint;
    piece_bits: Uint8Array<ArrayBuffer>;
    storage_ready: boolean;
}>;

export type RateLimits = Readonly<{
    download_limit_bytes_s: number;
    upload_limit_bytes_s: number;
}>;

export type TorrentLimits = Readonly<{
    max_connections: number;
    max_uploads: number;
}>;

export type LsdInterface = Readonly<{
    listen_address: string;
    prefix_bits: number;
    interface_index?: number;
}>;

export type LsdOptions = Readonly<{
    interfaces?: readonly LsdInterface[];
    enabled?: boolean;
}>;

export type LsdSnapshot = Readonly<{
    phase: "stopped" | "running" | "disabled" | "failed";
    interfaces_active: number;
    received_packets: bigint;
    malformed_packets: bigint;
    sent_packets: bigint;
    failed_sends: bigint;
    delivered_contacts: bigint;
    dropped_contacts: bigint;
    poll_cycles: bigint;
    error: SdkError | null;
    last_send_error: SdkError | null;
    last_peer_error: SdkError | null;
}>;

export type TcpListenerOptions = Readonly<{ listen_address: string }>;

export type TcpListenerSnapshot = Readonly<{
    bound_address: string | null;
    connections_accepted: bigint;
    connections_routed: bigint;
    connections_rejected: bigint;
    error: SdkError | null;
    phase: "stopped" | "running" | "failed";
    utp_relay: ProxyAssociationSnapshot;
}>;

export type NatPmpOptions = Readonly<{
    gateway: string;
    local_address?: string;
    tcp_port?: number;
    udp_port?: number;
    lifetime_seconds?: number;
}>;

export type NatPmpMapping = Readonly<{
    protocol: "udp" | "tcp";
    internal_port: number;
    external_port: number;
    expires_at_boot_ms: bigint;
}>;

export type NatPmpSnapshot = Readonly<{
    phase: "stopped" | "mapping" | "mapped" | "failed";
    external_address: string | null;
    mappings: readonly NatPmpMapping[];
    requests_sent: bigint;
    packets_received: bigint;
    packets_ignored: bigint;
    restarts: bigint;
    gateway_result: number | null;
    cleanup_gateway_result: number | null;
    error: SdkError | null;
    cleanup_error: SdkError | null;
}>;

export type PortMappingStrategy = "fallback" | "parallel";

export type PortMappingOptions = Readonly<{
    gateway?: string;
    local_address?: string;
    gateway6?: string;
    local_address6?: string;
    tcp_port?: number;
    udp_port?: number;
    lifetime_seconds?: number;
    enable_natpmp?: boolean;
    enable_pcp?: boolean;
    enable_upnp?: boolean;
    enable_ipv6?: boolean;
    strategy?: PortMappingStrategy;
    upnp_description_url?: string;
    probe_timeout_ms?: number;
    retry_interval_ms?: number;
}>;

export type PortMappingPhase = "stopped" | "mapping" | "mapped" | "failed";

export type PortMappingEntry = Readonly<{
    protocol: "udp" | "tcp";
    internal_port: number;
    external_port: number;
    expires_at_boot_ms: bigint;
}>;

export type PortMappingProviderStatus = Readonly<{
    provider: "natpmp" | "pcp" | "upnp" | "pcp6";
    enabled: boolean;
    phase: PortMappingPhase;
    external_address: string | null;
    mappings: readonly PortMappingEntry[];
    gateway_result: number | null;
    error: SdkError | null;
    cleanup_error: SdkError | null;
}>;

export type PortMappingSnapshot = Readonly<{
    phase: PortMappingPhase;
    external_address: string | null;
    providers: readonly PortMappingProviderStatus[];
    strategy: PortMappingStrategy;
    active: "natpmp" | "pcp" | "upnp" | null;
    gateway: string | null;
    local_address: string | null;
    gateway6: string | null;
    upnp_gateway: string | null;
    ipv6: PortMappingProviderStatus;
    external_address6: string | null;
    votes_published: bigint;
    vote_failures: bigint;
    renewals: bigint;
    vote_error: SdkError | null;
}>;

export type IpFilterRule = Readonly<{ first: string; last: string; flags: number }>;

export type PortFilterRule = Readonly<{ first: number; last: number; flags: number }>;

export type RtcTurnServer = Readonly<{
    url: string;
    username: string;
    credential: string;
}>;

export type RtcOptions = Readonly<{
    trackers?: readonly string[];
    bind_address?: string;
    stun_server?: string;
    turn_servers?: readonly RtcTurnServer[];
}>;

export type RtcSnapshot = Readonly<{
    enabled: boolean;
    trackers: number;
    active_slots: number;
    sessions_started: bigint;
    sessions_connected: bigint;
    sessions_failed: bigint;
    bytes_inbound: bigint;
    bytes_outbound: bigint;
    last_failure: ErrorCode | null;
    turn_servers: number;
    sessions_relayed: bigint;
    relay_failures: bigint;
}>;

export type I2pRelaySnapshot = Readonly<{
    reserved: number;
    establishing: number;
    piping: number;
    started: bigint;
    failed: bigint;
    completed: bigint;
    expired: bigint;
    bytes_outbound: bigint;
    bytes_inbound: bigint;
    last_failure: ErrorCode | null;
}>;

export type I2pSnapshot = Readonly<{
    active: boolean;
    accepted: bigint;
    failure: ErrorCode | null;
    relays: I2pRelaySnapshot;
}>;

export type IpFilterSnapshot = Readonly<{
    revision: bigint;
    ranges_count: number;
    port_rules_count: number;
    denied_checks: bigint;
    denied_ports: bigint;
    tcp_connections: number;
    pending_tcp_shutdowns: number;
}>;

export type PeerClassName = "global" | "tcp" | "utp" | "local";

export type PeerClassInfo = Readonly<{
    upload_limit_bytes_s: number;
    download_limit_bytes_s: number;
    ignore_unchoke_slots: boolean;
    connection_limit_factor: number;
    upload_priority: number;
    download_priority: number;
}>;

export type PeerClassOptions = Partial<PeerClassInfo>;

export type CheckQueuePosition = Readonly<{
    state: "queued" | "checking";
    position: number;
    priority: number;
    paused: boolean;
}>;

export type EncryptionPolicy = "forced" | "enabled" | "disabled";

export type EncryptionLevel = "plaintext" | "rc4" | "both";

export type ProxyType = "none" | "socks4" | "socks5" | "http";

export type ChokingAlgorithm = "fixed_slots" | "rate_based";

export type SeedChokingAlgorithm = "round_robin" | "fastest_upload" | "anti_leech";

export type SessionSettings = {
    active_checking?: number;
    active_dht_limit?: number;
    active_downloads?: number;
    active_limit?: number;
    active_lsd_limit?: number;
    active_seeds?: number;
    active_tracker_limit?: number;
    alert_mask?: number;
    alert_queue_size?: number;
    allow_i2p_mixed?: boolean;
    allow_idna?: boolean;
    allow_local_web_seeds?: boolean;
    allow_multiple_connections_per_ip?: boolean;
    allowed_enc_level?: EncryptionLevel;
    announce_ip?: string;
    announce_port?: number;
    announce_to_all_tiers?: boolean;
    announce_to_all_trackers?: boolean;
    apply_filter_to_dht?: boolean;
    apply_ip_filter_to_trackers?: boolean;
    auto_manage_interval?: number;
    auto_manage_prefer_seeds?: boolean;
    auto_manage_startup?: number;
    auto_scrape_interval?: number;
    auto_scrape_min_interval?: number;
    ban_web_seeds?: boolean;
    choking_algorithm?: ChokingAlgorithm;
    connection_speed?: number;
    connections_limit?: number;
    dht_announce_interval?: number;
    dht_block_ratelimit?: number;
    dht_block_timeout?: number;
    dht_bootstrap_nodes?: string;
    dht_enforce_node_id?: boolean;
    dht_ignore_dark_internet?: boolean;
    dht_item_lifetime?: number;
    dht_max_dht_items?: number;
    dht_max_fail_count?: number;
    dht_max_infohashes_sample_count?: number;
    dht_max_peers?: number;
    dht_max_peers_reply?: number;
    dht_max_torrents?: number;
    dht_prefer_verified_node_ids?: boolean;
    dht_read_only?: boolean;
    dht_restrict_routing_ips?: boolean;
    dht_sample_infohashes_interval?: number;
    dht_search_branching?: number;
    dht_upload_rate_limit?: number;
    dont_count_slow_torrents?: boolean;
    download_rate_limit?: number;
    enable_dht?: boolean;
    enable_incoming_tcp?: boolean;
    enable_incoming_utp?: boolean;
    enable_lsd?: boolean;
    enable_natpmp?: boolean;
    enable_outgoing_tcp?: boolean;
    enable_outgoing_utp?: boolean;
    enable_upnp?: boolean;
    file_pool_size?: number;
    files_capacity?: number;
    handshake_client_version?: string;
    handshake_timeout?: number;
    i2p_hostname?: string;
    i2p_inbound_length?: number;
    i2p_inbound_length_variance?: number;
    i2p_inbound_quantity?: number;
    i2p_outbound_length?: number;
    i2p_outbound_length_variance?: number;
    i2p_outbound_quantity?: number;
    i2p_port?: number;
    in_enc_policy?: EncryptionPolicy;
    inactive_down_rate?: number;
    inactive_up_rate?: number;
    inactivity_timeout?: number;
    local_service_announce_interval?: number;
    max_allowed_in_request_queue?: number;
    max_concurrent_http_announces?: number;
    max_failcount?: number;
    max_metadata_size?: number;
    max_out_request_queue?: number;
    max_paused_peerlist_size?: number;
    max_peerlist_size?: number;
    max_pex_peers?: number;
    max_web_seed_connections?: number;
    min_announce_interval?: number;
    min_reconnect_time?: number;
    natpmp_gateway?: string;
    natpmp_lease_duration?: number;
    no_connect_privileged_ports?: boolean;
    num_optimistic_unchoke_slots?: number;
    num_want?: number;
    optimistic_unchoke_interval?: number;
    out_enc_policy?: EncryptionPolicy;
    peer_connect_timeout?: number;
    peer_dscp?: number;
    peer_fingerprint?: string;
    peer_timeout?: number;
    piece_timeout?: number;
    prefer_rc4?: boolean;
    prefer_udp_trackers?: boolean;
    proxy_hostname?: string;
    proxy_hostnames?: boolean;
    proxy_password?: string;
    proxy_peer_connections?: boolean;
    proxy_port?: number;
    proxy_tracker_connections?: boolean;
    proxy_type?: ProxyType;
    proxy_username?: string;
    recv_socket_buffer_size?: number;
    request_queue_time?: number;
    request_timeout?: number;
    seed_choking_algorithm?: SeedChokingAlgorithm;
    seed_time_limit?: number;
    seed_time_ratio_limit?: number;
    seeding_piece_quota?: number;
    send_not_sent_low_watermark?: number;
    send_redundant_have?: boolean;
    send_socket_buffer_size?: number;
    share_mode_target?: number;
    share_ratio_limit?: number;
    ssl_listen?: number;
    ssrf_mitigation?: boolean;
    stop_tracker_timeout?: number;
    storage_mode?: StorageMode;
    torrent_connect_boost?: number;
    tracker_backoff?: number;
    tracker_completion_timeout?: number;
    tracker_maximum_response_length?: number;
    tracker_receive_timeout?: number;
    udp_tracker_token_expiry?: number;
    unchoke_interval?: number;
    unchoke_slots_limit?: number;
    upload_rate_limit?: number;
    upnp_lease_duration?: number;
    urlseed_timeout?: number;
    urlseed_wait_retry?: number;
    use_part_file?: boolean;
    user_agent?: string;
    utp_connect_timeout?: number;
    utp_cwnd_reduce_timer?: number;
    utp_fin_resends?: number;
    utp_gain_factor?: number;
    utp_loss_multiplier?: number;
    utp_min_timeout?: number;
    utp_num_resends?: number;
    utp_syn_resends?: number;
    utp_target_delay?: number;
    web_seed_name_lookup_retry?: number;
    zt_enable_pcp?: boolean;
    zt_local_tracker_discovery?: boolean;
    zt_local_tracker_dns?: string;
    zt_port_mapping_ipv6?: boolean;
    zt_proxy_dht?: boolean;
    zt_proxy_require?: boolean;
    zt_proxy_udp_associate?: boolean;
    zt_proxy_webseeds?: boolean;
};

export interface Engine extends AsyncDisposable {
    add_magnet(uri: string, options: AddMagnetOptions): Promise<Result<AddedMagnet, StartError>>;
    add_tracker(handle: number, url: string, options?: AddTrackerOptions): Promise<Result<boolean>>;
    add_web_seed(
        handle: number,
        url: string,
        options?: WebSeedOptions
    ): Promise<Result<WebSeedListing>>;
    admit_storage(handle: number): Promise<Result<TransferSnapshot, HandleError>>;
    alerts(options?: AlertStreamOptions): AsyncGenerator<Alert, void, undefined>;
    apply_settings(settings: SessionSettings): Promise<Result<Readonly<SessionSettings>>>;
    availability(handle: number): Promise<Result<AvailabilitySnapshot>>;
    cancel_check(handle: number): Promise<Result<boolean>>;
    check_position(handle: number): Promise<Result<CheckQueuePosition | null>>;
    clear_piece_deadlines(handle: number): Promise<Result<void>>;
    close(): Promise<Result<void>>;
    connect_i2p_peer(handle: number, peer: string): Promise<Result<I2pSnapshot>>;
    connect_peer(handle: number, address: string): Promise<Result<TransferSnapshot>>;
    create_torrent(options: CreateTorrentOptions): Promise<Result<Uint8Array<ArrayBuffer>>>;
    dht_get_item(options: DhtGetItemOptions): Promise<Result<DhtItem>>;
    dht_publish_mutable_torrent(
        options: DhtPublishMutableTorrentOptions
    ): Promise<Result<MutableTorrentPublication>>;
    dht_put_item(options: DhtPutItemOptions): Promise<Result<DhtPutResult>>;
    dht_resolve_mutable_torrent(
        options: DhtResolveMutableTorrentOptions
    ): Promise<Result<MutableTorrentResolution>>;
    dht_sample_infohashes(options: DhtSampleOptions): Promise<Result<DhtSamples>>;
    dht_scrape(options: DhtScrapeOptions): Promise<Result<DhtScrapeEstimate>>;
    dht_snapshot(): Promise<Result<DhtListenerSnapshot>>;
    dht_start(options: DhtListenerOptions): Promise<Result<DhtListenerSnapshot>>;
    dht_stop(): Promise<Result<DhtListenerSnapshot>>;
    download_queue(handle: number): Promise<Result<readonly DownloadQueueEntry[] | null>>;
    evaluate_torrent_update(
        current: Uint8Array,
        response: Uint8Array,
        options?: TorrentUpdateResponseOptions
    ): Promise<Result<TorrentUpdateOutcome>>;
    export_torrent(handle: number): Promise<Result<Uint8Array<ArrayBuffer>>>;
    feed_accept(
        subscription: number,
        feed: Uint8Array,
        options?: FeedAcceptOptions
    ): Promise<Result<DistributedFeedUpdate>>;
    feed_subscribe(): Promise<Result<FeedSubscriptionState>>;
    feed_unsubscribe(subscription: number): Promise<Result<FeedSubscriptionState>>;
    file_policy(handle: number): Promise<Result<FilePolicySnapshot>>;
    file_progress(handle: number): Promise<Result<readonly bigint[]>>;
    force_recheck(handle: number, priority?: number): Promise<Result<CheckQueuePosition>>;
    have_piece(handle: number, piece_index: number): Promise<Result<boolean>>;
    i2p_snapshot(): Promise<Result<I2pSnapshot>>;
    i2p_start(nickname: string): Promise<Result<I2pSnapshot>>;
    i2p_stop(): Promise<Result<I2pSnapshot>>;
    ip_filter_snapshot(): Promise<Result<IpFilterSnapshot>>;
    listen_tcp(options: TcpListenerOptions): Promise<Result<TcpListenerSnapshot>>;
    listen_tcp_snapshot(): Promise<Result<TcpListenerSnapshot>>;
    listen_tcp_stop(): Promise<Result<TcpListenerSnapshot>>;
    load_state(state: Uint8Array): Promise<Result<void>>;
    lsd_snapshot(): Promise<Result<LsdSnapshot>>;
    lsd_start(options?: LsdOptions): Promise<Result<LsdSnapshot>>;
    lsd_stop(): Promise<Result<LsdSnapshot>>;
    metadata(handle: number): Promise<Result<ResolvedTorrentMetadata, MetadataError>>;
    move_storage(
        handle: number,
        path: string,
        flags?: MoveStorageFlags
    ): Promise<Result<MoveStorageReport>>;
    natpmp_snapshot(): Promise<Result<NatPmpSnapshot>>;
    natpmp_start(options: NatPmpOptions): Promise<Result<NatPmpSnapshot>>;
    natpmp_stop(): Promise<Result<NatPmpSnapshot>>;
    on<Type extends keyof AlertListeners>(
        type: Type,
        listener: AlertListeners[Type],
        options?: AlertListenerOptions
    ): () => void;
    parse_rss_feed(feed: Uint8Array): Promise<Result<RssFeed>>;
    pause(handle: number): Promise<Result<TransferSnapshot, HandleError>>;
    peer_class(name: PeerClassName): Promise<Result<PeerClassInfo>>;
    peer_info(handle: number): Promise<Result<readonly PeerInfo[]>>;
    piece_availability(handle: number): Promise<Result<Uint8Array<ArrayBuffer> | null>>;
    piece_priorities(handle: number): Promise<Result<Uint8Array<ArrayBuffer>>>;
    piece_priority(handle: number, piece_index: number): Promise<Result<number>>;
    pop_alerts(): Promise<Result<AlertBatch>>;
    port_mapping_snapshot(): Promise<Result<PortMappingSnapshot>>;
    port_mapping_start(options: PortMappingOptions): Promise<Result<PortMappingSnapshot>>;
    port_mapping_stop(): Promise<Result<PortMappingSnapshot>>;
    post_dht_stats(): Promise<Result<void>>;
    post_session_stats(): Promise<Result<void>>;
    post_torrent_updates(): Promise<Result<number>>;
    prioritize(handle: number, range: PriorityRange): Promise<Result<void, PriorityError>>;
    prioritize_pieces(handle: number, priorities: readonly number[]): Promise<Result<void>>;
    publish_mutable_torrent(
        options: PublishMutableTorrentOptions
    ): Promise<Result<MutableTorrentPublisher>>;
    queue_position_bottom(handle: number): Promise<Result<QueueStatus>>;
    queue_position_down(handle: number): Promise<Result<QueueStatus>>;
    queue_position_top(handle: number): Promise<Result<QueueStatus>>;
    queue_position_up(handle: number): Promise<Result<QueueStatus>>;
    queue_status(handle: number): Promise<Result<QueueStatus>>;
    rate_limits(handle?: number): Promise<Result<RateLimits>>;
    read(handle: number, range: ReadRange): Promise<Result<Uint8Array<ArrayBuffer>, ReadError>>;
    read_fence(handle: number, ticket: bigint): Promise<Result<ReadFenceSnapshot>>;
    read_piece(handle: number, piece_index: number): Promise<Result<void>>;
    read_piece_data(handle: number, piece_index: number): Promise<Result<Uint8Array<ArrayBuffer>>>;
    read_reserved(handle: number, range: ReservedRead): Promise<Result<Uint8Array<ArrayBuffer>>>;
    reannounce(handle: number): Promise<Result<TransferSnapshot, HandleError>>;
    release_range(handle: number, token: bigint): Promise<Result<boolean>>;
    remove(handle: number): Promise<Result<void, HandleError>>;
    remove_web_seed(
        handle: number,
        url: string,
        kind?: WebSeedKind
    ): Promise<Result<WebSeedListing>>;
    rename_file(handle: number, file_index: number, path: string): Promise<Result<void>>;
    replace_trackers(
        handle: number,
        trackers: readonly TrackerEdit[]
    ): Promise<Result<readonly AnnounceEntry[]>>;
    request_read_fence(handle: number, token: bigint): Promise<Result<ReadFenceSnapshot>>;
    reservation_snapshot(handle: number, token: bigint): Promise<Result<StreamReservationSnapshot>>;
    reserve_range(handle: number, range: ReserveRange): Promise<Result<StreamReservationSnapshot>>;
    reset_piece_deadline(handle: number, piece_index: number): Promise<Result<void>>;
    resume(handle: number): Promise<Result<TransferSnapshot, ResumeError>>;
    rtc_snapshot(): Promise<Result<RtcSnapshot>>;
    save_resume_data(handle: number): Promise<Result<Uint8Array<ArrayBuffer>>>;
    save_state(): Promise<Result<Uint8Array<ArrayBuffer>>>;
    scrape_tracker(handle: number, tracker_index?: number): Promise<Result<void>>;
    sequential_download(handle: number): Promise<Result<boolean>>;
    session_settings(): Promise<Result<Readonly<SessionSettings>>>;
    session_stats(): Promise<Result<SessionStats>>;
    set_active_checking(limit: number): Promise<Result<void>>;
    set_auto_managed(handle: number, enabled: boolean): Promise<Result<QueueStatus>>;
    set_check_paused(handle: number, paused: boolean): Promise<Result<CheckQueuePosition>>;
    set_file_priorities(
        handle: number,
        priorities: readonly number[],
        options?: FilePriorityOptions
    ): Promise<Result<FilePolicySnapshot>>;
    set_ip_filter(rules: readonly IpFilterRule[]): Promise<Result<IpFilterSnapshot>>;
    set_max_connections(handle: number, max_connections: number): Promise<Result<TorrentLimits>>;
    set_max_uploads(handle: number, max_uploads: number): Promise<Result<TorrentLimits>>;
    set_peer_class(name: PeerClassName, options: PeerClassOptions): Promise<Result<PeerClassInfo>>;
    set_piece_deadline(
        handle: number,
        piece_index: number,
        deadline_ms: number,
        options?: PieceDeadlineOptions
    ): Promise<Result<void>>;
    set_piece_priority(
        handle: number,
        piece_index: number,
        priority: number
    ): Promise<Result<void>>;
    set_port_filter(rules: readonly PortFilterRule[]): Promise<Result<IpFilterSnapshot>>;
    set_rate_limits(limits: RateLimits, handle?: number): Promise<Result<RateLimits>>;
    set_resume_directory(path: string | null): Promise<Result<void>>;
    set_rtc_trackers(options: RtcOptions): Promise<Result<RtcSnapshot>>;
    set_sequential_download(handle: number, enabled: boolean): Promise<Result<void>>;
    set_ssl_certificate(
        handle: number,
        certificate_pem: string,
        private_key_pem: string
    ): Promise<Result<void>>;
    set_super_seeding(handle: number, enabled: boolean): Promise<Result<boolean>>;
    set_upload_mode(handle: number, enabled: boolean): Promise<Result<void>>;
    similar_torrents(handle: number): Promise<Result<readonly SimilarTorrent[]>>;
    snapshot(handle: number): Promise<Result<TransferSnapshot, HandleError>>;
    start(options: DownloadOptions): Promise<Result<number, StartError>>;
    start_seed(options: SeedOptions): Promise<Result<number, SeedError>>;
    start_v2(options: StartV2Options): Promise<Result<number, StartError>>;
    super_seeding(handle: number): Promise<Result<boolean>>;
    torrent_is_i2p(handle: number): Promise<Result<boolean>>;
    torrent_limits(handle: number): Promise<Result<TorrentLimits>>;
    torrent_status(handle: number): Promise<Result<TorrentStatus>>;
    torrent_update_url(torrent: Uint8Array): Promise<Result<TorrentUpdateUrl>>;
    trackers(handle: number): Promise<Result<readonly AnnounceEntry[]>>;
    upload_mode(handle: number): Promise<Result<boolean>>;
    watch_mutable_torrent(
        uri: string,
        options: WatchMutableTorrentOptions
    ): Promise<Result<MutableTorrentWatch>>;
    web_seeds(handle: number): Promise<Result<WebSeedListing>>;
}
