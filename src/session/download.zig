const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const incoming_seed = @import("incoming_seed.zig");
const seed = @import("seed.zig");
const tcp = @import("../net/tcp.zig");
const ip_filter_module = @import("../net/ip_filter_controller.zig");
const tracker = @import("../tracker/udp_client.zig");
const lifecycle = @import("../tracker/download_lifecycle.zig");
const tracker_monitor = @import("../tracker/monitor.zig");
const network_monitor = @import("seed_monitor.zig");
const swarm = @import("swarm.zig");
const v2_download = @import("v2_download.zig");
const peer_failure = @import("../net/peer_failure.zig");
const external_address = @import("../tracker/external_address.zig");
const file_policy = @import("file_policy.zig");
pub const Workspace = swarm.Workspace;
pub const Webseeds = swarm.Webseeds;
pub const TrackerExchange = swarm.TrackerExchange;
const torrent_module = @import("../torrent/metainfo.zig");
const files_module = @import("../storage/files.zig");
const progress_module = @import("progress.zig");
const stream_module = @import("stream.zig");

pub const peers_max = 128;

pub const TrackerTuning = struct {
    num_want: i32 = lifecycle.num_want_default,
    announce_interval_s_min: u32 = 0,
    stop_timeout_ms: u32 = lifecycle.stop_budget_ms,
    completion_timeout_ms: u32 = 0,
    announce_port: u16 = 0,
    udp_timing: tracker.Timing = .{},
    backoff_pct: u32 = @import("../tracker/schedule.zig").backoff_pct_default,

    pub fn completion_ms(self: TrackerTuning, operation_timeout_ms: u32) u32 {
        return if (self.completion_timeout_ms == 0)
            operation_timeout_ms
        else
            self.completion_timeout_ms;
    }
};

pub const SwarmTuning = struct {
    choking: @import("choker.zig").Config = .{},
    request_queue_time_ms: u32 = @import("../peer/request_window.zig")
        .request_queue_time_ms_default,
    max_out_request_queue: u32 = @import("../peer/request_window.zig").queue_depth_default,
    send_redundant_have: bool = true,
    settings_live: ?@import("swarm_settings.zig").Subscription = null,
    timeouts: @import("swarm_settings.zig").PeerTimeouts = .{},
    peer_list_max: u8 = @import("peer_candidates.zig").peers_max,
    pex_source_max: u8 = @import("peer_candidates.zig").source_peers_max,
    client_version: @import("../peer/extension.zig").ClientVersion = .{},
    socket: @import("../net/socket_options.zig").Options = .{},
    upload_requests_max: u32 = @import("upload_rates.zig").requests_max,
    share_mode: ?swarm.ShareMode = null,
    peers_max: u8 = swarm.peers_default,
    holepunch: bool = true,
    pex: bool = true,
    dialing: ?swarm.Dialing = null,

    pub fn validate(self: SwarmTuning) !void {
        try self.choking.validate();
        if (self.peers_max == 0 or self.peers_max > swarm.peers_capacity)
            return error.InvalidPeerLimit;
        const window = @import("../peer/request_window.zig");
        if (self.request_queue_time_ms == 0) return error.InvalidSwarmOptions;
        if (self.max_out_request_queue < window.queue_depth_min or
            self.max_out_request_queue > window.queue_depth_max)
            return error.InvalidSwarmOptions;
    }
};

pub const Options = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    webseeds: ?Webseeds = null,
    file_paths: ?*const @import("../storage/file_paths.zig").Mapping = null,

    external_address: ?*external_address.ExternalAddress = null,
    tracker_address: Io.net.IpAddress,
    output_path: []const u8,
    timeout_ms: u32 = 30000,
    peer_timeout_ms: u32 = 3000,
};

pub fn get(io: Io, torrent: torrent_module.Torrent, options: Options) !void {
    _ = try tcp.layout_for(torrent);
    if (options.timeout_ms == 0 or options.timeout_ms > tracker.timeout_ms_max or
        options.peer_timeout_ms == 0)
    {
        return error.InvalidTimeout;
    }
    if (options.tracker_address.getPort() == 0) return error.InvalidPort;
    const workspace = try std.heap.page_allocator.create(Workspace);
    defer std.heap.page_allocator.destroy(workspace);
    const peer_id = try seed.local_peer_id(io);
    const storage = try files_module.open(io, torrent, .{
        .path = options.output_path,
        .file_paths = options.file_paths,
    }, &workspace.storage);
    defer storage.close(io);
    if (torrent.piece_count() == 0) return complete(io, torrent, storage);
    const local: Io.net.IpAddress = switch (options.tracker_address) {
        .ip4 => .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
        .ip6 => .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } },
    };
    var listener = try local.listen(io, .{ .kernel_backlog = 1 });
    defer listener.deinit(io);
    const deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + options.timeout_ms;
    try fetch_tracker(io, torrent, options, .{
        .storage = storage,
        .workspace = workspace,
        .peer_id = peer_id,
        .deadline_ms = deadline_ms,
        .port = listener.socket.address.getPort(),
    });
    try complete(io, torrent, storage);
}

pub fn complete(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files_module.Storage,
) !void {
    try storage.sync(io);
    _ = try files_module.apply_attributes(io, torrent, storage);
}

const TrackerTransfer = struct {
    storage: files_module.Storage,
    workspace: *Workspace,
    peer_id: [20]u8,
    deadline_ms: i64,
    port: u16,
};

pub const PriorityAddress = struct {
    external: ?*external_address.ExternalAddress = null,
    listen: ?Io.net.IpAddress = null,
};

pub fn priority_address(io: Io, options: PriorityAddress) !?Io.net.IpAddress {
    const listen = options.listen orelse return null;
    const shared = options.external orelse return listen;
    const family: @import("../tracker/udp.zig").Family = switch (listen) {
        .ip4 => .ipv4,
        .ip6 => .ipv6,
    };
    return try shared.address(io, family, listen.getPort()) orelse listen;
}

pub fn exchange_tracker(io: Io, options: ExchangeTracker) !void {
    if (options.private_torrent or options.url.len == 0) return;
    options.exchange.record_contacted(io, options.url) catch |err| switch (err) {
        error.TooManyTrackers, error.InvalidTrackerUrl => return,
        else => return err,
    };
}

fn announce_url(torrent: torrent_module.Torrent) []const u8 {
    const span = torrent.announce;
    if (span.start >= span.end or span.end > torrent.source.len) return &.{};
    return torrent.source[span.start..span.end];
}

pub const ExchangeTracker = struct {
    exchange: *TrackerExchange,
    url: []const u8,
    private_torrent: bool,
};

fn fetch_tracker(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    transfer: TrackerTransfer,
) !void {
    var workspace: lifecycle.Workspace = undefined;
    in_place.assign_defaults(lifecycle.Workspace, &workspace);
    var progress: progress_module.Progress = .{};
    progress.metadata(torrent.length_bytes, torrent.piece_count());
    var monitor: tracker_monitor.Monitor = .{};
    var network: network_monitor.Monitor = .{};
    var entropy: [4]u8 = undefined;
    io.random(&entropy);
    var tracking = lifecycle.Service{
        .io = io,
        .workspace = &workspace,
        .external_address = options.external_address,
        .monitor = &monitor,
        .progress = &progress,
        .uploaded_bytes = &network.uploaded_bytes,
        .received_bytes = &network.received_bytes,
        .info_hash = torrent.info_hash,
        .peer_id = transfer.peer_id,
        .key = std.mem.readInt(u32, &entropy, .big),
        .deadline_ms = transfer.deadline_ms,
        .timeout_ms = options.timeout_ms,
    };
    defer tracking.stop();
    const response = try tracking.query(.{
        .address = options.tracker_address,
        .left_bytes = torrent.length_bytes,
        .port = transfer.port,
        .num_want = peers_max,
    });
    if (response == .failure) return error.TrackerFailure;
    var exchange: TrackerExchange = .{};
    try exchange_tracker(io, .{
        .exchange = &exchange,
        .url = announce_url(torrent),
        .private_torrent = torrent.private_torrent,
    });
    var addresses: [peers_max]Io.net.IpAddress = undefined;
    const listed = tracker_addresses(response.success.peers, &addresses);
    var future = try tracking.start();
    defer if (future) |*task| task.cancel(io);
    var listen = options.tracker_address;
    listen.setPort(transfer.port);
    try fetch_peers(io, torrent, .{
        .peer_filter = options.peer_filter,
        .tracker_exchange = if (torrent.private_torrent) null else &exchange,
        .priority_address = try priority_address(io, .{
            .external = options.external_address,
            .listen = listen,
        }),
        .webseeds = options.webseeds,
        .storage = transfer.storage,
        .workspace = transfer.workspace,
        .peers = listed,
        .peer_id = transfer.peer_id,
        .deadline_ms = transfer.deadline_ms,
        .peer_timeout_ms = options.peer_timeout_ms,
        .progress = &progress,
        .network = &network,
    });
}

fn tracker_addresses(
    peers: []const @import("../tracker/udp.zig").Peer,
    output: *[peers_max]Io.net.IpAddress,
) []const Io.net.IpAddress {
    const listed = peers[0..@min(peers.len, output.len)];
    for (listed, output[0..listed.len]) |peer, *address| address.* = tracker.peer_address(peer);
    return output[0..listed.len];
}

pub const Attempts = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    encryption: @import("../net/mse/policy.zig").Settings = .{},
    proxy: ?@import("../net/proxy/root.zig").Config = null,
    tracker_exchange: ?*TrackerExchange = null,
    priority_address: ?Io.net.IpAddress = null,
    webseeds: ?Webseeds = null,
    incoming_seed: ?*incoming_seed.Manager = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    policy: ?*file_policy.Controller = null,
    policy_timeout_ms: u32 = 30000,
    selected_files: ?u64 = null,
    file: ?Io.File = null,
    storage: ?files_module.Storage = null,
    workspace: *Workspace,
    peers: []const Io.net.IpAddress,
    peer_id: [20]u8,
    deadline_ms: i64,
    peer_timeout_ms: u32,
    start_index: usize = 0,
    progress: ?*progress_module.Progress = null,
    live: ?*stream_module.Live = null,
    network: ?*network_monitor.Monitor = null,
    tuning: SwarmTuning = .{},
    class_limiter: ?*@import("class_rates.zig").Limiter = null,
    verified_pieces: ?[]const u8 = null,
    holepunch: ?swarm.Holepunch = null,
    utp_relay: ?*@import("../net/utp/multiplexer.zig").Multiplexer = null,
    utp_tuning: ?*@import("../net/utp/multiplexer.zig").TuningSource = null,
    sequential: bool = false,
    piece_deadlines: []const @import("../torrent/block_picker.zig").Deadline = &.{},
    alert_sink: ?*const @import("alerts.zig").Sink = null,
    peer_stats: ?*@import("peer_stats.zig").Table = null,
    inbound: ?@import("incoming_tcp.zig").Inbound = null,
    upload_mode: ?*const std.atomic.Value(bool) = null,
    allow_multiple_connections_per_ip: bool = true,
    handoff: ?*@import("seed_handoff.zig").Stash = null,
    return_when_whole: bool = false,
    ssl_route: ?@import("ssl_torrents.zig").PeerRoute = null,
    peer_memory: ?@import("download_peers.zig").Arena = null,
    bans: ?*@import("resume_controls.zig").Bans = null,
    jobs: ?*@import("../io/job_pool.zig").Pool = null,
};

pub fn fetch_peers(io: Io, torrent: torrent_module.Torrent, attempts: Attempts) !void {
    if (attempts.file != null and attempts.storage != null) return error.InvalidStorage;
    const storage = attempts.storage orelse files_module.Storage{
        .single = attempts.file orelse return error.InvalidStorage,
    };
    return swarm.transfer(io, torrent, .{
        .peer_filter = attempts.peer_filter,
        .encryption = attempts.encryption,
        .proxy = attempts.proxy,
        .tracker_exchange = attempts.tracker_exchange,
        .priority_address = attempts.priority_address,
        .webseeds = attempts.webseeds,
        .transport = attempts.transport,
        .transport_fallback = attempts.transport_fallback,
        .policy = attempts.policy,
        .incoming_seed = attempts.incoming_seed,
        .policy_timeout_ms = attempts.policy_timeout_ms,
        .storage = storage,
        .selected_files = attempts.selected_files,
        .peers = attempts.peers,
        .peer_id = attempts.peer_id,
        .deadline_ms = attempts.deadline_ms,
        .peer_timeout_ms = attempts.peer_timeout_ms,
        .start_index = attempts.start_index,
        .progress = attempts.progress,
        .live = attempts.live,
        .network = attempts.network,
        .choking = attempts.tuning.choking,
        .request_queue_time_ms = attempts.tuning.request_queue_time_ms,
        .max_out_request_queue = attempts.tuning.max_out_request_queue,
        .send_redundant_have = attempts.tuning.send_redundant_have,
        .settings_live = attempts.tuning.settings_live,
        .timeouts = attempts.tuning.timeouts,
        .peer_list_max = attempts.tuning.peer_list_max,
        .pex_source_max = attempts.tuning.pex_source_max,
        .client_version = attempts.tuning.client_version,
        .socket = attempts.tuning.socket,
        .upload_requests_max = attempts.tuning.upload_requests_max,
        .share_mode = attempts.tuning.share_mode,
        .peers_max = attempts.tuning.peers_max,
        .class_limiter = attempts.class_limiter,
        .verified_pieces = attempts.verified_pieces,
        .holepunch = if (attempts.tuning.holepunch) attempts.holepunch else null,
        .pex = attempts.tuning.pex,
        .utp_relay = attempts.utp_relay,
        .utp_tuning = attempts.utp_tuning,
        .alert_sink = attempts.alert_sink,
        .peer_stats = attempts.peer_stats,
        .sequential = attempts.sequential,
        .piece_deadlines = attempts.piece_deadlines,
        .inbound = attempts.inbound,
        .upload_mode = attempts.upload_mode,
        .allow_multiple_connections_per_ip = attempts.allow_multiple_connections_per_ip,
        .handoff = attempts.handoff,
        .return_when_whole = attempts.return_when_whole,
        .ssl_route = attempts.ssl_route,
        .peer_memory = attempts.peer_memory,
        .bans = attempts.bans,
        .dialing = attempts.tuning.dialing,
        .jobs = attempts.jobs,
    }, attempts.workspace);
}

pub const Fatal = swarm.WorkerFatal || v2_download.SessionFatal ||
    peer_failure.StorageLayout || error{
    InvalidSeedOptions,
    InvalidSwarmOptions,
    InvalidBuffers,
    InvalidPeerLimit,
    InvalidFileSelection,
    InvalidResumeBitfield,
    ResumeBitfieldRequiresResume,
    InvalidShareTarget,
    InvalidWebseedCatalog,
    InvalidPieceLength,
    InvalidInfoHash,
    UnsupportedFormat,
    UnsupportedTransport,
    NoTransport,
    FilePolicyRequired,
    FilePolicyNotEnabled,
    DynamicSelectionUnsupportedFormat,
    DynamicSelectionAutoSeedUnsupported,
    AutoSeedingUnsupportedFormat,
    PrivateTorrentDhtForbidden,
    TooManyPieces,
    TimerOverflow,
    AddressInUse,
    InvalidOutputPath,
    ResumeInfoHashMismatch,
};

pub fn scope(err: anyerror) peer_failure.Scope {
    return peer_failure.scope(Fatal, err);
}

test "download: a transfer ended by remote peers retries while local faults stop it" {
    try peer_failure.expect_scopes(Fatal, &peer_failure.remote_samples);
    try peer_failure.expect_scopes(Fatal, &.{
        error.WebseedUnavailable,
        error.IpAddressBlocked,
        error.ConnectionCapacityExceeded,
        error.HashMismatch,
        error.NoPeers,
    });
}

test "download: tracker answers longer than the peer table are truncated, not overflowed" {
    var peers: [peers_max + 128]@import("../tracker/udp.zig").Peer = undefined;
    for (&peers, 0..) |*peer, index| peer.* = .{ .ipv4 = .{
        .address = .{ 10, 0, @intCast(index / 256), @intCast(index % 256) },
        .port = 6881,
    } };
    var addresses: [peers_max]Io.net.IpAddress = undefined;
    const listed = tracker_addresses(&peers, &addresses);
    try std.testing.expectEqual(@as(usize, peers_max), listed.len);
    try std.testing.expectEqual(@as(u8, peers_max - 1), listed[peers_max - 1].ip4.bytes[3]);
    try std.testing.expectEqual(@as(usize, 3), tracker_addresses(peers[0..3], &addresses).len);
}

test "download: completion syncs storage and applies BEP 47 attributes" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const source = "d4:infod5:filesl" ++
        "d4:attr1:x6:lengthi3e4:pathl3:bin1:aee" ++
        "d4:attr1:l6:lengthi0e4:pathl4:linke12:symlink pathl3:bin1:aee" ++
        "e4:name4:root12:piece lengthi4e6:pieces20:01234567890123456789ee";
    var nodes: [64]@import("../bencode.zig").Node = undefined;
    var files: [4]torrent_module.File = undefined;
    var paths: [8]@import("../bencode.zig").Span = undefined;
    const torrent = try torrent_module.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var parent: [files_module.path_bytes_max]u8 = undefined;
    const parent_length = try temporary.dir.realPath(io, &parent);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const output = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..parent_length]});
    const workspace = try std.testing.allocator.create(files_module.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const storage = try files_module.open(io, torrent, .{ .path = output }, workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    try complete(io, torrent, storage);
    var link: [64]u8 = undefined;
    const length = try temporary.dir.readLink(io, "output/link", &link);
    std.mem.replaceScalar(u8, link[0..length], '\\', '/');
    try std.testing.expectEqualStrings("bin/a", link[0..length]);
    const stat = try temporary.dir.statFile(io, "output/bin/a", .{});
    if (comptime @hasDecl(Io.File.Permissions, "has_executable_bit") and
        Io.File.Permissions.has_executable_bit)
        try std.testing.expect(stat.permissions.toMode() & 0o100 != 0);
}

test "download: swarm tuning validates choker and request queue bounds" {
    try (SwarmTuning{}).validate();
    try std.testing.expectError(
        error.InvalidSwarmOptions,
        (SwarmTuning{ .request_queue_time_ms = 0 }).validate(),
    );
    try std.testing.expectError(
        error.InvalidSwarmOptions,
        (SwarmTuning{ .max_out_request_queue = 2049 }).validate(),
    );
    try std.testing.expectError(
        error.InvalidChokerConfig,
        (SwarmTuning{ .choking = .{ .unchoke_interval_ms = 0 } }).validate(),
    );
    try (SwarmTuning{ .peers_max = swarm.peers_capacity }).validate();
    try std.testing.expectError(error.InvalidPeerLimit, (SwarmTuning{ .peers_max = 0 }).validate());
}

test "download: BEP 40 priority address prefers the tracker vote and keeps listen port" {
    const io = testing_io;
    var shared: external_address.ExternalAddress = .{};
    const listen: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    try std.testing.expect((try priority_address(io, .{})) == null);
    try std.testing.expect((try priority_address(io, .{ .listen = listen })).?.eql(&listen));
    const fallback = (try priority_address(io, .{ .external = &shared, .listen = listen })).?;
    try std.testing.expect(fallback.eql(&listen));
    try shared.vote(io, "tracker.example", .{ .ipv4 = .{ 192, 0, 2, 9 } });
    const voted = (try priority_address(io, .{ .external = &shared, .listen = listen })).?;
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 9 }, &voted.ip4.bytes);
    try std.testing.expectEqual(@as(u16, 6881), voted.getPort());
}

test "download: BEP 28 records contacted public trackers and skips private ones" {
    const io = testing_io;
    const book = try std.testing.allocator.create(TrackerExchange);
    defer std.testing.allocator.destroy(book);
    book.* = .{};
    try exchange_tracker(io, .{
        .exchange = book,
        .url = "udp://127.0.0.1:1/announce",
        .private_torrent = true,
    });
    try std.testing.expectEqual(@as(u32, 0), book.list.len);
    try exchange_tracker(io, .{ .exchange = book, .url = "bogus", .private_torrent = false });
    try exchange_tracker(io, .{
        .exchange = book,
        .url = "udp://127.0.0.1:1/announce",
        .private_torrent = false,
    });
    try std.testing.expectEqual(@as(u32, 1), book.list.len);
    try std.testing.expect(book.list.contacted.isSet(0));
}
