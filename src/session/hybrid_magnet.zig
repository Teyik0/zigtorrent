const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const accounting = @import("../tracker/download_accounting.zig");
const incoming_seed = @import("incoming_seed.zig");
const file_policy = @import("file_policy.zig");
const v2_policy = @import("v2_policy.zig");
const discovery_work = @import("v2_discovery_work.zig");
const tcp = @import("../net/tcp.zig");
const transfer_deadline = @import("transfer_deadline.zig");
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const bundle = @import("../torrent/v2_bundle.zig");
const hash_wire = @import("../peer/hash.zig");
const resolve = @import("v2_resolve.zig");
const download = @import("v2_download.zig");
const discovery = @import("discovery.zig");
const peer_failure = @import("../net/peer_failure.zig");
const progress_module = @import("progress.zig");
const stream = @import("stream.zig");
const network_module = @import("seed_monitor.zig");
const v2_selection = @import("../torrent/v2_selection.zig");
const auto_seed_v2 = @import("auto_seed_v2.zig");
const tracker_tiers = @import("../tracker/tiers.zig");

pub const Workspace = struct {
    source: [metainfo.source_bytes_max]u8,
    hashes: [metainfo.source_bytes_max]u8,
    files: [metainfo.files_max]metainfo.File,
    paths: [catalogue_paths_max]bencode.Span,
    layers: [metainfo.files_max]bundle.Layer,
    incoming: [hash_wire.frame_bytes_max]u8,
    outgoing: [hash_wire.header_bytes]u8,
    transfer: download.Workspace,
    mirror_sources: discovery.Workspace,
    mirror_tracking: @import("../tracker/download_lifecycle.zig").Workspace,
};

pub const catalogue_paths_max = 4096;

pub const CatalogueMemory = struct {
    source: []u8,
    files: []metainfo.File,
    path_components: []bencode.Span,
};

pub const Cache = struct {
    catalogue: ?metainfo.Torrent = null,
    address: ?Io.net.IpAddress = null,
    tracker_mask: discovery.TrackerMask = 0,
};

pub const Options = struct {
    peer_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    encryption: @import("../net/mse/policy.zig").Settings = .{},
    proxy: ?@import("../net/proxy/root.zig").Config = null,
    webseeds: ?@import("swarm.zig").Webseeds = null,
    file_paths: ?*const @import("../storage/file_paths.zig").Mapping = null,

    incoming_seed: ?*incoming_seed.Manager = null,
    policy: ?*file_policy.Controller = null,
    global_progress: ?*progress_module.Progress = null,
    policy_timeout_ms: u32 = 30000,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    output_path: []const u8,
    nodes: []bencode.Node,
    metadata_address: ?Io.net.IpAddress = null,
    cache: ?*Cache = null,
    source_timeout_ms: u32 = 3000,
    peer_timeout_ms: u32 = 3000,
    resume_existing: bool = false,
    forbid_private: bool = false,
    progress: ?*progress_module.Progress = null,
    live: ?*stream.Live = null,
    network: ?*network_module.Monitor = null,
    seed_after_download: ?auto_seed_v2.Options = null,
    seed_catalog: tracker_tiers.Catalog = .{},
    alert_sink: ?*const @import("alerts.zig").Sink = null,
    peer_stats: ?*@import("peer_stats.zig").Table = null,
    storage: @import("../storage/files.zig").Tuning = .{},
    holepunch: ?@import("swarm.zig").Holepunch = null,
    utp_relay: ?*@import("../net/utp/multiplexer.zig").Multiplexer = null,
    class_limiter: ?*@import("class_rates.zig").Limiter = null,
    share_mode: ?@import("swarm.zig").ShareMode = null,
    upload_mode: ?*const std.atomic.Value(bool) = null,
    priority_address: ?Io.net.IpAddress = null,
    sequential: bool = false,
    piece_deadlines: []const @import("../torrent/block_picker.zig").Deadline = &.{},
    inbound: ?@import("incoming_tcp.zig").Inbound = null,
    allow_multiple_connections_per_ip: bool = true,
    ssl_route: ?@import("ssl_torrents.zig").PeerRoute = null,
    ssl_service: ?*@import("ssl_torrents.zig").Service = null,
    peers_max: u8 = download.peers_default,
    pex: bool = true,
    peer_memory: ?@import("download_peers.zig").Arena = null,
    bans: ?*@import("resume_controls.zig").Bans = null,
    dialing: ?@import("dial_control.zig").Dialing = null,
    catalogue_memory: ?CatalogueMemory = null,
};

fn ssl_upgrade(io: Io, torrent: metainfo.Torrent, options: Options) !Options {
    if (options.ssl_service == null) return options;
    const ssl_torrents = @import("ssl_torrents.zig");
    return ssl_torrents.secure_options(io, options, try ssl_torrents.v2_identity(torrent));
}

pub fn get(
    io: Io,
    raw_info: []const u8,
    source: *discovery.Source,
    context: discovery.Context,
    options: Options,
    scratch: *Workspace,
) !void {
    try validate(options);
    _ = try remaining_ms(io, context.deadline_ms);
    var local_cache: Cache = .{};
    const cache = options.cache orelse &local_cache;
    const replay_required = cache.catalogue != null;
    if (source.tracking) |tracking| tracking.accounting = .unknown;
    if (options.global_progress) |progress| {
        if (source.tracking) |tracking| tracking.progress = progress;
    }
    if (cache.catalogue != null) {
        try replay_cached(io, source, context, options, cache.*);
    } else {
        try hydrate_sources(io, raw_info, source, context, options, scratch, cache);
    }
    const torrent = cache.catalogue orelse return error.MetadataNotReady;
    if (source.tracking) |tracking| {
        tracking.accounting = .{ .known = torrent.length_bytes };
        tracking.private = torrent.private_torrent;
    }
    if (options.global_progress) |progress| {
        progress.metadata(torrent.length_bytes, torrent.piece_count);
        progress.verifying();
    }
    const address = cache.address orelse if (options.webseeds != null)
        Io.net.IpAddress{ .ip4 = .loopback(0) }
    else
        return error.InvalidDiscoveryState;
    const plan = try v2_policy.selection_plan(io, torrent, source.selection, options.policy);
    if (options.live) |live| live.publish_metadata_v2_selected(torrent, plan.files);
    if (options.progress) |progress| progress.metadata(plan.length_bytes, plan.piece_count);
    var mirrored: discovery_work.Swarm = .{};
    defer mirrored.stop(io);
    if (source.tracking != null) {
        if (@import("v2_magnet.zig").mirror_info_hash(torrent, context.info_hash)) |hash| {
            var mirrored_context = context;
            mirrored_context.info_hash = hash;
            try mirrored.mirror(source, mirrored_context, .{
                .sources = &scratch.mirror_sources,
                .tracking = &scratch.mirror_tracking,
            });
        }
    }
    var work: discovery_work.Work = .{
        .source = source,
        .context = context,
        .tracker_mask = cache.tracker_mask,
        .replay_required = replay_required,
        .announce_initial = options.incoming_seed != null,
        .policy = options.policy,
        .mirrored = if (mirrored.active) &mirrored else null,
    };
    defer work.stop(io);
    if (replay_required and options.incoming_seed != null)
        try work.start(io, context.deadline_ms);
    try fetch_data(io, torrent, context, options, scratch, .{
        .plan = plan,
        .address = address,
    }, &work);
    errdefer if (handoff_stash(options)) |stash| stash.close_stored(io);
    if (options.seed_after_download) |auto| {
        work.stop(io);
        var completion: accounting.Completion = .{};
        mirrored.leave_to_seed(io, .{
            .catalog = &options.seed_catalog,
            .port = auto.config.address.getPort(),
        }, &completion);
        var seeding = try auto_seed_v2.inherit_peer_filter(auto, options.peer_filter);
        seeding.handoff = handoff_stash(options);
        seeding.ssl_route = (try ssl_upgrade(io, torrent, options)).ssl_route;
        const catalog = options.seed_catalog;
        try seed_completed(io, source, context, torrent, catalog, seeding, &completion);
    }
}

fn fetch_data(
    io: Io,
    torrent: metainfo.Torrent,
    context: discovery.Context,
    requested: Options,
    scratch: *Workspace,
    transfer: struct { plan: v2_selection.Plan, address: Io.net.IpAddress },
    work: *discovery_work.Work,
) !void {
    const options = try ssl_upgrade(io, torrent, requested);
    const result = download.fetch(io, torrent, .{
        .ssl_route = options.ssl_route,
        .peer_filter = options.peer_filter,
        .encryption = options.encryption,
        .proxy = options.proxy,
        .webseeds = options.webseeds,
        .pex_nodes = if (options.nodes.len == 0) null else options.nodes,
        .policy = options.policy,
        .incoming_seed = options.incoming_seed,
        .discovery_info_hash = context.info_hash,
        .global_progress = options.global_progress,
        .policy_timeout_ms = options.policy_timeout_ms,
        .work = work,
        .transport = options.transport,
        .transport_fallback = options.transport_fallback,
        .address = transfer.address,
        .output_path = options.output_path,
        .file_paths = options.file_paths,
        .timeout_ms = try remaining_ms(io, context.deadline_ms),
        .peer_timeout_ms = options.peer_timeout_ms,
        .peer_id = context.peer_id,
        .resume_existing = options.resume_existing,
        .selected_files = transfer.plan.files,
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
        .tracker_exchange = if (torrent.private_torrent) null else work.source.tracker_exchange,
        .handoff = handoff_stash(options),
        .priority_address = options.priority_address,
        .peers_max = options.peers_max,
        .pex = options.pex,
        .peer_memory = options.peer_memory,
        .bans = options.bans,
        .dialing = options.dialing,
    }, &scratch.transfer);
    try work.finish_cached(io, result);
}

fn handoff_stash(options: Options) ?*@import("seed_handoff.zig").Stash {
    if (options.incoming_seed != null) return null;
    const auto = options.seed_after_download orelse return null;
    return &auto.workspace.handoff;
}

fn seed_completed(
    io: Io,
    source: *discovery.Source,
    context: discovery.Context,
    torrent: metainfo.Torrent,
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
    try auto_seed_v2.serve(io, .{
        .torrent = torrent,
        .identity = .{
            .info_hash = context.info_hash,
            .peer_id = context.peer_id,
            .key = context.key,
        },
        .catalog = catalog,
        .completion = completion,
    }, auto);
}

fn replay_cached(
    io: Io,
    source: *discovery.Source,
    context: discovery.Context,
    options: Options,
    cache: Cache,
) !void {
    const catalogue = cache.catalogue orelse return error.MetadataNotReady;
    try authenticate_cached(catalogue, context.info_hash);
    try check_private(catalogue, source, options);
    const plan = try v2_policy.selection_plan(io, catalogue, source.selection, options.policy);
    if (options.progress) |progress| {
        progress.metadata(plan.length_bytes, plan.piece_count);
        progress.verifying();
        progress.set_verified_bytes(0);
    }
    if (source.tracking) |tracking| {
        tracking.accounting = .{ .known = catalogue.length_bytes };
        tracking.private = catalogue.private_torrent;
    }
}

fn validate(options: Options) !void {
    if (options.incoming_seed) |manager| try manager.require_peer_filter(options.peer_filter);
    if (options.seed_after_download) |auto|
        _ = try auto_seed_v2.inherit_peer_filter(auto, options.peer_filter);
    if (options.source_timeout_ms == 0 or options.source_timeout_ms > 60000 or
        options.peer_timeout_ms == 0 or options.peer_timeout_ms > 60000)
        return error.InvalidTimeout;
}

fn hydrate_sources(
    io: Io,
    raw_info: []const u8,
    source: *discovery.Source,
    context: discovery.Context,
    options: Options,
    scratch: *Workspace,
    cache: *Cache,
) !void {
    if (raw_info.len == 0) return error.MetadataNotReady;
    if (raw_info.len > metainfo.source_bytes_max) return error.SourceTooLarge;
    var identity: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(raw_info, &identity, .{});
    if (!std.mem.eql(u8, &identity, &context.info_hash)) return error.HashMismatch;
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(raw_info, &hash, .{});
    const preferred = options.metadata_address orelse return error.InvalidDiscoveryState;
    var address = preferred;
    var cursor: usize = 0;
    while (true) {
        const torrent = hydrate_peer(io, raw_info, source, context, options, scratch, .{
            .address = address,
            .hash = hash,
        }) catch |err| {
            if (hydrate_scope(err) == .transfer) return err;
            if (options.network) |network| try network.peer_failed(io);
            address = try next_peer(io, source, context, .{
                .preferred = preferred,
                .cursor = &cursor,
            }) orelse return err;
            continue;
        };
        cache.* = .{
            .catalogue = torrent,
            .address = address,
            .tracker_mask = source.queried_trackers,
        };
        return;
    }
}

const Peer = struct { address: Io.net.IpAddress, hash: [32]u8 };

fn hydrate_peer(
    io: Io,
    raw_info: []const u8,
    source: *discovery.Source,
    context: discovery.Context,
    options: Options,
    scratch: *Workspace,
    peer: Peer,
) !metainfo.Torrent {
    var future = if (source.tracking) |tracking| try tracking.start() else null;
    defer if (future) |*task| task.cancel(io);
    const finish_ms = try transfer_deadline.operation_finish_ms(.{
        .now_ms = now_ms(io),
        .finish_ms = context.deadline_ms,
        .timeout_ms = options.source_timeout_ms,
    });
    return resolve.hydrate(io, raw_info, .{
        .peer_filter = options.peer_filter,
        .encryption = options.encryption,
        .proxy = options.proxy,
        .transport = options.transport,
        .transport_fallback = options.transport_fallback,
        .utp_workspace = if (options.transport == .utp or options.transport_fallback)
            &scratch.transfer.transports[0]
        else
            null,
        .address = peer.address,
        .info_hash = peer.hash,
        .info_hash_v1 = context.info_hash,
        .timeout_ms = try remaining_ms(io, finish_ms),
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(
            @as(i96, finish_ms) * std.time.ns_per_ms,
        ) },
        .peer_id = context.peer_id,
        .forbid_private = options.forbid_private or source.dht != null,
        .selected_files = source.selection,
        .require_all_files = false,
        .progress = options.progress,
    }, .{
        .nodes = options.nodes,
        .source = if (options.catalogue_memory) |memory| memory.source else &scratch.source,
        .hashes = &scratch.hashes,
        .files = if (options.catalogue_memory) |memory| memory.files else &scratch.files,
        .path_components = if (options.catalogue_memory) |memory|
            memory.path_components
        else
            &scratch.paths,
        .layers = &scratch.layers,
        .incoming = &scratch.incoming,
        .outgoing = &scratch.outgoing,
    });
}

const PeerSearch = struct { preferred: Io.net.IpAddress, cursor: *usize };

fn next_peer(
    io: Io,
    source: *discovery.Source,
    context: discovery.Context,
    search: PeerSearch,
) !?Io.net.IpAddress {
    while (true) {
        _ = try remaining_ms(io, context.deadline_ms);
        while (search.cursor.* < source.peers().len) {
            const address = source.peers()[search.cursor.*];
            search.cursor.* += 1;
            if (!address.eql(&search.preferred)) return address;
        }
        const batch = try source.next_available_batch(io, context) orelse return null;
        search.cursor.* = batch.start;
    }
}

fn authenticate_cached(torrent: metainfo.Torrent, expected: [20]u8) !void {
    if (torrent.source.len > metainfo.source_bytes_max) return error.SourceTooLarge;
    if (torrent.source.len > metainfo.source_bytes_max) return error.SourceTooLarge;
    if (torrent.info.start > torrent.info.end or torrent.info.end > torrent.source.len)
        return error.InvalidMetadata;
    const bytes = torrent.source[torrent.info.start..torrent.info.end];
    var sha1: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(bytes, &sha1, .{});
    if (!std.mem.eql(u8, &sha1, &expected)) return error.HashMismatch;
    var sha256: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &sha256, .{});
    try resolve.authenticate(torrent, .{ .info_hash = sha256, .info_hash_v1 = expected });
}

fn check_private(torrent: metainfo.Torrent, source: *discovery.Source, options: Options) !void {
    if (torrent.private_torrent and (options.forbid_private or source.dht != null))
        return error.PrivateTorrentDhtForbidden;
}

const HydrateFatal = discovery.Fatal || download.SessionFatal;

fn hydrate_scope(err: anyerror) peer_failure.Scope {
    return peer_failure.scope(HydrateFatal, err);
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn remaining_ms(io: Io, finish_ms: i64) !u32 {
    try io.checkCancel();
    return transfer_deadline.remaining_ms(.{ .now_ms = now_ms(io), .finish_ms = finish_ms });
}

const empty_hybrid_info = "d9:file treed1:ad0:d6:lengthi0eeee" ++
    "5:filesld6:lengthi0e4:pathl1:aeee12:meta versioni2e4:name1:t" ++
    "12:piece lengthi16384e6:pieces0:e";

fn test_context() discovery.Context {
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(empty_hybrid_info, &hash, .{});
    return .{
        .info_hash = hash,
        .peer_id = @splat(1),
        .key = 2,
        .deadline_ms = now_ms(testing_io) + 2000,
        .operation_timeout_ms = 500,
    };
}

test "hybrid magnet: explicit selection preserves bounded timeout admission" {
    var source: discovery.Source = .{ .workspace = undefined };
    source.selection.explicit = true;
    try std.testing.expectError(error.InvalidTimeout, get(
        testing_io,
        &.{},
        &source,
        test_context(),
        .{ .output_path = "unused", .nodes = &.{}, .source_timeout_ms = 0 },
        undefined,
    ));
    source.selection.explicit = false;
    try std.testing.expectError(error.InvalidTimeout, get(
        testing_io,
        &.{},
        &source,
        test_context(),
        .{ .output_path = "unused", .nodes = &.{}, .source_timeout_ms = 0 },
        undefined,
    ));
    const forbidden = hydrate_scope(error.PrivateTorrentDhtForbidden);
    try std.testing.expectEqual(peer_failure.Scope.transfer, forbidden);
    try std.testing.expectEqual(peer_failure.Scope.peer, hydrate_scope(error.BufferTooSmall));
    try std.testing.expectEqual(peer_failure.Scope.transfer, hydrate_scope(error.Canceled));
    try peer_failure.expect_scopes(HydrateFatal, &peer_failure.remote_samples);
    try peer_failure.expect_scopes(HydrateFatal, &.{
        error.HashRequestRejected,
        error.MismatchedHashResponse,
        error.InvalidHashRequest,
        error.InvalidHashCount,
        error.InvalidMerklePadding,
        error.MerkleRootMismatch,
        error.HashFrameLimit,
        error.UnexpectedPeerMessage,
    });
}

test "hybrid magnet: cached BTIH authenticates before tracker replay or publication" {
    var nodes: [2048]bencode.Node = undefined;
    var files: [2]metainfo.File = undefined;
    var paths: [2]bencode.Span = undefined;
    const torrent = try metainfo.parse_info(empty_hybrid_info, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var cache: Cache = .{
        .catalogue = torrent,
        .address = .{ .ip4 = .loopback(1) },
        .tracker_mask = 1,
    };
    var source: discovery.Source = .{ .workspace = undefined };
    var context = test_context();
    context.info_hash[19] ^= 1;
    var live: stream.Live = .{};
    try std.testing.expectError(error.HashMismatch, get(testing_io, &.{}, &source, context, .{
        .output_path = "unused",
        .nodes = &nodes,
        .cache = &cache,
        .live = &live,
    }, undefined));
    try std.testing.expect(!live.metadata_ready.load(.acquire));
    try std.testing.expectEqual(@as(u16, 1), cache.tracker_mask);
}

test "hybrid magnet: retained hydrated catalogue resumes without raw metadata or source lookup" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const sources = try std.testing.allocator.create(discovery.Workspace);
    defer std.testing.allocator.destroy(sources);
    var source: discovery.Source = .{ .workspace = sources };
    var nodes: [2048]bencode.Node = undefined;
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    const output = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..length]});
    var cache: Cache = .{};
    var live: stream.Live = .{};
    defer live.close(io);
    try get(io, empty_hybrid_info, &source, test_context(), .{
        .output_path = output,
        .nodes = &nodes,
        .metadata_address = .{ .ip4 = .loopback(1) },
        .cache = &cache,
        .live = &live,
    }, workspace);
    try std.testing.expect(cache.catalogue != null);
    try std.testing.expectEqualSlices(
        u8,
        &test_context().info_hash,
        &cache.catalogue.?.hybrid.?.info_hash,
    );
    try std.testing.expectEqual(@as(u32, 0), (try live.metadata_v2()).piece_count);
    try std.testing.expectEqual(
        @intFromPtr(&workspace.source),
        @intFromPtr(cache.catalogue.?.source.ptr),
    );
    live.close(io);
    try get(io, &.{}, &source, test_context(), .{
        .output_path = output,
        .nodes = &.{},
        .resume_existing = true,
        .cache = &cache,
        .live = &live,
    }, workspace);
    try std.testing.expect(live.storage_ready.load(.acquire));
    try std.testing.expectEqual(@as(u16, 0), source.queried_trackers);
}

test "hybrid magnet: oversized raw metadata rejects before hashing or workspace use" {
    const input = try std.testing.allocator.alloc(u8, metainfo.source_bytes_max + 1);
    defer std.testing.allocator.free(input);
    var source: discovery.Source = .{ .workspace = undefined };
    try std.testing.expectError(error.SourceTooLarge, get(
        testing_io,
        input,
        &source,
        test_context(),
        .{ .output_path = "unused", .nodes = &.{} },
        undefined,
    ));
}
