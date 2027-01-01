const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const utp_address = @import("../net/utp/address.zig");
const Io = std.Io;
const accounting = @import("../tracker/download_accounting.zig");
const incoming_seed = @import("incoming_seed.zig");
const transfer_deadline = @import("transfer_deadline.zig");
const selection = @import("../torrent/selection.zig");
const magnet_module = @import("../torrent/magnet.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const torrent_v2_module = @import("../torrent/metainfo_v2.zig");
const hybrid_magnet = @import("hybrid_magnet.zig");
const bencode = @import("../bencode.zig");
const tcp = @import("../net/tcp.zig");
const file_policy = @import("file_policy.zig");
const metadata = @import("metadata.zig");
const ssl_torrents = @import("ssl_torrents.zig");
const download = @import("download.zig");
const peer_failure = @import("../net/peer_failure.zig");
const swarm = @import("swarm.zig");
const mse = @import("../net/mse/root.zig");
const proxy = @import("../net/proxy/root.zig");
const discovery = @import("discovery.zig");
const resume_module = @import("../storage/resume.zig");
const files_module = @import("../storage/files.zig");
const progress_module = @import("progress.zig");
const stream_module = @import("stream.zig");
const lifecycle = @import("../tracker/download_lifecycle.zig");
const tracker_monitor = @import("../tracker/monitor.zig");
const network_monitor = @import("seed_monitor.zig");
const dht = @import("../dht/lookup.zig");
const dht_monitor_module = @import("../dht/monitor.zig");
const seed = @import("seed.zig");
const tracker_tiers = @import("../tracker/tiers.zig");
const auto_seed = @import("auto_seed.zig");
const auto_seed_v2 = @import("auto_seed_v2.zig");
const discovery_work = @import("v2_discovery_work.zig");
const peer_metadata = @import("../peer/metadata.zig");
const exact_source = @import("../webseed/exact_source.zig");
const webseed_sources = @import("webseed_sources.zig");
const seed_peers = @import("seed_peers.zig");

pub const SeedAfterDownload = auto_seed.SeedAfterDownload;

pub const peers_max = discovery.peers_max;

pub const Transfer = struct {
    const bytes_max = @max(@sizeOf(download.Workspace), @sizeOf(hybrid_magnet.Workspace));
    const alignment_bytes = @max(@alignOf(download.Workspace), @alignOf(hybrid_magnet.Workspace));

    bytes: [bytes_max]u8 align(alignment_bytes),

    pub fn legacy(self: *Transfer) *download.Workspace {
        return @ptrCast(&self.bytes);
    }

    fn hybrid(self: *Transfer) *hybrid_magnet.Workspace {
        return @ptrCast(&self.bytes);
    }

    fn exact(self: *Transfer) *exact_source.Workspace {
        comptime std.debug.assert(@sizeOf(exact_source.Workspace) <= bytes_max);
        comptime std.debug.assert(@alignOf(exact_source.Workspace) <= alignment_bytes);
        return @ptrCast(&self.bytes);
    }
};

pub const Workspace = struct {
    metadata: metadata.Workspace,
    transfer: Transfer,
    sources: discovery.Workspace,
    tracking: lifecycle.Workspace,
    trackers: download.TrackerExchange,
    dht: dht.Workspace,
    files: [4096]torrent_module.File,
    paths: [16384]bencode.Span,
    phase: enum { metadata, legacy_transfer, hybrid_transfer },
};

pub const Options = struct {
    peer_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    encryption: mse.policy.Settings = .{},
    proxy: ?proxy.Config = null,
    announce: @import("../tracker/announce_network.zig").Network = .{},
    webseeds: ?download.Webseeds = null,
    allow_local_web_seeds: bool = false,
    file_paths: ?*const @import("../storage/file_paths.zig").Mapping = null,

    incoming_seed: ?*incoming_seed.Manager = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    policy: ?*file_policy.Controller = null,
    global_progress: ?*progress_module.Progress = null,
    policy_timeout_ms: ?u32 = null,
    cached_torrent: ?torrent_module.Torrent = null,
    cached_catalog: ?*const tracker_tiers.Catalog = null,
    output_path: []const u8,
    tls_root_der: []const u8 = &.{},
    timeout_ms: u32 = 30000,
    peer_timeout_ms: u32 = 3000,
    resume_existing: bool = false,
    source_timeout_ms: u32 = 3000,
    dns_server: ?Io.net.IpAddress = null,
    tracker_policy: seed.TrackerPolicy = .{},
    dht_bootstrap: ?Io.net.IpAddress = null,
    dht_monitor: ?*dht_monitor_module.Monitor = null,
    shared_dht: bool = false,
    progress: ?*progress_module.Progress = null,
    live: ?*stream_module.Live = null,
    tracker: ?*tracker_monitor.Monitor = null,
    network: ?*network_monitor.Monitor = null,
    hybrid_cache: ?*hybrid_magnet.Cache = null,
    hybrid_memory: ?hybrid_magnet.CatalogueMemory = null,
    mirror_board: ?*@import("../tracker/tracker_status.zig").Board = null,
    seed_after_download: ?SeedAfterDownload = null,
    seed_workspace: ?*auto_seed.Workspace = null,
    seed_host: ?*@import("seed_host.zig").Host = null,
    done_after_flush: ?*std.atomic.Value(bool) = null,
    swarm_tuning: download.SwarmTuning = .{},
    class_limiter: ?*@import("class_rates.zig").Limiter = null,
    verified_pieces: ?[]const u8 = null,
    holepunch: ?swarm.Holepunch = null,
    utp_tuning: ?*@import("../net/utp/multiplexer.zig").TuningSource = null,
    utp_relay: ?*@import("../net/utp/multiplexer.zig").Multiplexer = null,
    storage: files_module.Tuning = .{},
    sequential: bool = false,
    piece_deadlines: []const @import("../torrent/block_picker.zig").Deadline = &.{},
    alert_sink: ?*const @import("alerts.zig").Sink = null,
    peer_stats: ?*@import("peer_stats.zig").Table = null,
    tracker_tuning: download.TrackerTuning = .{},
    peer_fingerprint: @import("../peer/peer_id.zig").Fingerprint = .{},
    selected_set: ?[]const u64 = null,
    selected_priorities: ?[]const u8 = null,
    metadata_memory: ?peer_metadata.Memory = null,
    parse_files: []torrent_module.File = &.{},
    parse_paths: []bencode.Span = &.{},
    seed_peer_arena: ?seed_peers.Arena = null,
    peer_memory: ?@import("download_peers.zig").Arena = null,
    bans: ?*@import("resume_controls.zig").Bans = null,
    seed_peers_max: u8 = 0,
    tracker_override: ?*const tracker_tiers.Catalog = null,
    selection_scratch: []u64 = &.{},
    apply_ip_filter_to_trackers: bool = true,
    tracker_entropy: ?[32]u8 = null,
    inbound: ?@import("incoming_tcp.zig").Inbound = null,
    upload_mode: ?*const std.atomic.Value(bool) = null,
    allow_multiple_connections_per_ip: bool = true,
    ssl_route: ?ssl_torrents.PeerRoute = null,
    ssl_service: ?*ssl_torrents.Service = null,
};

pub fn ssl_upgrade(io: Io, torrent: torrent_module.Torrent, options: Options) !Options {
    if (options.ssl_service == null) return options;
    const identity = try ssl_torrents.v1_identity(try torrent.info_bytes(), torrent.info_hash);
    return ssl_torrents.secure_options(io, options, identity);
}

fn known_catalog(
    magnet: magnet_module.Magnet,
    known: ?*const tracker_tiers.Catalog,
) !tracker_tiers.Catalog {
    if (known) |catalog| return catalog.*;
    return tracker_tiers.Catalog.from_magnet_tiered(magnet);
}

pub fn shuffled_catalog(
    io: Io,
    catalog: tracker_tiers.Catalog,
    entropy: ?[32]u8,
) tracker_tiers.Catalog {
    var result = catalog;
    result.shuffle(shuffle_entropy(io, entropy));
    return result;
}

pub fn shuffle_entropy(io: Io, entropy: ?[32]u8) [32]u8 {
    if (entropy) |value| return value;
    var random: [32]u8 = undefined;
    io.random(&random);
    return random;
}

pub const ParseBuffers = struct {
    nodes: []bencode.Node,
    files: []torrent_module.File,
    paths: []bencode.Span,
};

pub fn parse_buffers(options: Options, workspace: *Workspace) ParseBuffers {
    const nodes: []bencode.Node = if (options.metadata_memory) |memory|
        memory.nodes
    else
        &workspace.metadata.nodes;
    return .{
        .nodes = nodes,
        .files = if (options.parse_files.len != 0) options.parse_files else &workspace.files,
        .paths = if (options.parse_paths.len != 0) options.parse_paths else &workspace.paths,
    };
}

pub fn initial_selection(options: Options) ?file_policy.Initial {
    if (options.selected_priorities) |values| return .{ .priorities = values };
    if (options.selected_set) |words| return .{ .words = words };
    return null;
}

pub fn configure_policy(
    io: Io,
    policy: *file_policy.Controller,
    torrent: torrent_module.Torrent,
    initial: file_policy.Initial,
) !void {
    try policy.configure_files(io, .{
        .count = torrent.files.len,
        .list = torrent.files,
    }, initial);
    try policy.count_target(io, torrent);
    try policy.enable_streams(io, torrent.piece_count());
}

fn validate_transport(magnet: magnet_module.Magnet, options: Options) !void {
    if (options.transport != .utp) return;
    if (magnet.info_hash_v2 != null) return error.UnsupportedTransport;
    if (options.seed_after_download) |config| {
        try utp_address.validate_listen(config.address);
    }
}

fn validate_policy(magnet: magnet_module.Magnet, options: Options) !void {
    if (options.policy == null) {
        if (initial_selection(options) != null) return error.FilePolicyNotEnabled;
        return;
    }
    if (options.seed_after_download != null and options.incoming_seed == null)
        return error.DynamicSelectionAutoSeedUnsupported;
    if (magnet.info_hash_v2 != null) return error.DynamicSelectionUnsupportedFormat;
    if (options.policy_timeout_ms == 0) return error.InvalidTimeout;
}

pub fn get(io: Io, magnet: magnet_module.Magnet, options: Options, workspace: *Workspace) !void {
    return get_with(io, magnet, with_exact_source(io, magnet, options, workspace), workspace);
}

fn with_exact_source(
    io: Io,
    magnet: magnet_module.Magnet,
    options: Options,
    workspace: *Workspace,
) Options {
    if (options.cached_torrent != null or options.tracker_override != null) return options;
    if (magnet.info_hash_v2 != null or !exact_source.present(magnet)) return options;
    if (options.done_after_flush) |done| if (done.load(.acquire)) return options;
    if (options.hybrid_cache) |cache| if (cache.catalogue != null) return options;
    const memory = options.metadata_memory orelse return options;
    const buffers = parse_buffers(options, workspace);
    const torrent = exact_source.first(io, magnet, .{
        .proxy = options.proxy,
        .tls_root_der = options.tls_root_der,
        .timeout_ms = options.timeout_ms,
        .local_network_allowed = options.allow_local_web_seeds or
            webseed_sources.local_network_allowed(options.webseeds),
    }, exact_source.Expected{
        .info_hash = magnet.info_hash_v1 orelse return options,
        .buffers = .{
            .nodes = buffers.nodes,
            .files = buffers.files,
            .path_components = buffers.paths,
        },
    }, .{ .workspace = workspace.transfer.exact(), .output = memory.bytes }) orelse
        return options;
    var result = options;
    result.cached_torrent = torrent;
    return result;
}

fn get_with(io: Io, magnet: magnet_module.Magnet, options: Options, workspace: *Workspace) !void {
    if (options.timeout_ms == 0 or options.peer_timeout_ms == 0 or
        options.peer_timeout_ms > 60000 or
        options.source_timeout_ms == 0 or options.source_timeout_ms > 60000)
    {
        return error.InvalidTimeout;
    }
    if (options.incoming_seed) |manager| try manager.require_peer_filter(options.peer_filter);
    try validate_policy(magnet, options);
    defer if (options.policy) |policy| policy.deadline_ms.store(0, .release);
    try validate_transport(magnet, options);
    if (options.dns_server) |server| if (server.getPort() == 0) return error.InvalidPort;
    const seed_config = if (options.seed_after_download) |config|
        try auto_seed.inherit_peer_filter(config, options.peer_filter)
    else
        null;
    try validate_auto_seed(seed_config, options.dht_bootstrap);
    if (options.seed_after_download != null) {
        if (magnet.info_hash_v2 != null) return error.AutoSeedingUnsupportedFormat;
        if (options.seed_workspace == null or options.live == null or
            options.progress == null or options.network == null or options.done_after_flush == null)
            return error.InvalidSeedOptions;
        if (options.done_after_flush.?.load(.acquire))
            return resume_seed(io, magnet, options, workspace);
    }
    workspace.phase = .metadata;
    if (options.incoming_seed) |manager| _ = try manager.ensure_bound(io);
    const dht_source: ?discovery.Dht = if (options.dht_bootstrap) |bootstrap|
        .{
            .bootstrap = bootstrap,
            .workspace = &workspace.dht,
            .monitor = options.dht_monitor,
            .node_id = if (options.incoming_seed) |manager| manager.dht_identity() else null,
            .manages_phase = options.incoming_seed == null,
        }
    else
        null;
    var source = try create_source(io, magnet, options, workspace, dht_source);
    defer source.deinit(io);
    try source.set_network(options.announce);
    workspace.trackers.reset();
    workspace.trackers.allow_local_hosts(!options.announce.limits.ssrf_mitigation);
    source.tracker_exchange = &workspace.trackers;
    if (options.live) |live| {
        source.peer_inbox = &live.peers;
        source.wait_for_peers = live.keep_discovering or options.shared_dht;
    }
    const context = try create_context(io, magnet, options);
    try source.start_peer_refresh(
        io,
        context,
        if (options.policy) |policy| &policy.deadline_ms else null,
    );
    var local_progress: progress_module.Progress = .{};
    var local_monitor: tracker_monitor.Monitor = .{};
    var local_network: network_monitor.Monitor = .{};
    var effective = options;
    effective.progress = options.progress orelse &local_progress;
    effective.network = options.network orelse &local_network;
    in_place.assign_defaults(@TypeOf(workspace.tracking), &workspace.tracking);
    var tracking = create_tracking(io, context, effective, .{
        .workspace = &workspace.tracking,
        .monitor = options.tracker orelse &local_monitor,
    });
    source.tracking = &tracking;
    defer if (source.tracking != null) tracking.stop();
    try get_sources(io, magnet, &source, context, effective, workspace);
}

const Tracking = struct {
    workspace: *lifecycle.Workspace,
    monitor: *tracker_monitor.Monitor,
};

fn create_tracking(
    io: Io,
    context: discovery.Context,
    options: Options,
    tracking: Tracking,
) lifecycle.Service {
    return .{
        .io = io,
        .workspace = tracking.workspace,
        .peer_inbox = if (options.live) |live| &live.peers else null,
        .tls_root_der = options.tls_root_der,
        .progress = options.progress.?,
        .uploaded_bytes = &options.network.?.uploaded_bytes,
        .received_bytes = &options.network.?.received_bytes,
        .monitor = tracking.monitor,
        .info_hash = context.info_hash,
        .peer_id = context.peer_id,
        .key = context.key,
        .deadline_ms = context.deadline_ms,
        .policy_deadline_ms = if (options.policy) |policy| &policy.deadline_ms else null,
        .timeout_ms = options.tracker_tuning.completion_ms(context.operation_timeout_ms),
        .network = options.announce,
        .dns_policy = options.tracker_policy.dns_policy,
        .external_address = options.tracker_policy.external_address,
        .fanout = options.tracker_policy.fanout,
        .scrape_interval_ms = options.tracker_policy.scrape_interval_ms,
        .alert_sink = options.alert_sink,
        .num_want = options.tracker_tuning.num_want,
        .announce_interval_s_min = options.tracker_tuning.announce_interval_s_min,
        .stop_timeout_ms = options.tracker_tuning.stop_timeout_ms,
        .announce_port = options.tracker_tuning.announce_port,
        .udp_timing = options.tracker_tuning.udp_timing,
        .backoff_pct = options.tracker_tuning.backoff_pct,
        .listen_port = context.listening_port orelse 0,
        .ip_filter = if (options.apply_ip_filter_to_trackers) options.peer_filter else null,
        .private = if (options.cached_torrent) |torrent| torrent.private_torrent else false,
    };
}

fn create_source(
    io: Io,
    magnet: magnet_module.Magnet,
    options: Options,
    workspace: *Workspace,
    dht_source: ?discovery.Dht,
) !discovery.Source {
    if (options.cached_torrent) |torrent| return discovery.Source.init_cached(
        magnet,
        &workspace.sources,
        .{
            .dht = dht_source,
            .tls_root_der = options.tls_root_der,
            .catalog = shuffled_catalog(
                io,
                try known_catalog(magnet, options.cached_catalog),
                options.tracker_entropy,
            ),
            .private_torrent = torrent.private_torrent,
            .replace_magnet_trackers = options.tracker_override != null,
        },
    );
    if (options.tracker_override) |catalog| return discovery.Source.init_cached(
        magnet,
        &workspace.sources,
        .{
            .dht = dht_source,
            .tls_root_der = options.tls_root_der,
            .catalog = shuffled_catalog(io, catalog.*, options.tracker_entropy),
            .private_torrent = false,
            .replace_magnet_trackers = true,
        },
    );
    const discovering = options.shared_dht or
        if (options.live) |live| live.keep_discovering else false;
    if (options.live != null and discovering) return discovery.Source.init_cached(
        magnet,
        &workspace.sources,
        .{
            .dht = dht_source,
            .tls_root_der = options.tls_root_der,
            .catalog = shuffled_catalog(
                io,
                try tracker_tiers.Catalog.from_magnet_tiered(magnet),
                options.tracker_entropy,
            ),
            .private_torrent = false,
        },
    );
    var source = try discovery.Source.init_with_trust(
        magnet,
        &workspace.sources,
        dht_source,
        options.tls_root_der,
    );
    source.shuffle_tiers(shuffle_entropy(io, options.tracker_entropy));
    return source;
}

fn create_context(io: Io, magnet: magnet_module.Magnet, options: Options) !discovery.Context {
    var identity: [24]u8 = undefined;
    io.random(&identity);
    identity[0..20].* = seed.session_peer_id(io, options.peer_fingerprint);
    return .{
        .listening_port = if (options.incoming_seed) |incoming| try incoming.port() else null,
        .listening_address = if (options.incoming_seed) |incoming| incoming.bound_address else null,
        .info_hash = magnet.info_hash_v1 orelse return error.UnsupportedFormat,
        .peer_id = identity[0..20].*,
        .key = std.mem.readInt(u32, identity[20..24], .big),
        .deadline_ms = try transfer_deadline.finish_ms(.{
            .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
            .timeout_ms = options.timeout_ms,
        }),
        .operation_timeout_ms = options.source_timeout_ms,
        .dns_server = options.dns_server,
    };
}

fn get_sources(
    io: Io,
    magnet: magnet_module.Magnet,
    source: *discovery.Source,
    context: discovery.Context,
    options: Options,
    workspace: *Workspace,
) !void {
    if (options.cached_torrent) |torrent| {
        if (magnet.info_hash_v1 == null or
            !std.mem.eql(u8, &torrent.info_hash, &magnet.info_hash_v1.?))
            return error.InfoHashMismatch;
        return download_v1(io, .{
            .torrent = torrent,
            .magnet = magnet,
            .source = source,
            .context = context,
            .peer_index = 0,
        }, options, workspace);
    }
    if (options.hybrid_cache) |cache| if (cache.catalogue != null) {
        return get_hybrid(io, magnet, source, context, options, workspace, .{});
    };
    const resolved = try resolve_sources(io, source, context, options, workspace);
    const torrent = switch (resolved.catalogue) {
        .v1 => |value| value,
        .hybrid => |bytes| {
            return get_hybrid(io, magnet, source, context, options, workspace, .{
                .bytes = bytes,
                .address = source.peers()[resolved.peer_index],
            });
        },
    };
    return download_v1(io, .{
        .torrent = torrent,
        .magnet = magnet,
        .source = source,
        .context = context,
        .peer_index = resolved.peer_index,
    }, options, workspace);
}

const ResolvedV1 = struct {
    torrent: torrent_module.Torrent,
    magnet: magnet_module.Magnet,
    source: *discovery.Source,
    context: discovery.Context,
    peer_index: usize,
};

fn download_v1(io: Io, resolved: ResolvedV1, options: Options, workspace: *Workspace) !void {
    const upgraded = try ssl_upgrade(io, resolved.torrent, options);
    return transfer_v1(io, resolved, upgraded, workspace);
}

fn prepare_v1(
    io: Io,
    resolved: ResolvedV1,
    options: Options,
    workspace: *Workspace,
) !V1Storage {
    const torrent = resolved.torrent;
    const source = resolved.source;
    const context = resolved.context;
    if (torrent.private_torrent and options.dht_bootstrap != null)
        return error.PrivateTorrentDhtForbidden;
    _ = try tcp.layout_for(torrent);
    if (source.tracking) |tracking| {
        tracking.accounting = .{ .known = torrent.length_bytes };
        tracking.private = torrent.private_torrent;
    }
    source.private_torrent = source.private_torrent or torrent.private_torrent;
    const initial = initial_selection(options);
    var selected = if (initial != null)
        selection.all_selected
    else
        try selection.file_bits(torrent, source.selection);
    if (options.policy) |policy| {
        try configure_policy(io, policy, torrent, initial orelse .{ .mask = selected });
        selected = policy.snapshot(io).selected_files;
        policy.deadline_ms.store(context.deadline_ms, .release);
    }
    if (options.live) |live| {
        live.selected_files.store(selected, .release);
        live.publish_metadata(torrent);
    }
    if (options.progress) |progress| {
        progress.metadata(torrent.length_bytes, torrent.piece_count());
        progress.verifying();
    }
    workspace.phase = .legacy_transfer;
    const selected_words = try policy_words(io, torrent, options);
    const selected_mask: ?u64 = if (selected_words != null)
        null
    else if (source.selection.explicit or options.policy != null)
        selected
    else
        null;
    if (options.live) |live| try live.wait_for_admission(io, context.deadline_ms);
    const storage = try open_v1_storage(io, torrent, options, workspace, .{
        .mask = selected_mask,
        .words = selected_words,
        .resume_existing = options.resume_existing,
    });
    if (options.live) |live| live.publish_storage(storage);
    if (options.progress) |progress| progress.output_opened.store(true, .release);
    return .{ .storage = storage, .selected_mask = selected_mask };
}

fn transfer_v1(io: Io, resolved: ResolvedV1, options: Options, workspace: *Workspace) !void {
    const torrent = resolved.torrent;
    const source = resolved.source;
    const context = resolved.context;
    const prepared = prepare_v1(io, resolved, options, workspace) catch |err|
        return swarm.local_failure(err);
    const storage = prepared.storage;
    defer if (options.live == null) storage.close(io);
    var attempts = try v1_attempts(io, resolved, options, workspace, prepared);
    attempts.encryption = options.encryption;
    attempts.proxy = options.proxy;
    attempts.handoff = handoff_stash(options);
    attempts.return_when_whole = options.policy != null and
        options.seed_after_download != null and options.incoming_seed != null;
    errdefer if (attempts.return_when_whole) if (options.network) |network|
        network.stop_listening();
    try transfer_sources(io, source, context, attempts, torrent, .{
        .cached = options.cached_torrent != null,
    });
    download.complete(io, torrent, storage) catch |err| return swarm.local_failure(err);
    if (options.seed_after_download) |config| {
        const retired = try retire_incoming(io, options);
        options.done_after_flush.?.store(true, .release);
        var completion: accounting.Completion = .{};
        const known = options.tracker_override orelse options.cached_catalog;
        const catalog = try known_catalog(resolved.magnet, known);
        if (source.tracking) |tracking| {
            const address = seed_address(config, retired.address);
            tracking.leave_to_seed(.{
                .catalog = &catalog,
                .port = address.getPort(),
            }, &completion);
            source.tracking = null;
        }
        source.deinit(io);
        try seed_existing(io, resolved.magnet, torrent, storage, options, .{
            .peer_id = context.peer_id,
            .key = context.key,
            .handoff = retired.stash orelse attempts.handoff,
            .listen_address = retired.address,
            .completion = &completion,
        }, false);
    }
}

fn seed_address(
    config: auto_seed.SeedAfterDownload,
    retired: ?Io.net.IpAddress,
) Io.net.IpAddress {
    if (config.incoming_listener != null or config.address.getPort() != 0) return config.address;
    return retired orelse config.address;
}

fn retire_incoming(io: Io, options: Options) !incoming_seed.Retired {
    const manager = options.incoming_seed orelse return .{};
    errdefer if (options.network) |network| network.stop_listening();
    return manager.retire(io);
}

const StorageSelection = struct { mask: ?u64, words: ?[]const u64, resume_existing: bool };

fn open_v1_storage(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
    chosen: StorageSelection,
) !files_module.Storage {
    return files_module.open(io, torrent, options.storage.apply(torrent.multi_file, .{
        .path = options.output_path,
        .file_paths = options.file_paths,
        .resume_existing = chosen.resume_existing,
        .dynamic_selection = options.policy != null,
        .selected_files = chosen.mask,
        .selected_set = chosen.words,
        .output_opened = if (options.progress) |progress| &progress.output_opened else null,
    }), &legacy_workspace(workspace).storage);
}

fn reopen_v1_storage(
    io: Io,
    magnet: magnet_module.Magnet,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !void {
    const live = options.live orelse return error.InvalidSeedOptions;
    const selected = if (options.policy) |policy|
        policy.snapshot(io).selected_files
    else
        live.selected_files.load(.acquire);
    const words = try policy_words(io, torrent, options);
    const explicit = (try selection.from_magnet(magnet)).explicit;
    workspace.phase = .legacy_transfer;
    const storage = try open_v1_storage(io, torrent, options, workspace, .{
        .mask = if (words == null and (explicit or options.policy != null)) selected else null,
        .words = words,
        .resume_existing = true,
    });
    live.publish_storage(storage);
}

fn policy_words(io: Io, torrent: torrent_module.Torrent, options: Options) !?[]const u64 {
    const policy = options.policy orelse return null;
    if (torrent.files.len <= file_policy.files_max) return null;
    if (initial_selection(options) == null) return null;
    return try policy.copy_selected(io, options.selection_scratch);
}

const V1Storage = struct { storage: files_module.Storage, selected_mask: ?u64 };

fn v1_attempts(
    io: Io,
    resolved: ResolvedV1,
    options: Options,
    workspace: *Workspace,
    prepared: V1Storage,
) !download.Attempts {
    const source = resolved.source;
    const context = resolved.context;
    return .{
        .peer_filter = options.peer_filter,
        .tracker_exchange = if (source.private_torrent) null else &workspace.trackers,
        .priority_address = try download.priority_address(io, .{
            .external = options.tracker_policy.external_address,
            .listen = context.listening_address,
        }),
        .webseeds = options.webseeds,
        .transport = options.transport,
        .transport_fallback = options.transport_fallback,
        .policy = options.policy,
        .incoming_seed = options.incoming_seed,
        .policy_timeout_ms = options.policy_timeout_ms orelse options.timeout_ms,
        .storage = prepared.storage,
        .workspace = legacy_workspace(workspace),
        .peers = source.peers(),
        .selected_files = prepared.selected_mask,
        .start_index = resolved.peer_index,
        .peer_id = context.peer_id,
        .deadline_ms = context.deadline_ms,
        .peer_timeout_ms = options.peer_timeout_ms,
        .progress = options.progress,
        .live = options.live,
        .network = options.network,
        .tuning = options.swarm_tuning,
        .class_limiter = options.class_limiter,
        .verified_pieces = options.verified_pieces,
        .holepunch = options.holepunch,
        .utp_relay = options.utp_relay,
        .utp_tuning = options.utp_tuning,
        .sequential = options.sequential,
        .piece_deadlines = options.piece_deadlines,
        .alert_sink = options.alert_sink,
        .peer_stats = options.peer_stats,
        .inbound = options.inbound,
        .upload_mode = options.upload_mode,
        .allow_multiple_connections_per_ip = options.allow_multiple_connections_per_ip,
        .ssl_route = options.ssl_route,
        .peer_memory = options.peer_memory,
        .bans = options.bans,
        .jobs = options.tracker_policy.jobs,
    };
}

pub fn validate_auto_seed(config: ?SeedAfterDownload, bootstrap: ?Io.net.IpAddress) !void {
    try auto_seed.validate(config, bootstrap);
}

fn all_files(count: usize) u64 {
    return if (count >= 64) std.math.maxInt(u64) else (@as(u64, 1) << @as(u6, @intCast(count))) - 1;
}

fn resume_seed(
    io: Io,
    magnet: magnet_module.Magnet,
    options: Options,
    workspace: *Workspace,
) !void {
    const live = options.live orelse return error.InvalidSeedOptions;
    if (try live.metadata_format() == .v2) return auto_seed_v2.resume_seeding(
        io,
        magnet.info_hash_v1 orelse return error.InvalidInfoHash,
        try tracker_tiers.Catalog.from_magnet_tiered(magnet),
        try v2_seed_options(options),
    );
    const torrent = try live.metadata();
    if (!live.storage_ready.load(.acquire))
        reopen_v1_storage(io, magnet, torrent, options, workspace) catch |err|
            return swarm.local_failure(err);
    {
        try live.storage_mutex.lock(io);
        defer live.storage_mutex.unlock(io);
        files_module.share_all(io, live.storage);
    }
    const retired = try retire_incoming(io, options);
    var identity: [24]u8 = undefined;
    io.random(&identity);
    identity[0..20].* = seed.session_peer_id(io, options.peer_fingerprint);
    try seed_existing(io, magnet, torrent, live.storage, options, .{
        .peer_id = identity[0..20].*,
        .key = std.mem.readInt(u32, identity[20..24], .big),
        .handoff = retired.stash,
        .listen_address = retired.address,
    }, true);
}

const SeedIdentity = struct {
    peer_id: [20]u8,
    key: u32,
    handoff: ?*@import("seed_handoff.zig").Stash = null,
    listen_address: ?Io.net.IpAddress = null,
    completion: ?*const accounting.Completion = null,
};

fn handoff_stash(options: Options) ?*@import("seed_handoff.zig").Stash {
    if (options.seed_after_download == null or options.incoming_seed != null) return null;
    const workspace = options.seed_workspace orelse return null;
    return &workspace.handoff;
}

fn seed_existing(
    io: Io,
    magnet: magnet_module.Magnet,
    torrent: torrent_module.Torrent,
    storage: files_module.Storage,
    options: Options,
    identity: SeedIdentity,
    verify_existing: bool,
) !void {
    errdefer if (identity.handoff) |stash| stash.close_stored(io);
    errdefer if (options.incoming_seed != null) if (options.network) |network|
        network.stop_listening();
    var config = try auto_seed.inherit_peer_filter(
        options.seed_after_download orelse return error.InvalidSeedOptions,
        options.peer_filter,
    );
    config.address = seed_address(config, identity.listen_address);
    const workspace = (options.seed_workspace orelse return error.InvalidSeedOptions).prepare_v1();
    const live = options.live orelse return error.InvalidSeedOptions;
    const available = if (live.selected_files.load(.acquire) != all_files(torrent.files.len))
        try @import("seed_availability.zig").capture(
            live,
            torrent.piece_count(),
            &workspace.available,
        )
    else
        null;
    if (options.network) |network| if (network.tracker.board) |board| board.requeue(io);
    try seed.serve_existing(io, torrent, storage, .{
        .options = .{
            .transport = auto_seed.seed_transport(config, options.transport),
            .outgoing_only = config.outgoing_only,
            .address = config.address,
            .incoming_listener = config.incoming_listener,
            .peer_filter = config.peer_filter,
            .encryption = config.encryption,
            .proxy = config.proxy,
            .source_path = "",
            .tls_root_der = options.tls_root_der,
            .persistent = true,
            .pex = options.swarm_tuning.pex,
            .connections_limit = 0,
            .peer_timeout_ms = config.peer_timeout_ms,
            .announce_trackers = true,
            .tracker_policy = options.tracker_policy,
            .tracker_timeout_ms = config.tracker_timeout_ms,
            .dht_bootstrap = options.dht_bootstrap,
            .progress = options.progress,
            .monitor = options.network,
            .live = live,
            .peer_arena = options.seed_peer_arena,
            .peers_max = options.seed_peers_max,
            .startup_nodes = if (options.metadata_memory) |memory| memory.nodes else &.{},
            .apply_ip_filter_to_trackers = options.apply_ip_filter_to_trackers,
            .ssl_route = options.ssl_route,
            .host = options.seed_host,
        },
        .peer_id = identity.peer_id,
        .key = identity.key,
        .catalog = shuffled_catalog(
            io,
            try known_catalog(magnet, options.tracker_override orelse options.cached_catalog),
            options.tracker_entropy,
        ),
        .downloaded_bytes = &options.network.?.received_bytes,
        .verify_existing = verify_existing,
        .available = available,
        .handoff = identity.handoff,
        .completion = identity.completion,
    }, workspace);
}

fn v2_seed_options(options: Options) !auto_seed_v2.Options {
    const config = options.seed_after_download orelse return error.InvalidSeedOptions;
    return .{
        .transport = config.transport orelse options.transport,
        .config = try auto_seed.inherit_peer_filter(config, options.peer_filter),
        .workspace = options.seed_workspace orelse return error.InvalidSeedOptions,
        .host = options.seed_host,
        .live = options.live orelse return error.InvalidSeedOptions,
        .progress = options.progress orelse return error.InvalidSeedOptions,
        .network = options.network orelse return error.InvalidSeedOptions,
        .done_after_flush = options.done_after_flush orelse return error.InvalidSeedOptions,
        .tls_root_der = options.tls_root_der,
        .dht_bootstrap = options.dht_bootstrap,
        .tracker_policy = options.tracker_policy,
        .peer_arena = options.seed_peer_arena,
        .peers_max = options.seed_peers_max,
        .startup_nodes = if (options.metadata_memory) |memory| memory.nodes else &.{},
        .ssl_route = options.ssl_route,
        .pex = options.swarm_tuning.pex,
        .mirror_board = options.mirror_board,
    };
}

const HybridInfo = struct { bytes: []const u8 = &.{}, address: ?Io.net.IpAddress = null };

fn legacy_workspace(workspace: *Workspace) *download.Workspace {
    std.debug.assert(workspace.phase != .hybrid_transfer);
    return workspace.transfer.legacy();
}

fn hybrid_workspace(workspace: *Workspace) *hybrid_magnet.Workspace {
    std.debug.assert(workspace.phase != .legacy_transfer);
    return workspace.transfer.hybrid();
}

fn get_hybrid(
    io: Io,
    magnet: magnet_module.Magnet,
    source: *discovery.Source,
    context: discovery.Context,
    options: Options,
    workspace: *Workspace,
    info: HybridInfo,
) !void {
    workspace.phase = .hybrid_transfer;
    const forwarded = try hybrid_options(io, magnet, context, options, workspace, info);
    try hybrid_magnet.get(io, info.bytes, source, context, forwarded, hybrid_workspace(workspace));
}

fn hybrid_swarm(tuning: download.SwarmTuning) @import("v2_magnet.zig").Swarm {
    return .{
        .peers_max = tuning.peers_max,
        .choking = tuning.choking,
        .request_queue_time_ms = tuning.request_queue_time_ms,
        .max_out_request_queue = tuning.max_out_request_queue,
        .send_redundant_have = tuning.send_redundant_have,
        .settings_live = tuning.settings_live,
        .pex = tuning.pex,
        .client_version = tuning.client_version,
    };
}

fn hybrid_options(
    io: Io,
    magnet: magnet_module.Magnet,
    context: discovery.Context,
    options: Options,
    workspace: *Workspace,
    info: HybridInfo,
) !hybrid_magnet.Options {
    return .{
        .peer_filter = options.peer_filter,
        .encryption = options.encryption,
        .proxy = options.proxy,
        .webseeds = options.webseeds,
        .policy = options.policy,
        .incoming_seed = options.incoming_seed,
        .global_progress = options.global_progress,
        .policy_timeout_ms = options.policy_timeout_ms orelse options.timeout_ms,
        .transport = options.transport,
        .transport_fallback = options.transport_fallback,
        .output_path = options.output_path,
        .file_paths = options.file_paths,
        .resume_existing = options.resume_existing,
        .source_timeout_ms = options.source_timeout_ms,
        .peer_timeout_ms = options.peer_timeout_ms,
        .forbid_private = options.dht_bootstrap != null,
        .progress = options.progress,
        .live = options.live,
        .network = options.network,
        .cache = options.hybrid_cache,
        .catalogue_memory = options.hybrid_memory,
        .nodes = parse_buffers(options, workspace).nodes,
        .metadata_address = info.address,
        .seed_after_download = if (options.incoming_seed == null and
            options.seed_after_download != null)
            try v2_seed_options(options)
        else
            null,
        .seed_catalog = if (options.seed_after_download != null)
            try tracker_tiers.Catalog.from_magnet_tiered(magnet)
        else
            .{},
        .alert_sink = options.alert_sink,
        .peer_stats = options.peer_stats,
        .storage = options.storage,
        .ssl_route = options.ssl_route,
        .ssl_service = options.ssl_service,
        .holepunch = options.holepunch,
        .utp_relay = options.utp_relay,
        .sequential = options.sequential,
        .piece_deadlines = options.piece_deadlines,
        .inbound = options.inbound,
        .upload_mode = options.upload_mode,
        .allow_multiple_connections_per_ip = options.allow_multiple_connections_per_ip,
        .swarm = hybrid_swarm(options.swarm_tuning),
        .jobs = options.tracker_policy.jobs,
        .utp_tuning = options.utp_tuning,
        .share_mode = options.swarm_tuning.share_mode,
        .peer_memory = options.peer_memory,
        .bans = options.bans,
        .dialing = if (options.swarm_tuning.dialing) |dialing|
            .{ .control = dialing.control, .connect_boost = dialing.connect_boost }
        else
            null,
        .class_limiter = options.class_limiter,
        .priority_address = try download.priority_address(io, .{
            .external = options.tracker_policy.external_address,
            .listen = context.listening_address,
        }),
    };
}

fn resolve_sources(
    io: Io,
    source: *discovery.Source,
    context: discovery.Context,
    options: Options,
    workspace: *Workspace,
) !Resolved {
    var last_error: anyerror = error.NoPeers;
    while (try source.next_available_batch(io, context)) |batch| {
        var resolved = resolve_batch(io, source, .{
            .peer_filter = options.peer_filter,
            .encryption = options.encryption,
            .proxy = options.proxy,
            .transport = options.transport,
            .transport_fallback = options.transport_fallback,
            .peers = source.peers()[batch.start..batch.end],
            .info_hash = context.info_hash,
            .peer_id = context.peer_id,
            .deadline_ms = context.deadline_ms,
            .peer_timeout_ms = options.peer_timeout_ms,
            .memory = options.metadata_memory,
            .buffers = parse_buffers(options, workspace),
            .ssl_route = options.ssl_route,
            .utp_relay = options.utp_relay,
        }, workspace) catch |err| {
            if (download.scope(err) == .transfer) return err;
            last_error = err;
            continue;
        };
        resolved.peer_index += batch.start;
        return resolved;
    }
    return source.exhausted_failure(io, last_error, context.deadline_ms);
}

const TransferMode = struct { cached: bool };

fn transfer_sources(
    io: Io,
    source: *discovery.Source,
    context: discovery.Context,
    initial: download.Attempts,
    torrent: torrent_module.Torrent,
    mode: TransferMode,
) !void {
    const beside = announces_beside(source, mode);
    var attempts = initial;
    var context_next = context;
    var last_error: anyerror = error.NoPeers;
    if (source.admit_addresses()) attempts.peers = source.peers();
    while (true) {
        transfer_batch(io, source, context_next, torrent, attempts, mode) catch |err| {
            const exhausted = err == error.NoPeers and !beside;
            if (exhausted or download.scope(err) == .transfer) return err;
            if (attempts.policy) |policy|
                if (policy.external_error(io)) |failure| return failure;
            last_error = err;
            const finish_ms = if (attempts.policy) |policy|
                policy.deadline_ms.load(.acquire)
            else
                context.deadline_ms;
            if (Io.Clock.awake.now(io).toMilliseconds() >= finish_ms) {
                return error.Timeout;
            }
            context_next.deadline_ms = finish_ms;
            attempts.deadline_ms = finish_ms;
            context_next.left_bytes = remaining_bytes(torrent, &attempts.workspace.verified);
            _ = try source.adopt_exchanged(io);
            if (try source.next_available_batch(io, context_next)) |batch| {
                attempts.peers = source.peers()[batch.start..batch.end];
                attempts.start_index = 0;
                continue;
            }
            return last_error;
        };
        return;
    }
}

fn announces_beside(source: *const discovery.Source, mode: TransferMode) bool {
    return mode.cached or source.peer_inbox != null;
}

fn transfer_batch(
    io: Io,
    source: *discovery.Source,
    context: discovery.Context,
    torrent: torrent_module.Torrent,
    attempts: download.Attempts,
    mode: TransferMode,
) !void {
    var work: discovery_work.Work = .{
        .source = source,
        .context = context,
        .tracker_mask = 0,
        .replay_required = false,
        .policy = attempts.policy,
    };
    defer work.stop(io);
    if (attempts.incoming_seed != null) {
        if (announces_beside(source, mode)) return fetch_cached(io, torrent, attempts, &work);
        try work.prepare(io, attempts.deadline_ms);
        return fetch_peers(io, torrent, attempts);
    }
    if (source.peer_inbox != null)
        return fetch_prepared(io, torrent, attempts, &work);
    var future = if (source.tracking) |service| try service.start() else null;
    defer if (future) |*task| task.cancel(io);
    try fetch_peers(io, torrent, attempts);
}

fn fetch_peers(
    io: Io,
    torrent: torrent_module.Torrent,
    attempts: download.Attempts,
) !void {
    return download.fetch_peers(io, torrent, attempts);
}

fn fetch_cached(
    io: Io,
    torrent: torrent_module.Torrent,
    attempts: download.Attempts,
    work: *discovery_work.Work,
) !void {
    work.context.announce_only = true;
    return fetch_prepared(io, torrent, attempts, work);
}

fn fetch_prepared(
    io: Io,
    torrent: torrent_module.Torrent,
    attempts: download.Attempts,
    work: *discovery_work.Work,
) !void {
    var preparation = try io.concurrent(prepare_cached, .{ io, work, .{
        .deadline_ms = attempts.deadline_ms,
        .policy = attempts.policy,
    } });
    const result = fetch_peers(io, torrent, attempts);
    const replaying = work.source.trackers_len != 0;
    const starved = if (result) |_| false else |err| replaying and err == error.NoPeers;
    const prepared = if (starved) preparation.await(io) else preparation.cancel(io);
    if (starved) if (prepared) |_| {} else |err| if (err == error.Canceled) return err;
    return cached_result(result, prepared);
}

fn cached_result(result: anyerror!void, prepared: anyerror!void) !void {
    const primary: ?anyerror = if (result) |_| null else |err| err;
    const background: ?anyerror = if (prepared) |_| null else |err| err;
    if (primary) |failure| if (failure != error.Canceled) return failure;
    if (background) |failure| {
        if (failure != error.Canceled and discovery.scope(failure) == .transfer) return failure;
    }
    if (primary) |failure| return failure;
}

const CachedPreparation = struct { deadline_ms: i64, policy: ?*file_policy.Controller };

fn prepare_cached(io: Io, work: *discovery_work.Work, options: CachedPreparation) !void {
    if (work.source.trackers_len != 0) if (work.source.tracking) |service| {
        service.monitor.phase.store(.announcing, .release);
    };
    var context = work.context;
    context.deadline_ms = options.deadline_ms;
    const prepared = prepare_trackers(io, work, options);
    if (prepared) |_| {} else |err| {
        if (err == error.Canceled or discovery.scope(err) == .transfer) return err;
    }
    try work.source.forward_hosts(io, context);
    return prepared;
}

fn prepare_trackers(io: Io, work: *discovery_work.Work, options: CachedPreparation) !void {
    work.prepare(io, options.deadline_ms) catch |err| {
        if (err == error.Canceled) return err;
        if (discovery.scope(err) == .transfer) {
            if (options.policy) |policy| policy.report_external_failure(io, err);
            return err;
        }
        work.maintain() catch |failure| {
            if (options.policy) |policy| policy.report_external_failure(io, failure);
            return failure;
        };
        return err;
    };
}

fn remaining_bytes(torrent: torrent_module.Torrent, verified: []const u8) u64 {
    var remaining = torrent.length_bytes;
    for (0..torrent.piece_count()) |index| {
        if (!resume_module.has_piece(verified, @intCast(index))) continue;
        const offset = index * torrent.piece_length_bytes;
        remaining -= @min(torrent.piece_length_bytes, torrent.length_bytes - offset);
    }
    return remaining;
}

const Attempts = struct {
    peer_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    encryption: mse.policy.Settings = .{},
    proxy: ?proxy.Config = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    peers: []const Io.net.IpAddress,
    info_hash: [20]u8,
    peer_id: [20]u8,
    deadline_ms: i64,
    peer_timeout_ms: u32,
    memory: ?peer_metadata.Memory = null,
    buffers: ?ParseBuffers = null,
    ssl_route: ?@import("ssl_torrents.zig").PeerRoute = null,
    utp_relay: ?*@import("../net/utp/multiplexer.zig").Multiplexer = null,
};

const Catalogue = union(enum) { v1: torrent_module.Torrent, hybrid: []const u8 };
const Resolved = struct { catalogue: Catalogue, peer_index: usize };

fn resolve_batch(
    io: Io,
    source: *discovery.Source,
    attempts: Attempts,
    workspace: *Workspace,
) !Resolved {
    var future = if (source.tracking) |service| try service.start() else null;
    defer if (future) |*task| task.cancel(io);
    return resolve(io, attempts, workspace);
}

fn resolve(io: Io, attempts: Attempts, workspace: *Workspace) !Resolved {
    var last_error: anyerror = error.NoPeers;
    for (attempts.peers, 0..) |peer, index| {
        const now_ms = Io.Clock.awake.now(io).toMilliseconds();
        const finish_ms = try transfer_deadline.candidate_finish_ms(.{
            .now_ms = now_ms,
            .finish_ms = attempts.deadline_ms,
            .timeout_ms = attempts.peer_timeout_ms,
            .alternatives = attempts.peers.len - index - 1,
        });
        const timeout_ms = try transfer_deadline.remaining_ms(.{
            .now_ms = now_ms,
            .finish_ms = finish_ms,
        });
        const bytes = metadata.fetch(io, .{
            .peer_filter = attempts.peer_filter,
            .encryption = attempts.encryption,
            .proxy = attempts.proxy,
            .transport = attempts.transport,
            .transport_fallback = attempts.transport_fallback,
            .utp_workspace = if (attempts.transport == .utp or attempts.transport_fallback)
                &legacy_workspace(workspace).transports[0]
            else
                null,
            .address = peer,
            .info_hash = attempts.info_hash,
            .allow_v2_upgrade = true,
            .peer_id = attempts.peer_id,
            .timeout_ms = timeout_ms,
            .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(
                @as(i96, finish_ms) * std.time.ns_per_ms,
            ) },
            .memory = attempts.memory,
            .ssl_route = attempts.ssl_route,
            .utp_relay = attempts.utp_relay,
        }, &workspace.metadata) catch |err| {
            if (download.scope(err) == .transfer) return err;
            last_error = peer_failure.peer_budget_failure(err);
            continue;
        };
        return .{
            .catalogue = try parse_catalogue(
                bytes,
                attempts.buffers orelse parse_buffers(.{ .output_path = "" }, workspace),
                workspace,
            ),
            .peer_index = index,
        };
    }
    _ = try transfer_deadline.remaining_ms(.{
        .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
        .finish_ms = attempts.deadline_ms,
    });
    return last_error;
}

fn parse_catalogue(bytes: []const u8, buffers: ParseBuffers, workspace: *Workspace) !Catalogue {
    const legacy = torrent_module.parse_info(bytes, .{
        .nodes = buffers.nodes,
        .files = buffers.files,
        .path_components = buffers.paths,
    }) catch |err| {
        if (err != error.UnsupportedFormat) return err;
        const tree = try bencode.parse_with_buffer(bytes, buffers.nodes, .{
            .dict_keys_max = bencode.dict_keys_limit,
        });
        if (tree.get(tree.root_index, "pieces") == null or
            (tree.get(tree.root_index, "files") == null and
                tree.get(tree.root_index, "length") == null)) return error.UnsupportedFormat;
        const scratch = hybrid_workspace(workspace);
        const torrent = try torrent_v2_module.parse_info(bytes, .{
            .nodes = buffers.nodes,
            .files = &scratch.files,
            .path_components = &scratch.paths,
        });
        if (torrent.hybrid == null) return error.UnsupportedFormat;
        return .{ .hybrid = bytes };
    };
    return .{ .v1 = legacy };
}

test "magnet download: one hostile metadata peer cannot end the resolution" {
    try peer_failure.expect_scopes(download.Fatal, &peer_failure.remote_samples);
    try peer_failure.expect_scopes(download.Fatal, &.{
        error.ExtensionsUnsupported,
        error.MetadataRejected,
        error.UnsolicitedMetadata,
        error.MetadataFrameLimit,
        error.HeaderTooLarge,
        error.InvalidMetadataSize,
        error.SizeMismatch,
        error.ConflictingBlock,
        error.InvalidMetadata,
        error.UnsortedKeys,
    });
}

test "magnet hybrid: transfer-wide limits and deadlines follow the switch to hybrid metadata" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var limiter: @import("class_rates.zig").Limiter = undefined;
    const listen: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    const forwarded = try hybrid_options(testing_io, undefined, .{
        .listening_address = listen,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = 4,
        .operation_timeout_ms = 5,
    }, .{
        .output_path = "unused-hybrid-forwarding",
        .class_limiter = &limiter,
        .policy_timeout_ms = 1234,
        .timeout_ms = 5678,
    }, workspace, .{});
    try std.testing.expect(forwarded.class_limiter == &limiter);
    try std.testing.expectEqual(@as(u32, 1234), forwarded.policy_timeout_ms);
    try std.testing.expect(forwarded.priority_address.?.eql(&listen));
}

test "magnet download: oversized peer budget fails before discovery" {
    try std.testing.expectError(error.InvalidTimeout, get(testing_io, undefined, .{
        .output_path = "unused-magnet-deadline",
        .timeout_ms = std.math.maxInt(u32),
        .peer_timeout_ms = 60001,
    }, undefined));
}

test "magnet uTP: unsupported formats and invalid seeding fail before discovery or files" {
    const magnet: magnet_module.Magnet = .{
        .source = &.{},
        .decoded = &.{},
        .parameters = &.{},
        .info_hash_v1 = @splat(1),
        .info_hash_v2 = @splat(2),
    };
    try std.testing.expectError(error.UnsupportedTransport, get(testing_io, magnet, .{
        .transport = .utp,
        .output_path = "unused-utp-hybrid",
    }, undefined));
    var v1 = magnet;
    v1.info_hash_v2 = null;
    try std.testing.expectError(error.InvalidSeedOptions, get(testing_io, v1, .{
        .transport = .utp,
        .output_path = "unused-utp-auto-seed",
        .seed_after_download = .{},
    }, undefined));
}

test "magnet: a stalling metadata peer is a peer timeout while the deadline remains" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const peers = [_]Io.net.IpAddress{server.socket.address};
    const now_ms = Io.Clock.awake.now(io).toMilliseconds();
    const result = resolve(io, .{
        .peers = &peers,
        .info_hash = @splat(0),
        .peer_id = @splat(1),
        .deadline_ms = now_ms + 30000,
        .peer_timeout_ms = 100,
    }, workspace);
    try std.testing.expectError(error.PeerTimeout, result);
    try std.testing.expectEqual(peer_failure.Scope.peer, download.scope(error.PeerTimeout));
    try std.testing.expect(@import("peer_wait.zig").awaiting(error.PeerTimeout));
}

test "magnet uTP: IPv6 metadata candidates preserve the global deadline" {
    const peers = [_]Io.net.IpAddress{.{ .ip6 = .loopback(1) }};
    try std.testing.expectError(error.Timeout, resolve(testing_io, .{
        .transport = .utp,
        .peers = &peers,
        .info_hash = @splat(0),
        .peer_id = @splat(1),
        .deadline_ms = 0,
        .peer_timeout_ms = 1000,
    }, undefined));
}

fn wait_cached_policy(policy: *file_policy.Controller) !void {
    const io = testing_io;
    for (0..1000) |_| {
        policy.mutex.lockUncancelable(io);
        const waiting = policy.waiting;
        policy.mutex.unlock(io);
        if (waiting and file_policy.is_complete(policy.snapshot(io))) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestCachedPolicyNotReady;
}

test "magnet policy: authenticated cached metadata resumes an empty target without its peer" {
    const io = testing_io;
    var nodes: [32]bencode.Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try torrent_module.parse_info(
        "d6:lengthi0e4:name1:x12:piece lengthi1e6:pieces0:e",
        .{ .nodes = &nodes, .files = &files, .path_components = &paths },
    );
    var uri: [256]u8 = undefined;
    const hash = std.fmt.bytesToHex(torrent.info_hash, .lower);
    const text = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:1", .{hash});
    var parameters: [4]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(text, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var parent: [4096]u8 = undefined;
    var path: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var policy_streams: file_policy.StreamStorage = undefined;
    var policy: file_policy.Controller = .{ .streams_storage = &policy_streams };
    try policy.configure(io, 1, 0);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const options: Options = .{
        .policy = &policy,
        .cached_torrent = torrent,
        .output_path = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..length]}),
        .timeout_ms = 500,
        .peer_timeout_ms = 100,
    };
    var future = try io.concurrent(get, .{ io, magnet, options, workspace });
    defer future.cancel(io) catch {};
    try wait_cached_policy(&policy);
    try std.testing.expectEqual(@as(u64, 0), policy.snapshot(io).selected_files);
    try std.testing.expectError(error.Canceled, future.cancel(io));
}

test "torrent envelope: preparation saturation fails before cached storage or source access" {
    const io = testing_io;
    var vtable = io.vtable.*;
    vtable.concurrent = Io.failing.vtable.concurrent;
    const saturated: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    var work: discovery_work.Work = .{
        .source = undefined,
        .context = undefined,
        .tracker_mask = 0,
        .replay_required = false,
    };
    work.context = .{
        .info_hash = @splat(0),
        .peer_id = @splat(1),
        .key = 0,
        .deadline_ms = 1,
        .operation_timeout_ms = 1,
    };
    try std.testing.expectError(error.ConcurrencyUnavailable, fetch_cached(
        saturated,
        undefined,
        .{
            .storage = undefined,
            .workspace = undefined,
            .peers = &.{},
            .peer_id = @splat(1),
            .deadline_ms = 1,
            .peer_timeout_ms = 1,
        },
        &work,
    ));
    try std.testing.expect(work.future == null);
    try std.testing.expect(!work.started);
}

test "torrent envelope: cache preparation preserves primary errors and late fatal cancellation" {
    try std.testing.expectError(error.NoSpaceLeft, cached_result(
        error.NoSpaceLeft,
        error.ConcurrencyUnavailable,
    ));
    try std.testing.expectError(error.ConcurrencyUnavailable, cached_result(
        error.Canceled,
        error.ConcurrencyUnavailable,
    ));
    try std.testing.expectError(error.Canceled, cached_result(error.Canceled, error.Timeout));
    try cached_result({}, error.Timeout);
    try cached_result({}, error.Canceled);
}

test "magnet policy: metadata publication enables streams before storage and workers" {
    const io = testing_io;
    var nodes: [32]bencode.Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try torrent_module.parse_info(
        "d6:lengthi3e4:name1:x12:piece lengthi3e6:pieces20:01234567890123456789e",
        .{ .nodes = &nodes, .files = &files, .path_components = &paths },
    );
    var policy_streams: file_policy.StreamStorage = undefined;
    var policy: file_policy.Controller = .{ .streams_storage = &policy_streams };
    var live: stream_module.Live = .{};
    var source: discovery.Source = .{ .workspace = undefined };
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.InvalidOutputPath, download_v1(io, .{
        .torrent = torrent,
        .magnet = undefined,
        .source = &source,
        .context = .{
            .info_hash = torrent.info_hash,
            .peer_id = @splat(0),
            .key = 0,
            .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 1000,
            .operation_timeout_ms = 1000,
        },
        .peer_index = 0,
    }, .{ .policy = &policy, .live = &live, .output_path = "" }, workspace));
    try std.testing.expectEqual(torrent.info_hash, (try live.metadata()).info_hash);
    try std.testing.expect(!live.storage_ready.load(.acquire));
    const reservation = try policy.reserve_range(io, .{
        .geometry = try @import("stream_ranges.zig").prepare(&live, .{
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
}

test "magnet trackers: the IP filter blocks tracker hosts unless trackers are exempted" {
    const io = testing_io;
    const controller_module = @import("../net/ip_filter_controller.zig");
    const filter = try std.testing.allocator.create(controller_module.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(controller_module.Controller, filter);
    const blocked: Io.net.IpAddress = .{ .ip4 = .loopback(6969) };
    const range = try @import("../net/ip_filter.zig").Range.addresses(blocked, blocked);
    _ = try filter.configure(io, &.{range});
    const tracking_workspace = try std.testing.allocator.create(lifecycle.Workspace);
    defer std.testing.allocator.destroy(tracking_workspace);
    var monitor: tracker_monitor.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var network: network_monitor.Monitor = .{};
    var options: Options = .{
        .peer_filter = filter,
        .output_path = "",
        .progress = &progress,
        .network = &network,
    };
    const context: discovery.Context = .{
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 1000,
        .operation_timeout_ms = 1000,
    };
    const tracking: Tracking = .{ .workspace = tracking_workspace, .monitor = &monitor };
    const service = create_tracking(io, context, options, tracking);
    try std.testing.expect(service.tracker_blocked(blocked));
    const allowed: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 2 }, .port = 6969 } };
    try std.testing.expect(!service.tracker_blocked(allowed));
    options.apply_ip_filter_to_trackers = false;
    const exempt = create_tracking(io, context, options, tracking);
    try std.testing.expect(!exempt.tracker_blocked(blocked));
}

test "magnet trackers: catalogs shuffle only within their tiers" {
    var catalog: tracker_tiers.Catalog = .{};
    const urls = [_][]const u8{ "udp://a:1", "udp://b:1", "udp://c:1", "udp://d:1", "udp://e:1" };
    const tiers = [_]u8{ 0, 0, 0, 1, 1 };
    for (urls, tiers, 0..) |url, tier, index| {
        catalog.entries[index] = .{ .url = url, .tier = tier };
    }
    catalog.len = urls.len;
    var changed = false;
    for (0..32) |round| {
        const shuffled = shuffled_catalog(testing_io, catalog, @splat(@intCast(round)));
        try std.testing.expectEqual(catalog.len, shuffled.len);
        for (shuffled.entries[0..shuffled.len], tiers) |entry, tier| {
            try std.testing.expectEqual(tier, entry.tier);
            const first = std.mem.eql(u8, entry.url, "udp://d:1") or
                std.mem.eql(u8, entry.url, "udp://e:1");
            try std.testing.expectEqual(tier == 1, first);
        }
        changed = changed or !std.mem.eql(u8, shuffled.entries[0].url, "udp://a:1");
    }
    try std.testing.expect(changed);
}
