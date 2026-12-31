import type { ErrorCode, SdkError } from "./result.d.ts";
import type { ProxyAssociationSource, ProxyAssociationState } from "./types.d.ts";

export type AlertCategory =
    | "error"
    | "peer"
    | "port_mapping"
    | "storage"
    | "tracker"
    | "connect"
    | "status"
    | "ip_block"
    | "performance_warning"
    | "dht"
    | "stats"
    | "session_log"
    | "torrent_log"
    | "peer_log"
    | "incoming_request"
    | "dht_log"
    | "dht_operation"
    | "port_mapping_log"
    | "picker_log"
    | "file_progress"
    | "piece_progress"
    | "upload"
    | "block_progress";

export type TorrentState =
    | "checking_files"
    | "downloading_metadata"
    | "downloading"
    | "finished"
    | "seeding"
    | "checking_resume_data";

export type SocketType = "tcp" | "utp";
export type PortmapTransport = "natpmp" | "upnp" | "pcp";
export type PortmapProtocol = "udp" | "tcp";
export type BlockReason =
    | "ip_filter"
    | "port_filter"
    | "i2p_mixed"
    | "privileged_ports"
    | "utp_disabled"
    | "tcp_disabled"
    | "invalid_local_interface";
export type PerformanceWarning =
    | "outstanding_disk_buffer_limit_reached"
    | "outstanding_request_limit_reached"
    | "upload_limit_too_low"
    | "download_limit_too_low"
    | "send_buffer_watermark_too_low"
    | "too_many_optimistic_unchoke_slots"
    | "too_high_disk_queue_limit"
    | "aio_limit_reached"
    | "too_few_outgoing_ports"
    | "too_few_file_descriptors";

export type AlertEndpoint = Readonly<{ address: string; port: number }>;
type TrackerCounts = { num_peers: number; announces: number; failures: number };
type TrackerSource = { tracker_index: number; tracker_url: string | null; message: string | null };
type TrackerReplyCounts = { seeds: number; leechers: number; interval_s: number };
type TrackerEvent = TrackerCounts & TrackerReplyCounts & TrackerSource;
type ScrapeEvent = TrackerSource & { complete: number; incomplete: number; downloaded: number };
type PeerEvent = { endpoint: AlertEndpoint | null; socket_type: SocketType; incoming: boolean };
type Portmap = { protocol: PortmapProtocol; external_port: number; transport: PortmapTransport };
type Listen = { endpoint: AlertEndpoint | null; socket_type: SocketType };
type Empty = Record<never, never>;
type BlockEvent = { endpoint: AlertEndpoint | null; piece_index: number; block_index: number };
type DhtItemEvent = { seq: bigint; value_bytes: number; acknowledged: number };
type ProxyAssociationEvent = {
    source: ProxyAssociationSource | null;
    proxy_association: ProxyAssociationState | null;
    proxy_retries: number;
};
export type AnnounceEvent = "none" | "completed" | "started" | "stopped";

export type TorrentStateUpdate = Readonly<{
    state: TorrentState;
    paused: boolean;
    auto_managed: boolean;
    is_finished: boolean;
    is_seeding: boolean;
    has_metadata: boolean;
    seed_limit_reached: boolean;
    progress: number;
    progress_ppm: number;
    download_rate_bytes_s: number;
    upload_rate_bytes_s: number;
    num_peers: number;
    num_seeds: number;
    queue_position: number;
    total_download_bytes: bigint;
    total_upload_bytes: bigint;
    total_wanted_done_bytes: bigint;
}>;

export type DhtStats = Readonly<{
    nodes_ip4: number;
    nodes_ip6: number;
    searches_active: number;
    torrents: number;
    messages_in: bigint;
    messages_out: bigint;
    bytes_in: bigint;
    bytes_out: bigint;
}>;

export type AlertPayloads = {
    add_torrent: Empty;
    torrent_finished: Empty;
    torrent_paused: Empty;
    torrent_resumed: Empty;
    torrent_removed: Empty;
    torrent_error: Empty;
    state_changed: { previous_state: TorrentState; state: TorrentState };
    piece_finished: { piece_index: number };
    hash_failed: { piece_index: number };
    file_completed: { file_index: number };
    tracker_reply: TrackerEvent;
    tracker_error: TrackerEvent;
    tracker_warning: TrackerEvent;
    scrape_reply: ScrapeEvent;
    scrape_failed: TrackerSource;
    peer_connect: PeerEvent;
    peer_disconnected: PeerEvent;
    peer_ban: PeerEvent;
    peer_blocked: { endpoint: AlertEndpoint | null; reason: BlockReason; count: number };
    save_resume_data: { length_bytes: bigint };
    save_resume_data_failed: Empty;
    metadata_received: Empty;
    metadata_failed: Empty;
    dht_bootstrap: { nodes: number };
    portmap: Portmap;
    portmap_error: Portmap;
    external_ip: { external_address: string };
    listen_succeeded: Listen;
    listen_failed: Listen;
    performance: { warning: PerformanceWarning };
    stats: { interval_ms: number; uploaded_bytes: bigint; downloaded_bytes: bigint };
    alerts_dropped: { dropped_count: bigint; dropped_types: readonly AlertType[] };
    torrent_checked: Empty;
    dht_reply: TrackerCounts;
    file_error: {
        file_index?: number;
    };
    read_piece: { piece_index: number; length_bytes: bigint };
    storage_moved: Empty;
    storage_moved_failed: Empty;
    file_renamed: { file_index: number };
    file_rename_failed: { file_index: number };
    file_prio: Empty;
    state_update: { status: TorrentStateUpdate };
    session_stats: { counters: SessionStats };
    dht_stats: { stats: DhtStats };
    tracker_announce: TrackerSource & { event: AnnounceEvent };
    peer_error: PeerEvent;
    peer_snubbed: PeerEvent;
    peer_unsnubbed: PeerEvent;
    torrent_need_cert: Empty;
    lsd_peer: PeerEvent;
    incoming_connection: { endpoint: AlertEndpoint | null; socket_type: SocketType };
    block_finished: BlockEvent;
    block_downloading: BlockEvent;
    block_timeout: BlockEvent;
    unwanted_block: BlockEvent;
    url_seed: { web_seed_index: number };
    trackerid: TrackerSource;
    fastresume_rejected: Empty;
    lsd_error: Empty;
    i2p: Empty;
    socks5: ProxyAssociationEvent;
    dht_put: DhtItemEvent;
    dht_mutable_item: DhtItemEvent;
    dht_immutable_item: DhtItemEvent;
    udp_error: ProxyAssociationEvent;
};

export type AlertType = keyof AlertPayloads;

export type Alert = {
    [Type in AlertType]: Readonly<
        {
            type: Type;
            categories: readonly AlertCategory[];
            handle: number;
            timestamp_ms: number;
            error: ErrorCode | null;
        } & AlertPayloads[Type]
    >;
}[AlertType];

export type AlertOf<Type extends AlertType> = Extract<Alert, { type: Type }>;

export type AlertBatch = Readonly<{
    alerts: readonly Alert[];
    pending: number;
    dropped_total: bigint;
}>;

export type AlertStreamOptions = Readonly<{
    interval_ms?: number;
    signal?: AbortSignal;
    types?: readonly AlertType[];
}>;

export type AlertListenerOptions = Readonly<{
    interval_ms?: number;
    on_error?: (error: SdkError) => void;
}>;

export type PeerSource = "tracker" | "dht" | "pex" | "lsd" | "resume_data" | "incoming";
export type PeerFlag =
    | "interesting"
    | "choked"
    | "remote_interested"
    | "remote_choked"
    | "supports_extensions"
    | "outgoing_connection"
    | "handshake"
    | "connecting"
    | "on_parole"
    | "seed"
    | "optimistic_unchoke"
    | "snubbed"
    | "upload_only"
    | "endgame_mode"
    | "holepunched"
    | "i2p_socket"
    | "utp_socket"
    | "ssl_socket"
    | "rc4_encrypted"
    | "plaintext_encrypted";
export type ConnectionType = "standard_bittorrent" | "web_seed" | "http_seed" | "rtc";

export type PeerInfo = Readonly<{
    endpoint: AlertEndpoint | null;
    peer_id: string;
    client: string;
    flags: readonly PeerFlag[];
    source: readonly PeerSource[];
    connection_type: ConnectionType;
    interesting: boolean;
    choked: boolean;
    snubbed: boolean;
    seed: boolean;
    encrypted: boolean;
    utp: boolean;
    holepunched: boolean;
    incoming: boolean;
    upload_rate_bytes_s: number;
    download_rate_bytes_s: number;
    uploaded_bytes: bigint;
    downloaded_bytes: bigint;
    pieces_count: number;
    progress: number;
    connected_ms: number;
}>;

export type TorrentStatus = Readonly<{
    handle: number;
    state: TorrentState;
    paused: boolean;
    auto_managed: boolean;
    is_finished: boolean;
    is_seeding: boolean;
    has_metadata: boolean;
    seed_limit_reached: boolean;
    error: ErrorCode | null;
    progress: number;
    progress_ppm: number;
    num_pieces: number;
    pieces_verified: number;
    pieces_checked: number;
    total_wanted_bytes: bigint;
    total_wanted_done_bytes: bigint;
    download_rate_bytes_s: number;
    upload_rate_bytes_s: number;
    total_download_bytes: bigint;
    total_upload_bytes: bigint;
    all_time_download_bytes: bigint;
    all_time_upload_bytes: bigint;
    num_peers: number;
    num_seeds: number;
    num_complete: number;
    num_incomplete: number;
    distributed_full_copies: number;
    distributed_fraction: number;
    distributed_copies: number;
    next_announce_s: number;
    ratio: number;
    active_time_s: bigint;
    seeding_time_s: bigint;
    added_time_s: bigint;
    completed_time_s: bigint;
    queue_position: number;
}>;

export type SessionCounter =
    | "net.sent_payload_bytes"
    | "net.recv_payload_bytes"
    | "net.upload_rate"
    | "net.download_rate"
    | "ses.num_checking_torrents"
    | "ses.num_stopped_torrents"
    | "ses.num_downloading_torrents"
    | "ses.num_seeding_torrents"
    | "ses.num_queued_download_torrents"
    | "ses.num_queued_seeding_torrents"
    | "ses.num_error_torrents"
    | "peer.num_peers_connected"
    | "peer.num_tcp_peers"
    | "peer.num_utp_peers"
    | "peer.error_peers"
    | "peer.incoming_connections"
    | "net.has_incoming_connections"
    | "dht.dht_nodes"
    | "alerts.posted"
    | "alerts.dropped"
    | "alerts.queued"
    | "ip_filter.denied"
    | "tracker.announces"
    | "tracker.failures"
    | "ses.uptime_ms"
    | "ses.num_piece_passed"
    | "ses.num_piece_failed"
    | "peer.num_banned_peers"
    | "peer.disconnected_peers"
    | "ses.num_have_pieces"
    | "ses.num_total_pieces_added"
    | "peer.num_ssl_peers"
    | "peer.num_i2p_peers"
    | "peer.num_peers_down_interested"
    | "peer.num_peers_up_interested"
    | "peer.num_peers_up_unchoked"
    | "peer.num_peers_down_unchoked"
    | "dht.dht_torrents"
    | "dht.dht_messages_in"
    | "dht.dht_messages_out"
    | "dht.dht_bytes_in"
    | "dht.dht_bytes_out";

export type SessionStats = Readonly<Record<SessionCounter, bigint>>;

export type QueueStatus = Readonly<{
    handle: number;
    auto_managed: boolean;
    queue_position: number;
    seed_limit_reached: boolean;
}>;

export type AlertListeners = { [Type in AlertType]: (alert: AlertOf<Type>) => void } & {
    "*": (alert: Alert) => void;
};

export type AlertListener<Type extends keyof AlertListeners> = AlertListeners[Type];
