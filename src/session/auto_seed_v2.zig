const std = @import("std");
const utp_address = @import("../net/utp/address.zig");
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const auto_seed = @import("auto_seed.zig");
const seed = @import("seed.zig");
const seed_v2 = @import("v2_seed.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const tiers = @import("../tracker/tiers.zig");
const stream = @import("stream.zig");
const progress_module = @import("progress.zig");
const monitor_module = @import("seed_monitor.zig");

pub const Options = struct {
    transport: tcp.Transport = .tcp,
    config: auto_seed.SeedAfterDownload,
    workspace: *auto_seed.Workspace,
    live: *stream.Live,
    progress: *progress_module.Progress,
    network: *monitor_module.Monitor,
    done_after_flush: *std.atomic.Value(bool),
    tls_root_der: []const u8 = &.{},
    dht_bootstrap: ?Io.net.IpAddress = null,
    tracker_policy: seed.TrackerPolicy = .{},
    peer_arena: ?@import("seed_peers.zig").Arena = null,
    peers_max: u8 = 0,
    startup_nodes: []@import("../bencode.zig").Node = &.{},
    handoff: ?*@import("seed_handoff.zig").Stash = null,
    ssl_route: ?@import("ssl_torrents.zig").PeerRoute = null,
    pex: bool = true,
    mirror_board: ?*@import("../tracker/tracker_status.zig").Board = null,
    host: ?*@import("seed_host.zig").Host = null,
    files_unchanged: bool = false,
};

pub fn inherit_peer_filter(
    options: Options,
    filter: ?*@import("../net/ip_filter_controller.zig").Controller,
) !Options {
    var result = options;
    result.config = try auto_seed.inherit_peer_filter(options.config, filter);
    return result;
}

pub const Identity = struct { info_hash: [20]u8, peer_id: [20]u8, key: u32 };
pub const Context = struct {
    torrent: metainfo.Torrent,
    identity: Identity,
    catalog: tiers.Catalog,
    verify_existing: bool = false,
    completion: ?*const @import("../tracker/download_accounting.zig").Completion = null,
};

fn all_files(torrent: metainfo.Torrent) u64 {
    const shift: u6 = @intCast(@min(torrent.files.len, 63));
    return if (torrent.files.len >= 64) std.math.maxInt(u64) else (@as(u64, 1) << shift) - 1;
}

pub fn validate_full(torrent: metainfo.Torrent, files: u64) !void {
    if (files != all_files(torrent)) return error.AutoSeedingSelectedFilesUnsupported;
}

pub fn serve(io: Io, context: Context, options: Options) !void {
    errdefer if (options.handoff) |stash| stash.close_stored(io);
    try auto_seed.validate(options.config, options.dht_bootstrap);
    if (options.transport == .utp and options.ssl_route == null)
        try utp_address.validate_listen(options.config.address);
    if (!options.live.storage_ready.load(.acquire)) return error.StorageNotReady;
    const workspace = options.workspace.prepare_v2();
    const available = if (options.live.selected_files.load(.acquire) != all_files(context.torrent))
        try @import("seed_availability.zig").capture(
            options.live,
            context.torrent.piece_count,
            &workspace.available,
        )
    else
        null;
    options.done_after_flush.store(true, .release);
    try seed_v2.serve_existing(io, context.torrent, options.live.storage, .{
        .options = .{
            .transport = if (options.ssl_route != null) .tcp else options.transport,
            .ssl_route = options.ssl_route,
            .peer_filter = options.config.peer_filter,
            .encryption = options.config.encryption,
            .proxy = options.config.proxy,
            .outgoing_only = options.config.outgoing_only,
            .address = options.config.address,
            .incoming_listener = options.config.incoming_listener,
            .source_path = "",
            .tls_root_der = options.tls_root_der,
            .persistent = true,
            .pex = options.pex,
            .mirror_board = options.mirror_board,
            .connections_limit = 0,
            .peer_timeout_ms = options.config.peer_timeout_ms,
            .announce_trackers = true,
            .tracker_policy = options.tracker_policy,
            .tracker_timeout_ms = options.config.tracker_timeout_ms,
            .dht_bootstrap = options.dht_bootstrap,
            .progress = options.progress,
            .monitor = options.network,
            .live = options.live,
            .peer_arena = options.peer_arena,
            .peers_max = options.peers_max,
            .startup_nodes = options.startup_nodes,
            .host = options.host,
        },
        .peer_id = context.identity.peer_id,
        .key = context.identity.key,
        .discovery_info_hash = context.identity.info_hash,
        .catalog = context.catalog,
        .downloaded_bytes = &options.network.received_bytes,
        .verify_existing = context.verify_existing,
        .available = available,
        .handoff = if (context.verify_existing) null else options.handoff,
        .completion = context.completion,
    }, workspace);
}

pub fn resume_seeding(io: Io, hash: [20]u8, catalog: tiers.Catalog, options: Options) !void {
    var bytes: [24]u8 = undefined;
    io.random(&bytes);
    bytes[0..20].* = try seed.local_peer_id(io);
    try serve(io, .{
        .torrent = try options.live.metadata_v2(),
        .identity = .{
            .info_hash = hash,
            .peer_id = bytes[0..20].*,
            .key = std.mem.readInt(u32, bytes[20..24], .big),
        },
        .catalog = catalog,
        .verify_existing = !options.files_unchanged,
    }, options);
}
