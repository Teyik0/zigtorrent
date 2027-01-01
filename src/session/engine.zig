const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const in_place = @import("../io/in_place.zig");
const certificate_chain = @import("../crypto/chain.zig");
const trust_bundle = @import("../crypto/trust_bundle.zig");
const utp_address = @import("../net/utp/address.zig");
const endpoint_module = @import("../net/endpoint.zig");
const Io = std.Io;
const accounting = @import("../tracker/download_accounting.zig");
const incoming_module = @import("incoming_seed.zig");
const incoming_listener = @import("incoming_listener.zig");
const runtime_module = @import("../io/runtime.zig");
const thread_budget = @import("../io/thread_budget.zig");
const magnet_module = @import("../torrent/magnet.zig");
const download = @import("magnet.zig");
const hybrid_magnet = @import("hybrid_magnet.zig");
const progress_module = @import("progress.zig");
const stream_module = @import("stream.zig");
pub const piece_controls = @import("piece_controls.zig");
const piece_view = @import("piece_view.zig");
const local_availability = @import("local_availability.zig");
const piece_module = @import("../torrent/piece.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const tcp = @import("../net/tcp.zig");
const bencode = @import("../bencode.zig");
const seed = @import("seed.zig");
const seed_utp_relay = @import("seed_utp_relay.zig");
const v2_seed = @import("v2_seed.zig");
const seed_monitor_module = @import("seed_monitor.zig");
const v2_magnet = @import("v2_magnet.zig");
const discovery = @import("discovery.zig");
const v2_download = @import("v2_download.zig");
const v2_metainfo = @import("../torrent/metainfo_v2.zig");
const v2_layout = @import("../torrent/v2_layout.zig");
const v2_storage = @import("../storage/v2.zig");
const v2_stream = @import("v2_stream.zig");
const v2_selection = @import("../torrent/v2_selection.zig");
const peer_metadata = @import("../peer/metadata.zig");
const auto_seed = @import("auto_seed.zig");
const auto_seed_v2 = @import("auto_seed_v2.zig");
const seed_host = @import("seed_host.zig");
const job_pool = @import("../io/job_pool.zig");
const tracker_tiers = @import("../tracker/tiers.zig");
const torrent_envelope = @import("torrent_envelope.zig");
const verified_piece = @import("../storage/verified_piece.zig");
const seed_mode_module = @import("seed_mode.zig");
const transfer_deadline = @import("transfer_deadline.zig");
const dht_listener = @import("../dht/listener.zig");
pub const dht_node = @import("../dht/node.zig");
const dht_monitor = @import("../dht/monitor.zig");
const udp_tracker = @import("../tracker/udp.zig");
const file_policy_module = @import("file_policy.zig");
const stream_ranges = @import("stream_ranges.zig");
const stream_reservations = @import("stream_reservations.zig");
const stream_fences = @import("stream_fences.zig");
const transfer_rates = @import("transfer_rates.zig");
const file_paths = @import("../storage/file_paths.zig");
const lsd_service = @import("../lsd/service.zig");
const lsd_interfaces = @import("../lsd/interfaces.zig");
const lsd_policy = @import("../lsd/policy.zig");
const webseed_sources = @import("webseed_sources.zig");
const natpmp_service = @import("../natpmp/service.zig");
const ip_filter_module = @import("../net/ip_filter_controller.zig");
const external_address_module = @import("../tracker/external_address.zig");
const dns_policy_module = @import("../tracker/dns_policy.zig");
const local_tracker = @import("../tracker/local_tracker.zig");
pub const dht_operations = @import("dht_operations.zig");
pub const port_mapping = @import("port_mapping.zig");
pub const peer_classes = @import("peer_classes.zig");
pub const check_queue = @import("check_queue.zig");
pub const ip_filter_rules = @import("../net/ip_filter_rules.zig");
pub const resume_data = @import("../storage/resume_data.zig");
const resume_session = @import("resume_session.zig");
const resume_controls = @import("resume_controls.zig");
const torrent_limits_module = @import("torrent_limits.zig");
const engine_memory = @import("engine_memory.zig");
const engine_tables = @import("engine_tables.zig");
const active_pool = @import("active_pool.zig");
const download_peers = @import("download_peers.zig");
const magnet_peers = @import("magnet_peers.zig");
const manual_peers = @import("manual_peers.zig");
const dial_control = @import("dial_control.zig");
const peer_candidates = @import("peer_candidates.zig");
const peer_wait = @import("peer_wait.zig");
const full_check = @import("../storage/full_check.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const choker = @import("choker.zig");
const class_rates = @import("class_rates.zig");
const files_module = @import("../storage/files.zig");
const storage_move = @import("../storage/move.zig");
const reselection = @import("../storage/reselection.zig");
const piece_stage = @import("../storage/piece_stage.zig");
const webseed_table = @import("../webseed/table.zig");
pub const utp_ingress = @import("utp_ingress.zig");
pub const swarm_utp_relay = @import("swarm_utp_relay.zig");
pub const dht_relay_module = @import("dht_relay.zig");
const utp_mux = @import("../net/utp/multiplexer.zig");
const udp_share = @import("../net/udp_share.zig");
const proxy_module = @import("../net/proxy/root.zig");
pub const rtc_swarm = @import("rtc_swarm.zig");

const swarm_module = @import("swarm.zig");
const mse_policy = @import("../net/mse/policy.zig");
pub const network_settings = @import("network_settings.zig");
pub const alerts = @import("alerts.zig");
pub const peer_stats = @import("peer_stats.zig");
pub const torrent_queue = @import("queue.zig");
const obfuscated_trackers = @import("obfuscated_trackers.zig");
pub const ssl_torrents = @import("ssl_torrents.zig");
pub const i2p_peers = @import("i2p_peers.zig");
pub const relay_origins = @import("relay_origins.zig");
const ssl_cert = @import("../torrent/ssl_cert.zig");
const announce_network = @import("../tracker/announce_network.zig");
const farewell_quiet_ms_default = @import("../tracker/farewell.zig").quiet_ms_default;
pub const tracker_status = @import("../tracker/tracker_status.zig");
pub const tracker_list_max = 2 * tracker_status.records_max;
pub const TrackerEntry = tracker_status.Published;
pub const TrackerEdit = tracker_status.Added;
pub const TrackerText = tracker_status.Text;
pub const local_data = @import("../torrent_hints/local_data.zig");
pub const SimilarTorrent = struct { handle: u32, reason: local_data.Reason };
pub const SwarmTuning = @import("download.zig").SwarmTuning;
pub const resume_bytes_max = resume_session.bytes_max;

pub const transfers_max = 2;
pub const transfers_capacity_max = engine_tables.transfers_capacity_max;
pub const active_transfers_default = active_pool.active_default_max;
pub const seed_peers_capacity_max = seed_monitor_module.peers_capacity_max;
pub const download_peers_capacity_max = download_peers.peers_capacity_max;
pub const download_peers_default = download_peers.peers_default_max;
pub const network_autostart_default = !builtin.is_test;
const legacy_seed_peers_max = 32;
pub const tick_interval_ms_default = 1000;
pub const tick_interval_ms_max = 60_000;
const tick_parked_interval_ms = tick_interval_ms_max;
const pool_trim_interval_ticks = 60;
const idle_ticks_before_trim = 2;
const magnet_peers_grace_ms = 5000;
pub const InitOptions = struct {
    transfers_limit: u16 = transfers_max,
    transfers_capacity: u16 = 0,
    active_transfers_max: u16 = 0,
    files_capacity: u32 = files_module.files_capacity_default,
    file_pool_size: u32 = files_module.file_pool_size_default,
    pieces_capacity: u32 = files_module.pieces_capacity_default,
    piece_deadlines_max: u32 = piece_controls.deadlines_default,
    seed_connections_max: u8 = seed_monitor_module.active_connections_max,
    v2_peers_max: u8 = v2_download.peers_default,
    download_peers_max: u8 = download_peers_default,
    metadata_bytes_max: u32 = engine_memory.metadata_bytes_default,
    dht_autostart: ?DhtListen = null,
    network_autostart: bool = network_autostart_default,
    dht_system_resolver: bool = network_autostart_default,

    fn slot_count(self: InitOptions) u16 {
        return @max(self.transfers_limit, self.transfers_capacity);
    }

    fn active_count(self: InitOptions) u16 {
        if (self.active_transfers_max != 0) return self.active_transfers_max;
        return @min(self.slot_count(), active_transfers_default);
    }

    fn tables(self: InitOptions) engine_tables.Options {
        return .{ .slots = self.slot_count(), .active = self.active_count() };
    }

    pub fn workers_requested(self: InitOptions) u32 {
        const seed_peers: u32 = self.seed_connections_max;
        const download_peers_count: u32 = self.download_peers_max;
        const active: u32 = self.active_count();
        const legacy = seed_peers <= legacy_seed_peers_max and
            active <= active_transfers_default and download_peers_count <= download_peers_default;
        if (legacy) return runtime_module.workers_max;
        const extra_peers = if (download_peers_count > download_peers_default)
            active * download_peers_count
        else
            0;
        return runtime_module.workers_max + seed_peers + 4 * active + extra_peers;
    }

    pub fn workers(self: InitOptions, threads_available: u32) !u32 {
        if (threads_available < runtime_module.workers_max) return error.ThreadLimitReached;
        const ceiling = @min(threads_available, runtime_module.workers_capacity_max);
        return @min(self.workers_requested(), ceiling);
    }

    pub fn peer_connections_ceiling(self: InitOptions, workers_granted: u32) u32 {
        if (workers_granted >= self.workers_requested()) return std.math.maxInt(u32);
        const reserved = runtime_module.workers_max + 4 * @as(u32, self.active_count());
        return @max(workers_granted -| reserved, workers_granted / 2);
    }

    fn rtc_slot_count(self: InitOptions) usize {
        const wanted = @as(usize, self.active_count()) * rtc_swarm.slots_per_torrent;
        return if (wanted > rtc_swarm.slots_max) wanted else 0;
    }

    fn checks_reserved(self: InitOptions) u16 {
        const without_workspace = self.slot_count() -| self.active_count();
        return @min(without_workspace, check_queue.active_checking_max);
    }

    fn active_memory(self: InitOptions) active_pool.Options {
        return .{
            .count = self.active_count(),
            .checks = self.checks_reserved(),
            .seed_peers_max = self.seed_connections_max,
            .download_peers_max = self.download_peers_max,
        };
    }

    fn slot_memory(self: InitOptions) engine_memory.Options {
        return .{
            .files_capacity = self.files_capacity,
            .metadata_bytes_max = self.metadata_bytes_max,
            .deadlines_capacity = self.piece_deadlines_max,
            .seed_peers_max = self.seed_connections_max,
            .download_peers_max = self.download_peers_max,
        };
    }

    fn memory(self: InitOptions) files_module.MemoryOptions {
        return .{
            .files_capacity = self.files_capacity,
            .file_pool_size = self.file_pool_size,
            .pieces_capacity = self.pieces_capacity,
        };
    }
};

pub const MoveFlags = enum {
    always_replace_files,
    fail_if_exist,
    dont_replace,
    reset_save_path,
    reset_save_path_unchecked,
};
pub const MoveReport = storage_move.Report;
pub const WebseedKind = @import("../torrent/webseed.zig").Kind;
pub const WebseedSnapshot = webseed_table.Snapshot;
pub const WebseedRequest = struct {
    url: []const u8,
    kind: WebseedKind = .url_list,
    address: ?Io.net.IpAddress = null,
};

pub const MemoryReport = struct {
    slots: u32,
    slot_bytes: usize,
    slot_storage_bytes: usize,
    stamp_storage_bytes: usize,
    slot_startup_bytes: usize,
    resume_bytes: usize,
    total_bytes: usize,
    active_slots: u32 = 0,
    active_slots_used: u32 = 0,
    active_entry_bytes: usize = 0,
    download_peer_bytes: usize = 0,
    tables_bytes: usize = 0,
};
pub const path_bytes_max = engine_memory.path_bytes_max;
pub const read_bytes_max = 65536;
pub const torrent_bytes_max = peer_metadata.metadata_bytes_max;
pub const torrent_bytes_limit = torrent_envelope.bytes_max;
pub const listen_address_bytes_max = 128;
pub const tls_root_bytes_max = @import("../crypto/trust_bundle.zig").bytes_max;

pub const FileRange = struct { file_index: u32, offset_bytes: u64, length_bytes: u64 };
pub const PieceDeadline = struct {
    piece_index: u32,
    deadline_ms: u32,
    alert_when_available: bool = false,
};
pub const PieceRead = struct { piece_index: u32, offset_bytes: u64 = 0 };
pub const ReserveRange = struct {
    file_index: u32,
    offset_bytes: u64,
    length_bytes: u64,
    lookahead_bytes: u32 = stream_module.lookahead_bytes,
    ttl_ms: u32 = stream_reservations.ttl_ms_default,
};
pub const ReservedRead = struct {
    reservation: u64,
    fence: u64,
    offset_bytes: u64,
    length_bytes: u64,
};

pub const State = enum(u32) { empty, running, paused, complete, failed };
pub const Mode = enum(u32) { download, seed };
pub const SeedAfterDownload = download.SeedAfterDownload;
pub const WebseedSource = webseed_sources.Source;

pub const TrackerOptions = struct {
    scrape_interval_ms: u32 = 0,
    fanout: tracker_tiers.Fanout = .{},
    dns_policy: bool = false,
    dns_policy_server: ?Io.net.IpAddress = null,
};

pub const Start = struct {
    webseeds: []const WebseedSource = &.{},
    file_paths: ?*const file_paths.Mapping = null,
    defer_storage: bool = false,
    keep_discovering: bool = false,
    dynamic_selection: bool = false,
    magnet: []const u8,
    torrent: ?[]const u8 = null,
    output_path: []const u8,
    timeout_ms: u32 = 30000,
    peer_timeout_ms: u32 = 3000,
    source_timeout_ms: u32 = 3000,
    resume_existing: bool = false,
    dht_bootstrap: ?Io.net.IpAddress = null,
    tls_root_der: []const u8 = &.{},
    seed_after_download: ?SeedAfterDownload = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    tracker: TrackerOptions = .{},
    swarm: SwarmTuning = .{},
    resume_data: []const u8 = &.{},
    selected_set: ?[]const u64 = null,
    file_priorities: []const u8 = &.{},
    sequential_download: bool = false,
};

pub const StartV2 = struct {
    webseeds: []const WebseedSource = &.{},
    file_paths: ?*const file_paths.Mapping = null,
    defer_storage: bool = false,
    keep_discovering: bool = false,
    dynamic_selection: bool = false,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    torrent: []const u8,
    address: Io.net.IpAddress,
    output_path: []const u8,
    timeout_ms: u32 = 30000,
    resume_existing: bool = false,
    selected_files: ?u64 = null,
    seed_after_download: ?SeedAfterDownload = null,
    tls_root_der: []const u8 = &.{},
    dht_bootstrap: ?Io.net.IpAddress = null,
    tracker: TrackerOptions = .{},
    resume_data: []const u8 = &.{},
    selected_set: ?[]const u64 = null,
    file_priorities: []const u8 = &.{},
    sequential_download: bool = false,
    share_mode: ?swarm_module.ShareMode = null,
    swarm: SwarmTuning = .{},
};

const V2Workspace = v2_magnet.Workspace;
const v1_selection = @import("../torrent/selection.zig");
const v2_selection_mask_files_max = v1_selection.files_max;
pub const v2_selection_files_max = v2_metainfo.files_max;
pub const v2_selection_words_max = (v2_selection_files_max + 63) / 64;

const V2Magnet = struct {
    info_hash: [32]u8,
    source_timeout_ms: u32,
    dht_bootstrap: ?Io.net.IpAddress,
    cache: v2_magnet.Cache = .{},
};

pub const TransportRequest = struct { transport: tcp.Transport, fallback: bool };

pub const StartSeed = struct {
    super_seeding: bool = false,
    file_paths: ?*const file_paths.Mapping = null,
    torrent: []const u8,
    source_path: []const u8,
    transport: tcp.Transport = .tcp,
    transport_auto: bool = false,
    address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    peer_timeout_ms: u32 = 30000,
    connections_limit: u16 = 0,
    announce_trackers: bool = true,
    tracker_timeout_ms: u32 = 3000,
    dht_bootstrap: ?Io.net.IpAddress = null,
    tls_root_der: []const u8 = &.{},
    dht_timeout_ms: u32 = 3000,
    tracker: TrackerOptions = .{},
    seed_mode: bool = false,
    choking: ?choker.Config = null,
    encryption: ?mse_policy.Settings = null,
    resume_data: []const u8 = &.{},
    check_full: bool = false,
};

const SeedWorkspace = struct {
    server: seed.Workspace,
};

const V2SeedWorkspace = struct {
    server: v2_seed.Workspace,
};

const Workspace = struct {
    const bytes_max = @max(
        @sizeOf(V2Workspace),
        @sizeOf(download.Workspace),
        @sizeOf(SeedWorkspace),
        @sizeOf(V2SeedWorkspace),
    );
    const alignment_bytes = @max(
        @alignOf(V2Workspace),
        @alignOf(download.Workspace),
        @alignOf(SeedWorkspace),
        @alignOf(V2SeedWorkspace),
    );

    bytes: [bytes_max]u8 align(alignment_bytes) = undefined,

    fn download_workspace(self: *Workspace) *download.Workspace {
        return @ptrCast(&self.bytes);
    }

    fn v2_workspace(self: *Workspace) *V2Workspace {
        return @ptrCast(&self.bytes);
    }

    fn v2_seed_workspace(self: *Workspace) *V2SeedWorkspace {
        return @ptrCast(&self.bytes);
    }

    fn seed_workspace(self: *Workspace) *SeedWorkspace {
        return @ptrCast(&self.bytes);
    }
};

const ActivePool = active_pool.Pool(Workspace);
const Magnet = magnet_module.Magnet;

const Admission = struct {
    sources: discovery.Workspace,
    dht: @import("../dht/lookup.zig").Workspace,
};

const Imported = struct {
    source: []const u8,
    magnet: magnet_module.Magnet,
    scratch: *Admission,
};

pub const Snapshot = struct {
    handle: u32,
    state: State,
    progress: progress_module.Snapshot,
    error_name: []const u8,
    mode: Mode,
    network: seed_monitor_module.Snapshot,
    wanted: Wanted = .{},
};

const Wanted = struct { total_bytes: u64 = 0, done_bytes: u64 = 0 };

pub const TorrentStatus = struct {
    handle: u32,
    state: alerts.TorrentState,
    paused: bool,
    auto_managed: bool,
    finished: bool,
    seeding: bool,
    has_metadata: bool,
    seed_limit_reached: bool,
    error_name: []const u8,
    progress_ppm: u32,
    piece_count: u32,
    pieces_verified: u32,
    pieces_checked: u32,
    total_wanted_bytes: u64,
    total_wanted_done_bytes: u64,
    download_rate_bytes_s: u32,
    upload_rate_bytes_s: u32,
    total_download_bytes: u64,
    total_upload_bytes: u64,
    all_time_download_bytes: u64,
    all_time_upload_bytes: u64,
    num_peers: u32,
    num_seeds: u32,
    num_complete: i32,
    num_incomplete: i32,
    distributed_full_copies: i32,
    distributed_fraction_ppm: u32,
    next_announce_s: i32,
    ratio_ppm: u64,
    active_time_s: i64,
    seeding_time_s: i64,
    added_time_s: i64,
    completed_time_s: i64,
    queue_position: i32,
};

pub const SessionStats = struct {
    sent_payload_bytes: u64 = 0,
    recv_payload_bytes: u64 = 0,
    upload_rate_bytes_s: u64 = 0,
    download_rate_bytes_s: u64 = 0,
    num_checking_torrents: u64 = 0,
    num_stopped_torrents: u64 = 0,
    num_downloading_torrents: u64 = 0,
    num_seeding_torrents: u64 = 0,
    num_queued_download_torrents: u64 = 0,
    num_queued_seeding_torrents: u64 = 0,
    num_error_torrents: u64 = 0,
    num_peers_connected: u64 = 0,
    num_tcp_peers: u64 = 0,
    num_utp_peers: u64 = 0,
    error_peers: u64 = 0,
    incoming_connections: u64 = 0,
    has_incoming_connections: u64 = 0,
    dht_nodes: u64 = 0,
    alerts_posted: u64 = 0,
    alerts_dropped: u64 = 0,
    alerts_queued: u64 = 0,
    ip_filter_denied: u64 = 0,
    tracker_announces: u64 = 0,
    tracker_failures: u64 = 0,
    uptime_ms: u64 = 0,
    num_piece_passed: u64 = 0,
    num_piece_failed: u64 = 0,
    num_banned_peers: u64 = 0,
    disconnected_peers: u64 = 0,
    num_have_pieces: u64 = 0,
    num_total_pieces_added: u64 = 0,
    num_ssl_peers: u64 = 0,
    num_i2p_peers: u64 = 0,
    num_peers_down_interested: u64 = 0,
    num_peers_up_interested: u64 = 0,
    num_peers_up_unchoked: u64 = 0,
    num_peers_down_unchoked: u64 = 0,
    dht_torrents: u64 = 0,
    dht_messages_in: u64 = 0,
    dht_messages_out: u64 = 0,
    dht_bytes_in: u64 = 0,
    dht_bytes_out: u64 = 0,
};

pub const session_counters_count = @typeInfo(SessionStats).@"struct".field_names.len;

comptime {
    std.debug.assert(session_counters_count <= alerts.counters_max);
}

pub const QueueStatus = struct {
    handle: u32,
    auto_managed: bool,
    queue_position: i32,
    seed_limit_reached: bool,
};

pub const QueueCommand = union(enum) {
    status,
    set_auto_managed: bool,
    move: torrent_queue.Move,
};

const Inbound = @import("incoming_tcp.zig").Inbound;

const SslIdentity = struct {
    info_hash: [20]u8,
    alias: ?[20]u8 = null,
    info: []const u8,
    name: []const u8,
};

fn ssl_identity(slot: *const Slot) !SslIdentity {
    if (!slot.v2) {
        const torrent = slot.v1_torrent() catch |err| blk: {
            if (err != error.MetadataNotReady or slot.mode != .download) return err;
            break :blk slot.live.metadata() catch return err;
        };
        return .{
            .info_hash = torrent.info_hash,
            .info = try torrent.info_bytes(),
            .name = try span_bytes(torrent.source, torrent.name),
        };
    }
    const torrent = if (slot.v2_magnet == null)
        &slot.v2_torrent
    else
        &(slot.live.metadata_v2() catch return error.MetadataNotReady);
    const truncated = torrent.info_hash[0..20].*;
    const info = try span_bytes(torrent.source, torrent.info);
    const name = try span_bytes(torrent.source, torrent.name);
    const hybrid = torrent.hybrid orelse
        return .{ .info_hash = truncated, .info = info, .name = name };
    return .{ .info_hash = hybrid.info_hash, .alias = truncated, .info = info, .name = name };
}

fn span_bytes(source: []const u8, span: bencode.Span) ![]const u8 {
    if (span.start > span.end or span.end > source.len) return error.InvalidMetadataSpan;
    return source[span.start..span.end];
}

fn slot_peer_filter(slot: *const Slot) ?*ip_filter_module.Controller {
    return if (slot.v2) slot.v2_options.peer_filter else slot.options.peer_filter;
}

const cold_alignment = 64;
const ready_pieces_max = piece_controls.reads_max + piece_controls.deadlines_max;
const slot_page_alignment = 16 * 1024;
const slot_head_alignment = 32;
const slot_live_alignment = 16;
const SwarmSubscription = network_settings.swarm_settings.Subscription;
const upload_requests_max = @import("upload_rates.zig").requests_max;

const ColdSlot = struct {
    mirror_board: tracker_status.Board.Storage = .{},
    tracker_board: tracker_status.Board.Storage = .{},
    obfuscated: [obfuscated_trackers.bytes_max]u8 = undefined,
    tracker_dns: dns_policy_module.Resolver = undefined,
    pex: @import("v2_pex_publish.zig").Registry = undefined,
    peer_table: peer_stats.Storage = .{},
    bans: resume_controls.BanRecords = .{},
    streams: @import("stream_control.zig").Control = undefined,
    inboxes: stream_module.InboxRecords = .{},
    webseeds: webseed_sources.Sources align(slot_page_alignment) = undefined,
    file_paths: file_paths.Mapping = undefined,
    start_catalog: tracker_tiers.Catalog = undefined,
    parameters: [magnet_module.parameters_max]magnet_module.Parameter = undefined,
    verified_bits: [stream_module.pieces_max / 8]u8 = undefined,
    peer_list: peer_candidates.Pool = undefined,
};

test "engine slot: cold bodies fill whole pages ahead of the hot fields" {
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(Slot, "cold"));
    try std.testing.expectEqual(@as(usize, 0), @sizeOf(ColdSlot) % slot_page_alignment);
}

test "engine slot: head fields and the live head share the first hot page" {
    @setEvalBranchQuota(100_000);
    const info = @typeInfo(Slot).@"struct";
    const live_start = @offsetOf(Slot, "live");
    var head_end: usize = 0;
    inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, attrs| {
        if (attrs.@"align" == slot_head_alignment) {
            const start = @offsetOf(Slot, name);
            try std.testing.expect(start >= @sizeOf(ColdSlot));
            head_end = @max(head_end, start + @sizeOf(Field));
        }
    }
    try std.testing.expect(head_end <= live_start);
    const verified_start = live_start + @offsetOf(stream_module.Live, "verified");
    try std.testing.expect(verified_start < @sizeOf(ColdSlot) + slot_page_alignment);
}

const Slot = struct {
    cold: ColdSlot align(slot_page_alignment) = .{},
    webseeds_ready: bool align(slot_head_alignment) = false,
    mirror_board: tracker_status.Board align(slot_head_alignment) = .{},
    tracker_board: tracker_status.Board align(slot_head_alignment) = .{},
    file_paths_mapped: bool align(slot_head_alignment) = false,
    memory: engine_memory.SlotMemory align(slot_head_alignment) = .{},
    storage_memory: files_module.Memory align(slot_head_alignment) = .{},
    storage_tuning: files_module.Tuning align(slot_head_alignment) = .{},
    web_seeds_deferred: bool align(slot_head_alignment) = false,
    handle: u32 align(slot_head_alignment) = 0,
    handle_next: u32 align(slot_head_alignment) = 0,
    handle_indexed: bool align(slot_head_alignment) = false,
    state: State align(slot_head_alignment) = .empty,
    future: ?Io.Future(void) align(slot_head_alignment) = null,
    done: std.atomic.Value(bool) align(slot_head_alignment) = .init(false),
    done_after_flush: std.atomic.Value(bool) align(slot_head_alignment) = .init(false),
    failure: ?anyerror align(slot_head_alignment) = null,
    progress: progress_module.Progress align(slot_head_alignment) = .{},
    global_progress: progress_module.Progress align(slot_head_alignment) = .{},
    dynamic_selection: bool align(slot_head_alignment) = false,
    live: stream_module.Live align(slot_live_alignment) = .{},
    file_policy: file_policy_module.Controller align(slot_head_alignment) = .{},
    seed_monitor: seed_monitor_module.Monitor align(slot_head_alignment) = .{},
    mode: Mode align(slot_head_alignment) = .download,
    v2: bool align(slot_head_alignment) = false,
    v2_magnet: ?V2Magnet align(slot_head_alignment) = null,
    hybrid_cache: hybrid_magnet.Cache = .{},
    v2_torrent: v2_metainfo.Torrent = undefined,
    v2_options: v2_download.Options = undefined,
    seed_torrent: torrent_module.Torrent align(slot_head_alignment) = undefined,
    seed_address: Io.net.IpAddress align(slot_head_alignment) = .{ .ip4 = .loopback(0) },
    seed_timeout_ms: u32 align(slot_head_alignment) = 30000,
    seed_transport: tcp.Transport align(slot_head_alignment) = .tcp,
    seed_transport_auto: bool align(slot_head_alignment) = false,
    rtc_bridge_pending: bool align(slot_head_alignment) = false,
    relay_opened_seen: u64 align(slot_head_alignment) = 0,
    relay_origins: ?*relay_origins.Table align(slot_head_alignment) = null,
    transport_request: ?TransportRequest align(slot_head_alignment) = null,
    shared_incoming: ?incoming_listener.Binding align(slot_head_alignment) = null,
    seed_connections_limit: u16 align(slot_head_alignment) = 0,
    seed_announce_trackers: bool align(slot_head_alignment) = true,
    seed_tracker_timeout_ms: u32 align(slot_head_alignment) = 3000,
    seed_dht_bootstrap: ?Io.net.IpAddress align(slot_head_alignment) = null,
    seed_dht_timeout_ms: u32 align(slot_head_alignment) = 3000,
    tracker_policy: seed.TrackerPolicy align(slot_head_alignment) = .{},
    pex_dirty: bool align(slot_head_alignment) = true,
    active: ?*ActivePool.Entry align(slot_head_alignment) = null,
    waiting_active: bool align(slot_head_alignment) = false,
    scratch_trimmed: bool align(slot_head_alignment) = false,
    queued_at_add: bool align(slot_head_alignment) = false,
    first_check_due: bool align(slot_head_alignment) = false,
    incoming: incoming_module.Manager align(slot_head_alignment) = .{},
    tls_roots: []const u8 align(slot_head_alignment) = &.{},
    uri_length: usize align(slot_head_alignment) = 0,
    path_length: usize align(slot_head_alignment) = 0,
    select_only_v1_indices: ?bool align(slot_head_alignment) = null,
    cached_magnet: ?magnet_module.Magnet = null,
    export_catalog: tracker_tiers.Catalog align(slot_head_alignment) = .{},
    options: download.Options align(slot_head_alignment) = .{ .output_path = "" },
    seed_mode: bool align(slot_head_alignment) = false,
    seed_choking: ?choker.Config align(slot_head_alignment) = null,
    seed_settings_live: ?SwarmSubscription align(slot_head_alignment) = null,
    seed_upload_requests_max: u32 align(slot_head_alignment) = upload_requests_max,
    seed_encryption: mse_policy.Settings align(slot_head_alignment) = .{},
    network_proxy: ?@import("../net/proxy/root.zig").Config align(slot_head_alignment) = null,
    obfuscated: obfuscated_trackers.Table align(slot_head_alignment) = .{},
    announce: announce_network.Network align(slot_head_alignment) = .{},
    seed_peer_filter: ?*ip_filter_module.Controller align(slot_head_alignment) = null,
    totals: resume_session.Totals align(slot_head_alignment) = .{},
    resume_controls: resume_controls.Controls align(slot_head_alignment) = .{},
    resume_length: usize align(slot_head_alignment) = 0,
    resume_priorities_len: u32 align(slot_head_alignment) = 0,
    start_selection: ?file_policy_module.Initial align(slot_head_alignment) = null,
    resume_priorities_pending: bool align(slot_head_alignment) = false,
    resume_trackers: bool align(slot_head_alignment) = false,
    observed_uploaded_bytes: u64 align(slot_head_alignment) = 0,
    observed_received_bytes: u64 align(slot_head_alignment) = 0,
    check_seen_verifying: bool align(slot_head_alignment) = false,
    class_limiter: ?*class_rates.Limiter align(slot_head_alignment) = null,
    seed_verified: ?[]const u8 align(slot_head_alignment) = null,
    files_checked: ?full_check.Identity align(slot_head_alignment) = null,
    files_unchanged: bool align(slot_head_alignment) = false,
    alert_sink: alerts.Sink align(slot_head_alignment) = .{},
    failure_alerted: std.atomic.Value(bool) align(slot_head_alignment) = .init(false),
    posted_update: ?alerts.StatusUpdate align(slot_head_alignment) = null,
    tracker_tuning: @import("download.zig").TrackerTuning align(slot_head_alignment) = .{},
    peer_fingerprint: @import("../peer/peer_id.zig").Fingerprint align(slot_head_alignment) = .{},
    client_version: @import("../peer/extension.zig").ClientVersion align(slot_head_alignment) = .{},
    watch: alerts.Watch align(slot_head_alignment) = .{},
    peers: peer_stats.Table align(slot_head_alignment) = .{},
    auto_managed: bool align(slot_head_alignment) = false,
    seed_limit_reached: bool align(slot_head_alignment) = false,
    started_ms: i64 align(slot_head_alignment) = 0,
    read_trust_epoch: Io.Timestamp align(slot_head_alignment) = .{ .nanoseconds = 0 },
    active_remainder_ms: i64 align(slot_head_alignment) = 0,
    seeding_remainder_ms: i64 align(slot_head_alignment) = 0,
    dht_handle: ?dht_node.Handle align(slot_head_alignment) = null,
    dht_handle_v2: ?dht_node.Handle align(slot_head_alignment) = null,
    dht_eligible: bool align(slot_head_alignment) = false,
    dht_seed: bool align(slot_head_alignment) = false,
    dht_port: ?u16 align(slot_head_alignment) = null,
    local_tracker_generation: u32 align(slot_head_alignment) = 0,
    upload_mode: std.atomic.Value(bool) align(slot_head_alignment) = .init(false),
    apply_ip_filter_to_trackers: bool align(slot_head_alignment) = true,
    route_handle: u32 align(slot_head_alignment) = 0,
    host_entry: ?*job_pool.Entry align(slot_head_alignment) = null,
    resume_after_relisten: bool align(slot_head_alignment) = false,
    magnet_peers_due_ms: i64 align(slot_head_alignment) = 0,
    manual_peers_ready: bool align(slot_head_alignment) = false,
    manual_peers: manual_peers.Book = .{},
    peer_list_ready: bool align(slot_head_alignment) = false,
    announces: torrent_queue.Announces align(slot_head_alignment) = .{},
    tracker_admitted: std.atomic.Value(bool) align(slot_head_alignment) = .init(true),
    finished_seen: bool align(slot_head_alignment) = false,
    awaiting_peers: std.atomic.Value(bool) align(slot_head_alignment) = .init(false),
    peer_retry_due_ms: i64 align(slot_head_alignment) = 0,
    peer_retries: u8 align(slot_head_alignment) = 0,
    transfer_deadline_ms: i64 align(slot_head_alignment) = 0,
    transfer_deadline_held: bool align(slot_head_alignment) = false,
    check_full: bool align(slot_head_alignment) = false,
    check_then_pause: bool align(slot_head_alignment) = false,
    seed_partial: std.atomic.Value(bool) align(slot_head_alignment) = .init(false),
    seed_check_due: std.atomic.Value(bool) align(slot_head_alignment) = .init(false),
    route_listener: ?*incoming_listener.Listener align(slot_head_alignment) = null,
    download_route: ?incoming_listener.Route align(slot_head_alignment) = null,
    ssl_route: ?ssl_torrents.PeerRoute align(slot_head_alignment) = null,
    path: *[path_bytes_max]u8 align(slot_head_alignment) = undefined,
    uri: [magnet_module.source_bytes_max]u8 = undefined,
    decoded: [magnet_module.source_bytes_max]u8 = undefined,
    tls_root: [tls_root_bytes_max]u8 = undefined,

    fn prepare(self: *Slot) void {
        in_place.assign_defaults(Slot, self);
    }

    fn prepare_zeroed(self: *Slot) void {
        in_place.assign_defaults_zeroed(Slot, self);
    }

    fn attach_memory(
        self: *Slot,
        memory: engine_memory.SlotMemory,
        storage: files_module.Memory,
    ) !void {
        self.memory = memory;
        self.storage_memory = storage;
        try self.file_policy.attach_memory(memory.policy);
        self.file_policy.attach_streams(&self.cold.streams);
        self.mirror_board.attach(&self.cold.mirror_board);
        self.tracker_board.attach(&self.cold.tracker_board);
        self.watch.seen_bits = memory.seen_bits();
        self.path = memory.path_bytes();
        self.watch.seen_dirty = false;
        self.pex_dirty = false;
        self.obfuscated.bytes = &self.cold.obfuscated;
        self.live.pieces.attach(memory.pieces);
        self.live.bind_inboxes(&self.cold.inboxes);
        self.peers.bind(&self.cold.peer_table);
        self.peers.attach(memory.peer_entries);
        self.resume_controls.bans.bind(&self.cold.bans);
    }

    fn manual_book(self: *Slot) *manual_peers.Book {
        if (!self.manual_peers_ready) {
            self.manual_peers.clear();
            self.manual_peers_ready = true;
        }
        return &self.manual_peers;
    }

    fn forget_peer_list(self: *Slot) void {
        if (self.peer_list_ready) lazy_memory.discard(std.mem.asBytes(&self.cold.peer_list));
        self.peer_list_ready = false;
    }

    fn close_webseeds(self: *Slot) void {
        if (!self.webseeds_ready) return;
        self.cold.webseeds.close();
        lazy_memory.discard(std.mem.asBytes(&self.cold.webseeds));
        self.webseeds_ready = false;
    }

    fn trim_scratch(self: *Slot) void {
        if (self.scratch_trimmed) return;
        self.scratch_trimmed = true;
        lazy_memory.discard(self.memory.metadata.nodes);
    }

    fn reset_incoming(self: *Slot) void {
        if (self.pex_dirty) in_place.assign_defaults(
            @TypeOf(self.cold.pex),
            &self.cold.pex,
        );
        self.pex_dirty = false;
        self.incoming = .{ .pex = &self.cold.pex };
    }

    fn detached(self: *const Slot) bool {
        return self.state == .empty and self.active == null and self.future == null and
            self.host_entry == null and
            self.incoming.future == null and self.incoming.dht_future == null and
            self.incoming.server == null and !self.handle_indexed;
    }

    fn work(self: *Slot) *Workspace {
        return &self.active.?.work;
    }

    fn scratch_work(self: *Slot) *Workspace {
        std.debug.assert(!self.storage_in_work());
        return self.work();
    }

    fn storage_in_work(self: *const Slot) bool {
        const entry = self.active orelse return false;
        if (!self.live.storage_ready.load(.acquire)) return false;
        const storage = switch (self.live.storage) {
            .single => return false,
            .multi => |value| @intFromPtr(value),
        };
        const first = @intFromPtr(&entry.work.bytes);
        return storage >= first and storage < first + Workspace.bytes_max;
    }

    pub fn auto_seed_workspace(self: *Slot) *auto_seed.Workspace {
        return &self.active.?.auto_seed;
    }

    fn seed_arena(self: *const Slot) ?@import("seed_peers.zig").Arena {
        const entry = self.active orelse return null;
        return entry.head.seed_arena;
    }

    fn download_arena(self: *const Slot) ?download_peers.Arena {
        const entry = self.active orelse return null;
        return entry.head.download_arena;
    }

    fn host(self: *Slot) *seed_host.Host {
        return &self.active.?.head.host;
    }

    fn reclaim_download(
        context: *anyopaque,
        io: Io,
        stash: ?*@import("seed_handoff.zig").Stash,
    ) void {
        const self: *Slot = @ptrCast(@alignCast(context));
        if (self.mode != .download) return;
        const entry = self.active orelse return;
        var kept: active_pool.Kept = .{};
        if (self.live.storage_ready.load(.acquire)) switch (self.live.storage) {
            .single => {},
            .multi => |value| kept.add(std.mem.asBytes(value)),
        };
        if (stash) |value| value.keep_memory(io, &kept);
        entry.discard_download(&kept);
    }

    fn queue_for_active(self: *Slot) void {
        self.failure = null;
        self.state = .paused;
        self.waiting_active = true;
        self.queued_at_add = true;
    }

    fn active_releasable(self: *const Slot) bool {
        if (self.active == null) return false;
        if (self.state == .empty) return true;
        if (self.future != null or self.state == .running) return false;
        if (self.mode == .seed) return true;
        const incoming = &self.incoming;
        return incoming.future == null and incoming.dht_future == null and
            incoming.server == null and incoming.prepared == .none;
    }

    fn bind_workspace(self: *Slot) void {
        if (self.mode != .download) return;
        const arena = self.seed_arena();
        self.options.seed_workspace = self.auto_seed_workspace();
        self.options.seed_host = self.host();
        self.options.seed_peer_arena = arena;
        self.options.seed_peers_max = if (arena) |value| value.peers_count else 0;
        self.options.peer_memory = self.download_arena();
        self.v2_options.peer_memory = self.download_arena();
        self.v2_options.jobs = self.tracker_policy.jobs;
        if (self.v2) {
            const resolver = &self.work().v2_workspace().resolver;
            self.v2_options.pex_nodes = &resolver.metadata.nodes;
        }
        if (self.incoming.config) |*config| config.workspace = self.auto_seed_workspace();
    }

    const DownloadReset = struct {
        dynamic_selection: bool,
        defer_storage: bool,
        keep_discovering: bool,
        v2: bool,
        sequential: bool,
    };

    fn reset_download(self: *Slot, options: DownloadReset) void {
        self.progress.reset();
        self.file_policy.reset();
        self.dynamic_selection = options.dynamic_selection;
        self.global_progress.reset();
        self.live.reset();
        self.live.admission_required = options.defer_storage;
        self.live.keep_discovering = options.keep_discovering;
        self.live.pieces.set_sequential(options.sequential);
        self.seed_monitor.reset();
        self.mode = .download;
        self.v2 = options.v2;
    }

    fn configure_tracker(
        self: *Slot,
        options: TrackerOptions,
        shared: *external_address_module.ExternalAddress,
    ) !void {
        try validate_tracker(options);
        if (options.dns_policy) {
            in_place.assign_defaults(dns_policy_module.Resolver, &self.cold.tracker_dns);
            self.cold.tracker_dns.server = options.dns_policy_server;
        }
        self.tracker_policy = .{
            .fanout = options.fanout,
            .scrape_interval_ms = options.scrape_interval_ms,
            .dns_policy = if (options.dns_policy) &self.cold.tracker_dns else null,
            .external_address = shared,
        };
        self.options.tracker_policy = self.tracker_policy;
    }

    fn attach_webseeds(self: *Slot) void {
        const ready = self.webseeds_ready;
        self.options.webseeds = if (ready) self.cold.webseeds.view(self.tls_roots) else null;
        if (self.v2) self.v2_options.webseeds = self.options.webseeds;
    }

    fn set_path(self: *Slot, path: []const u8) void {
        @memcpy(self.path[0..path.len], path);
        self.path_length = path.len;
        const output = self.path[0..self.path_length];
        self.options.output_path = output;
        if (self.v2) self.v2_options.output_path = output;
        if (self.mode != .download) return;
        self.options.resume_existing = true;
        if (self.v2) self.v2_options.resume_existing = true;
    }

    fn torrent_input(self: *Slot, source: []const u8) ![]const u8 {
        if (source.len > self.memory.torrent_bytes.len) return error.InputTooLarge;
        const input = self.memory.torrent_bytes[0..source.len];
        @memmove(input, source);
        return input;
    }

    fn select_only(self: *Slot, magnet: magnet_module.Magnet) !magnet_module.Magnet {
        self.select_only_v1_indices = null;
        const files = try v1_selection.from_magnet_words(magnet, self.memory.start_words);
        if (!files.explicit or files.words.len <= 1) return magnet;
        self.select_only_v1_indices = files.v1_indices;
        var length: usize = 0;
        for (magnet.parameters) |parameter| {
            if (std.mem.eql(u8, magnet.text(parameter.key), "so")) continue;
            self.cold.parameters[length] = parameter;
            length += 1;
        }
        var result = magnet;
        result.parameters = self.cold.parameters[0..length];
        return result;
    }

    fn adopt_select_only(self: *Slot) void {
        if (self.start_selection != null or self.select_only_v1_indices == null) return;
        self.start_selection = .{ .words = self.memory.start_words };
    }

    fn copy_start_selection(self: *Slot, options: Start) !void {
        return self.copy_selection(options.file_priorities, options.selected_set);
    }

    fn copy_selection(self: *Slot, file_priorities: []const u8, selected_set: ?[]const u64) !void {
        self.start_selection = null;
        self.forget_priorities();
        if (file_priorities.len != 0 and selected_set != null)
            return error.InvalidFilePriority;
        if (file_priorities.len != 0) {
            const count = file_priorities.len;
            if (count > self.memory.start_priorities.len) return error.TooManyFiles;
            for (file_priorities) |priority|
                if (priority > 7) return error.InvalidFilePriority;
            @memcpy(self.memory.start_priorities[0..count], file_priorities);
            self.start_selection = .{ .priorities = self.memory.start_priorities[0..count] };
            return;
        }
        const words = selected_set orelse return;
        if (words.len == 0) return error.InvalidFileIndex;
        if (words.len > self.memory.start_words.len) return error.TooManyFiles;
        @memcpy(self.memory.start_words[0..words.len], words);
        self.start_selection = .{ .words = self.memory.start_words[0..words.len] };
    }

    fn forget_priorities(self: *Slot) void {
        self.resume_priorities_len = 0;
        self.resume_priorities_pending = false;
    }

    fn copy_direct_selection(self: *Slot, torrent: v2_metainfo.Torrent, options: StartV2) !void {
        if (options.selected_set != null and options.selected_files != null)
            return error.InvalidFileIndex;
        try self.copy_selection(options.file_priorities, options.selected_set);
        if (self.start_selection) |selection| return self.extend_direct_words(torrent, selection);
        const mask = options.selected_files orelse return;
        if (torrent.files.len <= v2_selection_mask_files_max) return;
        const count = file_policy_module.word_count(torrent.files.len);
        if (count > self.memory.start_words.len) return error.TooManyFiles;
        const words = self.memory.start_words[0..count];
        @memset(words, 0);
        words[0] = mask;
        self.start_selection = .{ .words = words };
    }

    fn extend_direct_words(
        self: *Slot,
        torrent: v2_metainfo.Torrent,
        selection: file_policy_module.Initial,
    ) !void {
        const words = switch (selection) {
            .words => |words| words,
            else => return,
        };
        const count = file_policy_module.word_count(torrent.files.len);
        if (words.len >= count) return;
        if (count > self.memory.start_words.len) return error.TooManyFiles;
        @memset(self.memory.start_words[words.len..count], 0);
        self.start_selection = .{ .words = self.memory.start_words[0..count] };
    }

    fn copy_file_paths(self: *Slot, mapping: ?*const file_paths.Mapping) !void {
        const source = mapping orelse {
            self.file_paths_mapped = false;
            return;
        };
        if (source.length > file_paths.paths_bytes_max) return error.InvalidPath;
        if (source.count > file_paths.entries_max) return error.TooManyFiles;
        for (source.indices[0..source.count]) |index| _ = try source.get(index);
        self.file_mapping_mut().copy_from(source);
    }

    fn file_mapping(self: *const Slot) ?*const file_paths.Mapping {
        return if (self.file_paths_mapped) &self.cold.file_paths else null;
    }

    fn file_mapping_mut(self: *Slot) *file_paths.Mapping {
        if (!self.file_paths_mapped) {
            lazy_memory.reset_defaults(file_paths.Mapping, &self.cold.file_paths);
            self.file_paths_mapped = true;
            self.options.file_paths = &self.cold.file_paths;
            self.v2_options.file_paths = &self.cold.file_paths;
        }
        return &self.cold.file_paths;
    }

    fn validate_file_layout(self: *const Slot, torrent: torrent_module.Torrent) !void {
        const mapped = self.file_mapping() orelse return file_paths.validate_file_count(torrent);
        try mapped.validate_layout(torrent);
    }

    fn run(self: *Slot, io: Io) void {
        self.host().reset(.{ .context = self, .run = reclaim_download });
        self.run_job(io) catch |err| {
            self.host().abandon(io);
            return self.conclude(io, err);
        };
        if (self.host().phase == .empty) return self.conclude(io, {});
        self.host().open(io) catch |err| return self.conclude(io, err);
        const jobs = self.tracker_policy.jobs orelse return self.serve_blocking(io);
        self.host_entry = jobs.add(io, .{ .context = self, .step = serve_step }) catch
            return self.serve_blocking(io);
    }

    fn serve_blocking(self: *Slot, io: Io) void {
        _ = self.host().step(null) catch |err| return self.close_host(io, err);
        self.close_host(io, {});
    }

    fn serve_step(context: *anyopaque, entry: *job_pool.Entry, io: Io) job_pool.Outcome {
        const self: *Slot = @ptrCast(@alignCast(context));
        const served = self.host().step(entry) catch |err| {
            if (err == error.Canceled) return .{ .parked_until_ms = job_pool.never_ms };
            self.close_host(io, err);
            return .finished;
        };
        if (served == .idle) return .{ .parked_until_ms = job_pool.never_ms };
        self.close_host(io, {});
        return .finished;
    }

    fn close_host(self: *Slot, io: Io, served: anyerror!void) void {
        const protection = io.swapCancelProtection(.blocked);
        const closed = self.host().close(io, served);
        _ = io.swapCancelProtection(protection);
        self.conclude(io, closed);
    }

    fn join_host(self: *Slot, io: Io) void {
        const entry = self.host_entry orelse return;
        entry.cancel(io);
        self.host_entry = null;
        if (!self.done.load(.acquire)) self.close_host(io, error.Canceled);
    }

    fn conclude(self: *Slot, io: Io, result: anyerror!void) void {
        if (result) |_| {
            self.forget_proof_verdict();
        } else |err| {
            const failure = self.expired_failure(err);
            self.failure = failure;
            if (self.mode == .download and peer_wait.awaiting(err)) {
                self.awaiting_peers.store(true, .release);
            } else {
                self.forget_proof_verdict();
                if (failure != error.Canceled) self.post_failure(io, failure);
            }
        }
        self.done.store(true, .release);
        self.progress.signal_check_ended();
    }

    fn expired_failure(self: *const Slot, err: anyerror) anyerror {
        const source = if (self.v2_magnet) |*value| value else return err;
        return source.cache.expired_failure(err);
    }

    fn forget_proof_verdict(self: *Slot) void {
        if (self.v2_magnet) |*source| source.cache.forget_proof_verdict();
    }

    fn peer_retry_due(self: *const Slot, now_ms: i64) i64 {
        const due_ms = now_ms + peer_wait.retry_delay_ms(self.peer_retries);
        return @min(due_ms, self.transfer_deadline_ms);
    }

    fn arm_transfer_deadline(self: *Slot, now_ms: i64) !void {
        if (self.mode != .download or self.transfer_deadline_held) return;
        const timeout_ms = if (self.v2) self.v2_options.timeout_ms else self.options.timeout_ms;
        self.transfer_deadline_ms = try transfer_deadline.finish_ms(.{
            .now_ms = now_ms,
            .timeout_ms = timeout_ms,
        });
    }

    fn transfer_remaining_ms(self: *const Slot, io: Io) !u32 {
        return transfer_deadline.remaining_ms(.{
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
            .finish_ms = self.transfer_deadline_ms,
        });
    }

    fn post_failure(self: *Slot, io: Io, failure: anyerror) void {
        const ready = if (self.live.metadata_format()) |_| true else |_| false;
        if (!ready) self.alert_sink.post_error(io, .metadata_failed, failure, .none);
        const kind: alerts.Kind = if (alerts.is_file_error(@errorName(failure)))
            .file_error
        else
            .torrent_error;
        self.alert_sink.post_error(io, kind, failure, .none);
        self.failure_alerted.store(true, .release);
    }

    fn run_job(self: *Slot, io: Io) !void {
        switch (self.mode) {
            .download => try self.run_download(io),
            .seed => try self.run_seed(io),
        }
    }

    fn run_download(self: *Slot, io: Io) !void {
        const found = try self.compare_kept_files(io);
        try self.transfer(io);
        if (found) |identity| self.live.file_records.set(identity);
    }

    fn compare_kept_files(self: *Slot, io: Io) !?full_check.Identity {
        const kept = self.files_checked;
        self.files_checked = null;
        self.files_unchanged = false;
        self.live.file_records.set(null);
        const seeds = self.auto_seed_done();
        if (!seeds and !self.reads_existing()) return null;
        const torrent = self.files_torrent(kept != null) orelse return null;
        const found = try self.find_files(io, torrent) orelse return null;
        self.files_unchanged = same_files(kept, found.identity);
        if (self.files_unchanged) {
            self.live.file_records.set(found.identity);
            if (!seeds) self.trust_all_pieces(torrent.piece_count());
            return null;
        }
        if (!found.settled) return null;
        if (seeds) return found.identity;
        self.live.file_records.set(found.identity);
        return null;
    }

    fn reads_existing(self: *const Slot) bool {
        if (self.v2)
            return self.v2_options.resume_existing and self.v2_options.verified_pieces == null;
        return self.options.resume_existing and self.options.verified_pieces == null;
    }

    fn files_torrent(self: *Slot, kept: bool) ?torrent_module.Torrent {
        if (!self.v2) return self.live.metadata() catch self.options.cached_torrent;
        const known = kept or self.v2_magnet == null or self.live.metadata_ready.load(.acquire);
        if (!known) return null;
        return v2_storage.file_view(self.v2_torrent, self.storage_memory.translated) catch null;
    }

    fn trust_all_pieces(self: *Slot, piece_count: u32) void {
        const bits = self.cold.verified_bits[0 .. (piece_count + 7) / 8];
        @memset(bits, 0xff);
        const spare: u3 = @intCast((8 - piece_count % 8) % 8);
        if (spare != 0) bits[bits.len - 1] = @as(u8, 0xff) << spare;
        if (self.v2) {
            self.v2_options.verified_pieces = bits;
        } else self.options.verified_pieces = bits;
    }

    fn keep_files(self: *Slot) void {
        const damaged = self.seed_monitor.damage_served.swap(false, .acq_rel);
        const whole = !damaged and self.live.verified_complete();
        self.files_checked = if (whole) self.live.file_records.identity() else null;
    }

    fn transfer(self: *Slot, io: Io) !void {
        defer self.incoming.stop_publication(io);
        if (self.dynamic_selection and self.options.seed_after_download != null and
            !self.done_after_flush.load(.acquire))
            _ = try self.incoming.ensure_bound(io);
        if (!self.dynamic_selection)
            self.reopen_auto_seed_storage(io) catch |err| return swarm_module.local_failure(err);
        if (self.v2) return self.run_v2(io);
        const magnet = self.cached_magnet orelse return error.InvalidMetadata;
        const workspace = if (self.auto_seed_done()) self.work() else self.scratch_work();
        var options = self.options;
        options.policy_timeout_ms = options.policy_timeout_ms orelse options.timeout_ms;
        options.timeout_ms = try self.transfer_remaining_ms(io);
        options.files_unchanged = self.files_unchanged;
        try download.get(io, magnet, options, workspace.download_workspace());
    }

    fn run_v2(self: *Slot, io: Io) !void {
        if (self.v2_magnet) |*source| {
            const magnet = self.cached_magnet orelse return error.InvalidMetadata;
            var magnet_options: v2_magnet.Options = .{
                .swarm = .{
                    .peers_max = self.v2_options.peers_max,
                    .choking = self.v2_options.choking,
                    .request_queue_time_ms = self.v2_options.request_queue_time_ms,
                    .max_out_request_queue = self.v2_options.max_out_request_queue,
                    .send_redundant_have = self.v2_options.send_redundant_have,
                    .settings_live = self.v2_options.settings_live,
                    .pex = self.v2_options.pex,
                },
                .peer_filter = self.v2_options.peer_filter,
                .peer_memory = self.v2_options.peer_memory,
                .jobs = self.v2_options.jobs,
                .bans = self.v2_options.bans,
                .dialing = self.v2_options.dialing,
                .encryption = self.v2_options.encryption,
                .proxy = self.v2_options.proxy,
                .announce = self.announce,
                .webseeds = self.v2_options.webseeds,
                .policy = self.v2_options.policy,
                .incoming_seed = self.v2_options.incoming_seed,
                .global_progress = self.v2_options.global_progress,
                .transport = self.v2_options.transport,
                .transport_fallback = self.v2_options.transport_fallback,
                .info_hash = source.info_hash,
                .info_hash_v1 = magnet.info_hash_v1,
                .catalogue = &self.v2_torrent,
                .address = &self.v2_options.address,
                .cache = &source.cache,
                .catalog = self.export_catalog,
                .discovery_info_hash = if (magnet.info_hash_v2 != null)
                    source.info_hash[0..20].*
                else
                    magnet.info_hash_v1.?,
                .output_path = self.v2_options.output_path,
                .file_paths = self.file_mapping(),
                .timeout_ms = try self.transfer_remaining_ms(io),
                .source_timeout_ms = source.source_timeout_ms,
                .peer_timeout_ms = self.v2_options.peer_timeout_ms orelse 3000,
                .resume_existing = self.v2_options.resume_existing,
                .verified_pieces = if (self.files_unchanged)
                    self.v2_options.verified_pieces
                else
                    null,
                .dht_bootstrap = source.dht_bootstrap,
                .tracker_policy = self.tracker_policy,
                .tls_root_der = self.tls_roots,
                .progress = &self.progress,
                .live = &self.live,
                .network = &self.seed_monitor,
                .seed_after_download = if (!self.dynamic_selection and
                    self.options.seed_after_download != null)
                    try self.auto_v2_options()
                else
                    null,
                .storage = self.storage_tuning,
                .holepunch = self.v2_options.holepunch,
                .utp_relay = self.v2_options.utp_relay,
                .ssl_route = self.v2_options.ssl_route,
                .ssl_service = self.options.ssl_service,
                .tracker_tuning = self.tracker_tuning,
                .peer_fingerprint = self.peer_fingerprint,
                .metadata_memory = self.options.metadata_memory,
                .scaled_buffers = .{
                    .files = self.memory.v2_files,
                    .path_components = self.memory.paths,
                    .root_order = self.memory.root_order,
                    .source = self.memory.torrent_bytes,
                },
                .tracker_override = self.resume_trackers,
                .class_limiter = self.class_limiter,
                .share_mode = self.options.swarm_tuning.share_mode,
                .upload_mode = &self.upload_mode,
                .apply_ip_filter_to_trackers = self.apply_ip_filter_to_trackers,
                .sequential = self.v2_options.sequential,
                .piece_deadlines = self.v2_options.piece_deadlines,
            };
            self.apply_magnet_policy(&magnet_options);
            const resumes_seeding = magnet_options.seed_after_download != null and
                self.auto_seed_done();
            const workspace = if (resumes_seeding) self.work() else self.scratch_work();
            return v2_magnet.get(io, magnet, magnet_options, workspace.v2_workspace());
        }
        try self.run_direct_v2(io);
    }

    fn apply_magnet_policy(self: *const Slot, magnet_options: *v2_magnet.Options) void {
        const multiple = self.v2_options.allow_multiple_connections_per_ip;
        magnet_options.allow_multiple_connections_per_ip = multiple;
        if (@hasField(v2_magnet.Options, "inbound"))
            magnet_options.inbound = self.v2_options.inbound;
        magnet_options.allow_local_web_seeds = self.options.allow_local_web_seeds;
    }

    fn auto_v2_options(self: *Slot) !auto_seed_v2.Options {
        const config = self.options.seed_after_download orelse return error.InvalidSeedOptions;
        return .{
            .transport = config.transport orelse self.options.transport,
            .config = config,
            .workspace = self.auto_seed_workspace(),
            .host = self.host(),
            .files_unchanged = self.files_unchanged,
            .live = &self.live,
            .progress = &self.progress,
            .network = &self.seed_monitor,
            .done_after_flush = &self.done_after_flush,
            .tls_root_der = self.tls_roots,
            .dht_bootstrap = self.options.dht_bootstrap,
            .tracker_policy = self.tracker_policy,
            .peer_arena = self.seed_arena(),
            .peers_max = if (self.seed_arena()) |arena| arena.peers_count else 0,
            .startup_nodes = self.memory.nodes(),
            .ssl_route = self.ssl_route,
            .pex = !self.resume_controls.disable_pex,
            .mirror_board = &self.mirror_board,
        };
    }

    fn v2_attempt_options(self: *const Slot, io: Io) !v2_download.Options {
        var options = self.v2_options;
        options.policy_timeout_ms = options.policy_timeout_ms orelse options.timeout_ms;
        options.timeout_ms = try self.transfer_remaining_ms(io);
        return options;
    }

    fn run_direct_v2(self: *Slot, io: Io) !void {
        if (self.dynamic_selection) if (self.options.seed_after_download) |config| {
            const workspace = self.scratch_work().v2_workspace();
            const attempt = try self.v2_attempt_options(io);
            return @import("direct_v2_discovery.zig").run(io, self.v2_torrent, attempt, .{
                .incoming = &self.incoming,
                .global_progress = &self.global_progress,
                .monitor = &self.seed_monitor,
                .tls_root_der = self.tls_roots,
                .tracker_timeout_ms = config.tracker_timeout_ms,
                .tracker_policy = self.tracker_policy,
                .tracker_tuning = self.tracker_tuning,
                .peer_fingerprint = self.peer_fingerprint,
                .alert_sink = &self.alert_sink,
                .apply_ip_filter_to_trackers = self.apply_ip_filter_to_trackers,
            }, .{
                .nodes = &workspace.resolver.metadata.nodes,
                .sources = &workspace.sources,
                .tracking = &workspace.tracking,
                .transfer = &workspace.transfer,
                .mirror_sources = &workspace.mirror_sources,
                .mirror_tracking = &workspace.mirror_tracking,
                .trackers = &workspace.trackers,
            });
        };
        const auto = if (!self.dynamic_selection and self.options.seed_after_download != null)
            try self.auto_v2_options()
        else
            null;
        const catalog: tracker_tiers.Catalog = if (auto != null) try tracker_tiers.Catalog.init_v2(
            self.v2_torrent,
            self.auto_seed_workspace().prepare_v2().begin_startup(),
        ) else .{};
        if (auto) |options| if (self.done_after_flush.load(.acquire)) {
            self.release_route(io);
            return auto_seed_v2.resume_seeding(
                io,
                self.v2_torrent.info_hash[0..20].*,
                catalog,
                options,
            );
        };
        self.live.publish_metadata_v2(self.v2_torrent);
        var options = try self.v2_attempt_options(io);
        if (options.priority_address == null)
            options.priority_address = try @import("download.zig").priority_address(io, .{
                .external = self.tracker_policy.external_address,
                .listen = self.incoming.bound_address,
            });
        var identity: [24]u8 = undefined;
        if (auto != null) {
            io.random(&identity);
            identity[0..20].* = seed.session_peer_id(io, self.peer_fingerprint);
            options.peer_id = identity[0..20].*;
            options.handoff = &self.auto_seed_workspace().handoff;
        }
        try v2_download.fetch(
            io,
            self.v2_torrent,
            options,
            &self.scratch_work().v2_workspace().transfer,
        );
        self.release_route(io);
        if (auto) |prepared| {
            var transition = prepared;
            transition.handoff = options.handoff;
            const completion: accounting.Completion = .{ .owed = accounting.completed(
                .{ .known = self.v2_torrent.length_bytes },
                self.progress.snapshot(),
            ) };
            try auto_seed_v2.serve(io, .{
                .torrent = self.v2_torrent,
                .identity = .{
                    .info_hash = self.v2_torrent.info_hash[0..20].*,
                    .peer_id = identity[0..20].*,
                    .key = std.mem.readInt(u32, identity[20..24], .big),
                },
                .catalog = catalog,
                .completion = &completion,
            }, transition);
        }
    }

    fn run_seed(self: *Slot, io: Io) !void {
        const reads_all = self.check_full or (!self.seed_mode and self.seed_verified == null);
        const found = if (reads_all) try self.files_identity(io) else null;
        self.files_unchanged = same_files(self.files_checked, found);
        if (self.files_unchanged) return self.serve_seed(io);
        self.files_checked = null;
        if (reads_all) self.seed_check_due.store(true, .release);
        try self.serve_seed(io);
        if (!self.seed_partial.load(.acquire)) self.files_checked = found;
    }

    fn same_files(checked: ?full_check.Identity, found: ?full_check.Identity) bool {
        const before = checked orelse return false;
        const after = found orelse return false;
        return std.mem.eql(u8, &before, &after);
    }

    fn files_identity(self: *Slot, io: Io) !?full_check.Identity {
        const torrent = if (self.v2)
            try v2_storage.file_view(self.v2_torrent, self.storage_memory.translated)
        else
            self.seed_torrent;
        const found = try self.find_files(io, torrent) orelse return null;
        return if (found.settled) found.identity else null;
    }

    fn find_files(self: *Slot, io: Io, torrent: torrent_module.Torrent) !?full_check.Found {
        const now = Io.Clock.real.now(io);
        return full_check.find_identity(io, .{
            .torrent = torrent,
            .root_path = self.path[0..self.path_length],
            .file_paths = self.file_mapping(),
            .unchanged_since = .fromNanoseconds(
                now.nanoseconds - seed_mode_module.source_change_margin_ns,
            ),
        }) catch |err| switch (err) {
            error.Canceled => return err,
            else => return null,
        };
    }

    fn served_damage(self: *Slot) bool {
        if (self.mode != .seed or !self.files_unchanged or self.active == null) return false;
        if (self.v2) return self.work().v2_seed_workspace().server.lazy.recheck_required();
        return self.work().seed_workspace().server.lazy.recheck_required();
    }

    fn serve_seed(self: *Slot, io: Io) !void {
        const scans = self.check_full and !self.files_unchanged;
        var options = self.seed_options();
        options.seed_mode = options.seed_mode or self.files_unchanged;
        self.attach_hooks(seed.Options, &options);
        if (self.v2) {
            const server = &self.work().v2_seed_workspace().server;
            if (self.files_unchanged) server.lazy.recheck.store(false, .release);
            if (scans and !try self.check_all_pieces_v2(io, &options, server)) return;
            return v2_seed.serve_with_workspace(io, self.v2_torrent, options, server);
        }
        const workspace = &self.work().seed_workspace().server;
        if (self.files_unchanged) workspace.lazy.recheck.store(false, .release);
        if (scans and !try self.check_all_pieces(io, &options, workspace)) return;
        try seed.serve_with_workspace(io, self.seed_torrent, options, workspace);
    }

    fn check_all_pieces(
        self: *Slot,
        io: Io,
        options: *seed.Options,
        workspace: *seed.Workspace,
    ) !bool {
        const torrent = self.seed_torrent;
        self.seed_partial.store(false, .release);
        self.live.publish_metadata(torrent);
        self.progress.metadata(torrent.length_bytes, torrent.piece_count());
        self.progress.verifying();
        self.live.begin_check();
        const result = try full_check.scan(io, .{
            .torrent = torrent,
            .root_path = self.path[0..self.path_length],
            .file_paths = self.file_mapping(),
            .verified = &self.cold.verified_bits,
            .scratch = workspace.scratch[0..full_check.block_bytes_max],
            .observer = self.full_check_observer(),
        });
        if (!result.complete()) {
            self.seed_partial.store(true, .release);
            self.progress.transferring();
            return false;
        }
        const count = torrent.piece_count();
        const verified_len = count / 8 + @intFromBool(count % 8 != 0);
        options.verified_pieces = self.cold.verified_bits[0..verified_len];
        return true;
    }

    fn check_all_pieces_v2(
        self: *Slot,
        io: Io,
        options: *seed.Options,
        workspace: *v2_seed.Workspace,
    ) !bool {
        const torrent = self.v2_torrent;
        self.seed_partial.store(false, .release);
        self.live.publish_metadata_v2(torrent);
        self.progress.metadata(torrent.length_bytes, torrent.piece_count);
        self.progress.verifying();
        self.live.begin_check();
        const result = try full_check.scan_v2(io, .{
            .torrent = torrent,
            .view = try v2_storage.file_view(torrent, self.storage_memory.translated),
            .root_path = self.path[0..self.path_length],
            .file_paths = self.file_mapping(),
            .verified = &self.cold.verified_bits,
            .scratch = workspace.scratch[0..full_check.block_bytes_max],
            .observer = self.full_check_observer(),
        });
        if (!result.complete()) {
            self.seed_partial.store(true, .release);
            self.progress.transferring();
            return false;
        }
        const count = torrent.piece_count;
        const verified_len = count / 8 + @intFromBool(count % 8 != 0);
        options.verified_pieces = self.cold.verified_bits[0..verified_len];
        return true;
    }

    fn full_check_observer(self: *Slot) full_check.Observer {
        return .{
            .context = self,
            .piece_checked = full_check_counted,
            .piece_verified = full_check_piece,
        };
    }

    fn full_check_counted(context: *anyopaque) void {
        const self: *Slot = @ptrCast(@alignCast(context));
        self.live.count_checked();
    }

    fn full_check_piece(context: *anyopaque, index: u32, verified_bytes: u64) void {
        const self: *Slot = @ptrCast(@alignCast(context));
        self.live.mark_verified(index) catch return;
        self.progress.set_verified_bytes(verified_bytes);
    }

    fn auto_seed_done(self: *const Slot) bool {
        return self.mode == .download and self.options.seed_after_download != null and
            self.done_after_flush.load(.acquire);
    }

    fn handed_over(self: *const Slot) bool {
        return self.dynamic_selection and !self.v2 and self.auto_seed_done();
    }

    fn reopen_auto_seed_storage(self: *Slot, io: Io) !void {
        if (!self.auto_seed_done() or self.live.storage_ready.load(.acquire)) return;
        if (try self.live.metadata_format() != .v2) return;
        const torrent = try self.live.metadata_v2();
        const selected = self.live.selected_files.load(.acquire);
        const options = self.storage_tuning.apply(true, .{
            .path = self.path[0..self.path_length],
            .file_paths = self.file_mapping(),
            .read_only = true,
            .selected_files = if (torrent.files.len <= 64 and selected != std.math.maxInt(u64))
                selected
            else
                null,
        });
        const storage = try v2_storage.open_native(
            io,
            torrent,
            options,
            &self.work().v2_seed_workspace().server.storage,
        );
        self.live.publish_storage(storage);
    }

    fn reopen_seed_storage(self: *Slot, io: Io) !void {
        if (self.mode == .download) return self.reopen_auto_seed_storage(io);
        const options = self.storage_tuning.apply(false, .{
            .path = self.path[0..self.path_length],
            .file_paths = self.file_mapping(),
            .read_only = true,
        });
        const storage = if (self.v2)
            try v2_storage.open_native(
                io,
                self.v2_torrent,
                options,
                &self.work().v2_seed_workspace().server.storage,
            )
        else
            try files_module.open(
                io,
                self.seed_torrent,
                options,
                &self.work().seed_workspace().server.storage,
            );
        self.live.publish_storage(storage);
    }

    fn seed_options(self: *Slot) seed.Options {
        return .{
            .relay_origins = if (self.shared_incoming == null) self.relay_origins else null,
            .incoming_listener = self.shared_incoming,
            .host = self.host(),
            .super_seeding = self.live.super_seed_mode.enabled(false),
            .transport = self.seed_transport,
            .address = self.seed_address,
            .source_path = self.path[0..self.path_length],
            .file_paths = self.file_mapping(),
            .persistent = true,
            .pex = !self.resume_controls.disable_pex,
            .mirror_board = &self.mirror_board,
            .peer_timeout_ms = self.seed_timeout_ms,
            .connections_limit = self.seed_connections_limit,
            .announce_trackers = self.seed_announce_trackers,
            .tracker_policy = self.tracker_policy,
            .tracker_timeout_ms = self.seed_tracker_timeout_ms,
            .dht_bootstrap = self.seed_dht_bootstrap,
            .dht_timeout_ms = self.seed_dht_timeout_ms,
            .tls_root_der = self.tls_roots,
            .live = &self.live,
            .progress = &self.progress,
            .monitor = &self.seed_monitor,
            .peer_filter = self.seed_peer_filter,
            .seed_mode = self.seed_mode,
            .choking = self.seed_choking,
            .settings_live = self.seed_settings_live,
            .upload_requests_max = self.seed_upload_requests_max,
            .peer_fingerprint = self.peer_fingerprint,
            .client_version = self.client_version,
            .encryption = self.seed_encryption,
            .proxy = self.network_proxy,
            .class_limiter = self.class_limiter,
            .verified_pieces = self.seed_verified,
            .storage = self.storage_tuning,
            .peer_arena = self.seed_arena(),
            .peers_max = if (self.seed_arena()) |arena| arena.peers_count else 0,
            .startup_nodes = self.memory.nodes(),
            .apply_ip_filter_to_trackers = self.apply_ip_filter_to_trackers,
            .ssl_route = self.ssl_route,
        };
    }

    fn download_connection_limit(self: *const Slot) u32 {
        const download_count: u32 = if (self.v2)
            self.v2_options.peers_max
        else
            self.options.swarm_tuning.peers_max;
        const seed_count: u32 = if (self.seed_arena()) |arena| arena.peers_count else 0;
        return std.math.clamp(
            download_count + seed_count,
            seed_monitor_module.combined_connections_max,
            seed_monitor_module.connection_limit_max,
        );
    }

    fn seed_connection_limit(self: *const Slot) ?u32 {
        const arena = self.seed_arena() orelse return null;
        return arena.peers_count;
    }

    fn attach_hooks(self: *Slot, comptime Options: type, options: *Options) void {
        if (@hasField(Options, "alert_sink")) options.alert_sink = &self.alert_sink;
        if (@hasField(Options, "peer_stats")) options.peer_stats = &self.peers;
        if (@hasField(Options, "bans")) options.bans = &self.resume_controls.bans;
    }

    fn v1_torrent(self: *const Slot) !torrent_module.Torrent {
        if (self.v2) return error.UnsupportedFormat;
        if (self.mode == .seed) return self.seed_torrent;
        return self.options.cached_torrent orelse error.MetadataNotReady;
    }

    fn import_v1(self: *Slot, io: Io, imported: Imported) !void {
        const source = imported.source;
        const magnet = imported.magnet;
        const workspace = imported.scratch;
        const nodes = self.memory.nodes();
        try self.obfuscated.load(source, nodes);
        const view = try torrent_envelope.decode(source, nodes);
        const catalog = try torrent_envelope.copy_catalog(view.catalog, self.memory.catalog_bytes);
        if (view.info.len > self.memory.metadata.bytes.len) return error.InputTooLarge;
        @memmove(self.memory.metadata.bytes[0..view.info.len], view.info);
        const torrent = try torrent_module.parse_info(
            self.memory.metadata.bytes[0..view.info.len],
            self.memory.v1_buffers(),
        );
        if (!std.mem.eql(u8, &torrent.info_hash, &(magnet.info_hash_v1 orelse
            return error.UnsupportedFormat))) return error.InfoHashMismatch;
        _ = try tcp.layout_for(torrent);
        try self.validate_file_layout(torrent);
        const bootstrap: ?discovery.Dht = if (self.options.dht_bootstrap) |address| .{
            .bootstrap = address,
            .workspace = &workspace.dht,
        } else null;
        _ = try discovery.Source.init_cached(magnet, &workspace.sources, .{
            .catalog = catalog,
            .private_torrent = torrent.private_torrent,
            .dht = bootstrap,
            .tls_root_der = self.options.tls_root_der,
        });
        const initial = self.start_selection;
        const selected = if (initial != null)
            @import("../torrent/selection.zig").all_selected
        else
            try @import("../torrent/selection.zig").file_bits(
                torrent,
                try @import("../torrent/selection.zig").from_magnet(magnet),
            );
        var known = catalog;
        if (!torrent.private_torrent) {
            const extra = try tracker_tiers.Catalog.from_magnet(magnet);
            try append_catalog(&known, &extra);
        }
        self.options.cached_torrent = torrent;
        self.cold.start_catalog = known;
        self.options.cached_catalog = &self.cold.start_catalog;
        self.export_catalog = known;
        var published = selected;
        if (self.dynamic_selection) {
            try download.configure_policy(io, &self.file_policy, torrent, initial orelse
                .{ .mask = selected });
            published = self.file_policy.snapshot(io).selected_files;
        }
        self.live.selected_files.store(published, .release);
        self.live.publish_metadata(torrent);
    }

    fn import_v2(self: *Slot, io: Io, imported: Imported) !void {
        const source = imported.source;
        const magnet = imported.magnet;
        try self.obfuscated.load(source, self.memory.nodes());
        var view = try torrent_envelope.decode(source, self.memory.nodes());
        self.export_catalog = try torrent_envelope.copy_catalog(
            view.catalog,
            self.memory.catalog_bytes,
        );
        view.catalog = .{};
        const normalized = torrent_envelope.encode_view(view, self.memory.torrent_bytes) catch |err|
            return if (err == error.OutputTooSmall) error.InputTooLarge else err;
        const torrent = try v2_metainfo.parse(normalized, self.memory.v2_buffers());
        if (magnet.info_hash_v2) |hash| {
            if (!std.mem.eql(u8, &hash, &torrent.info_hash)) return error.InfoHashMismatch;
        }
        if (magnet.info_hash_v1) |hash| {
            const hybrid = torrent.hybrid orelse return error.InfoHashMismatch;
            if (!std.mem.eql(u8, &hash, &hybrid.info_hash)) return error.InfoHashMismatch;
        }
        try v2_storage.validate_native(torrent);
        try validate_v2_file_paths(self, torrent);
        const discovery_workspace = imported.scratch;
        _ = try discovery.Source.init_cached(magnet, &discovery_workspace.sources, .{
            .catalog = self.export_catalog,
            .private_torrent = torrent.private_torrent,
            .dht = if (self.options.dht_bootstrap) |address| .{
                .bootstrap = address,
                .workspace = &discovery_workspace.dht,
            } else null,
            .tls_root_der = self.tls_roots,
        });
        if (!torrent.private_torrent) {
            const extra = try tracker_tiers.Catalog.from_magnet(magnet);
            try append_catalog(&self.export_catalog, &extra);
        }
        self.v2_torrent = torrent;
        self.v2_magnet.?.info_hash = torrent.info_hash;
        self.v2_magnet.?.cache.resolved = true;
        const plan = try @import("v2_policy.zig").selection_plan(
            io,
            torrent,
            try @import("../torrent/selection.zig").from_magnet(magnet),
            self.v2_options.policy,
        );
        self.live.publish_metadata_v2_selected(torrent, plan.files);
    }

    fn parse_seed(self: *Slot, source: []const u8) !void {
        const tree = try bencode.parse_with_buffer(source, self.memory.nodes(), .{
            .dict_keys_max = @intCast(self.memory.v2_buffers().files_limit()),
        });
        const root = tree.root() orelse return error.InvalidFieldType;
        if (root.data != .dict) return error.InvalidFieldType;
        const info = tree.get(tree.root_index, "info") orelse return error.MissingField;
        if (tree.get(info, "meta version") != null) return self.parse_v2_seed(source);
        const input = try self.torrent_input(source);
        const torrent = try torrent_module.parse(input, self.memory.v1_buffers());
        _ = try tcp.layout_for(torrent);
        try self.validate_file_layout(torrent);
        self.export_catalog = try tracker_tiers.Catalog.init(torrent, self.memory.nodes());
        self.seed_torrent = self.memory.compact_v1(torrent);
        self.v2 = false;
    }

    fn parse_v2_seed(self: *Slot, source: []const u8) !void {
        const torrent = try v2_metainfo.parse(
            try self.torrent_input(source),
            self.memory.v2_buffers(),
        );
        try v2_storage.validate_native(torrent);
        try validate_v2_file_paths(self, torrent);
        self.export_catalog = try tracker_tiers.Catalog.init_v2(torrent, self.memory.nodes());
        self.v2_torrent = torrent;
        self.v2 = true;
    }

    fn lsd_feed(context: *anyopaque) lsd_service.Feed {
        const self: *Slot = @ptrCast(@alignCast(context));
        var feed: lsd_service.Feed = .{};
        if (self.resume_controls.disable_lsd) feed.active = false;
        const network = self.seed_monitor.snapshot();
        const done = self.done.load(.acquire);
        if (done and (self.failure != null or !network.listening)) feed.active = false;
        const format = self.live.metadata_format() catch return feed;
        switch (format) {
            .v1 => {
                feed.privacy = if (self.live.torrent.private_torrent) .private else .public;
                feed.hashes[0] = self.live.torrent.info_hash;
                feed.hashes_len = 1;
            },
            .v2 => {
                const torrent = self.live.torrent_v2;
                feed.privacy = if (torrent.private_torrent) .private else .public;
                feed.hashes[0] = torrent.info_hash[0..20].*;
                feed.hashes_len = 1;
                if (torrent.hybrid) |hybrid| {
                    feed.hashes[1] = hybrid.info_hash;
                    feed.hashes_len = 2;
                }
            },
        }
        if (network.listening) {
            if (network.bound_address) |address| {
                feed.port = address.getPort();
                feed.listen_address = address;
            }
        }
        return feed;
    }

    fn lsd_peer(context: *anyopaque, io: Io, address: Io.net.IpAddress) !void {
        const self: *Slot = @ptrCast(@alignCast(context));
        if (self.resume_controls.disable_lsd) return;
        try self.inject_peer(io, address);
        self.alert_sink.post(io, .lsd_peer, .{ .peer = .{ .endpoint = address } });
    }

    fn inject_peer(self: *Slot, io: Io, address: Io.net.IpAddress) !void {
        if (self.resume_controls.banned(address)) return error.PeerBanned;
        const transport = if (self.mode == .seed)
            self.seed_transport
        else if (self.v2) self.v2_options.transport else self.options.transport;
        const fallback = if (self.mode == .seed)
            false
        else if (self.v2) self.v2_options.transport_fallback else self.options.transport_fallback;
        if (transport == .utp or fallback) try utp_address.validate_peer(address);
        const upload_only = self.mode == .download and self.dynamic_selection and
            self.options.seed_after_download != null and self.live.verified_complete() and
            !self.done_after_flush.load(.acquire);
        const inbox = if (upload_only) &self.live.seed_peers else &self.live.peers;
        try inbox.push(io, address);
    }

    fn reap(self: *Slot, io: Io) void {
        if (self.state != .running or !self.done.load(.acquire)) return;
        if (self.future) |*future| future.await(io);
        self.join_host(io);
        self.future = null;
        self.release_route(io);
        self.state = if (self.failure != null) .failed else self.ended_state();
    }

    fn ended_state(self: *const Slot) State {
        const partial = self.mode == .seed and self.seed_partial.load(.acquire);
        return if (partial) .paused else .complete;
    }

    fn publish_incoming(self: *Slot) void {
        if (self.v2) {
            self.v2_options.incoming_seed = &self.incoming;
        } else self.options.incoming_seed = &self.incoming;
    }

    fn accepts_download_route(self: *const Slot) bool {
        if (self.mode != .download or self.dynamic_selection) return false;
        if (self.done_after_flush.load(.acquire)) return false;
        if (self.v2 and self.v2_magnet == null) return true;
        if (self.options.seed_after_download != null) return false;
        if (self.v2) return @hasField(v2_magnet.Options, "inbound");
        return @hasField(download.Options, "inbound");
    }

    fn route_hashes(self: *const Slot, output: *[2][20]u8) ?[]const [20]u8 {
        if (self.v2 and self.v2_magnet == null) {
            output[0] = self.v2_torrent.info_hash[0..20].*;
            const hybrid = self.v2_torrent.hybrid orelse return output[0..1];
            output[1] = hybrid.info_hash;
            return output[0..2];
        }
        const magnet = self.cached_magnet orelse return null;
        if (self.v2_magnet) |source| {
            output[0] = source.info_hash[0..20].*;
            const v1_hash = magnet.info_hash_v1 orelse return output[0..1];
            output[1] = v1_hash;
            return output[0..2];
        }
        output[0] = magnet.info_hash_v1 orelse return null;
        return output[0..1];
    }

    fn publish_route(self: *Slot, owner: *incoming_listener.Listener, inbound: ?Inbound) void {
        self.route_listener = owner;
        if (self.v2) self.v2_options.inbound = inbound;
        if (@hasField(download.Options, "inbound")) self.options.inbound = inbound;
    }

    fn release_route(self: *Slot, io: Io) void {
        const route = self.download_route orelse return;
        if (self.route_listener) |owner| owner.release(io, route.ticket);
        self.download_route = null;
        self.publish_route(self.route_listener orelse return, null);
    }

    fn cancel(self: *Slot, io: Io) void {
        if (self.future) |*future| future.cancel(io);
        self.join_host(io);
        self.future = null;
        if (self.served_damage()) self.files_checked = null;
        if (self.mode == .download) self.keep_files();
        self.release_route(io);
        if (self.failure) |err| {
            self.state = if (err == error.Canceled) .paused else .failed;
        } else {
            self.state = self.ended_state();
        }
    }
};

fn dht_deliver(context: *anyopaque, io: Io, address: Io.net.IpAddress) void {
    const slot: *Slot = @ptrCast(@alignCast(context));
    if (slot.mode == .seed) return;
    const own = slot.seed_monitor.snapshot();
    if (own.bound_address) |bound| if (bound.eql(&address)) return;
    slot.inject_peer(io, address) catch {};
}

const DhtHashes = struct { primary: ?[20]u8 = null, secondary: ?[20]u8 = null };

fn truncated_v2(hash: [32]u8) [20]u8 {
    return hash[0..20].*;
}

fn v2_dht_hashes(torrent: v2_metainfo.Torrent) DhtHashes {
    const v2 = truncated_v2(torrent.info_hash);
    if (torrent.hybrid) |hybrid| return .{ .primary = hybrid.info_hash, .secondary = v2 };
    return .{ .primary = v2 };
}

fn dht_hashes(slot: *const Slot) DhtHashes {
    if (slot.mode == .seed) {
        if (!slot.v2) return .{ .primary = slot.seed_torrent.info_hash };
        return v2_dht_hashes(slot.v2_torrent);
    }
    if (slot.cached_magnet) |magnet| {
        const v2: ?[20]u8 = if (magnet.info_hash_v2) |hash| truncated_v2(hash) else null;
        if (magnet.info_hash_v1) |v1| return .{ .primary = v1, .secondary = v2 };
        return .{ .primary = v2 };
    }
    if (slot.v2) return v2_dht_hashes(slot.v2_torrent);
    return .{};
}

fn torrent_private(slot: *const Slot) ?bool {
    if (slot.mode == .seed) {
        return if (slot.v2) slot.v2_torrent.private_torrent else slot.seed_torrent.private_torrent;
    }
    if (slot.v2 and slot.v2_magnet == null) return slot.v2_torrent.private_torrent;
    if (slot.options.cached_torrent) |torrent| return torrent.private_torrent;
    const format = slot.live.metadata_format() catch return null;
    return switch (format) {
        .v1 => (slot.live.metadata() catch return null).private_torrent,
        .v2 => slot.live.torrent_v2.private_torrent,
    };
}

fn rtc_private(slot: *const Slot) bool {
    return torrent_private(slot) orelse false;
}

const DhtSettings = network_settings.dht_settings.Dht;

fn resume_rejection(failure: anyerror) bool {
    return switch (failure) {
        error.InvalidResumeData,
        error.InvalidResumeBitfield,
        error.ResumeInfoHashMismatch,
        error.InvalidResumeFormat,
        error.ResumeBitfieldRequiresResume,
        => true,
        else => false,
    };
}

const ReplacePaths = struct { path: []const u8, staged_path: []const u8 };

fn replace_file(io: Io, paths: ReplacePaths, bytes: []const u8) !void {
    const directory = Io.Dir.cwd();
    errdefer directory.deleteFile(io, paths.staged_path) catch {};
    {
        var file = try directory.createFile(io, paths.staged_path, .{});
        defer file.close(io);
        try file.writeStreamingAll(io, bytes);
        try file.sync(io);
    }
    try directory.rename(paths.staged_path, directory, paths.path, io);
}

fn note_failure(first: *?anyerror, failure: anyerror) void {
    if (first.* == null) first.* = failure;
}

fn validate_resume_times(data: resume_data.ResumeData) error{InvalidResumeData}!void {
    if (data.active_time_s < 0) return error.InvalidResumeData;
    if (data.seeding_time_s < 0) return error.InvalidResumeData;
    if (data.finished_time_s < 0) return error.InvalidResumeData;
}

fn same_dht(current: *const DhtSettings, next: *const DhtSettings) bool {
    if (current.read_only != next.read_only) return false;
    if (!std.meta.eql(current.node, next.node)) return false;
    return std.mem.eql(u8, current.bootstrap_text(), next.bootstrap_text());
}

fn dht_private(slot: *const Slot) bool {
    return torrent_private(slot) orelse false;
}

fn v1_download_options(slot: *Slot, options: Start, dynamic: bool) download.Options {
    return .{
        .policy = if (dynamic) &slot.file_policy else null,
        .global_progress = if (dynamic) &slot.global_progress else null,
        .output_path = slot.path[0..slot.path_length],
        .file_paths = slot.file_mapping(),
        .timeout_ms = options.timeout_ms,
        .peer_timeout_ms = options.peer_timeout_ms,
        .source_timeout_ms = options.source_timeout_ms,
        .transport = options.transport,
        .transport_fallback = options.transport_fallback,
        .resume_existing = options.resume_existing,
        .progress = &slot.progress,
        .live = &slot.live,
        .tracker = &slot.seed_monitor.tracker,
        .network = &slot.seed_monitor,
        .dht_bootstrap = options.dht_bootstrap,
        .tls_root_der = slot.tls_roots,
        .dht_monitor = &slot.seed_monitor.dht,
        .hybrid_cache = &slot.hybrid_cache,
        .seed_after_download = options.seed_after_download,
        .seed_workspace = null,
        .done_after_flush = &slot.done_after_flush,
        .swarm_tuning = options.swarm,
    };
}

fn local_tracker_eligible(slot: *const Slot) bool {
    const private = torrent_private(slot) orelse return false;
    return !private;
}

fn system_resolver(io: Io) ?Io.net.IpAddress {
    var resolvers: [4]Io.net.IpAddress = undefined;
    const found = @import("../net/dns_client.zig").load_resolvers(io, &resolvers) catch return null;
    return if (found.len == 0) null else found[0];
}

fn shared_dht_snapshot(stats: dht_node.TorrentStats) dht_monitor.Snapshot {
    return .{
        .phase = if (stats.in_flight) .looking_up else .waiting,
        .lookups = stats.lookups,
        .announces = stats.announces_sent,
        .failures = stats.lookups_failed,
        .error_name = "",
    };
}

fn dht_listener_port(status: dht_node.Status, family: udp_tracker.Family) u16 {
    const listener = if (family == .ipv6) status.ip6 else status.ip4;
    const address = listener.bound_address orelse return 6881;
    return address.getPort();
}

fn dht_address_allowed(context: *anyopaque, io: Io, address: Io.net.IpAddress) bool {
    const controller: *ip_filter_module.Controller = @ptrCast(@alignCast(context));
    return controller.allows(io, @import("../net/ip_filter.zig").peer_address(address));
}

fn rtc_inject(context: *anyopaque, io: Io, address: Io.net.IpAddress) anyerror!void {
    const slot: *Slot = @ptrCast(@alignCast(context));
    try slot.inject_peer(io, address);
}

fn rtc_relay(context: *anyopaque, io: Io, note: rtc_swarm.RelayNote) void {
    const slot: *Slot = @ptrCast(@alignCast(context));
    if (!note.active) return slot.peers.forget_relay(io, note.loopback);
    slot.peers.expect_relay(io, .{ .loopback = note.loopback, .remote = note.remote });
}

fn validate_super_seed_storage(live: *const stream_module.Live) !void {
    if (!live.storage_ready.load(.acquire)) return error.StorageNotReady;
    const count = switch (try live.metadata_format()) {
        .v1 => (try live.metadata()).piece_count(),
        .v2 => (try live.metadata_v2()).piece_count,
    };
    if (count == 0) return error.SuperSeedingRequiresComplete;
    if (count > stream_module.pieces_max) return error.TooManyPieces;
    for (0..count) |index| {
        const mask = @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
        if (live.verified[index / 8].load(.acquire) & mask == 0)
            return error.SuperSeedingRequiresComplete;
    }
}

const reopened_fields = [_][]const u8{
    "dht",           "lsd",           "natpmp",             "ip_filter",        "dht_from_listener",
    "utp_ingress",   "rtc",           "rates",              "external_address", "dht_job",
    "port_mapping",  "peer_classes",  "check_queue",        "alert_queue",      "session_watch",
    "torrent_order", "dht_state_len", "dht_external",       "local_trackers",   "connection_budget",
    "dht_share",     "dht_shared",    "dht_resume_pending", "network",          "listener_utp_only",
    "dht_automatic", "incoming_tcp",
};

pub const DhtListen = struct {
    address_ip4: ?Io.net.IpAddress = null,
    address_ip6: ?Io.net.IpAddress = null,
    bootstrap: ?Io.net.IpAddress = null,
    bootstrap_host: [dht_node.router_host_bytes_max]u8 = undefined,
    bootstrap_host_len: u8 = 0,
    bootstrap_port: u16 = 0,
    public_address_ip4: ?Io.net.IpAddress = null,
    public_address_ip6: ?Io.net.IpAddress = null,
    resolver: ?Io.net.IpAddress = null,
    router_timeout_ms: u32 = 1000,
    read_only: bool = false,

    pub fn set_bootstrap_host(self: *DhtListen, text: []const u8) !void {
        const colon = std.mem.lastIndexOfScalar(u8, text, ':') orelse
            return error.InvalidDhtBootstrap;
        const host = text[0..colon];
        if (host.len == 0 or host.len > dht_node.router_host_bytes_max)
            return error.InvalidDhtBootstrap;
        @import("../net/proxy/socks5.zig").validate_hostname(host) catch
            return error.InvalidDhtBootstrap;
        const port = std.fmt.parseInt(u16, text[colon + 1 ..], 10) catch
            return error.InvalidDhtBootstrap;
        if (port == 0) return error.InvalidDhtBootstrap;
        @memcpy(self.bootstrap_host[0..host.len], host);
        self.bootstrap_host_len = @intCast(host.len);
        self.bootstrap_port = port;
        self.bootstrap = null;
    }

    pub fn bootstrap_name(self: *const DhtListen) ?[]const u8 {
        if (self.bootstrap_host_len == 0) return null;
        return self.bootstrap_host[0..self.bootstrap_host_len];
    }
};

pub const Engine = struct {
    ip_filter: ip_filter_module.Controller = .{},
    rates: transfer_rates.Controller = .{},
    runtime: runtime_module.Runtime = undefined,
    jobs: job_pool.Pool = .{},
    slots: []Slot = &.{},
    slots_reserved: []Slot = &.{},
    trust: @import("trust_store.zig").Store = .{},
    trust_default: []const u8 = &.{},
    tables: engine_tables.Tables = .{},
    active_pool: ActivePool = .{},
    connection_budget: seed_monitor_module.SessionBudget = .{},
    runtime_storage: ?@import("../io/pool.zig").Storage = null,
    runtime_workers: u32 = runtime_module.workers_max,
    workers_requested: u32 = runtime_module.workers_max,
    peer_connections_ceiling: u32 = std.math.maxInt(u32),
    transfers_limit: u16 = transfers_max,
    storage_memory_options: files_module.MemoryOptions = .{},
    slot_memory_options: engine_memory.Options = .{ .files_capacity = 1 },
    stamp_memory: files_module.Memory = .{},
    resume_memory: resume_session.Memory = .{},
    v2_peers_max: u8 = v2_download.peers_default,
    download_peers_max: u8 = download_peers_default,
    seed_connections_max: u8 = seed_monitor_module.active_connections_max,
    generation: u32 = 0,
    initialized: bool = false,
    opened_before: bool = false,
    pinned_address: usize = 0,
    read_piece_bytes: [tcp.piece_bytes_max]u8 align(cold_alignment) = undefined,
    piece_scratch: [stream_module.pieces_max]u8 align(cold_alignment) = undefined,
    reselect_stage: piece_stage.Workspace align(cold_alignment) = undefined,
    ready_pieces: [ready_pieces_max]u32 align(cold_alignment) = undefined,
    dht: dht_node.Node = .{},
    dht_state: [dht_node.state_bytes_max]u8 align(cold_alignment) = undefined,
    dht_state_scratch: [dht_node.state_bytes_max]u8 align(cold_alignment) = undefined,
    dht_state_len: usize = 0,
    dht_external: [2]?Io.net.IpAddress = @splat(null),
    dht_relay: dht_relay_module.Service = .{},
    dht_listen: ?DhtListen = null,
    lsd: lsd_service.Service = .{},
    natpmp: natpmp_service.Service = .{},
    incoming_tcp: incoming_listener.Listener = .{},
    lsd_networks: [lsd_policy.interfaces_max]lsd_policy.Network = undefined,
    lsd_networks_len: u8 = 0,
    lsd_networks_failure: ?anyerror = null,
    lsd_autostart_failure: ?anyerror = null,
    network_autostart: bool = false,
    dht_system_resolver: bool = false,
    external_address: external_address_module.ExternalAddress = .{},
    dht_job: dht_operations.Job = .{},
    port_mapping: port_mapping.Service = .{},
    port_mapping_auto: ?port_mapping.Config = null,
    port_mapping_template: port_mapping.Config = .{},
    peer_classes: peer_classes.Registry = .{},
    check_queue: check_queue.Queue = .{},
    ip_rules_workspace: ip_filter_rules.Workspace = .{},
    resume_workspace: resume_session.Workspace = .{},
    resume_output: []u8 = &.{},
    torrent_region: []u8 = &.{},
    resume_directory: [path_bytes_max]u8 align(cold_alignment) = undefined,
    resume_directory_length: usize = 0,
    stamp_files: files_module.Workspace = .{},
    webseed_snapshot: webseed_table.Snapshot = .{},
    class_limiter: class_rates.Limiter = undefined,
    utp_ingress: utp_ingress.Service = .{},
    utp_region: ?utp_ingress.Region = null,
    utp_relay: swarm_utp_relay.Service = .{},
    utp_relay_region: ?swarm_utp_relay.Region = null,
    ssl_memory: ?ssl_torrents.Memory = null,
    admission: []Admission = &.{},
    lsd_memory: lsd_service.Memory = .{},
    rtc_slots: []rtc_swarm.Slot = &.{},
    rtc: rtc_swarm.Service = .{},
    utp_self_endpoints: [1]Io.net.IpAddress = undefined,
    network: network_settings.Settings = .{},
    swarm_live: network_settings.swarm_settings.Live = .{},
    dial_control: dial_control.Control = .{},
    http_gate: @import("../tracker/http_client.zig").Gate = .{},
    farewells: @import("../tracker/farewell.zig").Board = .{},
    tracker_race: @import("../tracker/race.zig").Table = .{},
    farewells_dropped: u32 = 0,
    utp_tuning: utp_mux.TuningSource = .{},
    ssl: ssl_torrents.Service = .{},
    i2p: i2p_peers.Service = .{},
    origins: relay_origins.Table = .{},
    alert_queue: alerts.Queue = .{},
    session_watch: alerts.SessionWatch = .{},
    torrent_order: torrent_queue.Order = .{},
    file_spans: [alerts.files_tracked_max]alerts.FileSpan align(cold_alignment) = undefined,
    opened_ms: i64 = 0,
    local_trackers: local_tracker.Service = .{},
    call_mutex: Io.Mutex = .init,
    ticker: ?Io.Future(void) = null,
    tick_interval_ms: u32 = 0,
    ticks: std.atomic.Value(u64) = .init(0),
    tick_signal: std.atomic.Value(u32) = .init(0),
    ticker_parked: std.atomic.Value(bool) = .init(false),
    pool_trim_ticks: u8 = 0,
    queue_dirty: bool = false,
    queue_next_ms: i64 = 0,
    queue_signature: u64 = 0,
    queue_starved: bool = false,
    place_owed: bool = false,
    relistening: bool = false,
    lifecycle_quiet: bool = false,
    listener_utp_only: bool = false,
    dht_share: udp_share.Channel = .{},
    dht_shared: bool = false,
    dht_resume_pending: bool = false,
    dht_automatic: bool = false,
    dht_from_listener: bool = false,

    pub fn super_seeding(self: *Engine, handle: u32) !bool {
        const slot = try self.find(handle);
        return slot.live.super_seed_mode.enabled(false);
    }

    pub fn set_super_seeding(self: *Engine, handle: u32, enabled: bool) !bool {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (enabled) {
            if (slot.state == .failed) return slot.failure orelse error.TransferFailed;
            if (slot.mode == .download and slot.options.seed_after_download == null)
                return error.InvalidEngineOperation;
            try validate_super_seed_storage(&slot.live);
        }
        return slot.live.super_seed_mode.set(self.runtime.io(), enabled);
    }

    pub fn rate_limits(self: *Engine, handle: u32) !transfer_rates.Limits {
        const index = try self.rate_scope(handle);
        return self.rates.get_limits(self.runtime.io(), index);
    }

    pub fn set_rate_limits(
        self: *Engine,
        handle: u32,
        limits: transfer_rates.Limits,
    ) !transfer_rates.Limits {
        const index = try self.rate_scope(handle);
        try self.rates.configure(self.runtime.io(), index, limits);
        return self.rates.get_limits(self.runtime.io(), index);
    }

    pub fn torrent_limits(self: *Engine, handle: u32) !torrent_limits_module.Values {
        const slot = try self.find(handle);
        return slot.live.limits.load();
    }

    pub fn set_torrent_limits(
        self: *Engine,
        handle: u32,
        values: torrent_limits_module.Values,
    ) !torrent_limits_module.Values {
        const slot = try self.find(handle);
        try slot.live.limits.store(values);
        slot.resume_controls.max_connections = values.max_connections;
        slot.resume_controls.max_uploads = values.max_uploads;
        if (values.max_connections > 0) {
            const wanted: u8 = @intCast(@min(values.max_connections, self.download_peers_max));
            slot.options.swarm_tuning.peers_max = wanted;
            if (slot.v2) slot.v2_options.peers_max = wanted;
        }
        return slot.live.limits.load();
    }

    pub fn set_max_connections(self: *Engine, handle: u32, max_connections: i32) !void {
        var values = try self.torrent_limits(handle);
        values.max_connections = max_connections;
        _ = try self.set_torrent_limits(handle, values);
    }

    pub fn set_max_uploads(self: *Engine, handle: u32, max_uploads: i32) !void {
        var values = try self.torrent_limits(handle);
        values.max_uploads = max_uploads;
        _ = try self.set_torrent_limits(handle, values);
    }

    fn rate_scope(self: *Engine, handle: u32) !transfer_rates.ScopeIndex {
        if (!self.initialized) return error.EngineClosed;
        if (handle == 0) return transfer_rates.global_scope;
        const slot = try self.find(handle);
        return (slot.live.rate_scope orelse return error.InvalidRateScope).index;
    }

    pub fn prepare(self: *Engine) void {
        in_place.assign_defaults(Engine, self);
    }

    pub fn init(self: *Engine) !void {
        return self.init_with_options(.{});
    }

    pub fn init_with_options(self: *Engine, options: InitOptions) !void {
        if (self.initialized) return error.EngineAlreadyOpen;
        try validate_init(options);
        try self.allocate_slots(options);
        errdefer self.free_slots();
        if (self.opened_before) {
            inline for (reopened_fields) |name| in_place.assign_field(Engine, self, name);
        }
        self.opened_before = true;
        self.pinned_address = @intFromPtr(self);
        self.attach_tables();
        self.class_limiter = .init(&self.peer_classes);
        self.resume_directory_length = 0;
        self.lsd_autostart_failure = null;
        self.ticks.store(0, .release);
        self.v2_peers_max = options.v2_peers_max;
        self.download_peers_max = options.download_peers_max;
        self.seed_connections_max = options.seed_connections_max;
        self.network.storage = .{
            .files_capacity = options.files_capacity,
            .file_pool_size = options.file_pool_size,
        };
        self.network.max_metadata_size = options.metadata_bytes_max;
        try self.runtime.init_with(.{
            .workers = self.runtime_workers,
            .storage = self.runtime_storage,
        });
        errdefer self.runtime.deinit();
        try self.alert_queue.configure(
            self.runtime.io(),
            self.network.alert_queue_size,
            self.network.alert_mask,
        );
        try self.lsd.init(self.runtime.io());
        self.lsd.attach(self.lsd_memory);
        self.discover_lsd_interfaces();
        self.opened_ms = Io.Clock.awake.now(self.runtime.io()).toMilliseconds();
        self.sync_ssl_policy();
        self.set_connection_budget(self.network.swarm.connections_limit);
        self.initialized = true;
        self.network_autostart = options.network_autostart;
        self.dht_system_resolver = options.dht_system_resolver;
        self.sync_local_trackers();
        if (options.dht_autostart) |listen| self.autostart_dht(listen);
        if (self.network_autostart and self.network.transports.enable_lsd) self.autostart_lsd();
    }

    fn autostart_listener_dht(self: *Engine) void {
        if (!self.network_autostart or !self.network.transports.enable_incoming_utp) return;
        const io = self.runtime.io();
        if (self.dht_from_listener and !self.dht_shared) _ = self.release_automatic_dht();
        if (self.dht.ip4_enabled or self.dht.ip6_enabled) return;
        const listener = self.utp_ingress.snapshot(io).address orelse
            self.incoming_tcp.local_address(io) orelse return;
        const address = unbound_port(listener);
        self.autostart_dht(switch (address) {
            .ip4 => .{ .address_ip4 = address },
            .ip6 => .{ .address_ip6 = address },
        });
        self.dht_from_listener = self.dht_automatic;
        for (self.slots) |*slot| slot.dht_port = null;
    }

    fn autostart_dht(self: *Engine, listen: DhtListen) void {
        if (!self.network.dht.enabled or !self.dht_open()) return;
        if (self.start_dht_listen(listen)) |_| {
            self.dht_automatic = true;
        } else |err| self.alert_queue.post(self.runtime.io(), .{
            .kind = .listen_failed,
            .error_name = @errorName(err),
            .payload = .{ .listen = .{ .endpoint = listen.address_ip4, .socket = .utp } },
        });
    }

    pub fn deinit(self: *Engine) void {
        self.close() catch {};
    }

    fn assert_pinned(self: *const Engine) void {
        std.debug.assert(self.pinned_address == @intFromPtr(self));
    }

    pub fn lock_calls(self: *Engine) void {
        self.call_mutex.lockUncancelable(Io.Threaded.global_single_threaded.io());
    }

    pub fn try_lock_calls(self: *Engine) bool {
        return self.call_mutex.tryLock();
    }

    pub fn unlock_calls(self: *Engine) void {
        self.wake_parked_ticker();
        self.call_mutex.unlock(Io.Threaded.global_single_threaded.io());
    }

    pub fn ticker_parked_now(self: *const Engine) bool {
        return self.ticker_parked.load(.acquire);
    }

    fn wake_parked_ticker(self: *Engine) void {
        if (!self.ticker_parked.load(.acquire)) return;
        if (self.tick_idle()) return;
        self.ticker_parked.store(false, .release);
        _ = self.tick_signal.fetchAdd(1, .acq_rel);
        self.runtime.io().futexWake(u32, &self.tick_signal.raw, 1);
    }

    fn tick_idle(self: *const Engine) bool {
        if (self.queue_dirty or self.queue_starved) return false;
        if (self.check_queue.len != 0) return false;
        if (self.network.tracker.local_tracker_discovery) return false;
        for (self.slots) |*slot| if (!slot_idle(slot)) return false;
        return true;
    }

    pub fn start_ticker(self: *Engine, interval_ms: u32) !void {
        if (!self.initialized) return error.EngineClosed;
        if (interval_ms == 0 or interval_ms > tick_interval_ms_max)
            return error.InvalidTickInterval;
        if (self.ticker != null) return error.TickerRunning;
        self.tick_interval_ms = interval_ms;
        self.ticker = try self.runtime.io().concurrent(Engine.run_ticker, .{self});
    }

    pub fn ticker_running(self: *const Engine) bool {
        return self.ticker != null;
    }

    pub fn tick_count(self: *const Engine) u64 {
        return self.ticks.load(.acquire);
    }

    fn stop_ticker(self: *Engine) void {
        var future = self.ticker orelse return;
        future.cancel(self.runtime.io());
        self.ticker = null;
    }

    fn run_ticker(self: *Engine) void {
        const io = self.runtime.io();
        var turn: TickTurn = .{ .signal = self.tick_signal.load(.acquire) };
        var due_ms = Io.Clock.awake.now(io).toMilliseconds() + self.tick_interval_ms;
        while (true) {
            const left_ms = due_ms - Io.Clock.awake.now(io).toMilliseconds();
            const interval_ms = if (turn.parked)
                tick_parked_interval_ms
            else
                @max(left_ms, 1);
            io.futexWaitTimeout(u32, &self.tick_signal.raw, turn.signal, .{ .duration = .{
                .raw = .fromMilliseconds(interval_ms),
                .clock = .awake,
            } }) catch return;
            const now_ms = Io.Clock.awake.now(io).toMilliseconds();
            if (!turn.parked and now_ms < due_ms) {
                turn = self.locked_checks(io) catch return;
                continue;
            }
            due_ms = now_ms + self.tick_interval_ms;
            turn = self.locked_tick(io) catch return;
        }
    }

    fn locked_checks(self: *Engine, io: Io) Io.Cancelable!TickTurn {
        try self.call_mutex.lock(io);
        defer self.call_mutex.unlock(io);
        const signal = self.tick_signal.load(.acquire);
        self.pump_checks();
        return .{ .signal = signal };
    }

    fn locked_tick(self: *Engine, io: Io) Io.Cancelable!TickTurn {
        try self.call_mutex.lock(io);
        defer self.call_mutex.unlock(io);
        const signal = self.tick_signal.load(.acquire);
        self.tick();
        const parked = self.tick_idle();
        self.trim_runtime_pool(parked);
        self.ticker_parked.store(parked, .release);
        return .{ .signal = signal, .parked = parked };
    }

    fn trim_runtime_pool(self: *Engine, parked: bool) void {
        const parking = parked and !self.ticker_parked.load(.acquire);
        self.pool_trim_ticks +|= 1;
        if (!parking and self.pool_trim_ticks < pool_trim_interval_ticks) return;
        self.pool_trim_ticks = 0;
        self.runtime.pool.trim();
    }

    pub fn tick(self: *Engine) void {
        if (!self.initialized) return;
        self.assert_pinned();
        self.pump_checks();
        self.observe();
        self.trim_idle_active();
        self.queue_dirty = false;
        _ = self.ticks.fetchAdd(1, .acq_rel);
    }

    fn observe_on_call(self: *Engine) void {
        if (self.ticker != null and !self.ticker_parked.load(.acquire)) return;
        self.pump_checks();
        self.observe();
    }

    fn request_queue_update(self: *Engine) void {
        if (self.ticker != null) {
            self.queue_dirty = true;
            return;
        }
        self.observe();
    }

    pub fn close(self: *Engine) !void {
        if (!self.initialized) return;
        self.stop_ticker();
        self.ssl.stop(self.runtime.io());
        self.i2p.stop(self.runtime.io());
        self.rtc.stop(self.runtime.io());
        var close_failure: ?anyerror = null;
        const mapping_status = self.natpmp.stop(self.runtime.io()) catch |err| status: {
            close_failure = err;
            break :status natpmp_service.Snapshot{};
        };
        if (mapping_status.cleanup_failure) |failure| close_failure = failure;
        const ports_status = self.port_mapping.stop(self.runtime.io()) catch |err| status: {
            if (close_failure == null) close_failure = err;
            break :status port_mapping.Snapshot{};
        };
        self.port_mapping_auto = null;
        for (ports_status.providers) |provider| if (provider.cleanup_failure) |failure| {
            if (port_mapping.unanswered(failure)) continue;
            if (close_failure == null) close_failure = failure;
        };
        self.save_all_resume_files() catch |err| {
            if (close_failure == null) close_failure = err;
        };
        self.lsd.deinit(self.runtime.io());
        self.local_trackers.stop(self.runtime.io());
        self.dht_job.close(self.runtime.io());
        self.farewells.begin_close(self.runtime.io(), self.farewell_quiet_ms());
        self.http_gate.closing.store(true, .release);
        for (self.slots) |*slot| {
            self.detach_dht(slot);
            if (slot.state == .running) slot.cancel(self.runtime.io());
            slot.incoming.stop(self.runtime.io()) catch |err| {
                if (close_failure == null) close_failure = err;
            };
            slot.live.close(self.runtime.io());
            slot.close_webseeds();
            slot.state = .empty;
        }
        self.dht.close(self.runtime.io());
        self.dht_shared = false;
        self.dht_resume_pending = false;
        self.dht_automatic = false;
        self.close_dht_relay();
        self.dht_share.detach(self.runtime.io());
        self.utp_ingress.stop(self.runtime.io());
        self.utp_relay.stop(self.runtime.io());
        self.incoming_tcp.stop(self.runtime.io());
        self.jobs.close(self.runtime.io());
        self.farewells_dropped = self.farewells.close(self.runtime.io());
        self.runtime.deinit();
        self.free_slots();
        self.initialized = false;
        if (close_failure) |failure| return failure;
    }

    fn farewell_quiet_ms(self: *const Engine) u32 {
        const budget_ms = self.network.tracker.stop_timeout_ms();
        return @max(budget_ms, farewell_quiet_ms_default);
    }

    pub fn allocate_slots(self: *Engine, options: InitOptions) !void {
        const allocator = std.heap.page_allocator;
        const memory_options = options.memory();
        self.storage_memory_options = memory_options;
        self.slots_reserved = try lazy_memory.reserve(allocator, Slot, options.slot_count());
        self.slots = self.slots_reserved[0..0];
        errdefer self.free_slots();
        self.trust = try .init(allocator);
        self.farewells = try .init(allocator);
        self.tracker_race = try .init(allocator);
        self.http_gate = .{ .farewells = &self.farewells, .race = &self.tracker_race };
        self.tables = try engine_tables.Tables.init(allocator, options.tables());
        self.active_pool = try ActivePool.init(allocator, options.active_memory());
        self.admission = try lazy_memory.alloc(allocator, Admission, 1);
        self.lsd_memory = try lsd_service.Memory.init(allocator, options.slot_count());
        self.rtc_slots = try lazy_memory.alloc(
            allocator,
            rtc_swarm.Slot,
            options.rtc_slot_count(),
        );
        self.runtime_workers = try options.workers(thread_budget.current().available());
        self.workers_requested = options.workers_requested();
        self.peer_connections_ceiling = options.peer_connections_ceiling(self.runtime_workers);
        if (self.runtime_workers != runtime_module.workers_max) {
            const slots = runtime_module.Options.slots_for(self.runtime_workers);
            self.runtime_storage = try @import("../io/pool.zig").Storage.init(allocator, slots);
        }
        self.stamp_memory = try files_module.Memory.init(allocator, memory_options);
        self.resume_memory = try resume_session.Memory.init(allocator, options.files_capacity);
        self.resume_workspace.attach(self.resume_memory);
        self.resume_output = try lazy_memory.alloc(
            allocator,
            u8,
            engine_memory.resume_capacity(options.slot_memory()),
        );
        self.slot_memory_options = options.slot_memory();
        self.torrent_region = try lazy_memory.reserve(
            allocator,
            u8,
            engine_memory.record_stride(options.slot_memory()) * options.slot_count(),
        );
        self.transfers_limit = options.transfers_limit;
        self.utp_region = try utp_ingress.Region.init(allocator, utp_ingress.engine_bridges(
            @as(u32, options.seed_connections_max) + options.download_peers_max,
        ));
        self.utp_relay_region = try swarm_utp_relay.Region.init(allocator);
        self.ssl_memory = try ssl_torrents.Memory.init(allocator, ssl_relay_capacity(options));
        try self.ssl_memory.?.init_torrents(allocator, options.slot_count());
        try self.ssl.attach(self.ssl_memory.?);
    }

    pub fn commit_slot(self: *Engine) !*Slot {
        if (self.slots.len == self.slots_reserved.len) return error.TransferCapacityExceeded;
        const allocator = std.heap.page_allocator;
        const slot = &self.slots_reserved[self.slots.len];
        var storage = try files_module.Memory.init(allocator, self.storage_memory_options);
        errdefer storage.deinit(allocator);
        const record_capacity = engine_memory.record_capacity(self.slot_memory_options);
        const record_start = self.slots.len *
            engine_memory.record_stride(self.slot_memory_options);
        const record = self.torrent_region[record_start..][0..record_capacity];
        try lazy_memory.commit(std.mem.asBytes(slot));
        try lazy_memory.commit(record);
        var memory = try engine_memory.SlotMemory.init_borrowing(
            allocator,
            self.slot_memory_options,
            record,
        );
        errdefer memory.deinit(allocator);
        slot.prepare_zeroed();
        errdefer lazy_memory.discard(std.mem.asBytes(slot));
        try slot.attach_memory(memory, storage);
        self.slots = self.slots_reserved[0 .. self.slots.len + 1];
        return slot;
    }

    pub fn admit_default_trust(
        self: *Engine,
        source: []const u8,
        parts: []const @import("trust_store.zig").Part,
    ) void {
        self.trust.release(self.trust_default);
        self.trust_default = self.trust.acquire_joined(source, parts) orelse &.{};
    }

    pub fn use_default_trust(self: *Engine, roots: []const u8) void {
        self.trust.release(self.trust_default);
        self.trust_default = roots;
    }

    fn set_trust(self: *Engine, slot: *Slot, bytes: []const u8) void {
        self.trust.release(slot.tls_roots);
        slot.tls_roots = &.{};
        if (bytes.len == 0) {
            slot.tls_roots = self.trust.share(self.trust_default);
            return;
        }
        slot.tls_roots = self.trust.acquire(bytes) orelse own: {
            @memcpy(slot.tls_root[0..bytes.len], bytes);
            break :own slot.tls_root[0..bytes.len];
        };
    }

    fn clear_trust(self: *Engine, slot: *Slot) void {
        self.trust.release(slot.tls_roots);
        slot.tls_roots = &.{};
    }

    pub fn recycle_slot(self: *Engine, slot: *Slot) void {
        if (!slot.detached()) return;
        self.clear_trust(slot);
        const memory = slot.memory;
        const storage = slot.storage_memory;
        lazy_memory.discard(std.mem.asBytes(slot));
        memory.discard();
        storage.discard();
        slot.prepare_zeroed();
        slot.attach_memory(memory, storage) catch |err| {
            slot.failure = err;
        };
        slot.scratch_trimmed = true;
        self.shrink_slots();
    }

    fn shrink_slots(self: *Engine) void {
        const allocator = std.heap.page_allocator;
        while (self.slots.len != 0) {
            const last = &self.slots[self.slots.len - 1];
            if (!last.detached()) return;
            self.clear_trust(last);
            release_slot_memory(last, allocator);
            lazy_memory.discard(std.mem.asBytes(last));
            self.slots = self.slots_reserved[0 .. self.slots.len - 1];
        }
    }

    fn release_slot_memory(slot: *Slot, allocator: std.mem.Allocator) void {
        if (slot.storage_memory.entries.len != 0) slot.storage_memory.deinit(allocator);
        slot.storage_memory = .{};
        slot.live.pieces.attach(.{});
        slot.memory.deinit(allocator);
        slot.file_policy = .{};
    }

    fn attach_tables(self: *Engine) void {
        const tables = &self.tables;
        self.rates.attach(tables.rate_buckets);
        self.check_queue.attach(tables.check_entries);
        self.torrent_order.attach(tables.order_handles);
        self.incoming_tcp.attach(.{
            .entries = tables.route_entries,
            .queues = tables.route_queues,
            .pending = tables.route_pending,
            .encryption_slots = tables.encryption_slots,
        });
        self.incoming_tcp.alert_queue = &self.alert_queue;
        self.dht.attach_torrents(tables.dht_torrents);
        self.rtc.attach_slots(self.rtc_slots);
    }

    pub fn free_slots(self: *Engine) void {
        const allocator = std.heap.page_allocator;
        for (self.slots) |*slot| release_slot_memory(slot, allocator);
        if (self.stamp_memory.entries.len != 0) self.stamp_memory.deinit(allocator);
        self.stamp_memory = .{};
        self.resume_memory.deinit(allocator);
        if (self.resume_output.len != 0) lazy_memory.free(allocator, self.resume_output);
        self.resume_output = &.{};
        if (self.torrent_region.len != 0) lazy_memory.free(allocator, self.torrent_region);
        self.torrent_region = &.{};
        self.resume_workspace.attach(.{});
        self.trust.deinit(allocator);
        self.farewells.deinit(allocator);
        self.tracker_race.deinit(allocator);
        self.trust_default = &.{};
        lazy_memory.free(allocator, self.slots_reserved);
        self.slots_reserved = &.{};
        self.slots = &.{};
        self.tables.deinit(allocator);
        self.active_pool.deinit(allocator);
        lazy_memory.free(allocator, self.admission);
        self.admission = &.{};
        self.lsd_memory.deinit(allocator);
        lazy_memory.free(allocator, self.rtc_slots);
        self.rtc_slots = &.{};
        if (self.runtime_storage) |*storage| storage.deinit(allocator);
        self.runtime_storage = null;
        if (self.utp_region) |*region| region.deinit(allocator);
        self.utp_region = null;
        if (self.utp_relay_region) |*region| region.deinit(allocator);
        self.utp_relay_region = null;
        if (self.ssl_memory) |*memory| {
            self.ssl.detach();
            memory.deinit(allocator);
        }
        self.ssl_memory = null;
    }

    pub fn torrent_bytes_capacity(self: *const Engine) usize {
        return engine_memory.torrent_capacity(self.slot_memory_options);
    }

    pub fn resume_bytes_capacity(self: *const Engine) usize {
        return engine_memory.resume_capacity(self.slot_memory_options);
    }

    pub fn storage_memory_report(self: *const Engine) !MemoryReport {
        if (!self.initialized) return error.EngineClosed;
        const per_storage = files_module.Memory.bytes_required(self.storage_memory_options);
        const per_slot = engine_memory.SlotMemory.bytes_required(self.slot_memory_options);
        const count = self.slots_reserved.len;
        const resume_bytes = resume_session.Memory.bytes_required(
            self.storage_memory_options.files_capacity,
        ) + self.resume_output.len;
        return .{
            .slots = @intCast(count),
            .slot_bytes = @sizeOf(Slot),
            .slot_storage_bytes = per_storage,
            .stamp_storage_bytes = per_storage,
            .slot_startup_bytes = per_slot,
            .resume_bytes = resume_bytes,
            .total_bytes = count * (@sizeOf(Slot) + per_storage + per_slot) + per_storage +
                resume_bytes,
            .active_slots = self.active_pool.transfers_max,
            .active_slots_used = self.active_pool.used,
            .active_entry_bytes = ActivePool.bytes_required(.{
                .count = 1,
                .seed_peers_max = self.seed_connections_max,
                .download_peers_max = self.download_peers_max,
            }),
            .download_peer_bytes = download_peers.Arena.bytes_required(self.download_peers_max),
            .tables_bytes = engine_tables.Tables.bytes_required(.{
                .slots = @intCast(count),
                .active = self.active_pool.transfers_max,
            }),
        };
    }

    fn storage_tuning(self: *const Engine, slot: *const Slot) files_module.Tuning {
        const storage = self.network.storage;
        return .{
            .memory = limited_memory(slot.storage_memory, storage),
            .file_pool_size = storage.file_pool_size,
            .allocation = storage.storage_mode,
            .use_part_file = storage.use_part_file,
        };
    }

    pub fn port_mapping_start(self: *Engine, config: port_mapping.Config) !port_mapping.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        if (!self.network.exposure().port_mapping) return error.ProxyExposureDenied;
        return self.port_mapping.start(self.runtime.io(), config, &self.external_address);
    }

    pub fn port_mapping_snapshot(self: *Engine) !port_mapping.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.port_mapping.snapshot(self.runtime.io());
    }

    pub fn port_mapping_stop(self: *Engine) !port_mapping.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        self.port_mapping_auto = null;
        return self.port_mapping.stop(self.runtime.io());
    }

    pub fn configure_port_mapping(self: *Engine, template: port_mapping.Config) !void {
        if (!self.initialized) return error.EngineClosed;
        if (template.upnp_description_url.len != 0) return error.InvalidPortMappingOptions;
        self.port_mapping_template = template;
        self.stop_auto_port_mapping();
        self.sync_port_mapping();
    }

    fn sync_port_mapping(self: *Engine) void {
        const desired = self.port_mapping_desired() orelse return self.stop_auto_port_mapping();
        const active = self.port_mapping_auto orelse return self.start_auto_port_mapping(desired);
        if (!same_port_mapping_policy(active, desired)) {
            self.stop_auto_port_mapping();
            return self.start_auto_port_mapping(desired);
        }
        const io = self.runtime.io();
        _ = self.port_mapping.update_ports(io, desired.tcp_port, desired.udp_port) catch |err| {
            self.port_mapping_auto = null;
            return self.post_port_mapping_failure(desired, err);
        };
        self.port_mapping_auto = desired;
    }

    fn port_mapping_desired(self: *Engine) ?port_mapping.Config {
        const settings = &self.network;
        if (!settings.port_mapping_enabled() or !settings.exposure().port_mapping) return null;
        const listener = self.incoming_tcp.snapshot(self.runtime.io()).address;
        const tcp_port: u16 = if (listener) |address| address.getPort() else 0;
        const udp_port = self.udp_listen_port();
        if (tcp_port == 0 and udp_port == 0) return null;
        var config = self.port_mapping_template;
        config.enable_natpmp = settings.enable_natpmp;
        config.enable_pcp = settings.enable_pcp;
        config.enable_upnp = settings.enable_upnp;
        config.enable_ipv6 = settings.port_mapping_ipv6;
        config.lifetime_seconds = settings.natpmp_lease_duration_s;
        config.upnp_lifetime_seconds = settings.upnp_lease_duration_s;
        if (settings.natpmp_gateway) |gateway| switch (gateway) {
            .ip4 => config.gateway = gateway,
            .ip6 => config.gateway6 = gateway,
        };
        config.tcp_port = tcp_port;
        config.udp_port = udp_port;
        return config;
    }

    fn udp_listen_port(self: *Engine) u16 {
        const io = self.runtime.io();
        if (self.utp_ingress.snapshot(io).address) |address| return address.getPort();
        const status = self.dht.snapshot(io) catch return 0;
        if (status.ip4_enabled and status.ip4.phase == .listening)
            if (status.ip4.bound_address) |address| return address.getPort();
        if (status.ip6_enabled and status.ip6.phase == .listening)
            if (status.ip6.bound_address) |address| return address.getPort();
        return 0;
    }

    fn start_auto_port_mapping(self: *Engine, config: port_mapping.Config) void {
        const io = self.runtime.io();
        _ = self.port_mapping.start(io, config, &self.external_address) catch |err| {
            if (err != error.PortMappingAlreadyRunning) self.post_port_mapping_failure(config, err);
            return;
        };
        self.port_mapping_auto = config;
    }

    fn stop_denied_port_mapping(self: *Engine, next: *const network_settings.Settings) void {
        if (next.exposure().port_mapping) return;
        const io = self.runtime.io();
        self.stop_auto_port_mapping();
        if (!next.enable_natpmp) _ = self.natpmp.stop(io) catch {};
        if (!next.port_mapping_enabled()) _ = self.port_mapping.stop(io) catch {};
    }

    fn stop_auto_port_mapping(self: *Engine) void {
        if (self.port_mapping_auto == null) return;
        self.port_mapping_auto = null;
        _ = self.port_mapping.stop(self.runtime.io()) catch {};
    }

    fn post_port_mapping_failure(self: *Engine, config: port_mapping.Config, err: anyerror) void {
        const transport: alerts.PortmapTransport = if (config.enable_pcp)
            .pcp
        else if (config.enable_natpmp) .natpmp else .upnp;
        self.alert_queue.post(self.runtime.io(), .{
            .kind = .portmap_error,
            .error_name = @errorName(err),
            .payload = .{ .portmap = .{ .protocol = 0, .transport = transport } },
        });
    }

    fn same_port_mapping_policy(active: port_mapping.Config, desired: port_mapping.Config) bool {
        var left = active;
        var right = desired;
        left.tcp_port = 0;
        left.udp_port = 0;
        right.tcp_port = 0;
        right.udp_port = 0;
        return std.meta.eql(left, right);
    }

    pub fn set_ip_filter(
        self: *Engine,
        rules: []const ip_filter_rules.Rule,
    ) !ip_filter_module.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        const io = self.runtime.io();
        const status = try self.ip_filter.configure_rules(io, rules, &self.ip_rules_workspace);
        self.sync_ssl_policy();
        return status;
    }

    pub fn set_port_filter(
        self: *Engine,
        rules: []const ip_filter_rules.PortRule,
    ) !ip_filter_module.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        const status = try self.ip_filter.configure_ports(self.runtime.io(), rules);
        self.sync_ssl_policy();
        return status;
    }

    pub fn ip_filter_snapshot(self: *Engine) !ip_filter_module.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.ip_filter.snapshot(self.runtime.io());
    }

    pub fn set_peer_class(
        self: *Engine,
        class: peer_classes.Class,
        info: peer_classes.Info,
    ) !peer_classes.Info {
        if (!self.initialized) return error.EngineClosed;
        try info.validate();
        const io = self.runtime.io();
        if (class == .global) try self.rates.configure(io, transfer_rates.global_scope, .{
            .download_limit_bytes_s = info.download_limit_bytes_s,
            .upload_limit_bytes_s = info.upload_limit_bytes_s,
        });
        _ = try self.peer_classes.set(io, class, info);
        return self.peer_classes.get(io, class);
    }

    pub fn peer_class(self: *Engine, class: peer_classes.Class) !peer_classes.Info {
        if (!self.initialized) return error.EngineClosed;
        const io = self.runtime.io();
        var info = self.peer_classes.get(io, class);
        if (class == .global) {
            const limits = try self.rates.get_limits(io, transfer_rates.global_scope);
            info.download_limit_bytes_s = limits.download_limit_bytes_s;
            info.upload_limit_bytes_s = limits.upload_limit_bytes_s;
        }
        return info;
    }

    pub fn resolve_peer_class(
        self: *Engine,
        address: Io.net.IpAddress,
        transport: peer_classes.Transport,
    ) !peer_classes.Effective {
        if (!self.initialized) return error.EngineClosed;
        return self.peer_classes.resolve(self.runtime.io(), address, transport);
    }

    fn peer_filter_for(
        self: *Engine,
        transport: tcp.Transport,
        fallback: bool,
    ) !?*ip_filter_module.Controller {
        const io = self.runtime.io();
        const enforcing = self.ip_filter.enforcing(io);
        if (transport != .tcp or fallback) return if (enforcing) &self.ip_filter else null;
        if (self.incoming_tcp.snapshot(io).address != null) {
            const listener = self.incoming_tcp.peer_filter;
            if (enforcing and listener == null) return error.InvalidPeerFilter;
            return listener;
        }
        return &self.ip_filter;
    }

    pub fn natpmp_start(self: *Engine, options: natpmp_service.Config) !natpmp_service.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        if (!self.network.exposure().port_mapping) return error.ProxyExposureDenied;
        return self.natpmp.start(self.runtime.io(), options);
    }

    pub fn natpmp_snapshot(self: *Engine) !natpmp_service.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.natpmp.snapshot(self.runtime.io());
    }

    pub fn natpmp_stop(self: *Engine) !natpmp_service.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.natpmp.stop(self.runtime.io());
    }

    pub fn lsd_start(self: *Engine, options: lsd_service.Config) !lsd_service.Status {
        if (!self.initialized) return error.EngineClosed;
        if (!self.network.exposure().lsd) return error.ProxyExposureDenied;
        if (!self.network.transports.enable_lsd) return error.TransportDisabled;
        if (options.networks.len != 0 or !options.access.allowed())
            return self.lsd.start(self.runtime.io(), options);
        if (self.lsd_networks_failure) |failure| return failure;
        if (self.lsd_networks_len == 0) return error.LsdNoEligibleInterfaces;
        return self.lsd.start(self.runtime.io(), .{
            .networks = self.lsd_networks[0..self.lsd_networks_len],
            .access = options.access,
        });
    }

    fn autostart_lsd(self: *Engine) void {
        const io = self.runtime.io();
        if (self.lsd.snapshot(io).phase == .running) return;
        _ = self.lsd_start(.{}) catch |err| {
            self.lsd_autostart_failure = err;
            return;
        };
        self.lsd_autostart_failure = null;
    }

    pub fn lsd_autostart_error(self: *const Engine) ?anyerror {
        return self.lsd_autostart_failure;
    }

    pub fn listen_tcp(self: *Engine, address: Io.net.IpAddress) !incoming_listener.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        if (!self.network.exposure().incoming_peers) return error.ProxyExposureDenied;
        const transports = self.network.transports;
        const utp_only = !transports.enable_incoming_tcp;
        if (utp_only and !transports.enable_incoming_utp) return error.TransportDisabled;
        try @import("../net/utp/address.zig").validate_listen(address);
        const io = self.runtime.io();
        self.http_gate.forget_silence(io);
        const replacing = self.incoming_tcp.snapshot(io).address != null;
        if (replacing or self.has_seeds()) self.suspend_for_relisten();
        defer if (self.relistening) self.finish_relisten();
        if (replacing) {
            self.stop_utp_ingress();
            self.incoming_tcp.stop(io);
        }
        defer self.resume_suspended_dht();
        self.listener_utp_only = utp_only;
        if (utp_only) return self.listen_utp_only(address);
        const status = self.incoming_tcp.start(io, .{
            .address = address,
            .peer_filter = &self.ip_filter,
            .origins = &self.origins,
            .ssl = &self.ssl,
            .encryption = self.network.encryption,
            .handshake_timeout_ms = self.network.connections.handshake_timeout_s *
                std.time.ms_per_s,
        }) catch |err| {
            self.alert_queue.post(io, .{
                .kind = .listen_failed,
                .error_name = @errorName(err),
                .payload = .{ .listen = .{ .endpoint = address, .socket = .tcp } },
            });
            return err;
        };
        self.alert_queue.post(io, .{ .kind = .listen_succeeded, .payload = .{ .listen = .{
            .endpoint = status.address,
            .socket = .tcp,
        } } });
        self.sync_listener_peers();
        if (status.address) |bound| self.start_utp_ingress(bound);
        if (!self.relistening) for (self.slots) |*slot| self.attach_started_download(slot);
        self.sync_port_mapping();
        self.autostart_listener_dht();
        return status;
    }

    fn listen_utp_only(self: *Engine, address: Io.net.IpAddress) !incoming_listener.Snapshot {
        const io = self.runtime.io();
        const internal: Io.net.IpAddress = switch (address) {
            .ip4 => .{ .ip4 = .loopback(0) },
            .ip6 => .{ .ip6 = .loopback(0) },
        };
        _ = try self.incoming_tcp.start(io, .{
            .address = internal,
            .peer_filter = &self.ip_filter,
            .origins = &self.origins,
            .ssl = &self.ssl,
            .encryption = self.network.encryption,
            .relayed_only = true,
        });
        const target = self.incoming_tcp.local_address(io) orelse
            return error.InvalidTransportState;
        const bound = self.start_utp_ingress_to(address, target) catch |err| {
            self.incoming_tcp.stop(io);
            return err;
        };
        self.incoming_tcp.advertise(io, bound);
        if (!self.relistening) for (self.slots) |*slot| self.attach_started_download(slot);
        self.sync_port_mapping();
        self.autostart_listener_dht();
        return self.incoming_tcp.snapshot(io);
    }

    fn has_seeds(self: *const Engine) bool {
        for (self.slots) |*slot| if (slot.state != .empty and slot.mode == .seed) return true;
        return false;
    }

    fn suspend_for_relisten(self: *Engine) void {
        self.relistening = true;
        for (self.slots) |*slot| {
            if (slot.state == .empty) continue;
            slot.resume_after_relisten = false;
            if (slot.state == .running) {
                _ = self.pause(slot.handle) catch continue;
                slot.resume_after_relisten = slot.state == .paused;
            }
            self.park_incoming(slot);
            self.release_active(slot);
        }
    }

    fn finish_relisten(self: *Engine) void {
        const io = self.runtime.io();
        const shared = self.incoming_tcp.snapshot(io).address;
        for (self.slots) |*slot| {
            if (slot.state == .empty) continue;
            self.rebind_listener(slot, shared) catch |err| {
                slot.alert_sink.post_error(io, .torrent_error, err, .none);
                slot.resume_after_relisten = false;
            };
        }
        for (self.slots) |*slot| {
            if (!slot.resume_after_relisten) continue;
            slot.resume_after_relisten = false;
            if (slot.state != .paused) continue;
            _ = self.resume_transfer(slot.handle) catch |err| {
                slot.alert_sink.post_error(io, .torrent_error, err, .none);
            };
        }
        self.relistening = false;
    }

    fn rebind_listener(self: *Engine, slot: *Slot, shared: ?Io.net.IpAddress) !void {
        const binding: ?incoming_listener.Binding = if (shared != null)
            .{ .owner = &self.incoming_tcp, .handle = slot.handle }
        else
            null;
        if (slot.mode == .seed) {
            if (slot.seed_transport != .tcp) return;
            if (slot.shared_incoming == null and shared == null) return;
            slot.seed_address = shared orelse unbound_port(slot.seed_address);
            slot.shared_incoming = binding;
            return;
        }
        if (slot.options.transport != .tcp and !self.listener_utp_only) return;
        var config = slot.options.seed_after_download orelse return;
        if (slot.shared_incoming != null) {
            config.address = unbound_port(config.address);
            config.incoming_listener = null;
        }
        if (shared) |address| {
            config.address = address;
            config.incoming_listener = binding;
            config.peer_filter = self.incoming_tcp.peer_filter;
            slot.options.peer_filter = self.incoming_tcp.peer_filter;
            if (slot.v2) slot.v2_options.peer_filter = self.incoming_tcp.peer_filter;
        }
        try auto_seed.validate(config, slot.options.dht_bootstrap);
        slot.options.seed_after_download = config;
        slot.shared_incoming = binding;
    }

    fn attach_started_download(self: *Engine, slot: *Slot) void {
        if (slot.mode != .download) return;
        if (slot.network_proxy != null) return;
        if (slot.state != .running and slot.state != .paused) return;
        if (slot.dynamic_selection) {
            if (slot.incoming.config != null) return;
        } else if (!slot.accepts_download_route()) return;
        const running = slot.state == .running;
        if (running) _ = self.pause(slot.handle) catch return;
        if (slot.state != .paused) return;
        self.prepare_incoming(slot) catch |err| {
            slot.alert_sink.post_error(self.runtime.io(), .torrent_error, err, .none);
        };
        if (running) _ = self.resume_transfer(slot.handle) catch {};
    }

    fn start_utp_ingress(self: *Engine, bound: Io.net.IpAddress) void {
        if (!self.network.transports.enable_incoming_utp) return;
        _ = self.start_utp_ingress_to(bound, relay_origins.listener_target(bound)) catch return;
    }

    fn start_utp_ingress_to(
        self: *Engine,
        bound: Io.net.IpAddress,
        target: Io.net.IpAddress,
    ) !Io.net.IpAddress {
        if (self.dht_holds_port(bound)) self.suspend_dht();
        defer self.resume_suspended_dht();
        const io = self.runtime.io();
        const status = self.utp_ingress.start(io, .{
            .address = bound,
            .target = target,
            .peer_filter = &self.ip_filter,
            .origins = &self.origins,
            .multiplexer_region = if (self.utp_region) |region| region.storage.region else null,
            .bridges = if (self.utp_region) |region| region.bridges else null,
            .tuning_source = &self.utp_tuning,
            .datagram_sink = self.dht_share.sink(),
        }) catch |err| {
            self.alert_queue.post(io, .{
                .kind = .listen_failed,
                .error_name = @errorName(err),
                .payload = .{ .listen = .{ .endpoint = bound, .socket = .utp } },
            });
            return err;
        };
        self.alert_queue.post(io, .{ .kind = .listen_succeeded, .payload = .{ .listen = .{
            .endpoint = status.address orelse bound,
            .socket = .utp,
        } } });
        const endpoint = status.address orelse bound;
        self.utp_self_endpoints[0] = endpoint;
        const socket = self.utp_ingress.multiplexer.bound_socket(io) catch return endpoint;
        self.dht_share.attach(io, socket);
        return endpoint;
    }

    fn stop_utp_ingress(self: *Engine) void {
        if (self.dht_shared) self.suspend_dht();
        self.dht_share.detach(self.runtime.io());
        self.utp_ingress.stop(self.runtime.io());
    }

    fn dht_holds_port(self: *Engine, bound: Io.net.IpAddress) bool {
        if (self.dht_shared) return false;
        const status = self.dht.snapshot(self.runtime.io()) catch return false;
        const enabled = if (bound == .ip4) status.ip4_enabled else status.ip6_enabled;
        if (!enabled) return false;
        const listener = if (bound == .ip4) status.ip4 else status.ip6;
        const address = listener.bound_address orelse return false;
        return address.getPort() == bound.getPort();
    }

    fn suspend_dht(self: *Engine) void {
        var listen = self.dht_listen orelse return;
        const io = self.runtime.io();
        const status = self.dht.snapshot(io) catch return;
        if (!status.listening()) return;
        if (status.ip4_enabled) if (status.ip4.bound_address) |address| {
            listen.address_ip4 = address;
        };
        if (status.ip6_enabled) if (status.ip6.bound_address) |address| {
            listen.address_ip6 = address;
        };
        _ = self.dht_state_bytes();
        _ = self.dht.stop(io) catch {};
        self.dht_listen = listen;
        self.dht_shared = false;
        self.dht_resume_pending = true;
    }

    fn resume_suspended_dht(self: *Engine) void {
        if (!self.dht_resume_pending) return;
        self.dht_resume_pending = false;
        var listen = self.dht_listen orelse return;
        if (self.utp_ingress.snapshot(self.runtime.io()).address) |utp| {
            if (utp == .ip4) if (listen.address_ip4) |*address| address.setPort(utp.getPort());
            if (utp == .ip6) if (listen.address_ip6) |*address| address.setPort(utp.getPort());
        }
        _ = self.start_dht_listen(listen) catch |err| {
            const endpoint = listen.address_ip4 orelse listen.address_ip6;
            self.alert_queue.post(self.runtime.io(), .{
                .kind = .listen_failed,
                .error_name = @errorName(err),
                .payload = .{ .listen = .{ .endpoint = endpoint, .socket = .utp } },
            });
        };
    }

    fn share_dht_socket(self: *Engine, config: *dht_node.Config) void {
        if (config.relay != null) return;
        const utp = self.utp_ingress.snapshot(self.runtime.io()).address orelse return;
        const requested = if (utp == .ip4) &config.address_ip4 else &config.address_ip6;
        const address = requested.* orelse return;
        if (address.getPort() == 0) {
            var listener_port = address;
            listener_port.setPort(utp.getPort());
            if (!shares_udp_port(listener_port, utp)) return;
            requested.* = listener_port;
        } else if (!shares_udp_port(address, utp)) return;
        if (utp == .ip4) {
            config.shared_ip4 = &self.dht_share;
        } else config.shared_ip6 = &self.dht_share;
    }

    pub fn dht_shares_utp_socket(self: *const Engine) bool {
        return self.dht_shared;
    }

    pub fn set_rtc_trackers(self: *Engine, config: rtc_swarm.Config) !rtc_swarm.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        if (config.trackers.len != 0 and self.network_proxy_configured())
            return error.ProxyExposureDenied;
        var configured = config;
        configured.origins = &self.origins;
        configured.peer_filter = &self.ip_filter;
        return self.rtc.configure(self.runtime.io(), configured);
    }

    pub fn rtc_snapshot(self: *Engine) !rtc_swarm.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.rtc.snapshot(self.runtime.io());
    }

    fn network_proxy_configured(self: *const Engine) bool {
        return self.network.proxy_config() != null;
    }

    fn attach_rtc(self: *Engine, slot: *Slot) void {
        slot.rtc_bridge_pending = false;
        var options = self.rtc_options(slot) orelse return;
        options.bans = &slot.resume_controls.bans;
        self.rtc.attach(self.runtime.io(), options) catch return;
    }

    fn attach_pending_rtc(self: *Engine, slot: *Slot) void {
        if (!slot.rtc_bridge_pending or slot.state != .running) return;
        if (self.seed_bridge_listener(slot) == null) return;
        self.attach_rtc(slot);
    }

    fn rtc_options(self: *Engine, slot: *Slot) ?rtc_swarm.Attach {
        if (!self.rtc.enabled() or slot.network_proxy != null or rtc_private(slot)) return null;
        const hashes = dht_hashes(slot);
        const primary = hashes.primary orelse return null;
        if (slot.mode == .seed) {
            if (slot.seed_transport != .tcp) return null;
            const listener = self.seed_bridge_listener(slot) orelse {
                slot.rtc_bridge_pending = slot.shared_incoming == null;
                return null;
            };
            return .{
                .handle = slot.handle,
                .info_hash = primary,
                .alternate_info_hash = hashes.secondary,
                .role = .seed,
                .seed_target = relay_origins.listener_target(listener),
            };
        }
        const transport = if (slot.v2) slot.v2_options.transport else slot.options.transport;
        const fallback = if (slot.v2)
            slot.v2_options.transport_fallback
        else
            slot.options.transport_fallback;
        if (transport != .tcp and !fallback) return null;
        return .{
            .handle = slot.handle,
            .info_hash = primary,
            .alternate_info_hash = hashes.secondary,
            .role = .download,
            .inject_context = slot,
            .inject = rtc_inject,
            .relay = rtc_relay,
        };
    }

    fn seed_bridge_listener(self: *Engine, slot: *Slot) ?Io.net.IpAddress {
        if (slot.shared_incoming != null)
            return self.incoming_tcp.local_address(self.runtime.io());
        const bound = slot.seed_monitor.snapshot().bound_address orelse return null;
        if (bound.getPort() == 0) return null;
        return bound;
    }

    pub fn listen_utp_snapshot(self: *Engine) !utp_ingress.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.utp_ingress.snapshot(self.runtime.io());
    }

    fn holepunch_for(self: *Engine, slot: *const Slot) ?swarm_module.Holepunch {
        if (slot.mode != .download or slot.v2) return null;
        if (!slot.options.swarm_tuning.holepunch or slot.network_proxy != null) return null;
        if (slot.options.transport != .utp and !slot.options.transport_fallback) return null;
        return self.shared_holepunch();
    }

    fn v2_holepunch_for(self: *Engine, slot: *const Slot) ?swarm_module.Holepunch {
        if (slot.mode != .download or !slot.v2 or slot.network_proxy != null) return null;
        if (!slot.options.swarm_tuning.holepunch) return null;
        if (slot.v2_options.transport != .utp and !slot.v2_options.transport_fallback)
            return null;
        return self.shared_holepunch();
    }

    fn shared_holepunch(self: *Engine) swarm_module.Holepunch {
        const multiplexer = self.utp_ingress.shared_multiplexer() orelse
            return .{ .accept_unsolicited_connect = false };
        return .{
            .multiplexer = multiplexer,
            .self_endpoints = &self.utp_self_endpoints,
            .accept_unsolicited_connect = true,
        };
    }

    pub fn listen_tcp_snapshot(self: *Engine) !incoming_listener.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.incoming_tcp.snapshot(self.runtime.io());
    }

    pub fn listen_tcp_stop(self: *Engine) !void {
        if (!self.initialized) return error.EngineClosed;
        self.stop_listener();
    }

    fn stop_listener(self: *Engine) void {
        const io = self.runtime.io();
        self.http_gate.forget_silence(io);
        defer self.resume_suspended_dht();
        if (self.incoming_tcp.snapshot(io).address == null) {
            self.stop_utp_ingress();
            self.incoming_tcp.stop(io);
            return self.sync_port_mapping();
        }
        self.suspend_for_relisten();
        self.stop_utp_ingress();
        self.incoming_tcp.stop(io);
        self.finish_relisten();
        self.sync_port_mapping();
    }

    fn discover_lsd_interfaces(self: *Engine) void {
        self.lsd_networks_len = 0;
        self.lsd_networks_failure = null;
        var bytes: [lsd_interfaces.bytes_max]u8 = undefined;
        const networks = lsd_interfaces.discover(self.runtime.io(), &bytes, &self.lsd_networks) catch |err| {
            self.lsd_networks_failure = err;
            return;
        };
        self.lsd_networks_len = @intCast(networks.len);
    }

    pub fn lsd_snapshot(self: *Engine) !lsd_service.Status {
        if (!self.initialized) return error.EngineClosed;
        return self.lsd.snapshot(self.runtime.io());
    }

    pub fn lsd_stop(self: *Engine) !lsd_service.Status {
        if (!self.initialized) return error.EngineClosed;
        return self.lsd.stop(self.runtime.io());
    }

    pub fn dht_start(self: *Engine, options: dht_node.Config) !dht_node.Status {
        if (!self.initialized) return error.EngineClosed;
        if (!self.dht_open()) return error.ProxyExposureDenied;
        if (!self.network.dht.enabled) return error.DhtDisabled;
        if (self.dht.ip4_enabled or self.dht.ip6_enabled) return error.DhtListenerAlreadyRunning;
        var config = options;
        if (config.state.len == 0) config.state = self.dht_state[0..self.dht_state_len];
        config.address_filter = if (self.network.apply_filter_to_dht)
            .{ .context = &self.ip_filter, .allows = dht_address_allowed }
        else
            null;
        self.dht_external = @splat(null);
        self.dht_listen = null;
        try self.relay_dht(&config);
        errdefer self.close_dht_relay();
        self.share_dht_socket(&config);
        const status = try self.dht.start(self.runtime.io(), config);
        self.dht_shared = config.shared_ip4 != null or config.shared_ip6 != null;
        self.sync_port_mapping();
        return status;
    }

    fn resolve_proxy_host(self: *Engine, next: *network_settings.Proxy) !void {
        const name = next.hostname() orelse return;
        if (next.kind == .none) return;
        const current = &self.network.proxy;
        const unresolved = switch (current.address) {
            .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
            .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        };
        if (!unresolved and current.hostname() != null and
            std.mem.eql(u8, current.hostname().?, name) and
            current.address.getPort() == next.address.getPort())
        {
            next.address = current.address;
            return;
        }
        next.address = @import("../net/proxy/host.zig").resolve(self.runtime.io(), .{
            .host = name,
            .port = next.address.getPort(),
        }) catch return error.ProxyHostnameUnresolved;
    }

    fn dht_open(self: *const Engine) bool {
        const open = self.network.exposure();
        return open.dht or open.relayed_dht;
    }

    fn relay_dht(self: *Engine, config: *dht_node.Config) !void {
        self.close_dht_relay();
        if (!self.network.exposure().relayed_dht) return;
        const proxy_config = self.network.proxy_config() orelse return error.ProxyExposureDenied;
        const relay = try self.dht_relay.start(self.runtime.io(), .{ .config = proxy_config });
        config.relay = relay;
        config.relay_route = self.dht_relay.relay_route();
        config.resolver = null;
        if (relay.address == .ip4) config.address_ip6 = null else config.address_ip4 = null;
    }

    fn close_dht_relay(self: *Engine) void {
        self.dht_relay.stop(self.runtime.io());
    }

    pub fn dht_relay_snapshot(self: *Engine) !dht_relay_module.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.dht_relay.snapshot(self.runtime.io());
    }

    pub fn dht_start_listen(self: *Engine, listen: DhtListen) !dht_node.Status {
        if (!self.initialized) return error.EngineClosed;
        const replaced = self.release_automatic_dht();
        return self.start_dht_listen(listen) catch |err| {
            if (replaced) |previous| self.autostart_dht(previous);
            return err;
        };
    }

    fn release_automatic_dht(self: *Engine) ?DhtListen {
        if (!self.dht_automatic) return null;
        const previous = self.dht_listen;
        _ = self.dht_state_bytes();
        _ = self.dht_stop() catch {};
        self.dht_automatic = false;
        return previous;
    }

    fn dht_router_resolver(self: *Engine) ?Io.net.IpAddress {
        if (!self.dht_system_resolver or self.network_proxy_configured()) return null;
        return system_resolver(self.runtime.io());
    }

    fn start_dht_listen(self: *Engine, listen: DhtListen) !dht_node.Status {
        const settings = &self.network.dht;
        var routers: network_settings.dht_settings.Routers = undefined;
        var host: [64]u8 = undefined;
        var resolver = listen.resolver;
        const listed: []const dht_node.Router = if (listen.bootstrap) |address| listed: {
            routers[0] = .{
                .host = try network_settings.host_text(address, &host),
                .port = address.getPort(),
            };
            break :listed routers[0..1];
        } else if (listen.bootstrap_name()) |name| listed: {
            routers[0] = try self.named_bootstrap(.{
                .name = name,
                .port = listen.bootstrap_port,
                .family = if (listen.address_ip4 != null) .ip4 else .ip6,
            }, &host, &resolver);
            break :listed routers[0..1];
        } else listed: {
            resolver = resolver orelse self.dht_router_resolver();
            break :listed try network_settings.dht_settings.parse_routers(
                settings.bootstrap_text(),
                &routers,
            );
        };
        const status = try self.dht_start(.{
            .address_ip4 = listen.address_ip4,
            .address_ip6 = listen.address_ip6,
            .public_address_ip4 = listen.public_address_ip4,
            .public_address_ip6 = listen.public_address_ip6,
            .routers = listed,
            .resolver = resolver,
            .router_timeout_ms = listen.router_timeout_ms,
            .read_only = listen.read_only or settings.read_only,
            .settings = settings.node,
        });
        self.dht_listen = listen;
        return status;
    }

    const NamedBootstrap = struct {
        name: []const u8,
        port: u16,
        family: Io.net.IpAddress.Family,
    };

    fn named_bootstrap(
        self: *Engine,
        named: NamedBootstrap,
        literal: *[64]u8,
        resolver: *?Io.net.IpAddress,
    ) !dht_node.Router {
        if (self.network_proxy_configured()) return error.ProxyHostnameUnresolved;
        const io = self.runtime.io();
        const resolved = @import("../net/proxy/host.zig").resolve(io, .{
            .host = named.name,
            .port = named.port,
            .resolver = resolver.*,
            .family = named.family,
        }) catch {
            resolver.* = resolver.* orelse system_resolver(io);
            return .{ .host = named.name, .port = named.port };
        };
        return .{
            .host = try network_settings.host_text(resolved, literal),
            .port = named.port,
        };
    }

    fn restart_dht(self: *Engine) void {
        var listen = self.dht_listen orelse return;
        const io = self.runtime.io();
        const status = self.dht.snapshot(io) catch return;
        if (!status.listening()) return;
        if (status.ip4_enabled) if (status.ip4.bound_address) |address| {
            listen.address_ip4 = address;
        };
        if (status.ip6_enabled) if (status.ip6.bound_address) |address| {
            listen.address_ip6 = address;
        };
        _ = self.dht_state_bytes();
        _ = self.dht.stop(io) catch {};
        _ = self.start_dht_listen(listen) catch {};
    }

    pub fn dht_snapshot(self: *Engine) !dht_node.Status {
        if (!self.initialized) return error.EngineClosed;
        return self.dht.snapshot(self.runtime.io());
    }

    pub fn dht_stop(self: *Engine) !dht_node.Status {
        if (!self.initialized) return error.EngineClosed;
        const status = try self.dht.stop(self.runtime.io());
        self.dht_shared = false;
        self.dht_resume_pending = false;
        self.dht_automatic = false;
        self.close_dht_relay();
        self.sync_port_mapping();
        return status;
    }

    pub fn dht_operation_start(self: *Engine, request: dht_operations.Request) !u32 {
        if (!self.initialized) return error.EngineClosed;
        try self.validate_dht_request(request);
        return self.dht_job.start_on_node(self.runtime.io(), &self.dht, request);
    }

    fn prepare_dht(self: *Engine, slot: *Slot) void {
        slot.dht_handle = null;
        slot.dht_handle_v2 = null;
        slot.dht_seed = false;
        slot.dht_port = null;
        slot.dht_eligible = self.dht_eligible(slot);
        if (slot.mode == .download and !slot.v2)
            slot.options.shared_dht = slot.dht_eligible and self.dht_listening();
    }

    fn dht_eligible(self: *Engine, slot: *const Slot) bool {
        if (!self.network.dht.enabled or !self.dht_open()) return false;
        if (slot.resume_controls.disable_dht) return false;
        if (slot.mode == .seed) return slot.seed_dht_bootstrap == null;
        return slot.options.dht_bootstrap == null;
    }

    fn dht_listening(self: *Engine) bool {
        const status = self.dht.snapshot(self.runtime.io()) catch return false;
        return status.listening();
    }

    fn refresh_dht(self: *Engine, slot: *Slot) void {
        const value = self.read_snapshot(slot.handle) catch return;
        self.sync_dht(slot, value);
    }

    fn sync_dht(self: *Engine, slot: *Slot, value: Snapshot) void {
        const active = slot.state == .running or
            (slot.state == .failed and slot.awaiting_peers.load(.acquire));
        const wanted = self.dht_eligible(slot) and active and
            slot.announces.dht and !dht_private(slot) and self.dht_listening();
        if (!wanted) return self.detach_dht(slot);
        const port = self.dht_announce_port(slot, value);
        const seeding = slot.mode == .seed or value.progress.phase == .seeding;
        const target: DhtTarget = .{ .port = port, .seeding = seeding };
        if (slot.dht_handle) |handle| {
            const previous_port = slot.dht_port;
            const previous_seed = slot.dht_seed;
            self.update_dht(slot, handle, target);
            if (slot.dht_handle_v2) |second| {
                slot.dht_port = previous_port;
                slot.dht_seed = previous_seed;
                self.update_dht(slot, second, target);
            }
            return;
        }
        if (slot.mode == .seed and port == null) return;
        const hashes = dht_hashes(slot);
        const primary = hashes.primary orelse return;
        slot.dht_handle = self.register_dht(slot, primary, target) orelse return;
        if (hashes.secondary) |second| slot.dht_handle_v2 = self.register_dht(slot, second, target);
        slot.dht_port = port;
        slot.dht_seed = seeding;
    }

    fn register_dht(
        self: *Engine,
        slot: *Slot,
        info_hash: [20]u8,
        target: DhtTarget,
    ) ?dht_node.Handle {
        return self.dht.add_torrent(self.runtime.io(), .{
            .info_hash = info_hash,
            .port = target.port orelse 0,
            .implied_port = self.dht_implied_port(target.port),
            .seed = target.seeding,
            .announce = target.port != null,
            .sink = .{ .context = slot, .deliver = dht_deliver },
        }) catch null;
    }

    fn dht_announce_port(self: *Engine, slot: *const Slot, value: Snapshot) ?u16 {
        if (value.network.listening) if (value.network.bound_address) |address|
            return address.getPort();
        if (slot.shared_incoming == null) return null;
        const address = self.incoming_tcp.snapshot(self.runtime.io()).address orelse return null;
        return address.getPort();
    }

    fn dht_implied_port(self: *Engine, port: ?u16) bool {
        const value = port orelse return true;
        const status = self.dht.snapshot(self.runtime.io()) catch return false;
        const bound = status.ip4.bound_address orelse status.ip6.bound_address orelse return false;
        return bound.getPort() == value;
    }

    const DhtTarget = struct { port: ?u16, seeding: bool };

    fn update_dht(self: *Engine, slot: *Slot, handle: dht_node.Handle, target: DhtTarget) void {
        const port = target.port;
        const same_port = if (slot.dht_port) |old| port != null and port.? == old else port == null;
        if (same_port and slot.dht_seed == target.seeding) return;
        const io = self.runtime.io();
        self.dht.update_torrent(io, handle, .{
            .port = port,
            .implied_port = self.dht_implied_port(port),
            .seed = target.seeding,
            .announce = port != null,
        }) catch return;
        slot.dht_port = port;
        slot.dht_seed = target.seeding;
        self.dht.announce_torrent(io, handle) catch {};
    }

    fn detach_dht(self: *Engine, slot: *Slot) void {
        if (slot.dht_handle_v2) |second|
            self.dht.remove_torrent(self.runtime.io(), second) catch {};
        slot.dht_handle_v2 = null;
        const handle = slot.dht_handle orelse return;
        self.dht.remove_torrent(self.runtime.io(), handle) catch {};
        slot.dht_handle = null;
        slot.dht_port = null;
        slot.dht_seed = false;
    }

    fn reannounce_dht(self: *Engine, slot: *const Slot) bool {
        const handle = slot.dht_handle orelse return false;
        self.dht.announce_torrent(self.runtime.io(), handle) catch return false;
        if (slot.dht_handle_v2) |second|
            self.dht.announce_torrent(self.runtime.io(), second) catch {};
        return true;
    }

    fn dht_state_bytes(self: *Engine) []const u8 {
        const io = self.runtime.io();
        const stored = self.dht_state[0..self.dht_state_len];
        const status = self.dht.snapshot(io) catch return stored;
        if (!status.listening()) return stored;
        const saved = self.dht.save_state(io, &self.dht_state_scratch) catch return stored;
        if (saved.len <= "de".len) return stored;
        const known = dht_node.state_has_nodes(saved) catch return stored;
        if (!known and stored.len > saved.len) return stored;
        @memcpy(self.dht_state[0..saved.len], saved);
        self.dht_state_len = saved.len;
        return self.dht_state[0..saved.len];
    }

    fn publish_dht_external(self: *Engine) void {
        const io = self.runtime.io();
        const status = self.dht.snapshot(io) catch return;
        if (!status.listening()) return;
        const families = [_]udp_tracker.Family{ .ipv4, .ipv6 };
        for (families, &self.dht_external) |family, *published| {
            const port = dht_listener_port(status, family);
            const leader = self.external_address.address(io, family, port) catch null;
            const address = leader orelse continue;
            if (published.*) |previous| if (previous.eql(&address)) continue;
            published.* = address;
            self.dht.set_external_address(io, address) catch {};
        }
    }

    pub fn dht_operation_poll(self: *Engine, id: u32) !?dht_operations.Outcome {
        if (!self.initialized) return error.EngineClosed;
        const outcome = try self.dht_job.poll(self.runtime.io(), id) orelse return null;
        if (self.dht_job.claim_report()) self.post_dht_outcome(outcome);
        return outcome;
    }

    fn post_dht_outcome(self: *Engine, outcome: dht_operations.Outcome) void {
        const sink: alerts.Sink = .{ .queue = &self.alert_queue };
        const io = self.runtime.io();
        switch (outcome) {
            .get_item => |item| {
                const kind: alerts.Kind = if (item.seq == null)
                    .dht_immutable_item
                else
                    .dht_mutable_item;
                sink.post(io, kind, .{ .dht_item = .{
                    .seq = item.seq orelse 0,
                    .value_bytes = @intCast(item.value.len),
                } });
            },
            .put_item => |put| sink.post(io, .dht_put, .{ .dht_item = .{
                .acknowledged = put.acknowledged,
            } }),
            .publish_mutable_torrent => |published| sink.post(io, .dht_put, .{ .dht_item = .{
                .seq = published.seq,
                .acknowledged = published.put.acknowledged,
            } }),
            else => {},
        }
    }

    pub fn dht_operation_release(self: *Engine, id: u32) !void {
        if (!self.initialized) return error.EngineClosed;
        return self.dht_job.release(self.runtime.io(), id);
    }

    fn validate_dht_request(self: *const Engine, request: dht_operations.Request) !void {
        const borrowed: []const u8 = switch (request.operation) {
            .get_item => |query| query.salt,
            .put_item => |put| put.value,
            .publish_mutable_torrent => |publish| publish.salt,
            .scrape, .sample_infohashes, .resolve_mutable_torrent => &.{},
        };
        if (self.owns(borrowed)) return error.OverlappingBuffers;
        if (request.operation == .put_item) if (request.operation.put_item.signing) |signing|
            if (self.owns(signing.salt)) return error.OverlappingBuffers;
    }

    pub fn external_address_snapshot(
        self: *Engine,
        family: @import("../tracker/udp.zig").Family,
    ) !?external_address_module.Leader {
        if (!self.initialized) return error.EngineClosed;
        return self.external_address.leader(self.runtime.io(), family);
    }

    pub fn start(self: *Engine, options: Start) !u32 {
        return self.added(self.start_download(self.session_start(options)));
    }

    fn session_tuning(self: *Engine, requested: SwarmTuning) SwarmTuning {
        var result = self.network.swarm.tuning(requested);
        const Swarm = network_settings.swarm_settings.Swarm;
        result.settings_live = self.swarm_live.subscribe(Swarm.live_fields(requested));
        const requests_default = (SwarmTuning{}).upload_requests_max;
        if (requested.upload_requests_max == requests_default)
            result.upload_requests_max = self.network.peer.upload_requests_max();
        result.share_mode = self.session_share_mode(requested.share_mode);
        result.socket = self.network.sockets.options();
        return result;
    }

    fn session_start(self: *Engine, options: Start) Start {
        const swarm = &self.network.swarm;
        var effective = options;
        effective.swarm = self.session_tuning(options.swarm);
        const budget_default_ms = (Start{ .magnet = "", .output_path = "" }).peer_timeout_ms;
        effective.peer_timeout_ms = swarm.peer_timeout_ms(
            options.peer_timeout_ms,
            budget_default_ms,
        );
        const peer_list_max = self.network.connections.peer_list_max();
        effective.swarm.peer_list_max = @min(effective.swarm.peer_list_max, peer_list_max);
        const pex_source_max = self.network.connections.pex_source_max();
        effective.swarm.pex_source_max = @min(effective.swarm.pex_source_max, pex_source_max);
        if (options.peer_timeout_ms == budget_default_ms) self.session_timeouts(&effective.swarm);
        effective.keep_discovering = options.keep_discovering or
            self.rtc_discovers(options.transport, options.transport_fallback);
        return effective;
    }

    fn rtc_discovers(self: *const Engine, transport: tcp.Transport, fallback: bool) bool {
        if (!self.rtc.enabled() or self.network_proxy_configured()) return false;
        return transport == .tcp or fallback;
    }

    fn session_timeouts(self: *Engine, tuning: *SwarmTuning) void {
        const connections = &self.network.connections;
        const defaults: SwarmTuning = .{};
        if (!std.meta.eql(tuning.timeouts, defaults.timeouts)) return;
        tuning.timeouts = connections.timeouts();
        if (tuning.settings_live) |*subscription| {
            subscription.fields.timeouts = true;
        } else tuning.settings_live = self.swarm_live.subscribe(.{ .timeouts = true });
    }

    fn session_share_mode(
        self: *const Engine,
        requested: ?swarm_module.ShareMode,
    ) ?swarm_module.ShareMode {
        const mode = requested orelse return null;
        if (mode.ratio_target != (swarm_module.ShareMode{}).ratio_target) return mode;
        return .{ .ratio_target = self.network.swarm.share_mode_target };
    }

    fn apply_v2_swarm_settings(self: *Engine, options: *v2_download.Options) void {
        const swarm = &self.network.swarm;
        options.settings_live = self.swarm_live.subscribe(.{
            .choking = std.meta.eql(options.choking, choker.Config{}),
            .request_queue_time = true,
            .max_out_request_queue = false,
            .send_redundant_have = true,
        });
        if (swarm.custom_choking()) options.choking = swarm.choking();
        options.send_redundant_have = swarm.send_redundant_have;
        options.request_queue_time_ms = swarm.request_queue_time_s * std.time.ms_per_s;
        options.peers_max = swarm.peers_cap(options.peers_max);
    }

    pub fn start_v2(self: *Engine, options: StartV2) !u32 {
        var effective = options;
        effective.keep_discovering = options.keep_discovering or
            self.rtc_discovers(options.transport, options.transport_fallback);
        return self.added(self.start_direct(effective));
    }

    pub fn start_seed(self: *Engine, options: StartSeed) !u32 {
        return self.added(self.start_seeding(options));
    }

    fn added(self: *Engine, result: anyerror!u32) anyerror!u32 {
        const handle = result catch |err| {
            if (self.initialized and resume_rejection(err)) self.alert_queue.post(
                self.runtime.io(),
                .{ .kind = .fastresume_rejected, .error_name = @errorName(err) },
            );
            if (self.initialized) self.alert_queue.post_requested(self.runtime.io(), .{
                .kind = .add_torrent,
                .error_name = @errorName(err),
            });
            return err;
        };
        const slot = try self.find(handle);
        if (slot.mode == .download) try self.torrent_order.append(handle);
        const io = self.runtime.io();
        self.alert_queue.post_requested(io, .{ .kind = .add_torrent, .handle = handle });
        return handle;
    }

    fn start_download(self: *Engine, options: Start) !u32 {
        if (!self.initialized) return error.EngineClosed;
        try validate(options);
        try validate_tracker(options.tracker);
        try self.validate_webseed_input(options.webseeds);
        if (options.webseeds.len != 0 and options.torrent == null)
            return error.InvalidMetadata;
        if (options.torrent) |source| {
            if (self.owns(source)) return error.OverlappingBuffers;
        }
        const slot = try self.available_slot();
        slot.obfuscated.len = 0;
        slot.announce = .{};
        try slot.copy_file_paths(options.file_paths);
        @memcpy(slot.uri[0..options.magnet.len], options.magnet);
        const magnet = try slot.select_only(try magnet_module.parse(
            slot.uri[0..options.magnet.len],
            .{ .parameters = &slot.cold.parameters, .decoded = &slot.decoded },
        ));
        try validate_magnet_peers(magnet, options.transport);
        if (options.torrent) |source| {
            if (try imported_v2(slot, source)) return self.start_v2_magnet(slot, magnet, options);
        }
        if (magnet.info_hash_v2 != null) return self.start_v2_magnet(slot, magnet, options);
        slot.cached_magnet = magnet;
        slot.export_catalog = try tracker_tiers.Catalog.from_magnet_tiered(magnet);
        @memcpy(slot.path[0..options.output_path.len], options.output_path);
        self.set_trust(slot, options.tls_root_der);
        slot.uri_length = options.magnet.len;
        slot.path_length = options.output_path.len;
        try slot.copy_start_selection(options);
        self.open_resumed_selection(slot, options.resume_data);
        slot.adopt_select_only();
        const dynamic = options.dynamic_selection or slot.start_selection != null;
        slot.reset_download(.{
            .dynamic_selection = dynamic,
            .defer_storage = options.defer_storage,
            .keep_discovering = options.keep_discovering,
            .v2 = false,
            .sequential = options.sequential_download,
        });
        slot.v2_magnet = null;
        slot.options = v1_download_options(slot, options, dynamic);
        self.attach_slot_memory(slot);
        try self.prepare_v1_policy(slot, options);
        try slot.configure_tracker(options.tracker, &self.external_address);
        if (options.torrent) |source|
            try slot.import_v1(self.runtime.io(), self.imported(source, magnet));
        return self.launch_restored(slot, .{
            .resume_data = options.resume_data,
            .webseeds = options.webseeds,
            .info_hash_v1 = magnet.info_hash_v1,
            .torrent_source = options.torrent,
            .metadata_known = options.torrent != null,
        });
    }

    fn imported(self: *Engine, source: []const u8, magnet: magnet_module.Magnet) Imported {
        return .{ .source = source, .magnet = magnet, .scratch = &self.admission[0] };
    }

    fn attach_slot_memory(self: *Engine, slot: *Slot) void {
        const memory = &slot.memory;
        slot.options.metadata_memory = limited_metadata(
            memory.metadata,
            self.network.max_metadata_size,
        );
        slot.options.parse_files = memory.files;
        slot.options.parse_paths = memory.paths;
        slot.options.mirror_board = &slot.mirror_board;
        slot.options.hybrid_memory = .{
            .source = memory.torrent_bytes,
            .files = memory.v2_files,
            .path_components = memory.hybrid_paths,
        };
        slot.options.selection_scratch = memory.start_words;
        slot.options.seed_peer_arena = slot.seed_arena();
        slot.options.seed_peers_max = if (slot.seed_arena()) |arena| arena.peers_count else 0;
        const initial = slot.start_selection orelse return;
        switch (initial) {
            .priorities => |values| slot.options.selected_priorities = values,
            .words => |words| slot.options.selected_set = words,
            .mask => {},
        }
    }

    fn validate_swarm(self: *const Engine, tuning: SwarmTuning) !void {
        try tuning.validate();
        if (tuning.peers_max > self.download_peers_max) return error.InvalidPeerLimit;
    }

    fn prepare_v1_policy(self: *Engine, slot: *Slot, options: Start) !void {
        try self.validate_swarm(options.swarm);
        slot.options.peer_filter = try self.peer_filter_for(
            options.transport,
            options.transport_fallback,
        );
        slot.seed_mode = false;
    }

    const Restore = struct {
        resume_data: []const u8,
        webseeds: []const WebseedSource,
        torrent_source: ?[]const u8 = null,
        metadata_known: bool = false,
        info_hash_v1: ?[20]u8 = null,
        info_hash_v2: ?[32]u8 = null,
    };

    fn launch_restored(self: *Engine, slot: *Slot, restore: Restore) !u32 {
        const restored = try self.load_resume(slot, restore.resume_data);
        if (restored) |data| {
            try resume_session.verify_identity(data, restore.info_hash_v1, restore.info_hash_v2);
            try self.restore_before_launch(slot, data);
        }
        if (restore.webseeds.len != 0)
            try self.slot_webseeds(slot).prepare(self.runtime.io(), restore.webseeds);
        errdefer slot.close_webseeds();
        if (slot.webseeds_ready) try self.address_web_seeds(slot);
        slot.web_seeds_deferred = !restore.metadata_known;
        var webseed_failure: ?anyerror = null;
        if (restore.metadata_known) {
            try self.automatic_web_seeds(slot, restore.torrent_source, &webseed_failure);
            if (restored) |data| try self.restore_web_seeds(slot, data, &webseed_failure);
        }
        slot.attach_webseeds();
        const handle = try self.launch_new(slot);
        if (webseed_failure) |err|
            slot.alert_sink.post_error(self.runtime.io(), .url_seed, err, .none);
        if (restored) |data| self.restore_after_launch(slot, data);
        return handle;
    }

    fn v2_magnet_options(
        self: *Engine,
        slot: *Slot,
        options: Start,
        filter: ?*ip_filter_module.Controller,
    ) v2_download.Options {
        var result: v2_download.Options = .{
            .pex_nodes = null,
            .policy = if (options.dynamic_selection) &slot.file_policy else null,
            .global_progress = if (options.dynamic_selection) &slot.global_progress else null,
            .transport = options.transport,
            .transport_fallback = options.transport_fallback,
            .address = .{ .ip4 = .loopback(0) },
            .output_path = slot.path[0..slot.path_length],
            .file_paths = slot.file_mapping(),
            .timeout_ms = options.timeout_ms,
            .peer_timeout_ms = options.peer_timeout_ms,
            .resume_existing = options.resume_existing,
            .progress = &slot.progress,
            .network = &slot.seed_monitor,
            .live = &slot.live,
            .peer_filter = filter,
            .peers_max = self.v2_peers_max,
        };
        self.apply_v2_swarm_settings(&result);
        return result;
    }

    fn start_v2_magnet(self: *Engine, slot: *Slot, magnet: Magnet, options: Start) !u32 {
        try self.validate_swarm(options.swarm);
        const filter = try self.peer_filter_for(options.transport, options.transport_fallback);
        const source = if (options.torrent == null)
            try v2_sources(magnet, options, &self.admission[0])
        else
            V2Magnet{
                .info_hash = undefined,
                .source_timeout_ms = options.source_timeout_ms,
                .dht_bootstrap = options.dht_bootstrap,
            };
        self.set_trust(slot, options.tls_root_der);
        @memcpy(slot.path[0..options.output_path.len], options.output_path);
        slot.path_length = options.output_path.len;
        slot.uri_length = options.magnet.len;
        try slot.copy_start_selection(options);
        self.open_resumed_selection(slot, options.resume_data);
        const v1_indices = slot.start_selection == null and slot.select_only_v1_indices == true;
        slot.adopt_select_only();
        const initial = slot.start_selection;
        var effective = options;
        effective.dynamic_selection = options.dynamic_selection or initial != null;
        slot.reset_download(.{
            .dynamic_selection = effective.dynamic_selection,
            .defer_storage = options.defer_storage,
            .keep_discovering = options.keep_discovering,
            .v2 = true,
            .sequential = options.sequential_download,
        });
        if (initial) |value| slot.file_policy.defer_initial(.{
            .initial = value,
            .v1_indices = v1_indices,
        });
        slot.v2_magnet = source;
        slot.cached_magnet = magnet;
        slot.export_catalog = try tracker_tiers.Catalog.from_magnet_tiered(magnet);
        slot.options = .{
            .transport = options.transport,
            .transport_fallback = options.transport_fallback,
            .output_path = slot.path[0..slot.path_length],
            .file_paths = slot.file_mapping(),
            .seed_after_download = options.seed_after_download,
            .dht_bootstrap = options.dht_bootstrap,
            .source_timeout_ms = options.source_timeout_ms,
        };
        slot.options.swarm_tuning = options.swarm;
        slot.start_selection = null;
        self.attach_slot_memory(slot);
        try slot.configure_tracker(options.tracker, &self.external_address);
        slot.v2_options = self.v2_magnet_options(slot, effective, filter);
        apply_v2_tuning(&slot.v2_options, options.swarm, self.download_peers_max);
        slot.options.peer_filter = filter;
        slot.seed_mode = false;
        if (options.torrent) |bytes|
            try slot.import_v2(self.runtime.io(), self.imported(bytes, magnet));
        return self.launch_restored(slot, .{
            .resume_data = options.resume_data,
            .webseeds = options.webseeds,
            .info_hash_v1 = magnet.info_hash_v1,
            .torrent_source = options.torrent,
            .metadata_known = options.torrent != null,
            .info_hash_v2 = if (options.torrent != null)
                slot.v2_torrent.info_hash
            else
                magnet.info_hash_v2,
        });
    }

    fn start_direct(self: *Engine, options: StartV2) !u32 {
        if (!self.initialized) return error.EngineClosed;
        try validate_direct_v2(options);
        try validate_tracker(options.tracker);
        try self.validate_webseed_input(options.webseeds);
        const slot = try self.available_slot();
        try slot.copy_file_paths(options.file_paths);
        slot.announce = .{};
        try slot.obfuscated.load(options.torrent, slot.memory.nodes());
        const torrent = try v2_metainfo.parse(
            try slot.torrent_input(options.torrent),
            slot.memory.v2_buffers(),
        );
        const plan = try self.direct_plan(slot, torrent, options);
        const dynamic = options.dynamic_selection or slot.start_selection != null;
        if (torrent.private_torrent and options.dht_bootstrap != null)
            return error.PrivateTorrentDhtForbidden;
        try v2_storage.validate_native(torrent);
        try validate_v2_file_paths(slot, torrent);
        slot.export_catalog = try tracker_tiers.Catalog.init_v2(torrent, slot.memory.nodes());
        @memcpy(slot.path[0..options.output_path.len], options.output_path);
        slot.path_length = options.output_path.len;
        self.set_trust(slot, options.tls_root_der);
        const initial = slot.start_selection;
        slot.reset_download(.{
            .dynamic_selection = dynamic,
            .defer_storage = options.defer_storage,
            .keep_discovering = options.keep_discovering,
            .v2 = true,
            .sequential = options.sequential_download,
        });
        slot.start_selection = initial;
        slot.v2_magnet = null;
        slot.cached_magnet = null;
        slot.options = .{
            .transport = options.transport,
            .transport_fallback = options.transport_fallback,
            .output_path = slot.path[0..slot.path_length],
            .file_paths = slot.file_mapping(),
            .seed_after_download = options.seed_after_download,
            .dht_bootstrap = options.dht_bootstrap,
        };
        slot.options.swarm_tuning = self.session_tuning(options.swarm);
        if (options.share_mode) |mode|
            slot.options.swarm_tuning.share_mode = self.session_share_mode(mode);
        try slot.configure_tracker(options.tracker, &self.external_address);
        slot.v2_torrent = torrent;
        try self.publish_direct(slot, plan, dynamic);
        var effective = options;
        effective.dynamic_selection = dynamic;
        if (initial != null) effective.selected_files = null;
        slot.v2_options = try self.direct_v2_options(slot, effective);
        self.apply_v2_swarm_settings(&slot.v2_options);
        apply_v2_tuning(&slot.v2_options, slot.options.swarm_tuning, self.download_peers_max);
        slot.options.peer_filter = slot.v2_options.peer_filter;
        slot.seed_mode = false;
        return self.launch_restored(slot, .{
            .resume_data = options.resume_data,
            .webseeds = options.webseeds,
            .torrent_source = options.torrent,
            .metadata_known = true,
            .info_hash_v1 = if (torrent.hybrid) |value| value.info_hash else null,
            .info_hash_v2 = torrent.info_hash,
        });
    }

    fn direct_plan(
        self: *Engine,
        slot: *Slot,
        torrent: v2_metainfo.Torrent,
        options: StartV2,
    ) !v2_selection.Plan {
        try slot.copy_direct_selection(torrent, options);
        self.open_resumed_selection(slot, options.resume_data);
        if (slot.start_selection == null) try self.resume_selection(slot, torrent, options);
        if (slot.start_selection != null) return v2_selection.Plan.init_native(torrent, .{});
        return v2_selection.Plan.init_native(torrent, .{
            .bits = options.selected_files orelse 0,
            .explicit = options.selected_files != null,
        });
    }

    fn publish_direct(self: *Engine, slot: *Slot, plan: v2_selection.Plan, dynamic: bool) !void {
        const torrent = slot.v2_torrent;
        var published = plan.files;
        if (dynamic) {
            const io = self.runtime.io();
            const initial = slot.start_selection orelse
                file_policy_module.Initial{ .mask = plan.files };
            try slot.file_policy.configure_initial(io, torrent.files.len, initial);
            try slot.file_policy.enable_streams(io, torrent.piece_count);
            published = slot.file_policy.snapshot(io).selected_files;
        }
        slot.live.publish_metadata_v2_selected(torrent, published);
    }

    fn resume_selection(
        self: *Engine,
        slot: *Slot,
        torrent: v2_metainfo.Torrent,
        options: StartV2,
    ) !void {
        if (options.resume_data.len == 0 or options.selected_files != null) return;
        if (self.owns(options.resume_data)) return error.OverlappingBuffers;
        const data = try self.resume_workspace.decode_bytes(options.resume_data);
        const priorities = data.file_priority;
        if (priorities.len != torrent.files.len) return;
        if (std.mem.indexOfScalar(u8, priorities, 0) == null) return;
        try slot.copy_selection(priorities, null);
    }

    fn open_resumed_selection(self: *Engine, slot: *Slot, bytes: []const u8) void {
        const requested = slot.start_selection orelse return;
        if (bytes.len == 0 or bytes.len > slot.memory.resume_bytes.len or self.owns(bytes)) return;
        const data = self.resume_workspace.decode_bytes(bytes) catch return;
        const stored = data.file_priority;
        const memory = slot.memory;
        if (stored.len == 0 or stored.len > memory.resume_priorities.len or
            stored.len > memory.start_priorities.len) return;
        switch (requested) {
            .mask => {},
            .words => |words| if (words.len < file_policy_module.word_count(stored.len)) return,
            .priorities => |priorities| if (priorities.len != stored.len) return,
        }
        for (memory.resume_priorities[0..stored.len], 0..) |*priority, index|
            priority.* = file_policy_module.initial_priority(requested, index);
        @memcpy(memory.start_priorities[0..stored.len], stored);
        slot.start_selection = .{ .priorities = memory.start_priorities[0..stored.len] };
        slot.resume_priorities_len = @intCast(stored.len);
        slot.resume_priorities_pending = true;
    }

    fn direct_v2_options(self: *Engine, slot: *Slot, options: StartV2) !v2_download.Options {
        std.debug.assert(!options.dynamic_selection or slot.dynamic_selection);
        return .{
            .pex_nodes = null,
            .policy = if (options.dynamic_selection) &slot.file_policy else null,
            .global_progress = if (options.dynamic_selection) &slot.global_progress else null,
            .transport = options.transport,
            .transport_fallback = options.transport_fallback,
            .address = options.address,
            .output_path = slot.path[0..slot.path_length],
            .file_paths = slot.file_mapping(),
            .timeout_ms = options.timeout_ms,
            .peer_timeout_ms = 3000,
            .peers_max = self.v2_peers_max,
            .resume_existing = options.resume_existing,
            .selected_files = options.selected_files,
            .progress = &slot.progress,
            .network = &slot.seed_monitor,
            .live = &slot.live,
            .peer_filter = try self.peer_filter_for(
                options.transport,
                options.transport_fallback,
            ),
        };
    }

    fn start_seeding(self: *Engine, requested: StartSeed) !u32 {
        if (!self.initialized) return error.EngineClosed;
        const shared = self.incoming_tcp.snapshot(self.runtime.io());
        var options = requested;
        const auto = options.transport_auto and shared.address == null;
        options.transport = try self.seed_transport_for(auto, options.transport);
        var effective = options;
        if (shared.address) |address| {
            if (shared.failure) |failure| return failure;
            if (options.transport != .tcp) return error.InvalidTransportState;
            if (options.address.getPort() != 0 and !options.address.eql(&address))
                return error.InvalidSeedOptions;
            effective.address = address;
        }
        try validate_seed(effective);
        try validate_tracker(options.tracker);
        const slot = try self.available_slot();
        try slot.copy_file_paths(options.file_paths);
        slot.dynamic_selection = false;
        try slot.parse_seed(options.torrent);
        const private_torrent = if (slot.v2)
            slot.v2_torrent.private_torrent
        else
            slot.seed_torrent.private_torrent;
        if (private_torrent and options.dht_bootstrap != null) {
            return error.PrivateTorrentDhtForbidden;
        }
        @memcpy(slot.path[0..options.source_path.len], options.source_path);
        self.set_trust(slot, options.tls_root_der);
        slot.path_length = options.source_path.len;
        slot.mode = .seed;
        slot.v2_magnet = null;
        slot.seed_address = effective.address;
        slot.shared_incoming = if (shared.address != null)
            .{ .owner = &self.incoming_tcp, .handle = self.generation + 1 }
        else
            null;
        slot.seed_timeout_ms = options.peer_timeout_ms;
        slot.seed_transport = options.transport;
        slot.seed_transport_auto = options.transport_auto;
        slot.seed_connections_limit = options.connections_limit;
        slot.seed_announce_trackers = options.announce_trackers;
        slot.seed_tracker_timeout_ms = options.tracker_timeout_ms;
        slot.seed_dht_bootstrap = options.dht_bootstrap;
        slot.seed_dht_timeout_ms = options.dht_timeout_ms;
        if (options.choking) |config| try config.validate();
        slot.seed_mode = options.seed_mode;
        try configure_seed_check(slot, options.check_full);
        slot.seed_choking = options.choking orelse self.session_seed_choking();
        slot.seed_upload_requests_max = self.network.peer.upload_requests_max();
        slot.seed_settings_live = if (options.choking == null)
            self.swarm_live.subscribe(.{ .choking = true })
        else
            null;
        slot.seed_encryption = options.encryption orelse self.network.encryption;
        slot.seed_peer_filter = try self.peer_filter_for(options.transport, false);
        try slot.configure_tracker(options.tracker, &self.external_address);
        const restored = try self.load_resume(slot, options.resume_data);
        if (restored) |data| try self.restore_seed(slot, data);
        slot.progress.reset();
        slot.live.reset();
        const resumed_super = if (restored) |data| data.super_seeding else false;
        slot.live.super_seed_mode = @import("super_seed.zig").Mode.init(
            options.super_seeding or resumed_super,
        );
        if (slot.v2)
            slot.live.publish_metadata_v2(slot.v2_torrent)
        else
            slot.live.publish_metadata(slot.seed_torrent);
        slot.seed_monitor.reset();
        const handle = try self.launch_new(slot);
        if (restored) |data| self.restore_after_launch(slot, data);
        return handle;
    }

    fn restore_seed(self: *Engine, slot: *Slot, data: resume_data.ResumeData) !void {
        try restore_mapped_files(slot, data);
        try restore_controls(slot, data);
        self.stash_priorities(slot, data);
        if (slot.v2) {
            const hybrid: ?[20]u8 = if (slot.v2_torrent.hybrid) |value| value.info_hash else null;
            try resume_session.verify_identity(data, hybrid, slot.v2_torrent.info_hash);
            if (!resume_session.complete(data, slot.v2_torrent.piece_count)) {
                slot.seed_verified = try self.trusted_resume_pieces(slot, data);
            } else if (data.seed_mode) slot.seed_mode = true;
            return;
        }
        try resume_session.verify_identity(data, slot.seed_torrent.info_hash, null);
        try self.restore_trackers(slot, data);
        const piece_count = slot.seed_torrent.piece_count();
        if (!resume_session.complete(data, piece_count)) {
            slot.seed_verified = try self.trusted_resume_pieces(slot, data);
            return;
        }
        if (data.seed_mode) {
            slot.seed_mode = true;
            return;
        }
        const stamps = try resume_session.file_stamps_for(
            self.runtime.io(),
            slot.seed_torrent,
            .{
                .path = slot.path[0..slot.path_length],
                .file_paths = slot.file_mapping(),
                .memory = self.stamp_memory,
            },
            &self.stamp_files,
            .{
                .recorded = data.file_stamps,
                .output = self.resume_workspace.stamps_buffer(),
            },
        );
        if (resume_data.stamps_match(data.file_stamps, stamps)) slot.seed_mode = true;
    }

    fn trusted_resume_pieces(
        self: *Engine,
        slot: *Slot,
        data: resume_data.ResumeData,
    ) !?[]const u8 {
        if (slot.v2 and slot.v2_magnet != null) return null;
        const torrent = if (slot.v2)
            try v2_storage.file_view(slot.v2_torrent, self.stamp_memory.translated)
        else
            slot.v1_torrent() catch return null;
        const piece_count = if (slot.v2) slot.v2_torrent.piece_count else torrent.piece_count();
        const stamps = resume_session.file_stamps_for(
            self.runtime.io(),
            torrent,
            .{
                .path = slot.path[0..slot.path_length],
                .file_paths = slot.file_mapping(),
                .memory = self.stamp_memory,
            },
            &self.stamp_files,
            .{
                .recorded = data.file_stamps,
                .output = self.resume_workspace.stamps_buffer(),
            },
        ) catch return null;
        return resume_session.trusted_pieces(data, piece_count, stamps, &slot.cold.verified_bits);
    }

    fn load_resume(self: *Engine, slot: *Slot, bytes: []const u8) !?resume_data.ResumeData {
        slot.totals = .{ .added_time_s = resume_session.wall_seconds(self.runtime.io()) };
        slot.resume_controls.reset();
        slot.live.limits = .{};
        slot.resume_length = 0;
        if (slot.mode == .seed) slot.forget_priorities();
        slot.resume_trackers = false;
        slot.upload_mode.store(false, .release);
        slot.options.tracker_override = null;
        slot.seed_verified = null;
        slot.options.verified_pieces = null;
        if (slot.v2) slot.v2_options.verified_pieces = null;
        if (bytes.len == 0) return null;
        if (bytes.len > slot.memory.resume_bytes.len) return error.InputTooLarge;
        if (self.owns(bytes)) return error.OverlappingBuffers;
        @memcpy(slot.memory.resume_bytes[0..bytes.len], bytes);
        slot.resume_length = bytes.len;
        const stored = slot.memory.resume_bytes[0..bytes.len];
        const data = try self.resume_workspace.decode_bytes(stored);
        try validate_resume_times(data);
        slot.totals = .{
            .uploaded_bytes = data.total_uploaded,
            .downloaded_bytes = data.total_downloaded,
            .added_time_s = if (data.added_time_s != 0)
                data.added_time_s
            else
                slot.totals.added_time_s,
            .completed_time_s = data.completed_time_s,
            .active_time_s = data.active_time_s,
            .seeding_time_s = data.seeding_time_s,
            .finished_time_s = data.finished_time_s,
            .last_download_s = data.last_download_s,
            .last_upload_s = data.last_upload_s,
        };
        return data;
    }

    fn stash_priorities(self: *Engine, slot: *Slot, data: resume_data.ResumeData) void {
        _ = self;
        const requested = slot.resume_priorities_pending;
        const count = if (requested) slot.resume_priorities_len else data.file_priority.len;
        if (count == 0 or count > slot.memory.resume_priorities.len) return;
        if (!requested) @memcpy(slot.memory.resume_priorities[0..count], data.file_priority);
        slot.resume_priorities_len = @intCast(count);
        slot.resume_priorities_pending = slot.mode == .download and slot.dynamic_selection;
    }

    fn apply_resume_priorities(self: *Engine, slot: *Slot) void {
        if (!slot.resume_priorities_pending) return;
        const priorities = slot.memory.resume_priorities[0..slot.resume_priorities_len];
        _ = slot.file_policy.request_files(self.runtime.io(), .{
            .files = policy_files(slot),
            .priorities = priorities,
        }) catch |err| {
            if (err == error.FilePolicyNotReady or err == error.FilePolicyBusy) return;
            slot.resume_priorities_pending = false;
            slot.alert_sink.post_error(self.runtime.io(), .file_prio, err, .none);
            return;
        };
        slot.resume_priorities_pending = false;
    }

    fn restore_limits(self: *Engine, slot: *Slot, data: resume_data.ResumeData) void {
        if (data.upload_rate_limit == -1 and data.download_rate_limit == -1) return;
        const limit_max = std.math.maxInt(i32);
        if (data.upload_rate_limit > limit_max or data.download_rate_limit > limit_max) return;
        _ = self.set_rate_limits(slot.handle, .{
            .upload_limit_bytes_s = @intCast(data.upload_rate_limit),
            .download_limit_bytes_s = @intCast(data.download_rate_limit),
        }) catch |err| slot.alert_sink.post_error(self.runtime.io(), .torrent_error, err, .none);
    }

    fn restore_controls(slot: *Slot, data: resume_data.ResumeData) !void {
        const controls = &slot.resume_controls;
        try controls.load(data);
        try slot.live.limits.store(.{
            .max_connections = @intCast(controls.max_connections),
            .max_uploads = @intCast(controls.max_uploads),
        });
        if (controls.disable_dht) {
            slot.options.dht_bootstrap = null;
            slot.seed_dht_bootstrap = null;
            if (slot.v2_magnet) |*source| source.dht_bootstrap = null;
        }
        const tuning = &slot.options.swarm_tuning;
        tuning.peers_max = controls.peers_max(tuning.peers_max, swarm_module.peers_capacity);
        tuning.choking = controls.choking(tuning.choking);
        tuning.pex = !controls.disable_pex;
        if (slot.v2) {
            const v2 = &slot.v2_options;
            v2.peers_max = controls.peers_max(v2.peers_max, v2_download.peers_capacity);
            v2.choking = controls.choking(v2.choking);
            v2.pex = tuning.pex;
        }
        slot.seed_connections_limit = controls.connections_limit(
            slot.seed_connections_limit,
            seed.connections_max,
        );
        if (slot.seed_choking) |config| slot.seed_choking = controls.choking(config);
    }

    fn restore_before_launch(self: *Engine, slot: *Slot, data: resume_data.ResumeData) !void {
        try restore_mapped_files(slot, data);
        try restore_controls(slot, data);
        if (data.sequential_download) slot.live.pieces.set_sequential(true);
        if (data.piece_priority.len != 0)
            try slot.live.pieces.set_priorities(self.runtime.io(), data.piece_priority);
        try self.restore_trackers(slot, data);
        self.stash_priorities(slot, data);
        if (data.share_mode and slot.options.swarm_tuning.share_mode == null)
            slot.options.swarm_tuning.share_mode = self.session_share_mode(.{});
        if (data.upload_mode) slot.upload_mode.store(true, .release);
        try slot.live.pieces.restore_unfinished(self.runtime.io(), data.unfinished);
        const written = data.file_stamps.len != 0 and self.output_exists(slot);
        if (!resume_data.any_piece(data) and !written) return;
        slot.options.resume_existing = true;
        if (slot.v2) slot.v2_options.resume_existing = true;
        const trusted = try self.trusted_resume_pieces(slot, data);
        if (slot.v2) {
            slot.v2_options.verified_pieces = trusted;
        } else slot.options.verified_pieces = trusted;
    }

    fn output_exists(self: *Engine, slot: *const Slot) bool {
        const path = slot.path[0..slot.path_length];
        Io.Dir.cwd().access(self.runtime.io(), path, .{}) catch return false;
        return true;
    }

    fn restore_trackers(self: *Engine, slot: *Slot, data: resume_data.ResumeData) !void {
        _ = self;
        if (data.trackers.len == 0) return;
        var restored: tracker_tiers.Catalog = .{};
        for (data.trackers) |tracker|
            if (!try restored.append_new_fitting(tracker.url, tracker.tier)) break;
        slot.export_catalog = restored;
        slot.resume_trackers = true;
        if (slot.mode == .seed) return;
        slot.cold.start_catalog = restored;
        slot.options.tracker_override = &slot.cold.start_catalog;
    }

    fn replay_resume_trackers(self: *Engine, slot: *Slot) !void {
        if (!slot.resume_trackers or slot.mode != .seed) return;
        const entries = slot.export_catalog.entries[0..slot.export_catalog.len];
        var stored: [tracker_status.records_max]TrackerEdit = undefined;
        _ = try slot.tracker_board.replace(self.runtime.io(), entries, &stored);
        _ = slot.mirror_board.replace(self.runtime.io(), entries, &stored) catch {};
    }

    fn restore_after_launch(self: *Engine, slot: *Slot, data: resume_data.ResumeData) void {
        const io = self.runtime.io();
        var addresses: [resume_session.peers_restore_max]Io.net.IpAddress = undefined;
        for (resume_session.peer_addresses(data, &addresses)) |address| {
            slot.peers.remember(io, address);
            slot.inject_peer(io, address) catch continue;
        }
        slot.auto_managed = data.auto_managed;
        self.restore_limits(slot, data);
        if (data.super_seeding and slot.mode == .download)
            _ = slot.live.super_seed_mode.set(io, true) catch |err| {
                slot.alert_sink.post_error(io, .torrent_error, err, .none);
            };
        self.apply_resume_priorities(slot);
        if (!data.paused) return;
        _ = self.pause(slot.handle) catch |err| {
            std.debug.assert(slot.state != .running);
            slot.alert_sink.post_error(io, .torrent_error, err, .none);
        };
    }

    pub fn set_resume_directory(self: *Engine, path: []const u8) !void {
        if (!self.initialized) return error.EngineClosed;
        if (path.len == 0) {
            self.resume_directory_length = 0;
            return;
        }
        try validate_path(path);
        if (self.owns(path)) return error.OverlappingBuffers;
        @memcpy(self.resume_directory[0..path.len], path);
        self.resume_directory_length = path.len;
    }

    pub fn save_resume_data(self: *Engine, handle: u32, output: []u8) ![]const u8 {
        const slot = try self.find(handle);
        if (self.owns(output)) return error.OverlappingBuffers;
        slot.reap(self.runtime.io());
        const io = self.runtime.io();
        const bytes = self.encode_resume(slot, output) catch |err| {
            slot.alert_sink.post_error(io, .save_resume_data_failed, err, .none);
            return err;
        };
        slot.alert_sink.post(io, .save_resume_data, .{
            .resume_data = .{ .length_bytes = bytes.len },
        });
        return bytes;
    }

    fn encode_resume(self: *Engine, slot: *Slot, output: []u8) ![]const u8 {
        const io = self.runtime.io();
        const network = slot.seed_monitor.snapshot();
        const workspace = &self.resume_workspace;
        const previous = self.previous_resume(slot);
        if (slot.queued_at_add) if (previous) |loaded| {
            var unchanged = loaded;
            unchanged.paused = self.saved_paused(slot);
            unchanged.auto_managed = slot.auto_managed;
            return resume_data.encode(self.without_unchecked(slot, unchanged), output);
        };
        const peers = slot.peers.compact(io, &workspace.peers, &workspace.peers6);
        const data = try resume_session.build(io, .{
            .live = &slot.live,
            .catalog = slot.export_catalog,
            .save_path = slot.path[0..slot.path_length],
            .totals = slot.totals,
            .uploaded_bytes = network.uploaded_bytes,
            .downloaded_bytes = network.received_bytes,
            .paused = self.saved_paused(slot),
            .seed_mode = slot.seed_mode,
            .super_seeding = slot.live.super_seed_mode.enabled(false),
            .auto_managed = slot.auto_managed,
            .share_mode = slot.mode == .download and slot.options.swarm_tuning.share_mode != null,
            .file_priorities = self.saved_priorities(slot, previous),
            .selected_files = slot.live.selected_files.load(.acquire),
            .url_seeds = self.saved_url_seeds(slot, previous, .url_list),
            .http_seeds = self.saved_url_seeds(slot, previous, .http_seed),
            .mapped_files = self.saved_mapped_files(slot),
            .peers = peers.peers,
            .peers6 = peers.peers6,
            .limits = self.saved_limits(slot),
            .previous = previous,
            .piece_priorities = self.saved_piece_priorities(slot),
            .sequential_download = slot.live.pieces.sequential_download(),
            .upload_mode = slot.upload_mode.load(.acquire),
            .controls = &slot.resume_controls,
        }, workspace);
        return resume_data.encode(self.without_unchecked(slot, data), output);
    }

    fn saved_paused(self: *const Engine, slot: *const Slot) bool {
        if (slot.state == .paused) return !slot.waiting_active;
        return slot.check_then_pause and self.check_running(slot.handle);
    }

    fn without_unchecked(
        self: *Engine,
        slot: *const Slot,
        data: resume_data.ResumeData,
    ) resume_data.ResumeData {
        if (self.check_queue.find(slot.handle) == null) return data;
        var result = data;
        result.seed_mode = false;
        const untrusted_on_reload = data.file_stamps.len == 0;
        if (untrusted_on_reload) return result;
        const pieces = &self.resume_workspace.pieces;
        const unchecked = pieces[0..if (data.pieces.len > pieces.len) 0 else data.pieces.len];
        @memset(unchecked, 0);
        result.pieces = unchecked;
        return result;
    }

    fn saved_piece_priorities(self: *Engine, slot: *Slot) ?[]const u8 {
        const io = self.runtime.io();
        const values = slot.live.pieces.explicit_priorities(io, &self.piece_scratch) catch
            return null;
        return if (values.len == 0) null else values;
    }

    fn previous_resume(self: *Engine, slot: *Slot) ?resume_data.ResumeData {
        if (slot.resume_length == 0) return null;
        const bytes = slot.memory.resume_bytes[0..slot.resume_length];
        return self.resume_workspace.decode_bytes(bytes) catch null;
    }

    fn saved_priorities(
        self: *Engine,
        slot: *Slot,
        previous: ?resume_data.ResumeData,
    ) ?[]const u8 {
        if (slot.resume_priorities_pending)
            return slot.memory.resume_priorities[0..slot.resume_priorities_len];
        if (slot.mode == .download and slot.dynamic_selection) {
            const io = self.runtime.io();
            const output = slot.memory.resume_priorities;
            const priorities = slot.file_policy.copy_priorities(io, output) catch &.{};
            if (priorities.len != 0) {
                slot.resume_priorities_len = @intCast(priorities.len);
                return priorities;
            }
        }
        const value = previous orelse return null;
        return if (value.file_priority.len != 0) value.file_priority else null;
    }

    fn saved_url_seeds(
        self: *Engine,
        slot: *Slot,
        previous: ?resume_data.ResumeData,
        kind: WebseedKind,
    ) []const []const u8 {
        const output = if (kind == .url_list)
            &self.resume_workspace.urls
        else
            &self.resume_workspace.http_urls;
        const listing = if (kind == .url_list)
            &self.webseed_snapshot
        else
            &self.resume_workspace.http_snapshot;
        var length: usize = 0;
        if (slot.webseeds_ready) {
            slot.cold.webseeds.table.snapshot(self.runtime.io(), listing);
            for (listing.slice()) |*entry| {
                if (entry.kind != kind or length == output.len) continue;
                output[length] = entry.url_bytes();
                length += 1;
            }
        }
        if (length != 0) return output[0..length];
        const value = previous orelse return &.{};
        return if (kind == .url_list) value.url_seeds else value.http_seeds;
    }

    fn saved_mapped_files(self: *Engine, slot: *Slot) []const []const u8 {
        const mapping = slot.file_mapping() orelse return &.{};
        const output = self.resume_workspace.mapped_files_buffer();
        var length: usize = 0;
        for (mapping.indices[0..mapping.mapped_count()]) |index| {
            if (index < output.len) length = @max(length, index + 1);
        }
        for (output[0..length], 0..) |*entry, index| {
            entry.* = (mapping.get(index) catch null) orelse "";
        }
        return output[0..length];
    }

    fn saved_limits(self: *Engine, slot: *Slot) resume_session.Limits {
        const scope = slot.live.rate_scope orelse return .{};
        const limits = self.rates.get_limits(self.runtime.io(), scope.index) catch return .{};
        return .{
            .upload_rate_limit = @max(limits.upload_limit_bytes_s, -1),
            .download_rate_limit = @max(limits.download_limit_bytes_s, -1),
        };
    }

    fn save_all_resume_files(self: *Engine) !void {
        if (self.resume_directory_length == 0) return;
        var failure_first: ?anyerror = null;
        for (self.slots) |*slot| {
            if (slot.state == .empty) continue;
            self.save_resume_file(slot) catch |err| switch (err) {
                error.MetadataNotReady => {},
                else => {
                    slot.alert_sink.post_error(
                        self.runtime.io(),
                        .save_resume_data_failed,
                        err,
                        .none,
                    );
                    if (failure_first == null) failure_first = err;
                },
            };
        }
        if (failure_first) |err| return err;
    }

    fn save_resume_file(self: *Engine, slot: *Slot) !void {
        const bytes = try self.encode_resume(slot, self.resume_output);
        try self.write_resume_file(slot, bytes);
    }

    fn write_resume_file(self: *Engine, slot: *Slot, bytes: []const u8) !void {
        const format = try slot.live.metadata_format();
        var hash: [32]u8 = @splat(0);
        const hash_bytes: []const u8 = switch (format) {
            .v1 => hash: {
                hash[0..20].* = (try slot.live.metadata()).info_hash;
                break :hash hash[0..20];
            },
            .v2 => hash: {
                hash = (try slot.live.metadata_v2()).info_hash;
                break :hash hash[0..32];
            },
        };
        var path: [path_bytes_max + 80]u8 = undefined;
        var staged_path: [path_bytes_max + 84]u8 = undefined;
        const directory = self.resume_directory[0..self.resume_directory_length];
        const name = try std.fmt.bufPrint(&path, "{s}/{x}.resume", .{ directory, hash_bytes });
        const staged = try std.fmt.bufPrint(&staged_path, "{s}.tmp", .{name});
        try replace_file(self.runtime.io(), .{ .path = name, .staged_path = staged }, bytes);
    }

    pub fn force_recheck(self: *Engine, handle: u32, priority: u8) !check_queue.Position {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (slot.mode == .download and slot.dynamic_selection)
            return error.RecheckUnsupported;
        self.pump_checks();
        try self.check_queue.enqueue(handle, priority);
        self.start_checks();
        if (self.check_queue.position(handle)) |position| return position;
        return slot.failure orelse error.CheckNotQueued;
    }

    pub fn check_position(self: *Engine, handle: u32) !?check_queue.Position {
        _ = try self.find(handle);
        self.pump_checks();
        return self.check_queue.position(handle);
    }

    pub fn cancel_check(self: *Engine, handle: u32) !bool {
        const slot = try self.find(handle);
        const checking = self.check_running(handle);
        if (!self.check_queue.cancel(handle)) return false;
        if (checking) self.finish_check(slot);
        mark_unchecked(slot);
        self.queue_dirty = true;
        return true;
    }

    fn mark_unchecked(slot: *Slot) void {
        if (slot.mode != .seed or !slot.check_full or slot.state != .paused) return;
        if (pieces_verified(slot) == piece_total(slot)) return;
        slot.seed_partial.store(true, .release);
    }

    pub fn set_check_paused(self: *Engine, handle: u32, paused: bool) !check_queue.Position {
        _ = try self.find(handle);
        try self.check_queue.set_paused(handle, paused);
        self.pump_checks();
        return self.check_queue.position(handle) orelse error.CheckNotQueued;
    }

    pub fn set_active_checking(self: *Engine, limit: u8) !void {
        if (!self.initialized) return error.EngineClosed;
        try self.check_queue.set_active_checking(limit);
        self.pump_checks();
    }

    fn pump_checks(self: *Engine) void {
        std.debug.assert(self.tables.check_handles.len >= self.check_queue.len);
        for (self.check_queue.checking(self.tables.check_handles)) |handle| {
            if (!self.check_finished(handle)) continue;
            _ = self.check_queue.cancel(handle);
            const slot = self.find(handle) catch continue;
            const cut_by_pause = slot.state == .paused and !slot.seed_partial.load(.acquire);
            self.finish_check(slot);
            if (cut_by_pause) {
                mark_unchecked(slot);
                continue;
            }
            slot.alert_sink.post(self.runtime.io(), .torrent_checked, .none);
        }
        self.start_checks();
    }

    fn start_checks(self: *Engine) void {
        while (self.check_queue.next_ready()) |handle| {
            const started = self.begin_check(handle) catch |err| {
                _ = self.check_queue.cancel(handle);
                const slot = self.find(handle) catch continue;
                self.fail_slot(slot, err);
                continue;
            };
            if (!started) return self.check_queue.requeue(handle);
        }
    }

    fn check_finished(self: *Engine, handle: u32) bool {
        const slot = self.find(handle) catch return true;
        slot.reap(self.runtime.io());
        if (slot.state != .running) return true;
        const phase = slot.progress.phase.load(.acquire);
        if (phase == .verifying) {
            slot.check_seen_verifying = true;
            return false;
        }
        if (slot.live.verified_publications.load(.acquire) != 0) return true;
        return slot.check_seen_verifying or phase != .discovering;
    }

    fn finish_check(self: *Engine, slot: *Slot) void {
        self.queue_dirty = true;
        const then_pause = slot.check_then_pause;
        slot.check_then_pause = false;
        const kept = if (slot.active) |entry| self.active_pool.keep_as_transfer(entry) else true;
        const transferring = slot.state == .running or
            (slot.state == .failed and slot.awaiting_peers.load(.acquire));
        if (!transferring) {
            if (!kept) self.release_active(slot);
            return;
        }
        if (kept and !then_pause) return;
        self.lifecycle_quiet = then_pause;
        defer self.lifecycle_quiet = false;
        _ = self.pause(slot.handle) catch |err| {
            slot.alert_sink.post_error(self.runtime.io(), .torrent_error, err, .none);
        };
        slot.waiting_active = !then_pause and !slot.auto_managed and slot.state == .paused and
            !slot.seed_partial.load(.acquire);
    }

    fn check_holds(self: *const Engine, slot: *const Slot) bool {
        const entry = self.check_queue.find(slot.handle) orelse return false;
        return entry.state == .checking or (slot.state == .paused and !entry.paused);
    }

    fn begin_check(self: *Engine, handle: u32) !bool {
        const slot = try self.find(handle);
        slot.check_then_pause = slot.state == .paused and !slot.waiting_active;
        if (slot.state != .running and !self.reserve_active(slot)) return false;
        if (slot.mode == .seed) slot.check_full = true;
        self.lifecycle_quiet = slot.check_then_pause;
        defer self.lifecycle_quiet = false;
        if (slot.state == .running) _ = try self.pause(handle);
        if (slot.state == .complete or slot.state == .failed) slot.state = .paused;
        forget_verified(slot);
        slot.done_after_flush.store(false, .release);
        if (slot.mode == .download) {
            slot.options.resume_existing = true;
            if (slot.v2) slot.v2_options.resume_existing = true;
        }
        _ = try self.resume_transfer(handle);
        return true;
    }

    fn owns(self: *const Engine, bytes: []const u8) bool {
        if (overlaps(std.mem.asBytes(self), bytes)) return true;
        if (overlaps(std.mem.sliceAsBytes(self.slots_reserved), bytes)) return true;
        if (memory_overlaps(self.stamp_memory, bytes)) return true;
        if (overlaps(self.resume_output, bytes)) return true;
        if (overlaps(self.trust.memory, bytes)) return true;
        for (self.slots) |*slot| {
            if (memory_overlaps(slot.storage_memory, bytes)) return true;
            if (slot_memory_overlaps(&slot.memory, bytes)) return true;
        }
        return false;
    }

    fn validate_webseed_input(self: *const Engine, input: []const WebseedSource) !void {
        if (self.owns(std.mem.sliceAsBytes(input))) return error.OverlappingBuffers;
        for (input) |source| {
            if (source.url.len > @import("../webseed/catalog.zig").url_bytes_max)
                return error.WebseedUrlTooLarge;
            if (self.owns(source.url)) return error.OverlappingBuffers;
        }
    }

    fn available_slot(self: *Engine) !*Slot {
        if (self.generation == std.math.maxInt(u32) - 1) return error.GenerationExhausted;
        const limit = @min(self.slots.len, self.transfers_limit);
        for (self.slots[0..limit]) |*slot| if (slot.state == .empty) {
            slot.transport_request = null;
            slot.seed_transport_auto = false;
            slot.trim_scratch();
            slot.scratch_trimmed = false;
            return slot;
        };
        if (self.slots.len >= self.transfers_limit) return error.TransferCapacityExceeded;
        return self.commit_slot();
    }

    pub fn set_ssl_certificate(
        self: *Engine,
        handle: u32,
        certificate_pem: []const u8,
        private_key_pem: []const u8,
    ) !void {
        if (!self.initialized) return error.EngineClosed;
        if (self.owns(certificate_pem) or self.owns(private_key_pem))
            return error.OverlappingBuffers;
        const slot = try self.find(handle);
        const identity = try ssl_identity(slot);
        const root_pem = try ssl_cert.scan(identity.info) orelse
            return error.SslTorrentRequired;
        const io = self.runtime.io();
        try self.start_ssl_listener();
        self.sync_ssl_policy();
        try self.ssl.set_certificate(io, .{
            .info_hash = identity.info_hash,
            .alias = identity.alias,
            .torrent_ssl_cert_pem = root_pem,
            .name = identity.name,
            .cert_pem = certificate_pem,
            .key_pem = private_key_pem,
        });
        try self.ssl.require(io, identity.info_hash, identity.alias);
        if (slot.ssl_route == null) slot.ssl_route = self.ssl.peer_route(identity.info_hash);
        slot.announce.ssl_port = self.network.ssl_listen_port;
        slot.options.announce.ssl_port = self.network.ssl_listen_port;
    }

    fn bind_ssl(self: *Engine, slot: *Slot) !void {
        slot.ssl_route = null;
        slot.options.ssl_service = &self.ssl;
        const identity = ssl_identity(slot) catch return;
        _ = try ssl_cert.scan(identity.info) orelse return;
        try self.ssl.require(self.runtime.io(), identity.info_hash, identity.alias);
        if (!self.ssl.has_certificate(self.runtime.io(), identity.info_hash))
            slot.alert_sink.post(self.runtime.io(), .torrent_need_cert, .none);
        const route = self.ssl.peer_route(identity.info_hash);
        slot.ssl_route = route;
        slot.seed_transport = .tcp;
        slot.options.ssl_route = route;
        slot.options.transport = .tcp;
        slot.options.transport_fallback = false;
        slot.options.holepunch = null;
        slot.options.utp_relay = null;
        if (slot.incoming.config != null) try slot.incoming.require_ssl(route);
        if (!slot.v2) return;
        slot.v2_options.utp_relay = null;
        slot.v2_options.ssl_route = route;
        slot.v2_options.transport = .tcp;
        slot.v2_options.transport_fallback = false;
        slot.v2_options.holepunch = null;
    }

    fn sync_ssl_policy(self: *Engine) void {
        self.ssl.set_outgoing_policy(self.runtime.io(), .{
            .proxy = self.network.proxy_config(),
            .peer_filter = &self.ip_filter,
        });
    }

    fn start_ssl_listener(self: *Engine) !void {
        const io = self.runtime.io();
        if (self.ssl.snapshot(io).address != null) return;
        if (!self.network.exposure().incoming_peers) return error.ProxyExposureDenied;
        const listener = self.incoming_tcp.snapshot(io).address orelse
            return error.TcpListenerRequired;
        var listen_address = listener;
        listen_address.setPort(self.network.ssl_listen_port);
        const local = self.incoming_tcp.local_address(io) orelse return error.TcpListenerRequired;
        _ = try self.ssl.start(io, .{
            .listen_address = listen_address,
            .incoming_target = relay_origins.listener_target(local),
            .publisher = .{ .table = &self.origins, .peer_filter = &self.ip_filter },
        });
    }

    pub fn i2p_start(self: *Engine, nickname: []const u8) !i2p_peers.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        const bridge = self.network.i2p.bridge orelse return error.I2pSessionRequired;
        const io = self.runtime.io();
        const local = self.incoming_tcp.local_address(io) orelse return error.TcpListenerRequired;
        return self.i2p.start(io, .{
            .sam_address = bridge,
            .nickname = nickname,
            .tunnels = self.network.i2p.tunnel,
            .incoming_target = relay_origins.listener_target(local),
            .origins = &self.origins,
        });
    }

    pub fn i2p_snapshot(self: *Engine) !i2p_peers.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.i2p.snapshot(self.runtime.io());
    }

    pub fn i2p_stop(self: *Engine) !void {
        if (!self.initialized) return error.EngineClosed;
        self.i2p.stop(self.runtime.io());
    }

    pub fn connect_i2p_peer(self: *Engine, handle: u32, peer: []const u8) !Snapshot {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (slot.state != .running) return error.TransferNotRunning;
        if (!self.i2p_peer_allowed(slot)) return error.I2pMixedPeerDenied;
        const timeout: Io.Timeout = .{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(slot.options.peer_timeout_ms),
        } };
        const relay = try self.i2p.outgoing(self.runtime.io(), peer, timeout);
        try slot.inject_peer(self.runtime.io(), relay);
        return self.read_snapshot(handle);
    }

    pub fn torrent_is_i2p(self: *Engine, handle: u32) !bool {
        const slot = try self.find(handle);
        return self.i2p_policy(slot).torrent_is_i2p;
    }

    fn i2p_peer_allowed(self: *const Engine, slot: *const Slot) bool {
        return self.i2p_policy(slot).allows_peer(true);
    }

    fn i2p_policy(
        self: *const Engine,
        slot: *const Slot,
    ) @import("../net/i2p/destination.zig").MixedPolicy {
        var urls: [tracker_tiers.trackers_max][]const u8 = undefined;
        const catalog = slot.export_catalog;
        for (catalog.entries[0..catalog.len], 0..) |entry, index| urls[index] = entry.url;
        return i2p_peers.mixed_policy(.{
            .tracker_urls = urls[0..catalog.len],
            .allow_i2p_mixed = self.network.i2p.allow_mixed,
        });
    }

    pub fn ssl_snapshot(self: *Engine) !ssl_torrents.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.ssl.snapshot(self.runtime.io());
    }

    fn ssl_route(self: *Engine, slot: *Slot, address: Io.net.IpAddress) !Io.net.IpAddress {
        const route = slot.ssl_route orelse return address;
        if (!self.ssl.has_certificate(self.runtime.io(), route.info_hash))
            return error.SslCertificateRequired;
        return address;
    }

    fn apply_network(self: *Engine, slot: *Slot) !void {
        const settings = &self.network;
        slot.network_proxy = settings.proxy_config();
        self.apply_tracker_settings(slot);
        slot.options.swarm_tuning.dialing = .{
            .control = &self.dial_control,
            .peer_list = .{ .ready = &slot.peer_list_ready, .pool = &slot.cold.peer_list },
            .connect_boost = settings.dialing.torrent_connect_boost,
        };
        const utp_listener = slot.shared_incoming != null and self.listener_utp_only;
        if (slot.mode == .seed) try self.resolve_seed_transport(slot);
        if (slot.mode == .seed and self.seed_relayed(slot)) return self.validate_relayed_seed(slot);
        if (slot.mode == .seed) return network_settings.validate_transfer(settings, .{
            .transport_tcp = slot.seed_transport == .tcp and !utp_listener,
            .transport_utp = slot.seed_transport == .utp or utp_listener,
            .dht = slot.seed_dht_bootstrap != null,
            .incoming = true,
        });
        const resolved = try self.resolve_download_transport(slot);
        const transport = resolved.transport;
        const fallback = resolved.fallback;
        const magnet_dht = if (slot.v2_magnet) |source| source.dht_bootstrap != null else false;
        const relay = try self.acquire_utp_relay(slot, transport == .utp or fallback);
        const auto_seed_relayed = try self.relay_seed_after_download(slot);
        try network_settings.validate_transfer(settings, .{
            .transport_tcp = transport == .tcp,
            .transport_utp = (transport == .utp or fallback) and relay == null,
            .dht = slot.options.dht_bootstrap != null or magnet_dht,
            .incoming = slot.options.seed_after_download != null and !auto_seed_relayed,
        });
        slot.options.encryption = settings.encryption;
        slot.options.proxy = slot.network_proxy;
        slot.options.utp_relay = relay;
        slot.options.utp_tuning = &self.utp_tuning;
        self.apply_webseed_timeout(slot);
        slot.announce = .{
            .limits = self.tracker_limits(),
            .proxy = slot.network_proxy,
            .ssl_port = slot.announce.ssl_port,
            .i2p_destination = self.i2p.local_destination_text() orelse &.{},
            .obfuscated_urls = slot.obfuscated.slice(),
            .addresses = slot.announce.addresses,
            .admitted = &slot.tracker_admitted,
        };
        slot.options.announce = slot.announce;
        if (slot.v2) {
            slot.v2_options.encryption = settings.encryption;
            slot.v2_options.proxy = slot.network_proxy;
            slot.v2_options.utp_relay = relay;
            slot.v2_options.utp_tuning = &self.utp_tuning;
            slot.v2_options.dialing = .{
                .control = &self.dial_control,
                .connect_boost = settings.dialing.torrent_connect_boost,
            };
        }
    }

    fn outgoing_utp_open(self: *const Engine) bool {
        const open = self.network.exposure();
        return self.network.transports.enable_outgoing_utp and
            (open.outgoing_utp or open.relayed_utp);
    }

    fn resolve_download_transport(self: *Engine, slot: *Slot) !TransportRequest {
        const v2 = &slot.v2_options;
        const v1 = &slot.options;
        const current: TransportRequest = if (slot.v2)
            .{ .transport = v2.transport, .fallback = v2.transport_fallback }
        else
            .{ .transport = v1.transport, .fallback = v1.transport_fallback };
        const request = slot.transport_request orelse current;
        slot.transport_request = request;
        if (!request.fallback or slot.ssl_route != null) return current;
        const tcp_open = self.network.transports.enable_outgoing_tcp;
        const utp_open = self.outgoing_utp_open();
        const resolved: TransportRequest = if (tcp_open and utp_open)
            request
        else if (utp_open)
            .{ .transport = .utp, .fallback = false }
        else if (tcp_open)
            .{ .transport = .tcp, .fallback = false }
        else if (self.network.transports.enable_outgoing_utp)
            return error.ProxyExposureDenied
        else
            return error.TransportDisabled;
        slot.options.transport = resolved.transport;
        slot.options.transport_fallback = resolved.fallback;
        if (slot.v2) {
            slot.v2_options.transport = resolved.transport;
            slot.v2_options.transport_fallback = resolved.fallback;
        }
        return resolved;
    }

    fn resolve_seed_transport(self: *Engine, slot: *Slot) !void {
        if (!slot.seed_transport_auto or slot.shared_incoming != null) return;
        slot.seed_transport = try self.seed_transport_for(true, slot.seed_transport);
    }

    fn seed_relayed(self: *const Engine, slot: *const Slot) bool {
        const shared = slot.shared_incoming != null;
        return seed_utp_relay.wanted(slot.seed_transport, shared, self.network.proxy_config());
    }

    fn relay_seed_after_download(self: *const Engine, slot: *Slot) !bool {
        var config = slot.options.seed_after_download orelse return false;
        config.transport = null;
        config.outgoing_only = false;
        slot.options.seed_after_download = config;
        if (self.proxied_auto_seed(slot, &config)) {
            slot.options.seed_after_download = config;
            return true;
        }
        const transport: tcp.Transport = if (config.incoming_listener != null)
            .tcp
        else if (slot.v2)
            slot.v2_options.transport
        else
            slot.options.transport;
        const shared = slot.shared_incoming != null;
        if (!seed_utp_relay.wanted(transport, shared, slot.network_proxy)) return false;
        const transports = self.network.transports;
        if (!transports.enable_incoming_utp or !transports.enable_outgoing_utp)
            return error.TransportDisabled;
        config.proxy = slot.network_proxy;
        slot.options.seed_after_download = config;
        return true;
    }

    fn proxied_auto_seed(
        self: *const Engine,
        slot: *const Slot,
        config: *auto_seed.SeedAfterDownload,
    ) bool {
        const request = slot.transport_request orelse return false;
        if (!request.fallback or config.incoming_listener != null) return false;
        if (slot.ssl_route != null or self.network.exposure().incoming_peers) return false;
        const transports = self.network.transports;
        const utp_open = transports.enable_incoming_utp and transports.enable_outgoing_utp;
        const shared = slot.shared_incoming != null;
        const relayed = utp_open and seed_utp_relay.wanted(.utp, shared, slot.network_proxy);
        config.proxy = slot.network_proxy;
        config.outgoing_only = !relayed;
        config.transport = if (relayed or !transports.enable_outgoing_tcp) .utp else .tcp;
        return true;
    }

    fn validate_relayed_seed(self: *const Engine, slot: *const Slot) !void {
        const transports = self.network.transports;
        if (!transports.enable_incoming_utp or !transports.enable_outgoing_utp)
            return error.TransportDisabled;
        if (slot.seed_dht_bootstrap != null and !self.network.exposure().dht)
            return error.ProxyExposureDenied;
    }

    fn seed_transport_for(self: *const Engine, auto: bool, fixed: tcp.Transport) !tcp.Transport {
        if (!auto) return fixed;
        const transports = self.network.transports;
        const tcp_open = transports.enable_incoming_tcp and transports.enable_outgoing_tcp;
        const utp_open = transports.enable_incoming_utp and transports.enable_outgoing_utp;
        const open = self.network.exposure();
        if (utp_open and open.relayed_utp and !open.incoming_peers) return .utp;
        if (tcp_open) return .tcp;
        if (utp_open) return .utp;
        if (transports.enable_incoming_tcp) return .tcp;
        if (transports.enable_incoming_utp) return .utp;
        return error.TransportDisabled;
    }

    pub fn slot_webseeds(self: *const Engine, slot: *Slot) *webseed_sources.Sources {
        if (!slot.webseeds_ready) {
            lazy_memory.reset_defaults(webseed_sources.Sources, &slot.cold.webseeds);
            slot.webseeds_ready = true;
            self.apply_webseed_settings(&slot.cold.webseeds);
        }
        return &slot.cold.webseeds;
    }

    fn apply_webseed_settings(self: *const Engine, sources: *webseed_sources.Sources) void {
        const peer = &self.network.peer;
        sources.timeout_ms = peer.webseed_timeout_ms();
        sources.connections_max = peer.webseed_connections();
        sources.catalog.ban_corrupt = peer.ban_web_seeds;
        sources.catalog.local_network_allowed = self.network.allow_local_web_seeds;
        sources.catalog.set_wait_retry(peer.urlseed_wait_retry_s);
        sources.catalog.name_lookup_retry_sec = peer.web_seed_name_lookup_retry_s;
    }

    fn apply_webseed_timeout(self: *const Engine, slot: *Slot) void {
        const peer = &self.network.peer;
        const timeout_ms = peer.webseed_timeout_ms();
        const connections_max = peer.webseed_connections();
        if (slot.webseeds_ready) self.apply_webseed_settings(&slot.cold.webseeds);
        if (slot.options.webseeds) |*sources| {
            sources.timeout_ms = timeout_ms;
            sources.connections_max = connections_max;
        }
        if (slot.v2) if (slot.v2_options.webseeds) |*sources| {
            sources.timeout_ms = timeout_ms;
            sources.connections_max = connections_max;
        };
    }

    fn acquire_utp_relay(self: *Engine, slot: *Slot, wants_utp: bool) !?*utp_mux.Multiplexer {
        slot.options.utp_relay = null;
        if (slot.v2) slot.v2_options.utp_relay = null;
        if (!wants_utp) return null;
        const config = slot.network_proxy orelse return null;
        if (!proxy_module.exposure(config).relayed_utp) return null;
        return self.utp_relay.acquire(self.runtime.io(), .{
            .config = config,
            .region = if (self.utp_relay_region) |region| region.storage.region else null,
            .peer_filter = &self.ip_filter,
            .restart_allowed = !self.utp_relay_in_use(slot),
            .tuning_source = &self.utp_tuning,
        }) catch return error.ProxyExposureDenied;
    }

    fn utp_relay_in_use(self: *const Engine, excluded: *const Slot) bool {
        for (self.slots) |*slot| {
            if (slot == excluded or slot.state == .empty) continue;
            if (slot.options.utp_relay != null) return true;
            if (slot.v2 and slot.v2_options.utp_relay != null) return true;
        }
        return false;
    }

    pub fn utp_relay_snapshot(self: *Engine) !swarm_utp_relay.Snapshot {
        if (!self.initialized) return error.EngineClosed;
        return self.utp_relay.snapshot(self.runtime.io());
    }

    fn tracker_limits(self: *Engine) @import("../tracker/http_client.zig").Limits {
        var limits = self.network.tracker.http;
        limits.gate = &self.http_gate;
        limits.allow_idna = self.network.tracker_policy.allow_idna;
        limits.ssrf_mitigation = self.network.ssrf_mitigation;
        return limits;
    }

    fn apply_tracker_settings(self: *Engine, slot: *Slot) void {
        const tracker = &self.network.tracker;
        slot.announce.addresses = tracker.address_parameters();
        slot.options.announce = slot.announce;
        const client = &self.network.tracker_client;
        const session_timeout = slot.options.source_timeout_ms ==
            (Start{ .magnet = "", .output_path = "" }).source_timeout_ms;
        slot.tracker_tuning = .{
            .num_want = tracker.num_want,
            .announce_interval_s_min = tracker.min_announce_interval_s,
            .stop_timeout_ms = tracker.stop_timeout_ms(),
            .completion_timeout_ms = if (session_timeout) client.completion_timeout_ms() else 0,
            .announce_port = client.reported_port(),
            .udp_timing = client.udp_timing(),
            .backoff_pct = client.tracker_backoff_pct,
        };
        slot.options.tracker_tuning = slot.tracker_tuning;
        slot.peer_fingerprint = self.network.identity.peer_fingerprint();
        slot.options.peer_fingerprint = slot.peer_fingerprint;
        slot.client_version = self.network.identity.client_version;
        slot.options.swarm_tuning.client_version = slot.client_version;
        if (slot.v2 and slot.mode == .download) self.apply_v2_identity(slot);
        const policy = &slot.tracker_policy;
        policy.fanout.announce_to_all_tiers = policy.fanout.announce_to_all_tiers or
            tracker.announce_to_all_tiers;
        policy.fanout.announce_to_all_trackers = policy.fanout.announce_to_all_trackers or
            tracker.announce_to_all_trackers;
        policy.fanout.prefer_udp = self.network.tracker_policy.prefer_udp_trackers;
        if (policy.scrape_interval_ms == 0)
            policy.scrape_interval_ms = client.scrape_floor_ms(tracker.scrape_interval_ms());
        policy.network = .{
            .limits = self.tracker_limits(),
            .proxy = slot.network_proxy,
            .ssl_port = slot.announce.ssl_port,
            .i2p_destination = self.i2p.local_destination_text() orelse &.{},
            .obfuscated_urls = slot.obfuscated.slice(),
            .addresses = slot.announce.addresses,
            .admitted = &slot.tracker_admitted,
        };
        policy.jobs = &self.jobs;
        if (@hasField(seed.TrackerPolicy, "announce_interval_s_min"))
            policy.announce_interval_s_min = tracker.min_announce_interval_s;
        slot.options.tracker_policy = slot.tracker_policy;
        slot.apply_ip_filter_to_trackers = self.network.apply_ip_filter_to_trackers;
        if (@hasField(download.Options, "apply_ip_filter_to_trackers"))
            slot.options.apply_ip_filter_to_trackers = slot.apply_ip_filter_to_trackers;
        slot.options.allow_local_web_seeds = self.network.allow_local_web_seeds;
        const multiple = self.network.allow_multiple_connections_per_ip;
        if (@hasField(download.Options, "allow_multiple_connections_per_ip"))
            slot.options.allow_multiple_connections_per_ip = multiple;
        if (@hasField(v2_download.Options, "allow_multiple_connections_per_ip") and slot.v2)
            slot.v2_options.allow_multiple_connections_per_ip = multiple;
    }

    fn apply_v2_identity(self: *Engine, slot: *Slot) void {
        slot.v2_options.client_version = slot.client_version;
        if (slot.v2_options.peer_id != null) return;
        slot.v2_options.peer_id = seed.session_peer_id(self.runtime.io(), slot.peer_fingerprint);
    }

    fn session_seed_choking(self: *const Engine) ?choker.Config {
        const swarm = &self.network.swarm;
        return if (swarm.custom_choking()) swarm.choking() else null;
    }

    pub fn session_settings(self: *Engine) network_settings.Settings {
        var result = self.network;
        result.active_checking = self.check_queue.active_checking_max;
        const io = self.runtime.io();
        const global = self.rates.get_limits(io, transfer_rates.global_scope) catch return result;
        const Rates = network_settings.swarm_settings.Rates;
        result.rates = .{
            .upload_rate_limit = Rates.libtorrent_limit(global.upload_limit_bytes_s),
            .download_rate_limit = Rates.libtorrent_limit(global.download_limit_bytes_s),
        };
        return result;
    }

    fn apply_global_rates(self: *Engine, rates: network_settings.swarm_settings.Rates) !void {
        const Rates = network_settings.swarm_settings.Rates;
        try self.rates.configure(self.runtime.io(), transfer_rates.global_scope, .{
            .upload_limit_bytes_s = Rates.engine_limit(rates.upload_rate_limit),
            .download_limit_bytes_s = Rates.engine_limit(rates.download_rate_limit),
        });
    }

    fn apply_reversible_settings(self: *Engine, next: *const network_settings.Settings) !void {
        const io = self.runtime.io();
        const current = &self.network;
        const checking_previous = self.check_queue.active_checking_max;
        try self.check_queue.set_active_checking(next.active_checking);
        errdefer self.check_queue.active_checking_max = checking_previous;
        try self.apply_global_rates(next.rates);
        errdefer self.apply_global_rates(current.rates) catch {};
        try self.alert_queue.configure(io, next.alert_queue_size, next.alert_mask);
        errdefer self.alert_queue.configure(
            io,
            current.alert_queue_size,
            current.alert_mask,
        ) catch {};
        try self.utp_tuning.publish(io, next.utp.tuning());
    }

    fn apply_transports(self: *Engine, next: *const network_settings.Settings) void {
        const io = self.runtime.io();
        const transports = next.transports;
        if (!transports.enable_lsd) {
            if (self.lsd.stop(io)) |_| {} else |_| {}
        }
        if (!transports.enable_incoming_utp) {
            self.stop_utp_ingress();
            self.resume_suspended_dht();
            if (self.listener_utp_only) self.stop_listener();
        }
        if (!transports.enable_incoming_tcp and !self.listener_utp_only) self.stop_listener();
    }

    pub fn save_state(self: *Engine, output: []u8) ![]const u8 {
        if (!self.initialized) return error.EngineClosed;
        if (self.owns(output)) return error.OverlappingBuffers;
        const current = self.session_settings();
        const dht_state = self.dht_state_bytes();
        var classes: network_settings.session_state.Classes = undefined;
        for (&classes, 0..) |*info, index| info.* = try self.peer_class(@fromBackingInt(@intCast(index)));
        const io = self.runtime.io();
        try self.ip_filter.configuration_mutex.lock(io);
        defer self.ip_filter.configuration_mutex.unlock(io);
        return network_settings.encode_session(&current, .{
            .dht_state = dht_state,
            .extras = .{
                .ip_ranges = self.ip_filter.active[0..self.ip_filter.active_length],
                .port_filter = &self.ip_filter.ports,
                .classes = classes,
            },
        }, output);
    }

    pub fn load_state(self: *Engine, source: []const u8) !void {
        if (!self.initialized) return error.EngineClosed;
        if (self.owns(source)) return error.OverlappingBuffers;
        const current = self.session_settings();
        const dht_state = try network_settings.decode_dht_state(source);
        const next = try network_settings.decode(source, &current);
        const lsd_requested = try network_settings.requested_flag(source, "enable_lsd");
        var port_rules: [ip_filter_rules.port_rules_max]ip_filter_rules.PortRule = undefined;
        const extras = try network_settings.decode_extras(source, .{
            .ranges = &self.ip_rules_workspace.ranges,
            .port_rules = &port_rules,
        });
        try validate_state_extras(extras);
        try self.apply_settings(next);
        try self.apply_state_extras(extras);
        if (lsd_requested == true) self.autostart_lsd();
        const state = dht_state orelse return;
        @memcpy(self.dht_state[0..state.len], state);
        self.dht_state_len = state.len;
    }

    fn validate_state_extras(extras: network_settings.session_state.Decoded) !void {
        if (extras.port_rules) |rules| _ = try ip_filter_rules.PortFilter.compile(rules);
        const classes = extras.classes orelse return;
        for (classes) |info| try info.validate();
    }

    fn apply_state_extras(
        self: *Engine,
        extras: network_settings.session_state.Decoded,
    ) !void {
        const io = self.runtime.io();
        if (extras.ip_ranges) |ranges| _ = try self.ip_filter.configure(io, ranges);
        if (extras.port_rules) |rules| _ = try self.ip_filter.configure_ports(io, rules);
        const classes = extras.classes orelse return;
        for (classes, 0..) |info, index| _ = try self.set_peer_class(@fromBackingInt(@intCast(index)), info);
    }

    fn set_connection_budget(self: *Engine, connections_limit: u32) void {
        const limit = @min(connections_limit, self.peer_connections_ceiling);
        self.connection_budget.set_limit(limit);
        self.incoming_tcp.limit_encrypted(limit);
    }

    pub fn apply_settings(self: *Engine, requested: network_settings.Settings) !void {
        if (!self.initialized) return error.EngineClosed;
        var next = requested;
        try self.resolve_proxy_host(&next.proxy);
        try next.validate();
        try self.validate_storage_settings(&next.storage);
        if (next.max_metadata_size > self.slot_memory_options.metadata_bytes_max)
            return error.InvalidCapacity;
        try self.validate_exposure_change(&next);
        if (!network_settings.same_proxy(&self.network.proxy, &next.proxy)) {
            for (self.slots) |*slot| if (slot.state != .empty) return error.EngineBusy;
            self.http_gate.forget_silence(self.runtime.io());
        }
        try self.apply_reversible_settings(&next);
        self.stop_denied_port_mapping(&next);
        self.apply_transports(&next);
        self.dial_control.configure(self.runtime.io(), next.dialing.policy());
        self.lsd.set_announce_interval(
            self.runtime.io(),
            @as(u64, next.dialing.local_service_announce_interval_s) * std.time.ms_per_s,
        );
        self.http_gate.configure(
            self.runtime.io(),
            next.tracker_policy.max_concurrent_http_announces,
        );
        self.queue_dirty = true;
        const dht_changed = !same_dht(&self.network.dht, &next.dht) or
            self.network.apply_filter_to_dht != next.apply_filter_to_dht;
        const lsd_enabled = !self.network.transports.enable_lsd and next.transports.enable_lsd;
        self.network = next;
        if (lsd_enabled) self.autostart_lsd();
        self.set_connection_budget(next.swarm.connections_limit);
        var live_values = next.swarm.live_values();
        live_values.timeouts = next.connections.timeouts();
        self.swarm_live.publish(self.runtime.io(), live_values);
        self.sync_ssl_policy();
        self.sync_listener_peers();
        if (!next.dht.enabled) {
            _ = self.dht.stop(self.runtime.io()) catch {};
            self.dht_shared = false;
            self.dht_resume_pending = false;
            self.dht_automatic = false;
            self.close_dht_relay();
        } else if (dht_changed) self.restart_dht();
        self.sync_local_trackers();
        self.sync_port_mapping();
        self.pump_checks();
    }

    fn sync_listener_peers(self: *Engine) void {
        const network = &self.network;
        self.incoming_tcp.configure_peers(self.runtime.io(), .{
            .handshake_timeout_ms = network.connections.handshake_timeout_s * std.time.ms_per_s,
            .socket = network.sockets.options(),
        }) catch {};
    }

    fn sync_local_trackers(self: *Engine) void {
        const io = self.runtime.io();
        if (!self.network.tracker.local_tracker_discovery) return self.local_trackers.stop(io);
        const config = self.local_tracker_config() orelse return;
        self.local_trackers.start(io, config) catch {};
    }

    fn local_tracker_config(self: *Engine) ?local_tracker.ServiceConfig {
        const io = self.runtime.io();
        const tracker = &self.network.tracker;
        const external = tracker.announce_ip orelse
            (self.external_address.address(io, .ipv4, 0) catch null) orelse return null;
        const server = tracker.local_tracker_dns orelse system_resolver(io) orelse return null;
        return .{ .server = server, .external = external };
    }

    fn apply_local_trackers(self: *Engine) void {
        if (!self.network.tracker.local_tracker_discovery) return;
        if (!self.local_trackers.running()) self.sync_local_trackers();
        const latest = self.local_trackers.latest(self.runtime.io()) orelse return;
        var url: [local_tracker.url_bytes_max]u8 = undefined;
        const text = latest.found.url();
        @memcpy(url[0..text.len], text);
        for (self.slots) |*slot| {
            if (slot.state == .empty or slot.local_tracker_generation == latest.generation)
                continue;
            if (!local_tracker_eligible(slot)) continue;
            slot.local_tracker_generation = latest.generation;
            _ = self.add_tracker(slot.handle, url[0..text.len], std.math.maxInt(u8)) catch {};
        }
    }

    fn validate_storage_settings(self: *const Engine, next: *const network_settings.Storage) !void {
        const allocated = self.storage_memory_options;
        if (next.files_capacity > allocated.files_capacity) return error.InvalidStorageSettings;
        if (next.file_pool_size > allocated.file_pool_size) return error.InvalidStorageSettings;
    }

    fn listener_kept(self: *const Engine, next: *const network_settings.Settings) bool {
        const transports = next.transports;
        if (self.listener_utp_only) return transports.enable_incoming_utp;
        return transports.enable_incoming_tcp;
    }

    fn validate_exposure_change(self: *Engine, next: *const network_settings.Settings) !void {
        const open = next.exposure();
        const io = self.runtime.io();
        const listening = self.incoming_tcp.snapshot(io).address != null;
        if (!open.incoming_peers and listening and self.listener_kept(next))
            return error.ProxyExposureDenied;
        const dht_allowed = if (!self.dht_relay.active(io)) open.dht else open.relayed_dht;
        if (!dht_allowed and next.dht.enabled and (try self.dht.snapshot(io)).listening())
            return error.ProxyExposureDenied;
        const lsd_running = self.lsd.snapshot(io).phase == .running;
        if (!open.lsd and next.transports.enable_lsd and lsd_running)
            return error.ProxyExposureDenied;
        if (!open.port_mapping) {
            const natpmp_running = self.natpmp.snapshot(io).phase != .stopped;
            if (next.enable_natpmp and natpmp_running) return error.ProxyExposureDenied;
            const mapping_running = (try self.port_mapping.snapshot(io)).phase != .stopped;
            const mapping_manual = mapping_running and self.port_mapping_auto == null;
            if (next.port_mapping_enabled() and mapping_manual) return error.ProxyExposureDenied;
        }
        if (open.incoming_peers) return;
        for (self.slots) |*slot| {
            if (slot.state == .empty or slot.mode != .seed) continue;
            const relayed = seed_utp_relay.wanted(
                slot.seed_transport,
                slot.shared_incoming != null,
                next.proxy_config(),
            );
            if (!relayed) return error.ProxyExposureDenied;
        }
    }

    fn launch_new(self: *Engine, slot: *Slot) !u32 {
        self.assert_pinned();
        slot.relay_origins = &self.origins;
        slot.class_limiter = &self.class_limiter;
        slot.options.class_limiter = &self.class_limiter;
        try self.apply_network(slot);
        slot.storage_tuning = self.storage_tuning(slot);
        slot.options.storage = slot.storage_tuning;
        slot.options.holepunch = self.holepunch_for(slot);
        if (slot.v2) {
            slot.v2_options.storage = slot.storage_tuning;
            slot.v2_options.holepunch = self.v2_holepunch_for(slot);
            slot.v2_options.class_limiter = &self.class_limiter;
            slot.v2_options.share_mode = slot.options.swarm_tuning.share_mode;
            slot.v2_options.upload_mode = &slot.upload_mode;
        }
        if (@hasField(download.Options, "upload_mode"))
            slot.options.upload_mode = &slot.upload_mode;
        try self.bind_incoming(slot);
        try self.bind_rates(slot);
        slot.reset_incoming();
        slot.route_handle = self.generation + 1;
        try self.prepare_incoming(slot);
        slot.done_after_flush.store(false, .release);
        if (slot.mode == .download) slot.files_checked = null;
        lazy_memory.reset_defaults(hybrid_magnet.Cache, &slot.hybrid_cache);
        self.prepare_observers(slot, self.generation + 1);
        try self.replay_resume_trackers(slot);
        self.prepare_dht(slot);
        slot.first_check_due = slot.mode == .seed and !slot.seed_mode and
            slot.seed_verified == null;
        slot.seed_check_due.store(slot.first_check_due or slot.check_full, .release);
        const active_held = slot.active != null;
        errdefer if (!active_held) self.release_active(slot);
        if (self.reserve_active(slot)) try self.launch(slot) else slot.queue_for_active();
        self.generation += 1;
        self.index_handle(slot, self.generation);
        self.track_added_check(slot);
        if (slot.state != .running) return slot.handle;
        self.subscribe_lsd(slot) catch |err| {
            _ = slot.incoming.stop(self.runtime.io()) catch {};
            slot.live.close(self.runtime.io());
            slot.state = .empty;
            _ = self.check_queue.cancel(slot.handle);
            self.unindex_handle(slot);
            return err;
        };
        self.attach_rtc(slot);
        self.refresh_dht(slot);
        return slot.handle;
    }

    fn track_added_check(self: *Engine, slot: *Slot) void {
        if (slot.mode != .seed or !slot.check_full) return;
        const tracked = if (slot.state == .running)
            self.check_queue.adopt(slot.handle)
        else
            self.check_queue.enqueue(slot.handle, 0);
        tracked catch |err|
            slot.alert_sink.post_error(self.runtime.io(), .torrent_error, err, .none);
    }

    fn prepare_incoming(self: *Engine, slot: *Slot) !void {
        if (slot.mode != .download or !slot.dynamic_selection) return;
        if (slot.incoming.config != null or slot.active == null) return;
        const config = slot.options.seed_after_download orelse
            return self.prepare_routed_incoming(slot);
        slot.pex_dirty = true;
        try slot.incoming.reconfigure(.{
            .encryption = self.network.encryption,
            .proxy = slot.network_proxy,
            .peer_filter = slot_peer_filter(slot),
            .incoming_listener = config.incoming_listener,
            .transport = if (config.incoming_listener != null) .tcp else slot.options.transport,
            .address = config.address,
            .peer_timeout_ms = config.peer_timeout_ms,
            .dht_bootstrap = slot.options.dht_bootstrap,
            .dht_timeout_ms = slot.options.source_timeout_ms,
            .live = &slot.live,
            .controller = &slot.file_policy,
            .monitor = &slot.seed_monitor,
            .workspace = slot.auto_seed_workspace(),
            .pex = !slot.resume_controls.disable_pex,
            .tracker = seeding_tracker(slot, config.tracker_timeout_ms),
        });
        slot.publish_incoming();
    }

    fn seeding_tracker(slot: *Slot, timeout_ms: u32) incoming_module.Tracker {
        return .{
            .policy = slot.tracker_policy,
            .tls_root_der = slot.options.tls_root_der,
            .timeout_ms = timeout_ms,
            .ip_filter = if (slot.apply_ip_filter_to_trackers)
                slot_peer_filter(slot)
            else
                null,
        };
    }

    fn prepare_routed_incoming(self: *Engine, slot: *Slot) !void {
        const shared = self.incoming_tcp.snapshot(self.runtime.io());
        const address = shared.address orelse return;
        if (shared.failure) |failure| return failure;
        if (slot.network_proxy != null) return;
        const filter = self.incoming_tcp.peer_filter;
        if (slot_peer_filter(slot)) |current| if (current != filter) return;
        const bootstrap = slot.options.dht_bootstrap;
        slot.pex_dirty = true;
        try slot.incoming.reconfigure(.{
            .encryption = self.network.encryption,
            .peer_filter = filter,
            .incoming_listener = .{ .owner = &self.incoming_tcp, .handle = slot.route_handle },
            .transport = .tcp,
            .address = address,
            .dht_bootstrap = if (bootstrap) |value|
                if (std.meta.activeTag(value) == std.meta.activeTag(address)) value else null
            else
                null,
            .dht_timeout_ms = slot.options.source_timeout_ms,
            .live = &slot.live,
            .controller = &slot.file_policy,
            .monitor = &slot.seed_monitor,
            .workspace = slot.auto_seed_workspace(),
            .pex = !slot.resume_controls.disable_pex,
            .tracker = seeding_tracker(slot, (incoming_module.Tracker{}).timeout_ms),
        });
        slot.publish_incoming();
    }

    fn acquire_download_route(self: *Engine, slot: *Slot) !void {
        slot.release_route(self.runtime.io());
        if (!slot.accepts_download_route()) return;
        const shared = self.incoming_tcp.snapshot(self.runtime.io());
        const address = shared.address orelse return;
        if (shared.failure != null or slot.network_proxy != null) return;
        var hashes: [2][20]u8 = undefined;
        const identities = slot.route_hashes(&hashes) orelse return;
        const route = self.incoming_tcp.acquire(self.runtime.io(), .{
            .handle = slot.route_handle,
            .hashes = identities,
        }) catch |err| switch (err) {
            error.DuplicateIncomingHash, error.TooManyIncomingRoutes, error.EngineBusy => return,
            else => return err,
        };
        slot.download_route = route;
        slot.publish_route(&self.incoming_tcp, .{
            .queue = route.queue,
            .ticket = route.ticket,
            .listen_port = address.getPort(),
        });
    }

    fn bind_incoming(self: *Engine, slot: *Slot) !void {
        if (slot.mode != .download) return;
        slot.shared_incoming = null;
        if (slot.options.transport != .tcp and !self.listener_utp_only) return;
        var config = slot.options.seed_after_download orelse return;
        const shared = self.incoming_tcp.snapshot(self.runtime.io());
        const address = shared.address orelse return;
        if (shared.failure) |failure| return failure;
        if (config.address.getPort() != 0 and !config.address.eql(&address))
            return error.InvalidSeedOptions;
        config.address = address;
        config.incoming_listener = .{ .owner = &self.incoming_tcp, .handle = self.generation + 1 };
        config.peer_filter = self.incoming_tcp.peer_filter;
        slot.options.peer_filter = self.incoming_tcp.peer_filter;
        if (slot.v2) slot.v2_options.peer_filter = self.incoming_tcp.peer_filter;
        try auto_seed.validate(config, slot.options.dht_bootstrap);
        slot.options.seed_after_download = config;
        slot.shared_incoming = config.incoming_listener;
    }

    fn subscribe_lsd(self: *Engine, slot: *Slot) !void {
        if (!slot.announces.lsd) return;
        self.lsd.subscribe(self.runtime.io(), .{
            .handle = slot.handle,
            .context = slot,
            .read = Slot.lsd_feed,
            .peer = Slot.lsd_peer,
        }) catch |err| {
            if (err == error.TooManyLsdTransfers) return;
            slot.cancel(self.runtime.io());
            return err;
        };
    }

    fn bind_rates(self: *Engine, slot: *Slot) !void {
        for (self.slots, 0..) |*candidate, index| {
            if (candidate != slot) continue;
            const scope_index: transfer_rates.ScopeIndex = @intCast(index + 1);
            try self.rates.reset_scope(self.runtime.io(), scope_index);
            slot.live.rate_scope = .{ .controller = &self.rates, .index = scope_index };
            return;
        }
        return error.InvalidTransferHandle;
    }

    const LaunchHeld = struct { active: bool, incoming: bool };

    fn launch(self: *Engine, slot: *Slot) !void {
        const held: LaunchHeld = .{
            .active = slot.active != null,
            .incoming = slot.incoming.config != null,
        };
        try self.ensure_active(slot);
        errdefer self.abort_launch(slot, held);
        slot.bind_workspace();
        try self.prepare_incoming(slot);
        try self.bind_ssl(slot);
        if (slot.mode == .download) try self.acquire_download_route(slot);
        if (slot.dynamic_selection and slot.incoming.config != null) {
            if (slot.incoming.bound_address) |address| slot.seed_monitor.bound_address = address;
        }
        if (slot.mode == .download) {
            try slot.seed_monitor.set_connection_limit(slot.download_connection_limit());
        } else if (slot.seed_connection_limit()) |limit| {
            try slot.seed_monitor.set_connection_limit(limit);
        }
        self.set_connection_budget(self.network.swarm.connections_limit);
        slot.seed_monitor.session = &self.connection_budget;
        slot.failure = null;
        slot.progress.check_ended = &self.tick_signal;
        slot.check_seen_verifying = false;
        slot.done.store(false, .release);
        try self.apply_piece_controls(slot);
        slot.attach_hooks(download.Options, &slot.options);
        if (slot.v2) slot.attach_hooks(v2_download.Options, &slot.v2_options);
        slot.seed_monitor.tracker.alert_sink = &slot.alert_sink;
        slot.live.alert_sink = &slot.alert_sink;
        slot.failure_alerted.store(false, .release);
        slot.seed_monitor.tracker.board = &slot.tracker_board;
        slot.tracker_board.requeue(self.runtime.io());
        slot.mirror_board.requeue(self.runtime.io());
        slot.started_ms = Io.Clock.awake.now(self.runtime.io()).toMilliseconds();
        try slot.arm_transfer_deadline(slot.started_ms);
        if (slot.read_trust_epoch.nanoseconds == 0)
            slot.read_trust_epoch = trust_epoch_now(self.runtime.io());
        slot.future = try self.runtime.io().concurrent(Slot.run, .{ slot, self.runtime.io() });
        slot.state = .running;
    }

    fn abort_launch(self: *Engine, slot: *Slot, held: LaunchHeld) void {
        std.debug.assert(slot.state != .running);
        const io = self.runtime.io();
        slot.release_route(io);
        if (!held.incoming and slot.incoming.config != null) {
            slot.incoming.stop(io) catch {};
            slot.reset_incoming();
        }
        if (!held.active) self.release_active(slot);
    }

    fn prepare_observers(self: *Engine, slot: *Slot, handle: u32) void {
        const io = self.runtime.io();
        slot.alert_sink = .{ .queue = &self.alert_queue, .handle = handle };
        slot.tracker_board.reset();
        slot.mirror_board.reset();
        slot.peers.reset(slot.alert_sink);
        slot.posted_update = null;
        const ready = if (slot.live.metadata_format()) |_| true else |_| false;
        slot.watch.reset(Io.Clock.awake.now(io).toMilliseconds(), ready);
        slot.live.metadata_alerted.store(ready, .release);
        slot.auto_managed = false;
        slot.seed_limit_reached = false;
        slot.active_remainder_ms = 0;
        slot.seeding_remainder_ms = 0;
        slot.observed_uploaded_bytes = 0;
        slot.observed_received_bytes = 0;
        slot.manual_peers_ready = false;
        slot.forget_peer_list();
        slot.announces = .{};
        slot.tracker_admitted.store(true, .release);
        slot.finished_seen = false;
        slot.awaiting_peers.store(false, .release);
        slot.peer_retry_due_ms = 0;
        slot.peer_retries = 0;
        slot.check_then_pause = false;
    }

    pub fn snapshot(self: *Engine, handle: u32) !Snapshot {
        if (self.initialized) self.observe_on_call();
        return self.read_snapshot(handle);
    }

    fn read_snapshot(self: *Engine, handle: u32) !Snapshot {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        self.expire_overdue(slot);
        const listener_failure: ?anyerror = if (slot.shared_incoming != null)
            self.incoming_tcp.snapshot(self.runtime.io()).failure
        else
            null;
        const complete = slot.state == .running and slot.done_after_flush.load(.acquire);
        var network = slot.seed_monitor.snapshot();
        if (listener_failure != null) {
            network.listening = false;
            network.bound_address = null;
        }
        if (slot.dht_handle) |dht_handle| {
            if (self.dht.torrent_stats(self.runtime.io(), dht_handle)) |stats| {
                network.dht = shared_dht_snapshot(stats);
            } else |_| {}
        }
        const progress = slot.progress.snapshot();
        self.settle_whole(slot) catch {};
        const policy = if (slot.dynamic_selection and slot.mode == .download)
            slot.file_policy.snapshot(self.runtime.io())
        else
            null;
        const policy_failure = visible_failure(if (policy) |value|
            slot.file_policy.external_error(self.runtime.io()) orelse value.failure
        else
            null);
        const slot_state = if (slot.awaiting_peers.load(.acquire) and slot.state == .failed)
            State.running
        else
            slot.state;
        const state = if (slot_state == .running and
            (policy_failure != null or listener_failure != null))
            State.failed
        else if (slot_state == .running and policy != null and
            file_policy_module.is_complete(policy.?) and
            !slot.file_policy.stream_state(self.runtime.io()).incomplete)
            State.complete
        else if (complete)
            State.complete
        else
            slot_state;
        if (state == .complete and slot.totals.completed_time_s == 0)
            slot.totals.completed_time_s = resume_session.wall_seconds(self.runtime.io());
        const failure: ?anyerror = if (listener_failure != null)
            listener_failure
        else if (slot_state == .running)
            policy_failure
        else
            slot.failure orelse policy_failure;
        return .{
            .handle = handle,
            .state = state,
            .progress = progress,
            .error_name = if (state == .failed) @errorName(failure.?) else "",
            .mode = if (progress.phase == .seeding) .seed else slot.mode,
            .network = network,
            .wanted = wanted_bytes(progress, if (slot.v2) null else policy),
        };
    }

    pub fn completion(self: *Engine, handle: u32) !void {
        if (self.initialized) self.observe_on_call();
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        self.expire_overdue(slot);
        if (slot.shared_incoming != null and
            (slot.state == .running or slot.state == .failed))
        {
            if (self.incoming_tcp.snapshot(self.runtime.io()).failure) |failure| return failure;
        }
        if (slot.awaiting_peers.load(.acquire)) return error.TransferNotFinished;
        if (slot.dynamic_selection and slot.mode == .download) {
            try self.settle_whole(slot);
            const policy = slot.file_policy.snapshot(self.runtime.io());
            if (slot.state != .running) if (slot.failure) |failure| return failure;
            const external = slot.file_policy.external_error(self.runtime.io());
            if (visible_failure(external)) |failure| return failure;
            if (visible_failure(policy.failure)) |failure| return failure;
            if (file_policy_module.is_complete(policy) and
                !slot.file_policy.stream_state(self.runtime.io()).incomplete) return;
            return error.TransferNotFinished;
        }
        if (slot.state != .failed and slot.done_after_flush.load(.acquire)) return;
        return switch (slot.state) {
            .complete => {},
            .failed => slot.failure orelse error.TransferFailed,
            else => error.TransferNotFinished,
        };
    }

    pub fn pause(self: *Engine, handle: u32) !Snapshot {
        const slot = try self.find(handle);
        _ = self.lsd.unsubscribe(self.runtime.io(), handle);
        self.rtc.detach(self.runtime.io(), handle);
        self.detach_dht(slot);
        slot.reap(self.runtime.io());
        self.park_waiting(slot);
        retain_seed_port(slot);
        const was_running = slot.state == .running;
        if (was_running) {
            slot.cancel(self.runtime.io());
            self.park_waiting(slot);
        }
        const paused_peers_max = self.network.dialing.max_paused_peerlist_size;
        if (slot.peer_list_ready) slot.cold.peer_list.trim(paused_peers_max);
        slot.waiting_active = false;
        self.park_incoming(slot);
        self.release_active(slot);
        if (was_running and !self.relistening and !self.lifecycle_quiet)
            slot.alert_sink.post(self.runtime.io(), .torrent_paused, .none);
        if (slot.dynamic_selection and slot.mode == .download)
            try slot.file_policy.revoke_streams(self.runtime.io());
        return self.read_snapshot(handle);
    }

    pub fn request_pause(self: *Engine, handle: u32) !Snapshot {
        const slot = try self.find(handle);
        if (!self.pause_after_check(slot)) return self.pause(handle);
        slot.alert_sink.post(self.runtime.io(), .torrent_paused, .none);
        return self.read_snapshot(handle);
    }

    pub fn request_resume(self: *Engine, handle: u32) !Snapshot {
        const slot = try self.find(handle);
        const cleared = try self.clear_failure(slot);
        errdefer if (slot.state == .paused and cleared != null) {
            slot.failure = cleared;
            slot.state = .failed;
        };
        if (slot.state == .paused and self.check_holds(slot)) {
            slot.waiting_active = !slot.auto_managed;
            return self.read_snapshot(handle);
        }
        if (slot.state != .running or !self.check_running(handle))
            return self.resume_transfer(handle);
        slot.check_then_pause = false;
        return self.read_snapshot(handle);
    }

    fn clear_failure(self: *Engine, slot: *Slot) !?anyerror {
        const io = self.runtime.io();
        slot.reap(io);
        const dynamic = slot.dynamic_selection and slot.mode == .download;
        if (dynamic and slot.state == .running and policy_failed(slot, io) and
            !self.check_running(slot.handle))
        {
            self.lifecycle_quiet = true;
            defer self.lifecycle_quiet = false;
            _ = try self.pause(slot.handle);
        }
        const failed = slot.state == .failed and !slot.awaiting_peers.load(.acquire);
        const failure = if (failed) slot.failure else null;
        if (failed) {
            slot.failure = null;
            slot.state = .paused;
        }
        if (dynamic and slot.state == .paused) try slot.file_policy.retry_failed(io);
        return failure;
    }

    fn check_running(self: *const Engine, handle: u32) bool {
        const entry = self.check_queue.find(handle) orelse return false;
        return entry.state == .checking;
    }

    fn pause_after_check(self: *Engine, slot: *Slot) bool {
        slot.reap(self.runtime.io());
        if (slot.state != .running) return false;
        if (self.check_queue.find(slot.handle)) |entry| {
            if (entry.state != .checking) return false;
        } else {
            if (slot.mode != .seed or !seed_checking(slot)) return false;
            self.check_queue.adopt(slot.handle) catch return false;
            slot.check_seen_verifying = false;
        }
        slot.check_then_pause = true;
        return true;
    }

    pub fn connect_peer(self: *Engine, handle: u32, address: Io.net.IpAddress) !Snapshot {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (slot.state == .failed and slot.awaiting_peers.load(.acquire))
            try self.relaunch_waiting(slot);
        if (slot.state != .running and !(slot.state == .complete and slot.dynamic_selection))
            return error.TransferNotRunning;
        if (!self.i2p_policy(slot).allows_peer(false)) return error.I2pMixedPeerDenied;
        try slot.inject_peer(self.runtime.io(), try self.ssl_route(slot, address));
        if (slot.mode == .download) {
            const now_ms = Io.Clock.awake.now(self.runtime.io()).toMilliseconds();
            _ = slot.manual_book().remember(address, now_ms);
        }
        return self.read_snapshot(handle);
    }

    pub fn reannounce(self: *Engine, handle: u32) !Snapshot {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (slot.state == .failed and slot.awaiting_peers.load(.acquire))
            try self.relaunch_waiting(slot);
        if (slot.state != .running and slot.state != .complete) return error.TransferNotRunning;
        const io = self.runtime.io();
        const tracker_active = if (slot.seed_monitor.tracker.request_reannounce(io))
            true
        else |err| switch (err) {
            error.InvalidTrackerStatus => slot.state == .running and
                slot.seed_announce_trackers and slot.export_catalog.len != 0 and
                slot.seed_monitor.tracker.queue_reannounce(io),
        };
        const shared_active = self.reannounce_dht(slot);
        const dht_active = slot.seed_monitor.dht.request_reannounce(io) or shared_active;
        if (!tracker_active and !dht_active) return error.InvalidTrackerStatus;
        return self.read_snapshot(handle);
    }

    pub fn admit_storage(self: *Engine, handle: u32) !Snapshot {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (slot.mode != .download) return error.InvalidEngineOperation;
        if (slot.state == .failed) return slot.failure orelse error.TransferFailed;
        _ = try slot.live.metadata_format();
        slot.live.admission.set(self.runtime.io());
        if (slot.state == .paused) try self.check_while_paused(slot);
        return self.read_snapshot(handle);
    }

    fn check_while_paused(self: *Engine, slot: *Slot) !void {
        if (self.check_queue.find(slot.handle) != null) return;
        self.pump_checks();
        try self.check_queue.enqueue(slot.handle, 0);
        self.start_checks();
    }

    pub fn resume_transfer(self: *Engine, handle: u32) !Snapshot {
        const slot = try self.find(handle);
        if (slot.state != .paused) return error.TransferNotPaused;
        _ = self.lsd.unsubscribe(self.runtime.io(), handle);
        if (!self.reserve_active(slot)) {
            slot.waiting_active = !slot.auto_managed or slot.seed_partial.load(.acquire);
            return self.read_snapshot(handle);
        }
        slot.waiting_active = false;
        if (slot.queued_at_add) return self.start_queued(slot);
        if (slot.mode == .download and !slot.v2) {
            const format = slot.live.metadata_format() catch null;
            if (format == .v1) slot.options.cached_torrent = try slot.live.metadata();
        }
        if (slot.dynamic_selection and slot.mode == .download) {
            try slot.file_policy.revoke_streams(self.runtime.io());
            try slot.file_policy.retry_cancelled(self.runtime.io());
            const format: ?stream_module.Format = slot.live.metadata_format() catch null;
            if (format == .v1) {
                slot.options.cached_torrent = try slot.live.metadata();
            }
            slot.file_policy.invalidate_completion(self.runtime.io());
            slot.global_progress.reset();
        }
        if (slot.mode == .download and slot.done_after_flush.load(.acquire)) {
            if (slot.dynamic_selection and slot.storage_in_work())
                slot.live.close(self.runtime.io());
            try self.launch(slot);
            try self.subscribe_lsd(slot);
            self.refresh_dht(slot);
            self.schedule_magnet_peers(slot);
            self.post_resumed(slot);
            return self.read_snapshot(handle);
        }
        slot.options.verified_pieces = null;
        if (slot.v2) slot.v2_options.verified_pieces = null;
        slot.seed_verified = null;
        const phase = slot.progress.phase.load(.acquire);
        slot.seed_check_due.store(seed_unchecked(slot, phase), .release);
        const opened = slot.progress.output_opened.load(.acquire);
        if (slot.v2 and slot.mode == .download) {
            slot.v2_options.resume_existing = slot.v2_options.resume_existing or opened;
        } else if (slot.mode == .download) {
            slot.options.resume_existing = slot.options.resume_existing or opened;
        }
        slot.progress.reset();
        slot.progress.output_opened.store(opened, .release);
        slot.live.close(self.runtime.io());
        try slot.live.reset_for_resume(self.runtime.io());
        if (slot.v2 and slot.mode == .seed) slot.live.publish_metadata_v2(slot.v2_torrent);
        if (!slot.dynamic_selection or slot.options.seed_after_download == null)
            slot.seed_monitor.reset();
        try self.launch(slot);
        try self.subscribe_lsd(slot);
        self.attach_rtc(slot);
        self.refresh_dht(slot);
        self.schedule_magnet_peers(slot);
        self.post_resumed(slot);
        return self.read_snapshot(handle);
    }

    fn retain_seed_port(slot: *Slot) void {
        if (slot.mode != .download) return;
        var config = slot.options.seed_after_download orelse return;
        if (config.incoming_listener != null or config.address.getPort() != 0) return;
        const bound = slot.seed_monitor.snapshot().bound_address orelse return;
        config.address.setPort(bound.getPort());
        slot.options.seed_after_download = config;
    }

    fn post_resumed(self: *Engine, slot: *Slot) void {
        if (self.relistening or self.lifecycle_quiet) return;
        slot.alert_sink.post(self.runtime.io(), .torrent_resumed, .none);
    }

    fn schedule_magnet_peers(self: *Engine, slot: *Slot) void {
        if (slot.mode != .download or slot.cached_magnet == null) return;
        const now_ms = Io.Clock.awake.now(self.runtime.io()).toMilliseconds();
        slot.magnet_peers_due_ms = now_ms + magnet_peers_grace_ms;
    }

    fn redial_manual_peers(self: *Engine, slot: *Slot, now_ms: i64) void {
        if (!slot.manual_peers_ready or slot.manual_peers.count == 0) return;
        if (slot.mode != .download or slot.state != .running) return;
        const io = self.runtime.io();
        const redial = self.manual_redial(slot, now_ms);
        const value = slot.seed_monitor.snapshot();
        if (slot.peers.counts(io).peers != 0 or value.active_connections != 0) {
            slot.manual_peers.connected(now_ms);
            return;
        }
        var buffer: [manual_peers.peers_max]Io.net.IpAddress = undefined;
        for (slot.manual_peers.take_due(now_ms, &buffer, redial)) |address| {
            if (!self.i2p_policy(slot).allows_peer(false)) return;
            const routed = self.ssl_route(slot, address) catch continue;
            slot.inject_peer(io, routed) catch continue;
        }
    }

    fn retry_awaiting_peers(self: *Engine, slot: *Slot, now_ms: i64) void {
        const io = self.runtime.io();
        if (slot.mode != .download) return;
        const policy_waiting = slot.dynamic_selection and policy_awaiting(slot, io);
        if (!slot.awaiting_peers.load(.acquire) and !policy_waiting) return;
        slot.reap(io);
        if (slot.state == .running and !policy_waiting) return;
        if (slot.state != .running and slot.state != .failed) return;
        if (now_ms >= slot.transfer_deadline_ms) return self.expire_waiting(slot);
        if (slot.peer_retry_due_ms == 0) {
            slot.peer_retry_due_ms = slot.peer_retry_due(now_ms);
            return;
        }
        if (now_ms < slot.peer_retry_due_ms) return;
        slot.peer_retry_due_ms = 0;
        slot.peer_retries +|= 1;
        self.relaunch_waiting(slot) catch |err| {
            slot.awaiting_peers.store(false, .release);
            self.fail_slot(slot, err);
        };
    }

    fn expire_overdue(self: *Engine, slot: *Slot) void {
        if (slot.mode != .download or !slot.awaiting_peers.load(.acquire)) return;
        const now_ms = Io.Clock.awake.now(self.runtime.io()).toMilliseconds();
        if (now_ms >= slot.transfer_deadline_ms) self.expire_waiting(slot);
    }

    fn expire_waiting(self: *Engine, slot: *Slot) void {
        if (slot.state != .failed or !slot.awaiting_peers.load(.acquire)) return;
        slot.awaiting_peers.store(false, .release);
        slot.conclude(self.runtime.io(), error.Timeout);
    }

    fn park_waiting(self: *Engine, slot: *Slot) void {
        if (slot.state != .failed or !slot.awaiting_peers.load(.acquire)) return;
        slot.awaiting_peers.store(false, .release);
        if (slot.dynamic_selection)
            slot.file_policy.clear_failures_if(self.runtime.io(), peer_wait.awaiting);
        slot.failure = null;
        slot.state = .paused;
        slot.live.keep_discovering = true;
        slot.peer_retry_due_ms = 0;
    }

    fn relaunch_waiting(self: *Engine, slot: *Slot) !void {
        const io = self.runtime.io();
        if (slot.state == .running) slot.cancel(io);
        slot.awaiting_peers.store(false, .release);
        if (slot.dynamic_selection) slot.file_policy.clear_failures_if(io, peer_wait.awaiting);
        slot.failure = null;
        slot.state = .paused;
        slot.live.keep_discovering = true;
        self.lifecycle_quiet = true;
        defer self.lifecycle_quiet = false;
        slot.transfer_deadline_held = true;
        defer slot.transfer_deadline_held = false;
        _ = try self.resume_transfer(slot.handle);
    }

    fn manual_redial(self: *Engine, slot: *Slot, now_ms: i64) manual_peers.Redial {
        const policy = self.dial_control.read(self.runtime.io());
        const failcount_max = policy.failcount_max;
        const relayed = slot.options.utp_relay != null or
            (slot.v2 and slot.v2_options.utp_relay != null);
        if (!relayed) return .{ .failcount_max = failcount_max };
        const relay = self.utp_relay.snapshot(self.runtime.io());
        if (relay.opened != slot.relay_opened_seen) {
            slot.relay_opened_seen = relay.opened;
            if (relay.running and slot.manual_peers_ready) slot.manual_peers.recovered(now_ms);
        }
        return .{ .failcount_max = failcount_max, .counted = relay.running };
    }

    fn reinject_magnet_peers(self: *Engine, slot: *Slot, now_ms: i64) void {
        if (slot.magnet_peers_due_ms == 0 or now_ms < slot.magnet_peers_due_ms) return;
        slot.magnet_peers_due_ms = 0;
        if (slot.mode != .download or slot.state != .running) return;
        const io = self.runtime.io();
        const magnet = slot.cached_magnet orelse return;
        var buffer: [magnet_peers.peers_max]Io.net.IpAddress = undefined;
        const literal = magnet_peers.literal_peers(magnet, &buffer);
        for (literal) |address| _ = slot.manual_book().remember(address, now_ms);
        const value = slot.seed_monitor.snapshot();
        if (slot.peers.counts(io).peers != 0 or value.active_connections != 0) return;
        for (literal) |address| {
            if (!self.i2p_policy(slot).allows_peer(false)) return;
            const routed = self.ssl_route(slot, address) catch continue;
            slot.inject_peer(io, routed) catch continue;
        }
    }

    fn start_queued(self: *Engine, slot: *Slot) !Snapshot {
        slot.queued_at_add = false;
        try self.launch(slot);
        try self.subscribe_lsd(slot);
        self.attach_rtc(slot);
        self.refresh_dht(slot);
        self.post_resumed(slot);
        return self.read_snapshot(slot.handle);
    }

    pub fn remove(self: *Engine, handle: u32) !void {
        const slot = try self.find(handle);
        if (slot.ssl_route) |route| {
            _ = self.ssl.remove(self.runtime.io(), route.info_hash);
            self.ssl.release_requirement(self.runtime.io(), route.info_hash);
            slot.ssl_route = null;
        }
        _ = self.check_queue.cancel(handle);
        _ = self.lsd.unsubscribe(self.runtime.io(), handle);
        self.rtc.detach(self.runtime.io(), handle);
        self.detach_dht(slot);
        if (slot.state == .running) slot.cancel(self.runtime.io());
        const incoming_result = slot.incoming.stop(self.runtime.io());
        slot.live.close(self.runtime.io());
        slot.close_webseeds();
        slot.state = .empty;
        slot.waiting_active = false;
        slot.queued_at_add = false;
        self.release_active(slot);
        self.unindex_handle(slot);
        _ = self.torrent_order.remove(handle);
        slot.alert_sink.post(self.runtime.io(), .torrent_removed, .none);
        try incoming_result;
        self.recycle_slot(slot);
    }

    pub fn move_storage(
        self: *Engine,
        handle: u32,
        path: []const u8,
        flags: MoveFlags,
    ) !storage_move.Report {
        const slot = try self.find(handle);
        const io = self.runtime.io();
        const report = self.apply_move(handle, path, flags) catch |err| {
            slot.alert_sink.post_error(io, .storage_moved_failed, err, .none);
            return err;
        };
        slot.alert_sink.post(io, .storage_moved, .none);
        return report;
    }

    fn apply_move(
        self: *Engine,
        handle: u32,
        path: []const u8,
        flags: MoveFlags,
    ) !storage_move.Report {
        const slot = try self.find(handle);
        const io = self.runtime.io();
        try validate_path(path);
        if (self.owns(path)) return error.OverlappingBuffers;
        const torrent = try storage_view(slot);
        slot.reap(io);
        const was_running = slot.state == .running;
        if (was_running) _ = try self.pause(handle);
        slot.live.close(io);
        const report = relocate(io, slot, torrent, path, flags) catch |err| {
            if (was_running) _ = self.resume_transfer(handle) catch {};
            return err;
        };
        slot.set_path(path);
        if (flags == .reset_save_path) forget_verified(slot);
        if (was_running) _ = try self.resume_transfer(handle);
        return report;
    }

    fn relocate(
        io: Io,
        slot: *Slot,
        torrent: torrent_module.Torrent,
        path: []const u8,
        flags: MoveFlags,
    ) !storage_move.Report {
        const storage_flags: storage_move.MoveFlags = switch (flags) {
            .always_replace_files => .always_replace_files,
            .fail_if_exist => .fail_if_exist,
            .dont_replace => .dont_replace,
            .reset_save_path, .reset_save_path_unchecked => return .{},
        };
        return storage_move.move_storage(io, .{
            .torrent = torrent,
            .file_paths = slot.file_mapping(),
            .source_path = slot.path[0..slot.path_length],
            .target_path = path,
            .flags = storage_flags,
            .order = slot.storage_memory.order,
        });
    }

    fn forget_verified(slot: *Slot) void {
        slot.options.verified_pieces = null;
        slot.v2_options.verified_pieces = null;
        slot.seed_verified = null;
        slot.seed_mode = false;
        slot.files_checked = null;
        slot.live.file_records.set(null);
    }

    pub fn rename_file(self: *Engine, handle: u32, index: u32, name: []const u8) !void {
        const slot = try self.find(handle);
        const io = self.runtime.io();
        self.apply_rename(handle, index, name) catch |err| {
            slot.alert_sink.post_error(io, .file_rename_failed, err, .{ .file = index });
            return err;
        };
        slot.alert_sink.post(io, .file_renamed, .{ .file = index });
    }

    fn apply_rename(self: *Engine, handle: u32, index: u32, name: []const u8) !void {
        const slot = try self.find(handle);
        const io = self.runtime.io();
        if (self.owns(name)) return error.OverlappingBuffers;
        try file_paths.validate_path(name);
        const torrent = try storage_view(slot);
        if (index >= torrent.files.len) return error.InvalidFileIndex;
        if (!torrent.multi_file) return self.rename_single(slot, name);
        slot.reap(io);
        const was_running = slot.state == .running;
        if (was_running) _ = try self.pause(handle);
        self.rename_stopped(slot, torrent, index, name) catch |err| {
            if (was_running) _ = self.resume_transfer(handle) catch {};
            return err;
        };
        if (was_running) _ = try self.resume_transfer(handle);
    }

    fn rename_single(self: *Engine, slot: *Slot, name: []const u8) !void {
        const io = self.runtime.io();
        slot.reap(io);
        const was_running = slot.state == .running;
        if (was_running) _ = try self.pause(slot.handle);
        slot.live.close(io);
        files_module.rename_single(io, .{
            .mapping = slot.file_mapping_mut(),
            .path = slot.path[0..slot.path_length],
            .new_path = name,
        }) catch |err| {
            if (was_running) _ = self.resume_transfer(slot.handle) catch {};
            return err;
        };
        if (was_running) _ = try self.resume_transfer(slot.handle);
    }

    fn rename_stopped(
        self: *Engine,
        slot: *Slot,
        torrent: torrent_module.Torrent,
        index: u32,
        name: []const u8,
    ) !void {
        const io = self.runtime.io();
        const rename: files_module.RenameOptions = .{
            .torrent = torrent,
            .mapping = slot.file_mapping_mut(),
            .index = index,
            .new_path = name,
        };
        if (slot.live.storage_ready.load(.acquire) and slot.live.storage == .multi)
            return files_module.rename_file(io, slot.live.storage.multi, rename);
        const storage = files_module.open(io, torrent, .{
            .path = slot.path[0..slot.path_length],
            .file_paths = slot.file_mapping(),
            .resume_existing = true,
            .memory = self.stamp_memory,
        }, &self.stamp_files) catch |err| {
            if (err != error.FileNotFound) return err;
            try slot.file_mapping_mut().validate_candidate(torrent, index, name);
            return slot.file_mapping_mut().set(index, name);
        };
        defer storage.close(io);
        try files_module.rename_file(io, &self.stamp_files, rename);
    }

    pub fn add_web_seed(self: *Engine, handle: u32, request: WebseedRequest) !bool {
        const slot = try self.find(handle);
        const io = self.runtime.io();
        if (slot.mode != .download) return error.InvalidEngineOperation;
        if (self.owns(request.url)) return error.OverlappingBuffers;
        _ = slot.live.metadata_format() catch return error.MetadataNotReady;
        const inserted = try self.slot_webseeds(slot).table.add(io, .{
            .bytes = request.url,
            .kind = request.kind,
            .address = request.address,
        });
        try self.address_web_seeds(slot);
        try self.publish_web_seeds(slot);
        return inserted;
    }

    pub fn remove_web_seed(
        self: *Engine,
        handle: u32,
        url: []const u8,
        kind: WebseedKind,
    ) !void {
        const slot = try self.find(handle);
        if (slot.mode != .download) return error.InvalidEngineOperation;
        try self.slot_webseeds(slot).table.remove(self.runtime.io(), url, kind);
        try self.publish_web_seeds(slot);
    }

    pub fn web_seeds(self: *Engine, handle: u32) !*const webseed_table.Snapshot {
        const slot = try self.find(handle);
        self.slot_webseeds(slot).table.snapshot(self.runtime.io(), &self.webseed_snapshot);
        return &self.webseed_snapshot;
    }

    fn web_seed_address(self: *const Engine, url: []const u8) !?Io.net.IpAddress {
        try webseed_table.validate_source(.{ .bytes = url });
        const parsed = try @import("../webseed/client.zig").url.parse(url);
        const dial = @import("../webseed/dial.zig");
        if (dial.resolution(self.network.proxy_config()) == .deny) return null;
        return parsed.literal orelse dial.deferred(parsed.port);
    }

    fn address_web_seeds(self: *Engine, slot: *Slot) !void {
        const io = self.runtime.io();
        const sources = self.slot_webseeds(slot);
        const table = &sources.table;
        table.snapshot(io, &self.webseed_snapshot);
        for (self.webseed_snapshot.slice()) |*entry| {
            if (entry.address != null) continue;
            const address = try self.web_seed_address(entry.url_bytes()) orelse continue;
            try table.set_address(io, entry.url_bytes(), entry.kind, address);
        }
        _ = try sources.sync(io);
    }

    fn publish_web_seeds(self: *Engine, slot: *Slot) !void {
        const io = self.runtime.io();
        const attached = if (slot.v2) slot.v2_options.webseeds else slot.options.webseeds;
        if (attached != null and !slot.v2) return;
        slot.reap(io);
        const was_running = slot.state == .running;
        if (was_running) _ = try self.pause(slot.handle);
        _ = try self.slot_webseeds(slot).sync(io);
        slot.attach_webseeds();
        if (was_running) _ = try self.resume_transfer(slot.handle);
    }

    fn restore_web_seeds(
        self: *Engine,
        slot: *Slot,
        data: resume_data.ResumeData,
        failure: *?anyerror,
    ) !void {
        const io = self.runtime.io();
        for ([_]WebseedKind{ .url_list, .http_seed }) |kind| {
            const urls = if (kind == .url_list) data.url_seeds else data.http_seeds;
            for (urls) |url| {
                const source: webseed_table.Source = .{ .bytes = url, .kind = kind };
                _ = self.slot_webseeds(slot).table.add(io, source) catch |err| {
                    note_failure(failure, err);
                    continue;
                };
            }
        }
        if (slot.webseeds_ready) try self.address_web_seeds(slot);
    }

    fn adopt_deferred_web_seeds(self: *Engine, slot: *Slot) void {
        if (slot.mode != .download) {
            slot.web_seeds_deferred = false;
            return;
        }
        const waiting = slot.state == .failed and slot.awaiting_peers.load(.acquire);
        if (slot.state != .running and !waiting) return;
        slot.web_seeds_deferred = false;
        const format = slot.live.metadata_format() catch return;
        const torrent = if (format == .v1) slot.live.metadata() catch null else null;
        const source = if (torrent) |value| value.source else null;
        var failure: ?anyerror = null;
        const io = self.runtime.io();
        defer if (failure) |err| slot.alert_sink.post_error(io, .url_seed, err, .none);
        self.automatic_web_seeds(slot, source, &failure) catch |err| {
            note_failure(&failure, err);
            return;
        };
        if (!slot.webseeds_ready or slot.cold.webseeds.catalog.count == 0) return;
        if (!waiting) return self.publish_web_seeds(slot) catch {};
        slot.attach_webseeds();
        self.relaunch_waiting(slot) catch |err| {
            self.fail_slot(slot, err);
        };
    }

    fn automatic_web_seeds(
        self: *Engine,
        slot: *Slot,
        source: ?[]const u8,
        failure: *?anyerror,
    ) !void {
        const io = self.runtime.io();
        const nodes = self.resume_workspace.nodes();
        const listed = if (source) |bytes| webseed_table.metainfo_lists(bytes, nodes) else false;
        const link = slot.cached_magnet;
        const linked = if (link) |magnet| webseed_table.magnet_lists(magnet) else false;
        if (!listed and !linked and !slot.webseeds_ready) return;
        const table = &self.slot_webseeds(slot).table;
        if (source) |bytes| _ = table.add_from_metainfo(io, bytes, nodes) catch |err| {
            note_failure(failure, err);
        };
        if (slot.cached_magnet) |magnet| _ = table.add_from_magnet(io, magnet) catch |err| {
            note_failure(failure, err);
        };
        try self.address_web_seeds(slot);
    }

    pub fn metadata(self: *Engine, handle: u32) !torrent_module.Torrent {
        const slot = try self.find(handle);
        return slot.live.metadata();
    }

    pub fn metadata_v2(self: *Engine, handle: u32) !v2_metainfo.Torrent {
        const slot = try self.find(handle);
        return slot.live.metadata_v2();
    }

    pub fn export_torrent(self: *Engine, handle: u32, output: []u8) ![]const u8 {
        const slot = try self.find(handle);
        if (self.owns(output)) return error.OverlappingBuffers;
        const format = try slot.live.metadata_format();
        if (format == .v1) return torrent_envelope.encode(
            try slot.live.metadata(),
            slot.export_catalog,
            output,
        );
        const torrent = try slot.live.metadata_v2();
        try validate_v2_export(torrent);
        return torrent_envelope.encode_view(.{
            .info = torrent.source[torrent.info.start..torrent.info.end],
            .piece_layers = try torrent.piece_layers_bytes(),
            .catalog = slot.export_catalog,
        }, output);
    }

    pub fn availability(
        self: *Engine,
        handle: u32,
        caller_bits: []u8,
    ) !local_availability.Snapshot {
        const slot = try self.find(handle);
        if (self.owns(caller_bits)) return error.OverlappingBuffers;
        return local_availability.capture(&slot.live, caller_bits);
    }

    pub fn upload_mode(self: *Engine, handle: u32) !bool {
        const slot = try self.find(handle);
        return slot.upload_mode.load(.acquire);
    }

    pub fn set_upload_mode(self: *Engine, handle: u32, enabled: bool) !void {
        const slot = try self.find(handle);
        slot.upload_mode.store(enabled, .release);
    }

    pub fn sequential_download(self: *Engine, handle: u32) !bool {
        const slot = try self.find(handle);
        return slot.live.pieces.sequential_download();
    }

    pub fn set_sequential_download(self: *Engine, handle: u32, enabled: bool) !void {
        const slot = try self.piece_slot(handle);
        slot.live.pieces.set_sequential(enabled);
    }

    fn piece_slot(self: *Engine, handle: u32) !*Slot {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (slot.mode != .download) return error.InvalidEngineOperation;
        return slot;
    }

    pub fn piece_priorities(self: *Engine, handle: u32, output: []u8) ![]const u8 {
        const slot = try self.find(handle);
        if (self.owns(output)) return error.OverlappingBuffers;
        return self.effective_priorities(slot, try piece_layout(slot), output);
    }

    fn effective_priorities(
        self: *Engine,
        slot: *Slot,
        layout: piece_view.Layout,
        output: []u8,
    ) ![]const u8 {
        const count = layout.piece_count();
        if (output.len < count) return error.BufferTooSmall;
        const explicit = try slot.live.pieces.explicit_priorities(self.runtime.io(), output);
        if (explicit.len == count) return explicit;
        const files = try self.file_priority_table(slot, layout);
        return piece_view.derive_priorities(layout, files, output);
    }

    fn file_priority_table(self: *Engine, slot: *Slot, layout: piece_view.Layout) ![]const u8 {
        const count = layout.files_count();
        const output = self.resume_workspace.priorities_buffer();
        if (count > output.len) return error.TooManyFiles;
        if (slot.mode == .download and slot.dynamic_selection) {
            const io = self.runtime.io();
            if (slot.file_policy.copy_priorities(io, output)) |values| {
                if (values.len == count) return values;
            } else |_| {}
        }
        for (output[0..count], 0..) |*priority, index| {
            const selected = slot.live.file_selected(index);
            priority.* = if (selected) piece_controls.priority_default else 0;
        }
        return output[0..count];
    }

    pub fn prioritize_pieces(self: *Engine, handle: u32, priorities: []const u8) !void {
        const slot = try self.piece_slot(handle);
        if (self.owns(priorities)) return error.OverlappingBuffers;
        const layout = try piece_layout(slot);
        if (priorities.len != layout.piece_count()) return error.PiecePriorityCountMismatch;
        try slot.live.pieces.set_priorities(self.runtime.io(), priorities);
    }

    pub fn piece_priority(self: *Engine, handle: u32, piece_index: u32) !u8 {
        const slot = try self.find(handle);
        const layout = try piece_layout(slot);
        try layout.validate_piece(piece_index);
        const table = try self.effective_priorities(slot, layout, &self.piece_scratch);
        return table[piece_index];
    }

    pub fn set_piece_priority(self: *Engine, handle: u32, piece_index: u32, priority: u8) !void {
        if (priority > piece_controls.priority_max) return error.InvalidPiecePriority;
        const slot = try self.piece_slot(handle);
        const layout = try piece_layout(slot);
        try layout.validate_piece(piece_index);
        const table = try self.effective_priorities(slot, layout, &self.piece_scratch);
        self.piece_scratch[piece_index] = priority;
        try slot.live.pieces.set_priorities(self.runtime.io(), table);
    }

    pub fn set_piece_deadline(self: *Engine, handle: u32, deadline: PieceDeadline) !void {
        const slot = try self.piece_slot(handle);
        try (try piece_layout(slot)).validate_piece(deadline.piece_index);
        const io = self.runtime.io();
        const controls = &slot.live.pieces;
        if (piece_controls.has_verified(&slot.live.verified, deadline.piece_index)) {
            if (deadline.alert_when_available) try controls.request_read(io, deadline.piece_index);
            return;
        }
        const now_ms: u64 = @intCast(@max(Io.Clock.awake.now(io).toMilliseconds(), 0));
        try controls.set_deadline(io, .{
            .piece_index = deadline.piece_index,
            .deadline_ms = now_ms +| deadline.deadline_ms,
        }, deadline.alert_when_available);
    }

    pub fn reset_piece_deadline(self: *Engine, handle: u32, piece_index: u32) !void {
        const slot = try self.piece_slot(handle);
        try (try piece_layout(slot)).validate_piece(piece_index);
        _ = try slot.live.pieces.reset_deadline(self.runtime.io(), piece_index);
    }

    pub fn clear_piece_deadlines(self: *Engine, handle: u32) !void {
        const slot = try self.piece_slot(handle);
        try slot.live.pieces.clear_deadlines(self.runtime.io());
    }

    pub fn have_piece(self: *Engine, handle: u32, piece_index: u32) !bool {
        const slot = try self.find(handle);
        return piece_view.have(&slot.live.verified, try piece_layout(slot), piece_index);
    }

    pub fn piece_size(self: *Engine, handle: u32, piece_index: u32) !u64 {
        const slot = try self.find(handle);
        return piece_view.piece_bytes(try piece_layout(slot), piece_index);
    }

    pub fn read_piece(self: *Engine, handle: u32, piece_index: u32) !void {
        const slot = try self.find(handle);
        try (try piece_layout(slot)).validate_piece(piece_index);
        const io = self.runtime.io();
        if (!piece_controls.has_verified(&slot.live.verified, piece_index)) {
            self.alert_queue.post_requested(io, .{
                .kind = .read_piece,
                .handle = handle,
                .error_name = @errorName(error.PieceNotAvailable),
                .payload = .{ .piece_read = .{ .piece = piece_index, .length_bytes = 0 } },
            });
            return;
        }
        try slot.live.pieces.request_read(io, piece_index);
    }

    pub fn read_piece_data(
        self: *Engine,
        handle: u32,
        request: PieceRead,
        output: []u8,
    ) ![]const u8 {
        if (output.len == 0 or output.len > read_bytes_max) return error.InvalidReadLength;
        const slot = try self.find(handle);
        if (self.owns(output)) return error.OverlappingBuffers;
        const layout = try piece_layout(slot);
        const length = try piece_view.piece_bytes(layout, request.piece_index);
        if (request.offset_bytes >= length) return error.InvalidRange;
        const count: usize = @intCast(@min(output.len, length - request.offset_bytes));
        const io = self.runtime.io();
        try slot.live.storage_mutex.lock(io);
        defer slot.live.storage_mutex.unlock(io);
        switch (layout) {
            .v1 => |torrent| {
                const piece_offset = @as(u64, request.piece_index) * torrent.piece_length_bytes;
                return self.read_v1(slot, .{
                    .file_index = 0,
                    .offset_bytes = 0,
                    .length_bytes = count,
                }, .{
                    .offset_bytes = piece_offset + request.offset_bytes,
                    .length_bytes = count,
                }, output);
            },
            .v2 => |torrent| {
                const location = try piece_view.locate_v2(torrent, request.piece_index);
                const requested = try v2_stream.range(
                    torrent,
                    location.file_index,
                    location.offset_bytes + request.offset_bytes,
                    count,
                );
                return v2_stream.read_unselected(
                    io,
                    torrent,
                    &slot.live,
                    requested,
                    output[0..count],
                    &self.read_piece_bytes,
                );
            },
        }
    }

    pub fn file_progress(self: *Engine, handle: u32, output: []u64) ![]const u64 {
        const slot = try self.find(handle);
        if (self.owns(std.mem.sliceAsBytes(output))) return error.OverlappingBuffers;
        return piece_view.file_progress(try piece_layout(slot), &slot.live.verified, output);
    }

    pub fn piece_availability(self: *Engine, handle: u32, output: []u8) !?[]const u8 {
        const slot = try self.find(handle);
        if (self.owns(output)) return error.OverlappingBuffers;
        _ = try piece_layout(slot);
        return slot.live.pieces.copy_availability(self.runtime.io(), output);
    }

    pub fn download_queue(
        self: *Engine,
        handle: u32,
        output: []piece_controls.QueueEntry,
    ) !?[]const piece_controls.QueueEntry {
        const slot = try self.find(handle);
        if (self.owns(std.mem.sliceAsBytes(output))) return error.OverlappingBuffers;
        _ = try piece_layout(slot);
        return slot.live.pieces.copy_queue(self.runtime.io(), output);
    }

    fn apply_piece_controls(self: *Engine, slot: *Slot) !void {
        const controls = &slot.live.pieces;
        const deadlines = try controls.snapshot_deadlines(self.runtime.io());
        const sequential = controls.sequential_download();
        slot.options.sequential = sequential;
        slot.options.piece_deadlines = deadlines;
        if (!slot.v2) return;
        slot.v2_options.sequential = sequential;
        slot.v2_options.piece_deadlines = deadlines;
    }

    fn observe_piece_reads(self: *Engine, slot: *Slot) void {
        const layout = piece_layout(slot) catch return;
        const io = self.runtime.io();
        const verified = &slot.live.verified;
        const ready = slot.live.pieces.take_ready(io, verified, &self.ready_pieces) catch return;
        for (ready) |piece_index| {
            const length = piece_view.piece_bytes(layout, piece_index) catch 0;
            self.alert_queue.post_requested(io, .{
                .kind = .read_piece,
                .handle = slot.handle,
                .payload = .{ .piece_read = .{ .piece = piece_index, .length_bytes = length } },
            });
        }
    }

    pub fn file_policy(self: *Engine, handle: u32) !file_policy_module.Snapshot {
        const slot = try self.policy_slot(handle);
        const policy = slot.file_policy.snapshot(self.runtime.io());
        if (policy.file_count == 0) return error.FilePolicyNotReady;
        return policy;
    }

    pub fn file_policy_tables(
        self: *Engine,
        handle: u32,
        requested: []u8,
        applied: []u8,
    ) !file_policy_module.Snapshot {
        const slot = try self.policy_slot(handle);
        const policy = try slot.file_policy.snapshot_tables(self.runtime.io(), requested, applied);
        if (policy.files_count == 0) return error.FilePolicyNotReady;
        return policy;
    }

    pub fn set_file_priorities(
        self: *Engine,
        handle: u32,
        priorities: []const u8,
        first_last: bool,
    ) !file_policy_module.Snapshot {
        const slot = try self.policy_slot(handle);
        if (slot.state != .running and slot.state != .paused) return error.TransferNotRunning;
        const io = self.runtime.io();
        _ = slot.file_policy.request_files(io, .{
            .files = policy_files(slot),
            .priorities = priorities,
            .first_last = first_last,
        }) catch |err| {
            slot.alert_sink.post_error(io, .file_prio, err, .none);
            return err;
        };
        try self.settle_whole(slot);
        slot.alert_sink.post(io, .file_prio, .none);
        return slot.file_policy.snapshot(io);
    }

    fn policy_slot(self: *Engine, handle: u32) !*Slot {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (slot.mode != .download or !slot.dynamic_selection)
            return error.FilePolicyNotEnabled;
        try self.settle_whole(slot);
        return slot;
    }

    fn settle_whole(self: *Engine, slot: *Slot) !void {
        if (!slot.handed_over()) return;
        if (try slot.live.metadata_format() != .v1) return;
        const torrent = try slot.live.metadata();
        const io = self.runtime.io();
        const verified = whole_bitmap(&self.piece_scratch, torrent.piece_count());
        if (!try self.import_requested_files(slot, torrent, verified)) return;
        const selection = try slot.file_policy.settle_whole(io, .{
            .torrent = torrent,
            .verified = verified,
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
        }) orelse return;
        slot.live.publish_selection(selection.files, selection.set);
    }

    fn import_requested_files(
        self: *Engine,
        slot: *Slot,
        torrent: torrent_module.Torrent,
        verified: []u8,
    ) !bool {
        const io = self.runtime.io();
        const policy = slot.file_policy.snapshot(io);
        if (!policy.pending or policy.applying) return true;
        if (!slot.live.storage_ready.load(.acquire)) return false;
        if (!holds_unselected_data(slot.live.storage)) return true;
        if (!slot.live.storage_mutex.tryLock()) return false;
        defer slot.live.storage_mutex.unlock(io);
        const requested = try slot.file_policy.copy_requested(io, slot.file_policy.scratch_set());
        const deadline_ms = try transfer_deadline.finish_ms(.{
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
            .timeout_ms = slot.options.policy_timeout_ms orelse slot.options.timeout_ms,
        });
        _ = reselection.reselect_set(io, slot.live.storage, torrent, requested, .{
            .verified = verified,
            .piece = &self.read_piece_bytes,
            .stage = &self.reselect_stage,
        }, .{ .deadline_ms = deadline_ms }) catch |err| {
            const update = try slot.file_policy.take_update(io) orelse return err;
            const failure = swarm_module.local_failure(err);
            try slot.file_policy.finalize_failure(io, update.generation, failure);
            return true;
        };
        return true;
    }

    pub fn reserve_range(
        self: *Engine,
        handle: u32,
        options: ReserveRange,
    ) !stream_reservations.Snapshot {
        const slot = try self.policy_slot(handle);
        if (slot.state != .running) return error.TransferNotRunning;
        const geometry = try stream_ranges.prepare(&slot.live, .{
            .file_index = options.file_index,
            .offset_bytes = options.offset_bytes,
            .length_bytes = options.length_bytes,
            .lookahead_bytes = options.lookahead_bytes,
        });
        const io = self.runtime.io();
        const admitted = try slot.file_policy.reserve_range(io, .{
            .geometry = geometry,
            .ttl_ms = options.ttl_ms,
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
        });
        if (!slot.handed_over()) return admitted;
        try self.settle_whole(slot);
        return slot.file_policy.reservation_snapshot(
            io,
            admitted.token,
            Io.Clock.awake.now(io).toMilliseconds(),
        );
    }

    pub fn reservation_snapshot(
        self: *Engine,
        handle: u32,
        token: u64,
    ) !stream_reservations.Snapshot {
        const slot = try self.policy_slot(handle);
        if (slot.state == .failed) {
            if (slot.failure) |failure| return failure;
        }
        const io = self.runtime.io();
        return slot.file_policy.reservation_snapshot(
            io,
            token,
            Io.Clock.awake.now(io).toMilliseconds(),
        );
    }

    pub fn release_range(self: *Engine, handle: u32, token: u64) !bool {
        const slot = try self.policy_slot(handle);
        const released = try slot.file_policy.release_range(self.runtime.io(), token);
        try self.settle_whole(slot);
        return released;
    }

    pub fn request_read_fence(
        self: *Engine,
        handle: u32,
        token: u64,
    ) !stream_fences.Snapshot {
        const slot = try self.policy_slot(handle);
        if (slot.state != .running) return error.TransferNotRunning;
        const io = self.runtime.io();
        const requested = try slot.file_policy.request_read_fence(
            io,
            token,
            Io.Clock.awake.now(io).toMilliseconds(),
        );
        if (!slot.handed_over()) return requested;
        try self.settle_whole(slot);
        return slot.file_policy.fence_snapshot(
            io,
            requested.ticket,
            Io.Clock.awake.now(io).toMilliseconds(),
        );
    }

    pub fn read_fence(self: *Engine, handle: u32, ticket: u64) !stream_fences.Snapshot {
        const slot = try self.policy_slot(handle);
        if (slot.state == .failed) {
            if (slot.failure) |failure| return failure;
        }
        const io = self.runtime.io();
        return slot.file_policy.fence_snapshot(io, ticket, Io.Clock.awake.now(io).toMilliseconds());
    }

    pub fn prioritize(self: *Engine, handle: u32, range: FileRange) !void {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (slot.state != .running or slot.mode != .download) return error.TransferNotRunning;
        if (slot.done_after_flush.load(.acquire)) return error.TransferNotRunning;
        if (try slot.live.metadata_format() == .v2) return v2_stream.prioritize(
            &slot.live,
            try slot.live.metadata_v2(),
            range.file_index,
            range.offset_bytes,
            range.length_bytes,
        );
        try slot.live.prioritize(range.file_index, range.offset_bytes, range.length_bytes);
    }

    pub fn read(self: *Engine, handle: u32, range: FileRange, output: []u8) ![]const u8 {
        if (range.length_bytes == 0 or range.length_bytes > read_bytes_max or
            range.length_bytes > output.len) return error.InvalidReadLength;
        const slot = try self.find(handle);
        try slot.live.storage_mutex.lock(self.runtime.io());
        defer slot.live.storage_mutex.unlock(self.runtime.io());
        try self.reopen_paused_storage(slot);
        if (try slot.live.metadata_format() == .v2) return self.read_v2(slot, range, output);
        const global = try slot.live.range(
            range.file_index,
            range.offset_bytes,
            range.length_bytes,
        );
        return self.read_v1(slot, range, global, output);
    }

    pub fn read_reserved(
        self: *Engine,
        handle: u32,
        options: ReservedRead,
        output: []u8,
    ) ![]const u8 {
        if (options.length_bytes == 0 or options.length_bytes > read_bytes_max or
            options.length_bytes > output.len) return error.InvalidReadLength;
        const slot = try self.policy_slot(handle);
        if (slot.state != .running) return error.TransferNotRunning;
        const io = self.runtime.io();
        try slot.live.storage_mutex.lock(io);
        defer slot.live.storage_mutex.unlock(io);
        const file_index = try slot.file_policy.validate_reserved_read(io, .{
            .reservation = options.reservation,
            .fence = options.fence,
            .offset_bytes = options.offset_bytes,
            .length_bytes = options.length_bytes,
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
        });
        if (try slot.live.metadata_format() == .v2) {
            const torrent = try slot.live.metadata_v2();
            const requested = try v2_stream.range(
                torrent,
                file_index,
                options.offset_bytes,
                options.length_bytes,
            );
            return v2_stream.read_unselected(
                io,
                torrent,
                &slot.live,
                requested,
                output,
                &self.read_piece_bytes,
            );
        }
        const global = try stream_module.range_for_file(
            try slot.live.metadata(),
            file_index,
            options.offset_bytes,
            options.length_bytes,
        );
        return self.read_v1(slot, .{
            .file_index = file_index,
            .offset_bytes = options.offset_bytes,
            .length_bytes = options.length_bytes,
        }, global, output);
    }

    fn reopen_paused_storage(self: *Engine, slot: *Slot) !void {
        if (slot.live.storage_ready.load(.acquire)) return;
        if (slot.state != .paused or slot.future != null) return;
        if (slot.mode != .seed and !slot.auto_seed_done()) return;
        _ = try slot.live.metadata_format();
        try self.ensure_active(slot);
        try slot.reopen_seed_storage(self.runtime.io());
    }

    fn read_v1(
        self: *Engine,
        slot: *Slot,
        range: FileRange,
        global: stream_module.Range,
        output: []u8,
    ) ![]const u8 {
        const torrent = try slot.live.metadata();
        try slot.live.range_verified(global);
        if (!slot.live.storage_ready.load(.acquire)) return error.StorageNotReady;
        const io = self.runtime.io();
        const read_finish_ms = try transfer_deadline.finish_ms(.{
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
            .timeout_ms = 30000,
        });
        var copied: usize = 0;
        while (copied < range.length_bytes) {
            const position = global.offset_bytes + copied;
            const index: u32 = @intCast(position / torrent.piece_length_bytes);
            const info = try piece_module.info(torrent, index);
            const offset = @as(u64, index) * torrent.piece_length_bytes;
            const begin: usize = @intCast(position - offset);
            const count = @min(info.length_bytes - begin, range.length_bytes - copied);
            const target = output[copied..][0..count];
            if (try read_trusted_unchanged(slot, io, torrent, .{
                .piece_index = index,
                .begin_bytes = @intCast(begin),
                .length_bytes = @intCast(count),
            }, target)) {
                copied += count;
                continue;
            }
            if (info.length_bytes > self.read_piece_bytes.len) {
                _ = try verified_piece.capture(io, slot.live.storage, torrent, .{
                    .piece_index = index,
                    .begin_bytes = @intCast(begin),
                    .length_bytes = @intCast(count),
                }, target, self.read_piece_bytes[0..16384], read_finish_ms);
            } else {
                const piece = self.read_piece_bytes[0..info.length_bytes];
                if (try slot.live.storage.read(io, piece, offset) != piece.len) {
                    return error.FileLengthMismatch;
                }
                try piece_module.verify(info, piece);
                @memcpy(target, piece[begin..][0..count]);
            }
            copied += count;
        }
        return output[0..copied];
    }

    fn read_trusted_unchanged(
        slot: *const Slot,
        io: Io,
        torrent: torrent_module.Torrent,
        range: verified_piece.Range,
        output: []u8,
    ) !bool {
        const piece_start = @as(u64, range.piece_index) * torrent.piece_length_bytes;
        const span: verified_piece.SourceSpan = .{
            .start_bytes = piece_start + range.begin_bytes,
            .length_bytes = range.length_bytes,
        };
        if (!try piece_known_verified(slot, span.start_bytes, range.length_bytes)) return false;
        try read_trusted_span(io, slot.live.storage, torrent, range, output);
        return verified_piece.unchanged_since(io, slot.live.storage, slot.read_trust_epoch, span);
    }

    fn trust_epoch_now(io: Io) Io.Timestamp {
        const now = Io.Clock.real.now(io);
        return .fromNanoseconds(now.nanoseconds - seed_mode_module.source_change_margin_ns);
    }

    fn piece_known_verified(slot: *const Slot, position: u64, count: usize) !bool {
        slot.live.range_verified(.{ .offset_bytes = position, .length_bytes = count }) catch |err|
            switch (err) {
                error.RangeNotReady => return false,
                else => return err,
            };
        return true;
    }

    fn read_trusted_span(
        io: Io,
        storage: files_module.Storage,
        torrent: torrent_module.Torrent,
        range: verified_piece.Range,
        output: []u8,
    ) !void {
        std.debug.assert(output.len == range.length_bytes);
        var done: u32 = 0;
        while (done < range.length_bytes) {
            const chunk: u32 = @min(range.length_bytes - done, verified_piece.range_bytes_max);
            _ = try verified_piece.read_trusted(io, storage, torrent, .{
                .piece_index = range.piece_index,
                .begin_bytes = range.begin_bytes + done,
                .length_bytes = chunk,
            }, output[done..][0..chunk]);
            done += chunk;
        }
    }

    fn read_v2(self: *Engine, slot: *Slot, range: FileRange, output: []u8) ![]const u8 {
        const torrent = try slot.live.metadata_v2();
        const requested = try v2_stream.range_selected(
            torrent,
            &slot.live,
            range.file_index,
            range.offset_bytes,
            range.length_bytes,
        );
        return v2_stream.read(
            self.runtime.io(),
            torrent,
            &slot.live,
            requested,
            output,
            &self.read_piece_bytes,
        );
    }

    pub fn pop_alerts(self: *Engine, output: []alerts.Alert) !alerts.PopResult {
        if (!self.initialized) return error.EngineClosed;
        if (self.owns(std.mem.sliceAsBytes(output)))
            return error.OverlappingBuffers;
        self.observe_on_call();
        return self.alert_queue.pop(self.runtime.io(), output);
    }

    pub fn peer_info(
        self: *Engine,
        handle: u32,
        output: []peer_stats.Info,
    ) ![]peer_stats.Info {
        const slot = try self.find(handle);
        if (self.owns(std.mem.sliceAsBytes(output)))
            return error.OverlappingBuffers;
        const io = self.runtime.io();
        return slot.peers.snapshot(io, Io.Clock.awake.now(io).toMilliseconds(), output);
    }

    pub fn torrent_status(self: *Engine, handle: u32) !TorrentStatus {
        _ = try self.find(handle);
        self.observe_on_call();
        const slot = try self.find(handle);
        const snapshot_value = try self.read_snapshot(handle);
        return self.status_of(slot, snapshot_value);
    }

    fn status_of(self: *Engine, slot: *Slot, value: Snapshot) TorrentStatus {
        const io = self.runtime.io();
        const ready = if (slot.live.metadata_format()) |_| true else |_| false;
        const seed_partial = slot.seed_partial.load(.acquire);
        const check_queued = self.check_queue.find(slot.handle) != null;
        const unchecked = seed_unchecked(slot, value.progress.phase);
        const finished = !check_queued and finished_with(slot, value, unchecked);
        const counts = slot.peers.counts(io);
        const swarm = slot.peers.swarm_snapshot(io);
        const scrape = value.network.tracker.swarm;
        const uploaded_all = slot.totals.uploaded_bytes +| value.network.uploaded_bytes;
        const downloaded_all = slot.totals.downloaded_bytes +| value.network.received_bytes;
        const wanted = value.wanted.total_bytes;
        return .{
            .handle = slot.handle,
            .state = torrent_state(slot, value, .{
                .ready = ready,
                .check_queued = check_queued,
                .seed_partial = seed_partial,
                .seed_unchecked = unchecked,
            }),
            .paused = value.state == .paused,
            .auto_managed = slot.auto_managed,
            .finished = finished,
            .seeding = finished and slot.state == .running,
            .has_metadata = ready,
            .seed_limit_reached = slot.seed_limit_reached,
            .error_name = value.error_name,
            .progress_ppm = if (wanted == 0) @as(u32, if (finished) 1_000_000 else 0) else @intCast(
                value.wanted.done_bytes * 1_000_000 / wanted,
            ),
            .piece_count = piece_total(slot),
            .pieces_verified = pieces_verified(slot),
            .pieces_checked = slot.live.pieces_checked.load(.acquire),
            .total_wanted_bytes = wanted,
            .total_wanted_done_bytes = value.wanted.done_bytes,
            .download_rate_bytes_s = slot.watch.rates.download_bytes_s,
            .upload_rate_bytes_s = slot.watch.rates.upload_bytes_s,
            .total_download_bytes = value.network.received_bytes,
            .total_upload_bytes = value.network.uploaded_bytes,
            .all_time_download_bytes = downloaded_all,
            .all_time_upload_bytes = uploaded_all,
            .num_peers = @max(counts.peers, value.network.active_connections),
            .num_seeds = counts.seeds,
            .num_complete = if (scrape) |swarm_value| saturate_i32(swarm_value.complete) else -1,
            .num_incomplete = if (scrape) |swarm_value|
                saturate_i32(swarm_value.incomplete)
            else
                -1,
            .distributed_full_copies = if (finished) -1 else swarm.distributed_full_copies,
            .distributed_fraction_ppm = if (finished) 0 else swarm.distributed_fraction_ppm,
            .next_announce_s = next_announce_s(io, slot),
            .ratio_ppm = share_ratio_ppm(uploaded_all, @max(downloaded_all, wanted)),
            .active_time_s = slot.totals.active_time_s,
            .seeding_time_s = slot.totals.seeding_time_s,
            .added_time_s = slot.totals.added_time_s,
            .completed_time_s = slot.totals.completed_time_s,
            .queue_position = self.queue_position(slot),
        };
    }

    pub fn trackers(
        self: *Engine,
        handle: u32,
        output: *[tracker_list_max]TrackerEntry,
    ) ![]TrackerEntry {
        const slot = try self.find(handle);
        const io = self.runtime.io();
        const published = slot.tracker_board.read(io, output[0..tracker_status.records_max]);
        var count = published.len;
        const catalog = &slot.export_catalog;
        for (catalog.entries[0..catalog.len]) |entry| {
            if (count == output.len) break;
            if (tracker_listed(output[0..count], entry.url)) continue;
            output[count] = unannounced_tracker(entry, slot.tls_roots);
            output[count].status.url = output[count].url_text();
            count += 1;
        }
        const primary_v2 = primary_announces_v2(slot);
        for (output[0..count]) |*entry| entry.info_hash_v2 = primary_v2;
        for (slot.mirror_board.read_bounded(io, output[count..])) |*entry| {
            entry.info_hash_v2 = !primary_v2;
            count += 1;
        }
        return output[0..count];
    }

    pub fn scrape_tracker(self: *Engine, handle: u32, tracker_index: ?u8) !void {
        const slot = try self.find(handle);
        slot.reap(self.runtime.io());
        if (slot.state != .running and slot.state != .complete) return error.TransferNotRunning;
        try slot.seed_monitor.tracker.request_scrape(self.runtime.io(), tracker_index);
    }

    pub fn add_tracker(self: *Engine, handle: u32, url: []const u8, tier: u8) !bool {
        const slot = try self.find(handle);
        if (self.owns(url)) return error.OverlappingBuffers;
        const catalog = &slot.export_catalog;
        if (catalog.contains(url)) return false;
        if (!catalog.fits(url)) return error.TooManyTrackers;
        const placed = catalog_tier(catalog, tier);
        const stored = try slot.tracker_board.add(self.runtime.io(), url, placed);
        _ = slot.mirror_board.add(self.runtime.io(), url, placed) catch {};
        insert_catalog(catalog, stored, placed);
        slot.seed_monitor.tracker.notify_board(self.runtime.io());
        return true;
    }

    pub fn replace_trackers(self: *Engine, handle: u32, entries: []const TrackerEdit) !void {
        const slot = try self.find(handle);
        for (entries) |entry| if (self.owns(entry.url)) return error.OverlappingBuffers;
        const ordered = try tracker_tiers.Catalog.from_requested(entries);
        const placed = ordered.entries[0..ordered.len];
        var stored: [tracker_status.records_max]TrackerEdit = undefined;
        const kept = try slot.tracker_board.replace(self.runtime.io(), placed, &stored);
        var mirrored: [tracker_status.records_max]TrackerEdit = undefined;
        _ = slot.mirror_board.replace(self.runtime.io(), placed, &mirrored) catch {};
        slot.export_catalog = .{};
        for (kept) |entry| insert_catalog(&slot.export_catalog, entry.url, entry.tier);
        slot.seed_monitor.tracker.notify_board(self.runtime.io());
    }

    pub fn tracker_text(
        self: *Engine,
        handle: u32,
        tracker_index: u8,
        url_output: []u8,
        message_output: []u8,
    ) ?TrackerText {
        const slot = self.find(handle) catch return null;
        return slot.tracker_board.lookup(
            self.runtime.io(),
            tracker_index,
            url_output,
            message_output,
        );
    }

    pub fn similar_torrents(
        self: *Engine,
        handle: u32,
        output: *[transfers_capacity_max]SimilarTorrent,
    ) ![]SimilarTorrent {
        const slot = try self.find(handle);
        const subject = local_data.of(try known_metadata(slot));
        const known = self.tables.similar_known;
        const handles = self.tables.similar_handles;
        var count: usize = 0;
        for (self.slots) |*other| {
            if (other.state == .empty or other == slot) continue;
            if (count == known.len) break;
            const torrent = known_metadata(other) catch continue;
            known[count] = local_data.of(torrent);
            handles[count] = other.handle;
            count += 1;
        }
        const matched = try local_data.matches(subject, known[0..count], self.tables.similar_found);
        for (matched, output[0..matched.len]) |match, *entry| {
            entry.* = .{ .handle = handles[match.index], .reason = match.reason };
        }
        return output[0..matched.len];
    }

    fn queue_position(self: *const Engine, slot: *const Slot) i32 {
        const position = self.torrent_order.position(slot.handle) orelse return -1;
        return @intCast(position);
    }

    pub fn session_stats(self: *Engine) !SessionStats {
        if (!self.initialized) return error.EngineClosed;
        self.observe_on_call();
        const io = self.runtime.io();
        var stats: SessionStats = .{};
        for (self.slots) |*slot| {
            if (slot.state == .empty) continue;
            const value = self.read_snapshot(slot.handle) catch continue;
            self.count_torrent(&stats, slot, value);
        }
        const totals = self.alert_queue.counters(io);
        stats.alerts_posted = totals.posted;
        stats.alerts_dropped = totals.dropped;
        stats.alerts_queued = totals.queued;
        stats.ip_filter_denied = self.ip_filter.snapshot(io).denied_checks;
        const listener = self.incoming_tcp.snapshot(io);
        stats.incoming_connections +|= listener.accepted;
        stats.has_incoming_connections = @intFromBool(stats.incoming_connections != 0);
        if (self.dht.snapshot(io)) |status| count_dht(&stats, status) else |_| {}
        const now_ms = Io.Clock.awake.now(io).toMilliseconds();
        stats.uptime_ms = @intCast(@max(now_ms - self.opened_ms, 0));
        stats.num_piece_passed = self.alert_queue.total(.piece_finished);
        stats.num_piece_failed = self.alert_queue.total(.hash_failed);
        stats.num_banned_peers = self.alert_queue.total(.peer_ban);
        stats.disconnected_peers = self.alert_queue.total(.peer_disconnected);
        return stats;
    }

    pub fn post_session_stats(self: *Engine) !void {
        const stats = try self.session_stats();
        var values: [session_counters_count]u64 = undefined;
        inline for (@typeInfo(SessionStats).@"struct".field_names, 0..) |name, index|
            values[index] = @field(stats, name);
        self.alert_queue.post_counters(self.runtime.io(), &values);
    }

    pub fn alert_counters(
        self: *Engine,
        reference: alerts.CounterRef,
        output: []u64,
    ) ?[]const u64 {
        return self.alert_queue.counters_of(self.runtime.io(), reference, output);
    }

    pub fn post_dht_stats(self: *Engine) !void {
        if (!self.initialized) return error.EngineClosed;
        const io = self.runtime.io();
        const stats: alerts.DhtStats = if (self.dht.snapshot(io)) |status|
            dht_stats_of(status)
        else |_|
            .{};
        self.alert_queue.post_requested(io, .{ .kind = .dht_stats, .payload = .{ .dht = stats } });
    }

    pub fn post_torrent_updates(self: *Engine) !u32 {
        if (!self.initialized) return error.EngineClosed;
        self.observe_on_call();
        const io = self.runtime.io();
        var posted: u32 = 0;
        for (self.slots) |*slot| {
            if (slot.state == .empty) continue;
            const value = self.read_snapshot(slot.handle) catch continue;
            const status = self.status_of(slot, value);
            const update = status_update(status);
            if (slot.posted_update) |previous| if (std.meta.eql(previous, update)) continue;
            slot.posted_update = update;
            self.alert_queue.post_requested(io, .{
                .kind = .state_update,
                .handle = slot.handle,
                .error_name = status.error_name,
                .payload = .{ .status = update },
            });
            posted += 1;
        }
        return posted;
    }

    fn count_torrent(self: *Engine, stats: *SessionStats, slot: *Slot, value: Snapshot) void {
        const counts = slot.peers.counts(self.runtime.io());
        const network = value.network;
        stats.sent_payload_bytes +|= network.uploaded_bytes;
        stats.recv_payload_bytes +|= network.received_bytes;
        stats.upload_rate_bytes_s +|= slot.watch.rates.upload_bytes_s;
        stats.download_rate_bytes_s +|= slot.watch.rates.download_bytes_s;
        stats.num_peers_connected +|= @max(counts.peers, network.active_connections);
        stats.num_tcp_peers +|= counts.tcp;
        stats.num_utp_peers +|= counts.utp;
        stats.num_ssl_peers +|= counts.ssl;
        stats.num_i2p_peers +|= counts.i2p;
        stats.num_peers_down_interested +|= counts.down_interested;
        stats.num_peers_up_interested +|= counts.up_interested;
        stats.num_peers_up_unchoked +|= counts.up_unchoked;
        stats.num_peers_down_unchoked +|= counts.down_unchoked;
        stats.num_have_pieces +|= pieces_verified(slot);
        stats.num_total_pieces_added +|= piece_total(slot);
        stats.error_peers +|= network.peer_errors;
        stats.incoming_connections +|= network.connections_accepted;
        stats.tracker_announces +|= network.tracker.announces;
        stats.tracker_failures +|= network.tracker.failures;
        const finished = takes_seed_place(slot, value);
        if (value.state == .failed) {
            stats.num_error_torrents += 1;
        } else if (value.progress.phase == .verifying or
            self.check_queue.find(slot.handle) != null)
        {
            stats.num_checking_torrents += 1;
        } else if (incomplete_seed_stopped(slot)) {
            stats.num_stopped_torrents += 1;
        } else if (value.state == .paused and (slot.auto_managed or slot.waiting_active)) {
            if (finished) stats.num_queued_seeding_torrents += 1 else {
                stats.num_queued_download_torrents += 1;
            }
        } else if (value.state != .running) {
            stats.num_stopped_torrents += 1;
        } else if (finished) {
            stats.num_seeding_torrents += 1;
        } else stats.num_downloading_torrents += 1;
    }

    pub fn queue_control(self: *Engine, handle: u32, command: QueueCommand) !QueueStatus {
        const slot = try self.find(handle);
        switch (command) {
            .status => {},
            .set_auto_managed => |enabled| {
                slot.auto_managed = enabled;
                slot.seed_limit_reached = false;
                if (enabled) self.request_queue_update();
                if (!enabled) self.apply_announces(slot, .{});
            },
            .move => |direction| {
                if (try self.torrent_order.move(handle, direction)) self.request_queue_update();
            },
        }
        return .{
            .handle = handle,
            .auto_managed = slot.auto_managed,
            .queue_position = self.queue_position(slot),
            .seed_limit_reached = slot.seed_limit_reached,
        };
    }

    fn observe(self: *Engine) void {
        if (!self.initialized) return;
        const now_ms = Io.Clock.awake.now(self.runtime.io()).toMilliseconds();
        for (self.slots) |*slot| {
            if (slot.state == .empty) continue;
            self.observe_slot(slot, now_ms);
        }
        self.observe_session();
        if (self.queue_due(now_ms)) self.manage_queue(now_ms);
        self.apply_local_trackers();
    }

    fn observe_slot(self: *Engine, slot: *Slot, now_ms: i64) void {
        const io = self.runtime.io();
        const value = self.read_snapshot(slot.handle) catch return;
        const seed_partial = slot.seed_partial.load(.acquire);
        const check_queued = self.check_queue.find(slot.handle) != null;
        const unchecked = seed_unchecked(slot, value.progress.phase);
        const finished = !check_queued and finished_with(slot, value, unchecked);
        account_time(slot, finished, now_ms);
        const ready = if (slot.live.metadata_format()) |_| true else |_| false;
        if (ready and slot.web_seeds_deferred) self.adopt_deferred_web_seeds(slot);
        const phase = value.progress.phase;
        const announce = slot.mode == .download and phase != .discovering and
            phase != .verifying;
        const limits: transfer_rates.Limits = if (slot.live.rate_scope) |scope|
            self.rates.get_limits(io, scope.index) catch .{}
        else
            .{};
        slot.watch.observe(io, &slot.alert_sink, .{
            .now_ms = now_ms,
            .state = torrent_state(slot, value, .{
                .ready = ready,
                .check_queued = check_queued,
                .seed_partial = seed_partial,
                .seed_unchecked = unchecked,
            }),
            .finished = finished,
            .failed = value.state == .failed,
            .error_name = value.error_name,
            .metadata_ready = ready,
            .announce_pieces = announce,
            .verified = &slot.live.verified,
            .piece_count = piece_total(slot),
            .tracker = tracker_counters(value.network),
            .tracker_direct = slot.seed_monitor.tracker.alert_sink != null,
            .pieces_direct = slot.live.alert_sink != null,
            .direct_alerts_pending = slot.live.direct_alerts_in_flight.load(.acquire) != 0,
            .metadata_alerted = &slot.live.metadata_alerted,
            .failure_direct = slot.failure_alerted.load(.acquire),
            .uploaded_bytes = value.network.uploaded_bytes,
            .downloaded_bytes = value.network.received_bytes,
            .download_limit_bytes_s = limits.download_limit_bytes_s,
            .upload_limit_bytes_s = limits.upload_limit_bytes_s,
        }, self.file_spans_of(slot));
        self.observe_piece_reads(slot);
        self.attach_pending_rtc(slot);
        self.reinject_magnet_peers(slot, now_ms);
        self.redial_manual_peers(slot, now_ms);
        self.retry_awaiting_peers(slot, now_ms);
        if (finished and !slot.finished_seen) _ = self.torrent_order.remove(slot.handle);
        slot.finished_seen = finished;
        slot.first_check_due = slot.first_check_due and seed_checking(slot);
        track_activity(slot, io, value);
        self.apply_resume_priorities(slot);
        self.sync_dht(slot, value);
    }

    fn file_spans_of(self: *Engine, slot: *const Slot) []const alerts.FileSpan {
        const format = slot.live.metadata_format() catch return &.{};
        if (format == .v2) {
            const torrent = slot.live.metadata_v2() catch return &.{};
            const count = @min(torrent.files.len, self.file_spans.len);
            for (torrent.files[0..count], 0..) |file, index| self.file_spans[index] = .{
                .first_piece = file.piece_start,
                .end_piece = file.piece_start +| file.piece_count,
            };
            return self.file_spans[0..count];
        }
        const torrent = slot.live.metadata() catch return &.{};
        const count = @min(torrent.files.len, self.file_spans.len);
        const piece_bytes = @max(torrent.piece_length_bytes, 1);
        var offset_bytes: u64 = 0;
        for (torrent.files[0..count], 0..) |file, index| {
            const end_bytes = offset_bytes +| file.length_bytes;
            self.file_spans[index] = .{
                .first_piece = clamp_piece(offset_bytes / piece_bytes),
                .end_piece = if (file.length_bytes == 0)
                    clamp_piece(offset_bytes / piece_bytes)
                else
                    clamp_piece(std.math.divCeil(u64, end_bytes, piece_bytes) catch 0),
            };
            offset_bytes = end_bytes;
        }
        return self.file_spans[0..count];
    }

    fn observe_session(self: *Engine) void {
        const io = self.runtime.io();
        var current: alerts.SessionObservation = .{};
        if (self.dht.snapshot(io)) |status| {
            current.dht_contacts = @as(u32, status.ip4.contacts_len) + status.ip6.contacts_len;
        } else |_| {}
        self.publish_dht_external();
        const filter = self.ip_filter.snapshot(io);
        current.ip_denied = filter.denied_checks;
        current.port_denied = filter.denied_ports;
        current.external_ip = self.external_address.address(io, .ipv4, 0) catch null;
        if (current.external_ip == null)
            current.external_ip = self.external_address.address(io, .ipv6, 0) catch null;
        current.portmap = self.portmap_state();
        if (self.incoming_tcp.snapshot(io).failure) |failure|
            current.listen_failure = @errorName(failure);
        self.observe_service_failures(&current);
        self.session_watch.observe(io, &.{ .queue = &self.alert_queue }, current);
    }

    fn observe_service_failures(self: *Engine, current: *alerts.SessionObservation) void {
        const io = self.runtime.io();
        if (self.lsd.snapshot(io).failure) |failure| current.lsd_failure = @errorName(failure);
        if (self.i2p.snapshot(io).failure) |failure| current.i2p_failure = @errorName(failure);
        current.proxy_utp = self.utp_relay.snapshot(io).association;
        current.proxy_dht = self.dht_relay.snapshot(io).association;
        if (self.utp_ingress.shared_multiplexer()) |multiplexer|
            current.udp_errors = multiplexer.snapshot(io).network_errors;
    }

    fn portmap_state(self: *Engine) alerts.PortmapState {
        const io = self.runtime.io();
        var state: alerts.PortmapState = .{};
        const ports = self.port_mapping.snapshot(io) catch port_mapping.Snapshot{};
        const transports = [_]alerts.PortmapTransport{ .natpmp, .pcp, .upnp };
        for (ports.providers, transports) |provider, transport| {
            const slot = @backingInt(transport);
            for (provider.mappings, 0..) |mapping, protocol| if (mapping) |value| {
                state.external_ports[slot][protocol] = value.external_port;
            };
            if (provider.failure) |failure| state.failures[slot] = @errorName(failure);
        }
        for (ports.ipv6.mappings, 0..) |mapping, protocol| if (mapping) |value| {
            state.ipv6_external_ports[protocol] = value.external_port;
        };
        if (ports.ipv6.failure) |failure| state.ipv6_failure = @errorName(failure);
        state.external_address6 = ports.external_address6;
        const natpmp = self.natpmp.snapshot(io);
        for (natpmp.mappings, 0..) |mapping, protocol| if (mapping) |value| {
            state.external_ports[0][protocol] = value.external_port;
        };
        if (natpmp.failure) |failure| state.failures[0] = @errorName(failure);
        return state;
    }

    fn manage_queue(self: *Engine, now_ms: i64) void {
        const candidates = self.tables.queue_candidates;
        const owners = self.tables.queue_slots;
        var count: usize = 0;
        const settings = &self.network.queue;
        const positions = self.index_queue_positions();
        for (self.slots, 0..) |*slot, slot_index| {
            if (!slot.auto_managed or (slot.state != .running and slot.state != .paused)) continue;
            if (self.check_holds(slot) or incomplete_seed_stopped(slot)) continue;
            const value = self.read_snapshot(slot.handle) catch continue;
            const finished = takes_seed_place(slot, value);
            slot.seed_limit_reached = finished and torrent_queue.seed_limit_reached(settings, .{
                .uploaded_bytes = slot.totals.uploaded_bytes +| value.network.uploaded_bytes,
                .downloaded_bytes = slot.totals.downloaded_bytes +| value.network.received_bytes,
                .total_bytes = value.wanted.total_bytes,
                .active_time_s = slot.totals.active_time_s,
                .seeding_time_s = slot.totals.seeding_time_s,
            });
            candidates[count] = .{
                .handle = slot.handle,
                .auto_managed = true,
                .running = value.state == .running,
                .finished = finished,
                .failed = value.state == .failed,
                .queue_position = positions[slot_index],
                .started_s = @divTrunc(slot.started_ms, 1000),
                .download_rate_bytes_s = slot.watch.rates.download_bytes_s,
                .upload_rate_bytes_s = slot.watch.rates.upload_bytes_s,
                .seed_limit_reached = slot.seed_limit_reached,
                .unchecked = slot.first_check_due or seed_check_running(slot),
            };
            owners[count] = @intCast(slot_index);
            count += 1;
        }
        const decisions = self.tables.queue_decisions[0..count];
        _ = torrent_queue.plan_with_order(settings, .{
            .candidates = candidates[0..count],
            .decisions = decisions,
            .order = self.tables.queue_order[0..count],
        }, @divTrunc(now_ms, 1000));
        for (owners[0..count], decisions) |slot_index, decision|
            if (decision == .stop) self.apply_queue(&self.slots[slot_index], decision);
        for (owners[0..count], decisions) |slot_index, decision|
            if (decision != .stop) self.apply_queue(&self.slots[slot_index], decision);
        const rotation: IdleRotation = .{
            .candidates = candidates[0..count],
            .owners = owners[0..count],
            .decisions = decisions,
            .now_s = @divTrunc(now_ms, 1000),
        };
        self.rotate_idle_seeds(rotation);
        self.start_waiting(rotation);
        self.finish_queue_round(owners[0..count], now_ms);
    }

    fn index_queue_positions(self: *Engine) []const i32 {
        const positions = self.tables.queue_positions[0..self.slots.len];
        @memset(positions, -1);
        for (self.torrent_order.handles(), 0..) |handle, position| {
            const slot = self.find(handle) catch continue;
            positions[self.slot_owner(slot) - 1] = @intCast(position);
        }
        return positions;
    }

    fn queue_due(self: *Engine, now_ms: i64) bool {
        if (self.ticker == null or self.queue_dirty or self.queue_starved) return true;
        if (now_ms >= self.queue_next_ms) return true;
        return self.queue_signature != self.queue_fingerprint();
    }

    fn queue_fingerprint(self: *const Engine) u64 {
        var hasher = std.hash.Wyhash.init(0);
        for (self.slots) |*slot| {
            if (slot.state == .empty) continue;
            std.hash.autoHash(&hasher, slot.handle);
            std.hash.autoHash(&hasher, slot.state);
            std.hash.autoHash(&hasher, slot.auto_managed);
            std.hash.autoHash(&hasher, slot.finished_seen);
            std.hash.autoHash(&hasher, slot.active != null);
            std.hash.autoHash(&hasher, slot.waiting_active);
            std.hash.autoHash(&hasher, slot.first_check_due);
        }
        return hasher.final();
    }

    fn finish_queue_round(self: *Engine, owners: []const u32, now_ms: i64) void {
        const count = owners.len;
        torrent_queue.assign_announces(&self.network.admission, .{
            .candidates = self.tables.queue_candidates[0..count],
            .decisions = self.tables.queue_decisions[0..count],
            .order = self.tables.queue_order[0..count],
            .output = self.tables.queue_announces[0..count],
        });
        var starved = false;
        for (owners, self.tables.queue_decisions[0..count], self.tables.queue_announces[0..count]) |
            slot_index,
            decision,
            announces,
        | {
            const slot = &self.slots[slot_index];
            if (decision == .start and slot.state == .paused) starved = true;
            self.apply_announces(slot, announces);
        }
        self.queue_starved = starved;
        self.queue_next_ms = now_ms +| self.network.admission.interval_ms();
        self.queue_signature = self.queue_fingerprint();
    }

    fn apply_announces(self: *Engine, slot: *Slot, announces: torrent_queue.Announces) void {
        const io = self.runtime.io();
        const previous = slot.announces;
        slot.announces = announces;
        slot.tracker_admitted.store(announces.tracker, .release);
        if (previous.lsd and !announces.lsd) _ = self.lsd.unsubscribe(io, slot.handle);
        if (!previous.lsd and announces.lsd and slot.state == .running)
            self.subscribe_lsd(slot) catch {};
    }

    const IdleRotation = struct {
        candidates: []const torrent_queue.Candidate,
        owners: []const u32,
        decisions: []const torrent_queue.Decision,
        now_s: i64,
    };
    const IdleRule = enum { idle, slow };

    fn rotate_idle_seeds(self: *Engine, rotation: IdleRotation) void {
        for ([_]IdleRule{ .idle, .slow }) |rule| self.rotate_seeds(rotation, rule);
    }

    fn rotate_seeds(self: *Engine, rotation: IdleRotation, rule: IdleRule) void {
        const rows = .{ rotation.candidates, rotation.owners, rotation.decisions };
        for (rows[0], rows[1], rows[2]) |candidate, slot_index, decision| {
            if (decision != .start or (rule == .idle and !candidate.unchecked)) continue;
            const waiting = &self.slots[slot_index];
            if (waiting.state != .paused or waiting.active != null) continue;
            const idle = self.idle_seed(rotation, rule) orelse return;
            self.stop_idle_seed(idle);
            if (idle.active != null) return;
            self.apply_queue(waiting, .start);
        }
    }

    fn idle_seed(self: *Engine, rotation: IdleRotation, rule: IdleRule) ?*Slot {
        if (self.place_owed) return null;
        const settings = &self.network.queue;
        var chosen: ?*Slot = null;
        const rows = .{ rotation.candidates, rotation.owners, rotation.decisions };
        for (rows[0], rows[1], rows[2]) |candidate, index, decision| {
            if (decision != .keep or !candidate.finished) continue;
            const slot = &self.slots[index];
            if (slot.state != .running or slot.active == null) continue;
            if (slot.mode == .download and slot.dynamic_selection) continue;
            const movable = switch (rule) {
                .idle => torrent_queue.is_idle_seed(settings, candidate),
                .slow => torrent_queue.is_slow(settings, candidate, rotation.now_s),
            };
            if (!movable) continue;
            const current = chosen orelse {
                chosen = slot;
                continue;
            };
            if (slot.started_ms < current.started_ms) chosen = slot;
        }
        return chosen;
    }

    fn start_waiting(self: *Engine, rotation: IdleRotation) void {
        var full = false;
        for (self.slots) |*slot| {
            if (!slot.waiting_active or slot.state != .paused) continue;
            if (self.check_holds(slot)) continue;
            if (slot.auto_managed) {
                if (!slot.seed_partial.load(.acquire)) slot.waiting_active = false;
                continue;
            }
            if (full or !self.reserve_active(slot)) {
                full = true;
                if (slot.finished_seen and !slot.first_check_due) continue;
                if (!self.take_idle_seed(rotation, slot)) return;
            }
            _ = self.resume_transfer(slot.handle) catch |err| {
                self.fail_slot(slot, err);
            };
        }
    }

    fn take_idle_seed(self: *Engine, rotation: IdleRotation, waiting: *Slot) bool {
        const idle = self.idle_seed(rotation, .idle) orelse return false;
        self.stop_idle_seed(idle);
        return self.reserve_active(waiting);
    }

    fn stop_idle_seed(self: *Engine, idle: *Slot) void {
        self.place_owed = true;
        self.apply_queue(idle, .stop);
    }

    fn reserve_active(self: *Engine, slot: *Slot) bool {
        self.ensure_active(slot) catch return false;
        return true;
    }

    fn ensure_active(self: *Engine, slot: *Slot) !void {
        if (slot.active) |entry| {
            entry.head.idle_ticks = 0;
            return;
        }
        const entry = self.acquire_active(slot) orelse entry: {
            self.release_idle_active();
            break :entry self.acquire_active(slot) orelse
                return error.ActiveTransfersExhausted;
        };
        slot.active = entry;
        self.place_owed = false;
    }

    fn acquire_active(self: *Engine, slot: *const Slot) ?*ActivePool.Entry {
        const pool = &self.active_pool;
        const owner = self.slot_owner(slot);
        if (!self.check_running(slot.handle)) return pool.acquire(owner);
        if (slot.check_then_pause) return pool.acquire_check(owner) orelse pool.acquire(owner);
        return pool.acquire(owner) orelse pool.acquire_check(owner);
    }

    fn trim_idle_active(self: *Engine) void {
        for (self.slots) |*slot| {
            if (slot.future == null and slot.incoming.future == null)
                slot.trim_scratch()
            else
                slot.scratch_trimmed = false;
            const entry = slot.active orelse continue;
            if (!slot.active_releasable()) {
                entry.head.idle_ticks = 0;
                continue;
            }
            if (entry.head.idle_ticks > idle_ticks_before_trim) continue;
            entry.head.idle_ticks += 1;
            if (entry.head.idle_ticks <= idle_ticks_before_trim) continue;
            if (!storage_in_entry(slot)) {
                self.release_active(slot);
                continue;
            }
            entry.discard_except(std.mem.asBytes(slot.live.storage.multi));
        }
    }

    fn release_idle_active(self: *Engine) void {
        for (self.slots) |*slot| {
            slot.reap(self.runtime.io());
            self.release_active(slot);
        }
    }

    fn park_incoming(self: *Engine, slot: *Slot) void {
        if (slot.mode != .download or slot.state == .running or slot.future != null) return;
        if (slot.incoming.config == null) return;
        const io = self.runtime.io();
        slot.incoming.stop(io) catch |err| {
            slot.alert_sink.post_error(io, .torrent_error, err, .none);
        };
    }

    fn fail_slot(self: *Engine, slot: *Slot, failure: anyerror) void {
        slot.failure = failure;
        slot.state = .failed;
        slot.post_failure(self.runtime.io(), failure);
        self.release_active(slot);
    }

    fn release_active(self: *Engine, slot: *Slot) void {
        if (!slot.active_releasable()) return;
        if (storage_in_entry(slot)) slot.live.close(self.runtime.io());
        self.active_pool.release(slot.active.?);
        slot.active = null;
    }

    fn storage_in_entry(slot: *const Slot) bool {
        const entry = slot.active orelse return false;
        if (!slot.live.storage_ready.load(.acquire)) return false;
        const workspace = switch (slot.live.storage) {
            .single => return false,
            .multi => |value| @intFromPtr(value),
        };
        const first = @intFromPtr(entry);
        return workspace >= first and workspace < first + @sizeOf(ActivePool.Entry);
    }

    fn slot_owner(self: *const Engine, slot: *const Slot) u32 {
        const offset = @intFromPtr(slot) - @intFromPtr(self.slots.ptr);
        std.debug.assert(offset % @sizeOf(Slot) == 0);
        return @intCast(offset / @sizeOf(Slot) + 1);
    }

    fn apply_queue(self: *Engine, slot: *Slot, decision: torrent_queue.Decision) void {
        switch (decision) {
            .keep => {},
            .stop => _ = self.pause(slot.handle) catch |err| {
                slot.alert_sink.post_error(self.runtime.io(), .torrent_error, err, .none);
            },
            .start => if (slot.state == .paused) {
                _ = self.resume_transfer(slot.handle) catch |err| {
                    self.fail_slot(slot, err);
                };
            },
        }
    }

    fn find(self: *Engine, handle: u32) !*Slot {
        if (!self.initialized) return error.EngineClosed;
        if (handle == 0) return error.InvalidTransferHandle;
        var cursor = self.handle_bucket(handle).*;
        var visited: usize = 0;
        while (cursor != 0 and visited < self.slots.len) : (visited += 1) {
            const slot = &self.slots[cursor - 1];
            if (slot.handle == handle) {
                if (slot.state == .empty) return error.InvalidTransferHandle;
                return slot;
            }
            cursor = slot.handle_next;
        }
        return error.InvalidTransferHandle;
    }

    fn handle_bucket(self: *Engine, handle: u32) *u32 {
        const buckets = self.tables.handle_buckets;
        std.debug.assert(std.math.isPowerOfTwo(buckets.len));
        return &buckets[handle & (buckets.len - 1)];
    }

    pub fn index_handle(self: *Engine, slot: *Slot, handle: u32) void {
        self.unindex_handle(slot);
        slot.handle = handle;
        const bucket = self.handle_bucket(handle);
        slot.handle_next = bucket.*;
        bucket.* = self.slot_owner(slot);
        slot.handle_indexed = true;
    }

    fn unindex_handle(self: *Engine, slot: *Slot) void {
        if (!slot.handle_indexed) return;
        const owner = self.slot_owner(slot);
        var link = self.handle_bucket(slot.handle);
        var visited: usize = 0;
        while (link.* != 0 and visited < self.slots.len) : (visited += 1) {
            if (link.* == owner) {
                link.* = slot.handle_next;
                break;
            }
            link = &self.slots[link.* - 1].handle_next;
        }
        slot.handle_next = 0;
        slot.handle_indexed = false;
    }
};

fn shares_udp_port(dht: Io.net.IpAddress, utp: Io.net.IpAddress) bool {
    if (std.meta.activeTag(dht) != std.meta.activeTag(utp)) return false;
    if (dht.getPort() == 0 or dht.getPort() != utp.getPort()) return false;
    if (unbound_port(dht).eql(&unbound_port(utp))) return true;
    return unspecified_ip(dht) or unspecified_ip(utp);
}

fn unspecified_ip(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
}

fn unbound_port(address: Io.net.IpAddress) Io.net.IpAddress {
    var result = address;
    result.setPort(0);
    return result;
}

fn configure_seed_check(slot: *Slot, check_full: bool) !void {
    slot.check_full = check_full;
    slot.files_checked = null;
    slot.seed_partial.store(false, .release);
}

fn visible_failure(failure: ?anyerror) ?anyerror {
    const value = failure orelse return null;
    return if (peer_wait.awaiting(value)) null else value;
}

fn holds_unselected_data(storage: files_module.Storage) bool {
    return switch (storage) {
        .single => false,
        .multi => |workspace| files_module.holds_unselected_store(workspace),
    };
}

fn whole_bitmap(output: []u8, piece_count: u32) []u8 {
    const length = (piece_count + 7) / 8;
    const bits = output[0..length];
    @memset(bits, 0xff);
    const unused: u3 = @intCast((8 - piece_count % 8) % 8);
    if (length != 0) bits[length - 1] &= @as(u8, 0xff) << unused;
    return bits;
}

fn policy_files(slot: *const Slot) []const torrent_module.File {
    const torrent = slot.live.metadata() catch return &.{};
    return torrent.files;
}

fn policy_failed(slot: *Slot, io: Io) bool {
    const external = slot.file_policy.external_error(io);
    return visible_failure(external orelse slot.file_policy.snapshot(io).failure) != null;
}

fn policy_awaiting(slot: *Slot, io: Io) bool {
    const policy = slot.file_policy.snapshot(io);
    const external: ?anyerror = slot.file_policy.external_error(io);
    const failure: anyerror = external orelse (policy.failure orelse return false);
    return peer_wait.awaiting(failure);
}

fn primary_announces_v2(slot: *const Slot) bool {
    const format = slot.live.metadata_format() catch return false;
    if (format == .v1 or !slot.v2) return false;
    if (slot.v2_magnet == null) return true;
    const magnet = slot.cached_magnet orelse return true;
    return magnet.info_hash_v2 != null;
}

fn incomplete_seed_stopped(slot: *const Slot) bool {
    if (slot.mode != .seed or slot.state != .paused or slot.waiting_active) return false;
    return slot.seed_partial.load(.acquire);
}

fn takes_seed_place(slot: *const Slot, value: Snapshot) bool {
    return finished_with(slot, value, slot.seed_partial.load(.acquire));
}

fn wanted_bytes(progress: progress_module.Snapshot, policy: ?file_policy_module.Snapshot) Wanted {
    var total_bytes = progress.total_bytes;
    if (policy) |value| if (value.files_count != 0) {
        total_bytes = value.counters.target_bytes;
        if (value.counters_ready and progress.phase != .verifying)
            return .{ .total_bytes = total_bytes, .done_bytes = value.counters.verified_bytes };
    };
    return .{
        .total_bytes = total_bytes,
        .done_bytes = @min(progress.verified_bytes, total_bytes),
    };
}

fn seed_unchecked(slot: *const Slot, phase: progress_module.Phase) bool {
    if (slot.mode != .seed) return false;
    if (slot.seed_check_due.load(.acquire) and phase != .seeding) return true;
    return slot.seed_partial.load(.acquire);
}

fn finished_with(slot: *const Slot, value: Snapshot, unchecked: bool) bool {
    if (slot.mode == .seed) return !unchecked;
    const phase = value.progress.phase;
    return value.state == .complete or phase == .completed or phase == .seeding;
}

fn count_dht(stats: *SessionStats, status: dht_node.Status) void {
    const dht = dht_stats_of(status);
    stats.dht_nodes = status.routing_nodes();
    stats.dht_torrents = dht.torrents;
    stats.dht_messages_in = dht.messages_in;
    stats.dht_messages_out = dht.messages_out;
    stats.dht_bytes_in = dht.bytes_in;
    stats.dht_bytes_out = dht.bytes_out;
}

fn dht_stats_of(status: dht_node.Status) alerts.DhtStats {
    const ip4 = status.ip4.traffic;
    const ip6 = status.ip6.traffic;
    return .{
        .nodes_ip4 = ip4.routing_nodes,
        .nodes_ip6 = ip6.routing_nodes,
        .searches_active = @as(u32, ip4.searches_active) + ip6.searches_active,
        .torrents = status.torrents,
        .messages_in = ip4.received +| ip6.received,
        .messages_out = ip4.sent +| ip6.sent +| ip4.routing_sent +| ip6.routing_sent,
        .bytes_in = ip4.received_bytes +| ip6.received_bytes,
        .bytes_out = ip4.sent_bytes +| ip6.sent_bytes +|
            ip4.routing_sent_bytes +| ip6.routing_sent_bytes,
    };
}

fn status_update(status: TorrentStatus) alerts.StatusUpdate {
    const flags = [_]bool{
        status.paused,  status.auto_managed, status.finished,
        status.seeding, status.has_metadata, status.seed_limit_reached,
    };
    var mask: u8 = 0;
    for (flags, 0..) |flag, index| mask |= @as(u8, @intFromBool(flag)) << @intCast(index);
    return .{
        .state = status.state,
        .flags = mask,
        .progress_ppm = status.progress_ppm,
        .download_rate_bytes_s = status.download_rate_bytes_s,
        .upload_rate_bytes_s = status.upload_rate_bytes_s,
        .num_peers = status.num_peers,
        .num_seeds = status.num_seeds,
        .queue_position = status.queue_position,
        .total_download_bytes = status.total_download_bytes,
        .total_upload_bytes = status.total_upload_bytes,
        .total_wanted_done_bytes = status.total_wanted_done_bytes,
    };
}

fn seed_check_running(slot: *const Slot) bool {
    return slot.mode == .seed and slot.state == .running and seed_checking(slot);
}

fn seed_checking(slot: *const Slot) bool {
    if (slot.seed_partial.load(.acquire)) return false;
    const phase = slot.progress.phase.load(.acquire);
    return phase == .verifying or phase == .discovering;
}

const StateContext = struct {
    ready: bool,
    check_queued: bool,
    seed_partial: bool,
    seed_unchecked: bool,
};

fn torrent_state(slot: *const Slot, value: Snapshot, context: StateContext) alerts.TorrentState {
    const phase = value.progress.phase;
    const ready = context.ready;
    if (context.check_queued) return .checking_files;
    if (slot.mode == .seed and context.seed_partial) {
        const awaits_place = slot.state == .paused and slot.waiting_active;
        return if (awaits_place) .checking_files else .downloading;
    }
    if (slot.mode == .seed and context.seed_unchecked) return .checking_files;
    if (phase == .verifying and slot.state != .paused) return .checking_files;
    if (slot.mode == .seed and phase == .discovering and slot.state == .running)
        return .checking_files;
    if (slot.mode == .seed or phase == .seeding) return .seeding;
    if (value.state == .complete or phase == .completed) return .finished;
    if (!ready) return .downloading_metadata;
    if (phase == .discovering and slot.state == .running) return .checking_files;
    if (awaits_first_check(slot)) return .checking_files;
    return .downloading;
}

fn awaits_first_check(slot: *const Slot) bool {
    if (!slot.queued_at_add or slot.mode != .download) return false;
    return slot.reads_existing();
}

fn account_time(slot: *Slot, finished: bool, now_ms: i64) void {
    const elapsed_ms = slot.watch.elapsed_ms(now_ms);
    if (slot.state != .running) return;
    slot.active_remainder_ms += elapsed_ms;
    slot.totals.active_time_s +|= @divTrunc(slot.active_remainder_ms, 1000);
    slot.active_remainder_ms = @mod(slot.active_remainder_ms, 1000);
    if (!finished) return;
    slot.seeding_remainder_ms += elapsed_ms;
    const seconds = @divTrunc(slot.seeding_remainder_ms, 1000);
    slot.totals.seeding_time_s +|= seconds;
    slot.totals.finished_time_s +|= seconds;
    slot.seeding_remainder_ms = @mod(slot.seeding_remainder_ms, 1000);
}

fn track_activity(slot: *Slot, io: Io, value: Snapshot) void {
    const received = value.network.received_bytes;
    const uploaded = value.network.uploaded_bytes;
    if (received > slot.observed_received_bytes or uploaded > slot.observed_uploaded_bytes) {
        const now_s = resume_session.wall_seconds(io);
        if (received > slot.observed_received_bytes) slot.totals.last_download_s = now_s;
        if (uploaded > slot.observed_uploaded_bytes) slot.totals.last_upload_s = now_s;
    }
    slot.observed_received_bytes = received;
    slot.observed_uploaded_bytes = uploaded;
}

fn piece_total(slot: *const Slot) u32 {
    const format = slot.live.metadata_format() catch return 0;
    return switch (format) {
        .v1 => if (slot.live.metadata()) |torrent| torrent.piece_count() else |_| 0,
        .v2 => if (slot.live.metadata_v2()) |torrent| torrent.piece_count else |_| 0,
    };
}

fn pieces_verified(slot: *const Slot) u32 {
    return count_verified(&slot.live.verified, @min(piece_total(slot), stream_module.pieces_max));
}

fn count_verified(verified: []const std.atomic.Value(u8), piece_count: u32) u32 {
    std.debug.assert(piece_count <= verified.len * 8);
    const bytes_full = piece_count / 8;
    var total: u32 = 0;
    for (verified[0..bytes_full]) |*byte| total += @popCount(byte.load(.acquire));
    const bits_tail: u3 = @intCast(piece_count % 8);
    if (bits_tail == 0) return total;
    const mask = ~(@as(u8, 0xff) >> bits_tail);
    return total + @popCount(verified[bytes_full].load(.acquire) & mask);
}

test "engine: verified piece count reads whole bytes and masks the tail" {
    var verified: [4]std.atomic.Value(u8) = @splat(.init(0xff));
    try std.testing.expectEqual(@as(u32, 0), count_verified(&verified, 0));
    try std.testing.expectEqual(@as(u32, 3), count_verified(&verified, 3));
    try std.testing.expectEqual(@as(u32, 16), count_verified(&verified, 16));
    verified[2] = .init(0b1010_0000);
    try std.testing.expectEqual(@as(u32, 18), count_verified(&verified, 19));
    try std.testing.expectEqual(@as(u32, 26), count_verified(&verified, 32));
}

fn tracker_counters(network: seed_monitor_module.Snapshot) alerts.TrackerCounters {
    const tracker = network.tracker;
    const swarm = tracker.swarm;
    return .{
        .announces = tracker.announces,
        .failures = tracker.failures,
        .error_name = tracker.error_name,
        .scrapes = tracker.scrapes,
        .scrape_failures = tracker.scrape_failures,
        .complete = if (swarm) |value| value.complete else 0,
        .incomplete = if (swarm) |value| value.incomplete else 0,
        .downloaded = if (swarm) |value| value.downloaded else 0,
        .dht_announces = network.dht.announces,
    };
}

fn clamp_piece(value: u64) u32 {
    return @intCast(@min(value, std.math.maxInt(u32)));
}

fn saturate_i32(value: u32) i32 {
    return @intCast(@min(value, std.math.maxInt(i32)));
}

fn share_ratio_ppm(uploaded_bytes: u64, downloaded_bytes: u64) u64 {
    if (downloaded_bytes == 0) return 0;
    const ratio = @as(u128, uploaded_bytes) * 1_000_000 / downloaded_bytes;
    return @intCast(@min(ratio, std.math.maxInt(u64)));
}

fn validate_v2_file_paths(slot: *Slot, torrent: v2_metainfo.Torrent) !void {
    const translated = slot.storage_memory.translated;
    if (torrent.files.len > translated.len) return error.TooManyFiles;
    const view = try v2_storage.file_view(torrent, translated);
    const mapped = slot.file_mapping() orelse return file_paths.validate_file_count(view);
    try mapped.validate_layout(view);
}

fn restore_mapped_files(slot: *Slot, data: resume_data.ResumeData) !void {
    for (data.mapped_files, 0..) |path, index| {
        if (path.len == 0) continue;
        try slot.file_mapping_mut().set(index, path);
    }
}

fn piece_layout(slot: *const Slot) !piece_view.Layout {
    return switch (try slot.live.metadata_format()) {
        .v1 => .{ .v1 = try slot.live.metadata() },
        .v2 => .{ .v2 = try slot.live.metadata_v2() },
    };
}

fn storage_view(slot: *Slot) !torrent_module.Torrent {
    if (slot.v2) {
        const torrent = if (slot.mode == .seed) slot.v2_torrent else try slot.live.metadata_v2();
        return v2_storage.file_view(torrent, slot.storage_memory.translated);
    }
    return slot.v1_torrent() catch slot.live.metadata();
}

fn limited_memory(
    memory: files_module.Memory,
    storage: network_settings.Storage,
) files_module.Memory {
    const files_count = @min(memory.entries.len, storage.files_capacity);
    const pool_count = @min(memory.pool_slots.len, storage.file_pool_size);
    var result = memory;
    result.entries = memory.entries[0..files_count];
    result.order = memory.order[0..files_count];
    result.translated = memory.translated[0..files_count];
    result.pool_slots = memory.pool_slots[0..pool_count];
    return result;
}

fn limited_metadata(memory: peer_metadata.Memory, limit_bytes: u32) peer_metadata.Memory {
    const bytes_count = @min(memory.bytes.len, limit_bytes);
    var result = memory;
    result.bytes = memory.bytes[0..bytes_count];
    result.received = memory.received[0..@min(
        memory.received.len,
        peer_metadata.block_count(@intCast(bytes_count)),
    )];
    return result;
}

fn ssl_relay_capacity(options: InitOptions) u32 {
    const swarm_peers: u32 = @max(options.v2_peers_max, swarm_module.peers_default);
    const peers_per_slot = swarm_peers + options.seed_connections_max;
    return ssl_torrents.relay_capacity_for(@as(u32, options.slot_count()) * peers_per_slot);
}

fn validate_init(options: InitOptions) !void {
    if (options.transfers_limit == 0 or options.transfers_limit > transfers_capacity_max)
        return error.InvalidEngineRequest;
    if (options.transfers_capacity > transfers_capacity_max) return error.InvalidEngineRequest;
    if (options.active_transfers_max > options.slot_count()) return error.ActiveTransfersAboveLoaded;
    try options.tables().validate();
    if (options.files_capacity == 0 or options.files_capacity > files_module.files_capacity_max)
        return error.InvalidCapacity;
    if (options.file_pool_size == 0 or options.file_pool_size > files_module.file_pool_size_max)
        return error.InvalidCapacity;
    if (options.download_peers_max == 0 or
        options.download_peers_max > download_peers.peers_capacity_max)
        return error.InvalidCapacity;
    if (options.v2_peers_max == 0 or options.v2_peers_max > options.download_peers_max)
        return error.InvalidCapacity;
    if (options.seed_connections_max == 0 or
        options.seed_connections_max > seed_monitor_module.peers_capacity_max)
        return error.InvalidCapacity;
    try options.slot_memory().validate();
}

fn memory_overlaps(memory: files_module.Memory, bytes: []const u8) bool {
    return overlaps(std.mem.sliceAsBytes(memory.entries), bytes) or
        overlaps(std.mem.sliceAsBytes(memory.order), bytes) or
        overlaps(std.mem.sliceAsBytes(memory.pool_slots), bytes) or
        overlaps(std.mem.sliceAsBytes(memory.part_slots), bytes) or
        overlaps(std.mem.sliceAsBytes(memory.part_used), bytes) or
        overlaps(std.mem.sliceAsBytes(memory.translated), bytes);
}

const TickTurn = struct {
    signal: u32,
    parked: bool = false,
};

fn slot_idle(slot: *const Slot) bool {
    if (slot.active != null) return false;
    if (slot.state == .empty) return true;
    if (slot.state == .running or slot.auto_managed) return false;
    if (slot.future != null or slot.incoming.future != null) return false;
    return slot.scratch_trimmed;
}

fn slot_memory_overlaps(memory: *const engine_memory.SlotMemory, bytes: []const u8) bool {
    return overlaps(memory.metadata.bytes, bytes) or
        overlaps(memory.resume_priorities, bytes) or
        overlaps(memory.start_priorities, bytes) or
        overlaps(std.mem.sliceAsBytes(memory.start_words), bytes) or
        overlaps(memory.resume_bytes, bytes) or overlaps(memory.torrent_bytes, bytes) or
        overlaps(memory.pieces.priorities, bytes) or overlaps(memory.pieces.availability, bytes) or
        overlaps(std.mem.sliceAsBytes(memory.pieces.queue), bytes);
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const first = @intFromPtr(left.ptr);
    const second = @intFromPtr(right.ptr);
    return if (first <= second) second - first < left.len else first - second < right.len;
}

fn imported_v2(slot: *Slot, source: []const u8) !bool {
    const nodes = slot.memory.nodes();
    const view = try torrent_envelope.decode(source, nodes);
    const tree = try bencode.parse_with_buffer(view.info, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    return tree.get(tree.root_index, "meta version") != null;
}

fn known_metadata(slot: *const Slot) !torrent_module.Torrent {
    return slot.v1_torrent() catch slot.live.metadata();
}

fn tracker_listed(entries: []const TrackerEntry, url: []const u8) bool {
    for (entries) |*entry| if (std.mem.eql(u8, entry.url_text(), url)) return true;
    return false;
}

fn unannounced_tracker(entry: tracker_tiers.Entry, tls_root_der: []const u8) TrackerEntry {
    const refusal = discovery.tracker_refusal(entry.url, tls_root_der);
    var result: TrackerEntry = .{
        .status = .{
            .url = &.{},
            .tier = entry.tier,
            .tracker_index = std.math.maxInt(u8),
            .address = .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
            .next_announce_ms = 0,
            .min_announce_ms = 0,
            .failed_rounds = 0,
            .retired = false,
            .started = false,
            .completed_sent = false,
            .working = false,
            .updating = false,
            .entry = .{ .error_code = if (refusal) |err| @intFromError(err) else 0 },
        },
        .url = undefined,
        .url_len = 0,
    };
    const length = @min(entry.url.len, tracker_status.url_bytes_max);
    @memcpy(result.url[0..length], entry.url[0..length]);
    result.url_len = @intCast(length);
    return result;
}

fn catalog_tier(catalog: *const tracker_tiers.Catalog, requested: u8) u8 {
    if (catalog.len == 0) return 0;
    return @min(requested, catalog.entries[catalog.len - 1].tier +| 1);
}

fn insert_catalog(catalog: *tracker_tiers.Catalog, url: []const u8, tier: u8) void {
    std.debug.assert(catalog.len < tracker_tiers.trackers_max);
    var position = catalog.len;
    while (position > 0 and catalog.entries[position - 1].tier > tier) : (position -= 1)
        catalog.entries[position] = catalog.entries[position - 1];
    catalog.entries[position] = .{ .url = url, .tier = tier };
    catalog.len += 1;
}

fn next_announce_s(io: Io, slot: *Slot) i32 {
    const next_ms = slot.tracker_board.next_announce_ms(io) orelse return -1;
    const now_ms = Io.Clock.awake.now(io).toMilliseconds();
    const remaining_s = @divFloor(@max(next_ms - now_ms, 0), std.time.ms_per_s);
    return @intCast(@min(remaining_s, std.math.maxInt(i32)));
}

fn append_catalog(catalog: *tracker_tiers.Catalog, extra: *const tracker_tiers.Catalog) !void {
    const tier = if (catalog.len == 0) 0 else catalog.entries[catalog.len - 1].tier;
    for (extra.entries[0..extra.len]) |entry|
        if (!try catalog.append_new_fitting(entry.url, tier)) return;
}

fn validate_v2_export(torrent: v2_metainfo.Torrent) !void {
    if (torrent.info.start == 0 or torrent.info.start > torrent.info.end or
        torrent.info.end > torrent.source.len) return error.InvalidMetadata;
    var hash: [32]u8 = undefined;
    const info = torrent.source[torrent.info.start..torrent.info.end];
    std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
    if (!std.mem.eql(u8, &hash, &torrent.info_hash)) return error.HashMismatch;
    if (torrent.hybrid) |hybrid| {
        var legacy: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(info, &legacy, .{});
        if (!std.mem.eql(u8, &legacy, &hybrid.info_hash)) return error.HashMismatch;
    }
    try v2_layout.validate_native(torrent);
    _ = try torrent.piece_layers_bytes();
}

fn export_v2(torrent: v2_metainfo.Torrent, output: []u8) ![]const u8 {
    try validate_v2_export(torrent);
    if (output.len < torrent.source.len) return error.OutputTooSmall;
    if (overlaps(output, torrent.source)) return error.OverlappingBuffers;
    @memcpy(output[0..torrent.source.len], torrent.source);
    return output[0..torrent.source.len];
}

fn validate_seed(options: StartSeed) !void {
    try validate_path(options.source_path);
    try validate_tls_root(options.tls_root_der);
    if (options.torrent.len > torrent_bytes_limit) return error.InputTooLarge;
    if (options.transport == .utp) try utp_address.validate_listen(options.address);
    if (options.peer_timeout_ms == 0 or options.peer_timeout_ms > 60000) {
        return error.InvalidTimeout;
    }
    if (options.tracker_timeout_ms == 0 or options.tracker_timeout_ms > 60000) {
        return error.InvalidTimeout;
    }
    if (options.connections_limit > seed.connections_max) return error.InvalidConnectionLimit;
    if (options.address == .ip6 and options.address.ip6.interface.index != 0) {
        return error.ScopedAddressUnsupported;
    }
    if (options.dht_timeout_ms == 0 or options.dht_timeout_ms > 60000) {
        return error.InvalidTimeout;
    }
    if (options.dht_bootstrap) |bootstrap| {
        @import("../dht/message.zig").validate_address(bootstrap) catch
            return error.InvalidDhtBootstrap;
        if (std.meta.activeTag(bootstrap) != std.meta.activeTag(options.address)) {
            return error.AddressFamilyUnsupported;
        }
    }
}

fn apply_v2_tuning(options: *v2_download.Options, tuning: SwarmTuning, peers_limit: u8) void {
    options.choking = tuning.choking;
    options.request_queue_time_ms = tuning.request_queue_time_ms;
    options.max_out_request_queue = tuning.max_out_request_queue;
    options.send_redundant_have = tuning.send_redundant_have;
    options.settings_live = tuning.settings_live;
    options.share_mode = tuning.share_mode;
    options.pex = tuning.pex;
    if (tuning.peers_max != swarm_module.peers_default)
        options.peers_max = @min(tuning.peers_max, peers_limit);
}

fn validate_direct_v2(options: StartV2) !void {
    if (options.webseeds.len > @import("../webseed/catalog.zig").capacity)
        return error.TooManyWebseeds;
    try validate_direct_auto(options);
    try validate_path(options.output_path);
    if (options.torrent.len > torrent_bytes_limit) return error.InputTooLarge;
    if (options.timeout_ms == 0) return error.InvalidTimeout;
    if (options.share_mode) |mode| if (mode.ratio_target == 0) return error.InvalidShareTarget;
    try options.swarm.validate();
    if (options.address.getPort() == 0 and options.webseeds.len == 0) return error.InvalidPort;
    if (options.address == .ip6 and options.address.ip6.interface.index != 0)
        return error.ScopedAddressUnsupported;
}

fn validate_direct_auto(options: StartV2) !void {
    if (options.transport == .utp) {
        if (options.address.getPort() != 0 or options.webseeds.len == 0)
            try utp_address.validate_peer(options.address);
        if (options.seed_after_download) |config| {
            try utp_address.validate_listen(config.address);
        }
    }
    if (options.seed_after_download == null and (options.dht_bootstrap != null or
        (options.tls_root_der.len != 0 and options.webseeds.len == 0)))
        return error.InvalidSeedOptions;
    try validate_tls_root(options.tls_root_der);
    try auto_seed.validate(options.seed_after_download, options.dht_bootstrap);
    if (options.dht_bootstrap) |bootstrap| {
        @import("../dht/message.zig").validate_address(bootstrap) catch
            return error.InvalidDhtBootstrap;
    }
}

fn names_tracker(magnet: magnet_module.Magnet) bool {
    for (magnet.parameters) |parameter|
        if (std.mem.eql(u8, magnet.text(parameter.key), "tr")) return true;
    return false;
}

fn v2_sources(
    magnet: magnet_module.Magnet,
    options: Start,
    workspace: *Admission,
) !V2Magnet {
    const dht_source: ?discovery.Dht = if (options.dht_bootstrap) |bootstrap| .{
        .bootstrap = bootstrap,
        .workspace = &workspace.dht,
    } else null;
    if (options.keep_discovering) {
        _ = try discovery.Source.init_cached(magnet, &workspace.sources, .{
            .catalog = try tracker_tiers.Catalog.from_magnet(magnet),
            .private_torrent = false,
            .dht = dht_source,
            .tls_root_der = options.tls_root_der,
        });
    } else _ = discovery.Source.init_v2_sources(magnet, &workspace.sources, .{
        .dht = dht_source,
        .tls_root_der = options.tls_root_der,
        .allow_empty = names_tracker(magnet) or
            @import("../webseed/exact_source.zig").present(magnet),
    }) catch |err| return if (err == error.PeerDiscoveryUnsupported) error.NoPeers else err;
    return .{
        .info_hash = magnet.info_hash_v2 orelse return error.UnsupportedFormat,
        .source_timeout_ms = options.source_timeout_ms,
        .dht_bootstrap = options.dht_bootstrap,
    };
}

fn validate(options: Start) !void {
    if (options.webseeds.len > @import("../webseed/catalog.zig").capacity)
        return error.TooManyWebseeds;
    if (options.magnet.len > magnet_module.source_bytes_max) return error.InputTooLarge;
    if (options.torrent) |source| {
        if (source.len == 0) return error.InvalidEngineRequest;
        if (source.len > torrent_envelope.bytes_max) return error.InputTooLarge;
    }
    try validate_transport(options);
    try download.validate_auto_seed(options.seed_after_download, options.dht_bootstrap);
    try validate_tls_root(options.tls_root_der);
    try validate_path(options.output_path);
    if (options.dht_bootstrap) |bootstrap| {
        @import("../dht/message.zig").validate_address(bootstrap) catch
            return error.InvalidDhtBootstrap;
    }
    if (options.timeout_ms == 0 or
        options.peer_timeout_ms == 0 or options.peer_timeout_ms > 60000 or
        options.source_timeout_ms == 0 or options.source_timeout_ms > 60000)
    {
        return error.InvalidTimeout;
    }
}

fn validate_transport(options: Start) !void {
    if (options.transport != .utp) return;
    if (options.seed_after_download) |config| {
        try utp_address.validate_listen(config.address);
    }
}

fn validate_magnet_peers(magnet: magnet_module.Magnet, transport: tcp.Transport) !void {
    if (transport != .utp) return;
    for (magnet.parameters) |parameter| {
        if (!std.mem.eql(u8, magnet.text(parameter.key), "x.pe")) continue;
        const peer = endpoint_module.parse(magnet.text(parameter.value)) catch continue;
        try utp_address.validate_peer(peer.literal orelse continue);
    }
}

test "engine: uTP magnets reject unusable explicit peers at admission" {
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const topic = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567";
    const cases = [_]struct { peer: []const u8, expected: anyerror }{
        .{ .peer = "[fe80::1]:1", .expected = error.ScopedAddressUnsupported },
        .{ .peer = "[::ffff:127.0.0.1]:1", .expected = error.UnsupportedPeerAddress },
        .{ .peer = "[::]:1", .expected = error.UnsupportedPeerAddress },
        .{ .peer = "[ff02::1]:1", .expected = error.UnsupportedPeerAddress },
    };
    var source: [128]u8 = undefined;
    for (cases) |case| {
        const uri = try std.fmt.bufPrint(&source, "{s}&x.pe={s}", .{ topic, case.peer });
        const magnet = try magnet_module.parse(uri, .{
            .parameters = &parameters,
            .decoded = &decoded,
        });
        try std.testing.expectError(case.expected, validate_magnet_peers(magnet, .utp));
        try validate_magnet_peers(magnet, .tcp);
    }
    const usable = try magnet_module.parse(
        topic ++ "&x.pe=127.0.0.1:6881&x.pe=%5B::1%5D:6882&x.pe=peer.example:6883",
        .{ .parameters = &parameters, .decoded = &decoded },
    );
    try validate_magnet_peers(usable, .utp);
}

test "engine webseed admission: direct v2 permits no peer only with explicit sources" {
    var options: StartV2 = .{
        .torrent = "",
        .address = .{ .ip4 = .loopback(0) },
        .output_path = "output",
    };
    try std.testing.expectError(error.InvalidPort, validate_direct_v2(options));
    options.webseeds = &.{.{
        .url = "http://localhost/payload",
        .address = .{ .ip4 = .loopback(8080) },
    }};
    try validate_direct_v2(options);
    options.transport = .utp;
    try validate_direct_v2(options);
    const oversized: [33]WebseedSource = @splat(options.webseeds[0]);
    options.webseeds = &oversized;
    try std.testing.expectError(error.TooManyWebseeds, validate_direct_v2(options));
}

test "engine webseed admission: borrowed URLs cannot alias Engine startup storage" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.allocate_slots(.{});
    defer engine.free_slots();
    const slot = try engine.commit_slot();
    const source: WebseedSource = .{
        .url = slot.uri[0..1],
        .address = .{ .ip4 = .loopback(8080) },
    };
    try std.testing.expectError(
        error.OverlappingBuffers,
        engine.validate_webseed_input(&.{source}),
    );
    var external = source;
    external.url = "http://localhost/payload";
    try engine.validate_webseed_input(&.{external});
    const oversized: [2049]u8 = @splat('a');
    external.url = &oversized;
    try std.testing.expectError(
        error.WebseedUrlTooLarge,
        engine.validate_webseed_input(&.{external}),
    );
}

fn validate_tls_root(bytes: []const u8) !void {
    if (bytes.len > tls_root_bytes_max) return error.InputTooLarge;
    if (bytes.len != 0) {
        var spans: [certificate_chain.roots_max]certificate_chain.Span = undefined;
        _ = try trust_bundle.parse(bytes, &spans);
    }
}

fn validate_tracker(options: TrackerOptions) !void {
    const interval_min = @import("../tracker/announcer.zig").scrape_interval_ms_min;
    if (options.scrape_interval_ms != 0 and options.scrape_interval_ms < interval_min)
        return error.InvalidTimeout;
    if (options.dns_policy_server) |server| {
        if (!options.dns_policy) return error.InvalidTrackerOptions;
        if (server.getPort() == 0) return error.InvalidPort;
    }
}

fn validate_path(path: []const u8) !void {
    if (path.len == 0 or path.len > path_bytes_max or
        std.mem.indexOfScalar(u8, path, 0) != null or
        !std.unicode.utf8ValidateSlice(path)) return error.InvalidOutputPath;
}

test "engine NAT-PMP: lifecycle owns explicit service and rejects closed access" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    const options: natpmp_service.Config = .{ .gateway = .{ .ip4 = .loopback(5351) } };
    try std.testing.expectError(error.EngineClosed, engine.natpmp_snapshot());
    try std.testing.expectError(error.EngineClosed, engine.natpmp_start(options));
    try std.testing.expectError(error.EngineClosed, engine.natpmp_stop());
    try engine.init();
    defer engine.deinit();
    try std.testing.expectEqual(.stopped, (try engine.natpmp_snapshot()).phase);
    try std.testing.expectError(error.NatPmpInvalidLease, engine.natpmp_start(options));
    try std.testing.expectEqual(.stopped, (try engine.natpmp_stop()).phase);
    try engine.close();
    try std.testing.expectError(error.EngineClosed, engine.natpmp_snapshot());
    try engine.init();
    try std.testing.expectEqual(.stopped, (try engine.natpmp_snapshot()).phase);
}

test "engine NAT-PMP: close removes owned gateway mappings before runtime teardown" {
    const io = testing_io;
    const Gateway = @import("../natpmp/service_test.zig").Gateway;
    var gateway = try Gateway.init(io);
    defer gateway.socket.close(io);
    var remote = try io.concurrent(Gateway.run, .{ &gateway, io });
    defer remote.cancel(io) catch {};
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    _ = try engine.natpmp_start(gateway.config());
    const deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 5000;
    while (true) {
        const status = try engine.natpmp_snapshot();
        if (status.failure) |failure| return failure;
        if (status.phase == .mapped) break;
        if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return error.Timeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectError(error.NatPmpAlreadyRunning, engine.natpmp_start(gateway.config()));
    try engine.close();
    for (&gateway.deletions) |*count| {
        try std.testing.expectEqual(@as(u32, 1), count.load(.acquire));
    }
    try std.testing.expectError(error.EngineClosed, engine.natpmp_stop());
}

test "engine: startup teardown saturation pause resume and stale handles are bounded" {
    const io = testing_io;
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    try std.testing.expectError(error.EngineAlreadyOpen, engine.init());
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 8 });
    defer server.deinit(io);
    var uri: [160]u8 = undefined;
    const magnet = try std.fmt.bufPrint(
        &uri,
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&x.pe=127.0.0.1:{d}",
        .{server.socket.address.getPort()},
    );
    const options = Start{
        .magnet = magnet,
        .output_path = "unused-engine-test-output",
        .timeout_ms = std.math.maxInt(u32),
    };
    const first = try engine.start(options);
    const second = try engine.start(options);
    try std.testing.expectError(error.TransferCapacityExceeded, engine.start(options));
    try std.testing.expectEqual(State.paused, (try engine.pause(first)).state);
    try std.testing.expectEqual(State.running, (try engine.resume_transfer(first)).state);
    try engine.remove(first);
    try std.testing.expectError(error.InvalidTransferHandle, engine.snapshot(first));
    const third = try engine.start(options);
    try std.testing.expect(third != first and third != second);
    try std.testing.expectError(error.InvalidTransferHandle, engine.pause(0));
    try engine.remove(third);
    try engine.remove(second);
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(usize, 0), engine.runtime.pool.snapshot().denied);
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
    engine.deinit();
    try std.testing.expectError(error.EngineClosed, engine.start(options));
    try engine.init();
    try std.testing.expectError(error.InvalidTransferHandle, engine.snapshot(first));
    engine.generation = std.math.maxInt(u32) - 1;
    try std.testing.expectError(error.GenerationExhausted, engine.start(options));
}

test "engine: invalid admission does not consume a slot or handle generation" {
    try std.testing.expectError(error.InvalidOutputPath, validate(.{
        .magnet = "x",
        .output_path = "",
    }));
    try std.testing.expectError(error.InvalidOutputPath, validate(.{
        .magnet = "x",
        .output_path = "a\x00b",
    }));
    try std.testing.expectError(error.InvalidTimeout, validate(.{
        .magnet = "x",
        .output_path = "x",
        .timeout_ms = 0,
    }));
    var oversized: [magnet_module.source_bytes_max + 1]u8 = undefined;
    try std.testing.expectError(error.InputTooLarge, validate(.{
        .magnet = &oversized,
        .output_path = "x",
    }));
}

test "engine: trust root bundle is copied once and rejects hostile startup bytes" {
    const fixtures = @import("../crypto/testing/certificates.zig");
    var bytes: [fixtures.bytes_max]u8 = undefined;
    const root = try fixtures.create(.{
        .subject = "root",
        .issuer = "root",
        .is_ca = true,
        .key_usage = 32,
        .subject_seed = @splat(1),
        .issuer_seed = @splat(1),
    }, &bytes);
    var bundle: [tls_root_bytes_max]u8 = undefined;
    const count = 80;
    for (0..count) |index| @memcpy(bundle[index * root.len ..][0..root.len], root);
    const roots = bundle[0 .. count * root.len];
    try std.testing.expect(roots.len > certificate_chain.certificate_bytes_max);
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    const handle = try engine.start(.{
        .magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000",
        .output_path = "unused-tls-test-output",
        .tls_root_der = roots,
    });
    const slot = &engine.slots[0];
    try std.testing.expectEqualSlices(u8, roots, slot.options.tls_root_der);
    try std.testing.expect(slot.options.tls_root_der.ptr != roots.ptr);
    @memset(&bytes, 0);
    @memset(&bundle, 0);
    try validate_tls_root(slot.options.tls_root_der);
    try engine.remove(handle);
    const oversized: [tls_root_bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(error.InputTooLarge, validate_tls_root(&oversized));
    try std.testing.expectError(error.InvalidDer, validate_tls_root(&.{0}));
}

test "engine: transfers without explicit roots share the admitted default trust" {
    const fixtures = @import("../crypto/testing/certificates.zig");
    var bytes: [fixtures.bytes_max]u8 = undefined;
    const root = try fixtures.create(.{
        .subject = "root",
        .issuer = "root",
        .is_ca = true,
        .key_usage = 32,
        .subject_seed = @splat(2),
        .issuer_seed = @splat(2),
    }, &bytes);
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    engine.admit_default_trust(root, &.{.{ .start = 0, .end = root.len }});
    try std.testing.expectEqualSlices(u8, root, engine.trust_default);
    const magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000";
    const handle = try engine.start(.{ .magnet = magnet, .output_path = "unused-default-trust" });
    const slot = &engine.slots[0];
    try std.testing.expectEqual(engine.trust_default.ptr, slot.tls_roots.ptr);
    try std.testing.expectEqualSlices(u8, root, slot.options.tls_root_der);
    try engine.remove(handle);
    try std.testing.expectEqualSlices(u8, root, engine.trust_default);
}

test "engine: repeated add and remove keeps one user on the default trust" {
    const fixtures = @import("../crypto/testing/certificates.zig");
    var bytes: [fixtures.bytes_max]u8 = undefined;
    const root = try fixtures.create(.{
        .subject = "root",
        .issuer = "root",
        .is_ca = true,
        .key_usage = 32,
        .subject_seed = @splat(2),
        .issuer_seed = @splat(2),
    }, &bytes);
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    engine.admit_default_trust(root, &.{.{ .start = 0, .end = root.len }});
    const magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000";
    for (0..6) |_| {
        const handle = try engine.start(.{ .magnet = magnet, .output_path = "unused-trust-churn" });
        try engine.remove(handle);
    }
    var users_total: u32 = 0;
    for (engine.trust.users) |users| users_total += users;
    try std.testing.expectEqual(@as(u32, 1), users_total);
}

test "engine: closing under the call lock cancels a ticker blocked on that lock" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    try engine.start_ticker(1);
    engine.lock_calls();
    const ticks_locked = engine.tick_count();
    try engine.runtime.io().sleep(.fromMilliseconds(30), .awake);
    try std.testing.expectEqual(ticks_locked, engine.tick_count());
    try engine.close();
    engine.unlock_calls();
    try std.testing.expect(!engine.ticker_running());
}

test "engine: resume data with negative time totals is rejected" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    const magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000";
    const fields = [_][]const u8{ "active_time_s", "seeding_time_s", "finished_time_s" };
    inline for (fields) |field| {
        var data: resume_data.ResumeData = .{ .info_hash = @splat(0) };
        @field(data, field) = std.math.minInt(i64);
        var bytes: [2048]u8 = undefined;
        const encoded = try resume_data.encode(data, &bytes);
        try std.testing.expectError(error.InvalidResumeData, engine.start(.{
            .magnet = magnet,
            .output_path = "unused-negative-resume-times",
            .resume_data = encoded,
        }));
    }
    var accepted: resume_data.ResumeData = .{ .info_hash = @splat(0) };
    accepted.active_time_s = std.math.maxInt(i64);
    var bytes: [2048]u8 = undefined;
    const handle = try engine.start(.{
        .magnet = magnet,
        .output_path = "unused-negative-resume-times",
        .resume_data = try resume_data.encode(accepted, &bytes),
    });
    const totals = (try engine.find(handle)).totals;
    try std.testing.expectEqual(std.math.maxInt(i64), totals.active_time_s);
    try engine.remove(handle);
}

test "engine: a launch that fails after taking an active entry releases it" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    engine.incoming_tcp.status = .{
        .address = .{ .ip4 = .loopback(6881) },
        .failure = error.AddressInUse,
    };
    defer engine.incoming_tcp.status = .{};
    const magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000";
    try std.testing.expectError(error.AddressInUse, engine.start(.{
        .magnet = magnet,
        .output_path = "unused-failed-launch",
        .dynamic_selection = true,
    }));
    for (engine.slots) |*slot| {
        try std.testing.expect(slot.active == null);
        try std.testing.expect(slot.incoming.config == null);
        try std.testing.expect(slot.download_route == null);
    }
    engine.incoming_tcp.status = .{};
    const handle = try engine.start(.{
        .magnet = magnet,
        .output_path = "unused-failed-launch",
        .dynamic_selection = true,
    });
    try engine.remove(handle);
}

const V2Test = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    source: [512]u8 = undefined,
    source_length: usize = 0,
    parent: [path_bytes_max]u8 = undefined,
    parent_length: usize = 0,

    fn init(self: *V2Test) !void {
        const io = testing_io;
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init();
        errdefer self.engine.deinit();
        self.parent_length = try self.temporary.dir.realPath(io, &self.parent);
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi3e11:pieces root32:");
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash("abc", &hash, .{});
        try writer.writeAll(&hash);
        try writer.writeAll("eee12:meta versioni2e4:name1:t12:piece lengthi16384ee" ++
            "12:piece layersdee");
        self.source_length = writer.end;
    }

    fn deinit(self: *V2Test) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn path(self: *V2Test, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{
            self.parent[0..self.parent_length], name,
        });
    }
};

fn wait_v2_opened(engine: *Engine, handle: u32) !void {
    for (0..1000) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        const slot = try engine.find(handle);
        if (snapshot.progress.output_opened and slot.live.storage_ready.load(.acquire)) return;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "engine: v2 slots own metadata and paths and pause resume without v1 state access" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
        .kernel_backlog = 4,
    });
    defer listener.deinit(io);
    var first_path: [path_bytes_max]u8 = undefined;
    var second_path: [path_bytes_max]u8 = undefined;
    const first = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = listener.socket.address,
        .output_path = try fixture.path("first", &first_path),
        .timeout_ms = std.math.maxInt(u32),
    });
    const second = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = listener.socket.address,
        .output_path = try fixture.path("second", &second_path),
    });
    try std.testing.expectError(error.TransferCapacityExceeded, fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = listener.socket.address,
        .output_path = second_path[0..fixture.engine.slots[1].path_length],
    }));
    const peer_timeout_ms = fixture.engine.slots[0].v2_options.peer_timeout_ms;
    try std.testing.expectEqual(@as(?u32, 3000), peer_timeout_ms);
    @memset(&fixture.source, 0);
    @memset(&first_path, 0);
    try wait_v2_opened(fixture.engine, first);
    try wait_v2_opened(fixture.engine, second);
    const snapshot = try fixture.engine.snapshot(first);
    try std.testing.expectEqual(@as(u64, 3), snapshot.progress.total_bytes);
    var output: [8]u8 = undefined;
    const range: FileRange = .{ .file_index = 0, .offset_bytes = 0, .length_bytes = 1 };
    try std.testing.expectError(error.UnsupportedFormat, fixture.engine.metadata(first));
    try fixture.engine.prioritize(first, range);
    try std.testing.expectError(error.RangeNotReady, fixture.engine.read(first, range, &output));
    try std.testing.expectEqual(State.paused, (try fixture.engine.pause(first)).state);
    _ = try fixture.engine.resume_transfer(first);
    try wait_v2_opened(fixture.engine, first);
    try std.testing.expect(fixture.engine.slots[0].v2_options.resume_existing);
    try fixture.engine.remove(first);
    try fixture.engine.remove(second);
    try std.testing.expectError(error.InvalidTransferHandle, fixture.engine.snapshot(first));
}

test "engine: v2 invalid admission leaves capacity and generation intact" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const options: StartV2 = .{
        .torrent = "invalid",
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("unused", &path),
    };
    if (fixture.engine.start_v2(options)) |_| return error.TestUnexpectedResult else |_| {}
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    for (fixture.engine.slots) |*slot| try std.testing.expectEqual(State.empty, slot.state);
    var invalid_timeout = options;
    invalid_timeout.timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, fixture.engine.start_v2(invalid_timeout));
}

test "engine: v2 catalogue is owned available immediately and bounded by handle lifetime" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expectError(error.InvalidTransferHandle, fixture.engine.metadata_v2(0));
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("catalogue", &path),
    });
    const torrent = try fixture.engine.metadata_v2(handle);
    try std.testing.expect(torrent.source.ptr != &fixture.source);
    try std.testing.expectEqual(@as(usize, 1), torrent.files.len);
    try std.testing.expectEqual(@as(u64, 3), torrent.files[0].length_bytes);
    var expected: [32]u8 = undefined;
    const info = torrent.source[torrent.info.start..torrent.info.end];
    std.crypto.hash.sha2.Sha256.hash(info, &expected, .{});
    try std.testing.expectEqualSlices(u8, &expected, &torrent.info_hash);
    @memset(&fixture.source, 0);
    const retained = try fixture.engine.metadata_v2(handle);
    try std.testing.expectEqualSlices(u8, &expected, &retained.info_hash);
    try fixture.engine.remove(handle);
    try std.testing.expectError(error.InvalidTransferHandle, fixture.engine.metadata_v2(handle));
    const v1 = try fixture.engine.start(.{
        .magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000",
        .output_path = "unused-v2-catalogue-v1-output",
    });
    try std.testing.expectError(error.MetadataNotReady, fixture.engine.metadata_v2(v1));
    try fixture.engine.remove(v1);
    fixture.engine.deinit();
    try std.testing.expectError(error.EngineClosed, fixture.engine.metadata_v2(handle));
}

test "engine: empty v2 completes after flush with published progress and no network" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = "d4:infod9:file treed5:emptyd0:d6:lengthi0eeee12:meta versioni2e" ++
            "4:name5:empty12:piece lengthi16384ee12:piece layersdee",
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("empty", &path),
    });
    for (0..1000) |_| {
        const snapshot = try fixture.engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.state == .complete) {
            try std.testing.expectEqual(progress_module.Phase.completed, snapshot.progress.phase);
            try std.testing.expect(snapshot.progress.output_opened);
            try std.testing.expectEqual(@as(u64, 0), snapshot.progress.written_bytes);
            try std.testing.expectEqual(@as(u64, 0), snapshot.network.received_bytes);
            try std.testing.expectEqual(@as(u32, 0), snapshot.network.active_connections);
            return;
        }
        try fixture.engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

const complete_wait_ms = 10_000;

fn wait_v2_complete(engine: *Engine, handle: u32) !void {
    const io = engine.runtime.io();
    const finish_ms = Io.Clock.awake.now(io).toMilliseconds() + complete_wait_ms;
    while (Io.Clock.awake.now(io).toMilliseconds() < finish_ms) {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed)
            return (try engine.find(handle)).failure orelse error.UnexpectedTransferFailure;
        if (snapshot.state == .complete) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "engine: v2 offline resume retains verified readable storage until removal" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "resume", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "resume/a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("resume", &path),
        .resume_existing = true,
    });
    try wait_v2_complete(fixture.engine, handle);
    try fixture.engine.completion(handle);
    var bytes: [8]u8 = undefined;
    const range: FileRange = .{ .file_index = 0, .offset_bytes = 1, .length_bytes = 2 };
    try std.testing.expectEqualStrings("bc", try fixture.engine.read(handle, range, &bytes));
    try std.testing.expectError(error.TransferNotRunning, fixture.engine.prioritize(handle, range));
    var invalid = range;
    invalid.file_index = 1;
    try std.testing.expectError(
        error.InvalidFileIndex,
        fixture.engine.read(handle, invalid, &bytes),
    );
    invalid = range;
    invalid.length_bytes = 3;
    try std.testing.expectError(error.InvalidRange, fixture.engine.read(handle, invalid, &bytes));
    const file = try fixture.temporary.dir.openFile(io, "resume/a", .{ .mode = .read_write });
    defer file.close(io);
    try file.writePositionalAll(io, "x", 0);
    try std.testing.expectError(error.HashMismatch, fixture.engine.read(handle, range, &bytes));
    try std.testing.expectEqual(State.complete, (try fixture.engine.snapshot(handle)).state);
    try fixture.engine.remove(handle);
    try std.testing.expectEqual(@as(usize, 0), fixture.engine.slots.len);
    try std.testing.expectError(
        error.InvalidTransferHandle,
        fixture.engine.read(handle, range, &bytes),
    );
}

const v2_test_topic = "magnet:?xt=urn:btmh:1220" ++
    "1111111111111111111111111111111111111111111111111111111111111111";

fn wait_v2_source_failure(engine: *Engine, handle: u32) !void {
    for (0..5000) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state != .running) return error.UnexpectedTransferFailure;
        if (snapshot.network.peer_errors != 0) return;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "engine: v2 magnets own direct sources and publish no catalogue before resolution" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
        .kernel_backlog = 4,
    });
    defer listener.deinit(io);
    var bytes: [1024]u8 = undefined;
    const magnet = try std.fmt.bufPrint(
        &bytes,
        "{s}&x.pe=127.0.0.1:1&x.pe=127.0.0.1:{d}&x.pe=127.0.0.1:{d}",
        .{ v2_test_topic, listener.socket.address.getPort(), listener.socket.address.getPort() },
    );
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("magnet", &path),
    });
    @memset(&bytes, 0);
    @memset(&path, 0);
    const slot = &fixture.engine.slots[0];
    try std.testing.expect(std.mem.startsWith(u8, slot.uri[0..slot.uri_length], v2_test_topic));
    const expected: [32]u8 = @splat(0x11);
    try std.testing.expectEqualSlices(u8, &expected, &slot.v2_magnet.?.info_hash);
    try wait_v2_source_failure(fixture.engine, handle);
    try std.testing.expectError(error.TransferNotFinished, fixture.engine.completion(handle));
    try std.testing.expectError(error.MetadataNotReady, fixture.engine.metadata_v2(handle));
    var output: [1]u8 = undefined;
    const range: FileRange = .{ .file_index = 0, .offset_bytes = 0, .length_bytes = 1 };
    try std.testing.expectError(
        error.MetadataNotReady,
        fixture.engine.read(handle, range, &output),
    );
    try std.testing.expectError(error.MetadataNotReady, fixture.engine.prioritize(handle, range));
    try std.testing.expectEqual(State.paused, (try fixture.engine.pause(handle)).state);
    try std.testing.expect(!slot.v2_magnet.?.cache.resolved);
    try std.testing.expect(!slot.progress.output_opened.load(.acquire));
    try std.testing.expectEqual(State.running, (try fixture.engine.resume_transfer(handle)).state);
    try fixture.engine.remove(handle);
    try std.testing.expectError(error.InvalidTransferHandle, fixture.engine.metadata_v2(handle));
}

test "engine settings: the local web seed opt-in reaches v2 magnet exact sources" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.engine.load_state("d8:settingsd21:allow_local_web_seedsi1eee");
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = v2_test_topic ++ "&x.pe=127.0.0.1:1",
        .output_path = try fixture.path("local-web-seeds", &path),
    });
    defer fixture.engine.remove(handle) catch {};
    const slot = &fixture.engine.slots[0];
    try std.testing.expect(slot.options.allow_local_web_seeds);
    var magnet_options: v2_magnet.Options = undefined;
    magnet_options.allow_local_web_seeds = false;
    slot.apply_magnet_policy(&magnet_options);
    try std.testing.expect(magnet_options.allow_local_web_seeds);
}

test "engine: a v2 proof verdict keeps the magnet awaiting peers until the transfer deadline" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = v2_test_topic ++ "&x.pe=127.0.0.1:1",
        .output_path = try fixture.path("proof-verdict", &path),
    });
    defer fixture.engine.remove(handle) catch {};
    try std.testing.expectEqual(State.paused, (try fixture.engine.pause(handle)).state);
    const slot = &fixture.engine.slots[0];
    const cache = &slot.v2_magnet.?.cache;
    const now_ms = Io.Clock.awake.now(io).toMilliseconds();
    const deadline_ms = now_ms + 60_000;
    slot.transfer_deadline_ms = deadline_ms;
    cache.record_proof_verdict(error.MerkleRootMismatch);
    slot.conclude(io, error.MerkleRootMismatch);
    try std.testing.expect(slot.awaiting_peers.load(.acquire));
    try std.testing.expect(!slot.failure_alerted.load(.acquire));
    try std.testing.expect(visible_failure(slot.failure) == null);
    const backoff_ms = peer_wait.retry_delay_ms(slot.peer_retries);
    try std.testing.expectEqual(now_ms + backoff_ms, slot.peer_retry_due(now_ms));
    try std.testing.expectEqual(deadline_ms, slot.peer_retry_due(deadline_ms - 1));
    slot.awaiting_peers.store(false, .release);
    slot.conclude(io, error.Timeout);
    try std.testing.expectEqual(error.MerkleRootMismatch, slot.failure.?);
    try std.testing.expect(!slot.awaiting_peers.load(.acquire));
    try std.testing.expect(slot.failure_alerted.load(.acquire));
    try std.testing.expect(cache.proof_verdict == null);
    slot.conclude(io, error.Timeout);
    try std.testing.expectEqual(error.Timeout, slot.failure.?);
}

test "engine: unsupported v2 magnet routes leave slots and generation intact" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const options: Start = .{ .magnet = v2_test_topic, .output_path = "unused-v2-magnet" };
    try std.testing.expectError(error.NoPeers, fixture.engine.start(options));
    var invalid = options;
    invalid.magnet = v2_test_topic ++ "&x.pe=localhost:0";
    try std.testing.expectError(error.InvalidPort, fixture.engine.start(invalid));
    invalid.magnet = v2_test_topic ++ "&x.pe=127.0.0.1:1&so=65536";
    try std.testing.expectError(error.InvalidFileIndex, fixture.engine.start(invalid));
    invalid.magnet = v2_test_topic ++ "&x.pe=127.0.0.1:0" ++
        "&xt=urn:btih:0000000000000000000000000000000000000000";
    try std.testing.expectError(error.InvalidPort, fixture.engine.start(invalid));
    invalid.magnet = v2_test_topic ++ "&x.pe=127.0.0.1:1";
    invalid.dht_bootstrap = .{ .ip4 = .loopback(0) };
    try std.testing.expectError(error.InvalidDhtBootstrap, fixture.engine.start(invalid));
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    for (fixture.engine.slots) |*slot| try std.testing.expectEqual(State.empty, slot.state);
}

test "engine: v2 source pool saturates uniquely and larger resolver fits existing union" {
    var parameters: [magnet_module.parameters_max]magnet_module.Parameter = undefined;
    var decoded: [magnet_module.source_bytes_max]u8 = undefined;
    var bytes: [2048]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.writeAll(v2_test_topic);
    for (0..discovery.peers_max + 1) |index| try writer.print("&x.pe=127.0.0.1:{d}", .{index + 1});
    const magnet = try magnet_module.parse(writer.buffered(), .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const workspace = try std.testing.allocator.create(Admission);
    defer std.testing.allocator.destroy(workspace);
    const admitted = try v2_sources(magnet, .{
        .magnet = writer.buffered(),
        .output_path = "unused-v2-source-pool",
    }, workspace);
    try std.testing.expectEqualSlices(u8, &magnet.info_hash_v2.?, &admitted.info_hash);
    try std.testing.expect(@sizeOf(V2Workspace) <= @sizeOf(download.Workspace));
    try std.testing.expectEqual(@sizeOf(download.Workspace), Workspace.bytes_max);
}

test "engine: v2 admission accepts DNS tracker and DHT routes without network I/O" {
    const workspace = try std.testing.allocator.create(Admission);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [magnet_module.parameters_max]magnet_module.Parameter = undefined;
    var decoded: [magnet_module.source_bytes_max]u8 = undefined;
    const cases = [_][]const u8{
        v2_test_topic ++ "&x.pe=localhost:6881",
        v2_test_topic ++ "&tr=udp://localhost:6881/announce",
        v2_test_topic ++ "&tr=http://localhost:6881/announce",
        v2_test_topic,
    };
    for (cases, 0..) |uri, index| {
        const magnet = try magnet_module.parse(uri, .{
            .parameters = &parameters,
            .decoded = &decoded,
        });
        const source = try v2_sources(magnet, .{
            .magnet = uri,
            .output_path = "unused-v2-admission",
            .dht_bootstrap = if (index == 3) .{ .ip4 = .loopback(6881) } else null,
        }, workspace);
        try std.testing.expect(!source.cache.resolved);
        try std.testing.expectEqual(0, source.cache.tracker_mask);
        try std.testing.expectEqual(index == 3, source.dht_bootstrap != null);
    }
}

fn wait_seed_ready(engine: *Engine, handle: u32) !Snapshot {
    for (0..1000) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding) return snapshot;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "engine: v2 seeding owns catalogue and preserves capacity read and pause resume" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "seed", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "seed/a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const options: StartSeed = .{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("seed", &path),
        .announce_trackers = false,
    };
    const first = try fixture.engine.start_seed(options);
    const second = try fixture.engine.start_seed(options);
    try std.testing.expectError(error.TransferCapacityExceeded, fixture.engine.start_seed(options));
    const original = try fixture.engine.metadata_v2(first);
    try std.testing.expect(original.source.ptr != &fixture.source);
    const expected_hash = original.info_hash;
    @memset(&fixture.source, 0);
    @memset(&path, 0);
    const snapshot = try wait_seed_ready(fixture.engine, first);
    _ = try wait_seed_ready(fixture.engine, second);
    try std.testing.expectEqual(Mode.seed, snapshot.mode);
    try std.testing.expectEqual(@as(u64, 3), snapshot.progress.total_bytes);
    try std.testing.expectEqual(@as(u64, 3), snapshot.progress.verified_bytes);
    try std.testing.expect(snapshot.network.bound_address.?.getPort() != 0);
    const range: FileRange = .{ .file_index = 0, .offset_bytes = 0, .length_bytes = 3 };
    var output: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(first, range, &output));
    try std.testing.expectError(error.UnsupportedFormat, fixture.engine.metadata(first));
    try std.testing.expectError(error.TransferNotRunning, fixture.engine.prioritize(first, range));
    try std.testing.expectEqual(State.paused, (try fixture.engine.pause(first)).state);
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(first, range, &output));
    _ = try fixture.engine.resume_transfer(first);
    const retained = try fixture.engine.metadata_v2(first);
    try std.testing.expectEqualSlices(u8, &expected_hash, &retained.info_hash);
    _ = try wait_seed_ready(fixture.engine, first);
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(first, range, &output));
    try fixture.engine.remove(first);
    try fixture.engine.remove(second);
    try std.testing.expectError(error.InvalidTransferHandle, fixture.engine.metadata_v2(first));
}

test "engine: seed admission rejects versions private DHT and hostile limits" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var options: StartSeed = .{
        .torrent = "d4:infod12:meta versioni3eee",
        .source_path = "unused-v2-seed",
    };
    try std.testing.expectError(error.UnsupportedMetaVersion, fixture.engine.start_seed(options));
    options.torrent = fixture.source[0..fixture.source_length];
    options.connections_limit = seed.connections_max + 1;
    try std.testing.expectError(error.InvalidConnectionLimit, fixture.engine.start_seed(options));
    options.connections_limit = 0;
    options.tracker_timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, fixture.engine.start_seed(options));
    const source = fixture.source[0..fixture.source_length];
    const boundary = std.mem.indexOf(u8, source, "ee12:piece layers") orelse
        return error.TestUnexpectedResult;
    var private_source: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&private_source);
    try writer.writeAll(source[0 .. boundary + 1]);
    try writer.writeAll("7:privatei1e");
    try writer.writeAll(source[boundary + 1 ..]);
    options.torrent = writer.buffered();
    options.tracker_timeout_ms = 3000;
    options.dht_bootstrap = .{ .ip4 = .loopback(6881) };
    try std.testing.expectError(
        error.PrivateTorrentDhtForbidden,
        fixture.engine.start_seed(options),
    );
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    for (fixture.engine.slots) |*slot| try std.testing.expectEqual(State.empty, slot.state);
}

test "engine: seed format dispatch preserves v1 serving and borrowed metadata ownership" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    var bytes: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.writeAll("d4:infod6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:");
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll("ee");
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = writer.buffered(),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    @memset(&bytes, 0);
    @memset(&path, 0);
    _ = try wait_seed_ready(fixture.engine, handle);
    const catalogue = try fixture.engine.metadata(handle);
    try std.testing.expectEqual(@as(u64, 3), catalogue.length_bytes);
    try std.testing.expectError(error.UnsupportedFormat, fixture.engine.metadata_v2(handle));
    var output: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &output));
    try fixture.engine.remove(handle);
}

fn start_trusted_read_seed(fixture: *V2Test) !u32 {
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    var bytes: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.writeAll("d4:infod6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:");
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll("ee");
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = writer.buffered(),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    errdefer fixture.engine.remove(handle) catch {};
    _ = try wait_seed_ready(fixture.engine, handle);
    return handle;
}

fn overwrite_trusted_read_source(fixture: *V2Test, data: []const u8) !void {
    const io = testing_io;
    const file = try fixture.temporary.dir.openFile(io, "a", .{ .mode = .read_write });
    defer file.close(io);
    try file.writePositionalAll(io, data, 0);
}

test "engine: v1 reads of verified pieces copy the range without hashing the piece again" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const handle = try start_trusted_read_seed(&fixture);
    defer fixture.engine.remove(handle) catch {};
    const slot = try fixture.engine.find(handle);
    slot.read_trust_epoch = .fromNanoseconds(std.math.maxInt(i96));
    try overwrite_trusted_read_source(&fixture, "abx");
    var output: [2]u8 = undefined;
    try std.testing.expectEqualStrings("bx", try fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 1,
        .length_bytes = 2,
    }, &output));
}

test "engine: v1 reads hash a verified piece again when its source changed after the epoch" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const handle = try start_trusted_read_seed(&fixture);
    defer fixture.engine.remove(handle) catch {};
    const slot = try fixture.engine.find(handle);
    try std.testing.expect(slot.read_trust_epoch.nanoseconds != 0);
    const range: FileRange = .{ .file_index = 0, .offset_bytes = 1, .length_bytes = 2 };
    var output: [2]u8 = undefined;
    try std.testing.expectEqualStrings("bc", try fixture.engine.read(handle, range, &output));
    try overwrite_trusted_read_source(&fixture, "abx");
    try std.testing.expectError(error.HashMismatch, fixture.engine.read(handle, range, &output));
    try overwrite_trusted_read_source(&fixture, "abc");
    try std.testing.expectEqualStrings("bc", try fixture.engine.read(handle, range, &output));
}

fn hybrid_fixture(fixture: *V2Test) !void {
    const source = fixture.source[0..fixture.source_length];
    const files_start = std.mem.indexOf(u8, source, "12:meta version") orelse
        return error.TestUnexpectedResult;
    const pieces_start = (std.mem.indexOf(u8, source, "ee12:piece layers") orelse
        return error.TestUnexpectedResult) + 1;
    var bytes: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.writeAll(source[0..files_start]);
    try writer.writeAll("5:filesld6:lengthi3e4:pathl1:aeee");
    try writer.writeAll(source[files_start..pieces_start]);
    try writer.writeAll("6:pieces20:");
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll(source[pieces_start..]);
    @memcpy(fixture.source[0..writer.end], writer.buffered());
    fixture.source_length = writer.end;
}

fn hybrid_uri(torrent: v2_metainfo.Torrent, port: u16, wrong_hash: bool, bytes: []u8) ![]u8 {
    var v1_hash = (torrent.hybrid orelse return error.TestUnexpectedResult).info_hash;
    if (wrong_hash) v1_hash[0] ^= 1;
    return std.fmt.bufPrint(bytes, "magnet:?xt=urn:btmh:1220{s}&xt=urn:btih:{s}" ++
        "&x.pe=127.0.0.1:{d}", .{
        std.fmt.bytesToHex(&torrent.info_hash, .lower),
        std.fmt.bytesToHex(&v1_hash, .lower),
        port,
    });
}

fn hybrid_wrong_hash(fixture: *V2Test, seed_handle: u32, torrent: v2_metainfo.Torrent) !void {
    const before = try fixture.engine.snapshot(seed_handle);
    var uri: [512]u8 = undefined;
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try hybrid_uri(torrent, before.network.bound_address.?.getPort(), true, &uri),
        .output_path = try fixture.path("wrong-hybrid", &path),
    });
    for (0..1000) |_| {
        const snapshot = try fixture.engine.snapshot(handle);
        if (snapshot.state == .failed) break;
        try fixture.engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectError(error.HashMismatch, fixture.engine.completion(handle));
    const after = try fixture.engine.snapshot(seed_handle);
    try std.testing.expectEqual(
        before.network.connections_accepted + 1,
        after.network.connections_accepted,
    );
    try std.testing.expectEqual(before.network.uploaded_bytes, after.network.uploaded_bytes);
    try std.testing.expect(!fixture.engine.slots[1].live.metadata_ready.load(.acquire));
    try std.testing.expect(!fixture.engine.slots[1].progress.output_opened.load(.acquire));
    try fixture.engine.remove(handle);
}

test "engine: hybrid seed serves dual magnets and rejects wrong btih" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    try hybrid_fixture(&fixture);
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "hybrid", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "hybrid/a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("hybrid", &path),
        .announce_trackers = false,
    });
    const catalogue = try fixture.engine.metadata_v2(seed_handle);
    try std.testing.expect(catalogue.hybrid != null);
    const snapshot = try wait_seed_ready(fixture.engine, seed_handle);
    var uri: [512]u8 = undefined;
    const port = snapshot.network.bound_address.?.getPort();
    const magnet = try hybrid_uri(catalogue, port, false, &uri);
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("hybrid-output", &path),
    });
    @memset(&uri, 0);
    @memset(&path, 0);
    try wait_v2_complete(fixture.engine, handle);
    try fixture.engine.completion(handle);
    try std.testing.expect(fixture.engine.slots[1].v2_magnet.?.cache.resolved);
    const resolved = try fixture.engine.metadata_v2(handle);
    try std.testing.expectEqualSlices(u8, &catalogue.info_hash, &resolved.info_hash);
    try std.testing.expectEqualSlices(
        u8,
        &catalogue.hybrid.?.info_hash,
        &resolved.hybrid.?.info_hash,
    );
    var output: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &output));
    try fixture.engine.remove(handle);
    try hybrid_wrong_hash(&fixture, seed_handle, catalogue);
    const complete = try fixture.engine.start_v2(.{
        .torrent = catalogue.source,
        .address = snapshot.network.bound_address.?,
        .output_path = try fixture.path("hybrid-complete", &path),
    });
    try wait_v2_complete(fixture.engine, complete);
    try fixture.engine.completion(complete);
    try fixture.engine.remove(complete);
    try fixture.engine.remove(seed_handle);
}

fn btih_uri(torrent: v2_metainfo.Torrent, port: u16, selected: bool, bytes: []u8) ![]u8 {
    const hybrid = torrent.hybrid orelse return error.TestUnexpectedResult;
    return std.fmt.bufPrint(bytes, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}{s}", .{
        std.fmt.bytesToHex(&hybrid.info_hash, .lower), port,
        if (selected) "&so=0" else "",
    });
}

fn hybrid_btih_selected(fixture: *V2Test, seed_handle: u32) !void {
    const catalogue = try fixture.engine.metadata_v2(seed_handle);
    const before = try fixture.engine.snapshot(seed_handle);
    var uri: [512]u8 = undefined;
    const magnet = try btih_uri(catalogue, before.network.bound_address.?.getPort(), true, &uri);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("btih-selected", &path),
    });
    try wait_v2_complete(fixture.engine, handle);
    try fixture.engine.completion(handle);
    const selected = try fixture.engine.metadata_v2(handle);
    try std.testing.expectEqualSlices(u8, &catalogue.info_hash, &selected.info_hash);
    const snapshot = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(@as(u64, 3), snapshot.progress.total_bytes);
    try std.testing.expectEqual(@as(u32, 1), snapshot.progress.piece_count);
    try std.testing.expectEqual(
        @as(u64, 1),
        fixture.engine.slots[1].live.selected_files.load(.acquire),
    );
    try fixture.engine.remove(handle);
}

test "engine: btih hybrid publishes v2 catalogue without changing driver or borrowing callers" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    try hybrid_fixture(&fixture);
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "btih-seed", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "btih-seed/a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("btih-seed", &path),
        .announce_trackers = false,
    });
    @memset(&fixture.source, 0);
    const catalogue = try fixture.engine.metadata_v2(seed_handle);
    const snapshot = try wait_seed_ready(fixture.engine, seed_handle);
    var uri: [512]u8 = undefined;
    const magnet = try btih_uri(catalogue, snapshot.network.bound_address.?.getPort(), false, &uri);
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("btih-output", &path),
    });
    @memset(&uri, 0);
    @memset(&path, 0);
    try wait_v2_complete(fixture.engine, handle);
    try fixture.engine.completion(handle);
    try std.testing.expect(!fixture.engine.slots[1].v2);
    try std.testing.expect(fixture.engine.slots[1].hybrid_cache.catalogue != null);
    try std.testing.expectEqual(
        stream_module.Format.v2,
        try fixture.engine.slots[1].live.metadata_format(),
    );
    const resolved = try fixture.engine.metadata_v2(handle);
    try std.testing.expectEqualSlices(u8, &catalogue.info_hash, &resolved.info_hash);
    try std.testing.expectError(error.UnsupportedFormat, fixture.engine.metadata(handle));
    var output: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &output));
    try fixture.engine.remove(handle);
    try hybrid_btih_selected(&fixture, seed_handle);
    try fixture.engine.remove(seed_handle);
}

const BtihGate = struct {
    io: Io,
    server: *Io.net.Server,
    torrent: v2_metainfo.Torrent,
    waiting: std.atomic.Value(bool) = .init(false),
    connections: u8 = 0,

    fn run(self: *BtihGate) !void {
        try self.metadata_session();
        try self.data_session(true);
        try self.data_session(false);
    }

    fn channel(self: *BtihGate, connection: Io.net.Stream, bytes: []u8) !tcp.Channel {
        return .{
            .network = .{
                .io = self.io,
                .stream = connection,
                .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) } },
            },
            .frame = bytes,
            .layout = try v2_layout.layout_for(self.torrent),
        };
    }

    fn accept(self: *BtihGate) !Io.net.Stream {
        const connection = try @import("../net/tcp_deadline.zig").accept(self.io, self.server, .{
            .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) },
        });
        self.connections += 1;
        return connection;
    }

    fn metadata_session(self: *BtihGate) !void {
        const service_module = @import("../peer/metadata_service.zig");
        const connection = try self.accept();
        defer connection.close(self.io);
        var frame: [32774]u8 = undefined;
        const transport = try self.channel(connection, &frame);
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        const hybrid = self.torrent.hybrid orelse return error.TestUnexpectedResult;
        _ = try transport.accept_handshake(.{
            .reserved = reserved,
            .info_hash = hybrid.info_hash,
            .peer_id = @splat(0x29),
        }, null);
        var nodes: [128]bencode.Node = undefined;
        const raw_info = self.torrent.source[self.torrent.info.start..self.torrent.info.end];
        var service = try service_module.Service.init(raw_info, hybrid.info_hash, &nodes);
        var output: [service_module.output_bytes_max]u8 = undefined;
        try transport.send(.{ .extended = .{
            .id = 0,
            .payload = try service.handshake(&output),
        } });
        for (0..3) |_| {
            const message = try transport.receive();
            if (message != .extended) return error.TestUnexpectedResult;
            const response = try service.receive(message.extended, .{
                .nodes = &nodes,
                .output = &output,
            });
            if (response) |reply| {
                try transport.send(.{ .extended = reply });
                return;
            }
        }
        return error.TestUnexpectedResult;
    }

    fn data_session(self: *BtihGate, blocked: bool) !void {
        const connection = try self.accept();
        defer connection.close(self.io);
        var frame: [256]u8 = undefined;
        const transport = try self.channel(connection, &frame);
        _ = try transport.accept_handshake(.{
            .info_hash = self.torrent.info_hash[0..20].*,
            .peer_id = @splat(0x29),
        }, null);
        try transport.send(.{ .bitfield = "\x80" });
        try transport.send(.unchoke);
        const advertised = try transport.receive();
        try std.testing.expect(advertised == .bitfield);
        try std.testing.expectEqualSlices(u8, "\x00", advertised.bitfield);
        try std.testing.expect((try transport.receive()) == .interested);
        const message = try transport.receive();
        if (message != .request) return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(u32, 0), message.request.piece_index);
        try std.testing.expectEqual(@as(u32, 0), message.request.begin_bytes);
        try std.testing.expectEqual(@as(u32, 3), message.request.length_bytes);
        if (blocked) {
            self.waiting.store(true, .release);
            for (0..2) |_| {
                const cancelled = transport.receive() catch |err| {
                    if (err == error.EndOfStream) return;
                    return err;
                };
                try std.testing.expect(cancelled == .cancel);
                try std.testing.expectEqualDeep(message.request, cancelled.cancel);
            }
            return error.TestUnexpectedResult;
        }
        try transport.send(.{ .piece = .{
            .piece_index = 0,
            .begin_bytes = 0,
            .block = "abc",
        } });
        const completed = try transport.receive();
        try std.testing.expect(completed == .have);
        try std.testing.expectEqual(@as(u32, 0), completed.have);
    }
};

fn wait_btih_gate(engine: *Engine, handle: u32, gate: *BtihGate) !void {
    for (0..1000) |_| {
        if (gate.waiting.load(.acquire)) return;
        if ((try engine.snapshot(handle)).state == .failed) return error.UnexpectedTransferFailure;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "engine: btih hybrid pause resume keeps catalogue and bypasses metadata with owned URI" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.engine.network.encryption.out_policy = .disabled;
    try hybrid_fixture(&fixture);
    var nodes: [128]bencode.Node = undefined;
    var files: [4]v2_metainfo.File = undefined;
    var paths: [8]bencode.Span = undefined;
    const catalogue = try v2_metainfo.parse(fixture.source[0..fixture.source_length], .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var gate: BtihGate = .{ .io = io, .server = &server, .torrent = catalogue };
    var future = try io.concurrent(BtihGate.run, .{&gate});
    defer future.cancel(io) catch {};
    var uri: [512]u8 = undefined;
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try btih_uri(catalogue, server.socket.address.getPort(), false, &uri),
        .output_path = try fixture.path("btih-resume", &path),
    });
    @memset(&uri, 0);
    @memset(&path, 0);
    try wait_btih_gate(fixture.engine, handle, &gate);
    const before = try fixture.engine.metadata_v2(handle);
    var output: [3]u8 = undefined;
    const range: FileRange = .{ .file_index = 0, .offset_bytes = 0, .length_bytes = 3 };
    try std.testing.expectError(error.RangeNotReady, fixture.engine.read(handle, range, &output));
    try fixture.engine.prioritize(handle, range);
    try std.testing.expectEqual(State.paused, (try fixture.engine.pause(handle)).state);
    _ = try fixture.engine.resume_transfer(handle);
    try wait_v2_complete(fixture.engine, handle);
    const after = try fixture.engine.metadata_v2(handle);
    try std.testing.expectEqual(@intFromPtr(before.source.ptr), @intFromPtr(after.source.ptr));
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(handle, range, &output));
    try std.testing.expect(!fixture.engine.slots[0].v2);
    try std.testing.expect(fixture.engine.slots[0].options.resume_existing);
    try future.await(io);
    try std.testing.expectEqual(@as(u8, 3), gate.connections);
    try fixture.engine.remove(handle);
}

test "engine: selection validates before admission and zero mask flushes with full catalogue" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    var options: StartV2 = .{
        .torrent = fixture.source[0..fixture.source_length],
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("selected-none", &path),
        .selected_files = 2,
    };
    try std.testing.expectError(error.InvalidFileIndex, fixture.engine.start_v2(options));
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    options.selected_files = 0;
    const handle = try fixture.engine.start_v2(options);
    @memset(&path, 0);
    @memset(&fixture.source, 0);
    try wait_v2_complete(fixture.engine, handle);
    try fixture.engine.completion(handle);
    const catalogue = try fixture.engine.metadata_v2(handle);
    try std.testing.expectEqual(@as(usize, 1), catalogue.files.len);
    try std.testing.expectEqual(@as(u64, 3), catalogue.length_bytes);
    const snapshot = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(@as(u64, 0), snapshot.progress.total_bytes);
    try std.testing.expectEqual(@as(u32, 0), snapshot.progress.piece_count);
    var output: [1]u8 = undefined;
    try std.testing.expectError(error.FileNotSelected, fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 1,
    }, &output));
    try std.testing.expectError(
        error.FileNotFound,
        fixture.temporary.dir.openFile(testing_io, "selected-none/a", .{}),
    );
    try fixture.engine.remove(handle);
}

fn automatic_seed_source(fixture: *V2Test) ![]const u8 {
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "a", .data = "abc" });
    var writer: Io.Writer = .fixed(&fixture.source);
    try writer.writeAll("d4:infod6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:");
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll("ee");
    fixture.source_length = writer.end;
    return writer.buffered();
}

fn automatic_seed_magnet(engine: *Engine, handle: u32, output: []u8) ![]u8 {
    const snapshot = try wait_seed_ready(engine, handle);
    const torrent = try engine.metadata(handle);
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
        std.fmt.bytesToHex(&torrent.info_hash, .lower), snapshot.network.bound_address.?.getPort(),
    });
}

test "engine: automatic seed keeps handle catalogue storage and counters across offline resume" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    var uri: [256]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try automatic_seed_magnet(fixture.engine, source, &uri),
        .output_path = try fixture.path("auto", &path),
        .seed_after_download = .{},
    });
    @memset(&uri, 0);
    @memset(&path, 0);
    const snapshot = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectEqual(State.complete, snapshot.state);
    try std.testing.expectEqual(Mode.seed, snapshot.mode);
    try std.testing.expectEqual(@as(u64, 3), snapshot.progress.written_bytes);
    try std.testing.expectEqual(@as(u64, 3), snapshot.network.received_bytes);
    try fixture.engine.completion(handle);
    const catalogue = try fixture.engine.metadata(handle);
    try fixture.engine.remove(source);
    const paused = try fixture.engine.pause(handle);
    try std.testing.expectEqual(State.paused, paused.state);
    try fixture.temporary.dir.rename("auto", fixture.temporary.dir, "moved", testing_io);
    _ = try fixture.engine.resume_transfer(handle);
    const resumed = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectEqual(@as(u64, 3), resumed.progress.written_bytes);
    try std.testing.expectEqual(@as(u64, 3), resumed.network.received_bytes);
    try std.testing.expectEqual(
        @intFromPtr(catalogue.source.ptr),
        @intFromPtr((try fixture.engine.metadata(handle)).source.ptr),
    );
    const receiver = try fixture.engine.start(.{
        .magnet = try automatic_seed_magnet(fixture.engine, handle, &uri),
        .output_path = try fixture.path("receiver", &path),
    });
    try wait_v2_complete(fixture.engine, receiver);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(receiver, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &bytes));
    const seeded = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(@as(u64, 3), seeded.network.uploaded_bytes);
    try std.testing.expectEqual(@as(u64, 3), seeded.network.received_bytes);
    try fixture.engine.remove(receiver);
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

fn multi_file_seed_source(fixture: *V2Test) ![]const u8 {
    const io = testing_io;
    try fixture.temporary.dir.createDirPath(io, "m");
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "m/a", .data = "abc" });
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "m/b", .data = "def" });
    var writer: Io.Writer = .fixed(&fixture.source);
    try writer.writeAll("d4:infod5:filesld6:lengthi3e4:pathl1:aeed6:lengthi3e4:pathl1:beee" ++
        "4:name1:m12:piece lengthi16384e6:pieces20:");
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abcdef", &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll("ee");
    fixture.source_length = writer.end;
    return writer.buffered();
}

test "engine: paused multi-file v1 automatic seed reopens storage and keeps its port" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = try multi_file_seed_source(&fixture),
        .source_path = try fixture.path("m", &path),
        .announce_trackers = false,
    });
    var uri: [256]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try automatic_seed_magnet(fixture.engine, source, &uri),
        .output_path = try fixture.path("auto", &path),
        .seed_after_download = .{},
    });
    const listening = try wait_seed_ready(fixture.engine, handle);
    _ = try fixture.engine.pause(handle);
    const seed_slot = try fixture.engine.find(handle);
    try std.testing.expect(seed_slot.active == null);
    try std.testing.expect(!seed_slot.live.storage_ready.load(.acquire));
    _ = try fixture.engine.pause(source);
    _ = try fixture.engine.resume_transfer(source);
    _ = try wait_seed_ready(fixture.engine, source);
    _ = try fixture.engine.resume_transfer(handle);
    const resumed = try wait_seed_ready(fixture.engine, handle);
    const port = listening.network.bound_address.?.getPort();
    try std.testing.expectEqual(port, resumed.network.bound_address.?.getPort());
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("def", try fixture.engine.read(handle, .{
        .file_index = 1,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &bytes));
    try fixture.engine.remove(source);
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
}

test "engine: automatic seed admission rejects missing sources and hostile bounds" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var options: Start = .{
        .magnet = "magnet:?xt=urn:btmh:1220" ++
            "0000000000000000000000000000000000000000000000000000000000000000",
        .output_path = "unused-auto-output",
        .seed_after_download = .{},
    };
    try std.testing.expectError(error.NoPeers, fixture.engine.start(options));
    options.seed_after_download.?.peer_timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, fixture.engine.start(options));
    options.seed_after_download.?.peer_timeout_ms = 30000;
    options.dht_bootstrap = .{ .ip6 = .loopback(1) };
    try std.testing.expectError(error.AddressFamilyUnsupported, fixture.engine.start(options));
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    for (fixture.engine.slots) |*slot| try std.testing.expectEqual(State.empty, slot.state);
}

fn wait_automatic_failure(engine: *Engine, handle: u32, failure: anyerror) !Snapshot {
    for (0..1000) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) {
            try std.testing.expectEqualStrings(@errorName(failure), snapshot.error_name);
            try std.testing.expectError(failure, engine.completion(handle));
            return snapshot;
        }
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "engine: automatic seed bind failure preserves durable data and completion reports failure" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    const owner = try wait_seed_ready(fixture.engine, source);
    var uri: [256]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try automatic_seed_magnet(fixture.engine, source, &uri),
        .output_path = try fixture.path("bind-failure", &path),
        .seed_after_download = .{ .address = owner.network.bound_address.? },
    });
    const failed = try wait_automatic_failure(fixture.engine, handle, error.AddressInUse);
    try std.testing.expectEqual(@as(u64, 3), failed.progress.written_bytes);
    try std.testing.expectEqual(@as(u64, 3), failed.progress.verified_bytes);
    try std.testing.expect(!failed.network.listening);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &bytes));
    try fixture.engine.remove(handle);
    try fixture.engine.remove(source);
}

test "engine: automatic seed offline resume revalidates source before listening" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    var uri: [256]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try automatic_seed_magnet(fixture.engine, source, &uri),
        .output_path = try fixture.path("corrupt", &path),
        .seed_after_download = .{},
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    try fixture.engine.remove(source);
    _ = try fixture.engine.pause(handle);
    try fixture.temporary.dir.writeFile(testing_io, .{
        .sub_path = "corrupt",
        .data = "abd",
    });
    _ = try fixture.engine.resume_transfer(handle);
    const failed = try wait_automatic_failure(fixture.engine, handle, error.HashMismatch);
    try std.testing.expect(!failed.network.listening);
    try std.testing.expectEqual(@as(u64, 3), failed.network.received_bytes);
    try std.testing.expectEqual(@as(u64, 3), failed.progress.written_bytes);
    try fixture.engine.remove(handle);
}

fn automatic_multifile_source(fixture: *V2Test) ![]const u8 {
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "multi-source", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "multi-source/a", .data = "abc" });
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "multi-source/b", .data = "" });
    var writer: Io.Writer = .fixed(&fixture.source);
    try writer.writeAll("d4:infod5:filesld6:lengthi3e4:pathl1:aeed6:lengthi0e4:pathl1:beee" ++
        "4:name1:t12:piece lengthi16384e6:pieces20:");
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll("ee");
    fixture.source_length = writer.end;
    return writer.buffered();
}

test "engine: automatic seed preserves excluded files and accepts full selection" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = try automatic_multifile_source(&fixture),
        .source_path = try fixture.path("multi-source", &path),
        .announce_trackers = false,
    });
    var base: [256]u8 = undefined;
    const magnet = try automatic_seed_magnet(fixture.engine, source, &base);
    var uri: [320]u8 = undefined;
    var options: Start = .{
        .magnet = try std.fmt.bufPrint(&uri, "{s}&so=0", .{magnet}),
        .output_path = try fixture.path("selected-partial", &path),
        .seed_after_download = .{},
    };
    const partial = try fixture.engine.start(options);
    const partial_snapshot = try wait_seed_ready(fixture.engine, partial);
    try std.testing.expectEqual(State.complete, partial_snapshot.state);
    try std.testing.expect(partial_snapshot.progress.output_opened);
    try fixture.temporary.dir.access(testing_io, "selected-partial/a", .{});
    try std.testing.expectError(
        error.FileNotFound,
        fixture.temporary.dir.access(testing_io, "selected-partial/b", .{}),
    );
    try fixture.engine.remove(partial);
    options.magnet = try std.fmt.bufPrint(&uri, "{s}&so=0-1", .{magnet});
    options.output_path = try fixture.path("selected-full", &path);
    const accepted = try fixture.engine.start(options);
    const snapshot = try wait_seed_ready(fixture.engine, accepted);
    try std.testing.expectEqual(State.complete, snapshot.state);
    try fixture.temporary.dir.access(testing_io, "selected-full/b", .{});
    try fixture.engine.remove(accepted);
    try fixture.engine.remove(source);
}

test "engine: automatic seed BTIH hybrid preserves dynamic format through offline resume" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    try hybrid_fixture(&fixture);
    try fixture.temporary.dir.createDir(testing_io, "hybrid-auto", .default_dir);
    try fixture.temporary.dir.writeFile(testing_io, .{
        .sub_path = "hybrid-auto/a",
        .data = "abc",
    });
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("hybrid-auto", &path),
        .announce_trackers = false,
    });
    const before = try wait_seed_ready(fixture.engine, source);
    const catalogue = try fixture.engine.metadata_v2(source);
    var uri: [256]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try btih_uri(catalogue, before.network.bound_address.?.getPort(), false, &uri),
        .output_path = try fixture.path("hybrid-rejected", &path),
        .seed_after_download = .{},
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expect(!fixture.engine.slots[1].v2);
    const owned = try fixture.engine.metadata_v2(handle);
    try std.testing.expect(owned.hybrid != null);
    try fixture.engine.remove(source);
    _ = try fixture.engine.pause(handle);
    const paused_slot = try fixture.engine.find(handle);
    try std.testing.expect(paused_slot.active == null);
    var paused_bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &paused_bytes));
    _ = try fixture.engine.resume_transfer(handle);
    const resumed = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectEqual(State.complete, resumed.state);
    try std.testing.expectEqual(@as(u64, 3), resumed.network.received_bytes);
    try std.testing.expectEqual(
        @intFromPtr(owned.source.ptr),
        @intFromPtr((try fixture.engine.metadata_v2(handle)).source.ptr),
    );
    const receiver = try fixture.engine.start_v2(.{
        .torrent = owned.source,
        .address = resumed.network.bound_address.?,
        .output_path = try fixture.path("hybrid-receiver", &path),
    });
    try wait_v2_complete(fixture.engine, receiver);
    try std.testing.expectEqual(
        @as(u64, 3),
        (try fixture.engine.snapshot(handle)).network.uploaded_bytes,
    );
    try fixture.engine.remove(receiver);
    try fixture.engine.remove(handle);
}

const AutoV2Route = enum { direct, direct_hybrid, btmh, dual };

fn auto_v2_start(fixture: *V2Test, source: u32, route: AutoV2Route) !u32 {
    const before = try wait_seed_ready(fixture.engine, source);
    var path: [path_bytes_max]u8 = undefined;
    if (route == .direct or route == .direct_hybrid) return fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = before.network.bound_address.?,
        .output_path = try fixture.path("auto-v2", &path),
        .seed_after_download = .{},
    });
    const torrent = try fixture.engine.metadata_v2(source);
    var uri: [512]u8 = undefined;
    const magnet = if (route == .dual)
        try hybrid_uri(torrent, before.network.bound_address.?.getPort(), false, &uri)
    else
        try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btmh:1220{s}&x.pe=127.0.0.1:{d}", .{
            std.fmt.bytesToHex(&torrent.info_hash, .lower),
            before.network.bound_address.?.getPort(),
        });
    return fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("auto-v2", &path),
        .seed_after_download = .{},
    });
}

fn auto_v2_roundtrip(route: AutoV2Route) !void {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    if (route == .dual or route == .direct_hybrid) try hybrid_fixture(&fixture);
    try fixture.temporary.dir.createDir(testing_io, "source-v2", .default_dir);
    try fixture.temporary.dir.writeFile(testing_io, .{
        .sub_path = "source-v2/a",
        .data = "abc",
    });
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("source-v2", &path),
        .announce_trackers = false,
    });
    const handle = try auto_v2_start(&fixture, source, route);
    const complete = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectEqual(State.complete, complete.state);
    try std.testing.expectEqual(@as(u64, 3), complete.progress.written_bytes);
    try fixture.engine.completion(handle);
    const catalogue = try fixture.engine.metadata_v2(handle);
    try fixture.engine.remove(source);
    _ = try fixture.engine.pause(handle);
    const paused_slot = try fixture.engine.find(handle);
    try std.testing.expect(paused_slot.active == null);
    try std.testing.expect(!paused_slot.live.storage_ready.load(.acquire));
    _ = try fixture.engine.resume_transfer(handle);
    const resumed = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectEqual(@as(u64, 3), resumed.network.received_bytes);
    try std.testing.expectEqual(@as(u64, 3), resumed.progress.written_bytes);
    const receiver = try fixture.engine.start_v2(.{
        .torrent = catalogue.source,
        .address = resumed.network.bound_address.?,
        .output_path = try fixture.path("auto-v2-receiver", &path),
    });
    try wait_v2_complete(fixture.engine, receiver);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(receiver, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &bytes));
    try std.testing.expectEqual(
        @as(u64, 3),
        (try fixture.engine.snapshot(handle)).network.uploaded_bytes,
    );
    try fixture.engine.remove(receiver);
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

test "engine: automatic v2 hybrid direct btmh dual seed after flush and resume offline" {
    for ([_]AutoV2Route{ .direct, .direct_hybrid, .btmh, .dual }) |route| {
        try auto_v2_roundtrip(route);
    }
}

test "engine: direct automatic v2 rejects invalid selection and network options before admission" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var options: StartV2 = .{
        .torrent = fixture.source[0..fixture.source_length],
        .address = .{ .ip4 = .loopback(1) },
        .output_path = "unused-auto-v2",
        .dht_bootstrap = .{ .ip4 = .loopback(1) },
    };
    try std.testing.expectError(error.InvalidSeedOptions, fixture.engine.start_v2(options));
    options.seed_after_download = .{};
    options.selected_files = 2;
    try std.testing.expectError(
        error.InvalidFileIndex,
        fixture.engine.start_v2(options),
    );
    options.selected_files = null;
    options.dht_bootstrap = null;
    options.tls_root_der = &.{0};
    try std.testing.expectError(error.InvalidDer, fixture.engine.start_v2(options));
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    for (fixture.engine.slots) |*slot| try std.testing.expectEqual(State.empty, slot.state);
}

fn automatic_layered_source(fixture: *V2Test, data: []const u8) !void {
    const merkle = @import("../torrent/merkle.zig");
    try fixture.temporary.dir.createDir(testing_io, "layered-source", .default_dir);
    try fixture.temporary.dir.writeFile(testing_io, .{
        .sub_path = "layered-source/a",
        .data = data,
    });
    const root = try merkle.root(data);
    var writer: Io.Writer = .fixed(&fixture.source);
    try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi32769e11:pieces root32:");
    try writer.writeAll(&root);
    try writer.writeAll("eee12:meta versioni2e4:name1:t12:piece lengthi32768ee" ++
        "12:piece layersd32:");
    try writer.writeAll(&root);
    try writer.writeAll("64:");
    for (0..2) |index| {
        const begin = index * 32768;
        const hash = try merkle.piece_root(.{
            .bytes = data[begin..@min(data.len, begin + 32768)],
            .file_length_bytes = data.len,
            .piece_length_bytes = 32768,
            .piece_index = index,
        });
        try writer.writeAll(&hash);
    }
    try writer.writeAll("ee");
    fixture.source_length = writer.end;
}

fn wait_check_paused(engine: *Engine, handle: u32) !TorrentStatus {
    for (0..3000) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        if ((try engine.snapshot(handle)).state == .failed) return error.UnexpectedTransferFailure;
        if (status.paused and status.state != .checking_files and
            try engine.check_position(handle) == null) return status;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

test "engine v2 check: full seed check maps corrupt merkle pieces read-only and rechecks" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var data: [32769]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @intCast(index % 251);
    try automatic_layered_source(&fixture, &data);
    var damaged = data;
    damaged[100] ^= 0xff;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "layered-source/a", .data = &damaged });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("layered-source", &path),
        .announce_trackers = false,
        .check_full = true,
    });
    const partial = try wait_check_paused(fixture.engine, handle);
    try std.testing.expectEqual(@as(u32, 1), partial.pieces_verified);
    try std.testing.expectEqual(@as(u32, 2), partial.pieces_checked);
    try std.testing.expect(!partial.finished);
    try std.testing.expect(!try fixture.engine.have_piece(handle, 0));
    try std.testing.expect(try fixture.engine.have_piece(handle, 1));
    var check: [32769]u8 = undefined;
    const kept = try fixture.temporary.dir.readFile(io, "layered-source/a", &check);
    try std.testing.expectEqualSlices(u8, &damaged, kept);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "layered-source/a", .data = &data });
    _ = try fixture.engine.force_recheck(handle, 0);
    const repaired = try wait_check_paused(fixture.engine, handle);
    try std.testing.expectEqual(@as(u32, 2), repaired.pieces_verified);
    try std.testing.expectEqual(@as(u32, 2), repaired.pieces_checked);
    try std.testing.expect(try fixture.engine.have_piece(handle, 0));
    _ = try fixture.engine.resume_transfer(handle);
    _ = try wait_seed_ready(fixture.engine, handle);
    try fixture.engine.remove(handle);
}

test "engine v2 check: hybrid full check verifies merkle and v1 hashes then seeds" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    try hybrid_fixture(&fixture);
    try fixture.temporary.dir.createDir(io, "hybrid-check", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "hybrid-check/a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("hybrid-check", &path),
        .announce_trackers = false,
        .check_full = true,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expect(try fixture.engine.have_piece(handle, 0));
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "hybrid-check/a", .data = "abx" });
    _ = try fixture.engine.pause(handle);
    _ = try fixture.engine.force_recheck(handle, 0);
    const corrupt = try wait_check_paused(fixture.engine, handle);
    try std.testing.expectEqual(@as(u32, 0), corrupt.pieces_verified);
    try std.testing.expectEqual(@as(u32, 1), corrupt.pieces_checked);
    try std.testing.expect(!try fixture.engine.have_piece(handle, 0));
    try fixture.engine.remove(handle);
}

fn wait_pieces_checked(engine: *Engine, handle: u32, checked: u32, verified: u32) !void {
    for (0..3000) |_| {
        const status = try engine.torrent_status(handle);
        if (status.pieces_checked == checked and status.pieces_verified == verified) return;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

test "engine v2 check: a resumed v2 download counts damaged pieces as checked" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var data: [32769]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @intCast(index % 251);
    try automatic_layered_source(&fixture, &data);
    data[100] ^= 0xff;
    try fixture.temporary.dir.writeFile(testing_io, .{
        .sub_path = "layered-source/a",
        .data = &data,
    });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("layered-source", &path),
        .resume_existing = true,
    });
    try wait_pieces_checked(fixture.engine, handle, 2, 1);
    try fixture.engine.remove(handle);
}

test "engine v2 check: a resumed hybrid download counts damaged pieces as checked" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    try hybrid_fixture(&fixture);
    try fixture.temporary.dir.createDir(testing_io, "hybrid-resume", .default_dir);
    try fixture.temporary.dir.writeFile(testing_io, .{
        .sub_path = "hybrid-resume/a",
        .data = "abx",
    });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("hybrid-resume", &path),
        .resume_existing = true,
    });
    try wait_pieces_checked(fixture.engine, handle, 1, 0);
    try fixture.engine.remove(handle);
}

test "engine v2 check: a starting v2 seed counts the pieces it checks" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var data: [32769]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @intCast(index % 251);
    try automatic_layered_source(&fixture, &data);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("layered-source", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    try wait_pieces_checked(fixture.engine, handle, 2, 2);
    try fixture.engine.remove(handle);
}

const ResumeFormat = enum { v1, v2, hybrid };
const FileChange = enum { none, date, replaced, recheck, damage_served, size, missing, damaged };

const ResumeCheck = struct {
    fixture: V2Test = undefined,
    format: ResumeFormat,
    v1_source: [256]u8 = undefined,

    fn init(self: *ResumeCheck) !void {
        const io = testing_io;
        try self.fixture.init();
        errdefer self.fixture.deinit();
        if (self.format == .hybrid) try hybrid_fixture(&self.fixture);
        for (std.enums.values(FileChange)) |change| {
            try self.fixture.temporary.dir.createDir(io, @tagName(change), .default_dir);
            try self.write(change, "a", "abc");
        }
        const margin_ns = seed_mode_module.source_change_margin_ns;
        try io.sleep(.fromNanoseconds(margin_ns + 100 * std.time.ns_per_ms), .awake);
    }

    fn write(self: *ResumeCheck, change: FileChange, name: []const u8, data: []const u8) !void {
        var path: [64]u8 = undefined;
        const sub_path = try std.fmt.bufPrint(&path, "{s}/{s}", .{ @tagName(change), name });
        try self.fixture.temporary.dir.writeFile(testing_io, .{
            .sub_path = sub_path,
            .data = data,
        });
    }

    fn start(self: *ResumeCheck, change: FileChange) !u32 {
        var name: [64]u8 = undefined;
        var path: [path_bytes_max]u8 = undefined;
        const v1 = self.format == .v1;
        const source = if (v1)
            try v1_seed_source(&self.v1_source)
        else
            self.fixture.source[0..self.fixture.source_length];
        const suffix = if (v1) "/a" else "";
        const relative = try std.fmt.bufPrint(&name, "{s}{s}", .{ @tagName(change), suffix });
        const handle = try self.fixture.engine.start_seed(.{
            .torrent = source,
            .source_path = try self.fixture.path(relative, &path),
            .announce_trackers = false,
        });
        _ = try wait_seed_ready(self.fixture.engine, handle);
        return handle;
    }

    fn apply(self: *ResumeCheck, change: FileChange, handle: u32) !void {
        const dir = self.fixture.temporary.dir;
        switch (change) {
            .none, .damage_served => {},
            .date => {
                const file = try dir.openFile(testing_io, "date/a", .{ .mode = .read_write });
                defer file.close(testing_io);
                const day: Io.Timestamp = .fromNanoseconds(86400 * std.time.ns_per_s);
                try file.setTimestamps(testing_io, .{ .modify_timestamp = .{ .new = day } });
            },
            .replaced => {
                try self.write(.replaced, "next", "abc");
                try dir.rename("replaced/next", dir, "replaced/a", testing_io);
            },
            .recheck => {
                _ = try self.fixture.engine.force_recheck(handle, 0);
                _ = try wait_check_paused(self.fixture.engine, handle);
            },
            .size => try self.write(.size, "a", "abcd"),
            .missing => try dir.deleteFile(testing_io, "missing/a"),
            .damaged => try self.write(.damaged, "a", "abx"),
        }
    }

    fn resumed_unread(self: *ResumeCheck, handle: u32) !bool {
        _ = try self.fixture.engine.resume_transfer(handle);
        _ = try wait_seed_ready(self.fixture.engine, handle);
        return (try self.fixture.engine.find(handle)).files_unchanged;
    }

    fn serve_damage(self: *ResumeCheck, handle: u32) !void {
        const slot = try self.fixture.engine.find(handle);
        const lazy = if (self.format == .v1)
            &slot.work().seed_workspace().server.lazy
        else
            &slot.work().v2_seed_workspace().server.lazy;
        try std.testing.expectEqual(seed_mode_module.Outcome.drop, try lazy.record(
            testing_io,
            0,
            false,
        ));
    }

    fn check(self: *ResumeCheck, change: FileChange) !void {
        const engine = self.fixture.engine;
        const handle = try self.start(change);
        errdefer engine.remove(handle) catch {};
        try std.testing.expect(!(try engine.find(handle)).files_unchanged);
        _ = try engine.pause(handle);
        try std.testing.expect(try self.resumed_unread(handle));
        try std.testing.expect(try engine.have_piece(handle, 0));
        if (change == .damage_served) try self.serve_damage(handle);
        _ = try engine.pause(handle);
        try self.apply(change, handle);
        switch (change) {
            .none => try std.testing.expect(try self.resumed_unread(handle)),
            .date, .replaced, .damage_served => {
                try std.testing.expect(!try self.resumed_unread(handle));
            },
            .recheck => {
                try std.testing.expect(!(try engine.find(handle)).files_unchanged);
                try std.testing.expect(try self.resumed_unread(handle));
            },
            .size, .missing, .damaged => {
                try std.testing.expectError(
                    error.UnexpectedTransferFailure,
                    self.resumed_unread(handle),
                );
                try std.testing.expect(!(try engine.find(handle)).files_unchanged);
            },
        }
        try engine.remove(handle);
    }
};

fn check_resumed_seed(format: ResumeFormat) !void {
    const resumed = try std.testing.allocator.create(ResumeCheck);
    defer std.testing.allocator.destroy(resumed);
    resumed.* = .{ .format = format };
    try resumed.init();
    defer resumed.fixture.deinit();
    for (std.enums.values(FileChange)) |change| {
        errdefer std.debug.print("{t} seed, change {t}\n", .{ format, change });
        try resumed.check(change);
    }
}

test "engine check: another torrent over files already checked is checked itself" {
    const resumed = try std.testing.allocator.create(ResumeCheck);
    defer std.testing.allocator.destroy(resumed);
    resumed.* = .{ .format = .v1 };
    try resumed.init();
    defer resumed.fixture.deinit();
    const engine = resumed.fixture.engine;
    const first = try resumed.start(.none);
    var bytes: [256]u8 = undefined;
    const source = try v1_seed_source(&bytes);
    const name_index = std.mem.indexOf(u8, source, "4:name1:a").? + 8;
    bytes[name_index] = 'b';
    var path: [path_bytes_max]u8 = undefined;
    const options: StartSeed = .{
        .torrent = source,
        .source_path = try resumed.fixture.path("none/a", &path),
        .announce_trackers = false,
    };
    _ = try wait_seed_ready(engine, try engine.start_seed(options));
    const slot = try engine.find(first);
    const checked = slot.files_checked;
    try std.testing.expect(checked != null);
    try engine.remove(first);
    bytes[name_index] = 'c';
    bytes[source.len - 3] ^= 0xff;
    for ([_]?full_check.Identity{ null, checked }) |left_behind| {
        if (left_behind != null) slot.files_checked = left_behind;
        const wrong = try engine.start_seed(options);
        try std.testing.expectEqual(slot, try engine.find(wrong));
        const result = wait_seed_ready(engine, wrong);
        try std.testing.expectError(error.UnexpectedTransferFailure, result);
        try std.testing.expect(!try engine.have_piece(wrong, 0));
        try engine.remove(wrong);
    }
}

test "engine check: a resumed v1 seed reads its data again only when a file changed" {
    try check_resumed_seed(.v1);
}

test "engine check: a resumed v2 seed reads its data again only when a file changed" {
    try check_resumed_seed(.v2);
}

test "engine check: a resumed hybrid seed reads its data again only when a file changed" {
    try check_resumed_seed(.hybrid);
}

test "engine: automatic btmh keeps authenticated layers through seeding and offline resume" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var data: [32769]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @intCast(index % 251);
    try automatic_layered_source(&fixture, &data);
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("layered-source", &path),
        .announce_trackers = false,
    });
    const handle = try auto_v2_start(&fixture, source, .btmh);
    _ = try wait_seed_ready(fixture.engine, handle);
    const catalogue = try fixture.engine.metadata_v2(handle);
    const layer = catalogue.files[0].piece_layer;
    try std.testing.expectEqual(@as(u32, 64), layer.end - layer.start);
    var hashes: [64]u8 = undefined;
    @memcpy(&hashes, catalogue.source[layer.start..layer.end]);
    try fixture.engine.remove(source);
    _ = try fixture.engine.pause(handle);
    _ = try fixture.engine.resume_transfer(handle);
    const resumed = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectEqualSlices(u8, &hashes, catalogue.source[layer.start..layer.end]);
    const receiver = try fixture.engine.start_v2(.{
        .torrent = catalogue.source,
        .address = resumed.network.bound_address.?,
        .output_path = try fixture.path("layered-receiver", &path),
    });
    try wait_v2_complete(fixture.engine, receiver);
    var bytes: [32769]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &data, try fixture.engine.read(receiver, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = data.len,
    }, &bytes));
    const uploaded = (try fixture.engine.snapshot(handle)).network.uploaded_bytes;
    try std.testing.expectEqual(@as(u64, data.len), uploaded);
    try fixture.engine.remove(receiver);
    try fixture.engine.remove(handle);
}

test "engine: maximum global deadline retains a bounded direct v2 handshake" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var path: [path_bytes_max]u8 = undefined;
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    const handle = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = listener.socket.address,
        .output_path = try fixture.path("silent", &path),
        .timeout_ms = std.math.maxInt(u32),
    });
    try expect_waiting_for_peers(fixture.engine, handle);
    const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - started_ms;
    try std.testing.expect(elapsed_ms >= 2500 and elapsed_ms < 6000);
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

test "engine: uTP download transport survives pause and resume" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    const io = engine.runtime.io();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var uri: [160]u8 = undefined;
    const magnet = try std.fmt.bufPrint(
        &uri,
        "magnet:?xt=urn:btih:0000000000000000000000000000000000000000&x.pe=127.0.0.1:{d}",
        .{peer.address.getPort()},
    );
    const handle = try engine.start(.{
        .magnet = magnet,
        .output_path = "unused-utp-retention",
        .transport = .utp,
    });
    try std.testing.expectEqual(tcp.Transport.utp, engine.slots[0].options.transport);
    _ = try engine.pause(handle);
    try std.testing.expectEqual(tcp.Transport.utp, engine.slots[0].options.transport);
    _ = try engine.resume_transfer(handle);
    try std.testing.expectEqual(tcp.Transport.utp, engine.slots[0].options.transport);
    try engine.remove(handle);
}

fn wait_not_running(engine: *Engine, handle: u32) !Snapshot {
    for (0..5000) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state != .running) return snapshot;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

test "engine IP filter: uTP download refuses a blocked seed and counts the denial" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .transport = .utp,
        .announce_trackers = false,
    });
    var uri: [256]u8 = undefined;
    const magnet = try automatic_seed_magnet(fixture.engine, source, &uri);
    const first: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 0 }, .port = 0 } };
    const last: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 255, 255, 255 }, .port = 0 } };
    _ = try fixture.engine.set_ip_filter(&.{.{ .first = first, .last = last, .flags = 1 }});
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("blocked-utp", &path),
        .transport = .utp,
        .timeout_ms = 3000,
        .peer_timeout_ms = 500,
        .source_timeout_ms = 500,
    });
    const filter = fixture.engine.slots[1].options.peer_filter;
    try std.testing.expect(filter == &fixture.engine.ip_filter);
    const snapshot = try wait_not_running(fixture.engine, handle);
    try std.testing.expectEqual(State.failed, snapshot.state);
    try std.testing.expectEqual(@as(u64, 0), snapshot.progress.verified_bytes);
    try std.testing.expect((try fixture.engine.ip_filter_snapshot()).denied_checks > 0);
    try fixture.engine.remove(handle);
    try fixture.engine.remove(source);
}

test "engine holepunch: uTP swarms share the Engine multiplexer unless disabled or TCP only" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var path: [path_bytes_max]u8 = undefined;
    const relay_only = try engine.start(.{
        .magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000001",
        .output_path = try fixture.path("relay-only", &path),
        .transport = .utp,
    });
    const unshared = engine.slots[0].options.holepunch.?;
    try std.testing.expect(unshared.multiplexer == null and !unshared.accept_unsolicited_connect);
    try engine.remove(relay_only);
    const listening = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const ingress = try engine.listen_utp_snapshot();
    try std.testing.expectEqual(listening.address.?.getPort(), ingress.address.?.getPort());
    const cases = [_]struct { transport: tcp.Transport, fallback: bool, enabled: bool, set: bool }{
        .{ .transport = .utp, .fallback = false, .enabled = true, .set = true },
        .{ .transport = .tcp, .fallback = true, .enabled = true, .set = true },
        .{ .transport = .utp, .fallback = false, .enabled = false, .set = false },
        .{ .transport = .tcp, .fallback = false, .enabled = true, .set = false },
    };
    for (cases) |case| {
        const handle = try engine.start(.{
            .magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000001",
            .output_path = try fixture.path("holepunch", &path),
            .transport = case.transport,
            .transport_fallback = case.fallback,
            .swarm = .{ .holepunch = case.enabled },
        });
        const slot = try engine.find(handle);
        try std.testing.expectEqual(case.set, slot.options.holepunch != null);
        if (slot.options.holepunch) |settings| {
            try std.testing.expect(settings.multiplexer.? == &engine.utp_ingress.multiplexer);
            try std.testing.expect(settings.self_endpoints[0].eql(&ingress.address.?));
        }
        try engine.remove(handle);
    }
    try engine.listen_tcp_stop();
    try std.testing.expect((try engine.listen_utp_snapshot()).address == null);
}

test "engine holepunch: inbound uTP peers route through the TCP listener to the right torrent" {
    try test_utp_ingress_route(.{ .ip4 = .loopback(0) });
}

test "engine holepunch: inbound uTP peers reach a listener bound to one interface address" {
    const interface = @import("testing/interface_address.zig");
    try test_utp_ingress_route(try interface.first_ip4(testing_io));
}

fn test_utp_ingress_route(address: Io.net.IpAddress) !void {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = engine.runtime.io();
    _ = try engine.listen_tcp(address);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(engine, handle);
    const info_hash = (try engine.metadata(handle)).info_hash;
    const workspace = try std.testing.allocator.create(@import("../net/utp/stream.zig").Workspace);
    defer std.testing.allocator.destroy(workspace);
    const utp_stream = @import("../net/utp/stream.zig");
    var client = try utp_stream.Stream.connect(io, .{
        .address = (try engine.listen_utp_snapshot()).address.?,
        .timeout_ms = 5000,
    }, workspace);
    defer client.deinit();
    var handshake: [68]u8 = @splat(0);
    handshake[0] = 19;
    @memcpy(handshake[1..20], "BitTorrent protocol");
    @memcpy(handshake[28..48], &info_hash);
    @memcpy(handshake[48..68], "-ZT0000-holepunchtst");
    const finish_us = (try utp_stream.execution_finish(io, 5000));
    try client.write_all_until(&handshake, finish_us);
    var reply: [68]u8 = undefined;
    try client.read_all_until(&reply, finish_us);
    try std.testing.expectEqualSlices(u8, &info_hash, reply[28..48]);
    const status = try engine.listen_utp_snapshot();
    try std.testing.expectEqual(@as(u64, 1), status.accepted);
    try std.testing.expect((try engine.listen_tcp_snapshot()).dispatched >= 1);
    try std.testing.expect(engine.origins.snapshot(io).resolved >= 1);
    try engine.remove(handle);
}

test "engine: uTP automatic seed retains verified storage and transport on offline resume" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .transport = .utp,
        .announce_trackers = false,
    });
    var uri: [256]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try automatic_seed_magnet(fixture.engine, source, &uri),
        .output_path = try fixture.path("auto-utp", &path),
        .transport = .utp,
        .seed_after_download = .{},
    });
    const snapshot = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectEqual(@as(u64, 3), snapshot.progress.verified_bytes);
    try std.testing.expect(fixture.engine.slots[1].done_after_flush.load(.acquire));
    try fixture.engine.remove(source);
    _ = try fixture.engine.pause(handle);
    _ = try fixture.engine.resume_transfer(handle);
    _ = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectEqual(tcp.Transport.utp, fixture.engine.slots[1].options.transport);
    var output: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = output.len,
    }, &output));
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

test "engine: incoming uTP seed rejects scoped IPv6 before launching a service" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var options: StartSeed = .{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = "unused-utp-seed",
        .transport = .utp,
    };
    options.address = try Io.net.IpAddress.parseLiteral("[fe80::1]:0");
    try std.testing.expectError(error.ScopedAddressUnsupported, fixture.engine.start_seed(options));
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    for (fixture.engine.slots) |*slot| try std.testing.expectEqual(State.empty, slot.state);
}

test "engine: uTP direct download and automatic seeding admit unscoped IPv6 independently" {
    const peer: Io.net.IpAddress = .{ .ip6 = .loopback(1) };
    const listen: Io.net.IpAddress = .{ .ip6 = .loopback(0) };
    try validate_direct_auto(.{
        .transport = .utp,
        .address = peer,
        .torrent = "",
        .output_path = "unused-ipv6",
        .seed_after_download = .{ .address = listen },
    });
    try validate_seed(.{
        .transport = .utp,
        .address = listen,
        .torrent = "",
        .source_path = "unused-ipv6-seed",
    });
    try validate_transport(.{
        .transport = .utp,
        .magnet = "",
        .output_path = "unused-ipv6-magnet",
        .seed_after_download = .{ .address = listen },
    });
}

const CachedTorrentTest = struct {
    input: [256]u8 = undefined,
    envelope: [320]u8 = undefined,
    uri: [128]u8 = undefined,
    nodes: [64]bencode.Node = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,

    fn prepare(
        self: *CachedTorrentTest,
        options: struct { private_torrent: bool = false },
    ) !struct { source: []const u8, magnet: []const u8 } {
        var writer: Io.Writer = .fixed(&self.input);
        try writer.writeAll("d6:lengthi3e4:name4:data12:piece lengthi4e6:pieces20:");
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash("abc", &hash, .{});
        try writer.writeAll(&hash);
        if (options.private_torrent) try writer.writeAll("7:privatei1e");
        try writer.writeByte('e');
        const torrent = try torrent_module.parse_info(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
        const source = try torrent_envelope.encode(torrent, .{}, &self.envelope);
        const magnet = try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(torrent.info_hash, .lower),
        });
        return .{ .source = source, .magnet = magnet };
    }
};

fn wait_storage_admission(engine: *Engine, handle: u32) !void {
    const io = testing_io;
    for (0..1000) |_| {
        const slot = try engine.find(handle);
        if (@atomicLoad(Io.Event, &slot.live.admission, .acquire) == .waiting) return;
        if ((try engine.snapshot(handle)).state == .failed) return error.UnexpectedTransferFailure;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

fn deferred_cached_storage(dynamic: bool) !void {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var cached: CachedTorrentTest = .{};
    const imported = try cached.prepare(.{});
    const file = try fixture.temporary.dir.createFile(io, "data", .{});
    try file.writeStreamingAll(io, "abc");
    file.close(io);
    var path: [4096]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = imported.magnet,
        .torrent = imported.source,
        .output_path = try fixture.path("data", &path),
        .dynamic_selection = dynamic,
        .resume_existing = true,
        .defer_storage = true,
    });
    try wait_storage_admission(fixture.engine, handle);
    try std.testing.expect(!fixture.engine.slots[0].live.storage_ready.load(.acquire));
    try std.testing.expect(!fixture.engine.slots[0].progress.output_opened.load(.acquire));
    try std.testing.expectEqual(
        @as(u64, 0),
        (try fixture.engine.snapshot(handle)).progress.verified_bytes,
    );
    var exported: [320]u8 = undefined;
    try std.testing.expectEqualSlices(
        u8,
        imported.source,
        try fixture.engine.export_torrent(handle, &exported),
    );
    const paused = try fixture.engine.pause(handle);
    try std.testing.expectEqual(State.paused, paused.state);
    _ = try fixture.engine.resume_transfer(handle);
    try wait_storage_admission(fixture.engine, handle);
    try std.testing.expect(!fixture.engine.slots[0].live.storage_ready.load(.acquire));
    _ = try fixture.engine.admit_storage(handle);
    _ = try fixture.engine.admit_storage(handle);
    try wait_cached_completion(fixture.engine, handle);
    const snapshot = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(@as(u64, 3), snapshot.progress.verified_bytes);
    try std.testing.expectEqual(@as(u64, 0), snapshot.progress.written_bytes);
    try std.testing.expect(fixture.engine.slots[0].live.admission.isSet());
    if (dynamic) {
        _ = try fixture.engine.pause(handle);
        _ = try fixture.engine.resume_transfer(handle);
        try wait_cached_completion(fixture.engine, handle);
    }
    try fixture.engine.remove(handle);
    try std.testing.expectError(error.InvalidTransferHandle, fixture.engine.admit_storage(handle));
}

test "storage admission: cached v1 static and dynamic rehash require explicit permission" {
    try deferred_cached_storage(false);
    try deferred_cached_storage(true);
}

test "storage admission: v2 static and dynamic removal cancels before creating storage" {
    const io = testing_io;
    for ([_]bool{ false, true }) |dynamic| {
        var fixture: V2Test = undefined;
        try fixture.init();
        defer fixture.deinit();
        var path: [4096]u8 = undefined;
        const handle = try fixture.engine.start_v2(.{
            .torrent = fixture.source[0..fixture.source_length],
            .address = .{ .ip4 = .loopback(1) },
            .output_path = try fixture.path("not-admitted", &path),
            .dynamic_selection = dynamic,
            .defer_storage = true,
        });
        try wait_storage_admission(fixture.engine, handle);
        const waiting = try fixture.engine.torrent_status(handle);
        try std.testing.expectEqual(alerts.TorrentState.checking_files, waiting.state);
        try std.testing.expectError(
            error.FileNotFound,
            fixture.temporary.dir.access(io, "not-admitted", .{}),
        );
        try std.testing.expect(!fixture.engine.slots[0].live.storage_ready.load(.acquire));
        try fixture.engine.remove(handle);
        try std.testing.expectError(
            error.FileNotFound,
            fixture.temporary.dir.access(io, "not-admitted", .{}),
        );
        try fixture.engine.runtime.quiesce();
        try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
    }
}

test "storage admission: v2 deadline expires without opening output" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [4096]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("expired-admission", &path),
        .timeout_ms = 25,
        .defer_storage = true,
    });
    _ = try wait_automatic_failure(fixture.engine, handle, error.Timeout);
    try std.testing.expect(!fixture.engine.slots[0].progress.output_opened.load(.acquire));
    try std.testing.expectError(
        error.FileNotFound,
        fixture.temporary.dir.access(io, "expired-admission", .{}),
    );
    try std.testing.expectError(error.Timeout, fixture.engine.admit_storage(handle));
    try fixture.engine.remove(handle);
}

fn expect_waiting_for_peers(engine: *Engine, handle: u32) !void {
    const io = testing_io;
    const slot = try engine.find(handle);
    for (0..10_000) |_| {
        if (slot.awaiting_peers.load(.acquire) or slot.peer_retries != 0) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    } else return error.Timeout;
    const snapshot = try engine.snapshot(handle);
    try std.testing.expectEqual(State.running, snapshot.state);
    try std.testing.expectEqualStrings("", snapshot.error_name);
    try std.testing.expectError(error.TransferNotFinished, engine.completion(handle));
    try std.testing.expect(slot.failure_alerted.load(.acquire) == false);
}

fn wait_cached_completion(engine: *Engine, handle: u32) !void {
    const io = testing_io;
    const deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 3000;
    while (true) {
        engine.completion(handle) catch |err| {
            if (err != error.TransferNotFinished) return err;
            if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return error.Timeout;
            try io.sleep(.fromMilliseconds(1), .awake);
            continue;
        };
        return;
    }
}

const lsd_test_networks: [1]@import("../lsd/policy.zig").Network = .{
    .{ .address = .{ .ip4 = .loopback(0) }, .prefix_bits = 8 },
};

fn wait_lsd_metadata(engine: *Engine, handle: u32) !void {
    for (0..1000) |_| {
        _ = engine.metadata(handle) catch |err| {
            if (err != error.MetadataNotReady) return err;
            try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
            continue;
        };
        return;
    }
    return error.MetadataNotReady;
}

test "engine LSD: automatic interfaces do not advertise a loopback-only listener on LAN" {
    if (!@import("../lsd/socket.zig").multicast_supported) return error.SkipZigTest;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    if (engine.lsd_networks_failure) |failure| {
        if (failure == error.LsdInterfaceEnumerationUnsupported) return error.SkipZigTest;
        return failure;
    }
    if (engine.lsd_networks_len == 0) {
        try std.testing.expectError(error.LsdNoEligibleInterfaces, engine.lsd_start(.{}));
        return;
    }
    const torrent = try automatic_seed_source(&fixture);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_seed(.{
        .torrent = torrent,
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(engine, handle);
    const status = try engine.lsd_start(.{});
    try std.testing.expectEqual(.running, status.phase);
    try std.testing.expectEqual(engine.lsd_networks_len, status.interfaces_active);
    try std.testing.expectEqual(@as(u64, 0), status.sent_packets);
    for (0..1000) |_| {
        if ((try engine.lsd_snapshot()).poll_cycles >= 3) break;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    const active = try engine.lsd_snapshot();
    try std.testing.expect(active.poll_cycles >= 3);
    try std.testing.expectEqual(@as(u64, 0), active.sent_packets);
    const stopped = try engine.lsd_stop();
    try std.testing.expectEqual(@as(u8, 0), stopped.interfaces_active);
    try std.testing.expectEqual(@as(u64, 0), stopped.sent_packets);
}

test "engine LSD: explicit interfaces override enumeration errors and disabled needs none" {
    if (!@import("../lsd/socket.zig").multicast_supported) return error.SkipZigTest;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    engine.lsd_networks_failure = error.LsdInterfaceEnumerationUnsupported;
    try std.testing.expectError(error.LsdInterfaceEnumerationUnsupported, engine.lsd_start(.{}));
    const disabled = try engine.lsd_start(.{ .access = .{ .enabled = false } });
    try std.testing.expectEqual(.disabled, disabled.phase);
    const explicit = try engine.lsd_start(.{ .networks = &lsd_test_networks });
    try std.testing.expectEqual(.running, explicit.phase);
    _ = try engine.lsd_stop();
    engine.lsd_networks_failure = null;
    engine.lsd_networks_len = 0;
    try std.testing.expectError(error.LsdNoEligibleInterfaces, engine.lsd_start(.{}));
}

test "engine LSD: known public torrent downloads solely through multicast discovery" {
    if (!@import("../lsd/socket.zig").multicast_supported) return error.SkipZigTest;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const receiver = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(receiver);
    receiver.prepare();
    try receiver.init();
    defer receiver.deinit();
    const torrent = try automatic_seed_source(&fixture);
    var path: [path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = torrent,
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, seed_handle);
    const metadata_value = try fixture.engine.metadata(seed_handle);
    var uri: [128]u8 = undefined;
    const magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}", .{
        std.fmt.bytesToHex(&metadata_value.info_hash, .lower),
    });
    _ = try receiver.lsd_start(.{ .networks = &lsd_test_networks });
    const handle = try receiver.start(.{
        .magnet = magnet,
        .torrent = torrent,
        .output_path = try fixture.path("lsd-only-download", &path),
        .keep_discovering = true,
        .timeout_ms = 5000,
    });
    try wait_lsd_metadata(receiver, handle);
    _ = try fixture.engine.lsd_start(.{ .networks = &lsd_test_networks });
    try wait_cached_completion(receiver, handle);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try receiver.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = bytes.len,
    }, &bytes));
    const discovery_status = try receiver.lsd_snapshot();
    try std.testing.expect(discovery_status.delivered_contacts >= 1);
    try std.testing.expectEqual(@as(u64, 0), discovery_status.sent_packets);
    try std.testing.expect((try fixture.engine.lsd_snapshot()).sent_packets >= 1);
    try receiver.remove(handle);
    try fixture.engine.remove(seed_handle);
}

test "engine LSD: pause removes callback ownership before resume and slot reuse" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const source = try automatic_seed_source(&fixture);
    const handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expect(fixture.engine.lsd.subscriptions()[0] != null);
    _ = try fixture.engine.pause(handle);
    try std.testing.expect(fixture.engine.lsd.subscriptions()[0] == null);
    _ = try fixture.engine.resume_transfer(handle);
    _ = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectEqual(handle, fixture.engine.lsd.subscriptions()[0].?.handle);
    try fixture.engine.remove(handle);
    try std.testing.expect(fixture.engine.lsd.subscriptions()[0] == null);
    const replacement = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    try std.testing.expect(replacement != handle);
    try std.testing.expectEqual(replacement, fixture.engine.lsd.subscriptions()[0].?.handle);
    try fixture.engine.close();
    try std.testing.expect(!fixture.engine.lsd.initialized);
    try std.testing.expectError(error.EngineClosed, fixture.engine.lsd_snapshot());
}

test "engine LSD: known private seed neither announces nor accepts multicast contacts" {
    if (!@import("../lsd/socket.zig").multicast_supported) return error.SkipZigTest;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const original = try automatic_seed_source(&fixture);
    var writer: Io.Writer = .fixed(&fixture.source);
    writer.end = original.len - 2;
    try writer.writeAll("7:privatei1eee");
    fixture.source_length = writer.end;
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = writer.buffered(),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    const torrent = try fixture.engine.metadata(handle);
    try std.testing.expect(torrent.private_torrent);
    const io = fixture.engine.runtime.io();
    const socket_module = @import("../lsd/socket.zig");
    var peer = try socket_module.Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer peer.close(io);
    _ = try fixture.engine.lsd_start(.{ .networks = &lsd_test_networks });
    var packet: [1400]u8 = undefined;
    const encoded = try @import("../lsd/message.zig").encode(.{
        .family = .ip4,
        .port = 50002,
        .info_hashes = &.{torrent.info_hash},
        .cookie = "external-private-probe",
    }, &packet);
    try peer.send(io, encoded, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
    });
    for (0..1000) |_| {
        if ((try fixture.engine.lsd_snapshot()).received_packets != 0) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    const status = try fixture.engine.lsd_snapshot();
    try std.testing.expect(status.phase == .running and status.received_packets > 0);
    try std.testing.expectEqual(@as(u64, 0), status.sent_packets);
    try std.testing.expectEqual(@as(u64, 0), status.failed_sends);
    try std.testing.expectEqual(@as(u64, 0), status.delivered_contacts);
    try std.testing.expectEqual(
        @as(u64, 0),
        try fixture.engine.slots[0].live.peers.current_revision(io),
    );
}

fn cached_local_resume(dynamic: bool) !void {
    const io = testing_io;
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var fixture: CachedTorrentTest = .{};
    const imported = try fixture.prepare(.{});
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{});
    try file.writeStreamingAll(io, "abc");
    try file.sync(io);
    file.close(io);
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    const options: Start = .{
        .magnet = imported.magnet,
        .torrent = imported.source,
        .output_path = try std.fmt.bufPrint(&path, "{s}/data", .{parent[0..length]}),
        .dynamic_selection = dynamic,
        .resume_existing = true,
    };
    var handle = try engine.start(options);
    if (dynamic) try std.testing.expectEqual(
        @as(u32, 1),
        (try engine.file_policy(handle)).file_count,
    );
    try std.testing.expectEqual(@as(u64, 3), (try engine.metadata(handle)).length_bytes);
    try wait_cached_completion(engine, handle);
    var exported: [320]u8 = undefined;
    const snapshot = try engine.export_torrent(handle, &exported);
    try std.testing.expectEqualSlices(u8, imported.source, snapshot);
    try std.testing.expectEqual(
        @as(u32, 0),
        (try engine.snapshot(handle)).network.active_connections,
    );
    if (dynamic) {
        _ = try engine.pause(handle);
        _ = try engine.resume_transfer(handle);
    } else {
        try engine.remove(handle);
        try engine.close();
        try engine.init();
        var restarted = options;
        restarted.torrent = snapshot;
        handle = try engine.start(restarted);
    }
    try wait_cached_completion(engine, handle);
    try engine.remove(handle);
    try std.testing.expectError(
        error.InvalidTransferHandle,
        engine.export_torrent(handle, &exported),
    );
}

test "torrent envelope: static v1 cached resume completes without any peer tracker or DHT source" {
    try cached_local_resume(false);
}

test "torrent envelope: dynamic v1 cached resume completes and survives pause without discovery" {
    try cached_local_resume(true);
}

test "torrent envelope: cached admission rejects wrong hashes and private discovery before launch" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var fixture: CachedTorrentTest = .{};
    var value = try fixture.prepare(.{});
    var options: Start = .{
        .magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000",
        .torrent = value.source,
        .output_path = "unused-import-rejection",
    };
    try std.testing.expectError(error.InfoHashMismatch, engine.start(options));
    value = try fixture.prepare(.{ .private_torrent = true });
    options.magnet = value.magnet;
    options.torrent = value.source;
    try std.testing.expectError(error.PrivateTorrentUnsupported, engine.start(options));
    var nodes: [64]bencode.Node = undefined;
    const view = try torrent_envelope.decode(value.source, &nodes);
    var files: [1]torrent_module.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try torrent_module.parse_info(view.info, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var catalog: tracker_tiers.Catalog = .{};
    try catalog.append("udp://127.0.0.1:1", 0);
    var envelope: [512]u8 = undefined;
    options.torrent = try torrent_envelope.encode(torrent, catalog, &envelope);
    options.dht_bootstrap = .{ .ip4 = .loopback(1) };
    try std.testing.expectError(error.PrivateTorrentDhtForbidden, engine.start(options));
    options.dht_bootstrap = null;
    var uri: [256]u8 = undefined;
    options.magnet = try std.fmt.bufPrint(&uri, "{s}&x.pe=127.0.0.1:1", .{value.magnet});
    try std.testing.expectError(error.PrivateTorrentUnsupported, engine.start(options));
    options.magnet = try std.fmt.bufPrint(&uri, "{s}&tr=udp://127.0.0.1:2", .{value.magnet});
    try std.testing.expectError(error.PrivateTorrentUnsupported, engine.start(options));
    try std.testing.expectEqual(@as(u32, 0), engine.generation);
    for (engine.slots) |*slot| {
        try std.testing.expectEqual(State.empty, slot.state);
        try std.testing.expect(slot.future == null);
        try std.testing.expect(!slot.progress.output_opened.load(.acquire));
    }
}

const HeldCachedTracker = struct {
    socket: Io.net.Socket,
    received: std.atomic.Value(bool) = .init(false),

    fn run(self: *HeldCachedTracker, io: Io) !void {
        var bytes: [128]u8 = undefined;
        _ = try self.socket.receiveTimeout(io, &bytes, .{ .duration = .{
            .clock = .awake,
            .raw = .fromSeconds(3),
        } });
        self.received.store(true, .release);
        try io.sleep(.fromSeconds(30), .awake);
    }
};

test "torrent envelope: pending tracker cannot delay local flush incoming listener or pause" {
    const io = testing_io;
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var fixture: CachedTorrentTest = .{};
    const value = try fixture.prepare(.{});
    var remote: HeldCachedTracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(HeldCachedTracker.run, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const view = try torrent_envelope.decode(value.source, &fixture.nodes);
    const torrent = try torrent_module.parse_info(view.info, .{
        .nodes = &fixture.nodes,
        .files = &fixture.files,
        .path_components = &fixture.paths,
    });
    var url: [128]u8 = undefined;
    var catalog: tracker_tiers.Catalog = .{};
    try catalog.append(try std.fmt.bufPrint(&url, "udp://{f}", .{remote.socket.address}), 0);
    var source: [512]u8 = undefined;
    const imported = try torrent_envelope.encode(torrent, catalog, &source);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{});
    try file.writeStreamingAll(io, "abc");
    try file.sync(io);
    file.close(io);
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    const handle = try engine.start(.{
        .magnet = value.magnet,
        .torrent = imported,
        .output_path = try std.fmt.bufPrint(&path, "{s}/data", .{parent[0..length]}),
        .dynamic_selection = true,
        .resume_existing = true,
        .source_timeout_ms = 10000,
        .seed_after_download = .{ .address = .{ .ip4 = .loopback(0) } },
    });
    try wait_cached_completion(engine, handle);
    try std.testing.expect((try engine.snapshot(handle)).network.listening);
    const limit = Io.Clock.awake.now(io).toMilliseconds() + 1000;
    while (!remote.received.load(.acquire)) {
        if (Io.Clock.awake.now(io).toMilliseconds() >= limit) return error.Timeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(State.paused, (try engine.pause(handle)).state);
    try engine.remove(handle);
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
    try std.testing.expectEqual(@as(usize, 0), engine.runtime.pool.snapshot().denied);
    try std.testing.expectEqual(
        engine.runtime.pool.snapshot().calls,
        engine.runtime.pool.snapshot().releases,
    );
}

test "torrent envelope: v2 export preserves layers and import rejects layer mutations" {
    const merkle = @import("../torrent/merkle.zig");
    const data: [16385]u8 = @splat('a');
    const root = try merkle.root(&data);
    const first = try merkle.root(data[0..16384]);
    const last = try merkle.root(data[16384..]);
    var source: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi16385e11:pieces root32:");
    try writer.writeAll(&root);
    try writer.writeAll("eee12:meta versioni2e4:name1:a12:piece lengthi16384ee12:piece layersd32:");
    try writer.writeAll(&root);
    try writer.writeAll("64:");
    try writer.writeAll(&first);
    try writer.writeAll(&last);
    try writer.writeAll("ee");
    var nodes: [128]bencode.Node = undefined;
    var files: [1]v2_metainfo.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try v2_metainfo.parse(writer.buffered(), .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var output: [512]u8 = undefined;
    const exported = try export_v2(torrent, &output);
    try std.testing.expectEqualSlices(u8, writer.buffered(), exported);
    source[files[0].piece_layer.start] ^= 1;
    try std.testing.expectError(error.MerkleRootMismatch, export_v2(torrent, &output));
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var uri: [160]u8 = undefined;
    try std.testing.expectError(error.MerkleRootMismatch, engine.start(.{
        .magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btmh:1220{s}", .{
            std.fmt.bytesToHex(&torrent.info_hash, .lower),
        }),
        .torrent = writer.buffered(),
        .output_path = "unused-v2-invalid-layer",
    }));
    try std.testing.expectEqual(@as(u32, 0), engine.generation);
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
}

const CachedDataPeer = struct {
    server: *Io.net.Server,
    info_hash: [20]u8,
    starts_after: ?*Io.Event = null,
    finished: Io.Event = .unset,
    requests: std.atomic.Value(u32) = .init(0),

    fn run(self: *CachedDataPeer, io: Io) !void {
        defer self.finished.set(io);
        if (self.starts_after) |event| try event.wait(io);
        const socket = try self.server.accept(io);
        defer socket.close(io);
        var frame: [256]u8 = undefined;
        const channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = socket, .timeout = .{ .duration = .{
                .clock = .awake,
                .raw = .fromSeconds(3),
            } } },
            .frame = &frame,
            .layout = .{ .piece_count = 1, .piece_length_bytes = 4, .last_piece_length_bytes = 3 },
        };
        try channel.exchange_handshake(.{ .info_hash = self.info_hash, .peer_id = @splat(9) });
        try channel.send(.{ .bitfield = &.{0x80} });
        while (true) switch (try channel.receive()) {
            .interested => try channel.send(.unchoke),
            .request => |request| {
                try std.testing.expectEqual(@as(u32, 0), request.piece_index);
                try std.testing.expectEqual(@as(u32, 0), request.begin_bytes);
                try std.testing.expectEqual(@as(u32, 3), request.length_bytes);
                try channel.send(.{ .piece = .{
                    .piece_index = 0,
                    .begin_bytes = 0,
                    .block = "abc",
                } });
                _ = self.requests.fetchAdd(1, .release);
                return;
            },
            .bitfield, .have, .keepalive => {},
            else => return error.UnexpectedPeerMessage,
        };
    }
};

test "torrent envelope: corrupted cached resume discovers explicit data only peer after scanning" {
    const io = testing_io;
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    engine.network.encryption.out_policy = .disabled;
    var fixture: CachedTorrentTest = .{};
    const value = try fixture.prepare(.{});
    const view = try torrent_envelope.decode(value.source, &fixture.nodes);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(view.info, &hash, .{});
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var remote: CachedDataPeer = .{ .server = &server, .info_hash = hash };
    var peer = try io.concurrent(CachedDataPeer.run, .{ &remote, io });
    defer _ = peer.cancel(io) catch {};
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "zzz");
    try file.sync(io);
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    var uri: [256]u8 = undefined;
    const text = try std.fmt.bufPrint(
        &uri,
        "{s}&x.pe={f}",
        .{ value.magnet, server.socket.address },
    );
    const handle = try engine.start(.{
        .magnet = text,
        .torrent = value.source,
        .output_path = try std.fmt.bufPrint(&path, "{s}/data", .{parent[0..length]}),
        .dynamic_selection = true,
        .resume_existing = true,
        .seed_after_download = .{ .address = .{ .ip4 = .loopback(0) } },
    });
    try wait_cached_completion(engine, handle);
    try peer.await(io);
    try std.testing.expectEqual(@as(u32, 1), remote.requests.load(.acquire));
    var actual: [3]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(io, &actual, 0));
    try std.testing.expectEqualStrings("abc", &actual);
    try engine.remove(handle);
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
}

test "torrent envelope: incomplete cached resume without sources keeps waiting for peers" {
    const io = testing_io;
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var fixture: CachedTorrentTest = .{};
    const value = try fixture.prepare(.{});
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "zzz");
    try file.sync(io);
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    const handle = try engine.start(.{
        .magnet = value.magnet,
        .torrent = value.source,
        .output_path = try std.fmt.bufPrint(&path, "{s}/data", .{parent[0..length]}),
        .dynamic_selection = true,
        .resume_existing = true,
        .seed_after_download = .{ .address = .{ .ip4 = .loopback(0) } },
    });
    try expect_waiting_for_peers(engine, handle);
    try std.testing.expectEqual(
        @as(u32, 0),
        (try engine.snapshot(handle)).network.active_connections,
    );
    var actual: [3]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(io, &actual, 0));
    try std.testing.expectEqualStrings("zzz", &actual);
    try engine.remove(handle);
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
}

const MetadataReadyGate = struct {
    entered: std.atomic.Value(u32) = .init(0),
    ready: Io.Event = .unset,
    release: Io.Event = .unset,

    fn run(self: *MetadataReadyGate, io: Io) void {
        if (self.entered.fetchAdd(1, .acq_rel) + 1 == runtime_module.workers_max)
            self.ready.set(io);
        self.release.wait(io) catch {};
    }
};

test "engine: direct v2 metadata enables streaming before any worker can start" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = fixture.engine.runtime.io();
    var gate: MetadataReadyGate = .{};
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..runtime_module.tasks_max) |_|
        try group.concurrent(io, MetadataReadyGate.run, .{ &gate, io });
    try gate.ready.wait(io);
    var path: [path_bytes_max]u8 = undefined;
    try std.testing.expectError(error.ConcurrencyUnavailable, fixture.engine.start_v2(.{
        .dynamic_selection = true,
        .torrent = fixture.source[0..fixture.source_length],
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("readiness", &path),
        .selected_files = 0,
    }));
    const slot = &fixture.engine.slots[0];
    const torrent = try slot.live.metadata_v2();
    try std.testing.expectEqual(@as(u32, 1), torrent.piece_count);
    try std.testing.expectEqual(@as(u64, 0), slot.live.selected_files.load(.acquire));
    try std.testing.expect(!slot.live.storage_ready.load(.acquire));
    const access = fixture.temporary.dir.access(io, "readiness", .{});
    try std.testing.expectError(error.FileNotFound, access);
    const reservation = try slot.file_policy.reserve_range(io, .{
        .geometry = try stream_ranges.prepare(&slot.live, .{
            .file_index = 0,
            .offset_bytes = 0,
            .length_bytes = 1,
            .lookahead_bytes = 0,
        }),
        .now_ms = 0,
    });
    try std.testing.expect(reservation.token != 0);
    try std.testing.expectEqual(@as(u32, 0), reservation.required_first_piece);
    try std.testing.expectEqual(@as(u32, 1), reservation.required_end_piece);
    gate.release.set(io);
    try group.await(io);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

test "torrent envelope: imported v2 completes locally without discovery" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var nodes: [128]bencode.Node = undefined;
    var entries: [1]v2_metainfo.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try v2_metainfo.parse(fixture.source[0..fixture.source_length], .{
        .nodes = &nodes,
        .files = &entries,
        .path_components = &paths,
    });
    const file = try fixture.temporary.dir.createFile(testing_io, "a", .{});
    try file.writeStreamingAll(testing_io, "abc");
    try file.sync(testing_io);
    file.close(testing_io);
    var uri: [160]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btmh:1220{s}", .{
            std.fmt.bytesToHex(&torrent.info_hash, .lower),
        }),
        .torrent = fixture.source[0..fixture.source_length],
        .output_path = fixture.parent[0..fixture.parent_length],
        .dynamic_selection = true,
        .resume_existing = true,
    });
    try wait_cached_completion(fixture.engine, handle);
    const completed = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(@as(u64, 0), completed.network.received_bytes);
    try fixture.engine.remove(handle);
}

const PersistedTopic = enum { btmh, btih, dual };

fn persisted_v2_uri(source: []const u8, topic: PersistedTopic, output: []u8) ![]u8 {
    var nodes: [128]bencode.Node = undefined;
    const view = try torrent_envelope.decode(source, &nodes);
    var hash: [32]u8 = undefined;
    var legacy: [20]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(view.info, &hash, .{});
    std.crypto.hash.Sha1.hash(view.info, &legacy, .{});
    return switch (topic) {
        .btmh => std.fmt.bufPrint(output, "magnet:?xt=urn:btmh:1220{s}", .{
            std.fmt.bytesToHex(&hash, .lower),
        }),
        .btih => std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(&legacy, .lower),
        }),
        .dual => std.fmt.bufPrint(output, "magnet:?xt=urn:btmh:1220{s}&xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(&hash, .lower), std.fmt.bytesToHex(&legacy, .lower),
        }),
    };
}

fn persisted_v2_local(hybrid: bool, dynamic: bool, topic: PersistedTopic) !void {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    if (hybrid) try hybrid_fixture(&fixture);
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    var uri: [256]u8 = undefined;
    const source = fixture.source[0..fixture.source_length];
    const options: Start = .{
        .magnet = try persisted_v2_uri(source, topic, &uri),
        .torrent = source,
        .output_path = fixture.parent[0..fixture.parent_length],
        .dynamic_selection = dynamic,
        .resume_existing = true,
        .seed_after_download = .{ .address = .{ .ip4 = .loopback(0) } },
    };
    var handle = try fixture.engine.start(options);
    try wait_cached_completion(fixture.engine, handle);
    var exported: [1024]u8 = undefined;
    const bundle = try fixture.engine.export_torrent(handle, &exported);
    try std.testing.expectEqualSlices(u8, source, bundle);
    _ = try fixture.engine.pause(handle);
    _ = try fixture.engine.resume_transfer(handle);
    try wait_cached_completion(fixture.engine, handle);
    try fixture.engine.remove(handle);
    try fixture.engine.close();
    try fixture.engine.init();
    var restarted = options;
    restarted.torrent = bundle;
    handle = try fixture.engine.start(restarted);
    try wait_cached_completion(fixture.engine, handle);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &bytes));
    const completed = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(@as(u64, 0), completed.network.received_bytes);
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

test "torrent envelope: v2 hybrid all namespaces static and dynamic survive local restart" {
    for ([_]bool{ false, true }) |dynamic| {
        try persisted_v2_local(false, dynamic, .btmh);
        try persisted_v2_local(true, dynamic, .btmh);
        try persisted_v2_local(true, dynamic, .btih);
        try persisted_v2_local(true, dynamic, .dual);
    }
}

test "torrent envelope: imported v2 repairs from explicit data only peer after local scan" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.engine.network.encryption.out_policy = .disabled;
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "zzz" });
    var uri: [256]u8 = undefined;
    const source = fixture.source[0..fixture.source_length];
    const magnet = try persisted_v2_uri(source, .btmh, &uri);
    var nodes: [128]bencode.Node = undefined;
    const view = try torrent_envelope.decode(source, &nodes);
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(view.info, &hash, .{});
    var rejected_server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer rejected_server.deinit(io);
    var rejected: CachedDataPeer = .{ .server = &rejected_server, .info_hash = @splat(0) };
    var rejected_task = try io.concurrent(CachedDataPeer.run, .{ &rejected, io });
    defer _ = rejected_task.cancel(io) catch {};
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var remote: CachedDataPeer = .{
        .server = &server,
        .info_hash = hash[0..20].*,
        .starts_after = &rejected.finished,
    };
    var remote_task = try io.concurrent(CachedDataPeer.run, .{ &remote, io });
    defer _ = remote_task.cancel(io) catch {};
    var address_uri: [320]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try std.fmt.bufPrint(&address_uri, "{s}&x.pe=127.0.0.1:{d}&x.pe=127.0.0.1:{d}", .{
            magnet, rejected_server.socket.address.getPort(), server.socket.address.getPort(),
        }),
        .torrent = source,
        .output_path = fixture.parent[0..fixture.parent_length],
        .dynamic_selection = true,
        .resume_existing = true,
    });
    try wait_cached_completion(fixture.engine, handle);
    try remote_task.await(io);
    try std.testing.expectError(error.InfoHashMismatch, rejected_task.await(io));
    try std.testing.expectEqual(@as(u32, 0), rejected.requests.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), remote.requests.load(.acquire));
    const completed = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(@as(u64, 3), completed.progress.written_bytes);
    try fixture.engine.remove(handle);
}

test "torrent envelope: imported v2 rejects wrong identities before any worker or output" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var uri: [256]u8 = undefined;
    const source = fixture.source[0..fixture.source_length];
    var options: Start = .{
        .magnet = try persisted_v2_uri(source, .btih, &uri),
        .torrent = source,
        .output_path = "unused-v2-persisted-hostile",
    };
    try std.testing.expectError(error.InfoHashMismatch, fixture.engine.start(options));
    options.magnet = try persisted_v2_uri(source, .btmh, &uri);
    uri[options.magnet.len - 1] = if (uri[options.magnet.len - 1] == '0') '1' else '0';
    try std.testing.expectError(error.InfoHashMismatch, fixture.engine.start(options));
    try hybrid_fixture(&fixture);
    options.torrent = fixture.source[0..fixture.source_length];
    options.magnet = try persisted_v2_uri(options.torrent.?, .dual, &uri);
    uri[options.magnet.len - 1] = if (uri[options.magnet.len - 1] == '0') '1' else '0';
    try std.testing.expectError(error.InfoHashMismatch, fixture.engine.start(options));
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
    const access = Io.Dir.cwd().access(testing_io, options.output_path, .{});
    try std.testing.expectError(error.FileNotFound, access);
}

const deadline_test_timeout_ms: u32 = 2500;

const DeadlineTest = struct { started_ms: i64, timeout_ms: u32 = deadline_test_timeout_ms };

fn expect_deadline_timeout(engine: *Engine, handle: u32, options: DeadlineTest) !void {
    const io = testing_io;
    const guard_ms = options.started_ms + options.timeout_ms + 3000;
    var snapshot = try engine.snapshot(handle);
    while (snapshot.state != .failed) : (snapshot = try engine.snapshot(handle)) {
        if (Io.Clock.awake.now(io).toMilliseconds() >= guard_ms) return error.TestUnexpectedResult;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - options.started_ms;
    try std.testing.expectEqualStrings("Timeout", snapshot.error_name);
    try std.testing.expectError(error.Timeout, engine.completion(handle));
    try std.testing.expect(elapsed_ms >= options.timeout_ms);
    try std.testing.expect(elapsed_ms < options.timeout_ms + peer_wait.retry_ms_min);
}

test "engine deadline: a v1 transfer without peers fails with Timeout at its first deadline" {
    const io = testing_io;
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var fixture: CachedTorrentTest = .{};
    const value = try fixture.prepare(.{});
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    const handle = try engine.start(.{
        .magnet = value.magnet,
        .torrent = value.source,
        .output_path = try std.fmt.bufPrint(&path, "{s}/data", .{parent[0..length]}),
        .timeout_ms = deadline_test_timeout_ms,
    });
    try expect_waiting_for_peers(engine, handle);
    try expect_deadline_timeout(engine, handle, .{ .started_ms = started_ms });
    try std.testing.expect((try engine.find(handle)).peer_retries >= 1);
    try engine.remove(handle);
}

test "engine deadline: a v2 transfer without peers fails with Timeout at its first deadline" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var uri: [256]u8 = undefined;
    var path: [path_bytes_max]u8 = undefined;
    const source = fixture.source[0..fixture.source_length];
    const started_ms = Io.Clock.awake.now(testing_io).toMilliseconds();
    const handle = try fixture.engine.start(.{
        .magnet = try persisted_v2_uri(source, .btmh, &uri),
        .torrent = source,
        .output_path = try fixture.path("deadline-v2", &path),
        .timeout_ms = deadline_test_timeout_ms,
    });
    try expect_waiting_for_peers(fixture.engine, handle);
    try expect_deadline_timeout(fixture.engine, handle, .{ .started_ms = started_ms });
    try std.testing.expect((try fixture.engine.find(handle)).peer_retries >= 1);
    try fixture.engine.remove(handle);
}

test "engine deadline: a v2 peer that never answers is retried until the deadline" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var path: [path_bytes_max]u8 = undefined;
    const timeout_ms = 5000;
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    const handle = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = listener.socket.address,
        .output_path = try fixture.path("silent-peer", &path),
        .timeout_ms = timeout_ms,
    });
    defer fixture.engine.remove(handle) catch {};
    try expect_waiting_for_peers(fixture.engine, handle);
    const slot = try fixture.engine.find(handle);
    try std.testing.expectEqual(error.PeerTimeout, slot.failure.?);
    try std.testing.expect(!slot.failure_alerted.load(.acquire));
    try expect_deadline_timeout(fixture.engine, handle, .{
        .started_ms = started_ms,
        .timeout_ms = timeout_ms,
    });
    try std.testing.expect(slot.peer_retries >= 1);
    try std.testing.expect(slot.failure_alerted.load(.acquire));
}

test "engine deadline: a direct v2 peer is dialed again until it answers" {
    const io = testing_io;
    for ([_]bool{ false, true }) |keep_discovering| {
        var fixture: V2Test = undefined;
        try fixture.init();
        defer fixture.deinit();
        var ignoring: @import("testing/ignoring_peer.zig").Peer = .{};
        try ignoring.open(io);
        defer ignoring.close(io);
        try fixture.engine.start_ticker(20);
        const source = fixture.source[0..fixture.source_length];
        var path: [path_bytes_max]u8 = undefined;
        const handle = start: {
            fixture.engine.lock_calls();
            defer fixture.engine.unlock_calls();
            break :start try fixture.engine.start_v2(.{
                .torrent = source,
                .address = ignoring.address,
                .transport = .utp,
                .output_path = try fixture.path("ignored-twice", &path),
                .keep_discovering = keep_discovering,
            });
        };
        try ignoring.ignore(io, 3);
        fixture.engine.stop_ticker();
        defer fixture.engine.remove(handle) catch {};
        try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
        ignoring.close(io);
        const seeding = try fixture.engine.start_seed(.{
            .torrent = source,
            .source_path = fixture.parent[0..fixture.parent_length],
            .transport = .utp,
            .address = ignoring.address,
            .announce_trackers = false,
        });
        defer fixture.engine.remove(seeding) catch {};
        try wait_v2_complete(fixture.engine, handle);
    }
}

test "engine deadline: polling only completion expires a silent v2 peer" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = listener.socket.address,
        .output_path = try fixture.path("polled-completion", &path),
        .timeout_ms = 5000,
    });
    defer fixture.engine.remove(handle) catch {};
    for (0..complete_wait_ms) |_| {
        fixture.engine.completion(handle) catch |err| {
            if (err != error.TransferNotFinished) {
                try std.testing.expectEqual(error.Timeout, err);
                break;
            }
        };
        try io.sleep(.fromMilliseconds(1), .awake);
    } else return error.TransferNotFinished;
    try std.testing.expect((try fixture.engine.find(handle)).peer_retries >= 1);
}

test "engine deadline: a v2 uTP peer that ignores the first connection is retried to completion" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const ignoring = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    var ignoring_open = true;
    defer if (ignoring_open) ignoring.close(io);
    const source = fixture.source[0..fixture.source_length];
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = source,
        .address = ignoring.address,
        .transport = .utp,
        .output_path = try fixture.path("ignored-connection", &path),
    });
    defer fixture.engine.remove(handle) catch {};
    try expect_waiting_for_peers(fixture.engine, handle);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    ignoring.close(io);
    ignoring_open = false;
    const seeding = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = fixture.parent[0..fixture.parent_length],
        .transport = .utp,
        .address = ignoring.address,
        .announce_trackers = false,
    });
    defer fixture.engine.remove(seeding) catch {};
    try wait_v2_complete(fixture.engine, handle);
    try std.testing.expect((try fixture.engine.find(handle)).peer_retries >= 1);
}

test "engine deadline: a refused v2 output stays failed instead of waiting for peers" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "occupied", .data = "x" });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = listener.socket.address,
        .output_path = try fixture.path("occupied/data", &path),
    });
    defer fixture.engine.remove(handle) catch {};
    const slot = try fixture.engine.find(handle);
    for (0..10_000) |_| {
        if ((try fixture.engine.snapshot(handle)).state == .failed) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    } else return error.TestUnexpectedResult;
    try std.testing.expect(!slot.awaiting_peers.load(.acquire));
    try std.testing.expect(slot.failure_alerted.load(.acquire));
    try std.testing.expectEqual(@as(u8, 0), slot.peer_retries);
}

test "engine deadline: a tracker that never answers keeps magnets waiting for peers" {
    const io = testing_io;
    const tracker = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer tracker.close(io);
    for ([_][]const u8{
        "magnet:?xt=urn:btih:1111111111111111111111111111111111111111",
        v2_test_topic,
    }) |topic| {
        var fixture: V2Test = undefined;
        try fixture.init();
        defer fixture.deinit();
        var uri: [256]u8 = undefined;
        var path: [path_bytes_max]u8 = undefined;
        const handle = try fixture.engine.start(.{
            .magnet = try std.fmt.bufPrint(&uri, "{s}&tr=udp://127.0.0.1:{d}", .{
                topic, tracker.address.getPort(),
            }),
            .output_path = try fixture.path("silent-tracker", &path),
            .source_timeout_ms = 200,
        });
        defer fixture.engine.remove(handle) catch {};
        try expect_waiting_for_peers(fixture.engine, handle);
    }
}

test "engine deadline: resuming a paused waiting transfer arms a new deadline" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var uri: [256]u8 = undefined;
    var path: [path_bytes_max]u8 = undefined;
    const source = fixture.source[0..fixture.source_length];
    const handle = try fixture.engine.start(.{
        .magnet = try persisted_v2_uri(source, .btmh, &uri),
        .torrent = source,
        .output_path = try fixture.path("deadline-resume", &path),
        .timeout_ms = deadline_test_timeout_ms,
    });
    defer fixture.engine.remove(handle) catch {};
    try expect_waiting_for_peers(fixture.engine, handle);
    const slot = try fixture.engine.find(handle);
    const first_deadline_ms = slot.transfer_deadline_ms;
    _ = try fixture.engine.pause(handle);
    try std.testing.expectEqual(State.paused, slot.state);
    try std.testing.expect(!slot.awaiting_peers.load(.acquire));
    try testing_io.sleep(.fromMilliseconds(20), .awake);
    const resumed_ms = Io.Clock.awake.now(testing_io).toMilliseconds();
    _ = try fixture.engine.resume_transfer(handle);
    try std.testing.expect(slot.transfer_deadline_ms > first_deadline_ms);
    try std.testing.expect(slot.transfer_deadline_ms >= resumed_ms + deadline_test_timeout_ms);
    try expect_deadline_timeout(fixture.engine, handle, .{ .started_ms = resumed_ms });
}

test "torrent envelope: incomplete imported v2 without discovery waits after scan" {
    for ([_]bool{ false, true }) |dynamic| {
        var fixture: V2Test = undefined;
        try fixture.init();
        defer fixture.deinit();
        try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "a", .data = "zzz" });
        var uri: [256]u8 = undefined;
        const source = fixture.source[0..fixture.source_length];
        const handle = try fixture.engine.start(.{
            .magnet = try persisted_v2_uri(source, .btmh, &uri),
            .torrent = source,
            .output_path = fixture.parent[0..fixture.parent_length],
            .dynamic_selection = dynamic,
            .resume_existing = true,
        });
        try expect_waiting_for_peers(fixture.engine, handle);
        const failed = try fixture.engine.snapshot(handle);
        try std.testing.expectEqual(@as(u64, 0), failed.network.received_bytes);
        try std.testing.expectEqual(@as(u64, 0), failed.progress.written_bytes);
        try fixture.engine.remove(handle);
        try fixture.engine.runtime.quiesce();
        try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
    }
}

test "torrent envelope: imported v2 flush and listener precede a retained tracker request" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    var remote: HeldCachedTracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
    };
    defer remote.socket.close(io);
    var task = try io.concurrent(HeldCachedTracker.run, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    var uri: [256]u8 = undefined;
    var nodes: [128]bencode.Node = undefined;
    var view = try torrent_envelope.decode(fixture.source[0..fixture.source_length], &nodes);
    var url: [128]u8 = undefined;
    try view.catalog.append(try std.fmt.bufPrint(&url, "udp://{f}", .{remote.socket.address}), 0);
    var imported: [1024]u8 = undefined;
    const source = try torrent_envelope.encode_view(view, &imported);
    const handle = try fixture.engine.start(.{
        .magnet = try persisted_v2_uri(source, .btmh, &uri),
        .torrent = source,
        .output_path = fixture.parent[0..fixture.parent_length],
        .dynamic_selection = true,
        .resume_existing = true,
        .source_timeout_ms = 10000,
        .seed_after_download = .{ .address = .{ .ip4 = .loopback(0) } },
    });
    try wait_cached_completion(fixture.engine, handle);
    try std.testing.expect((try fixture.engine.snapshot(handle)).network.listening);
    const limit = Io.Clock.awake.now(io).toMilliseconds() + 1000;
    while (!remote.received.load(.acquire)) {
        if (Io.Clock.awake.now(io).toMilliseconds() >= limit) return error.Timeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    var exported: [1024]u8 = undefined;
    const encoded = try fixture.engine.export_torrent(handle, &exported);
    try std.testing.expectEqualSlices(u8, source, encoded);
    _ = try fixture.engine.pause(handle);
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
    try std.testing.expectEqual(@as(usize, 0), fixture.engine.runtime.pool.snapshot().denied);
}

test "torrent envelope: private imported v2 rejects unauthorized discovery synchronously" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const source = fixture.source[0..fixture.source_length];
    const end = std.mem.indexOf(u8, source, "ee12:piece layers") orelse
        return error.TestUnexpectedResult;
    var bytes: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.writeAll(source[0 .. end + 1]);
    try writer.writeAll("7:privatei1e");
    try writer.writeAll(source[end + 1 ..]);
    var uri: [512]u8 = undefined;
    var options: Start = .{
        .magnet = try persisted_v2_uri(writer.buffered(), .btmh, &uri),
        .torrent = writer.buffered(),
        .output_path = "unused-private-v2-import",
    };
    try std.testing.expectError(error.PrivateTorrentUnsupported, fixture.engine.start(options));
    options.dht_bootstrap = .{ .ip4 = .loopback(1234) };
    try std.testing.expectError(error.PrivateTorrentDhtForbidden, fixture.engine.start(options));
    options.dht_bootstrap = null;
    var nodes: [128]bencode.Node = undefined;
    var view = try torrent_envelope.decode(writer.buffered(), &nodes);
    try view.catalog.append("udp://127.0.0.1:1234/allowed", 0);
    var imported: [1024]u8 = undefined;
    options.torrent = try torrent_envelope.encode_view(view, &imported);
    var unauthorized: [768]u8 = undefined;
    options.magnet = try std.fmt.bufPrint(&unauthorized, "{s}&tr=udp://127.0.0.1:1235/outside", .{
        options.magnet,
    });
    try std.testing.expectError(error.PrivateTorrentUnsupported, fixture.engine.start(options));
    options.magnet = try std.fmt.bufPrint(&unauthorized, "{s}&x.pe=127.0.0.1:1235", .{
        try persisted_v2_uri(writer.buffered(), .btmh, &uri),
    });
    try std.testing.expectError(error.PrivateTorrentUnsupported, fixture.engine.start(options));
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

fn standalone_v2_export_preserves_seed(hybrid: bool, transport: tcp.Transport) !void {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    if (hybrid) try hybrid_fixture(&fixture);
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "seed-export", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "seed-export/a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const seeder = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("seed-export", &path),
        .transport = transport,
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, seeder);
    const before = try fixture.engine.metadata_v2(seeder);
    const file = before.files[0];
    const component = before.path_components[0];
    var output: [1024]u8 = undefined;
    const exported = try fixture.engine.export_torrent(seeder, &output);
    const after = try fixture.engine.metadata_v2(seeder);
    try std.testing.expectEqualDeep(file, after.files[0]);
    try std.testing.expectEqualDeep(component, after.path_components[0]);
    try std.testing.expectEqualSlices(u8, fixture.source[0..fixture.source_length], exported);
    const receiver = try fixture.engine.start_v2(.{
        .torrent = exported,
        .address = ready.network.bound_address.?,
        .output_path = try fixture.path("export-receiver", &path),
        .transport = transport,
    });
    try wait_v2_complete(fixture.engine, receiver);
    const completed = try fixture.engine.snapshot(seeder);
    try std.testing.expectEqual(@as(u64, 3), completed.network.uploaded_bytes);
    try fixture.engine.remove(receiver);
    try fixture.engine.remove(seeder);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

test "torrent envelope: standalone v2 hybrid export preserves live metadata and TCP uTP upload" {
    for ([_]bool{ false, true }) |hybrid|
        for ([_]tcp.Transport{ .tcp, .utp }) |transport|
            try standalone_v2_export_preserves_seed(hybrid, transport);
}

test "torrent envelope: complete cached v2 without incoming listener remains tracker offline" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    const tracker = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer tracker.close(io);
    var nodes: [128]bencode.Node = undefined;
    var view = try torrent_envelope.decode(fixture.source[0..fixture.source_length], &nodes);
    var url: [128]u8 = undefined;
    try view.catalog.append(try std.fmt.bufPrint(&url, "udp://{f}", .{tracker.address}), 0);
    var imported: [1024]u8 = undefined;
    const source = try torrent_envelope.encode_view(view, &imported);
    var uri: [256]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try persisted_v2_uri(source, .btmh, &uri),
        .torrent = source,
        .output_path = fixture.parent[0..fixture.parent_length],
        .dynamic_selection = true,
        .resume_existing = true,
    });
    try wait_cached_completion(fixture.engine, handle);
    var packet: [128]u8 = undefined;
    const unexpected = tracker.receiveTimeout(io, &packet, .{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(100),
    } });
    try std.testing.expectError(error.Timeout, unexpected);
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

test "engine: managed source-less v2 discovery survives pause and resumes without storage" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = v2_test_topic,
        .output_path = try fixture.path("pending-v2", &path),
        .keep_discovering = true,
        .timeout_ms = 5000,
    });
    const io = testing_io;
    try io.sleep(.fromMilliseconds(30), .awake);
    try std.testing.expectEqual(State.running, (try fixture.engine.snapshot(handle)).state);
    try std.testing.expectEqual(State.paused, (try fixture.engine.pause(handle)).state);
    try std.testing.expect(fixture.engine.slots[0].live.keep_discovering);
    try std.testing.expectEqual(State.running, (try fixture.engine.resume_transfer(handle)).state);
    try io.sleep(.fromMilliseconds(30), .awake);
    try std.testing.expectEqual(State.running, (try fixture.engine.snapshot(handle)).state);
    try std.testing.expect(fixture.engine.slots[0].live.keep_discovering);
    try std.testing.expect(!fixture.engine.slots[0].progress.output_opened.load(.acquire));
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

const RateCase = struct {
    transport: tcp.Transport,
    format: stream_module.Format,
    staged: bool = false,
};

fn test_download_rate(options: RateCase) !void {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = engine.runtime.io();
    const seed_handle = try rate_seed(&fixture, options);
    try engine.rates.configure(io, 0, .{ .download_limit_bytes_s = 0 });
    const handle = try rate_download(&fixture, seed_handle, options.transport, options.format);
    try io.sleep(.fromMilliseconds(3300), .awake);
    const stalled = try engine.snapshot(handle);
    try std.testing.expectEqual(State.running, stalled.state);
    try std.testing.expectEqual(@as(u64, 0), stalled.network.received_bytes);
    try std.testing.expectEqual(@as(u32, 0), stalled.network.peer_errors);
    const scope = (try engine.find(handle)).live.rate_scope.?;
    try scope.controller.configure(io, scope.index, .{ .download_limit_bytes_s = 0 });
    _ = try engine.pause(handle);
    _ = try engine.resume_transfer(handle);
    try engine.rates.configure(io, 0, .{ .download_limit_bytes_s = 3 });
    try io.sleep(.fromMilliseconds(75), .awake);
    try std.testing.expectEqual(@as(u64, 0), (try engine.snapshot(handle)).network.received_bytes);
    try scope.controller.configure(io, scope.index, .{ .download_limit_bytes_s = 3 });
    try wait_v2_complete(engine, handle);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &bytes));
    try std.testing.expectEqual(
        @as(u64, 3),
        (try engine.snapshot(seed_handle)).network.uploaded_bytes,
    );
    try engine.remove(handle);
    try engine.remove(seed_handle);
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
}

test "rate network: v2 TCP blocks requests without expiring the healthy peer" {
    try test_download_rate(.{ .transport = .tcp, .format = .v2 });
}

test "rate network: v2 uTP keeps transport pumping while data requests are blocked" {
    try test_download_rate(.{ .transport = .utp, .format = .v2 });
}

fn rate_seed(fixture: *V2Test, options: RateCase) !u32 {
    if (options.format == .v1) {
        _ = try automatic_seed_source(fixture);
    } else {
        const io = fixture.engine.runtime.io();
        try fixture.temporary.dir.createDir(io, "seed", .default_dir);
        try fixture.temporary.dir.writeFile(io, .{ .sub_path = "seed/a", .data = "abc" });
    }
    if (options.staged) try rate_large_piece(fixture);
    var path: [path_bytes_max]u8 = undefined;
    return fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .transport = options.transport,
        .source_path = try fixture.path(if (options.format == .v1) "a" else "seed", &path),
        .announce_trackers = false,
        .peer_timeout_ms = 10000,
    });
}

const rate_peer_timeout_ms: u32 = if (builtin.os.tag == .windows) 1000 else 300;

fn rate_download(
    fixture: *V2Test,
    seed_handle: u32,
    transport: tcp.Transport,
    format: stream_module.Format,
) !u32 {
    var path: [path_bytes_max]u8 = undefined;
    const output_path = try fixture.path("download", &path);
    const source = fixture.source[0..fixture.source_length];
    if (format == .v1) {
        var uri: [256]u8 = undefined;
        return fixture.engine.start(.{
            .magnet = try automatic_seed_magnet(fixture.engine, seed_handle, &uri),
            .torrent = source,
            .transport = transport,
            .output_path = output_path,
            .peer_timeout_ms = rate_peer_timeout_ms,
            .timeout_ms = 10000,
        });
    }
    const ready = try wait_seed_ready(fixture.engine, seed_handle);
    return fixture.engine.start_v2(.{
        .torrent = source,
        .transport = transport,
        .address = ready.network.bound_address.?,
        .output_path = output_path,
        .timeout_ms = 10000,
    });
}

test "rate network: v1 TCP quota waits preserve controls and resume" {
    try test_download_rate(.{ .transport = .tcp, .format = .v1 });
}

test "rate network: v1 uTP quota waits preserve transport progress and resume" {
    try test_download_rate(.{ .transport = .utp, .format = .v1 });
}

test "rate lifecycle: reuse resets torrent credit and resume retains global limits" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = engine.runtime.io();
    try engine.rates.configure(io, 0, .{ .download_limit_bytes_s = 17 });
    var path: [path_bytes_max]u8 = undefined;
    const options: Start = .{
        .magnet = v2_test_topic,
        .output_path = try fixture.path("waiting", &path),
        .keep_discovering = true,
        .timeout_ms = 5000,
    };
    const first = try engine.start(options);
    const first_scope = (try engine.find(first)).live.rate_scope.?;
    try engine.rates.configure(io, first_scope.index, .{ .download_limit_bytes_s = 0 });
    _ = try engine.pause(first);
    _ = try engine.resume_transfer(first);
    const retained = (try engine.find(first)).live.rate_scope.?;
    try std.testing.expect(retained.controller == first_scope.controller);
    try std.testing.expectEqual(first_scope.index, retained.index);
    try std.testing.expectEqual(
        @as(i32, 0),
        (try engine.rates.get_limits(io, retained.index)).download_limit_bytes_s,
    );
    try engine.remove(first);
    const second = try engine.start(options);
    const replacement = (try engine.find(second)).live.rate_scope.?;
    try std.testing.expectEqual(first_scope.index, replacement.index);
    try std.testing.expectEqual(
        @as(i32, -1),
        (try engine.rates.get_limits(io, replacement.index)).download_limit_bytes_s,
    );
    try std.testing.expectEqual(
        @as(i32, 17),
        (try engine.rates.get_limits(io, 0)).download_limit_bytes_s,
    );
    try engine.remove(second);
}

fn rate_large_piece(fixture: *V2Test) !void {
    const source = fixture.source[0..fixture.source_length];
    const original = "12:piece lengthi16384e";
    const begin = std.mem.indexOf(u8, source, original) orelse return error.TestUnexpectedResult;
    var bytes: [1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.writeAll(source[0..begin]);
    try writer.writeAll("12:piece lengthi4194304e");
    try writer.writeAll(source[begin + original.len ..]);
    @memcpy(fixture.source[0..writer.end], writer.buffered());
    fixture.source_length = writer.end;
}

test "rate network: v1 staged TCP reservation retains quota and deadlines" {
    try test_download_rate(.{ .transport = .tcp, .format = .v1, .staged = true });
}

test "rate network: v1 staged uTP reservation retains quota and deadlines" {
    try test_download_rate(.{ .transport = .utp, .format = .v1, .staged = true });
}

test "rate network: v2 staged TCP reservation retains quota and deadlines" {
    try test_download_rate(.{ .transport = .tcp, .format = .v2, .staged = true });
}

test "rate network: v2 staged uTP reservation retains quota and deadlines" {
    try test_download_rate(.{ .transport = .utp, .format = .v2, .staged = true });
}

fn expect_transfer_running(engine: *Engine, handle: u32) !void {
    const state = (try engine.snapshot(handle)).state;
    if (state != .running) if ((try engine.find(handle)).failure) |failure|
        std.debug.print("transfer {d} failure: {s}\n", .{ handle, @errorName(failure) });
    try std.testing.expectEqual(State.running, state);
}

fn test_upload_rate(options: RateCase) !void {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = engine.runtime.io();
    _ = try engine.set_rate_limits(0, .{ .upload_limit_bytes_s = 0 });
    const source = try rate_seed(&fixture, options);
    const handle = try rate_download(&fixture, source, options.transport, options.format);
    try io.sleep(.fromMilliseconds(75), .awake);
    try expect_transfer_running(engine, handle);
    try std.testing.expectEqual(@as(u64, 0), (try engine.snapshot(source)).network.uploaded_bytes);
    _ = try engine.set_rate_limits(source, .{ .upload_limit_bytes_s = 0 });
    _ = try engine.set_rate_limits(0, .{ .upload_limit_bytes_s = 3 });
    try io.sleep(.fromMilliseconds(75), .awake);
    try expect_transfer_running(engine, handle);
    _ = try engine.set_rate_limits(source, .{ .upload_limit_bytes_s = 3 });
    try wait_v2_complete(engine, handle);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &bytes));
    const network = (try engine.snapshot(source)).network;
    const attempts = @max(network.connections_accepted, 1);
    if (attempts != 1) std.debug.print("upload rate: {d} connections\n", .{attempts});
    try std.testing.expect(network.uploaded_bytes >= 3 and network.uploaded_bytes % 3 == 0);
    try std.testing.expect(network.uploaded_bytes <= 3 * attempts);
    try engine.remove(handle);
    try engine.remove(source);
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
}

test "upload network: v1 TCP global and torrent zero stall payload but not controls" {
    try test_upload_rate(.{ .transport = .tcp, .format = .v1 });
}

test "upload network: v1 uTP global and torrent zero preserve transport progress" {
    try test_upload_rate(.{ .transport = .utp, .format = .v1 });
}

test "upload network: v2 TCP global and torrent zero preserve authenticated payload" {
    try test_upload_rate(.{ .transport = .tcp, .format = .v2 });
}

test "upload network: v2 uTP global and torrent zero preserve authenticated payload" {
    try test_upload_rate(.{ .transport = .utp, .format = .v2 });
}

test "upload network: v1 staged TCP respects shared and local quotas" {
    try test_upload_rate(.{ .transport = .tcp, .format = .v1, .staged = true });
}

test "upload network: v1 staged uTP respects shared and local quotas" {
    try test_upload_rate(.{ .transport = .utp, .format = .v1, .staged = true });
}

test "upload network: v2 staged TCP respects shared and local quotas" {
    try test_upload_rate(.{ .transport = .tcp, .format = .v2, .staged = true });
}

test "upload network: v2 staged uTP respects shared and local quotas" {
    try test_upload_rate(.{ .transport = .utp, .format = .v2, .staged = true });
}

test "engine capacity: five admissions preserve limits generations and reuse" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    for ([_]u16{ 0, transfers_capacity_max + 1, 65535 }) |limit| {
        try std.testing.expectError(error.InvalidEngineRequest, engine.init_with_options(.{
            .transfers_limit = limit,
        }));
        try std.testing.expect(!engine.initialized);
        try std.testing.expectEqual(@as(u32, 0), engine.generation);
    }
    try engine.init_with_options(.{ .transfers_limit = 5 });
    defer engine.deinit();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(testing_io, .{
        .kernel_backlog = 16,
    });
    defer server.deinit(testing_io);
    var uri: [160]u8 = undefined;
    const magnet = try std.fmt.bufPrint(
        &uri,
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&x.pe=127.0.0.1:{d}",
        .{server.socket.address.getPort()},
    );
    const options: Start = .{
        .magnet = magnet,
        .output_path = "unused-configured-capacity",
        .timeout_ms = std.math.maxInt(u32),
    };
    var handles: [5]u32 = undefined;
    for (&handles) |*handle| handle.* = try engine.start(options);
    const generation = engine.generation;
    try std.testing.expectError(error.TransferCapacityExceeded, engine.start(options));
    try std.testing.expectEqual(generation, engine.generation);
    _ = try engine.pause(handles[0]);
    try std.testing.expectError(error.TransferCapacityExceeded, engine.start(options));
    try engine.remove(handles[0]);
    const replacement = try engine.start(options);
    try std.testing.expect(replacement != handles[0]);
    try std.testing.expectError(error.InvalidTransferHandle, engine.snapshot(handles[0]));
    for (handles[1..]) |handle| try std.testing.expectEqual(
        State.running,
        (try engine.snapshot(handle)).state,
    );
    try engine.remove(replacement);
    for (handles[1..]) |handle| try engine.remove(handle);
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(usize, 0), engine.runtime.pool.snapshot().denied);
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
}

const ConfiguredCapacityPeer = struct {
    stream: Io.net.Stream,
    frame: [128]u8 = undefined,

    fn channel(self: *ConfiguredCapacityPeer, io: Io) tcp.Channel {
        return .{
            .network = .{
                .io = io,
                .stream = self.stream,
                .timeout = .{ .duration = .{
                    .clock = .awake,
                    .raw = .fromMilliseconds(3000),
                } },
            },
            .frame = &self.frame,
            .layout = .{
                .piece_count = 1,
                .piece_length_bytes = 16384,
                .last_piece_length_bytes = 3,
            },
        };
    }

    fn open(io: Io, address: Io.net.IpAddress) !ConfiguredCapacityPeer {
        return .{ .stream = try @import("../net/tcp_deadline.zig").connect(io, address, .{
            .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) },
        }) };
    }

    fn handshake_peer(self: *ConfiguredCapacityPeer, io: Io, hash: [20]u8, index: u8) !void {
        const channel_value = self.channel(io);
        try channel_value.exchange_handshake(.{ .info_hash = hash, .peer_id = @splat(index) });
        try std.testing.expect((try channel_value.receive()) == .bitfield);
        try channel_value.send(.interested);
        try std.testing.expect((try channel_value.receive()) == .unchoke);
    }

    fn read_exact(self: *ConfiguredCapacityPeer, io: Io) !void {
        const channel_value = self.channel(io);
        try channel_value.send(.{ .request = .{
            .piece_index = 0,
            .begin_bytes = 0,
            .length_bytes = 3,
        } });
        const message = try channel_value.receive();
        try std.testing.expectEqualStrings("abc", message.piece.block);
    }
};

fn shared_seed_start(fixture: *V2Test, name: []const u8, payload: []const u8) !u32 {
    var source: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(payload, &hash, .{});
    try writer.print("d4:infod6:lengthi{d}e4:name{d}:{s}12:piece lengthi16384e6:pieces20:", .{
        payload.len, name.len, name,
    });
    try writer.writeAll(&hash);
    try writer.writeAll("ee");
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = name, .data = payload });
    var path: [path_bytes_max]u8 = undefined;
    return fixture.engine.start_seed(.{
        .torrent = writer.buffered(),
        .source_path = try fixture.path(name, &path),
        .announce_trackers = false,
        .peer_timeout_ms = 60000,
    });
}

fn shared_seed_read_hash(
    engine: *Engine,
    hash: [20]u8,
    expected: []const u8,
) !void {
    const io = testing_io;
    const address = (try engine.listen_tcp_snapshot()).address.?;
    var peer = try ConfiguredCapacityPeer.open(io, address);
    defer peer.stream.close(io);
    try peer.handshake_peer(io, hash, 7);
    const channel = peer.channel(io);
    try channel.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = @intCast(expected.len),
    } });
    try std.testing.expectEqualStrings(expected, (try channel.receive()).piece.block);
}

fn shared_seed_read(engine: *Engine, handle: u32, expected: []const u8) !void {
    const snapshot_value = try wait_seed_ready(engine, handle);
    const slot = try engine.find(handle);
    const hash = if (slot.v2) slot.v2_torrent.info_hash[0..20].* else slot.seed_torrent.info_hash;
    try std.testing.expect(snapshot_value.network.bound_address.?.eql(
        &(try engine.listen_tcp_snapshot()).address.?,
    ));
    try shared_seed_read_hash(engine, hash, expected);
}

fn shared_seed_rejected(engine: *Engine, hash: [20]u8) !void {
    const io = testing_io;
    var peer = try ConfiguredCapacityPeer.open(io, (try engine.listen_tcp_snapshot()).address.?);
    defer peer.stream.close(io);
    peer.channel(io).exchange_handshake(.{ .info_hash = hash, .peer_id = @splat(8) }) catch |err|
        return switch (err) {
            error.EndOfStream,
            error.ConnectionResetByPeer,
            error.ConnectionReset,
            error.BrokenPipe,
            error.SocketUnconnected,
            => {},
            else => err,
        };
    return error.TestUnexpectedAcceptedPeer;
}

fn shared_download_lifetime(dynamic: bool, hybrid: bool) !void {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    if (hybrid) try hybrid_fixture(&fixture);
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "cached", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "cached/a", .data = "abc" });
    const engine = fixture.engine;
    const listener = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const neighbor = try shared_seed_start(&fixture, "neighbor", "def");
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.path("cached", &path),
        .dynamic_selection = dynamic,
        .resume_existing = true,
        .seed_after_download = .{},
    });
    try shared_download_read(engine, handle);
    try engine.completion(handle);
    const torrent = try engine.metadata_v2(handle);
    if (torrent.hybrid) |value| try shared_seed_read_hash(engine, value.info_hash, "abc");
    try shared_seed_read(engine, neighbor, "def");
    _ = try engine.pause(handle);
    try shared_seed_rejected(engine, torrent.info_hash[0..20].*);
    if (torrent.hybrid) |value| try shared_seed_rejected(engine, value.info_hash);
    try shared_seed_read(engine, neighbor, "def");
    _ = try engine.resume_transfer(handle);
    try shared_download_read(engine, handle);
    if (torrent.hybrid) |value| try shared_seed_read_hash(engine, value.info_hash, "abc");
    try std.testing.expect((try engine.snapshot(handle)).network.bound_address.?.eql(
        &listener.address.?,
    ));
    try engine.remove(handle);
    try shared_seed_rejected(engine, torrent.info_hash[0..20].*);
    try shared_seed_read(engine, neighbor, "def");
    try engine.remove(neighbor);
    try engine.listen_tcp_stop();
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
    try std.testing.expectEqual(@as(usize, 0), engine.runtime.pool.snapshot().denied);
}

fn shared_download_read(engine: *Engine, handle: u32) !void {
    for (0..1000) |_| {
        const snapshot_value = try engine.snapshot(handle);
        if (snapshot_value.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot_value.state == .complete and snapshot_value.network.listening) {
            const torrent = try engine.metadata_v2(handle);
            return shared_seed_read_hash(engine, torrent.info_hash[0..20].*, "abc");
        }
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "engine shared downloads: dynamic and automatic v2 hybrid epochs share the seed endpoint" {
    for ([_]bool{ false, true }) |dynamic|
        for ([_]bool{ false, true }) |hybrid| try shared_download_lifetime(dynamic, hybrid);
}

test "engine shared TCP: distinct torrents keep one port across pause removal and owner reuse" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const listener = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const first = try shared_seed_start(&fixture, "first", "abc");
    const second = try shared_seed_start(&fixture, "second", "def");
    try shared_seed_read(engine, first, "abc");
    try shared_seed_read(engine, second, "def");
    const hash = (try engine.metadata(first)).info_hash;
    try std.testing.expectEqual(State.paused, (try engine.pause(first)).state);
    try shared_seed_rejected(engine, hash);
    try shared_seed_read(engine, second, "def");
    _ = try engine.resume_transfer(first);
    try shared_seed_read(engine, first, "abc");
    try engine.remove(first);
    try shared_seed_read(engine, second, "def");
    const replacement = try shared_seed_start(&fixture, "first", "abc");
    try std.testing.expect(replacement != first);
    try shared_seed_read(engine, replacement, "abc");
    try shared_seed_read(engine, second, "def");
    try engine.remove(replacement);
    try engine.remove(second);
    const final = try engine.listen_tcp_snapshot();
    try std.testing.expect(final.address.?.eql(&listener.address.?));
    try std.testing.expect(final.dispatched >= 7 and final.rejected >= 1);
    try engine.listen_tcp_stop();
    try std.testing.expect((try engine.listen_tcp_snapshot()).address == null);
    const reopened = try engine.listen_tcp(listener.address.?);
    try std.testing.expect(reopened.address.?.eql(&listener.address.?));
    try engine.listen_tcp_stop();
}

test "engine shared TCP: corrupt seed storage never registers an incoming identity" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    _ = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const first = try shared_seed_start(&fixture, "first", "abc");
    try shared_seed_read(engine, first, "abc");
    _ = try engine.pause(first);
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "first", .data = "BAD" });
    _ = try engine.resume_transfer(first);
    _ = try wait_automatic_failure(engine, first, error.HashMismatch);
    try shared_seed_rejected(engine, (try engine.metadata(first)).info_hash);
    const second = try shared_seed_start(&fixture, "second", "def");
    try shared_seed_read(engine, second, "def");
    try engine.remove(first);
    try engine.remove(second);
    try engine.listen_tcp_stop();
}

test "engine shared TCP: pure v2 and both hybrid identities coexist with a v1 owner" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    _ = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const first = try shared_seed_start(&fixture, "first", "def");
    try fixture.temporary.dir.createDir(testing_io, "seed", .default_dir);
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "seed/a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const options: StartSeed = .{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("seed", &path),
        .announce_trackers = false,
    };
    const pure = try engine.start_seed(options);
    try shared_seed_read(engine, pure, "abc");
    try shared_seed_read(engine, first, "def");
    try engine.remove(pure);
    try hybrid_fixture(&fixture);
    var hybrid_options = options;
    hybrid_options.torrent = fixture.source[0..fixture.source_length];
    const hybrid = try engine.start_seed(hybrid_options);
    try shared_seed_read(engine, hybrid, "abc");
    const torrent = try engine.metadata_v2(hybrid);
    try shared_seed_read_hash(engine, torrent.hybrid.?.info_hash, "abc");
    try shared_seed_read(engine, first, "def");
    try engine.remove(hybrid);
    try engine.remove(first);
}

test "engine shared TCP: five owners sustain ten peers within the warmed runtime" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try engine.close();
    try engine.init_with_options(.{ .transfers_limit = 5 });
    const listener = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    var handles: [5]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        var name: [16]u8 = undefined;
        handle.* = try shared_seed_start(&fixture, try std.fmt.bufPrint(&name, "seed{d}", .{
            index,
        }), "abc");
    }
    const io = testing_io;
    var peers: [10]?ConfiguredCapacityPeer = @splat(null);
    defer for (&peers) |*peer| if (peer.*) |*active| active.stream.close(io);
    for (handles, 0..) |handle, index| {
        _ = try wait_seed_ready(engine, handle);
        for (0..2) |offset| {
            const peer_index = index * 2 + offset;
            peers[peer_index] = try ConfiguredCapacityPeer.open(io, listener.address.?);
            try peers[peer_index].?.handshake_peer(
                io,
                (try engine.metadata(handle)).info_hash,
                @intCast(peer_index + 1),
            );
        }
    }
    for (&peers) |*peer| try peer.*.?.read_exact(io);
    try std.testing.expectEqual(State.paused, (try engine.pause(handles[0])).state);
    for (peers[2..]) |peer| {
        var active = peer.?;
        try active.read_exact(io);
    }
    _ = try engine.resume_transfer(handles[0]);
    try shared_seed_read(engine, handles[0], "abc");
    for (handles) |handle| try engine.remove(handle);
    try engine.listen_tcp_stop();
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
    try std.testing.expectEqual(@as(usize, 0), engine.runtime.pool.snapshot().denied);
}

test "engine shared TCP: a parked seed admits later peers after every wake" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = testing_io;
    const listener = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const handle = try shared_seed_start(&fixture, "parked", "abc");
    _ = try wait_seed_ready(engine, handle);
    const info_hash = (try engine.metadata(handle)).info_hash;
    for (0..8) |round| {
        try io.sleep(.fromMilliseconds(30), .awake);
        var first = try ConfiguredCapacityPeer.open(io, listener.address.?);
        defer first.stream.close(io);
        try first.handshake_peer(io, info_hash, @intCast(round * 2 + 1));
        var second = try ConfiguredCapacityPeer.open(io, listener.address.?);
        defer second.stream.close(io);
        try second.handshake_peer(io, info_hash, @intCast(round * 2 + 2));
        try second.read_exact(io);
        try first.read_exact(io);
    }
    try engine.remove(handle);
    try engine.listen_tcp_stop();
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
}

const FailingSharedAccept = struct {
    var release: Io.Event = .unset;
    var parent: Io = undefined;

    fn accept(
        _: ?*anyopaque,
        _: Io.net.Socket.Handle,
        _: Io.net.Server.AcceptOptions,
    ) Io.net.Server.AcceptError!Io.net.Socket {
        try release.wait(parent);
        return error.SocketNotListening;
    }
};

test "engine shared TCP: fatal accept failure retires routes and reaches transfer snapshots" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = engine.runtime.io();
    FailingSharedAccept.parent = io;
    FailingSharedAccept.release = .unset;
    defer FailingSharedAccept.release.set(io);
    var vtable = io.vtable.*;
    vtable.netAccept = FailingSharedAccept.accept;
    const controlled: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    _ = try engine.incoming_tcp.start(controlled, .{ .address = .{ .ip4 = .loopback(0) } });
    const handle = try shared_seed_start(&fixture, "first", "abc");
    _ = try wait_seed_ready(engine, handle);
    FailingSharedAccept.release.set(io);
    const failed = try wait_automatic_failure(engine, handle, error.SocketNotListening);
    try std.testing.expect(!failed.network.listening);
    try std.testing.expect(failed.network.bound_address == null);
    const listener = try engine.listen_tcp_snapshot();
    try std.testing.expectEqual(error.SocketNotListening, listener.failure.?);
    const second = shared_seed_start(&fixture, "second", "def");
    try std.testing.expectError(error.SocketNotListening, second);
    try engine.remove(handle);
    try engine.listen_tcp_stop();
    try std.testing.expect((try engine.listen_tcp_snapshot()).address == null);
}

test "engine capacity: five configured seeds sustain ten exact TCP peers" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.engine.close();
    try fixture.engine.init_with_options(.{ .transfers_limit = 5 });
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "seed", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "seed/a", .data = "abc" });
    var path_buffer: [path_bytes_max]u8 = undefined;
    const options: StartSeed = .{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("seed", &path_buffer),
        .announce_trackers = false,
        .peer_timeout_ms = 60000,
    };
    var handles: [5]u32 = undefined;
    var peers: [10]?ConfiguredCapacityPeer = @splat(null);
    defer for (&peers) |*peer| {
        if (peer.*) |*active| active.stream.close(io);
    };
    for (&handles) |*handle| handle.* = try fixture.engine.start_seed(options);
    for (handles, 0..) |handle, index| {
        const snapshot = try wait_seed_ready(fixture.engine, handle);
        const torrent = try fixture.engine.metadata_v2(handle);
        for (0..2) |peer_offset| {
            const peer_index = index * 2 + peer_offset;
            peers[peer_index] = try ConfiguredCapacityPeer.open(
                io,
                snapshot.network.bound_address.?,
            );
            try peers[peer_index].?.handshake_peer(
                io,
                torrent.info_hash[0..20].*,
                @intCast(peer_index + 1),
            );
        }
    }
    for (&peers) |*peer| try peer.*.?.read_exact(io);
    for (handles) |handle| {
        const snapshot = try fixture.engine.snapshot(handle);
        try std.testing.expectEqual(State.running, snapshot.state);
        try std.testing.expectEqual(@as(u32, 2), snapshot.network.active_connections);
        try std.testing.expectEqual(@as(u32, 0), snapshot.network.peer_errors);
    }
    for (&peers) |*peer| {
        peer.*.?.stream.close(io);
        peer.* = null;
    }
    for (handles) |handle| try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    const pool = fixture.engine.runtime.pool.snapshot();
    try std.testing.expectEqual(@as(u32, 0), pool.used);
    try std.testing.expectEqual(@as(usize, 0), pool.denied);
    try std.testing.expectEqual(pool.calls, pool.releases);
}

test "engine file mapping: owned seed paths survive caller reuse and pause resume" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "seed", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "seed/renamed", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    try mapping.prepare(&.{.{ .file_index = 0, .path = "renamed" }});
    const handle = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("seed", &path),
        .file_paths = &mapping,
        .announce_trackers = false,
    });
    try mapping.prepare(&.{.{ .file_index = 0, .path = "wrong" }});
    try std.testing.expectEqualStrings("renamed", (try fixture.engine.slots[0].cold.file_paths.get(0)).?);
    for (0..2) |cycle| {
        const ready = try wait_seed_ready(fixture.engine, handle);
        const torrent = try fixture.engine.metadata_v2(handle);
        const component = torrent.path_components[torrent.files[0].path_components_start];
        try std.testing.expectEqualStrings("a", torrent.source[component.start..component.end]);
        var peer = try ConfiguredCapacityPeer.open(io, ready.network.bound_address.?);
        try peer.handshake_peer(io, torrent.info_hash[0..20].*, @intCast(cycle + 1));
        try peer.read_exact(io);
        peer.stream.close(io);
        if (cycle == 0) {
            _ = try fixture.engine.pause(handle);
            _ = try fixture.engine.resume_transfer(handle);
        }
    }
    try fixture.engine.remove(handle);
    try fixture.engine.runtime.quiesce();
    try std.testing.expectEqual(@as(usize, 0), fixture.engine.runtime.pool.snapshot().denied);
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.runtime.pool.snapshot().used);
}

test "engine file mapping: invalid known metadata index rejects before launch and generation" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var mapping: file_paths.Mapping = undefined;
    in_place.assign_defaults(file_paths.Mapping, &mapping);
    try mapping.prepare(&.{.{ .file_index = 1, .path = "outside-layout" }});
    try std.testing.expectError(error.InvalidFileIndex, fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = "unused-mapping-source",
        .file_paths = &mapping,
    }));
    try std.testing.expectError(error.InvalidFileIndex, fixture.engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .output_path = "unused-mapping-output",
        .file_paths = &mapping,
        .address = .{ .ip4 = .loopback(1) },
    }));
    try std.testing.expectEqual(@as(u32, 0), fixture.engine.generation);
    for (fixture.engine.slots) |*slot| try std.testing.expectEqual(State.empty, slot.state);
}

test "engine super seed mode: complete admission live changes and offline resume preserve intent" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "seed", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "seed/a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("seed", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expect(!try fixture.engine.super_seeding(handle));
    const slot = try fixture.engine.find(handle);
    slot.live.verified[0].store(0, .release);
    try std.testing.expectError(error.SuperSeedingRequiresComplete, fixture.engine.set_super_seeding(handle, true));
    try std.testing.expect(!try fixture.engine.super_seeding(handle));
    slot.live.verified[0].store(0x80, .release);
    try std.testing.expect(try fixture.engine.set_super_seeding(handle, true));
    try std.testing.expect(try fixture.engine.super_seeding(handle));
    const revision = slot.live.super_seed_mode.current();
    try std.testing.expect(try fixture.engine.set_super_seeding(handle, true));
    try std.testing.expectEqual(revision, slot.live.super_seed_mode.current());
    try std.testing.expectEqual(State.paused, (try fixture.engine.pause(handle)).state);
    _ = try fixture.engine.resume_transfer(handle);
    _ = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expect(try fixture.engine.super_seeding(handle));
    try std.testing.expect(!try fixture.engine.set_super_seeding(handle, false));
    try std.testing.expect(!try fixture.engine.super_seeding(handle));
    _ = try fixture.engine.pause(handle);
    slot.mode = .download;
    slot.dynamic_selection = true;
    try std.testing.expectError(error.InvalidEngineOperation, fixture.engine.set_super_seeding(handle, true));
    slot.mode = .seed;
    slot.dynamic_selection = false;
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try fixture.engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &bytes));
    try fixture.engine.remove(handle);
    try std.testing.expectError(error.InvalidTransferHandle, fixture.engine.super_seeding(handle));
}

fn wait_dht_outcome(engine: *Engine, id: u32) !dht_operations.Outcome {
    for (0..2000) |_| {
        if (try engine.dht_operation_poll(id)) |outcome| return outcome;
        try engine.runtime.io().sleep(.fromMilliseconds(5), .awake);
    }
    return error.Timeout;
}

fn wait_dht_contacts(engine: *Engine, peers: []const *dht_listener.Listener) !void {
    const io = engine.runtime.io();
    for (0..400) |_| {
        var ready = (try engine.dht_snapshot()).ip4.contacts_len >= 1;
        for (peers) |peer| ready = ready and (try peer.snapshot(io)).contacts_len >= 1;
        if (ready) return;
        try io.sleep(.fromMilliseconds(50), .awake);
    }
    return error.DhtRoutesNotConverged;
}

test "engine DHT operations: loopback BEP44 put and get use the listening node identity" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try std.testing.expectError(error.EngineClosed, engine.dht_operation_start(.{
        .timing = .{ .timeout_ms = 1000 },
        .operation = .{ .scrape = @splat(1) },
    }));
    try engine.init();
    defer engine.deinit();
    const io = engine.runtime.io();
    var peers: [2]*dht_listener.Listener = undefined;
    for (&peers) |*peer| {
        peer.* = try std.testing.allocator.create(dht_listener.Listener);
        in_place.assign_defaults(dht_listener.Listener, peer.*);
    }
    defer for (peers) |peer| {
        peer.close(io);
        std.testing.allocator.destroy(peer);
    };
    const first = try peers[0].start(io, .{ .address = .{ .ip4 = .loopback(0) } });
    const root = first.bound_address.?;
    _ = try peers[1].start(io, .{ .address = .{ .ip4 = .loopback(0) }, .bootstrap = root });
    var root_host: [64]u8 = undefined;
    const router: [1]dht_node.Router = .{.{
        .host = try network_settings.host_text(root, &root_host),
        .port = root.getPort(),
    }};
    _ = try engine.dht_start(.{ .address_ip4 = .{ .ip4 = .loopback(0) }, .routers = &router });
    try wait_dht_contacts(engine, &peers);
    const value = "12:Hello World!";
    const timing: dht_operations.Timing = .{ .timeout_ms = 5000, .query_timeout_ms = 500 };
    const put = try engine.dht_operation_start(.{
        .timing = timing,
        .operation = .{ .put_item = .{ .value = value } },
    });
    const stored = (try wait_dht_outcome(engine, put)).put_item;
    try std.testing.expect(stored.acknowledged >= 1);
    try engine.dht_operation_release(put);
    const get = try engine.dht_operation_start(.{
        .timing = timing,
        .operation = .{ .get_item = .{
            .target = @import("../dht/mutable_item.zig").immutable_target(value),
            .kind = .immutable,
        } },
    });
    const found = (try wait_dht_outcome(engine, get)).get_item;
    try std.testing.expectEqualStrings(value, found.value);
    try engine.dht_operation_release(get);
    try std.testing.expectError(error.InvalidDhtOperation, engine.dht_operation_poll(get));
}

const TestDhtPeers = struct {
    nodes: [2]*dht_listener.Listener,

    fn start(engine: *Engine) !TestDhtPeers {
        const io = engine.runtime.io();
        var result: TestDhtPeers = undefined;
        for (&result.nodes) |*peer| {
            peer.* = try std.testing.allocator.create(dht_listener.Listener);
            in_place.assign_defaults(dht_listener.Listener, peer.*);
        }
        errdefer result.stop(io);
        const first = try result.nodes[0].start(io, .{ .address = .{ .ip4 = .loopback(0) } });
        const root = first.bound_address.?;
        _ = try result.nodes[1].start(io, .{
            .address = .{ .ip4 = .loopback(0) },
            .bootstrap = root,
        });
        var root_host: [64]u8 = undefined;
        const router: [1]dht_node.Router = .{.{
            .host = try network_settings.host_text(root, &root_host),
            .port = root.getPort(),
        }};
        _ = try engine.dht_start(.{ .address_ip4 = .{ .ip4 = .loopback(0) }, .routers = &router });
        try wait_dht_contacts(engine, &result.nodes);
        return result;
    }

    fn stop(self: *TestDhtPeers, io: Io) void {
        for (self.nodes) |peer| {
            peer.close(io);
            std.testing.allocator.destroy(peer);
        }
    }
};

fn test_engine_dht(engine: *Engine, operation: dht_operations.Operation) !dht_operations.Outcome {
    const timing: dht_operations.Timing = .{ .timeout_ms = 5000, .query_timeout_ms = 500 };
    const id = try engine.dht_operation_start(.{ .timing = timing, .operation = operation });
    defer engine.dht_operation_release(id) catch {};
    return wait_dht_outcome(engine, id);
}

test "engine DHT operations: BEP46 publish stores, updates and resolves an owned torrent" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var peers = try TestDhtPeers.start(engine);
    defer peers.stop(engine.runtime.io());
    const publish: dht_operations.MutablePublish = .{
        .seed = @splat(0x5a),
        .salt = "owned",
        .info_hash = @splat(0x41),
    };
    const first = (try test_engine_dht(engine, .{ .publish_mutable_torrent = publish }))
        .publish_mutable_torrent;
    try std.testing.expectEqual(@as(i64, 1), first.seq);
    try std.testing.expect(first.put.acknowledged >= 1);
    var updated = publish;
    updated.info_hash = @splat(0x42);
    const second = (try test_engine_dht(engine, .{ .publish_mutable_torrent = updated }))
        .publish_mutable_torrent;
    try std.testing.expectEqual(@as(i64, 2), second.seq);
    const source = try dht_operations.MutableSource.init(first.key, "owned");
    const resolved = (try test_engine_dht(engine, .{ .resolve_mutable_torrent = .{
        .source = source,
        .current = .{ .info_hash = first.info_hash, .seq = 1 },
    } })).resolve_mutable_torrent;
    try std.testing.expectEqual(dht_operations.MutableUpdate.changed, resolved.update);
    try std.testing.expectEqualSlices(u8, &updated.info_hash, &resolved.info_hash);
    try std.testing.expectEqual(@as(i64, 2), resolved.seq);
}

test "engine tracker options: scrape fanout and opt-in DNS policy validate before admission" {
    try validate_tracker(.{});
    try validate_tracker(.{
        .scrape_interval_ms = 60000,
        .fanout = .{ .announce_to_all_tiers = true, .announce_to_all_trackers = true },
        .dns_policy = true,
        .dns_policy_server = .{ .ip4 = .loopback(53) },
    });
    try std.testing.expectError(error.InvalidTimeout, validate_tracker(.{
        .scrape_interval_ms = 59999,
    }));
    try std.testing.expectError(error.InvalidTrackerOptions, validate_tracker(.{
        .dns_policy_server = .{ .ip4 = .loopback(53) },
    }));
    try std.testing.expectError(error.InvalidPort, validate_tracker(.{
        .dns_policy = true,
        .dns_policy_server = .{ .ip4 = .loopback(0) },
    }));
    const slot = try std.testing.allocator.create(Slot);
    defer std.testing.allocator.destroy(slot);
    slot.prepare();
    var shared: external_address_module.ExternalAddress = .{};
    try slot.configure_tracker(.{ .dns_policy = true, .scrape_interval_ms = 60000 }, &shared);
    try std.testing.expect(slot.options.tracker_policy.dns_policy == &slot.cold.tracker_dns);
    try std.testing.expect(slot.options.tracker_policy.external_address == &shared);
    try std.testing.expectEqual(@as(u32, 60000), slot.tracker_policy.scrape_interval_ms);
    try slot.configure_tracker(.{}, &shared);
    try std.testing.expect(slot.tracker_policy.dns_policy == null);
}

fn v1_seed_source(output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d8:announce26:udp://127.0.0.1:9/announce4:infod6:lengthi3e4:name1:a" ++
        "12:piece lengthi16384e6:pieces20:");
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll("ee");
    return writer.buffered();
}

test "engine controls: closed access is rejected for mapping filter classes and checks" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    const config: port_mapping.Config = .{
        .gateway = .{ .ip4 = .loopback(5351) },
        .local_address = .{ .ip4 = .loopback(0) },
        .tcp_port = 6881,
    };
    try std.testing.expectError(error.EngineClosed, engine.port_mapping_start(config));
    try std.testing.expectError(error.EngineClosed, engine.port_mapping_snapshot());
    try std.testing.expectError(error.EngineClosed, engine.set_ip_filter(&.{}));
    try std.testing.expectError(error.EngineClosed, engine.set_peer_class(.global, .{}));
    try std.testing.expectError(error.EngineClosed, engine.force_recheck(1, 0));
    try std.testing.expectError(error.EngineClosed, engine.set_resume_directory("x"));
    try engine.init();
    defer engine.deinit();
    try std.testing.expectEqual(port_mapping.Phase.stopped, (try engine.port_mapping_stop()).phase);
    try std.testing.expectError(error.InvalidPortMappingOptions, engine.port_mapping_start(.{
        .gateway = .{ .ip4 = .loopback(5351) },
        .local_address = .{ .ip4 = .loopback(0) },
    }));
}

test "engine controls: IP filter rules cover TCP and uTP and peer classes drive global limits" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    const first: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 0 }, .port = 0 } };
    const last: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 255 }, .port = 0 } };
    const status = try engine.set_ip_filter(&.{.{ .first = first, .last = last, .flags = 1 }});
    try std.testing.expectEqual(@as(u32, 1), status.ranges_count);
    _ = try engine.set_port_filter(&.{.{ .first = 1, .last = 1023, .flags = 1 }});
    try std.testing.expectEqual(@as(u32, 1), (try engine.ip_filter_snapshot()).port_rules_count);
    try std.testing.expect((try engine.peer_filter_for(.utp, false)) == &engine.ip_filter);
    try std.testing.expect((try engine.peer_filter_for(.tcp, true)) == &engine.ip_filter);
    try std.testing.expect((try engine.peer_filter_for(.tcp, false)) == &engine.ip_filter);
    _ = try engine.set_ip_filter(&.{});
    _ = try engine.set_port_filter(&.{});
    try std.testing.expect((try engine.peer_filter_for(.utp, false)) == null);
    try std.testing.expect((try engine.peer_filter_for(.tcp, false)) == &engine.ip_filter);
    const global = try engine.set_peer_class(.global, .{ .upload_limit_bytes_s = 4096 });
    try std.testing.expectEqual(@as(i32, 4096), global.upload_limit_bytes_s);
    const limits = try engine.rate_limits(0);
    try std.testing.expectEqual(@as(i32, 4096), limits.upload_limit_bytes_s);
    try std.testing.expect((try engine.peer_class(.local)).ignore_unchoke_slots);
    try std.testing.expectError(
        error.InvalidPeerClass,
        engine.set_peer_class(.tcp, .{ .connection_limit_factor = 0 }),
    );
    const local = try engine.resolve_peer_class(.{ .ip4 = .loopback(1) }, .tcp);
    try std.testing.expect(local.mask.has(.local) and !local.mask.has(.global));
}

test "engine controls: seed resume data round trips and skips rehash when stamps match" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    var torrent: [256]u8 = undefined;
    const source = try v1_seed_source(&torrent);
    var path: [path_bytes_max]u8 = undefined;
    const options: StartSeed = .{
        .torrent = source,
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    };
    const handle = try fixture.engine.start_seed(options);
    _ = try wait_seed_ready(fixture.engine, handle);
    const output = try std.testing.allocator.alloc(u8, 4096);
    defer std.testing.allocator.free(output);
    const saved = try fixture.engine.save_resume_data(handle, output);
    const workspace = try std.testing.allocator.create(resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const decoded = try resume_data.decode(saved, workspace);
    try std.testing.expectEqualSlices(u8, &.{1}, decoded.pieces);
    try std.testing.expectEqual(@as(usize, 1), decoded.file_stamps.len);
    try std.testing.expectEqual(@as(u64, 3), decoded.file_stamps[0].size_bytes);
    try std.testing.expectEqualStrings("udp://127.0.0.1:9/announce", decoded.trackers[0].url);
    try std.testing.expect(!fixture.engine.slots[0].seed_mode);
    try fixture.engine.remove(handle);
    var restored = options;
    restored.resume_data = saved;
    const resumed = try fixture.engine.start_seed(restored);
    try std.testing.expect(fixture.engine.slots[0].seed_mode);
    _ = try wait_seed_ready(fixture.engine, resumed);
    try fixture.engine.remove(resumed);
    var stale = try resume_data.decode(saved, workspace);
    const stamp: [1]resume_data.FileStamp = .{.{
        .size_bytes = 3,
        .mtime_s = stale.file_stamps[0].mtime_s - 10,
    }};
    stale.file_stamps = &stamp;
    const stale_bytes = try std.testing.allocator.alloc(u8, 4096);
    defer std.testing.allocator.free(stale_bytes);
    restored.resume_data = try resume_data.encode(stale, stale_bytes);
    const changed = try fixture.engine.start_seed(restored);
    try std.testing.expect(!fixture.engine.slots[0].seed_mode);
    try fixture.engine.remove(changed);
    var wrong = options;
    wrong.resume_data = "d11:file-format22:libtorrent resume file9:info-hash20:" ++
        "aaaaaaaaaaaaaaaaaaaae";
    try std.testing.expectError(error.ResumeInfoHashMismatch, fixture.engine.start_seed(wrong));
    var popped: [alerts.pop_max]alerts.Alert = undefined;
    const batch = try fixture.engine.pop_alerts(&popped);
    var rejected = false;
    for (batch.alerts) |alert| {
        if (alert.kind != .fastresume_rejected) continue;
        try std.testing.expectEqualStrings("ResumeInfoHashMismatch", alert.error_name);
        rejected = true;
    }
    try std.testing.expect(rejected);
}

test "engine controls: tracker lists past the capacity keep their first entries" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "a", .data = "abc" });
    var torrent: [256]u8 = undefined;
    var path: [path_bytes_max]u8 = undefined;
    var options: StartSeed = .{
        .torrent = try v1_seed_source(&torrent),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    };
    const handle = try fixture.engine.start_seed(options);
    _ = try wait_seed_ready(fixture.engine, handle);
    const requested_len = tracker_tiers.trackers_max + 6;
    var url_bytes: [requested_len][40]u8 = undefined;
    var requested: [requested_len]TrackerEdit = undefined;
    for (&requested, &url_bytes, 0..) |*edit, *bytes, index| edit.* = .{
        .url = try std.fmt.bufPrint(bytes, "http://127.0.0.1:1/announce?{d}", .{index}),
        .tier = @intCast(requested_len - 1 - index),
    };
    try fixture.engine.replace_trackers(handle, &requested);
    std.mem.reverse(TrackerEdit, &requested);
    const catalog = &fixture.engine.slots[0].export_catalog;
    try expect_first_trackers(catalog, &requested);
    const output = try std.testing.allocator.alloc(u8, resume_bytes_max);
    defer std.testing.allocator.free(output);
    const workspace = try std.testing.allocator.create(resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const saved = try fixture.engine.save_resume_data(handle, output);
    const decoded = try resume_data.decode(saved, workspace);
    try std.testing.expectEqual(tracker_tiers.trackers_max, decoded.trackers.len);
    const last = decoded.trackers[decoded.trackers.len - 1].url;
    const split = std.mem.lastIndexOf(u8, saved, last).? + last.len + 1;
    const longer = try std.testing.allocator.alloc(u8, resume_bytes_max);
    defer std.testing.allocator.free(longer);
    var writer: Io.Writer = .fixed(longer);
    try writer.writeAll(saved[0..split]);
    for (requested[tracker_tiers.trackers_max..]) |edit|
        try writer.print("l{d}:{s}e", .{ edit.url.len, edit.url });
    try writer.writeAll(saved[split..]);
    options.resume_data = writer.buffered();
    try fixture.engine.remove(handle);
    const resumed = try fixture.engine.start_seed(options);
    _ = try wait_seed_ready(fixture.engine, resumed);
    try expect_first_trackers(catalog, &requested);
    try fixture.engine.remove(resumed);
}

fn expect_first_trackers(
    catalog: *const tracker_tiers.Catalog,
    expected: []const TrackerEdit,
) !void {
    try std.testing.expectEqual(tracker_tiers.trackers_max, catalog.len);
    for (catalog.entries[0..catalog.len], expected[0..catalog.len], 0..) |entry, edit, index| {
        try std.testing.expectEqualStrings(edit.url, entry.url);
        try std.testing.expectEqual(index, entry.tier);
    }
}

const partial_piece_bytes = 16384;

fn two_piece_seed_source(fixture: *V2Test, output: []u8) ![]const u8 {
    const io = testing_io;
    var data: [partial_piece_bytes + 1]u8 = @splat('x');
    data[partial_piece_bytes] = 'y';
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "two", .data = &data });
    var writer: Io.Writer = .fixed(output);
    try writer.print("d4:infod6:lengthi{d}e4:name3:two12:piece lengthi{d}e6:pieces40:", .{
        data.len, partial_piece_bytes,
    });
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(data[0..partial_piece_bytes], &hash, .{});
    try writer.writeAll(&hash);
    std.crypto.hash.Sha1.hash(data[partial_piece_bytes..], &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll("ee");
    return writer.buffered();
}

test "engine controls: partial seed resume trusts matching stamps and rehashes stale ones" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var torrent: [256]u8 = undefined;
    var path: [path_bytes_max]u8 = undefined;
    var options: StartSeed = .{
        .torrent = try two_piece_seed_source(&fixture, &torrent),
        .source_path = try fixture.path("two", &path),
        .announce_trackers = false,
    };
    const handle = try fixture.engine.start_seed(options);
    _ = try wait_seed_ready(fixture.engine, handle);
    const output = try std.testing.allocator.alloc(u8, 4096);
    defer std.testing.allocator.free(output);
    const workspace = try std.testing.allocator.create(resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const saved = try fixture.engine.save_resume_data(handle, output);
    var data = try resume_data.decode(saved, workspace);
    try fixture.engine.remove(handle);
    data.pieces = &.{ 1, 0 };
    const partial = try std.testing.allocator.alloc(u8, 4096);
    defer std.testing.allocator.free(partial);
    options.resume_data = try resume_data.encode(data, partial);
    const trusted = try fixture.engine.start_seed(options);
    try std.testing.expectEqualSlices(u8, &.{0x80}, fixture.engine.slots[0].seed_verified.?);
    const ready = try wait_seed_ready(fixture.engine, trusted);
    try std.testing.expectEqual(@as(u64, partial_piece_bytes), ready.progress.verified_bytes);
    try fixture.engine.remove(trusted);
    const stamp: [1]resume_data.FileStamp = .{.{
        .size_bytes = data.file_stamps[0].size_bytes,
        .mtime_s = data.file_stamps[0].mtime_s - 10,
    }};
    data.file_stamps = &stamp;
    options.resume_data = try resume_data.encode(data, partial);
    const stale = try fixture.engine.start_seed(options);
    try std.testing.expect(fixture.engine.slots[0].seed_verified == null);
    try fixture.engine.remove(stale);
}

test "engine controls: local peer class download limit gates a loopback swarm" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    var path: [path_bytes_max]u8 = undefined;
    const source = try fixture.engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    var uri: [256]u8 = undefined;
    const magnet = try automatic_seed_magnet(fixture.engine, source, &uri);
    _ = try fixture.engine.set_peer_class(.local, .{ .download_limit_bytes_s = 0 });
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("class-limited", &path),
        .timeout_ms = 20000,
    });
    try std.testing.expect(fixture.engine.slots[1].options.class_limiter ==
        &fixture.engine.class_limiter);
    try fixture.engine.runtime.io().sleep(.fromMilliseconds(800), .awake);
    const gated = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(State.running, gated.state);
    try std.testing.expectEqual(@as(u64, 0), gated.progress.verified_bytes);
    _ = try fixture.engine.set_peer_class(.local, .{ .download_limit_bytes_s = -1 });
    const finished = try wait_not_running(fixture.engine, handle);
    try std.testing.expectEqual(State.complete, finished.state);
    try fixture.engine.remove(handle);
    try fixture.engine.remove(source);
}

test "engine controls: queued rechecks run in priority order and finish after verification" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    var torrent: [256]u8 = undefined;
    const source = try v1_seed_source(&torrent);
    var path: [path_bytes_max]u8 = undefined;
    const options: StartSeed = .{
        .torrent = source,
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    };
    const first = try fixture.engine.start_seed(options);
    const second = try fixture.engine.start_seed(options);
    _ = try wait_seed_ready(fixture.engine, first);
    _ = try wait_seed_ready(fixture.engine, second);
    try fixture.engine.check_queue.enqueue(first, 0);
    try fixture.engine.check_queue.enqueue(second, 9);
    try fixture.engine.check_queue.set_paused(first, true);
    const started = (try fixture.engine.check_position(second)).?;
    try std.testing.expectEqual(check_queue.State.checking, started.state);
    const queued = fixture.engine.check_queue.position(first).?;
    try std.testing.expectEqual(check_queue.State.queued, queued.state);
    try std.testing.expectEqual(@as(u32, 1), queued.position);
    try std.testing.expect(queued.paused);
    _ = try fixture.engine.set_check_paused(first, false);
    const requeued = try fixture.engine.force_recheck(first, 3);
    try std.testing.expectEqual(@as(u8, 3), requeued.priority);
    var done = false;
    for (0..2000) |_| {
        const first_position = try fixture.engine.check_position(first);
        const second_position = try fixture.engine.check_position(second);
        if (first_position == null and second_position == null) {
            done = true;
            break;
        }
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expect(done);
    _ = try wait_seed_ready(fixture.engine, first);
    _ = try wait_seed_ready(fixture.engine, second);
    try std.testing.expect(!try fixture.engine.cancel_check(first));
    try std.testing.expectError(error.CheckNotQueued, fixture.engine.set_check_paused(first, true));
}

test "engine controls: resume directory writes libtorrent files on close" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    try fixture.temporary.dir.createDir(io, "state", .default_dir);
    var torrent: [256]u8 = undefined;
    const source = try v1_seed_source(&torrent);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    var directory: [path_bytes_max]u8 = undefined;
    try fixture.engine.set_resume_directory(try fixture.path("state", &directory));
    const hash = (try fixture.engine.metadata(handle)).info_hash;
    try fixture.engine.close();
    var name: [64]u8 = undefined;
    const file = try std.fmt.bufPrint(&name, "state/{x}.resume", .{&hash});
    var bytes: [4096]u8 = undefined;
    const saved = try fixture.temporary.dir.readFile(io, file, &bytes);
    const workspace = try std.testing.allocator.create(resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const decoded = try resume_data.decode(saved, workspace);
    try std.testing.expectEqualSlices(u8, &hash, &decoded.info_hash.?);
}

test "engine controls: new modules are reachable from the engine test graph" {
    _ = port_mapping;
    _ = peer_classes;
    _ = check_queue;
    _ = ip_filter_rules;
    _ = resume_data;
    _ = resume_session;
    _ = @import("../bindings/port_mapping.zig");
}

test {
    _ = alerts;
    _ = peer_stats;
    _ = torrent_queue;
    _ = network_settings;
    _ = obfuscated_trackers;
    _ = announce_network;
    _ = ssl_torrents;
    _ = i2p_peers;
    _ = @import("peer_relay.zig");
    _ = @import("engine_network_test.zig");
    _ = @import("engine_relay_seed_test.zig");
    _ = @import("engine_settings_test.zig");
    _ = @import("swarm_settings.zig");
    _ = @import("tuning_settings.zig");
    _ = @import("engine_dht_test.zig");
    _ = @import("engine_redial_test.zig");
    _ = @import("engine_keep_files_test.zig");
    _ = @import("engine_many_files_test.zig");
    _ = @import("engine_parity_test.zig");
    _ = @import("engine_source_return_test.zig");
    _ = @import("engine_storage_test.zig");
    _ = @import("engine_foreign_file_test.zig");
    _ = @import("engine_linked_file_test.zig");
    _ = @import("engine_padding_test.zig");
    _ = @import("engine_pieces_test.zig");
    _ = @import("file_sharing_test.zig");
    _ = @import("engine_priorities_test.zig");
    _ = @import("engine_deadline_scale_test.zig");
    _ = @import("engine_rtc_test.zig");
    _ = @import("engine_super_seed_test.zig");
    _ = @import("engine_tracker_test.zig");
    _ = @import("private_tracker_test.zig");
    _ = @import("engine_udp_dial_test.zig");
    _ = @import("engine_refused_sends_test.zig");
    _ = @import("engine_utp_close_test.zig");
    _ = @import("trust_store.zig");
    _ = @import("engine_capacity_test.zig");
    _ = @import("engine_commit_limit_test.zig");
    _ = @import("engine_scale_test.zig");
    _ = @import("engine_check_test.zig");
    _ = @import("engine_memory.zig");
    _ = @import("magnet_peers.zig");
    _ = @import("engine_receive_faults_test.zig");
    _ = @import("engine_session_test.zig");
    _ = rtc_swarm;
    _ = utp_ingress;
    _ = swarm_utp_relay;
    _ = dht_relay_module;
    _ = relay_origins;
}

const swarm_hooks_wired = @hasField(download.Options, "peer_stats");

const AlertLog = struct {
    kinds: [512]alerts.Kind = undefined,
    handles: [512]u32 = undefined,
    pieces: [512]u32 = undefined,
    len: usize = 0,

    fn drain(self: *AlertLog, engine: *Engine) !void {
        var buffer: [alerts.pop_max]alerts.Alert = undefined;
        while (true) {
            const popped = try engine.pop_alerts(&buffer);
            for (popped.alerts) |alert| {
                if (self.len == self.kinds.len) return error.TestUnexpectedResult;
                self.kinds[self.len] = alert.kind;
                self.handles[self.len] = alert.handle;
                self.pieces[self.len] = switch (alert.payload) {
                    .piece => |piece| piece,
                    .file => |file| file,
                    else => std.math.maxInt(u32),
                };
                self.len += 1;
            }
            if (popped.pending == 0) return;
        }
    }

    fn first(self: *const AlertLog, handle: u32, kind: alerts.Kind) ?usize {
        for (self.kinds[0..self.len], self.handles[0..self.len], 0..) |candidate, owner, index|
            if (candidate == kind and owner == handle) return index;
        return null;
    }

    fn count(self: *const AlertLog, handle: u32, kind: alerts.Kind) usize {
        var total: usize = 0;
        for (self.kinds[0..self.len], self.handles[0..self.len]) |candidate, owner| {
            if (candidate == kind and owner == handle) total += 1;
        }
        return total;
    }
};

fn enable_all_alerts(engine: *Engine) !void {
    var settings = engine.session_settings();
    settings.alert_mask = alerts.mask_all;
    try engine.apply_settings(settings);
}

fn two_piece_seed(fixture: *V2Test, data: []u8) ![]const u8 {
    for (data, 0..) |*byte, index| byte.* = @truncate(index *% 7 +% 3);
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "pieces", .data = data });
    var writer: Io.Writer = .fixed(&fixture.source);
    try writer.print("d4:infod6:lengthi{d}e4:name6:pieces12:piece lengthi16384e6:pieces40:", .{
        data.len,
    });
    for ([_][]const u8{ data[0..16384], data[16384..] }) |piece| {
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(piece, &hash, .{});
        try writer.writeAll(&hash);
    }
    try writer.writeAll("ee");
    fixture.source_length = writer.end;
    return writer.buffered();
}

test "engine alerts: loopback transfer posts add piece file and finish alerts with status" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try enable_all_alerts(engine);
    var data: [20000]u8 = undefined;
    var path: [path_bytes_max]u8 = undefined;
    const seed_handle = try engine.start_seed(.{
        .torrent = try two_piece_seed(&fixture, &data),
        .source_path = try fixture.path("pieces", &path),
        .announce_trackers = false,
    });
    var uri: [256]u8 = undefined;
    const receiver = try engine.start(.{
        .magnet = try automatic_seed_magnet(engine, seed_handle, &uri),
        .output_path = try fixture.path("received", &path),
    });
    var log: AlertLog = .{};
    for (0..2000) |_| {
        try log.drain(engine);
        if (log.first(receiver, .torrent_finished) != null) break;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    } else return error.Timeout;
    const added = log.first(receiver, .add_torrent) orelse return error.TestUnexpectedResult;
    const piece = log.first(receiver, .piece_finished) orelse return error.TestUnexpectedResult;
    const file = log.first(receiver, .file_completed) orelse return error.TestUnexpectedResult;
    const finished = log.first(receiver, .torrent_finished) orelse
        return error.TestUnexpectedResult;
    try std.testing.expect(added < piece and piece < file and file < finished);
    try std.testing.expectEqual(@as(usize, 2), log.count(receiver, .piece_finished));
    try std.testing.expect(log.first(receiver, .metadata_received).? < piece);
    try std.testing.expect(log.first(seed_handle, .add_torrent) != null);
    try std.testing.expectEqual(@as(usize, 0), log.count(seed_handle, .piece_finished));
    if (swarm_hooks_wired) try std.testing.expect(log.count(receiver, .peer_connect) > 0);
    const status = try engine.torrent_status(receiver);
    try std.testing.expect(status.finished);
    try std.testing.expectEqual(alerts.TorrentState.finished, status.state);
    try std.testing.expectEqual(@as(u32, 1_000_000), status.progress_ppm);
    try std.testing.expectEqual(@as(u32, 2), status.pieces_verified);
    try std.testing.expectEqual(@as(u64, data.len), status.all_time_download_bytes);
    try std.testing.expectEqual(@as(i32, -1), status.queue_position);
    const seed_status = try engine.torrent_status(seed_handle);
    try std.testing.expectEqual(alerts.TorrentState.seeding, seed_status.state);
    try std.testing.expectEqual(@as(u64, data.len), seed_status.all_time_upload_bytes);
    const stats = try engine.session_stats();
    try std.testing.expectEqual(@as(u64, data.len), stats.recv_payload_bytes);
    try std.testing.expectEqual(@as(u64, 1), stats.num_seeding_torrents);
    try std.testing.expectEqual(@as(u64, 0), stats.alerts_dropped);
    try std.testing.expectEqual(@as(u64, 2), stats.num_piece_passed);
    try std.testing.expectEqual(@as(u64, 4), stats.num_total_pieces_added);
    try std.testing.expectEqual(@as(u64, 4), stats.num_have_pieces);
    var resume_output: [resume_bytes_max]u8 = undefined;
    _ = try engine.save_resume_data(receiver, &resume_output);
    try engine.remove(receiver);
    try log.drain(engine);
    try std.testing.expect(log.first(receiver, .save_resume_data) != null);
    try std.testing.expect(log.first(receiver, .torrent_removed) != null);
}

test "engine alerts: posted torrent updates session stats and dht stats reach the queue" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(engine, handle);
    try std.testing.expectEqual(@as(u32, 1), try engine.post_torrent_updates());
    try std.testing.expectEqual(@as(u32, 0), try engine.post_torrent_updates());
    try engine.post_session_stats();
    try engine.post_dht_stats();
    var output: [alerts.pop_max]alerts.Alert = undefined;
    var values: [alerts.counters_max]u64 = undefined;
    const seeding_index = std.meta.fieldIndex(SessionStats, "num_seeding_torrents").?;
    var found: u8 = 0;
    for ((try engine.pop_alerts(&output)).alerts) |alert| switch (alert.kind) {
        .state_update => {
            try std.testing.expectEqual(handle, alert.handle);
            try std.testing.expectEqual(alerts.TorrentState.seeding, alert.payload.status.state);
            try std.testing.expectEqual(@as(u32, 1_000_000), alert.payload.status.progress_ppm);
            found |= 1;
        },
        .session_stats => {
            const counters = engine.alert_counters(alert.payload.counters, &values).?;
            try std.testing.expectEqual(session_counters_count, counters.len);
            try std.testing.expectEqual(@as(u64, 1), counters[seeding_index]);
            found |= 2;
        },
        .dht_stats => {
            try std.testing.expectEqual(@as(u32, 0), alert.payload.dht.torrents);
            found |= 4;
        },
        else => {},
    };
    try std.testing.expectEqual(@as(u8, 7), found);
}

test "engine peer stats: swarm writes reach peer info status counters and connect alerts" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try enable_all_alerts(engine);
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(engine, handle);
    const slot = try engine.find(handle);
    const io = engine.runtime.io();
    const lease = try slot.peers.connect(io, .{
        .endpoint = .{ .ip4 = .loopback(51413) },
        .flags = peer_stats.Flags.utp_socket,
        .source = peer_stats.Source.incoming,
        .now_ms = 0,
    });
    try slot.peers.identify(io, lease, "-TR4050-123456789012", "");
    try slot.peers.update(io, lease, .{
        .flags = peer_stats.Flags.utp_socket | peer_stats.Flags.remote_interested,
        .uploaded_bytes = 3,
        .downloaded_bytes = 0,
        .pieces_count = 0,
        .piece_count = 1,
        .now_ms = 1,
    });
    slot.peers.publish_swarm(io, .{ .distributed_full_copies = 2, .distributed_fraction_ppm = 0 });
    var peers: [peer_stats.peers_max]peer_stats.Info = undefined;
    const listed = try engine.peer_info(handle, &peers);
    try std.testing.expectEqual(@as(usize, 1), listed.len);
    try std.testing.expectEqualStrings("Transmission 4.0.5.0", listed[0].client_name());
    try std.testing.expect(listed[0].incoming());
    try std.testing.expectEqual(@as(u64, 3), listed[0].uploaded_bytes);
    const status = try engine.torrent_status(handle);
    try std.testing.expectEqual(@as(u32, 1), status.num_peers);
    try std.testing.expectEqual(@as(u32, 0), status.num_seeds);
    try std.testing.expectEqual(@as(u64, 1), (try engine.session_stats()).num_utp_peers);
    slot.peers.disconnect(io, lease, error.ConnectionResetByPeer);
    var log: AlertLog = .{};
    try log.drain(engine);
    try std.testing.expectEqual(@as(usize, 1), log.count(handle, .peer_connect));
    try std.testing.expectEqual(@as(usize, 1), log.count(handle, .peer_disconnected));
    try std.testing.expectEqual(@as(usize, 0), (try engine.peer_info(handle, &peers)).len);
    try std.testing.expectError(error.InvalidTransferHandle, engine.peer_info(99, &peers));
    try engine.remove(handle);
}

fn queue_test_engine(engine: *Engine, settings: torrent_queue.Settings) !void {
    engine.prepare();
    try engine.init_with_options(.{ .transfers_limit = 3 });
    var next = engine.session_settings();
    next.queue = settings;
    next.alert_mask = alerts.mask_all;
    try engine.apply_settings(next);
}

test "engine queue: auto-managed downloads honor active_downloads and queue moves" {
    const io = testing_io;
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    try queue_test_engine(engine, .{ .active_downloads = 1, .dont_count_slow_torrents = false });
    defer engine.deinit();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 8 });
    defer server.deinit(io);
    var uri: [160]u8 = undefined;
    const options = Start{
        .magnet = try std.fmt.bufPrint(
            &uri,
            "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&x.pe=127.0.0.1:{d}",
            .{server.socket.address.getPort()},
        ),
        .output_path = "unused-engine-queue-output",
        .timeout_ms = std.math.maxInt(u32),
    };
    const first = try engine.start(options);
    const second = try engine.start(options);
    const queued = try engine.queue_control(second, .status);
    try std.testing.expectEqual(@as(i32, 1), queued.queue_position);
    _ = try engine.queue_control(first, .{ .set_auto_managed = true });
    _ = try engine.queue_control(second, .{ .set_auto_managed = true });
    try std.testing.expectEqual(State.running, (try engine.snapshot(first)).state);
    try std.testing.expectEqual(State.paused, (try engine.snapshot(second)).state);
    const stats = try engine.session_stats();
    try std.testing.expectEqual(@as(u64, 1), stats.num_queued_download_torrents);
    try std.testing.expectEqual(@as(u64, 1), stats.num_downloading_torrents);
    const moved = try engine.queue_control(second, .{ .move = .top });
    try std.testing.expectEqual(@as(i32, 0), moved.queue_position);
    try std.testing.expectEqual(State.paused, (try engine.snapshot(first)).state);
    try std.testing.expectEqual(State.running, (try engine.snapshot(second)).state);
    _ = try engine.queue_control(first, .{ .set_auto_managed = false });
    _ = try engine.resume_transfer(first);
    try std.testing.expectEqual(State.running, (try engine.snapshot(first)).state);
    try std.testing.expectEqual(State.running, (try engine.snapshot(second)).state);
    var log: AlertLog = .{};
    try log.drain(engine);
    try std.testing.expectEqual(@as(usize, 1), log.count(second, .torrent_paused));
    try std.testing.expectEqual(@as(usize, 1), log.count(second, .torrent_resumed));
    try std.testing.expectEqual(@as(usize, 1), log.count(first, .torrent_paused));
    try std.testing.expectError(error.InvalidTransferHandle, engine.queue_control(99, .status));
    try engine.remove(first);
    const promoted = try engine.queue_control(second, .status);
    try std.testing.expectEqual(@as(i32, 0), promoted.queue_position);
    try engine.remove(second);
}

test "engine queue: a seed past its time limit keeps running while a slot is free" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var settings = engine.session_settings();
    settings.queue.seed_time_limit = 10;
    settings.alert_mask = alerts.mask_all;
    try engine.apply_settings(settings);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_seed(.{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(engine, handle);
    _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
    try std.testing.expectEqual(State.running, (try engine.snapshot(handle)).state);
    (try engine.find(handle)).totals.seeding_time_s = 10;
    try std.testing.expectEqual(State.running, (try engine.snapshot(handle)).state);
    const status = try engine.torrent_status(handle);
    try std.testing.expect(status.seed_limit_reached);
    try std.testing.expect(!status.paused);
    var log: AlertLog = .{};
    try log.drain(engine);
    try std.testing.expectEqual(@as(usize, 0), log.count(handle, .torrent_paused));
    settings.queue.seed_time_limit = -1;
    settings.queue.seed_time_ratio_limit = -1;
    settings.queue.share_ratio_limit = -1;
    try engine.apply_settings(settings);
    try std.testing.expect(!(try engine.torrent_status(handle)).seed_limit_reached);
    try engine.remove(handle);
}

test "engine queue: resume data of a seed paused past its limit starts it again" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var path: [path_bytes_max]u8 = undefined;
    var options: StartSeed = .{
        .torrent = try automatic_seed_source(&fixture),
        .source_path = try fixture.path("a", &path),
        .announce_trackers = false,
    };
    const handle = try engine.start_seed(options);
    _ = try wait_seed_ready(engine, handle);
    _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
    const slot = try engine.find(handle);
    slot.totals.seeding_time_s = 2 * engine.session_settings().queue.seed_time_limit;
    slot.totals.active_time_s = slot.totals.seeding_time_s;
    _ = try engine.pause(handle);
    const output = try std.testing.allocator.alloc(u8, 64 * 1024);
    defer std.testing.allocator.free(output);
    options.resume_data = try engine.save_resume_data(handle, output);
    try std.testing.expect(std.mem.indexOf(u8, options.resume_data, "6:pausedi1e") != null);
    try std.testing.expect(std.mem.indexOf(u8, options.resume_data, "12:auto_managedi1e") != null);
    try engine.remove(handle);
    const restored = try engine.start_seed(options);
    _ = try wait_seed_ready(engine, restored);
    const status = try engine.torrent_status(restored);
    try std.testing.expect(status.seed_limit_reached);
    try std.testing.expect(!status.paused);
    try engine.remove(restored);
}

test "engine queue: a TCP seed past its share ratio serves several new peers" {
    try test_seed_past_ratio(.tcp);
}

test "engine queue: a uTP seed past its share ratio serves several new peers" {
    try test_seed_past_ratio(.utp);
}

fn test_seed_past_ratio(transport: tcp.Transport) !void {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try engine.close();
    var peers: [6]u32 = undefined;
    try engine.init_with_options(.{
        .transfers_limit = peers.len + 1,
        .seed_connections_max = peers.len,
    });
    const source = try rate_seed(&fixture, .{ .transport = transport, .format = .v1 });
    _ = try wait_seed_ready(engine, source);
    _ = try engine.queue_control(source, .{ .set_auto_managed = true });
    for (peers[0..2], 0..) |*peer, index| {
        peer.* = try start_ratio_peer(&fixture, source, transport, index);
        try wait_v2_complete(engine, peer.*);
    }
    try wait_seed_limit(engine, source);
    try expect_transfer_running(engine, source);
    for (peers[2..], 2..) |*peer, index|
        peer.* = try start_ratio_peer(&fixture, source, transport, index);
    for (peers[2..]) |peer| try wait_v2_complete(engine, peer);
    try expect_transfer_running(engine, source);
    for (peers) |peer| try engine.remove(peer);
    try engine.remove(source);
    try engine.runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), engine.runtime.pool.snapshot().used);
}

fn start_ratio_peer(
    fixture: *V2Test,
    source: u32,
    transport: tcp.Transport,
    index: usize,
) !u32 {
    var uri: [256]u8 = undefined;
    var name: [16]u8 = undefined;
    var path: [path_bytes_max]u8 = undefined;
    const address = (try fixture.engine.find(source)).seed_monitor.snapshot().bound_address.?;
    const torrent = try fixture.engine.metadata(source);
    return fixture.engine.start(.{
        .magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{x}&x.pe=127.0.0.1:{d}", .{
            &torrent.info_hash, address.getPort(),
        }),
        .torrent = fixture.source[0..fixture.source_length],
        .transport = transport,
        .output_path = try fixture.path(try std.fmt.bufPrint(&name, "peer{d}", .{index}), &path),
        .timeout_ms = 10000,
    });
}

fn wait_seed_limit(engine: *Engine, handle: u32) !void {
    for (0..1000) |_| {
        if ((try engine.torrent_status(handle)).seed_limit_reached) return;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

fn open_test_engine() !*Engine {
    const engine = try std.testing.allocator.create(Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    return engine;
}

fn close_test_engine(engine: *Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

const InboundCase = struct {
    format: stream_module.Format,
    listen_late: bool,
    dynamic: bool = false,
};

fn wait_inbound_verified(engine: *Engine, handle: u32, polls_max: u32) !bool {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.progress.verified_bytes >= 3) return true;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return false;
}

fn dial_until_verified(engine: *Engine, handle: u32, seeder: *Engine, seed_handle: u32) !void {
    const listening = (try engine.listen_tcp_snapshot()).address.?;
    for (0..40) |_| {
        _ = try seeder.connect_peer(seed_handle, listening);
        if (try wait_inbound_verified(engine, handle, 250)) return;
    }
    return error.Timeout;
}

fn inbound_seed(fixture: *V2Test, seeder: *Engine, format: stream_module.Format) !u32 {
    const io = testing_io;
    var path: [path_bytes_max]u8 = undefined;
    if (format == .v1) {
        return seeder.start_seed(.{
            .torrent = try automatic_seed_source(fixture),
            .source_path = try fixture.path("a", &path),
            .announce_trackers = false,
        });
    }
    try fixture.temporary.dir.createDir(io, "seed", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "seed/a", .data = "abc" });
    return seeder.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("seed", &path),
        .announce_trackers = false,
    });
}

fn inbound_download(fixture: *V2Test, case: InboundCase, stall: Io.net.IpAddress) !u32 {
    var path: [path_bytes_max]u8 = undefined;
    const output_path = try fixture.path("inbound", &path);
    const source = fixture.source[0..fixture.source_length];
    if (case.format == .v2) return fixture.engine.start_v2(.{
        .torrent = source,
        .address = stall,
        .output_path = output_path,
        .timeout_ms = 20000,
        .dynamic_selection = case.dynamic,
    });
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source[7 .. source.len - 1], &hash, .{});
    var uri: [96]u8 = undefined;
    return fixture.engine.start(.{
        .magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(&hash, .lower),
        }),
        .torrent = source,
        .output_path = output_path,
        .timeout_ms = 20000,
        .keep_discovering = true,
        .dynamic_selection = case.dynamic,
    });
}

fn inbound_transfer(case: InboundCase) !void {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const seeder = try open_test_engine();
    defer close_test_engine(seeder);
    const seed_handle = try inbound_seed(&fixture, seeder, case.format);
    _ = try wait_seed_ready(seeder, seed_handle);
    var stall = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
        .kernel_backlog = 4,
    });
    defer stall.deinit(io);
    const engine = fixture.engine;
    if (!case.listen_late) _ = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const handle = try inbound_download(&fixture, case, stall.socket.address);
    const slot = try engine.find(handle);
    try std.testing.expectEqual(case.dynamic, slot.dynamic_selection);
    if (case.listen_late) _ = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    if (case.dynamic) try std.testing.expect(slot.incoming.config.?.incoming_listener != null);
    try dial_until_verified(engine, handle, seeder, seed_handle);
    var output: [3]u8 = undefined;
    const read = try engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &output);
    try std.testing.expectEqualStrings("abc", read);
    try std.testing.expect((try engine.listen_tcp_snapshot()).dispatched >= 1);
    try engine.remove(handle);
    try seeder.remove(seed_handle);
}

test "engine inbound peers: static v2 download completes from a dialing seed" {
    try inbound_transfer(.{ .format = .v2, .listen_late = false });
}

test "engine inbound peers: static v2 download attaches to a listener started later" {
    try inbound_transfer(.{ .format = .v2, .listen_late = true });
}

test "engine inbound peers: static v1 download completes from a dialing seed" {
    try inbound_transfer(.{ .format = .v1, .listen_late = false });
}

test "engine inbound peers: static v1 download attaches to a listener started later" {
    try inbound_transfer(.{ .format = .v1, .listen_late = true });
}

test "engine inbound peers: dynamic downloads without auto seeding route inbound peers" {
    for ([_]stream_module.Format{ .v1, .v2 }) |format|
        for ([_]bool{ false, true }) |late|
            try inbound_transfer(.{ .format = format, .listen_late = late, .dynamic = true });
}

const handshake_format = @import("../peer/handshake.zig");

const RawPeer = struct {
    stream: Io.net.Stream,

    fn dial(io: Io, target: Io.net.IpAddress, info_hash: [20]u8, sent_len: usize) !RawPeer {
        const stream = try @import("../net/tcp_deadline.zig").connect(io, target, io_timeout);
        errdefer stream.close(io);
        var bytes: [handshake_format.handshake_bytes_len]u8 = undefined;
        var buffer: [handshake_format.handshake_bytes_len]u8 = undefined;
        var writer = stream.writer(io, &buffer);
        const encoded = try handshake_format.encode_handshake(.{
            .info_hash = info_hash,
            .peer_id = @splat(7),
        }, &bytes);
        try writer.interface.writeAll(encoded[0..sent_len]);
        try writer.interface.flush();
        return .{ .stream = stream };
    }

    const io_timeout: Io.Timeout = .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(10000) },
    };
};

fn wait_inbound(slot: *Slot, comptime ready: anytype) !swarm_module.TestInbound {
    const io = testing_io;
    for (0..5000) |_| {
        if (slot.options.inbound) |inbound| {
            if (try swarm_module.TestInbound.of(io, inbound)) |found|
                if (try ready(io, inbound, found)) return found;
        }
        try io.sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

fn inbound_connected(_: Io, _: Inbound, found: swarm_module.TestInbound) !bool {
    return found.connected();
}

fn inbound_taken(io: Io, inbound: Inbound, found: swarm_module.TestInbound) !bool {
    if (found.admitted() != 1 or found.refused() != 0) return error.TestUnexpectedResult;
    return try inbound.queue.pending_len(io, inbound.ticket) == 0;
}

test "engine inbound peers: a pause ends the wait of a peer for a place" {
    const io = testing_io;
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const listening = (try engine.listen_tcp(.{ .ip4 = .loopback(0) })).address.?;
    const source = try automatic_seed_source(&fixture);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source[7 .. source.len - 1], &hash, .{});
    var uri: [96]u8 = undefined;
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start(.{
        .magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(&hash, .lower),
        }),
        .torrent = source,
        .output_path = try fixture.path("inbound", &path),
        .timeout_ms = 120000,
        .peer_timeout_ms = 60000,
        .keep_discovering = true,
        .swarm = .{ .peers_max = 1 },
    });
    const slot = try engine.find(handle);
    const first = try RawPeer.dial(io, listening, hash, handshake_format.handshake_bytes_len);
    defer first.stream.close(io);
    const inbound = try wait_inbound(slot, inbound_connected);
    inbound.hold_place();
    const dispatched = (try engine.listen_tcp_snapshot()).dispatched;
    const second = try RawPeer.dial(io, listening, hash, handshake_format.prefix_bytes_len);
    defer second.stream.close(io);
    for (0..5000) |_| {
        if ((try engine.listen_tcp_snapshot()).dispatched > dispatched) break;
        try io.sleep(.fromMilliseconds(2), .awake);
    } else return error.Timeout;
    _ = try wait_inbound(slot, inbound_taken);
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    const paused = try engine.pause(handle);
    try std.testing.expect(paused.state != .running);
    try @import("incoming_tcp.zig").expect_closed(io, second.stream);
    try std.testing.expect(Io.Clock.awake.now(io).toMilliseconds() - started_ms < 20000);
    try std.testing.expect(slot.options.inbound == null);
    try engine.remove(handle);
}

fn v2_seed_for_download(fixture: *V2Test) !Snapshot {
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "seed", .default_dir);
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "seed/a", .data = "abc" });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = fixture.source[0..fixture.source_length],
        .source_path = try fixture.path("seed", &path),
        .announce_trackers = false,
    });
    return wait_seed_ready(fixture.engine, handle);
}

test "engine v2 controls: local peer class download limit gates a v2 swarm" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const seed_snapshot = try v2_seed_for_download(&fixture);
    _ = try engine.set_peer_class(.local, .{ .download_limit_bytes_s = 0 });
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = seed_snapshot.network.bound_address.?,
        .output_path = try fixture.path("class-limited", &path),
        .timeout_ms = 20000,
    });
    try std.testing.expect((try engine.find(handle)).v2_options.class_limiter.? ==
        &engine.class_limiter);
    try engine.runtime.io().sleep(.fromMilliseconds(800), .awake);
    const gated = try engine.snapshot(handle);
    try std.testing.expectEqual(State.running, gated.state);
    try std.testing.expectEqual(@as(u64, 0), gated.progress.verified_bytes);
    _ = try engine.set_peer_class(.local, .{ .download_limit_bytes_s = -1 });
    try std.testing.expectEqual(State.complete, (try wait_not_running(engine, handle)).state);
}

test "engine v2 controls: per-torrent swarm tuning applies to a direct v2 start" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const seed_snapshot = try v2_seed_for_download(&fixture);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = seed_snapshot.network.bound_address.?,
        .output_path = try fixture.path("tuned", &path),
        .timeout_ms = 20000,
        .swarm = .{
            .peers_max = 3,
            .max_out_request_queue = 4,
            .send_redundant_have = false,
            .pex = false,
            .holepunch = false,
            .choking = .{ .unchoke_slots_limit = 2 },
        },
    });
    const slot = try engine.find(handle);
    try std.testing.expectEqual(@as(u8, 3), slot.v2_options.peers_max);
    try std.testing.expectEqual(@as(u32, 4), slot.v2_options.max_out_request_queue);
    try std.testing.expect(!slot.v2_options.send_redundant_have);
    try std.testing.expect(!slot.v2_options.pex);
    try std.testing.expect(slot.v2_options.holepunch == null);
    try std.testing.expectEqual(@as(?u16, 2), slot.v2_options.choking.unchoke_slots_limit);
    try std.testing.expect(slot.v2_options.class_limiter.? == &engine.class_limiter);
    try std.testing.expectEqual(State.complete, (try wait_not_running(engine, handle)).state);
    try std.testing.expectError(error.InvalidPeerLimit, engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = seed_snapshot.network.bound_address.?,
        .output_path = try fixture.path("refused", &path),
        .swarm = .{ .peers_max = 0 },
    }));
}

test "engine v2 controls: a rejected resumed web seed posts a url_seed alert" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try enable_all_alerts(engine);
    const seed_snapshot = try v2_seed_for_download(&fixture);
    const info_hash = (try engine.metadata_v2(seed_snapshot.handle)).info_hash;
    var resume_bytes: [2048]u8 = undefined;
    const rejected_urls = [_][]const u8{"http://example.invalid/seed?query"};
    const saved = try resume_data.encode(.{
        .info_hash2 = info_hash,
        .url_seeds = &rejected_urls,
    }, &resume_bytes);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = seed_snapshot.network.bound_address.?,
        .output_path = try fixture.path("rejected-webseed", &path),
        .timeout_ms = 20000,
        .resume_data = saved,
    });
    var log: AlertLog = .{};
    try log.drain(engine);
    try std.testing.expectEqual(@as(usize, 1), log.count(handle, .url_seed));
    try engine.remove(handle);
    try engine.remove(seed_snapshot.handle);
}

test "engine v2 controls: upload mode from resume data requests nothing from a full seed" {
    var fixture: V2Test = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const seed_snapshot = try v2_seed_for_download(&fixture);
    const info_hash = (try engine.metadata_v2(seed_snapshot.handle)).info_hash;
    var resume_bytes: [2048]u8 = undefined;
    const saved = try resume_data.encode(.{
        .info_hash2 = info_hash,
        .upload_mode = true,
    }, &resume_bytes);
    var path: [path_bytes_max]u8 = undefined;
    const handle = try engine.start_v2(.{
        .torrent = fixture.source[0..fixture.source_length],
        .address = seed_snapshot.network.bound_address.?,
        .output_path = try fixture.path("upload-only", &path),
        .timeout_ms = 20000,
        .resume_data = saved,
    });
    try std.testing.expect(try engine.upload_mode(handle));
    try engine.runtime.io().sleep(.fromMilliseconds(800), .awake);
    const held = try engine.snapshot(handle);
    try std.testing.expect(held.state != .complete);
    try std.testing.expectEqual(@as(u64, 0), held.progress.verified_bytes);
    const served = try engine.snapshot(seed_snapshot.handle);
    try std.testing.expectEqual(@as(u64, 0), served.network.uploaded_bytes);
    const output = try std.testing.allocator.alloc(u8, 8192);
    defer std.testing.allocator.free(output);
    const encoded = try engine.save_resume_data(handle, output);
    try std.testing.expect(std.mem.indexOf(u8, encoded, "11:upload_modei1e") != null);
    try engine.set_upload_mode(handle, false);
    try std.testing.expect(!try engine.upload_mode(handle));
    const cleared = try engine.save_resume_data(handle, output);
    try std.testing.expect(std.mem.indexOf(u8, cleared, "11:upload_modei0e") != null);
}

test "engine slot: download connection limit covers download workers and seed peers" {
    const slot = try std.testing.allocator.create(Slot);
    defer std.testing.allocator.destroy(slot);
    slot.prepare();
    slot.options.swarm_tuning.peers_max = 32;
    try std.testing.expectEqual(@as(u32, 32), slot.download_connection_limit());
    slot.v2 = true;
    slot.v2_options.peers_max = 1;
    try std.testing.expectEqual(
        @as(u32, seed_monitor_module.combined_connections_max),
        slot.download_connection_limit(),
    );
    slot.v2_options.peers_max = 255;
    try std.testing.expectEqual(@as(u32, 255), slot.download_connection_limit());
}

test "silent tracker: a new listen address and a new proxy forget the marks" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    const io = engine.runtime.io();
    const reputation = @import("../tracker/reputation.zig");
    const gate_test = @import("../tracker/http_gate_test.zig");
    const url = "http://127.0.0.1:9/announce";
    const tracker = reputation.of_text(url).?;
    try gate_test.mark_silent(&engine.http_gate, io, url);
    _ = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    try std.testing.expect(!engine.http_gate.silent(io, tracker));
    try io.sleep(.fromMilliseconds(5), .awake);
    try gate_test.mark_silent(&engine.http_gate, io, url);
    var next = engine.session_settings();
    next.proxy.kind = .http_connect;
    next.proxy.address = .{ .ip4 = .loopback(8080) };
    next.proxy.require = false;
    try engine.apply_settings(next);
    try std.testing.expect(!engine.http_gate.silent(io, tracker));
}
