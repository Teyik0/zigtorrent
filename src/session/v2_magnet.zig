const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const incoming_seed = @import("incoming_seed.zig");
const seed = @import("seed.zig");
const tcp = @import("../net/tcp.zig");
const transfer_deadline = @import("transfer_deadline.zig");
const magnet_module = @import("../torrent/magnet.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const resolve = @import("v2_resolve.zig");
const download = @import("v2_download.zig");
const discovery = @import("discovery.zig");
const peer_failure = @import("../net/peer_failure.zig");
const accounting = @import("../tracker/download_accounting.zig");
const lifecycle = @import("../tracker/download_lifecycle.zig");
const dht = @import("../dht/lookup.zig");
const progress_module = @import("progress.zig");
const stream = @import("stream.zig");
const monitor_module = @import("seed_monitor.zig");
const v2_selection = @import("../torrent/v2_selection.zig");
const selection = @import("../torrent/selection.zig");
const file_policy = @import("file_policy.zig");
const v2_policy = @import("v2_policy.zig");
const discovery_work = @import("v2_discovery_work.zig");
const auto_seed_v2 = @import("auto_seed_v2.zig");
const tracker_tiers = @import("../tracker/tiers.zig");
const exact_source = @import("../webseed/exact_source.zig");
const webseed_sources = @import("webseed_sources.zig");
const peer_wait = @import("peer_wait.zig");

pub const Workspace = struct {
    resolver: resolve.Workspace,
    transfer: download.Workspace,
    sources: discovery.Workspace,
    tracking: lifecycle.Workspace,
    dht: dht.Workspace,
    mirror_sources: discovery.Workspace,
    mirror_tracking: lifecycle.Workspace,
    trackers: @import("swarm.zig").TrackerExchange,
};

pub const Cache = struct {
    resolved: bool = false,
    tracker_mask: discovery.TrackerMask = 0,
    proof_verdict: ?peer_wait.ProofVerdict = null,

    pub fn record_proof_verdict(self: *Cache, err: anyerror) void {
        self.proof_verdict = peer_wait.proof_verdict(err) orelse return;
    }

    pub fn forget_proof_verdict(self: *Cache) void {
        self.proof_verdict = null;
    }

    pub fn expired_failure(self: *const Cache, err: anyerror) anyerror {
        if (err != error.Timeout) return err;
        if (self.proof_verdict) |verdict| return verdict;
        return err;
    }
};

pub const Swarm = struct {
    peers_max: u8 = download.peers_default,
    choking: @import("choker.zig").Config = .{},
    request_queue_time_ms: u32 = @import("../peer/request_window.zig")
        .request_queue_time_ms_default,
    max_out_request_queue: u32 = @import("../peer/request_window.zig")
        .queue_depth_default,
    send_redundant_have: bool = true,
    settings_live: ?@import("swarm_settings.zig").Subscription = null,
    pex: bool = true,
};

pub const Options = struct {
    swarm: Swarm = .{},
    peer_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    encryption: @import("../net/mse/policy.zig").Settings = .{},
    proxy: ?@import("../net/proxy/root.zig").Config = null,
    announce: @import("../tracker/announce_network.zig").Network = .{},
    webseeds: ?@import("swarm.zig").Webseeds = null,
    allow_local_web_seeds: bool = false,
    file_paths: ?*const @import("../storage/file_paths.zig").Mapping = null,

    incoming_seed: ?*incoming_seed.Manager = null,
    policy: ?*file_policy.Controller = null,
    global_progress: ?*progress_module.Progress = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    info_hash: [32]u8,
    info_hash_v1: ?[20]u8 = null,
    catalogue: *metainfo.Torrent,
    address: *Io.net.IpAddress,
    cache: *Cache,
    catalog: tracker_tiers.Catalog = .{},
    discovery_info_hash: ?[20]u8 = null,
    output_path: []const u8,
    timeout_ms: u32 = 30000,
    source_timeout_ms: u32 = 3000,
    peer_timeout_ms: u32 = 3000,
    resume_existing: bool = false,
    verified_pieces: ?[]const u8 = null,
    tls_root_der: []const u8 = &.{},
    dht_bootstrap: ?Io.net.IpAddress = null,
    tracker_policy: seed.TrackerPolicy = .{},
    progress: *progress_module.Progress,
    live: *stream.Live,
    network: *monitor_module.Monitor,
    seed_after_download: ?auto_seed_v2.Options = null,
    scaled_buffers: ?resolve.Scaled = null,
    alert_sink: ?*const @import("alerts.zig").Sink = null,
    peer_stats: ?*@import("peer_stats.zig").Table = null,
    storage: @import("../storage/files.zig").Tuning = .{},
    holepunch: ?@import("swarm.zig").Holepunch = null,
    utp_relay: ?*@import("../net/utp/multiplexer.zig").Multiplexer = null,
    tracker_tuning: @import("download.zig").TrackerTuning = .{},
    peer_fingerprint: @import("../peer/peer_id.zig").Fingerprint = .{},
    metadata_memory: ?@import("../peer/metadata.zig").Memory = null,
    tracker_override: bool = false,
    class_limiter: ?*@import("class_rates.zig").Limiter = null,
    share_mode: ?@import("swarm.zig").ShareMode = null,
    upload_mode: ?*const std.atomic.Value(bool) = null,
    apply_ip_filter_to_trackers: bool = true,
    tracker_entropy: ?[32]u8 = null,
    sequential: bool = false,
    piece_deadlines: []const @import("../torrent/block_picker.zig").Deadline = &.{},
    inbound: ?@import("incoming_tcp.zig").Inbound = null,
    allow_multiple_connections_per_ip: bool = true,
    peer_memory: ?@import("download_peers.zig").Arena = null,
    jobs: ?*@import("../io/job_pool.zig").Pool = null,
    bans: ?*@import("resume_controls.zig").Bans = null,
    dialing: ?@import("dial_control.zig").Dialing = null,
    ssl_route: ?@import("ssl_torrents.zig").PeerRoute = null,
    ssl_service: ?*@import("ssl_torrents.zig").Service = null,
};

fn ssl_upgrade(io: Io, options: Options) !Options {
    if (options.ssl_service == null) return options;
    const ssl_torrents = @import("ssl_torrents.zig");
    const identity = try ssl_torrents.v2_identity(options.catalogue.*);
    return ssl_torrents.secure_options(io, options, identity);
}

pub fn download_catalog(
    io: Io,
    magnet: magnet_module.Magnet,
    configured: tracker_tiers.Catalog,
    entropy: ?[32]u8,
) !tracker_tiers.Catalog {
    var catalog = if (configured.len != 0)
        configured
    else
        try tracker_tiers.Catalog.from_magnet_tiered(magnet);
    catalog.shuffle(entropy orelse random_entropy(io));
    return catalog;
}

pub fn random_entropy(io: Io) [32]u8 {
    var entropy: [32]u8 = undefined;
    io.random(&entropy);
    return entropy;
}

pub fn mirror_info_hash(torrent: metainfo.Torrent, primary: [20]u8) ?[20]u8 {
    const hybrid = torrent.hybrid orelse return null;
    const truncated = torrent.info_hash[0..20].*;
    if (std.mem.eql(u8, &primary, &truncated)) return hybrid.info_hash;
    if (std.mem.eql(u8, &primary, &hybrid.info_hash)) return truncated;
    return null;
}

pub fn get(io: Io, magnet: magnet_module.Magnet, options: Options, scratch: *Workspace) !void {
    try validate_magnet(magnet, options);
    const catalog = try download_catalog(io, magnet, options.catalog, options.tracker_entropy);
    if (options.seed_after_download) |auto| {
        if (auto.done_after_flush.load(.acquire)) return auto_seed_v2.resume_seeding(
            io,
            options.discovery_info_hash orelse options.info_hash[0..20].*,
            catalog,
            try auto_seed_v2.inherit_peer_filter(auto, options.peer_filter),
        );
    }
    if (options.incoming_seed) |manager| _ = try manager.ensure_bound(io);
    var source = try create_source(io, magnet, options, scratch, catalog);
    defer source.deinit(io);
    try source.set_network(options.announce);
    source.peer_inbox = &options.live.peers;
    source.wait_for_peers = options.live.keep_discovering;
    var context = try create_context(io, options);
    context.left_bytes = try cached_left(io, options, source.selection);
    try source.start_peer_refresh(
        io,
        context,
        if (options.policy) |policy| &policy.deadline_ms else null,
    );
    in_place.assign_defaults(@TypeOf(scratch.tracking), &scratch.tracking);
    var tracking = create_tracking(io, context, options, &scratch.tracking);
    source.tracking = &tracking;
    defer if (source.tracking != null) tracking.stop();
    const replay_required = options.cache.resolved;
    if (!replay_required) {
        if (!try adopt_exact_source(io, magnet, options, scratch))
            try resolve_sources(io, &source, context, options, scratch);
        options.cache.tracker_mask = source.queried_trackers;
    }
    tracking.accounting = .{ .known = options.catalogue.length_bytes };
    tracking.private = options.catalogue.private_torrent;
    if (options.global_progress) |progress| {
        progress.metadata(options.catalogue.length_bytes, options.catalogue.piece_count);
        progress.verifying();
    }
    const plan = try v2_policy.selection_plan(
        io,
        options.catalogue.*,
        source.selection,
        options.policy,
    );
    options.progress.metadata(plan.length_bytes, plan.piece_count);
    options.live.publish_metadata_v2_selected(options.catalogue.*, plan.files);
    var mirrored: discovery_work.Swarm = .{};
    defer mirrored.stop(io);
    try mirror_swarm(&mirrored, &source, context, options.catalogue.*, scratch);
    var work: discovery_work.Work = .{
        .source = &source,
        .context = context,
        .tracker_mask = options.cache.tracker_mask,
        .replay_required = replay_required,
        .announce_initial = options.incoming_seed != null,
        .policy = options.policy,
        .mirrored = if (mirrored.active) &mirrored else null,
    };
    defer work.stop(io);
    if (replay_required and options.incoming_seed != null)
        try work.start(io, context.deadline_ms);
    try fetch_data(io, context, options, scratch, plan, &work);
    errdefer if (handoff_stash(options)) |stash| stash.close_stored(io);
    if (options.seed_after_download) |auto| {
        work.stop(io);
        var completion: accounting.Completion = .{};
        mirrored.leave_to_seed(io, .{
            .catalog = &catalog,
            .port = auto.config.address.getPort(),
        }, &completion);
        const seeding = try auto_seed_v2.inherit_peer_filter(auto, options.peer_filter);
        try seed_completed(io, options, &source, context, catalog, seeding, &completion);
    }
}

fn mirror_swarm(
    mirrored: *discovery_work.Swarm,
    source: *const discovery.Source,
    context: discovery.Context,
    torrent: metainfo.Torrent,
    scratch: *Workspace,
) !void {
    const hash = mirror_info_hash(torrent, context.info_hash) orelse return;
    var mirrored_context = context;
    mirrored_context.info_hash = hash;
    try mirrored.mirror(source, mirrored_context, .{
        .sources = &scratch.mirror_sources,
        .tracking = &scratch.mirror_tracking,
    });
}

fn create_source(
    io: Io,
    magnet: magnet_module.Magnet,
    options: Options,
    scratch: *Workspace,
    catalog: tracker_tiers.Catalog,
) !discovery.Source {
    const dht_source: ?discovery.Dht = if (options.dht_bootstrap) |bootstrap| .{
        .bootstrap = bootstrap,
        .workspace = &scratch.dht,
        .monitor = &options.network.dht,
        .node_id = if (options.incoming_seed) |manager| manager.dht_identity() else null,
        .manages_phase = options.incoming_seed == null,
    } else null;
    const cached = options.cache.resolved or options.live.keep_discovering or
        options.tracker_override;
    var source = if (cached)
        try discovery.Source.init_cached(magnet, &scratch.sources, .{
            .catalog = catalog,
            .private_torrent = options.cache.resolved and options.catalogue.private_torrent,
            .dht = dht_source,
            .tls_root_der = options.tls_root_der,
            .replace_magnet_trackers = options.tracker_override,
        })
    else
        try discovery.Source.init_v2_sources(magnet, &scratch.sources, .{
            .dht = dht_source,
            .tls_root_der = options.tls_root_der,
            .allow_empty = exact_source.present(magnet) and !options.tracker_override,
        });
    if (!cached) source.shuffle_tiers(options.tracker_entropy orelse random_entropy(io));
    scratch.trackers.reset();
    scratch.trackers.allow_local_hosts(!options.announce.limits.ssrf_mitigation);
    source.tracker_exchange = &scratch.trackers;
    return source;
}

fn validate_magnet(magnet: magnet_module.Magnet, options: Options) !void {
    try validate(options);
    if (magnet.info_hash_v2) |expected| {
        if (!std.mem.eql(u8, &expected, &options.info_hash)) return error.InvalidInfoHash;
    } else if (!options.cache.resolved) return error.UnsupportedFormat;
    if (!std.meta.eql(magnet.info_hash_v1, options.info_hash_v1)) return error.InvalidInfoHash;
    if (options.cache.resolved) try resolve.authenticate(options.catalogue.*, .{
        .info_hash = options.info_hash,
        .info_hash_v1 = options.info_hash_v1,
    });
    if (options.cache.resolved and options.catalogue.private_torrent and
        options.dht_bootstrap != null) return error.PrivateTorrentDhtForbidden;
}

fn fetch_data(
    io: Io,
    context: discovery.Context,
    requested: Options,
    scratch: *Workspace,
    plan: v2_selection.Plan,
    work: *discovery_work.Work,
) !void {
    const options = try ssl_upgrade(io, requested);
    const result = download.fetch(io, options.catalogue.*, .{
        .ssl_route = options.ssl_route,
        .peer_filter = options.peer_filter,
        .encryption = options.encryption,
        .proxy = options.proxy,
        .webseeds = options.webseeds,
        .pex_nodes = &scratch.resolver.metadata.nodes,
        .policy = options.policy,
        .incoming_seed = options.incoming_seed,
        .discovery_info_hash = context.info_hash,
        .global_progress = options.global_progress,
        .work = work,
        .policy_timeout_ms = options.timeout_ms,
        .transport = options.transport,
        .transport_fallback = options.transport_fallback,
        .address = options.address.*,
        .output_path = options.output_path,
        .file_paths = options.file_paths,
        .timeout_ms = try remaining_ms(io, context.deadline_ms),
        .resume_existing = options.resume_existing,
        .verified_pieces = options.verified_pieces,
        .selected_files = plan.files,
        .peer_timeout_ms = options.peer_timeout_ms,
        .peer_id = context.peer_id,
        .progress = options.progress,
        .live = options.live,
        .network = options.network,
        .alert_sink = options.alert_sink,
        .peer_stats = options.peer_stats,
        .storage = options.storage,
        .holepunch = options.holepunch,
        .utp_relay = options.utp_relay,
        .class_limiter = options.class_limiter,
        .share_mode = options.share_mode,
        .upload_mode = options.upload_mode,
        .sequential = options.sequential,
        .piece_deadlines = options.piece_deadlines,
        .inbound = options.inbound,
        .allow_multiple_connections_per_ip = options.allow_multiple_connections_per_ip,
        .peers_max = options.swarm.peers_max,
        .choking = options.swarm.choking,
        .request_queue_time_ms = options.swarm.request_queue_time_ms,
        .max_out_request_queue = options.swarm.max_out_request_queue,
        .send_redundant_have = options.swarm.send_redundant_have,
        .settings_live = options.swarm.settings_live,
        .pex = options.swarm.pex,
        .peer_memory = options.peer_memory,
        .jobs = options.jobs,
        .bans = options.bans,
        .dialing = options.dialing,
        .tracker_exchange = if (options.catalogue.private_torrent) null else &scratch.trackers,
        .handoff = handoff_stash(options),
        .priority_address = try @import("download.zig").priority_address(io, .{
            .external = options.tracker_policy.external_address,
            .listen = context.listening_address,
        }),
    }, &scratch.transfer);
    return work.finish_cached(io, result);
}

fn handoff_stash(options: Options) ?*@import("seed_handoff.zig").Stash {
    if (options.incoming_seed != null) return null;
    const auto = options.seed_after_download orelse return null;
    return &auto.workspace.handoff;
}

fn seed_completed(
    io: Io,
    options: Options,
    source: *discovery.Source,
    context: discovery.Context,
    catalog: tracker_tiers.Catalog,
    auto: auto_seed_v2.Options,
    completion: *accounting.Completion,
) !void {
    if (source.tracking) |tracking| {
        tracking.leave_to_seed(.{
            .catalog = &catalog,
            .port = auto.config.address.getPort(),
        }, completion);
        source.tracking = null;
    }
    source.deinit(io);
    var seeding = auto;
    seeding.handoff = handoff_stash(options);
    seeding.ssl_route = (try ssl_upgrade(io, options)).ssl_route;
    if (seeding.ssl_route != null) seeding.transport = .tcp;
    try auto_seed_v2.serve(io, .{
        .torrent = options.catalogue.*,
        .identity = .{
            .info_hash = context.info_hash,
            .peer_id = context.peer_id,
            .key = context.key,
        },
        .catalog = catalog,
        .completion = completion,
    }, seeding);
}

fn cached_left(io: Io, options: Options, files: selection.Files) !u64 {
    if (!options.cache.resolved) return 1;
    const plan = try v2_policy.selection_plan(io, options.catalogue.*, files, options.policy);
    options.progress.metadata(plan.length_bytes, plan.piece_count);
    options.progress.verifying();
    options.progress.set_verified_bytes(0);
    return options.catalogue.length_bytes;
}

fn create_context(io: Io, options: Options) !discovery.Context {
    var identity: [24]u8 = undefined;
    io.random(&identity);
    identity[0..20].* = seed.session_peer_id(io, options.peer_fingerprint);
    return .{
        .info_hash = options.discovery_info_hash orelse options.info_hash[0..20].*,
        .listening_port = if (options.incoming_seed) |incoming| try incoming.port() else null,
        .listening_address = if (options.incoming_seed) |incoming| incoming.bound_address else null,
        .peer_id = identity[0..20].*,
        .key = std.mem.readInt(u32, identity[20..24], .big),
        .deadline_ms = try transfer_deadline.finish_ms(.{
            .now_ms = now_ms(io),
            .timeout_ms = options.timeout_ms,
        }),
        .operation_timeout_ms = options.source_timeout_ms,
        .left_bytes = 1,
    };
}

fn create_tracking(
    io: Io,
    context: discovery.Context,
    options: Options,
    workspace: *lifecycle.Workspace,
) lifecycle.Service {
    return .{
        .io = io,
        .workspace = workspace,
        .peer_inbox = &options.live.peers,
        .tls_root_der = options.tls_root_der,
        .progress = options.global_progress orelse options.progress,
        .accounting = if (options.cache.resolved)
            .{ .known = options.catalogue.length_bytes }
        else
            .unknown,
        .monitor = &options.network.tracker,
        .received_bytes = &options.network.received_bytes,
        .uploaded_bytes = &options.network.uploaded_bytes,
        .info_hash = context.info_hash,
        .peer_id = context.peer_id,
        .key = context.key,
        .deadline_ms = context.deadline_ms,
        .policy_deadline_ms = if (options.policy) |policy| &policy.deadline_ms else null,
        .timeout_ms = options.tracker_tuning.completion_ms(options.source_timeout_ms),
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
        .ip_filter = if (options.apply_ip_filter_to_trackers) options.peer_filter else null,
        .private = options.cache.resolved and options.catalogue.private_torrent,
    };
}

fn validate(options: Options) !void {
    if (options.incoming_seed) |manager| try manager.require_peer_filter(options.peer_filter);
    if (options.seed_after_download) |auto|
        _ = try auto_seed_v2.inherit_peer_filter(auto, options.peer_filter);
    if (options.timeout_ms == 0 or
        options.source_timeout_ms == 0 or options.source_timeout_ms > 60000 or
        options.peer_timeout_ms == 0 or options.peer_timeout_ms > 60000)
        return error.InvalidTimeout;
}

fn resolve_sources(
    io: Io,
    source: *discovery.Source,
    context: discovery.Context,
    options: Options,
    scratch: *Workspace,
) !void {
    var last_error: anyerror = error.NoPeers;
    while (true) {
        const batch = try source.next_available_batch(io, context) orelse break;
        resolve_batch(io, source, context, options, scratch, batch) catch |err| {
            if (resolve_scope(err) == .transfer) return err;
            last_error = err;
            continue;
        };
        return;
    }
    _ = try remaining_ms(io, context.deadline_ms);
    return source.exhausted_failure(io, last_error, context.deadline_ms);
}

fn resolve_batch(
    io: Io,
    source: *discovery.Source,
    context: discovery.Context,
    options: Options,
    scratch: *Workspace,
    batch: discovery.Batch,
) !void {
    var future = if (source.tracking) |tracking| try tracking.start() else null;
    defer if (future) |*task| task.cancel(io);
    var last_error: anyerror = error.NoPeers;
    for (source.peers()[batch.start..batch.end], 0..) |address, index| {
        _ = try remaining_ms(io, context.deadline_ms);
        const finish_ms = try transfer_deadline.candidate_finish_ms(.{
            .now_ms = now_ms(io),
            .finish_ms = context.deadline_ms,
            .timeout_ms = options.source_timeout_ms,
            .alternatives = batch.end - batch.start - index - 1,
        });
        const torrent = resolve.fetch(io, .{
            .peer_filter = options.peer_filter,
            .encryption = options.encryption,
            .proxy = options.proxy,
            .transport = options.transport,
            .transport_fallback = options.transport_fallback,
            .utp_workspace = if (options.transport == .utp or options.transport_fallback)
                &scratch.transfer.transports[0]
            else
                null,
            .address = address,
            .info_hash = options.info_hash,
            .info_hash_v1 = options.info_hash_v1,
            .timeout_ms = try remaining_ms(io, finish_ms),
            .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
            },
            .peer_id = context.peer_id,
            .forbid_private = options.dht_bootstrap != null,
            .selected_files = source.selection,
            .require_all_files = false,
            .progress = options.progress,
            .memory = options.metadata_memory,
            .scaled = options.scaled_buffers,
        }, &scratch.resolver) catch |err| {
            if (resolve_scope(err) == .transfer) return err;
            last_error = err;
            options.cache.record_proof_verdict(err);
            try options.network.peer_failed(io);
            continue;
        };
        options.catalogue.* = torrent;
        options.address.* = address;
        options.cache.resolved = true;
        options.cache.forget_proof_verdict();
        return;
    }
    _ = try remaining_ms(io, context.deadline_ms);
    return last_error;
}

fn adopt_exact_source(
    io: Io,
    magnet: magnet_module.Magnet,
    options: Options,
    scratch: *Workspace,
) !bool {
    if (options.tracker_override or !exact_source.present(magnet)) return false;
    const memory = options.metadata_memory;
    const scaled = options.scaled_buffers;
    const resolver = &scratch.resolver;
    const exact = resolver.exact_workspace();
    in_place.assign_defaults(exact_source.Workspace, exact);
    const torrent = exact_source.first(io, magnet, .{
        .proxy = options.proxy,
        .tls_root_der = options.tls_root_der,
        .timeout_ms = options.timeout_ms,
        .local_network_allowed = options.allow_local_web_seeds or
            webseed_sources.local_network_allowed(options.webseeds),
    }, exact_source.ExpectedV2{
        .info_hash = options.info_hash,
        .info_hash_v1 = options.info_hash_v1,
        .buffers = .{
            .nodes = if (memory) |value| value.nodes else &resolver.metadata.nodes,
            .files = if (scaled) |value| value.files else &resolver.files,
            .path_components = if (scaled) |value| value.path_components else &resolver.paths,
            .root_order = if (scaled) |value| value.root_order else &.{},
        },
    }, .{
        .workspace = exact,
        .output = if (scaled) |value| value.source else &resolver.source,
    }) orelse return false;
    if (torrent.private_torrent and options.dht_bootstrap != null)
        return error.PrivateTorrentDhtForbidden;
    options.catalogue.* = torrent;
    options.cache.resolved = true;
    options.cache.forget_proof_verdict();
    return true;
}

const ResolveFatal = peer_failure.ErrorSetOf(monitor_module.Monitor.peer_failed) || error{
    AccessDenied,
    MetainfoTooLarge,
    PrivateTorrentDhtForbidden,
    AutoSeedingSelectedFilesUnsupported,
    InvalidFileIndex,
    TooManyFiles,
};

fn resolve_scope(err: anyerror) peer_failure.Scope {
    return peer_failure.scope(ResolveFatal, err);
}

test "v2 magnet: one hostile metadata peer cannot end the resolution" {
    try peer_failure.expect_scopes(ResolveFatal, &peer_failure.remote_samples);
    try peer_failure.expect_scopes(ResolveFatal, &.{
        error.InvalidRequestQueue,
        error.InvalidListenPort,
        error.InvalidFieldType,
        error.MetadataNotNegotiated,
        error.TooManyPexPeers,
        error.ConnectionResetByPeer,
        error.Timeout,
        error.PeerTimeout,
        error.HashMismatch,
    });
}

test "v2 magnet: a stalling metadata peer leaves the transfer awaiting peers" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const info_hash: [32]u8 = @splat(0x5a);
    var uri_bytes: [256]u8 = undefined;
    const uri_format = "magnet:?xt=urn:btmh:1220{s}&x.pe=127.0.0.1:{d}";
    const uri = try std.fmt.bufPrint(&uri_bytes, uri_format, .{
        std.fmt.bytesToHex(&info_hash, .lower),
        server.socket.address.getPort(),
    });
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(uri, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var live: stream.Live = undefined;
    in_place.assign_defaults(stream.Live, &live);
    var catalogue: metainfo.Torrent = undefined;
    var address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var cache: Cache = .{};
    var progress: progress_module.Progress = .{};
    var monitor: monitor_module.Monitor = .{};
    const result = get(io, magnet, .{
        .info_hash = info_hash,
        .catalogue = &catalogue,
        .address = &address,
        .cache = &cache,
        .output_path = "unused-stalling-metadata-peer",
        .timeout_ms = 30000,
        .source_timeout_ms = 100,
        .progress = &progress,
        .live = &live,
        .network = &monitor,
    }, workspace);
    try std.testing.expectError(error.PeerTimeout, result);
    try std.testing.expect(peer_wait.awaiting(error.PeerTimeout));
    try std.testing.expect(!cache.resolved);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().peer_errors);
    try std.testing.expectEqual(error.PeerTimeout, cache.expired_failure(error.PeerTimeout));
}

test "v2 magnet: the last proof verdict is reported when the transfer deadline expires" {
    var cache: Cache = .{};
    cache.record_proof_verdict(error.ConnectionRefused);
    cache.record_proof_verdict(error.HashMismatch);
    try std.testing.expect(cache.proof_verdict == null);
    try std.testing.expectEqual(error.Timeout, cache.expired_failure(error.Timeout));
    cache.record_proof_verdict(error.MerkleRootMismatch);
    try std.testing.expect(peer_wait.awaiting(error.MerkleRootMismatch));
    try std.testing.expectEqual(error.MerkleRootMismatch, cache.expired_failure(error.Timeout));
    cache.record_proof_verdict(error.HashRequestRejected);
    try std.testing.expectEqual(error.HashRequestRejected, cache.expired_failure(error.Timeout));
    try std.testing.expectEqual(error.NoPeers, cache.expired_failure(error.NoPeers));
    cache.forget_proof_verdict();
    try std.testing.expectEqual(error.Timeout, cache.expired_failure(error.Timeout));
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn remaining_ms(io: Io, finish_ms: i64) !u32 {
    try io.checkCancel();
    return transfer_deadline.remaining_ms(.{ .now_ms = now_ms(io), .finish_ms = finish_ms });
}

test "v2 magnet: timeout admission is bounded independently for every phase" {
    var options: Options = undefined;
    options.incoming_seed = null;
    options.seed_after_download = null;
    options.peer_filter = null;
    options.timeout_ms = 30000;
    options.source_timeout_ms = 3000;
    options.peer_timeout_ms = 3000;
    try validate(options);
    options.timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, validate(options));
    options.timeout_ms = 60001;
    try validate(options);
    options.timeout_ms = std.math.maxInt(u32);
    try validate(options);
    options.timeout_ms = 30000;
    options.source_timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, validate(options));
    options.source_timeout_ms = 60001;
    try std.testing.expectError(error.InvalidTimeout, validate(options));
    options.source_timeout_ms = 3000;
    options.peer_timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, validate(options));
    options.peer_timeout_ms = 60001;
    try std.testing.expectError(error.InvalidTimeout, validate(options));
}

test "v2 magnet: cached hybrid hashes are authenticated before tracker replay or DHT" {
    const source = "d4:infod9:file treed1:ad0:d6:lengthi0eeee" ++
        "5:filesld6:lengthi0e4:pathl1:aeee12:meta versioni2e4:name1:t" ++
        "12:piece lengthi16384e6:pieces0:e12:piece layersdee";
    var nodes: [64]@import("../bencode.zig").Node = undefined;
    var files: [2]metainfo.File = undefined;
    var paths: [2]@import("../bencode.zig").Span = undefined;
    var catalogue = try metainfo.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const hybrid = catalogue.hybrid orelse return error.TestUnexpectedResult;
    var wrong_hash = hybrid.info_hash;
    wrong_hash[0] ^= 1;
    var bytes: [512]u8 = undefined;
    const uri_format = "magnet:?xt=urn:btmh:1220{s}&xt=urn:btih:{s}&tr=udp://127.0.0.1:9";
    const uri = try std.fmt.bufPrint(&bytes, uri_format, .{
        std.fmt.bytesToHex(&catalogue.info_hash, .lower),
        std.fmt.bytesToHex(&wrong_hash, .lower),
    });
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const magnet = try magnet_module.parse(uri, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var cache: Cache = .{ .resolved = true, .tracker_mask = 1 };
    var address: Io.net.IpAddress = .{ .ip4 = .loopback(9) };
    var progress: progress_module.Progress = .{};
    var live: stream.Live = .{};
    var monitor: monitor_module.Monitor = .{};
    try std.testing.expectError(error.HashMismatch, get(testing_io, magnet, .{
        .info_hash = catalogue.info_hash,
        .info_hash_v1 = wrong_hash,
        .catalogue = &catalogue,
        .address = &address,
        .cache = &cache,
        .output_path = "unused-cached-hybrid",
        .dht_bootstrap = .{ .ip4 = .loopback(9) },
        .progress = &progress,
        .live = &live,
        .network = &monitor,
    }, undefined));
    try std.testing.expect(!live.metadata_ready.load(.acquire));
    try std.testing.expectEqual(@as(u64, 0), progress.total_bytes.load(.acquire));
    try std.testing.expectEqual(@as(u16, 1), cache.tracker_mask);
}

test "v2 magnet: download trackers shuffle within tiers reproducibly from seeded entropy" {
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&tr=udp://a:1",
        .{ .parameters = &parameters, .decoded = &decoded },
    );
    var configured: tracker_tiers.Catalog = .{};
    const urls = [_][]const u8{ "udp://a:1", "udp://b:1", "udp://c:1", "udp://d:1", "udp://e:1" };
    for (urls, 0..) |url, index| try configured.append(url, if (index < 3) 0 else 1);
    const io = testing_io;
    const first = try download_catalog(io, magnet, configured, @splat(5));
    const second = try download_catalog(io, magnet, configured, @splat(5));
    for (first.entries[0..first.len], second.entries[0..second.len]) |left, right| {
        try std.testing.expectEqualStrings(left.url, right.url);
        try std.testing.expectEqual(left.tier, right.tier);
    }
    var reordered = false;
    for (0..32) |iteration| {
        var entropy: [32]u8 = @splat(0);
        entropy[0] = @intCast(iteration);
        const shuffled = try download_catalog(io, magnet, configured, entropy);
        try std.testing.expectEqual(configured.len, shuffled.len);
        for (shuffled.entries[0..3]) |entry| try std.testing.expectEqual(@as(u8, 0), entry.tier);
        for (shuffled.entries[3..5]) |entry| try std.testing.expectEqual(@as(u8, 1), entry.tier);
        for (shuffled.entries[0..shuffled.len], configured.entries[0..configured.len]) |a, b| {
            if (!std.mem.eql(u8, a.url, b.url)) reordered = true;
        }
    }
    try std.testing.expect(reordered);
    const from_magnet = try download_catalog(io, magnet, .{}, null);
    try std.testing.expectEqual(@as(usize, 1), from_magnet.len);
    try std.testing.expectEqualStrings("udp://a:1", from_magnet.entries[0].url);
}

test "v2 magnet: hybrid metadata mirrors announces onto the other info hash only" {
    const source = "d4:infod9:file treed1:ad0:d6:lengthi0eeee" ++
        "5:filesld6:lengthi0e4:pathl1:aeee12:meta versioni2e4:name1:t" ++
        "12:piece lengthi16384e6:pieces0:e12:piece layersdee";
    var nodes: [64]@import("../bencode.zig").Node = undefined;
    var files: [2]metainfo.File = undefined;
    var paths: [2]@import("../bencode.zig").Span = undefined;
    var catalogue = try metainfo.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const v1 = catalogue.hybrid.?.info_hash;
    const truncated = catalogue.info_hash[0..20].*;
    try std.testing.expectEqualSlices(u8, &v1, &mirror_info_hash(catalogue, truncated).?);
    try std.testing.expectEqualSlices(u8, &truncated, &mirror_info_hash(catalogue, v1).?);
    try std.testing.expect(mirror_info_hash(catalogue, @splat(7)) == null);
    catalogue.hybrid = null;
    try std.testing.expect(mirror_info_hash(catalogue, truncated) == null);
}
