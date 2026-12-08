const std = @import("std");
const in_place = @import("../io/in_place.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const transfer_rates = @import("transfer_rates.zig");
const class_rates = @import("class_rates.zig");
const upload_rates = @import("upload_rates.zig");
const Io = std.Io;
const seed_server = @import("seed_server.zig");
const tcp = @import("../net/tcp.zig");
const utp = @import("../net/utp/stream.zig");
const mux = @import("../net/utp/multiplexer.zig");
const seed_peers = @import("seed_peers.zig");
const torrent_module = @import("../torrent/metainfo_v2.zig");
const seed = @import("seed.zig");
const layout_module = @import("../torrent/v2_layout.zig");
const hash_wire = @import("../peer/hash.zig");
const hash_service = @import("../peer/hash_service.zig");
const state = @import("../peer/state.zig");
const wire = @import("../peer/message.zig");
const bencode = @import("../bencode.zig");
const handshake = @import("../peer/handshake.zig");
const metadata_service = @import("../peer/metadata_service.zig");
const files_module = @import("../storage/files.zig");
const storage_module = @import("../storage/v2.zig");
const stream_module = @import("stream.zig");
const progress_module = @import("progress.zig");
const announcer = @import("../tracker/announcer.zig");
const dht_announcer = @import("../dht/announcer.zig");
const dht_monitor = @import("../dht/monitor.zig");
const tracker_monitor = @import("../tracker/monitor.zig");
const tracker_tiers = @import("../tracker/tiers.zig");
const monitor_module = @import("seed_monitor.zig");
const failure_scope = @import("../net/peer_failure.zig");
const piece_stage = @import("../storage/piece_stage.zig");
const v2_piece = @import("../storage/v2_piece.zig");
const verified_storage = @import("../storage/v2_verified.zig");
const merkle = @import("../torrent/merkle.zig");
const availability = @import("seed_availability.zig");
const seed_receive = @import("seed_receive.zig");
const pex_publish = @import("v2_pex_publish.zig");
const seed_relay = @import("seed_relay.zig");
const peer_hooks = @import("peer_hooks.zig");
const relay_origins = @import("relay_origins.zig");
const mse = @import("../net/mse/root.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const v2_download = @import("v2_download.zig");
const seed_handoff = @import("seed_handoff.zig");

pub const connections_max = 128;
pub const active_connections_max = seed_server.active_connections_max;
pub const peer_nodes_max = @import("../peer/extension.zig").handshake_bytes_max / 2;
pub const peer_frame_bytes_max = @max(
    wire.extension_bytes_max + 6,
    @max(hash_wire.frame_bytes_max, @max(wire.block_bytes_max + 13, tcp.pieces_max / 8 + 5)),
);

pub const PeerWorkspace = struct {
    bytes: [tcp.piece_bytes_max]u8,
    stage_workspace: piece_stage.Workspace,
    stage_cache: ?piece_stage.Stage,
    withdrawn_piece: ?u32,
    hash_workspace: hash_service.NativeWorkspace,
    frame: [peer_frame_bytes_max]u8,
    receive: [peer_frame_bytes_max]u8,
    available: [tcp.pieces_max / 8]u8,
    advertised: [tcp.pieces_max / 8]u8,
    nodes: [peer_nodes_max]bencode.Node,
    metadata_output: [metadata_service.output_bytes_max]u8,
    choke_uploaded_bytes: u64,
    encryption: mse.duplex.Duplex,
    stats: peer_hooks.Peer,
    uploaded_total_bytes: u64,
    downloaded_total_bytes: u64,

    fn reset(self: *PeerWorkspace) void {
        self.stage_cache = null;
        self.withdrawn_piece = null;
        self.choke_uploaded_bytes = 0;
    }

    fn deinit(self: *PeerWorkspace) void {
        if (self.stage_cache) |*stage| stage.close();
        self.stage_cache = null;
    }
};

const StartupNodes = [65536]bencode.Node;
const PeerWorkspaces = struct {
    peers: [active_connections_max]PeerWorkspace,
    transports: [active_connections_max]utp.Workspace,
    multiplexer: mux.Multiplexer,
};
const scratch_bytes_max = @max(@sizeOf(StartupNodes), @sizeOf(PeerWorkspaces));
const scratch_alignment = @max(@alignOf(StartupNodes), @alignOf(PeerWorkspaces));

const LegacyAnnounce = struct {
    tracker: announcer.Workspace,
    tracker_monitor: tracker_monitor.Monitor,
    dht: dht_announcer.Workspace,
    dht_monitor: dht_monitor.Monitor,
};

pub const Workspace = struct {
    super_seed: @import("super_seed.zig").Controller,
    tracker: announcer.Workspace,
    dht: dht_announcer.Workspace,
    scratch: [scratch_bytes_max]u8 align(scratch_alignment),
    storage: storage_module.Workspace,
    available: [availability.bytes_max]u8,
    phase: enum { startup, peers } align(seed.hot_alignment),
    arena: ?seed_peers.Arena align(seed.hot_alignment),
    lazy: @import("seed_mode.zig").Shared align(@alignOf(u64)),
    verified: @import("seed_mode.zig").Verified,
    super_seed_start: @import("super_seed.zig").Start align(seed.hot_alignment),
    choker: @import("choker.zig").Shared align(seed.choker_alignment),
    relay: seed_relay.Relay align(seed.relay_alignment),
    legacy: LegacyAnnounce,

    pub fn begin_startup(self: *Workspace) *StartupNodes {
        self.phase = .startup;
        return self.startup_nodes();
    }

    fn startup_nodes(self: *Workspace) *StartupNodes {
        std.debug.assert(self.phase == .startup);
        return @ptrCast(&self.scratch);
    }

    pub fn enter_peers(self: *Workspace, arena: ?seed_peers.Arena) void {
        self.phase = .peers;
        self.arena = arena;
    }

    fn peer(self: *Workspace, index: usize) *PeerWorkspace {
        std.debug.assert(self.phase == .peers);
        if (self.arena) |arena| return &seed_peers.peers(PeerWorkspace, arena)[index];
        std.debug.assert(index < active_connections_max);
        return &self.peers().peers[index];
    }

    fn transport(self: *Workspace, index: usize) *utp.Workspace {
        std.debug.assert(self.phase == .peers);
        if (self.arena) |arena| return &seed_peers.transports(PeerWorkspace, arena)[index];
        std.debug.assert(index < active_connections_max);
        return &self.peers().transports[index];
    }

    fn peers(self: *Workspace) *PeerWorkspaces {
        std.debug.assert(self.phase == .peers);
        return @ptrCast(&self.scratch);
    }
};

pub const Options = seed.Options;

pub const ExistingOptions = struct {
    publication: ?*pex_publish.Registry = null,
    options: Options,
    peer_id: [20]u8,
    catalog: tracker_tiers.Catalog,
    discovery_info_hash: [20]u8,
    downloaded_bytes: ?*const std.atomic.Value(u64) = null,
    verify_existing: bool = false,
    available: ?[]const u8 = null,
    dynamic_live: ?*const stream_module.Live = null,
    key: ?u32 = null,
    handoff: ?*seed_handoff.Stash = null,
};

pub const Update = struct {
    storage: files_module.Storage,
    peer_id: [20]u8,
    available: []const u8,
};

pub const Prepared = struct {
    session: Session,
    busy: std.atomic.Value(bool) = .init(false),
    attached: ?*seed_server.Server = null,
    mux_initialized: bool = false,

    pub fn attach_server(self: *Prepared, server: *seed_server.Server) !void {
        try self.enter();
        defer self.busy.store(false, .release);
        if (server.closed) return error.InvalidTransportState;
        if (self.attached) |attached| {
            if (attached != server) return error.InvalidTransportState;
            return;
        }
        if (seed.relayed_utp(self.session.options) and server.relay == null)
            return error.ProxyExposureDenied;
        try server.validate_peer_filter(self.session.options.peer_filter);
        switch (self.session.options.transport) {
            .tcp => if (server.transport != .tcp and server.transport != .routed_tcp)
                return error.InvalidTransportState,
            .utp => {
                if (server.transport != .udp) return error.InvalidTransportState;
                const multiplexer = &self.session.workspace.peers().multiplexer;
                if (!self.mux_initialized) {
                    in_place.assign_defaults(@TypeOf(multiplexer.*), multiplexer);
                    self.mux_initialized = true;
                }
                try server.attach_utp(self.session.io, multiplexer);
            },
        }
        server.peer_filter = self.session.options.peer_filter;
        self.attached = server;
    }

    pub fn update(self: *Prepared, update_value: Update) !void {
        try self.enter();
        defer self.busy.store(false, .release);
        const session = &self.session;
        const left_bytes = try availability.v2_left(session.torrent, update_value.available);
        if (seed.super_seed_enabled(session.options) and left_bytes != 0)
            return error.SuperSeedingRequiresComplete;
        const available = try availability.copy(.{
            .piece_count = session.layout.piece_count,
            .available = update_value.available,
        }, &session.workspace.available);
        @memset(session.workspace.available[available.len..], 0);
        session.storage = update_value.storage;
        session.peer_id = update_value.peer_id;
        session.available = available;
        session.left_bytes = left_bytes;
        session.timeout = duration_ms(session.options.timeout_ms).toDeadline(session.io);
    }

    pub fn run(self: *Prepared, server: *seed_server.Server) !void {
        try self.enter();
        defer self.busy.store(false, .release);
        if (self.attached != server or server.closed) return error.InvalidTransportState;
        try serve_clients(self.session, server);
    }

    fn enter(self: *Prepared) !void {
        if (self.busy.cmpxchgStrong(false, true, .acquire, .monotonic) != null)
            return error.EngineBusy;
    }
};

pub fn serve_existing(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files_module.Storage,
    existing: ExistingOptions,
    workspace: *Workspace,
) !void {
    var hosted = false;
    defer if (!hosted) if (existing.handoff) |stash| stash.close_stored(io);
    const prepared = try prepare_existing(io, torrent, storage, existing, workspace);
    if (existing.options.host) |host| {
        host.adopt_v2(prepared.session, null);
        hosted = true;
        return;
    }
    try serve_bound(prepared.session);
}

pub fn prepare_existing(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files_module.Storage,
    existing: ExistingOptions,
    workspace: *Workspace,
) !Prepared {
    const options = existing.options;
    try validate_options(options);
    if (torrent.private_torrent and options.dht_bootstrap != null)
        return error.PrivateTorrentDhtForbidden;
    try validate_discovery_hash(torrent, existing.discovery_info_hash);
    const layout = try upload_layout_native(torrent);
    const available = try availability.copy(.{
        .piece_count = torrent.piece_count,
        .available = existing.available,
    }, &workspace.available);
    @memset(workspace.available[available.len..], 0);
    try workspace.super_seed_start.begin(&workspace.super_seed, .{
        .enabled = seed.super_seed_enabled(options),
        .piece_count = layout.piece_count,
        .available = available,
    });
    workspace.phase = .startup;
    try seed.prepare_upload_policy(io, options, layout.piece_count, workspace);
    workspace.tracker.catalog = existing.catalog;
    workspace.tracker.reset_records();
    lazy_memory.reset_defaults(@TypeOf(workspace.dht), &workspace.dht);
    var service = try create_metadata_service(
        torrent,
        seed.startup_buffer(options, workspace.startup_nodes()),
    );
    if (!options.pex) service.pex_id = 0;
    workspace.enter_peers(options.peer_arena);
    seed.release_startup_nodes(options);
    if (existing.verify_existing) {
        if (existing.available == null) try storage.validate_lengths(io);
        try verify_file(io, storage, torrent, .{
            .workspace = workspace,
            .live = null,
            .progress = null,
            .available = available,
        });
    }
    return .{ .session = .{
        .io = io,
        .storage = storage,
        .torrent = torrent,
        .workspace = workspace,
        .options = options,
        .service = service,
        .layout = layout,
        .peer_id = existing.peer_id,
        .timeout = duration_ms(options.timeout_ms).toDeadline(io),
        .publication = existing.publication,
        .downloaded_bytes = existing.downloaded_bytes,
        .discovery_info_hash = existing.discovery_info_hash,
        .key = existing.key,
        .available = available,
        .left_bytes = try availability.v2_left(torrent, available),
        .dynamic_live = existing.dynamic_live,
        .handoff = existing.handoff,
    } };
}

fn validate_discovery_hash(torrent: torrent_module.Torrent, hash: [20]u8) !void {
    if (std.mem.eql(u8, torrent.info_hash[0..20], &hash)) return;
    if (torrent.hybrid) |hybrid| {
        if (std.mem.eql(u8, &hybrid.info_hash, &hash)) return;
    }
    return error.InfoHashMismatch;
}

pub fn serve(io: Io, torrent: torrent_module.Torrent, options: Options) !void {
    var workspace: Workspace = undefined;
    return serve_with_workspace(io, torrent, options, &workspace);
}

pub fn serve_with_workspace(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !void {
    var monitor: monitor_module.Monitor = .{};
    if (options.monitor == null) try monitor.set_connection_limit(try seed_peers.active_limit(.{
        .peers_max = options.peers_max,
        .arena = options.peer_arena,
        .monitor_limit = null,
    }));
    var effective = options;
    effective.monitor = options.monitor orelse &monitor;
    return serve_session(io, torrent, effective, workspace);
}

fn serve_session(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !void {
    try validate_session(torrent, options);
    const layout = try upload_layout_native(torrent);
    const available = try startup_available(torrent, options, &workspace.available);
    const trusted = if (options.verified_pieces != null) available else null;
    try workspace.super_seed_start.begin(&workspace.super_seed, .{
        .enabled = seed.super_seed_enabled(options),
        .piece_count = layout.piece_count,
        .available = trusted,
    });
    workspace.phase = .startup;
    try seed.prepare_upload_policy(io, options, layout.piece_count, workspace);
    workspace.tracker.catalog = if (options.announce_trackers)
        try tracker_tiers.Catalog.init_v2(
            torrent,
            seed.startup_buffer(options, workspace.startup_nodes()),
        )
    else
        .{};
    workspace.tracker.reset_records();
    lazy_memory.reset_defaults(@TypeOf(workspace.dht), &workspace.dht);
    var service = try create_metadata_service(
        torrent,
        seed.startup_buffer(options, workspace.startup_nodes()),
    );
    if (!options.pex) service.pex_id = 0;
    workspace.enter_peers(options.peer_arena);
    seed.release_startup_nodes(options);
    if (options.live) |live| live.publish_metadata_v2(torrent);
    if (options.progress) |progress| {
        progress.metadata(torrent.length_bytes, torrent.piece_count);
        progress.verifying();
    }
    const storage = try storage_module.open_native(io, torrent, options.storage.apply(false, .{
        .path = options.source_path,
        .file_paths = options.file_paths,
        .read_only = true,
    }), &workspace.storage);
    defer if (options.live == null) storage.close(io);
    if (options.live) |live| live.publish_storage(storage);
    try verify_startup(io, storage, torrent, .{
        .workspace = workspace,
        .live = options.live,
        .progress = options.progress,
        .available = trusted,
    }, options);
    const peer_id = seed.session_peer_id(io, options.peer_fingerprint);
    const session: Session = .{
        .io = io,
        .storage = storage,
        .torrent = torrent,
        .workspace = workspace,
        .options = options,
        .service = service,
        .layout = layout,
        .peer_id = peer_id,
        .timeout = duration_ms(options.timeout_ms).toDeadline(io),
        .available = available,
        .left_bytes = if (trusted) |bits| try availability.v2_left(torrent, bits) else 0,
    };
    if (options.host) |host| return host.adopt_v2(session, options.progress);
    try serve_bound(session);
    if (options.progress) |progress| progress.completed();
}

fn verify_startup(
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    verification: Verification,
    options: Options,
) !void {
    try storage.validate_lengths(io);
    if (verification.available) |bits| return publish_trusted(torrent, bits, verification);
    if (options.seed_mode) return seed.assume_verified(torrent, torrent.piece_count, options);
    try verify_file(io, storage, torrent, verification);
}

fn startup_available(
    torrent: torrent_module.Torrent,
    options: Options,
    output: []u8,
) ![]const u8 {
    const bits = options.verified_pieces orelse
        return availability.copy(.{ .piece_count = torrent.piece_count }, output);
    const trusted = try seed.trusted_bitfield(torrent.piece_count, bits);
    const left_bytes = try availability.v2_left(torrent, trusted);
    if (seed.super_seed_enabled(options) and left_bytes != 0)
        return error.SuperSeedingRequiresComplete;
    const available = try availability.copy(.{
        .piece_count = torrent.piece_count,
        .available = trusted,
    }, output);
    @memset(output[available.len..], 0);
    return available;
}

fn publish_trusted(
    torrent: torrent_module.Torrent,
    bits: []const u8,
    verification: Verification,
) !void {
    var verified_bytes: u64 = 0;
    for (0..torrent.piece_count) |index| {
        if (!availability.has(bits, @intCast(index))) continue;
        const info = try layout_module.info_native(torrent, @intCast(index));
        if (verification.live) |live| try live.mark_verified(@intCast(index));
        verified_bytes += info.length_bytes;
        if (verification.progress) |progress| progress.set_verified_bytes(verified_bytes);
    }
}

fn validate_session(torrent: torrent_module.Torrent, options: Options) !void {
    try validate_options(options);
    if (torrent.private_torrent and options.dht_bootstrap != null)
        return error.PrivateTorrentDhtForbidden;
}

pub fn validate_options(options: Options) !void {
    try seed.validate_options(options);
}

fn info_bytes(torrent: torrent_module.Torrent) ![]const u8 {
    if (torrent.info.start > torrent.info.end or torrent.info.end > torrent.source.len)
        return error.InvalidMetadata;
    return torrent.source[torrent.info.start..torrent.info.end];
}

fn create_metadata_service(
    torrent: torrent_module.Torrent,
    nodes: []bencode.Node,
) !metadata_service.Service {
    const bytes = try info_bytes(torrent);
    if (torrent.hybrid) |hybrid| {
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(bytes, &hash, .{});
        if (!std.mem.eql(u8, &hash, &hybrid.info_hash)) return error.HashMismatch;
    }
    var service = try metadata_service.Service.init_v2(bytes, torrent.info_hash, nodes);
    service.pex_id = if (torrent.private_torrent) 0 else @import("v2_pex.zig").local_id;
    return service;
}

pub const Session = struct {
    publication: ?*pex_publish.Registry = null,
    relay: ?*seed_relay.Relay = null,
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    workspace: *Workspace,
    options: Options,
    service: metadata_service.Service,
    layout: wire.Layout,
    peer_id: [20]u8,
    timeout: Io.Timeout,
    downloaded_bytes: ?*const std.atomic.Value(u64) = null,
    discovery_info_hash: ?[20]u8 = null,
    available: ?[]const u8 = null,
    dynamic_live: ?*const stream_module.Live = null,
    left_bytes: u64 = 0,
    key: ?u32 = null,
    handoff: ?*seed_handoff.Stash = null,
};

fn duration_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn finish_us_for(io: Io, timeout: Io.Timeout) !u64 {
    const nanos = (try utp.timeout_finish_ns(io, timeout)) orelse return error.InvalidTimeout;
    if (nanos <= 0 or nanos > @as(i96, std.math.maxInt(u64)) * 1000)
        return error.InvalidTimeout;
    return @intCast(@divTrunc(nanos, 1000));
}

fn bind_server(session: Session) !seed_server.Server {
    if (session.options.incoming_listener) |binding| {
        if (session.options.transport != .tcp) return error.InvalidTransportState;
        var hashes: [2][20]u8 = undefined;
        hashes[0] = session.torrent.info_hash[0..20].*;
        if (session.torrent.hybrid) |hybrid| hashes[1] = hybrid.info_hash;
        const route = try binding.owner.acquire(session.io, .{
            .handle = binding.handle,
            .hashes = hashes[0..if (session.torrent.hybrid != null) @as(usize, 2) else 1],
        });
        return .{ .peer_filter = session.options.peer_filter, .transport = .{ .routed_tcp = .{
            .queue = route.queue,
            .ticket = route.ticket,
            .address = route.address,
            .listener = binding.owner,
        } } };
    }
    if (session.options.transport == .tcp) return .{
        .peer_filter = session.options.peer_filter,
        .transport = .{
            .tcp = try @import("../net/tcp_listener.zig").listen(session.io, .{
                .address = seed.listen_address(session.options),
                .kernel_backlog = 1,
            }),
        },
    };
    const finish_us: ?u64 = if (session.options.persistent)
        null
    else
        try finish_us_for(session.io, session.timeout);
    const multiplexer = &session.workspace.peers().multiplexer;
    return seed_server.bind_utp(session.io, seed.utp_bind(session.options, multiplexer, finish_us));
}

fn serve_bound(session: Session) !void {
    var hosted: Hosted = undefined;
    hosted.session = session;
    try hosted.open();
    return hosted.close(hosted.run());
}

pub const Hosted = struct {
    session: Session,
    server: seed_server.Server,
    primary: AnnounceFutures,
    secondary: AnnounceFutures,
    registry: pex_publish.Registry,
    state: seed_server.State(Session, serve_client),

    pub fn open(self: *Hosted) !void {
        const io = self.session.io;
        const options = self.session.options;
        self.server = try bind_server(self.session);
        errdefer self.server.stop(io) catch {};
        const address = try self.server.address(io);
        if (options.progress) |progress| progress.seeding();
        if (options.monitor) |monitor| monitor.publish_listening(address);
        errdefer if (options.monitor) |monitor| monitor.stop_listening();
        if (options.status) |status| {
            try status.print("listening: {f}\n", .{address});
            try status.flush();
        }
        try self.start_all_announces(address);
        errdefer self.stop_announces();
        try seed_server.open(&self.state, try self.published(address), &self.server);
    }

    fn start_all_announces(self: *Hosted, address: Io.net.IpAddress) !void {
        const session = self.session;
        const monitor = session.options.monitor orelse return error.InvalidSeedOptions;
        const hashes = announce_hashes(session);
        const secondary_target = if (hashes.secondary) |hash|
            legacy_target(session, hash, address)
        else
            null;
        self.primary = try start_announces(session, .{
            .tracker = &session.workspace.tracker,
            .tracker_monitor = &monitor.tracker,
            .dht = &session.workspace.dht,
            .dht_monitor = &monitor.dht,
            .info_hash = hashes.primary,
            .address = address,
        });
        errdefer self.primary.cancel(session.io);
        self.secondary = if (secondary_target) |target|
            try start_announces(session, target)
        else
            .{};
        const target = secondary_target orelse return;
        monitor.tracker.mirror.store(target.tracker_monitor, .release);
    }

    fn stop_announces(self: *Hosted) void {
        const io = self.session.io;
        if (self.session.options.monitor) |monitor| monitor.tracker.mirror.store(null, .release);
        self.secondary.cancel(io);
        self.primary.cancel(io);
    }

    fn published(self: *Hosted, address: Io.net.IpAddress) !Session {
        const session = self.session;
        lazy_memory.reset_defaults(pex_publish.Registry, &self.registry);
        var result = session;
        result.publication = session.publication orelse &self.registry;
        try result.publication.?.set_listener(session.io, address);
        if (seed_relay.enabled(session.torrent.private_torrent, session.options.proxy != null)) {
            session.workspace.relay.init();
            result.relay = &session.workspace.relay;
            result.service.holepunch_id = seed_relay.local_holepunch_id;
        }
        return result;
    }

    pub fn step(self: *Hosted, entry: ?*@import("../io/job_pool.zig").Entry) !seed_server.Served {
        return seed_server.step(&self.state, entry);
    }

    fn run(self: *Hosted) anyerror!void {
        const served = try self.step(null);
        std.debug.assert(served == .finished);
    }

    pub fn close(self: *Hosted, served: anyerror!void) anyerror!void {
        const io = self.session.io;
        seed_server.close(&self.state);
        self.stop_announces();
        const drained = if (served) |_| self.server.drain(io) else |_| {};
        const stopped = self.server.stop(io);
        if (self.session.options.monitor) |monitor| monitor.stop_listening();
        try served;
        try drained;
        try stopped;
    }
};

const AnnounceHashes = struct { primary: [20]u8, secondary: ?[20]u8 };

fn announce_hashes(session: Session) AnnounceHashes {
    const truncated = session.torrent.info_hash[0..20].*;
    const primary = session.discovery_info_hash orelse truncated;
    const hybrid = session.torrent.hybrid orelse return .{ .primary = primary, .secondary = null };
    const secondary = if (std.mem.eql(u8, &primary, &truncated)) hybrid.info_hash else truncated;
    return .{ .primary = primary, .secondary = secondary };
}

const AnnounceTarget = struct {
    tracker: *announcer.Workspace,
    tracker_monitor: *tracker_monitor.Monitor,
    dht: *dht_announcer.Workspace,
    dht_monitor: *dht_monitor.Monitor,
    info_hash: [20]u8,
    address: Io.net.IpAddress,
};

const AnnounceFutures = struct {
    tracker: ?announcer.Handle = null,
    dht: ?Io.Future(void) = null,

    fn cancel(self: *AnnounceFutures, io: Io) void {
        if (self.dht) |*task| task.cancel(io);
        if (self.tracker) |*task| task.cancel(io);
        self.* = .{};
    }
};

fn start_tracker(session: Session, target: AnnounceTarget) !?announcer.Handle {
    if (!session.options.announce_trackers) return null;
    const monitor = session.options.monitor orelse return error.InvalidSeedOptions;
    return (announcer.Task{
        .io = session.io,
        .workspace = target.tracker,
        .tls_root_der = session.options.tls_root_der,
        .monitor = target.tracker_monitor,
        .uploaded_bytes = &monitor.uploaded_bytes,
        .downloaded_bytes = session.downloaded_bytes,
        .left_bytes = session.left_bytes,
        .info_hash = target.info_hash,
        .peer_id = session.peer_id,
        .address = target.address,
        .timeout_ms = session.options.tracker_timeout_ms,
        .key = session.key orelse std.mem.readInt(u32, session.peer_id[0..4], .little),
        .fanout = session.options.tracker_policy.fanout,
        .dns_policy = session.options.tracker_policy.dns_policy,
        .scrape_interval_ms = session.options.tracker_policy.scrape_interval_ms,
        .announce_interval_s_min = session.options.tracker_policy.announce_interval_s_min,
        .external_address = session.options.tracker_policy.external_address,
        .network = session.options.tracker_policy.network,
        .ip_filter = seed.tracker_filter(session.options),
        .jobs = session.options.tracker_policy.jobs,
    }).start();
}

fn start_dht(session: Session, target: AnnounceTarget) !?Io.Future(void) {
    const bootstrap = session.options.dht_bootstrap orelse return null;
    var node_id: [20]u8 = undefined;
    session.io.random(&node_id);
    return try (dht_announcer.Task{
        .io = session.io,
        .workspace = target.dht,
        .monitor = target.dht_monitor,
        .info_hash = target.info_hash,
        .node_id = node_id,
        .bootstrap = bootstrap,
        .address = target.address,
        .timeout_ms = session.options.dht_timeout_ms,
    }).start();
}

fn start_announces(session: Session, target: AnnounceTarget) !AnnounceFutures {
    var futures: AnnounceFutures = .{ .tracker = try start_tracker(session, target) };
    errdefer futures.cancel(session.io);
    futures.dht = try start_dht(session, target);
    return futures;
}

fn legacy_target(
    session: Session,
    info_hash: [20]u8,
    address: Io.net.IpAddress,
) AnnounceTarget {
    const legacy = &session.workspace.legacy;
    legacy.tracker.catalog = session.workspace.tracker.catalog;
    legacy.tracker.reset_records();
    legacy.tracker_monitor = .{ .board = session.options.mirror_board };
    legacy.dht_monitor = .{};
    in_place.assign_defaults(@TypeOf(legacy.dht), &legacy.dht);
    return .{
        .tracker = &legacy.tracker,
        .tracker_monitor = &legacy.tracker_monitor,
        .dht = &legacy.dht,
        .dht_monitor = &legacy.dht_monitor,
        .info_hash = info_hash,
        .address = address,
    };
}

fn serve_clients(session: Session, server: *seed_server.Server) !void {
    var registry: pex_publish.Registry = .{};
    var published = session;
    published.publication = session.publication orelse &registry;
    try published.publication.?.set_listener(session.io, try server.address(session.io));
    if (seed_relay.enabled(session.torrent.private_torrent, session.options.proxy != null)) {
        session.workspace.relay.init();
        published.relay = &session.workspace.relay;
        published.service.holepunch_id = seed_relay.local_holepunch_id;
    }
    try seed_server.serve(published, server, serve_client);
}

fn serve_client(
    session: Session,
    connection: seed_server.Connection,
    index: u8,
    timeout: Io.Timeout,
) !void {
    defer lazy_memory.discard(std.mem.asBytes(session.workspace.peer(index)));
    const monitor = session.options.monitor;
    defer if (monitor) |value| value.disconnected();
    if (!seed.incoming_admitted(session.options, connection)) return connection.close(session.io);
    const result = switch (connection) {
        .tcp => |connection_value| serve_tcp(session, .{
            .stream = connection_value.stream,
            .filter_lease = connection_value.filter_lease,
            .origin = seed.listener_origin(session.io, session.options, connection_value.stream),
        }, index, timeout),
        .routed_tcp => |accepted| serve_tcp(session, .{
            .stream = accepted.stream,
            .prefix = accepted.prefix,
            .filter_lease = accepted.filter_lease,
            .slot = accepted.encryption,
            .origin = accepted.remote_override,
        }, index, timeout),
        .utp => |handle| serve_utp(session, handle, index, timeout),
        .outgoing => |address| serve_outgoing(session, address, index, timeout),
        .handoff => |handed| serve_handoff(session, handed, index, timeout),
    };
    result catch |err| {
        if (!session.options.persistent or serve_scope(err) == .transfer) return err;
        if (monitor) |value| try value.peer_failed(session.io);
    };
}

fn serve_outgoing(
    session: Session,
    address: Io.net.IpAddress,
    index: u8,
    timeout: Io.Timeout,
) !void {
    try seed.refuse_banned(session.options, address, null);
    var source = try peer_source(session, index, timeout);
    source.outgoing_address = address;
    try serve_outgoing_once(session, source, index, timeout);
    if (seed.super_seed_mode_changed(source)) {
        if (seed.outgoing_inbox(session.options)) |inbox| try inbox.push(session.io, address);
    }
}

fn serve_outgoing_once(session: Session, source: Source, index: u8, timeout: Io.Timeout) !void {
    const address = source.outgoing_address orelse return error.InvalidSeedOptions;
    if (session.options.transport == .tcp or session.options.ssl_route != null) {
        var connection = try seed.open_outgoing(session.io, session.options, .{
            .address = address,
            .timeout = timeout,
            .peer_filter = session.options.peer_filter,
            .encryption = tcp_peer.encryption_for(
                session.options.encryption,
                session.torrent.info_hash[0..20].*,
                &session.workspace.peer(index).encryption,
                null,
            ),
            .proxy = session.options.proxy,
        });
        defer connection.close(session.io);
        return serve_connection(.{
            .network = .{ .io = session.io, .stream = connection.stream, .timeout = timeout },
            .ip_filter_lease = connection.filter_lease,
            .frame = &session.workspace.peer(index).frame,
            .layout = session.layout,
            .encryption = connection.channel_encryption(),
        }, source, session.service);
    }
    var transport = try connect_outgoing_utp(session, address, index, timeout);
    defer transport.deinit();
    errdefer abort_best_effort(&transport);
    const duplex = &session.workspace.peer(index).encryption;
    defer duplex.clear();
    const outcome = try tcp_peer.secure_utp(session.io, &transport, .{
        .encryption = tcp_peer.encryption_for(
            session.options.encryption,
            session.torrent.info_hash[0..20].*,
            duplex,
            null,
        ),
        .address = address,
        .timeout = bounded_peer_timeout(session, timeout),
    });
    if (outcome == .retry_plaintext) {
        transport.deinit();
        transport = try connect_outgoing_utp(session, address, index, timeout);
    }
    try serve_connection(.{
        .utp = &transport,
        .utp_timeout = timeout,
        .frame = &session.workspace.peer(index).frame,
        .layout = session.layout,
        .encryption = if (outcome == .encrypted) outcome.encrypted else null,
    }, source, session.service);
    try transport.finish();
}

fn connect_outgoing_utp(
    session: Session,
    address: Io.net.IpAddress,
    index: u8,
    timeout: Io.Timeout,
) !utp.Stream {
    return seed_server.connect_utp(session.io, address, .{
        .timeout = timeout,
        .timeout_ms = session.options.peer_timeout_ms,
        .persistent = session.options.persistent,
        .relay = if (seed.relayed_utp(session.options))
            &session.workspace.peers().multiplexer
        else
            null,
    }, session.workspace.transport(index));
}

fn bounded_peer_timeout(session: Session, timeout: Io.Timeout) Io.Timeout {
    return if (timeout == .none) duration_ms(session.options.peer_timeout_ms) else timeout;
}

fn peer_source(session: Session, index: u8, timeout: Io.Timeout) !Source {
    const mode = if (session.options.live) |live|
        &live.super_seed_mode
    else if (session.dynamic_live) |live|
        &live.super_seed_mode
    else
        null;
    const revision = if (mode) |value| value.current() else 0;
    const requested = if (revision == 0) session.options.super_seeding else revision & 1 != 0;
    const enabled = requested and (if (session.dynamic_live) |live|
        live.verified_complete()
    else
        true);
    return .{
        .super_seed_mode = mode,
        .mode_revision = revision,
        .super_seed = if (enabled and session.layout.piece_count > 1)
            try session.workspace.super_seed_start.controller(
                session.io,
                &session.workspace.super_seed,
            )
        else
            null,
        .super_seed_index = index,
        .rate_scope = if (session.options.live) |live|
            live.rate_scope
        else if (session.dynamic_live) |live| live.rate_scope else null,
        .io = session.io,
        .storage = session.storage,
        .torrent = session.torrent,
        .workspace = session.workspace.peer(index),
        .publication = session.publication,
        .publication_index = index,
        .peer_id = session.peer_id,
        .deadline = if (session.options.persistent)
            null
        else
            timeout.toTimestamp(session.io) orelse return error.InvalidTimeout,
        .operation_timeout_ms = session.options.peer_timeout_ms,
        .monitor = session.options.monitor,
        .available = session.available,
        .dynamic_live = session.dynamic_live,
        .lazy = if (session.options.seed_mode) &session.workspace.lazy else null,
        .verified = &session.workspace.verified,
        .choker = if (session.options.choking != null) &session.workspace.choker else null,
        .upload_requests_max = session.options.upload_requests_max,
        .class_limiter = session.options.class_limiter,
        .hooks = seed.options_hooks(session.options),
        .relay = session.relay,
    };
}

fn serve_tcp(
    session: Session,
    input: struct {
        stream: Io.net.Stream,
        prefix: ?[handshake.prefix_bytes_len]u8 = null,
        filter_lease: ?@import("../net/ip_filter_controller.zig").TcpLease = null,
        slot: ?*mse.duplex.Slot = null,
        origin: ?relay_origins.Origin = null,
    },
    index: u8,
    timeout: Io.Timeout,
) !void {
    defer input.stream.close(session.io);
    defer if (input.filter_lease) |lease| lease.release();
    defer if (input.slot) |slot| slot.release();
    try seed.refuse_banned(session.options, input.stream.socket.address, input.origin);
    const duplex = &session.workspace.peer(index).encryption;
    defer if (input.slot == null) duplex.clear();
    var prefix = input.prefix;
    var encryption: ?*mse.duplex.Duplex = if (input.slot) |slot| &slot.duplex else null;
    if (prefix == null and session.options.encryption.in_policy != .disabled) {
        const hashes = session_hashes(session);
        const incoming = try tcp_peer.accept_incoming(session.io, input.stream, .{
            .settings = session.options.encryption,
            .info_hashes = hashes.slice(),
            .state = duplex,
            .timeout = bounded_peer_timeout(session, timeout),
        });
        prefix = incoming.prefix;
        encryption = incoming.encryption;
    }
    try serve_connection(.{
        .ip_filter_lease = input.filter_lease,
        .network = .{ .io = session.io, .stream = input.stream, .timeout = timeout },
        .handshake_prefix = prefix,
        .frame = &session.workspace.peer(index).frame,
        .layout = session.layout,
        .encryption = encryption,
    }, with_origin(try peer_source(session, index, timeout), input.origin), session.service);
}

const SessionHashes = struct {
    hashes: [2][20]u8,
    length: usize,

    fn slice(self: *const SessionHashes) []const [20]u8 {
        return self.hashes[0..self.length];
    }
};

fn session_hashes(session: Session) SessionHashes {
    var result: SessionHashes = .{ .hashes = undefined, .length = 1 };
    result.hashes[0] = session.torrent.info_hash[0..20].*;
    if (session.torrent.hybrid) |hybrid| {
        result.hashes[1] = hybrid.info_hash;
        result.length = 2;
    }
    return result;
}

fn serve_utp(session: Session, handle: mux.Handle, index: u8, timeout: Io.Timeout) !void {
    var transport = try utp.Stream.from_multiplexer(session.io, handle, .{
        .close_on_eof = true,
        .timeout_ms = session.options.peer_timeout_ms,
        .finish_us = if (session.options.persistent)
            null
        else
            try finish_us_for(session.io, timeout),
    }, session.workspace.transport(index));
    defer transport.deinit();
    errdefer abort_best_effort(&transport);
    try seed.refuse_banned(session.options, transport.address, null);
    const duplex = &session.workspace.peer(index).encryption;
    defer duplex.clear();
    var prefix: ?[handshake.prefix_bytes_len]u8 = null;
    var encryption: ?*mse.duplex.Duplex = null;
    if (session.options.encryption.in_policy != .disabled) {
        const hashes = session_hashes(session);
        const incoming = try tcp_peer.accept_incoming_utp(session.io, &transport, .{
            .settings = session.options.encryption,
            .info_hashes = hashes.slice(),
            .state = duplex,
            .timeout = bounded_peer_timeout(session, timeout),
        });
        prefix = incoming.prefix;
        encryption = incoming.encryption;
    }
    try serve_connection(.{
        .utp = &transport,
        .utp_timeout = timeout,
        .handshake_prefix = prefix,
        .frame = &session.workspace.peer(index).frame,
        .layout = session.layout,
        .encryption = encryption,
    }, try peer_source(session, index, timeout), session.service);
    try transport.finish();
}

fn abort_best_effort(transport: *utp.Stream) void {
    const previous = transport.io.swapCancelProtection(.blocked);
    defer _ = transport.io.swapCancelProtection(previous);
    const finish = Io.Clock.awake.now(transport.io).nanoseconds + 25000000;
    if (finish < 0 or finish > @as(i96, std.math.maxInt(u64)) * 1000) return;
    transport.abort_until(@intCast(@divTrunc(finish, 1000))) catch {};
}

fn serve_connection(
    channel_value: tcp.Channel,
    source: Source,
    template: metadata_service.Service,
) !void {
    seed.track_reset(source);
    return seed.track_finish(source, serve_tracked(channel_value, source, template));
}

fn serve_tracked(
    channel_value: tcp.Channel,
    source: Source,
    template: metadata_service.Service,
) !void {
    var channel = channel_value;
    const advertised = if (source.dynamic_live) |live|
        try availability.capture(live, channel.layout.piece_count, &source.workspace.advertised)
    else
        try availability.copy(.{
            .piece_count = channel.layout.piece_count,
            .available = source.available,
        }, &source.workspace.advertised);
    var guarded = source;
    guarded.available = advertised;
    seed.bind_class(&guarded, channel);
    source.workspace.reset();
    defer source.workspace.deinit();
    var pending: [0]?state.Pending = .{};
    var peer = try state.Peer.init(channel.layout, &source.workspace.available, &pending);
    var service = template;
    service.request_queue_max = seed.advertised_request_queue(guarded, false);
    service.upload_only = seed.local_upload_only(source.dynamic_live);
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    const fast_capable = source.super_seed == null and source.dynamic_live == null and
        source.super_seed_mode == null;
    if (fast_capable) reserved[7] |= 0x04;
    const hello: handshake.Handshake = .{
        .reserved = reserved,
        .info_hash = source.torrent.info_hash[0..20].*,
        .peer_id = source.peer_id,
    };
    const remote = if (source.outgoing_address != null)
        try channel.exchange_handshake_features(hello)
    else if (source.torrent.hybrid) |hybrid|
        try channel.accept_handshake(hello, hybrid.info_hash)
    else
        try channel.exchange_handshake_features(hello);
    if (source.outgoing_address != null and std.mem.eql(u8, &remote.peer_id, &source.peer_id))
        return error.PeerIdMismatch;
    if (seed.super_seed_mode_changed(source)) return;
    if (source.super_seed) |controller| {
        guarded.super_seed_lease = try controller.register(source.io, .{
            .index = source.super_seed_index,
            .peer_id = remote.peer_id,
        });
        guarded.available = if (source.dynamic_live != null) null else source.available;
        @memset(source.workspace.advertised[0..advertised.len], 0);
    }
    defer if (guarded.super_seed_lease) |lease|
        source.super_seed.?.unregister(source.io, lease);
    seed.track_connect(channel, source, remote);
    try seed_relay.register(channel, source, remote);
    defer seed_relay.unregister(source);
    try peer.negotiate_fast(.{ .local = reserved, .remote = remote.reserved });
    channel.fast_enabled = peer.fast_enabled;
    guarded.upload_peer = &peer;
    if (peer.fast_enabled) service.request_queue_max = seed.advertised_request_queue(guarded, true);
    if (peer.fast_enabled) try channel.send(.{ .bitfield = advertised });
    peer.extensions_enabled = handshake.supports_extensions(remote.reserved);
    if (peer.extensions_enabled) {
        const payload = try service.handshake(&source.workspace.metadata_output);
        try channel.send(.{ .extended = .{ .id = 0, .payload = payload } });
    }
    if (!peer.fast_enabled) try channel.send(.{ .bitfield = advertised });
    try seed.send_allowed_fast(channel, &peer, source.torrent.info_hash[0..20].*);
    try serve_requests(channel, &peer, guarded, &service);
}

fn serve_handoff(
    session: Session,
    handed: *seed_handoff.Peer,
    index: u8,
    timeout: Io.Timeout,
) !void {
    defer handed.close(session.io);
    var source = with_origin(try peer_source(session, index, timeout), handed.origin());
    if (handed.outgoing) source.outgoing_address = handed.address;
    source.carried_uploads = &handed.uploads;
    seed.track_adopt(source, handed);
    const channel = handed.channel(session.io, .{
        .frame = &source.workspace.frame,
        .layout = session.layout,
        .timeout = timeout,
        .timeout_ms = session.options.peer_timeout_ms,
    });
    return seed.track_finish(source, serve_handed(channel, source, handed, session.service));
}

fn serve_handed(
    channel_value: tcp.Channel,
    source: Source,
    handed: *const seed_handoff.Peer,
    template: metadata_service.Service,
) !void {
    var channel = channel_value;
    const advertised = if (source.dynamic_live) |live|
        try availability.capture(live, channel.layout.piece_count, &source.workspace.advertised)
    else
        try availability.copy(.{
            .piece_count = channel.layout.piece_count,
            .available = source.available,
        }, &source.workspace.advertised);
    var guarded = source;
    guarded.available = advertised;
    seed.bind_class(&guarded, channel);
    if (seed.super_seed_mode_changed(source)) return;
    if (source.super_seed) |controller| {
        guarded.super_seed_lease = try controller.register(source.io, .{
            .index = source.super_seed_index,
            .peer_id = handed.remote_peer_id,
        });
        guarded.available = if (source.dynamic_live != null) null else source.available;
    }
    defer if (guarded.super_seed_lease) |lease|
        source.super_seed.?.unregister(source.io, lease);
    source.workspace.reset();
    defer source.workspace.deinit();
    var pending: [0]?state.Pending = .{};
    var peer = try handed.adopt(.{
        .layout = channel.layout,
        .available = &source.workspace.available,
        .pending = &pending,
    });
    var service = template;
    service.remote = handed.remote;
    service.request_queue_max = seed.advertised_request_queue(guarded, false);
    if (peer.fast_enabled) service.request_queue_max = seed.advertised_request_queue(guarded, true);
    service.upload_only = seed.local_upload_only(source.dynamic_live);
    channel.fast_enabled = peer.fast_enabled;
    try seed_relay.register(channel, source, handed.remote_handshake());
    defer seed_relay.unregister(source);
    guarded.upload_peer = &peer;
    if (peer.extensions_enabled) {
        const payload = try service.handshake(&source.workspace.metadata_output);
        try channel.send(.{ .extended = .{ .id = 0, .payload = payload } });
        try seed_relay.extension_handshake(source, &service.remote);
    }
    try serve_requests(channel, &peer, guarded, &service);
}

pub fn full_bitfield(count: u32, output: []u8) ![]const u8 {
    const length = count / 8 + @intFromBool(count % 8 != 0);
    if (output.len < length) return error.BufferTooSmall;
    const bits = output[0..length];
    @memset(bits, 0xff);
    const remainder: u3 = @intCast(count % 8);
    if (remainder != 0) bits[bits.len - 1] = ~(@as(u8, 0xff) >> remainder);
    return bits;
}

fn read_verified_piece(
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    index: u32,
    bytes: []u8,
) ![]const u8 {
    const info = try layout_module.info(torrent, index);
    if (bytes.len < info.length_bytes) return error.BufferTooSmall;
    const piece = bytes[0..info.length_bytes];
    if (try storage.read(io, piece, info.storage_offset_bytes) != piece.len) {
        return error.FileLengthMismatch;
    }
    try layout_module.verify(torrent, info, piece);
    return piece;
}

const Verification = struct {
    workspace: *Workspace,
    live: ?*stream_module.Live,
    progress: ?*progress_module.Progress,
    available: ?[]const u8 = null,
};

fn verify_file(
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    options: Verification,
) !void {
    if (options.available) |bits| try availability.validate(torrent.piece_count, bits);
    var verified_bytes: u64 = 0;
    for (0..torrent.piece_count) |index| {
        if (options.available) |bits| {
            if (!availability.has(bits, @intCast(index))) continue;
        }
        const info = try layout_module.info_native(torrent, @intCast(index));
        try v2_piece.verify_storage(
            io,
            storage,
            torrent,
            @intCast(index),
            options.workspace.peer(0).bytes[0..16384],
            std.math.maxInt(i64),
        );
        options.workspace.verified.mark(@intCast(index));
        if (options.live) |live| try live.mark_verified(@intCast(index));
        verified_bytes += info.length_bytes;
        if (options.progress) |progress| progress.set_verified_bytes(verified_bytes);
    }
}

const Source = struct {
    upload_peer: ?*state.Peer = null,
    super_seed_mode: ?*const @import("super_seed.zig").Mode = null,
    mode_revision: u64 = 0,
    super_seed: ?*@import("super_seed.zig").Controller = null,
    super_seed_index: u8 = 0,
    super_seed_lease: ?@import("super_seed.zig").Lease = null,
    outgoing_address: ?Io.net.IpAddress = null,
    publication: ?*pex_publish.Registry = null,
    publication_index: u8 = 0,
    rate_scope: ?transfer_rates.Scope = null,
    class_limiter: ?*class_rates.Limiter = null,
    class_scope: ?class_rates.Scope = null,
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    workspace: *PeerWorkspace,
    peer_id: [20]u8,
    deadline: ?Io.Clock.Timestamp,
    operation_timeout_ms: u32 = 30000,
    available: ?[]const u8 = null,
    dynamic_live: ?*const stream_module.Live = null,
    monitor: ?*monitor_module.Monitor = null,
    lazy: ?*@import("seed_mode.zig").Shared = null,
    verified: ?*@import("seed_mode.zig").Verified = null,
    choker: ?*@import("choker.zig").Shared = null,
    upload_requests_max: u32 = upload_rates.requests_max,
    hooks: peer_hooks.Hooks = .{},
    origin: ?relay_origins.Origin = null,
    relay: ?*seed_relay.Relay = null,
    carried_uploads: ?*const upload_rates.Queue = null,

    pub fn read_piece(self: Source, file_index: usize, piece_index: u32) ![]const u8 {
        try self.check_deadline();
        if (file_index >= self.torrent.files.len) return error.InvalidPieceIndex;
        const file = self.torrent.files[file_index];
        if (piece_index >= file.piece_count) return error.InvalidPieceIndex;
        const index = std.math.add(u32, file.piece_start, piece_index) catch
            return error.InvalidPieceIndex;
        if (!self.has_piece(index)) return error.HashUnavailable;
        const bytes = try read_verified_piece(
            self.io,
            self.storage,
            self.torrent,
            index,
            &self.workspace.bytes,
        );
        try self.check_deadline();
        return bytes;
    }

    pub fn read_piece_hashes(
        self: Source,
        file_index: usize,
        piece_index: u32,
        leaves: []merkle.Hash,
    ) !usize {
        try self.check_deadline();
        if (file_index >= self.torrent.files.len) return error.InvalidPieceIndex;
        const file = self.torrent.files[file_index];
        if (piece_index >= file.piece_count) return error.InvalidPieceIndex;
        const index = std.math.add(u32, file.piece_start, piece_index) catch
            return error.InvalidPieceIndex;
        if (!self.has_piece(index)) return error.HashUnavailable;
        if (self.torrent.piece_length_bytes > tcp.piece_bytes_max)
            return self.read_staged_hashes(index, leaves);
        const count = try verified_storage.read_hashes_native(
            self.io,
            self.storage,
            self.torrent,
            index,
            leaves,
            self.workspace.bytes[0..16384],
            try seed.operation_finish_ms(self.io, self.deadline, self.operation_timeout_ms),
        );
        try self.check_deadline();
        return count;
    }

    fn staged_piece(self: Source, info: layout_module.Piece) !*piece_stage.Stage {
        try self.check_deadline();
        if (!self.has_piece(info.index)) return error.HashUnavailable;
        const wanted = try v2_piece.expected(self.torrent, info.index);
        if (self.workspace.stage_cache == null) {
            self.workspace.stage_cache = try piece_stage.Stage.open(
                self.io,
                &self.workspace.stage_workspace,
            );
        }
        const active = &self.workspace.stage_cache.?;
        if (!active.ready() or !std.meta.eql(active.expected, wanted)) {
            const finish_ms = try seed.operation_finish_ms(
                self.io,
                self.deadline,
                self.operation_timeout_ms,
            );
            const offset_bytes = info.storage_offset_bytes;
            active.load_verified(self.storage, offset_bytes, wanted, finish_ms) catch |err| {
                return if (err == error.MerkleRootMismatch) error.HashMismatch else err;
            };
        }
        try self.check_deadline();
        return active;
    }

    fn read_staged_hashes(self: Source, index: u32, leaves: []merkle.Hash) !usize {
        const bytes = std.mem.sliceAsBytes(leaves);
        if (overlaps(bytes, std.mem.asBytes(&self.workspace.stage_workspace)) or
            overlaps(bytes, std.mem.asBytes(&self.workspace.stage_cache)) or
            overlaps(bytes, self.torrent.source) or
            overlaps(bytes, std.mem.sliceAsBytes(self.torrent.files)) or
            overlaps(bytes, std.mem.sliceAsBytes(self.torrent.path_components)))
            return error.OverlappingBuffers;
        const bounded = leaves[0..@min(leaves.len, piece_stage.blocks_max)];
        errdefer @memset(bounded, @as(merkle.Hash, @splat(0)));
        if (leaves.len > piece_stage.blocks_max) return error.BufferTooSmall;
        const info = try layout_module.info_native(self.torrent, index);
        const count = info.length_bytes / wire.block_bytes_max +
            @intFromBool(info.length_bytes % wire.block_bytes_max != 0);
        if (leaves.len < count) return error.BufferTooSmall;
        const active = try self.staged_piece(info);
        @memset(leaves, @as(merkle.Hash, @splat(0)));
        @memcpy(leaves[0..count], active.workspace.block_hashes[0..count]);
        try self.check_deadline();
        return count;
    }

    fn has_piece(self: Source, index: u32) bool {
        if (index >= self.torrent.piece_count) return false;
        if (self.dynamic_live) |live| {
            const byte = live.verified[index / 8].load(.acquire);
            return byte & (@as(u8, 0x80) >> @as(u3, @intCast(index % 8))) != 0;
        }
        return if (self.available) |bits| availability.has(bits, index) else true;
    }

    fn check_deadline(self: Source) !void {
        if (self.deadline) |limit| {
            if (limit.clock.now(self.io).nanoseconds >= limit.raw.nanoseconds)
                return error.Timeout;
        }
    }
};

fn polling_required(source: Source) bool {
    return source.dynamic_live != null or seed.upload_limited(source) or
        source.super_seed != null or source.super_seed_mode != null or
        source.choker != null or source.relay != null or
        (source.publication != null and !source.torrent.private_torrent);
}

fn serve_requests(
    channel: tcp.Channel,
    peer: *state.Peer,
    source: Source,
    service: *metadata_service.Service,
) !void {
    var uploads = seed.upload_queue(source);
    seed.adopt_uploads(&uploads, source.carried_uploads);
    var publisher: pex_publish.Publisher = .{};
    defer if (source.choker) |choker| choker.disconnect(source.io, source.super_seed_index);
    var receiver = try seed.upload_receiver(channel, source, polling_required(source));
    var announced: seed_receive.Announcement = .{};
    var hash_quota: HashQuota = .{};
    while (true) {
        if (seed.super_seed_mode_changed(source)) return;
        try seed.publish_super_seed(channel, peer, source, .{
            .dont_have_id = service.remote.dont_have_id,
        });
        try seed.exchange_peers(channel, peer, source, service, &publisher);
        try seed.refresh_upload_choke(channel, peer, source);
        if (seed.uploads_idle(peer)) uploads.clear();
        try flush_uploads(channel, source, &uploads);
        if (uploads.gate.waiting) if (receiver) |*active| {
            if (active.buffered_bytes == 0)
                active.last_receive_ns = Io.Clock.awake.now(source.io).nanoseconds;
        };
        try source.check_deadline();
        if (source.dynamic_live != null and source.super_seed == null) try announced.publish(
            source.io,
            channel,
            source.dynamic_live.?,
            source.workspace.advertised[0..channel.layout.bitfield_bytes_len()],
        );
        seed_receive.schedule(&receiver, source.io, seed.connection_wake(.{
            .source = source,
            .peer = peer,
            .service = service,
            .publisher = &publisher,
            .uploads = &uploads,
            .announced_last = announced.sent_last,
        }));
        const active_receiver = if (receiver) |*active| active else null;
        const frame = receive_frame(channel, source, active_receiver) catch |err| {
            if (err == error.EndOfStream) return;
            return err;
        } orelse continue;
        defer if (receiver) |*active| active.release();
        if (channel.fast_enabled and !peer.received_message and frame.len > 4 and
            frame[4] >= 21 and frame[4] <= 23) return error.MissingInitialAvailability;
        if (try serve_hash_request(channel, source, frame, &hash_quota)) continue;
        const message = (try wire.decode_with_options(frame, channel.layout, .{
            .fast_enabled = channel.fast_enabled,
        })).message;
        const event = try peer.receive(message);
        try seed.update_upload_choke(channel, peer, source);
        if (event == .extended) {
            try serve_extension(channel, source, service, event.extended);
        } else try serve_upload_event(channel, source, &uploads, event);
        if (seed.redundant_seed_peer(peer, .{
            .local_upload_only = service.upload_only,
            .remote_upload_only = service.remote.upload_only,
            .message = message,
        })) return;
    }
}

fn serve_extension(
    channel: tcp.Channel,
    source: Source,
    service: *metadata_service.Service,
    message: wire.Extended,
) !void {
    if (seed_relay.extension_message(source, message)) return;
    if (try service.receive(message, .{
        .nodes = &source.workspace.nodes,
        .output = &source.workspace.metadata_output,
    })) |response| try channel.send(.{ .extended = response });
    if (message.id != 0) return;
    seed.track_version(source, &service.remote);
    try seed_relay.extension_handshake(source, &service.remote);
}

fn serve_upload_event(
    channel: tcp.Channel,
    source: Source,
    uploads: *upload_rates.Queue,
    event: state.Event,
) !void {
    if (event == .upload_cancel) _ = uploads.cancel(event.upload_cancel);
    if (source.upload_peer) |peer| try peer.send_upload_rejects(channel);
    if (event != .upload_request) return;
    if (source.dynamic_live != null and source.super_seed == null) try seed_receive.publish_piece(
        channel,
        source.dynamic_live.?,
        source.workspace.advertised[0..channel.layout.bitfield_bytes_len()],
        event.upload_request.piece_index,
    );
    if (seed.upload_limited(source)) {
        try uploads.push(channel.layout, event.upload_request);
    } else try serve_block(channel, source, event.upload_request);
}

fn flush_uploads(channel: tcp.Channel, source: Source, uploads: *upload_rates.Queue) !void {
    if (source.super_seed != null) {
        if (source.workspace.withdrawn_piece) |index| uploads.cancel_piece(index);
    }
    for (0..upload_rates.requests_max) |_| {
        const request = try uploads.take() orelse return;
        try serve_block(channel, source, request);
    }
}

fn receive_frame(
    channel: tcp.Channel,
    source: Source,
    receiver: ?*seed_receive.Receiver,
) !?[]const u8 {
    if (receiver) |active| return active.poll_frame(source.io, channel);
    return try channel.receive_frame();
}

fn serve_block(channel: tcp.Channel, source: Source, request: wire.Request) !void {
    serve_block_unchecked(channel, source, request) catch |err| {
        if (err != error.UploadPieceUnavailable) return err;
        const peer = source.upload_peer orelse return err;
        if (!peer.fast_enabled) return err;
        var ledger = peer.upload_ledger();
        ledger.cancel(request);
        try peer.send_upload_rejects(channel);
    };
}

fn serve_block_unchecked(channel: tcp.Channel, source: Source, request: wire.Request) !void {
    if (source.super_seed != null and source.workspace.withdrawn_piece == request.piece_index)
        return;
    if (source.super_seed != null and
        !availability.has(&source.workspace.advertised, request.piece_index))
        return error.UploadPieceUnavailable;
    const info = try layout_module.info_native(source.torrent, request.piece_index);
    if (!source.has_piece(request.piece_index)) return error.UploadPieceUnavailable;
    const length = try layout_module.upload_length_native(source.torrent, info);
    if (request.length_bytes == 0 or request.length_bytes > wire.block_bytes_max or
        request.begin_bytes >= length or request.length_bytes > length - request.begin_bytes)
        return error.InvalidBlockRange;
    if (!try seed.lazy_servable(source, request.piece_index))
        return error.UploadPieceUnavailable;
    const block = read_upload_block(source, info, request) catch |err|
        return seed.lazy_failure(source, request.piece_index, err);
    try seed.lazy_passed(source, request.piece_index);
    try seed.send_upload(channel, source.upload_peer, .{ .piece = .{
        .piece_index = request.piece_index,
        .begin_bytes = request.begin_bytes,
        .block = block,
    } });
    try seed.record_upload(source, request);
}

fn read_upload_block(
    source: Source,
    info: layout_module.Piece,
    request: wire.Request,
) ![]const u8 {
    if (seed.verified_known(source, info.index)) {
        if (try read_trusted_block(source, info, request)) |block| return block;
    }
    const block = if (source.torrent.piece_length_bytes > tcp.piece_bytes_max)
        try read_staged_block(source, info, request)
    else
        try read_piece_block(source, info, request);
    seed.mark_verified(source, info.index);
    return block;
}

fn read_trusted_block(
    source: Source,
    info: layout_module.Piece,
    request: wire.Request,
) !?[]const u8 {
    const block = source.workspace.bytes[0..request.length_bytes];
    @memset(block, 0);
    if (request.begin_bytes >= info.length_bytes) return block;
    const stored = block[0..@min(block.len, info.length_bytes - request.begin_bytes)];
    const offset = std.math.add(u64, info.storage_offset_bytes, request.begin_bytes) catch
        return error.InvalidRange;
    if (try source.storage.read(source.io, stored, offset) != stored.len)
        return error.FileLengthMismatch;
    if (!seed.source_unchanged(source, offset, stored.len)) return null;
    return block;
}

fn read_piece_block(
    source: Source,
    info: layout_module.Piece,
    request: wire.Request,
) ![]const u8 {
    const bytes = &source.workspace.bytes;
    const piece = try read_verified_piece(
        source.io,
        source.storage,
        source.torrent,
        info.index,
        bytes,
    );
    const end = @as(usize, request.begin_bytes) + request.length_bytes;
    if (end > piece.len) @memset(bytes[piece.len..end], 0);
    return bytes[request.begin_bytes..end];
}

fn read_staged_block(
    source: Source,
    info: layout_module.Piece,
    request: wire.Request,
) ![]const u8 {
    const stage = try source.staged_piece(info);
    const finish_ms = try seed.operation_finish_ms(
        source.io,
        source.deadline,
        source.operation_timeout_ms,
    );
    return stage.read_verified_block(
        request,
        source.workspace.bytes[0..request.length_bytes],
        finish_ms,
    );
}

fn upload_layout_native(torrent: torrent_module.Torrent) !wire.Layout {
    try storage_module.validate_native(torrent);
    var layout = try layout_module.layout_for_native(torrent);
    if (torrent.hybrid != null and torrent.piece_count != 0) {
        const last = try layout_module.info_native(torrent, torrent.piece_count - 1);
        layout.last_piece_length_bytes = try layout_module.upload_length_native(torrent, last);
    }
    return layout;
}

fn upload_layout(torrent: torrent_module.Torrent) !wire.Layout {
    var layout = try layout_module.layout_for(torrent);
    if (torrent.hybrid != null and torrent.piece_count != 0) {
        const last = try layout_module.info(torrent, torrent.piece_count - 1);
        layout.last_piece_length_bytes = try upload_length(torrent, last);
    }
    return layout;
}

fn upload_length(torrent: torrent_module.Torrent, piece: layout_module.Piece) !u32 {
    return layout_module.upload_length(torrent, piece);
}

pub const hash_requests_window_ms = 10_000;

const HashQuota = struct {
    window_start_ms: i64 = 0,
    count: u32 = 0,

    fn admit(self: *HashQuota, now_ms: i64) bool {
        if (self.count == 0 or now_ms - self.window_start_ms >= hash_requests_window_ms) {
            self.window_start_ms = now_ms;
            self.count = 0;
        }
        if (self.count == hash_service.requests_max) return false;
        self.count += 1;
        return true;
    }
};

fn serve_hash_request(
    channel: tcp.Channel,
    source: Source,
    frame: []const u8,
    quota: *HashQuota,
) !bool {
    if (frame.len <= 4 or frame[4] < 21 or frame[4] > 23) return false;
    if (frame[4] != 21) return error.UnexpectedHashResponse;
    const now_ms: i64 = @intCast(Io.Clock.awake.now(source.io).toMilliseconds());
    if (!quota.admit(now_ms)) return error.TooManyPackets;
    const request = (try hash_wire.decode(frame)).request;
    if (disk_hashes_refused(source, request)) {
        const reject = try hash_wire.encode(.{ .reject = request }, &source.workspace.frame);
        try write_raw(channel, reject);
        return true;
    }
    const response = if (source.torrent.piece_length_bytes > tcp.piece_bytes_max)
        try hash_service.respond_native_with_reader(
            source.torrent,
            request,
            &source.workspace.frame,
            source,
            &source.workspace.hash_workspace,
        )
    else
        try hash_service.respond_with_reader(
            source.torrent,
            request,
            &source.workspace.frame,
            source,
        );
    try write_raw(channel, response);
    return true;
}

fn disk_hashes_refused(source: Source, request: hash_wire.Request) bool {
    const peer = source.upload_peer orelse return false;
    if (!peer.local_choking) return false;
    const blocks_per_piece = source.torrent.piece_length_bytes / wire.block_bytes_max;
    if (blocks_per_piece <= 1) return false;
    return request.base_layer < std.math.log2_int(u64, blocks_per_piece);
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const a = @intFromPtr(left.ptr);
    const b = @intFromPtr(right.ptr);
    return if (a <= b) b - a < left.len else a - b < right.len;
}

fn write_raw(channel: tcp.Channel, bytes: []const u8) !void {
    try channel.write_all(bytes);
}

pub const ServeFatal = seed.ServeFatal || error{MerkleRootMismatch};

pub fn serve_scope(err: anyerror) failure_scope.Scope {
    return failure_scope.scope(ServeFatal, err);
}

test "v2 seed: remote peer errors end one connection while local integrity ends seeding" {
    try failure_scope.expect_scopes(ServeFatal, &failure_scope.remote_samples);
    try failure_scope.expect_scopes(ServeFatal, &.{
        error.UploadPieceUnavailable,
        error.InvalidHashRequest,
        error.InvalidHashCount,
        error.UnexpectedHashResponse,
        error.TooManyPackets,
    });
    try std.testing.expectEqual(failure_scope.Scope.transfer, serve_scope(error.HashMismatch));
}

const Fixture = struct {
    hybrid: bool = false,
    source: [512]u8 = undefined,
    nodes: [64]bencode.Node = undefined,
    files: [3]torrent_module.File = undefined,
    paths: [3]bencode.Span = undefined,

    fn init(self: *Fixture) !torrent_module.Torrent {
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi3e11:pieces root32:");
        try writer.writeAll(&(try merkle.root("abc")));
        try writer.writeAll("ee1:bd0:d6:lengthi2e11:pieces root32:");
        try writer.writeAll(&(try merkle.root("de")));
        try writer.writeAll("ee5:emptyd0:d6:lengthi0eeee");
        if (self.hybrid) try writer.writeAll("5:filesl" ++
            "d6:lengthi3e4:pathl1:aee" ++
            "d4:attr1:p6:lengthi16381ee" ++
            "d6:lengthi2e4:pathl1:bee" ++
            "d6:lengthi0e4:pathl5:emptyeee");
        try writer.writeAll("12:meta versioni2e4:name5:suite12:piece lengthi16384e");
        if (self.hybrid) {
            var padded: [16384]u8 = @splat(0);
            @memcpy(padded[0..3], "abc");
            var hashes: [40]u8 = undefined;
            std.crypto.hash.Sha1.hash(&padded, hashes[0..20], .{});
            std.crypto.hash.Sha1.hash("de", hashes[20..40], .{});
            try writer.writeAll("6:pieces40:");
            try writer.writeAll(&hashes);
        }
        try writer.writeAll("e12:piece layersdee");
        return torrent_module.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

fn fixture_path(dir: Io.Dir, output: []u8) ![]const u8 {
    var parent: [files_module.path_bytes_max]u8 = undefined;
    const length = try dir.realPath(std.testing.io, &parent);
    return std.fmt.bufPrint(output, "{s}/source", .{parent[0..length]});
}

fn fixture_source(
    torrent: torrent_module.Torrent,
    workspace: *Workspace,
    storage: files_module.Storage,
) Source {
    workspace.enter_peers(null);
    workspace.peer(0).reset();
    return .{
        .io = std.testing.io,
        .storage = storage,
        .torrent = torrent,
        .workspace = workspace.peer(0),
        .peer_id = @splat(1),
        .deadline = duration_ms(1000).toTimestamp(std.testing.io).?,
    };
}

test "v2 seed: aligned short file requests verify each piece read before sending it" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &workspace.storage);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    const source = fixture_source(torrent, workspace, storage);
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try layout_module.layout_for(torrent),
    };
    const request: wire.Request = .{ .piece_index = 0, .begin_bytes = 1, .length_bytes = 2 };
    try serve_block(channel, source, request);
    const message = (try wire.decode(writer.buffered(), channel.layout)).message;
    try std.testing.expectEqualStrings("bc", message.piece.block);
    try std.testing.expectError(error.InvalidBlockRange, serve_block(channel, source, .{
        .piece_index = 0,
        .begin_bytes = 3,
        .length_bytes = 1,
    }));
    try temporary.dir.writeFile(io, .{ .sub_path = "source/a", .data = "bad" });
    writer = .fixed(&output);
    try std.testing.expectError(error.HashMismatch, serve_block(channel, source, request));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try serve_block(channel, source, .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 2,
    });
    const second = (try wire.decode(writer.buffered(), channel.layout)).message;
    try std.testing.expectEqualStrings("de", second.piece.block);
}

test "v2 seed: leaf hash reads keep served bytes and verified blocks skip rehash until changed" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &workspace.storage);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    const later_ns = Io.Clock.real.now(io).nanoseconds + std.time.ns_per_hour;
    try workspace.verified.reset(torrent.piece_count, .fromNanoseconds(later_ns));
    var source = fixture_source(torrent, workspace, storage);
    source.verified = &workspace.verified;
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try layout_module.layout_for(torrent),
    };
    const request: wire.Request = .{ .piece_index = 0, .begin_bytes = 1, .length_bytes = 2 };
    try serve_block(channel, source, request);
    try std.testing.expect(workspace.verified.has(0) and !workspace.verified.has(1));
    var leaves: [1]merkle.Hash = undefined;
    _ = try source.read_piece_hashes(1, 0, &leaves);
    _ = try source.read_piece(1, 0);
    writer = .fixed(&output);
    try serve_block(channel, source, request);
    const again = (try wire.decode(writer.buffered(), channel.layout)).message;
    try std.testing.expectEqualStrings("bc", again.piece.block);
    try storage.write(io, "xyzXX", 0);
    writer = .fixed(&output);
    try serve_block(channel, source, request);
    const trusted = (try wire.decode(writer.buffered(), channel.layout)).message;
    try std.testing.expectEqualStrings("yz", trusted.piece.block);
    workspace.verified.epoch = .zero;
    writer = .fixed(&output);
    try std.testing.expectError(error.HashMismatch, serve_block(channel, source, request));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try std.testing.expectError(error.HashMismatch, serve_block(channel, source, .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 2,
    }));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try std.testing.expect(!workspace.verified.has(1));
}

test "v2 seed: every file verifies before listening or publishing a bitfield" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try fixture_path(temporary.dir, &path);
    const storage = try storage_module.open(io, torrent, .{ .path = root }, &workspace.storage);
    try storage.write(io, "abcXX", 0);
    storage.close(io);
    var status_bytes: [128]u8 = undefined;
    var status: Io.Writer = .fixed(&status_bytes);
    var progress: progress_module.Progress = .{};
    try std.testing.expectError(error.HashMismatch, serve_with_workspace(io, torrent, .{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = root,
        .status = &status,
        .progress = &progress,
    }, workspace));
    try std.testing.expectEqual(@as(usize, 0), status.buffered().len);
    try std.testing.expectEqual(@as(u64, 3), progress.snapshot().verified_bytes);
}

test "v2 seed: hash reader maps local pieces and reauthenticates disk under deadline" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try fixture_path(temporary.dir, &path);
    const storage = try storage_module.open(io, torrent, .{ .path = root }, &workspace.storage);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var source = fixture_source(torrent, workspace, storage);
    try std.testing.expectEqualStrings("de", try source.read_piece(1, 0));
    try std.testing.expectError(error.InvalidPieceIndex, source.read_piece(1, 1));
    try std.testing.expectError(error.InvalidPieceIndex, source.read_piece(3, 0));
    try storage.write(io, "XX", 3);
    try std.testing.expectError(error.HashMismatch, source.read_piece(1, 0));
    source.deadline.?.raw = source.deadline.?.clock.now(io);
    try std.testing.expectError(error.Timeout, source.read_piece(0, 0));
}

test "v2 seed: hash requests reject unknown roots and exhaust bounded quota" {
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const source = fixture_source(torrent, workspace, undefined);
    var output: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try layout_module.layout_for(torrent),
    };
    var bytes: [hash_wire.header_bytes]u8 = undefined;
    const request = try hash_wire.encode(.{ .request = .{
        .root = @splat(0),
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 0,
    } }, &bytes);
    var quota: HashQuota = .{};
    for (0..hash_service.requests_max) |_| {
        writer = .fixed(&output);
        try std.testing.expect(try serve_hash_request(channel, source, request, &quota));
        try std.testing.expect((try hash_wire.decode(writer.buffered())) == .reject);
    }
    try std.testing.expectError(
        error.TooManyPackets,
        serve_hash_request(channel, source, request, &quota),
    );
    try std.testing.expectEqual(hash_service.requests_max, quota.count);
    quota.window_start_ms -= hash_requests_window_ms;
    writer = .fixed(&output);
    try std.testing.expect(try serve_hash_request(channel, source, request, &quota));
    try std.testing.expectEqual(@as(u32, 1), quota.count);
    try std.testing.expectEqual(failure_scope.Scope.transfer, serve_scope(error.HashMismatch));
    try std.testing.expectEqual(failure_scope.Scope.transfer, serve_scope(error.Canceled));
    try std.testing.expectEqual(failure_scope.Scope.peer, serve_scope(error.TooManyPackets));
}

test "v2 seed: a choked peer gets rejects for disk leaf hashes but keeps piece layer proofs" {
    var fixture: Fixture = .{};
    var torrent = try fixture.init();
    var available: [1]u8 = .{0};
    var pending: [0]?state.Pending = .{};
    var peer = try state.Peer.init(try layout_module.layout_for(torrent), &available, &pending);
    torrent.piece_length_bytes = 4 * wire.block_bytes_max;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = fixture_source(torrent, workspace, undefined);
    const leaves: hash_wire.Request = .{
        .root = @splat(0),
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 0,
    };
    var pieces = leaves;
    pieces.base_layer = 2;
    try std.testing.expect(!disk_hashes_refused(source, leaves));
    source.upload_peer = &peer;
    try std.testing.expect(peer.local_choking);
    try std.testing.expect(disk_hashes_refused(source, leaves));
    try std.testing.expect(!disk_hashes_refused(source, pieces));
    peer.local_choking = false;
    try std.testing.expect(!disk_hashes_refused(source, leaves));
}

test "v2 seed: startup scratch and peers reuse fixed memory with valid metadata service" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const nodes = workspace.begin_startup();
    try std.testing.expectEqual(@as(usize, 65536), nodes.len);
    try std.testing.expectEqual(@intFromPtr(nodes), @intFromPtr(&workspace.scratch));
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const service = try metadata_service.Service.init_v2(
        try info_bytes(torrent),
        torrent.info_hash,
        nodes,
    );
    try std.testing.expectEqualSlices(u8, try info_bytes(torrent), service.source);
    workspace.enter_peers(null);
    try std.testing.expectEqual(@intFromPtr(nodes), @intFromPtr(workspace.peer(0)));
    try std.testing.expect(@intFromPtr(workspace.peer(1)) > @intFromPtr(workspace.peer(0)));
    try std.testing.expectEqual(@as(usize, 2), active_connections_max);
}

fn await_seed(monitor: *monitor_module.Monitor) !Io.net.IpAddress {
    const io = std.testing.io;
    const finish = Io.Clock.awake.now(io).toMilliseconds() + 2000;
    while (Io.Clock.awake.now(io).toMilliseconds() < finish) {
        if (monitor.snapshot().bound_address) |address| {
            return switch (address) {
                .ip4 => .{ .ip4 = .loopback(address.getPort()) },
                .ip6 => .{ .ip6 = .loopback(address.getPort()) },
            };
        }
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

const TestHello = struct {
    legacy: bool = false,
    upgrade: bool = false,
    available: []const u8 = "\xc0",
};

fn test_client(
    address: Io.net.IpAddress,
    torrent: torrent_module.Torrent,
    buffer: []u8,
    options: TestHello,
) !tcp.Channel {
    const io = std.testing.io;
    const connection = try @import("../net/tcp_deadline.zig").connect(
        io,
        address,
        duration_ms(2000).toDeadline(io),
    );
    errdefer connection.close(io);
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = connection, .timeout = duration_ms(2000).toDeadline(io) },
        .frame = buffer,
        .layout = try layout_module.layout_for(torrent),
    };
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    if (options.upgrade) reserved[7] |= 0x10;
    const remote = try channel.exchange_handshake_features(.{
        .reserved = reserved,
        .info_hash = if (options.legacy) torrent.hybrid.?.info_hash else torrent.info_hash[0..20].*,
        .peer_id = @splat(2),
    });
    try std.testing.expect(remote.reserved[7] & 0x10 == 0);
    const hello = try channel.receive();
    try std.testing.expect(hello == .extended and hello.extended.id == 0);
    var nodes: [32]bencode.Node = undefined;
    var extensions: @import("../peer/extension.zig").State = .{};
    try extensions.apply(hello.extended.payload, &nodes);
    try std.testing.expectEqual(@as(u8, if (torrent.private_torrent) 0 else 2), extensions.pex_id);
    const bitfield = try channel.receive();
    try std.testing.expectEqualSlices(u8, options.available, bitfield.bitfield);
    return channel;
}

fn test_metadata(channel: tcp.Channel, torrent: torrent_module.Torrent) !void {
    try channel.send(.{ .extended = .{
        .id = 0,
        .payload = "d1:md11:ut_metadatai7eee",
    } });
    try channel.send(.{ .extended = .{
        .id = metadata_service.local_id,
        .payload = "d8:msg_typei0e5:piecei0ee",
    } });
    const message = try channel.receive();
    try std.testing.expect(message == .extended and message.extended.id == 7);
    var nodes: [32]bencode.Node = undefined;
    const metadata = @import("../peer/metadata.zig");
    const response = try metadata.decode(message.extended.payload, &nodes);
    try std.testing.expectEqualSlices(u8, try info_bytes(torrent), response.data.block);
}

test "v2 seed: two real TCP peers share metadata and serve short final files concurrently" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try fixture_path(temporary.dir, &path);
    const storage = try storage_module.open(io, torrent, .{ .path = root }, &workspace.storage);
    try storage.write(io, "abcde", 0);
    storage.close(io);
    var monitor: monitor_module.Monitor = .{};
    var future = try io.concurrent(serve_with_workspace, .{ io, torrent, Options{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = root,
        .connections_limit = 2,
        .timeout_ms = 3000,
        .monitor = &monitor,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    const address = try await_seed(&monitor);
    {
        var first_buffer: [peer_frame_bytes_max]u8 = undefined;
        const first = try test_client(address, torrent, &first_buffer, .{});
        defer first.network.?.stream.close(io);
        try test_metadata(first, torrent);
        var second_buffer: [peer_frame_bytes_max]u8 = undefined;
        const second = try test_client(address, torrent, &second_buffer, .{});
        defer second.network.?.stream.close(io);
        try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().active_connections);
        try second.send(.interested);
        try std.testing.expect((try second.receive()) == .unchoke);
        try second.send(.{ .request = .{
            .piece_index = 1,
            .begin_bytes = 0,
            .length_bytes = 2,
        } });
        const message = try second.receive();
        try std.testing.expectEqualStrings("de", message.piece.block);
    }
    try future.await(io);
    try std.testing.expectEqual(@as(u64, 2), monitor.snapshot().uploaded_bytes);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
    try std.testing.expect(!monitor.snapshot().listening);
}

test "v2 seed: persistent cancellation joins listener and retains verified live storage" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try fixture_path(temporary.dir, &path);
    const storage = try storage_module.open(io, torrent, .{ .path = root }, &workspace.storage);
    try storage.write(io, "abcde", 0);
    storage.close(io);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var live: stream_module.Live = .{};
    defer live.close(io);
    var future = try io.concurrent(serve_with_workspace, .{ io, torrent, Options{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = root,
        .persistent = true,
        .connections_limit = 0,
        .peer_timeout_ms = 500,
        .monitor = &monitor,
        .progress = &progress,
        .live = &live,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    _ = try await_seed(&monitor);
    try std.testing.expect(live.metadata_ready.load(.acquire));
    try std.testing.expect(live.storage_ready.load(.acquire));
    try std.testing.expectEqual(@as(u8, 0xc0), live.verified[0].load(.acquire));
    try std.testing.expectEqual(@as(u64, 5), progress.snapshot().verified_bytes);
    try std.testing.expectError(error.Canceled, future.cancel(io));
    try std.testing.expect(!monitor.snapshot().listening);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try live.storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
}

test "v2 seed: hybrid padding stays virtual and bounded after dual piece verification" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    var torrent = try fixture.init();
    var bytes: [552]u8 = undefined;
    const first = torrent.source.len;
    @memcpy(bytes[0..first], torrent.source);
    _ = try std.fmt.hexToBytes(
        bytes[first..][0..40],
        "8f68185cd5294a2579316f22dd911acb4a7c18dc6f26623a8698bbb40df488c2f08c4e06fe661446",
    );
    torrent.source = bytes[0 .. first + 40];
    torrent.hybrid = .{
        .info_hash = @splat(0),
        .pieces = .{ .start = @intCast(first), .end = @intCast(first + 40) },
        .length_bytes = 32768,
    };
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &workspace.storage);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    const source = fixture_source(torrent, workspace, storage);
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try upload_layout(torrent),
    };
    try std.testing.expectEqual(@as(u32, 16384), channel.layout.last_piece_length_bytes);
    try serve_block(channel, source, .{ .piece_index = 0, .begin_bytes = 1, .length_bytes = 8 });
    const response = (try wire.decode(writer.buffered(), channel.layout)).message.piece;
    try std.testing.expectEqualStrings("bc\x00\x00\x00\x00\x00\x00", response.block);
    writer = .fixed(&output);
    try serve_block(channel, source, .{ .piece_index = 1, .begin_bytes = 2, .length_bytes = 4 });
    const padded = (try wire.decode(writer.buffered(), channel.layout)).message.piece;
    try std.testing.expectEqualStrings("\x00\x00\x00\x00", padded.block);
    try std.testing.expectError(error.InvalidBlockRange, serve_block(channel, source, .{
        .piece_index = 1,
        .begin_bytes = 16383,
        .length_bytes = 2,
    }));
    try std.testing.expectEqual(@as(u64, 5), workspace.storage.files.total_bytes);
}

fn test_hybrid_clients(
    address: Io.net.IpAddress,
    torrent: torrent_module.Torrent,
    monitor: *monitor_module.Monitor,
) !void {
    const io = std.testing.io;
    var first_buffer: [peer_frame_bytes_max]u8 = undefined;
    const first = try test_client(address, torrent, &first_buffer, .{
        .legacy = true,
        .upgrade = true,
    });
    defer first.network.?.stream.close(io);
    try test_metadata(first, torrent);
    var second_buffer: [peer_frame_bytes_max]u8 = undefined;
    const second = try test_client(address, torrent, &second_buffer, .{});
    defer second.network.?.stream.close(io);
    try test_metadata(second, torrent);
    try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().active_connections);
    try first.send(.interested);
    try std.testing.expect((try first.receive()) == .unchoke);
    try first.send(.{ .request = .{ .piece_index = 0, .begin_bytes = 1, .length_bytes = 8 } });
    const padded = (try first.receive()).piece;
    try std.testing.expectEqualStrings("bc\x00\x00\x00\x00\x00\x00", padded.block);
    try second.send(.interested);
    try std.testing.expect((try second.receive()) == .unchoke);
    try second.send(.{ .request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 2 } });
    const actual = (try second.receive()).piece;
    try std.testing.expectEqualStrings("de", actual.block);
}

test "v2 seed: hybrid SHA1 and SHA256 peers share port metadata and virtual padding" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{ .hybrid = true };
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try fixture_path(temporary.dir, &path);
    const storage = try storage_module.open(io, torrent, .{ .path = root }, &workspace.storage);
    try storage.write(io, "abcde", 0);
    storage.close(io);
    var monitor: monitor_module.Monitor = .{};
    var future = try io.concurrent(serve_with_workspace, .{ io, torrent, Options{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = root,
        .connections_limit = 2,
        .timeout_ms = 3000,
        .monitor = &monitor,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    try test_hybrid_clients(try await_seed(&monitor), torrent, &monitor);
    try future.await(io);
    try std.testing.expectEqual(@as(u64, 10), monitor.snapshot().uploaded_bytes);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
    try std.testing.expect(!monitor.snapshot().listening);
    try std.testing.expectEqual(@as(u64, 5), workspace.storage.files.total_bytes);
}

test "v2 seed: forged hybrid SHA1 identity fails before storage or listener" {
    var fixture: Fixture = .{ .hybrid = true };
    var torrent = try fixture.init();
    torrent.hybrid.?.info_hash[19] ^= 1;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var output: [128]u8 = undefined;
    var status: Io.Writer = .fixed(&output);
    try std.testing.expectError(error.HashMismatch, serve_with_workspace(std.testing.io, torrent, .{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = "nonexistent-hybrid-seed-source",
        .status = &status,
        .monitor = &monitor,
    }, workspace));
    try std.testing.expectEqual(@as(usize, 0), status.buffered().len);
    try std.testing.expect(!monitor.snapshot().listening);
}

fn test_rejected_client(
    address: Io.net.IpAddress,
    torrent: torrent_module.Torrent,
    silent: bool,
) !void {
    const io = std.testing.io;
    const connection = try @import("../net/tcp_deadline.zig").connect(
        io,
        address,
        duration_ms(2000).toDeadline(io),
    );
    defer connection.close(io);
    var frame: [128]u8 = undefined;
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = connection, .timeout = duration_ms(2000).toDeadline(io) },
        .frame = &frame,
        .layout = try upload_layout(torrent),
    };
    if (silent) {
        try std.testing.expectError(error.EndOfStream, channel.receive());
    } else {
        try std.testing.expectError(error.EndOfStream, channel.exchange_handshake(.{
            .info_hash = @splat(0),
            .peer_id = @splat(3),
        }));
    }
}

test "v2 seed: persistent hybrid rejects unknown hash and silent handshake then cancels cleanly" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{ .hybrid = true };
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try fixture_path(temporary.dir, &path);
    const storage = try storage_module.open(io, torrent, .{ .path = root }, &workspace.storage);
    try storage.write(io, "abcde", 0);
    storage.close(io);
    var monitor: monitor_module.Monitor = .{};
    var future = try io.concurrent(serve_with_workspace, .{ io, torrent, Options{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = root,
        .persistent = true,
        .connections_limit = 0,
        .peer_timeout_ms = 100,
        .monitor = &monitor,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    const address = try await_seed(&monitor);
    try test_rejected_client(address, torrent, false);
    try test_rejected_client(address, torrent, true);
    try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().peer_errors);
    {
        var frame: [peer_frame_bytes_max]u8 = undefined;
        const channel = try test_client(address, torrent, &frame, .{ .legacy = true });
        defer channel.network.?.stream.close(io);
        try test_metadata(channel, torrent);
    }
    try std.testing.expectError(error.Canceled, future.cancel(io));
    try std.testing.expect(!monitor.snapshot().listening);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
}

test "v2 seed: existing discovery identity accepts only SHA256 prefix or hybrid SHA1" {
    var fixture: Fixture = .{};
    var torrent = try fixture.init();
    try validate_discovery_hash(torrent, torrent.info_hash[0..20].*);
    var wrong = torrent.info_hash[0..20].*;
    wrong[0] ^= 1;
    try std.testing.expectError(error.InfoHashMismatch, validate_discovery_hash(torrent, wrong));
    torrent.hybrid = .{ .info_hash = @splat(0x17), .pieces = .{}, .length_bytes = 0 };
    try validate_discovery_hash(torrent, @splat(0x17));
    try validate_discovery_hash(torrent, torrent.info_hash[0..20].*);
}

test "v2 seed: existing namespace mismatch fails before storage access or listening" {
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var invalid_storage: files_module.Workspace = .{};
    var monitor: monitor_module.Monitor = .{};
    var wrong = torrent.info_hash[0..20].*;
    wrong[19] ^= 1;
    const io = std.testing.io;
    const storage: files_module.Storage = .{ .multi = &invalid_storage };
    try std.testing.expectError(error.InfoHashMismatch, serve_existing(io, torrent, storage, .{
        .options = .{ .address = .{ .ip4 = .loopback(0) }, .source_path = "", .monitor = &monitor },
        .peer_id = @splat(3),
        .catalog = .{},
        .discovery_info_hash = wrong,
        .verify_existing = true,
    }, workspace));
    try std.testing.expect(!monitor.snapshot().listening);
}

test "v2 seed: borrowed storage serves two peers without resetting transfer counters" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var storage_workspace: storage_module.Workspace = undefined;
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &storage_workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var progress: progress_module.Progress = .{};
    progress.metadata(5, 2);
    progress.written(5);
    var monitor: monitor_module.Monitor = .{};
    try monitor.sent(io, 17);
    try monitor.received(io, 5);
    var future = try io.concurrent(serve_existing, .{ io, torrent, storage, ExistingOptions{
        .options = .{
            .address = .{ .ip4 = .loopback(0) },
            .source_path = "",
            .connections_limit = 2,
            .monitor = &monitor,
            .progress = &progress,
        },
        .peer_id = @splat(3),
        .catalog = .{},
        .discovery_info_hash = torrent.info_hash[0..20].*,
        .downloaded_bytes = &monitor.received_bytes,
        .verify_existing = true,
        .key = 9,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    const address = try await_seed(&monitor);
    var first_buffer: [peer_frame_bytes_max]u8 = undefined;
    var second_buffer: [peer_frame_bytes_max]u8 = undefined;
    const first = try test_client(address, torrent, &first_buffer, .{});
    defer first.network.?.stream.close(io);
    const second = try test_client(address, torrent, &second_buffer, .{});
    defer second.network.?.stream.close(io);
    try test_metadata(first, torrent);
    try test_metadata(second, torrent);
    try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().active_connections);
    try first.send(.interested);
    try std.testing.expect((try first.receive()) == .unchoke);
    try first.send(.{ .request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 2 } });
    try std.testing.expectEqualStrings("de", (try first.receive()).piece.block);
    const counters = progress.snapshot();
    try std.testing.expectEqual(@as(u64, 5), counters.written_bytes);
    try std.testing.expectEqual(@as(u64, 5), counters.verified_bytes);
    try std.testing.expectEqual(@as(u64, 5), monitor.snapshot().received_bytes);
    try await_existing_upload(&monitor, 19);
    _ = future.cancel(io) catch {};
    try storage.validate_lengths(io);
    try std.testing.expect(!monitor.snapshot().listening);
}

test "v2 seed: borrowed resume detects corruption without changing prior progress" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var storage_workspace: storage_module.Workspace = undefined;
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &storage_workspace);
    defer storage.close(io);
    try storage.write(io, "abXde", 0);
    var progress: progress_module.Progress = .{};
    progress.metadata(5, 2);
    progress.written(5);
    var monitor: monitor_module.Monitor = .{};
    try std.testing.expectError(error.HashMismatch, serve_existing(io, torrent, storage, .{
        .options = .{
            .address = .{ .ip4 = .loopback(0) },
            .source_path = "",
            .monitor = &monitor,
            .progress = &progress,
        },
        .peer_id = @splat(3),
        .catalog = .{},
        .discovery_info_hash = torrent.info_hash[0..20].*,
        .verify_existing = true,
    }, workspace));
    try std.testing.expect(!monitor.snapshot().listening);
    try std.testing.expectEqual(@as(u64, 5), progress.snapshot().written_bytes);
    try std.testing.expectEqual(@as(u64, 5), progress.snapshot().verified_bytes);
    try storage.validate_lengths(io);
}

fn await_existing_upload(monitor: *monitor_module.Monitor, bytes: u64) !void {
    const io = std.testing.io;
    const deadline = Io.Clock.awake.now(io).toMilliseconds() + 5000;
    while (monitor.snapshot().uploaded_bytes != bytes) {
        if (Io.Clock.awake.now(io).toMilliseconds() >= deadline) return error.Timeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
}

test "v2 seed: borrowed hybrid storage serves SHA1 and SHA256 peers on one listener" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{ .hybrid = true };
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var storage_workspace: storage_module.Workspace = undefined;
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &storage_workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var monitor: monitor_module.Monitor = .{};
    var future = try io.concurrent(serve_existing, .{ io, torrent, storage, ExistingOptions{
        .options = .{
            .address = .{ .ip4 = .loopback(0) },
            .source_path = "",
            .monitor = &monitor,
            .connections_limit = 2,
        },
        .peer_id = @splat(3),
        .catalog = .{},
        .discovery_info_hash = torrent.hybrid.?.info_hash,
        .verify_existing = true,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    try test_hybrid_clients(try await_seed(&monitor), torrent, &monitor);
    try future.await(io);
    try std.testing.expectEqual(@as(u64, 10), monitor.snapshot().uploaded_bytes);
    try std.testing.expect(!monitor.snapshot().listening);
    try storage.validate_lengths(io);
}

const DualTracker = struct {
    socket: Io.net.Socket,
    hashes: [2][20]u8,
    seen: [2]std.atomic.Value(u32) = .{ .init(0), .init(0) },

    fn serve(self: *DualTracker, io: Io) !void {
        var bytes: [512]u8 = undefined;
        while (self.seen[0].load(.acquire) == 0 or self.seen[1].load(.acquire) == 0) {
            const request = try self.socket.receiveTimeout(io, &bytes, duration_ms(4000));
            if (request.data.len == 16) {
                var response: [16]u8 = @splat(0);
                @memcpy(response[4..8], request.data[12..16]);
                std.mem.writeInt(u64, response[8..16], 77, .big);
                try self.socket.send(io, &request.from, &response);
                continue;
            }
            if (request.data.len < 98) return error.TestUnexpectedPacket;
            try self.answer(io, request.from, request.data);
        }
    }

    fn answer(self: *DualTracker, io: Io, from: Io.net.IpAddress, data: []const u8) !void {
        const index: usize = for (self.hashes, 0..) |hash, position| {
            if (std.mem.eql(u8, data[16..36], &hash)) break position;
        } else return error.TestUnexpectedHash;
        _ = self.seen[index].fetchAdd(1, .acq_rel);
        var response: [20]u8 = @splat(0);
        std.mem.writeInt(u32, response[0..4], 1, .big);
        @memcpy(response[4..8], data[12..16]);
        std.mem.writeInt(u32, response[8..12], 1800, .big);
        try self.socket.send(io, &from, &response);
    }
};

fn test_dual_announce(discovery_v1: bool) !void {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{ .hybrid = true };
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var storage_workspace: storage_module.Workspace = undefined;
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &storage_workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var tracker: DualTracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(
            io,
            .{ .mode = .dgram, .protocol = .udp },
        ),
        .hashes = .{ torrent.info_hash[0..20].*, torrent.hybrid.?.info_hash },
    };
    defer tracker.socket.close(io);
    var url: [64]u8 = undefined;
    var catalog: tracker_tiers.Catalog = .{ .len = 1 };
    catalog.entries[0] = .{ .tier = 0, .url = try std.fmt.bufPrint(
        &url,
        "udp://127.0.0.1:{d}",
        .{tracker.socket.address.getPort()},
    ) };
    var remote = try io.concurrent(DualTracker.serve, .{ &tracker, io });
    defer _ = remote.cancel(io) catch {};
    var monitor: monitor_module.Monitor = .{};
    var future = try io.concurrent(serve_existing, .{ io, torrent, storage, ExistingOptions{
        .options = .{
            .address = .{ .ip4 = .loopback(0) },
            .source_path = "",
            .monitor = &monitor,
            .persistent = true,
            .connections_limit = 0,
            .announce_trackers = true,
        },
        .peer_id = @splat(3),
        .catalog = catalog,
        .discovery_info_hash = tracker.hashes[@intFromBool(discovery_v1)],
        .verify_existing = true,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    try remote.await(io);
    try std.testing.expect(tracker.seen[0].load(.acquire) >= 1);
    try std.testing.expect(tracker.seen[1].load(.acquire) >= 1);
    try std.testing.expectError(error.Canceled, future.cancel(io));
}

test "v2 seed: hybrid seed announces the truncated v2 and the v1 swarm to trackers" {
    try test_dual_announce(false);
    try test_dual_announce(true);
}

const LargeFixture = struct {
    source: [1024]u8 = undefined,
    nodes: [128]bencode.Node = undefined,
    files: [3]torrent_module.File = undefined,
    paths: [3]bencode.Span = undefined,
    piece_length_bytes: u32,
    hybrid: bool = false,

    fn init(self: *LargeFixture, io: Io, file: Io.File) !torrent_module.Torrent {
        const real_length = self.piece_length_bytes - 49152;
        const first = try write_large_part(io, file, .{
            .offset = 0,
            .length = real_length,
            .padding = 49152,
        });
        const last = try write_large_part(io, file, .{
            .offset = real_length,
            .length = 32769,
        });
        var writer: Io.Writer = .fixed(&self.source);
        const file_prefix = "d4:infod9:file treed1:ad0:d6:lengthi{d}e11:pieces root32:";
        try writer.print(file_prefix, .{real_length});
        try writer.writeAll(&first.root);
        try writer.writeAll("ee1:cd0:d6:lengthi32769e11:pieces root32:");
        try writer.writeAll(&last.root);
        try writer.writeAll("ee5:emptyd0:d6:lengthi0eeee");
        if (self.hybrid) try writer.print("5:filesl" ++
            "d6:lengthi{d}e4:pathl1:aee" ++
            "d4:attr1:p6:lengthi49152ee" ++
            "d6:lengthi32769e4:pathl1:cee" ++
            "d6:lengthi0e4:pathl5:emptyeee", .{real_length});
        const info_suffix = "12:meta versioni2e4:name5:suite12:piece lengthi{d}e";
        try writer.print(info_suffix, .{self.piece_length_bytes});
        if (self.hybrid) {
            try writer.writeAll("6:pieces40:");
            try writer.writeAll(&first.sha1);
            try writer.writeAll(&last.sha1);
        }
        try writer.writeAll("e12:piece layersdee");
        return torrent_module.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

const LargePart = struct { offset: u64, length: u32, padding: u32 = 0 };
const LargeHashes = struct { root: merkle.Hash, sha1: [20]u8 };

fn write_large_part(io: Io, file: Io.File, options: LargePart) !LargeHashes {
    var bytes: [wire.block_bytes_max]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @intCast(index % 251);
    var builder = try merkle.Builder.init(options.length);
    var sha1 = std.crypto.hash.Sha1.init(.{});
    var offset: u32 = 0;
    while (offset < options.length) {
        const count = @min(bytes.len, options.length - offset);
        try file.writePositionalAll(io, bytes[0..count], options.offset + offset);
        try builder.update(bytes[0..count]);
        sha1.update(bytes[0..count]);
        offset += @intCast(count);
    }
    const root = try builder.finish();
    @memset(&bytes, 0);
    var padding = options.padding;
    while (padding != 0) {
        const count = @min(padding, bytes.len);
        sha1.update(bytes[0..count]);
        padding -= @intCast(count);
    }
    var hash: [20]u8 = undefined;
    sha1.final(&hash);
    return .{ .root = root, .sha1 = hash };
}

fn large_source(torrent: torrent_module.Torrent, workspace: *Workspace, file: Io.File) Source {
    var source = fixture_source(torrent, workspace, .{ .single = file });
    source.deadline = duration_ms(30000).toTimestamp(std.testing.io).?;
    return source;
}

fn test_large_blocks(source: Source) !void {
    var output: [wire.block_bytes_max + 13]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var monitor: monitor_module.Monitor = .{};
    var effective = source;
    effective.monitor = &monitor;
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try upload_layout_native(source.torrent),
    };
    const request: wire.Request = .{ .piece_index = 0, .begin_bytes = 19, .length_bytes = 20 };
    try serve_block(channel, effective, request);
    const first = (try wire.decode(writer.buffered(), channel.layout)).message.piece.block;
    for (first, 19..) |byte, index| try std.testing.expectEqual(@as(u8, @intCast(index)), byte);
    const real_length = (try layout_module.info_native(source.torrent, 0)).length_bytes;
    writer = .fixed(&output);
    const begins = real_length - 1;
    try serve_block(channel, effective, .{
        .piece_index = 0,
        .begin_bytes = begins,
        .length_bytes = if (source.torrent.hybrid != null) 8 else 1,
    });
    const tail = (try wire.decode(writer.buffered(), channel.layout)).message.piece.block;
    const expected_byte: u8 = @intCast(((begins % wire.block_bytes_max) % 251));
    try std.testing.expectEqual(expected_byte, tail[0]);
    if (tail.len > 1) try std.testing.expect(std.mem.allEqual(u8, tail[1..], 0));
    writer = .fixed(&output);
    try serve_block(channel, effective, .{
        .piece_index = 1,
        .begin_bytes = 32768,
        .length_bytes = 1,
    });
    const final = (try wire.decode(writer.buffered(), channel.layout)).message.piece.block;
    try std.testing.expectEqualSlices(u8, &.{0}, final);
    const uploaded: u64 = 21 + if (source.torrent.hybrid != null) @as(u64, 8) else 1;
    try std.testing.expectEqual(uploaded, monitor.snapshot().uploaded_bytes);
}

fn test_large_proofs(source: Source) !void {
    var output: [hash_wire.frame_bytes_max]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try upload_layout_native(source.torrent),
    };
    var requests: HashQuota = .{};
    const file = source.torrent.files[0];
    const root: merkle.Hash = source.torrent.source[file.pieces_root.?.start..][0..32].*;
    const height = try merkle.piece_height(source.torrent.piece_length_bytes);
    var frame: [hash_wire.header_bytes]u8 = undefined;
    const request = try hash_wire.encode(.{ .request = .{
        .root = root,
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = height - 1,
    } }, &frame);
    try std.testing.expect(try serve_hash_request(channel, source, request, &requests));
    const response = (try hash_wire.decode(writer.buffered())).hashes;
    try hash_wire.verify(response, .{ .length_bytes = file.length_bytes, .pieces_root = root });
    try std.testing.expectEqual(@as(u32, 1), requests.count);
}

test "v2 seed: native four and sixty four MiB pieces serve payload padding and lower proofs" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    for ([_]u32{ 4 * 1024 * 1024, layout_module.native_piece_bytes_max }) |length| {
        for ([_]bool{ false, true }) |hybrid| {
            var fixture: LargeFixture = .{ .piece_length_bytes = length, .hybrid = hybrid };
            const torrent = try fixture.init(io, file);
            const source = large_source(torrent, workspace, file);
            defer source.workspace.deinit();
            try verify_file(io, source.storage, torrent, .{
                .workspace = workspace,
                .live = null,
                .progress = null,
            });
            try test_large_blocks(source);
            try test_large_proofs(source);
            try std.testing.expectError(error.PieceTooLarge, upload_layout(torrent));
        }
    }
}

fn test_large_cache(source: Source, file: Io.File) !void {
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try upload_layout_native(source.torrent),
    };
    const first: wire.Request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    const last: wire.Request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 3 };
    try serve_block(channel, source, first);
    try std.testing.expectError(error.OverlappingBuffers, source.read_piece_hashes(
        0,
        0,
        &source.workspace.stage_workspace.block_hashes,
    ));
    try std.testing.expect(source.workspace.stage_cache.?.ready());
    try file.writePositionalAll(source.io, "X", 0);
    try test_large_proofs(source);
    writer = .fixed(&output);
    try serve_block(channel, source, first);
    const cached = (try wire.decode(writer.buffered(), channel.layout)).message.piece.block;
    try std.testing.expectEqualSlices(u8, &.{ 0, 1, 2 }, cached);
    writer = .fixed(&output);
    try serve_block(channel, source, last);
    try std.testing.expectError(error.HashMismatch, test_large_proofs(source));
    writer = .fixed(&output);
    try std.testing.expectError(error.HashMismatch, serve_block(channel, source, first));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try file.writePositionalAll(source.io, &.{0}, 0);
    try serve_block(channel, source, first);
    const cache = &source.workspace.stage_cache.?;
    try cache.file.?.writePositionalAll(source.io, "X", 1);
    writer = .fixed(&output);
    try std.testing.expectError(error.StageIntegrityMismatch, serve_block(channel, source, first));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try std.testing.expect(!cache.ready());
    try serve_block(channel, source, last);
    var expired = source;
    expired.deadline.?.raw = expired.deadline.?.clock.now(source.io);
    writer = .fixed(&output);
    try std.testing.expectError(error.Timeout, serve_block(channel, expired, last));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    var invalid = last;
    invalid.length_bytes = wire.block_bytes_max + 1;
    try std.testing.expectError(error.InvalidBlockRange, serve_block(channel, source, invalid));
}

test "v2 seed: native caches retain authenticated bytes and reject corruption after eviction" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: LargeFixture = .{ .piece_length_bytes = 4 * 1024 * 1024, .hybrid = true };
    const torrent = try fixture.init(io, file);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const source = large_source(torrent, workspace, file);
    defer source.workspace.deinit();
    try test_large_cache(source, file);
}

const LargeStack = struct {
    source: Source,
    failure: ?anyerror = null,

    fn run(self: *LargeStack) void {
        defer self.source.workspace.deinit();
        self.execute() catch |err| {
            self.failure = err;
        };
    }

    fn execute(self: *LargeStack) !void {
        try test_large_blocks(self.source);
        try test_large_proofs(self.source);
    }
};

test "v2 seed: native data and lower proofs fit an actual 256 KiB worker stack" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: LargeFixture = .{
        .piece_length_bytes = layout_module.native_piece_bytes_max,
        .hybrid = true,
    };
    const torrent = try fixture.init(io, file);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var task: LargeStack = .{ .source = large_source(torrent, workspace, file) };
    const thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, LargeStack.run, .{&task});
    thread.join();
    if (task.failure) |failure| return failure;
    try std.testing.expect(task.source.workspace.stage_cache == null);
}

fn test_native_connection(source: Source, workspace: *Workspace, canceled: bool) !void {
    const io = source.io;
    const service = try create_metadata_service(source.torrent, workspace.begin_startup());
    workspace.enter_peers(null);
    var server = seed_server.Server{ .transport = .{
        .tcp = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}),
    } };
    defer server.stop(io) catch {};
    const address = try server.address(io);
    var monitor: monitor_module.Monitor = .{};
    const session: Session = .{
        .io = io,
        .storage = source.storage,
        .torrent = source.torrent,
        .workspace = workspace,
        .options = .{
            .address = address,
            .source_path = "",
            .monitor = &monitor,
        },
        .service = service,
        .layout = try upload_layout_native(source.torrent),
        .peer_id = source.peer_id,
        .timeout = duration_ms(30000).toDeadline(io),
    };
    var future = try io.concurrent(serve_clients, .{ session, &server });
    defer _ = future.cancel(io) catch {};
    const connect = @import("../net/tcp_deadline.zig");
    const stream = try connect.connect(io, address, session.timeout);
    var closed = false;
    defer if (!closed) stream.close(io);
    var frame: [peer_frame_bytes_max]u8 = undefined;
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = stream, .timeout = duration_ms(30000).toDeadline(io) },
        .frame = &frame,
        .layout = session.layout,
    };
    try channel.exchange_handshake(.{
        .info_hash = source.torrent.info_hash[0..20].*,
        .peer_id = @splat(2),
    });
    try std.testing.expectEqualSlices(u8, "\xc0", (try channel.receive()).bitfield);
    try channel.send(.interested);
    try std.testing.expect((try channel.receive()) == .unchoke);
    try channel.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    try std.testing.expectEqualSlices(u8, &.{ 0, 1, 2 }, (try channel.receive()).piece.block);
    if (canceled) {
        try std.testing.expectError(error.Canceled, future.cancel(io));
    } else {
        stream.close(io);
        closed = true;
        try future.await(io);
    }
    try std.testing.expect(workspace.peer(0).stage_cache == null);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
}

test "v2 seed: native TCP EOF and cancellation close the private Stage before joining" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: LargeFixture = .{ .piece_length_bytes = 4 * 1024 * 1024, .hybrid = true };
    const torrent = try fixture.init(io, file);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    for ([_]bool{ false, true }) |canceled| {
        const source = large_source(torrent, workspace, file);
        try test_native_connection(source, workspace, canceled);
    }
}

test "v2 seed: native wrong SHA1 prevents bit publication despite valid Merkle content" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: LargeFixture = .{ .piece_length_bytes = 4 * 1024 * 1024, .hybrid = true };
    const torrent = try fixture.init(io, file);
    fixture.source[torrent.hybrid.?.pieces.start] ^= 1;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const source = large_source(torrent, workspace, file);
    defer source.workspace.deinit();
    var progress: progress_module.Progress = .{};
    var live: stream_module.Live = .{};
    try std.testing.expectError(error.HashMismatch, verify_file(io, source.storage, torrent, .{
        .workspace = workspace,
        .live = &live,
        .progress = &progress,
    }));
    try std.testing.expectEqual(@as(u8, 0), live.verified[0].load(.acquire));
    try std.testing.expectEqual(@as(u64, 0), progress.snapshot().verified_bytes);
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try upload_layout_native(torrent),
    };
    try std.testing.expectError(error.HashMismatch, serve_block(channel, source, .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    }));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
}

const UtpSeedFixture = struct {
    const ServeResult = @typeInfo(@TypeOf(serve_with_workspace)).@"fn".return_type.?;
    const Runtime = @import("../io/runtime.zig").Runtime;
    runtime: *Runtime = undefined,
    fixture: LargeFixture = .{ .piece_length_bytes = 4 * 1024 * 1024 },
    torrent: torrent_module.Torrent = undefined,
    workspace: *Workspace = undefined,
    transports: *[3]utp.Workspace = undefined,
    temporary: std.testing.TmpDir = undefined,
    combined: Io.File = undefined,
    path: [files_module.path_bytes_max]u8 = undefined,
    monitor: monitor_module.Monitor = .{},
    live: stream_module.Live = .{},
    progress: progress_module.Progress = .{},
    listen_address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    task: ?Io.Future(ServeResult) = null,

    fn start(self: *UtpSeedFixture, hybrid: bool) !Io.net.IpAddress {
        const io = std.testing.io;
        self.runtime = try std.testing.allocator.create(Runtime);
        errdefer std.testing.allocator.destroy(self.runtime);
        try self.runtime.init();
        errdefer self.runtime.deinit();
        const runtime_io = self.runtime.io();
        self.workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.transports = try std.testing.allocator.create([3]utp.Workspace);
        errdefer std.testing.allocator.destroy(self.transports);
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.combined = try self.temporary.dir.createFile(io, "combined", .{ .read = true });
        errdefer self.combined.close(io);
        self.fixture.hybrid = hybrid;
        self.torrent = try self.fixture.init(io, self.combined);
        const path = try fixture_path(self.temporary.dir, &self.path);
        try prepare_utp_fixture(self.torrent, path, self.workspace, self.combined);
        errdefer self.live.close(io);
        self.task = try runtime_io.concurrent(serve_with_workspace, .{
            runtime_io,     self.torrent,
            Options{
                .transport = .utp,
                .address = self.listen_address,
                .source_path = path,
                .persistent = true,
                .connections_limit = 0,
                .peer_timeout_ms = 1000,
                .monitor = &self.monitor,
                .live = &self.live,
                .progress = &self.progress,
            },
            self.workspace,
        });
        errdefer {
            if (self.task) |*task| _ = task.cancel(runtime_io) catch {};
        }
        return await_seed(&self.monitor);
    }

    fn deinit(self: *UtpSeedFixture) void {
        const io = std.testing.io;
        if (self.task) |*task| _ = task.cancel(self.runtime.io()) catch {};
        self.live.close(io);
        self.combined.close(io);
        self.temporary.cleanup();
        std.testing.allocator.destroy(self.transports);
        std.testing.allocator.destroy(self.workspace);
        self.runtime.deinit();
        std.testing.allocator.destroy(self.runtime);
    }

    fn stop(self: *UtpSeedFixture, address: Io.net.IpAddress) !void {
        const io = std.testing.io;
        try std.testing.expectError(error.Canceled, self.task.?.cancel(self.runtime.io()));
        self.task = null;
        const snapshot = self.monitor.snapshot();
        try std.testing.expect(!snapshot.listening);
        try std.testing.expectEqual(@as(u32, 0), snapshot.active_connections);
        for (0..active_connections_max) |index| {
            try std.testing.expect(self.workspace.peer(index).stage_cache == null);
        }
        const rebound = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
        rebound.close(io);
        var bytes: [3]u8 = undefined;
        try std.testing.expectEqual(@as(usize, 3), try self.live.storage.read(io, &bytes, 0));
        try std.testing.expectEqualSlices(u8, &.{ 0, 1, 2 }, &bytes);
        const verified = self.progress.snapshot().verified_bytes;
        try std.testing.expectEqual(self.torrent.length_bytes, verified);
    }
};

fn prepare_utp_fixture(
    torrent: torrent_module.Torrent,
    path: []const u8,
    workspace: *Workspace,
    file: Io.File,
) !void {
    const io = std.testing.io;
    const storage = try storage_module.open_native(io, torrent, .{
        .path = path,
    }, &workspace.storage);
    defer storage.close(io);
    try copy_utp_fixture(file, storage, torrent.length_bytes);
}

fn copy_utp_fixture(file: Io.File, storage: files_module.Storage, length: u64) !void {
    const io = std.testing.io;
    var bytes: [16384]u8 = undefined;
    var offset: u64 = 0;
    while (offset < length) {
        const count = @min(bytes.len, length - offset);
        try std.testing.expectEqual(count, try file.readPositionalAll(io, bytes[0..count], offset));
        try storage.write(io, bytes[0..count], offset);
        offset += count;
    }
    try storage.sync(io);
}

const UtpSeedPeer = struct {
    stream: utp.Stream = undefined,
    frame: [peer_frame_bytes_max]u8 = undefined,
    layout: wire.Layout = undefined,
    closed: bool = false,

    fn connect(
        self: *UtpSeedPeer,
        address: Io.net.IpAddress,
        workspace: *utp.Workspace,
        torrent: torrent_module.Torrent,
    ) !void {
        const io = std.testing.io;
        self.layout = try upload_layout_native(torrent);
        self.stream = try utp.Stream.connect(io, .{
            .address = address,
            .timeout_ms = 2000,
            .connection_finish_us = try finish_us_for(io, duration_ms(10000)),
        }, workspace);
    }

    fn channel(self: *UtpSeedPeer) tcp.Channel {
        return .{
            .utp = &self.stream,
            .utp_timeout = duration_ms(2000),
            .frame = &self.frame,
            .layout = self.layout,
        };
    }

    fn hello(self: *UtpSeedPeer, torrent: torrent_module.Torrent, legacy: bool) !void {
        const connection = self.channel();
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        if (legacy) reserved[7] |= 0x10;
        const remote = try connection.exchange_handshake_features(.{
            .reserved = reserved,
            .info_hash = if (legacy) torrent.hybrid.?.info_hash else torrent.info_hash[0..20].*,
            .peer_id = @splat(0x45),
        });
        try std.testing.expect(remote.reserved[7] & 0x10 == 0);
        try std.testing.expect((try connection.receive()) == .extended);
        try std.testing.expectEqualSlices(u8, "\xc0", (try connection.receive()).bitfield);
        try test_metadata(connection, torrent);
    }

    fn proof(self: *UtpSeedPeer, torrent: torrent_module.Torrent) !void {
        const connection = self.channel();
        const file = torrent.files[0];
        const root = torrent.source[file.pieces_root.?.start..][0..32].*;
        const height = try merkle.piece_height(torrent.piece_length_bytes);
        var output: [hash_wire.header_bytes]u8 = undefined;
        try connection.send(.interested);
        try std.testing.expect((try connection.receive()) == .unchoke);
        try connection.write_all(try hash_wire.encode(.{ .request = .{
            .root = root,
            .base_layer = 0,
            .index = 0,
            .length = 128,
            .proof_layers = height - 1,
        } }, &output));
        const frame = try connection.receive_frame();
        try std.testing.expect(frame.len > 1500);
        const response = (try hash_wire.decode(frame)).hashes;
        try hash_wire.verify(response, .{
            .length_bytes = file.length_bytes,
            .pieces_root = root,
        });
    }

    fn block(self: *UtpSeedPeer) !void {
        const connection = self.channel();
        try connection.send(.{ .request = .{
            .piece_index = 0,
            .begin_bytes = 19,
            .length_bytes = 20,
        } });
        const bytes = (try connection.receive()).piece.block;
        try std.testing.expectEqual(@as(usize, 20), bytes.len);
        for (bytes, 19..) |byte, index| try std.testing.expectEqual(@as(u8, @intCast(index)), byte);
    }

    fn tail(self: *UtpSeedPeer, torrent: torrent_module.Torrent) !void {
        const connection = self.channel();
        const begin = @as(u32, @intCast(torrent.files[0].length_bytes)) - 1;
        try connection.send(.{ .request = .{
            .piece_index = 0,
            .begin_bytes = begin,
            .length_bytes = if (torrent.hybrid != null) 8 else 1,
        } });
        const bytes = (try connection.receive()).piece.block;
        const expected: u8 = @intCast((begin % wire.block_bytes_max) % 251);
        try std.testing.expectEqual(expected, bytes[0]);
        try std.testing.expect(std.mem.allEqual(u8, bytes[1..], 0));
    }

    fn close(self: *UtpSeedPeer) void {
        if (self.closed) return;
        self.closed = true;
        const finish = finish_us_for(std.testing.io, duration_ms(1000)) catch 0;
        self.stream.finish_or_abort(finish) catch {};
        self.stream.deinit();
    }
};

fn test_utp_seed(hybrid: bool, ipv6: bool) !void {
    const io = std.testing.io;
    var fixture: UtpSeedFixture = .{
        .listen_address = if (ipv6) .{ .ip6 = .loopback(0) } else .{ .ip4 = .loopback(0) },
    };
    const address = try fixture.start(hybrid);
    defer fixture.deinit();
    var first: UtpSeedPeer = .{};
    try first.connect(address, &fixture.transports[0], fixture.torrent);
    defer first.close();
    try first.hello(fixture.torrent, false);
    try first.proof(fixture.torrent);
    var second: UtpSeedPeer = .{};
    try second.connect(address, &fixture.transports[1], fixture.torrent);
    defer second.close();
    try second.hello(fixture.torrent, hybrid);
    try second.proof(fixture.torrent);
    try std.testing.expectEqual(@as(u32, 2), fixture.monitor.snapshot().active_connections);
    try first.block();
    try first.tail(fixture.torrent);
    try second.block();
    first.close();
    const end = Io.Clock.awake.now(io).nanoseconds + 1000000000;
    while (fixture.monitor.snapshot().active_connections != 1) {
        if (Io.Clock.awake.now(io).nanoseconds >= end) return error.TestCloseTimeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    var idle: UtpSeedPeer = .{};
    try idle.connect(address, &fixture.transports[2], fixture.torrent);
    defer idle.close();
    for (0..6) |_| {
        try io.sleep(.fromMilliseconds(200), .awake);
        try second.block();
    }
    const bytes: u64 = if (hybrid) 168 else 161;
    await_existing_upload(&fixture.monitor, bytes) catch {};
    const snapshot = fixture.monitor.snapshot();
    try std.testing.expectEqual(@as(u32, 3), snapshot.connections_accepted);
    try std.testing.expectEqual(@as(u32, 1), snapshot.active_connections);
    try std.testing.expectEqual(@as(u32, 1), snapshot.peer_errors);
    try std.testing.expectEqual(bytes, snapshot.uploaded_bytes);
    try fixture.stop(address);
}

test "v2 seed: uTP peers verify large proofs and isolate idle replacement before cancellation" {
    try test_utp_seed(false, false);
}

test "v2 seed: uTP hybrid namespaces share large proofs padding and persistent lifetime" {
    try test_utp_seed(true, false);
}

test "v2 seed: IPv6 uTP authenticates staged proofs and persistent peer isolation" {
    try test_utp_seed(false, true);
}

test "v2 seed: IPv6 uTP hybrid namespaces retain virtual padding and staged proofs" {
    try test_utp_seed(true, true);
}

test "v2 seed: partial only advertised verified data can be served or read for leaf proofs" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open_native(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace.storage);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    try storage.sync(io);
    var source = fixture_source(torrent, workspace, storage);
    source.available = &.{0x80};
    var monitor: monitor_module.Monitor = .{};
    source.monitor = &monitor;
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try upload_layout_native(torrent),
    };
    try serve_block(channel, source, .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    });
    try std.testing.expectEqualStrings("abc", (try wire.decode(
        writer.buffered(),
        channel.layout,
    )).message.piece.block);
    const uploaded = monitor.snapshot().uploaded_bytes;
    writer = .fixed(&output);
    try std.testing.expectError(error.UploadPieceUnavailable, serve_block(channel, source, .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 2,
    }));
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try std.testing.expectEqual(uploaded, monitor.snapshot().uploaded_bytes);
    try std.testing.expectError(error.HashUnavailable, source.read_piece(1, 0));
    var leaves: [1]merkle.Hash = undefined;
    try std.testing.expectError(error.HashUnavailable, source.read_piece_hashes(1, 0, &leaves));
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(io, "source/b", .{}));
}

const PartialSeedFixture = struct {
    const Result = @typeInfo(@TypeOf(serve_existing)).@"fn".return_type.?;
    fixture: Fixture = .{},
    torrent: torrent_module.Torrent = undefined,
    workspace: *Workspace = undefined,
    transports: *[2]utp.Workspace = undefined,
    storage_workspace: storage_module.Workspace = .{},
    storage: files_module.Storage = undefined,
    temporary: std.testing.TmpDir = undefined,
    monitor: monitor_module.Monitor = .{},
    peer_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    peer_inbox: ?*@import("peer_inbox.zig").Inbox = null,
    bitmap: [1]u8 = .{0x80},
    class_limiter: ?*class_rates.Limiter = null,
    choking: ?@import("choker.zig").Config = null,
    task: ?Io.Future(Result) = null,

    fn start(self: *PartialSeedFixture, hybrid: bool, transport: tcp.Transport) !Io.net.IpAddress {
        const io = std.testing.io;
        self.fixture.hybrid = hybrid;
        self.torrent = try self.fixture.init();
        self.workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.transports = try std.testing.allocator.create([2]utp.Workspace);
        errdefer std.testing.allocator.destroy(self.transports);
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        var path: [files_module.path_bytes_max]u8 = undefined;
        self.storage = try storage_module.open_native(io, self.torrent, .{
            .path = try fixture_path(self.temporary.dir, &path),
            .dynamic_selection = true,
            .selected_files = 1,
        }, &self.storage_workspace);
        errdefer self.storage.close(io);
        try self.storage.write(io, "abc", 0);
        try self.storage.sync(io);
        const existing: ExistingOptions = .{
            .options = .{
                .peer_filter = self.peer_filter,
                .peer_inbox = self.peer_inbox,
                .address = .{ .ip4 = .loopback(0) },
                .source_path = "",
                .persistent = true,
                .connections_limit = 0,
                .peer_timeout_ms = 1000,
                .transport = transport,
                .monitor = &self.monitor,
                .class_limiter = self.class_limiter,
                .choking = self.choking,
            },
            .peer_id = @splat(3),
            .catalog = .{},
            .discovery_info_hash = self.torrent.info_hash[0..20].*,
            .verify_existing = true,
            .available = &self.bitmap,
        };
        self.task = try io.concurrent(serve_existing, .{
            io, self.torrent, self.storage, existing, self.workspace,
        });
        errdefer {
            if (self.task) |*task| _ = task.cancel(io) catch {};
        }
        return await_seed(&self.monitor);
    }

    fn deinit(self: *PartialSeedFixture) void {
        if (self.task) |*task| _ = task.cancel(std.testing.io) catch {};
        self.storage.close(std.testing.io);
        self.temporary.cleanup();
        std.testing.allocator.destroy(self.transports);
        std.testing.allocator.destroy(self.workspace);
    }
};

const PartialSeedPeer = struct {
    stream: ?Io.net.Stream = null,
    transport: ?utp.Stream = null,
    frame: [peer_frame_bytes_max]u8 = undefined,
    layout: wire.Layout = undefined,

    fn connect(
        self: *PartialSeedPeer,
        address: Io.net.IpAddress,
        kind: tcp.Transport,
        workspace: *utp.Workspace,
        torrent: torrent_module.Torrent,
    ) !void {
        const io = std.testing.io;
        self.layout = try upload_layout_native(torrent);
        if (kind == .tcp) {
            self.stream = try @import("../net/tcp_deadline.zig").connect(
                io,
                address,
                duration_ms(2000),
            );
        } else self.transport = try utp.Stream.connect(io, .{
            .address = address,
            .timeout_ms = 2000,
            .connection_finish_us = try finish_us_for(io, duration_ms(5000)),
        }, workspace);
    }

    fn channel(self: *PartialSeedPeer) tcp.Channel {
        return .{
            .network = if (self.stream) |value| .{
                .io = std.testing.io,
                .stream = value,
                .timeout = duration_ms(2000),
            } else null,
            .utp = if (self.transport) |*value| value else null,
            .utp_timeout = duration_ms(2000),
            .frame = &self.frame,
            .layout = self.layout,
        };
    }

    fn close(self: *PartialSeedPeer) void {
        if (self.stream) |value| value.close(std.testing.io);
        self.stream = null;
        if (self.transport) |*value| {
            value.finish_or_abort(finish_us_for(std.testing.io, duration_ms(100)) catch 0) catch {};
            value.deinit();
        }
        self.transport = null;
    }
};

const PartialHello = struct {
    legacy: bool = false,
    available: []const u8 = &.{0x80},
    peer_id: ?[20]u8 = null,
};

fn partial_seed_hello(
    channel: tcp.Channel,
    torrent: torrent_module.Torrent,
    options: PartialHello,
) !void {
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    if (options.legacy) reserved[7] |= 0x10;
    const remote = try channel.exchange_handshake_features(.{
        .reserved = reserved,
        .peer_id = @splat(2),
        .info_hash = if (options.legacy) torrent.hybrid.?.info_hash else torrent.info_hash[0..20].*,
    });
    if (options.peer_id) |expected|
        try std.testing.expectEqualSlices(u8, &expected, &remote.peer_id);
    try std.testing.expect((try channel.receive()) == .extended);
    try std.testing.expectEqualSlices(u8, options.available, (try channel.receive()).bitfield);
    try test_metadata(channel, torrent);
    try channel.send(.interested);
    try std.testing.expect((try channel.receive()) == .unchoke);
}

fn partial_seed_exchange(hybrid: bool, legacy: bool, kind: tcp.Transport) !void {
    var fixture: PartialSeedFixture = .{};
    const address = try fixture.start(hybrid, kind);
    defer fixture.deinit();
    fixture.bitmap[0] = 0;
    var bad: PartialSeedPeer = .{};
    try bad.connect(address, kind, &fixture.transports[0], fixture.torrent);
    defer bad.close();
    try partial_seed_hello(bad.channel(), fixture.torrent, .{ .legacy = legacy });
    var healthy: PartialSeedPeer = .{};
    try healthy.connect(address, kind, &fixture.transports[1], fixture.torrent);
    defer healthy.close();
    try partial_seed_hello(healthy.channel(), fixture.torrent, .{ .legacy = legacy });
    try bad.channel().send(.{ .request = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 2,
    } });
    if (bad.channel().receive()) |_| {
        return error.TestUnexpectedPayload;
    } else |err| switch (err) {
        error.EndOfStream,
        error.ConnectionClosed,
        error.ConnectionReset,
        error.ConnectionResetByPeer,
        error.BrokenPipe,
        => {},
        else => return err,
    }
    try healthy.channel().send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    try std.testing.expectEqualStrings("abc", (try healthy.channel().receive()).piece.block);
    try std.testing.expectEqualSlices(u8, &.{0x80}, fixture.workspace.available[0..1]);
    try std.testing.expect(fixture.monitor.snapshot().listening);
    try std.testing.expectError(
        error.FileNotFound,
        fixture.temporary.dir.openFile(std.testing.io, "source/b", .{}),
    );
}

test "v2 seed: partial TCP and uTP isolate unavailable requests in pure and hybrid namespaces" {
    for ([_]tcp.Transport{ .tcp, .utp }) |kind| {
        try partial_seed_exchange(false, false, kind);
        try partial_seed_exchange(true, false, kind);
        try partial_seed_exchange(true, true, kind);
    }
}

fn partial_alias_exchange(source: Source, service: metadata_service.Service) !void {
    var input: [128]u8 = undefined;
    var length = (try handshake.encode_handshake(.{
        .info_hash = source.torrent.info_hash[0..20].*,
        .peer_id = @splat(2),
    }, &input)).len;
    const layout = try upload_layout_native(source.torrent);
    length += (try wire.encode(.{ .bitfield = &.{0x40} }, layout, input[length..])).len;
    length += (try wire.encode(.interested, layout, input[length..])).len;
    length += (try wire.encode(.{ .request = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 2,
    } }, layout, input[length..])).len;
    var reader = Io.Reader.fixed(input[0..length]);
    var output: [256]u8 = undefined;
    var writer = Io.Writer.fixed(&output);
    try std.testing.expectError(error.UploadPieceUnavailable, serve_connection(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = layout,
    }, source, service));
    const response = writer.buffered()[handshake.handshake_bytes_len..];
    const advertised = try wire.decode(response[0..6], layout);
    try std.testing.expectEqualSlices(u8, &.{0x80}, advertised.message.bitfield);
    try std.testing.expectEqual(@as(usize, 11), response.len);
}

fn super_seed_hidden_request(options: struct { hybrid: bool, legacy: bool }) !void {
    var fixture: Fixture = .{ .hybrid = options.hybrid };
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const service = try create_metadata_service(torrent, workspace.begin_startup());
    var source = fixture_source(torrent, workspace, undefined);
    try workspace.super_seed.prepare(torrent.piece_count, null);
    source.super_seed = &workspace.super_seed;
    var live: stream_module.Live = .{};
    live.verified[0].store(0xc0, .release);
    source.dynamic_live = &live;
    var input: [128]u8 = undefined;
    var length = (try handshake.encode_handshake(.{
        .info_hash = if (options.legacy) torrent.hybrid.?.info_hash else torrent.info_hash[0..20].*,
        .peer_id = @splat(2),
    }, &input)).len;
    const layout = try upload_layout_native(torrent);
    length += (try wire.encode(.interested, layout, input[length..])).len;
    length += (try wire.encode(.{ .request = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 2,
    } }, layout, input[length..])).len;
    var reader = Io.Reader.fixed(input[0..length]);
    var output: [256]u8 = undefined;
    var writer = Io.Writer.fixed(&output);
    try std.testing.expectError(error.UploadPieceUnavailable, serve_connection(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = layout,
    }, source, service));
    const response = writer.buffered()[handshake.handshake_bytes_len..];
    const advertised = try wire.decode(response[0..6], layout);
    try std.testing.expectEqualSlices(u8, &.{0}, advertised.message.bitfield);
    const offered = try wire.decode(response[6..15], layout);
    try std.testing.expectEqual(@as(u32, 0), offered.message.have);
    try std.testing.expectEqual(@as(usize, 20), response.len);
}

test "super seed: v2 hybrid and legacy cannot reveal or upload an unoffered dynamic piece" {
    try super_seed_hidden_request(.{ .hybrid = false, .legacy = false });
    try super_seed_hidden_request(.{ .hybrid = true, .legacy = false });
    try super_seed_hidden_request(.{ .hybrid = true, .legacy = true });
}

test "v2 seed: partial remote bitfields cannot rewrite an aliased local availability snapshot" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open_native(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &workspace.storage);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    const service = try create_metadata_service(torrent, workspace.begin_startup());
    var source = fixture_source(torrent, workspace, storage);
    source.workspace.available[0] = 0x80;
    source.available = source.workspace.available[0..1];
    try partial_alias_exchange(source, service);
    try std.testing.expectEqual(@as(u8, 0x40), source.workspace.available[0]);
    try std.testing.expectEqual(@as(u8, 0x80), source.workspace.advertised[0]);
}

const PartialLayers = struct {
    source: [129]u8 = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = .{.{ .start = 128, .end = 129 }},

    fn torrent(self: *PartialLayers) !torrent_module.Torrent {
        var piece: [32768]u8 = @splat('a');
        const first = try merkle.root(&piece);
        @memset(&piece, 'b');
        const second = try merkle.root(&piece);
        const last = merkle.parent(try merkle.root("c"), merkle.zero_hash(0));
        const root = merkle.parent(
            merkle.parent(first, second),
            merkle.parent(last, merkle.zero_hash(1)),
        );
        @memcpy(self.source[0..32], &root);
        @memcpy(self.source[32..64], &first);
        @memcpy(self.source[64..96], &second);
        @memcpy(self.source[96..128], &last);
        self.source[128] = 'a';
        self.files = .{.{
            .length_bytes = 65537,
            .piece_start = 0,
            .piece_count = 3,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
            .piece_layer = .{ .start = 32, .end = 128 },
        }};
        return .{
            .source = &self.source,
            .files = &self.files,
            .path_components = &self.paths,
            .info = .{},
            .name = .{},
            .announce = .{},
            .info_hash = @splat(1),
            .private_torrent = false,
            .length_bytes = 65537,
            .aligned_length_bytes = 98304,
            .piece_length_bytes = 32768,
            .piece_count = 3,
        };
    }
};

fn partial_layer_response(source: Source, request: hash_wire.Request) !hash_wire.Message {
    var frame: [hash_wire.header_bytes]u8 = undefined;
    const encoded = try hash_wire.encode(.{ .request = request }, &frame);
    var writer = Io.Writer.fixed(&source.workspace.metadata_output);
    var requests: HashQuota = .{};
    try std.testing.expect(try serve_hash_request(.{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try upload_layout_native(source.torrent),
    }, source, encoded, &requests));
    return hash_wire.decode(writer.buffered());
}

test "v2 seed: partial metadata proofs stay available while unavailable disk leaves are rejected" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const payload: [32768]u8 = @splat('a');
    try temporary.dir.writeFile(io, .{ .sub_path = "piece", .data = &payload });
    const file = try temporary.dir.openFile(io, "piece", .{});
    defer file.close(io);
    var fixture: PartialLayers = .{};
    const torrent = try fixture.torrent();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = fixture_source(torrent, workspace, .{ .single = file });
    source.available = &.{0x80};
    const root = torrent.source[0..32].*;
    const metadata = (try partial_layer_response(source, .{
        .root = root,
        .base_layer = 1,
        .index = 0,
        .length = 2,
        .proof_layers = 1,
    })).hashes;
    try hash_wire.verify(metadata, .{ .length_bytes = 65537, .pieces_root = root });
    try std.testing.expectEqualSlices(u8, torrent.source[64..96], metadata.hashes[32..64]);
    try std.testing.expect((try partial_layer_response(source, .{
        .root = root,
        .base_layer = 0,
        .index = 2,
        .length = 2,
        .proof_layers = 2,
    })) == .reject);
    const available = (try partial_layer_response(source, .{
        .root = root,
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 2,
    })).hashes;
    try hash_wire.verify(available, .{ .length_bytes = 65537, .pieces_root = root });
}

test "v2 seed: partial verifies retained available files and skips omitted files" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open_native(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace.storage);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    storage.multi.entries[0].selected = false;
    workspace.enter_peers(null);
    var progress: progress_module.Progress = .{};
    progress.metadata(torrent.length_bytes, torrent.piece_count);
    try verify_file(io, storage, torrent, .{
        .workspace = workspace,
        .live = null,
        .progress = &progress,
        .available = &.{0x80},
    });
    try std.testing.expectEqual(@as(u64, 3), progress.snapshot().verified_bytes);
    try storage.multi.entries[0].file.writePositionalAll(io, "bad", 0);
    try std.testing.expectError(error.HashMismatch, verify_file(io, storage, torrent, .{
        .workspace = workspace,
        .live = null,
        .progress = null,
        .available = &.{0x80},
    }));
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(io, "source/b", .{}));
}

test "v2 seed: prepared updates preserve authenticated metadata and reject malformed snapshots" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var storage_workspace: storage_module.Workspace = .{};
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open_native(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &storage_workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    try storage.sync(io);
    var prepared = try prepare_existing(io, torrent, storage, .{
        .options = .{ .address = .{ .ip4 = .loopback(0) }, .source_path = "" },
        .peer_id = @splat(3),
        .catalog = .{},
        .discovery_info_hash = torrent.info_hash[0..20].*,
        .available = &.{0x80},
        .verify_existing = true,
    }, workspace);
    const service = prepared.session.service;
    workspace.peer(0).bytes[0] = 0xa5;
    try std.testing.expectError(error.InvalidBitfield, prepared.update(.{
        .storage = storage,
        .peer_id = @splat(4),
        .available = &.{0x81},
    }));
    try std.testing.expectEqualSlices(u8, &.{0x80}, workspace.available[0..1]);
    try std.testing.expectEqual(@as(u8, 3), prepared.session.peer_id[0]);
    try prepared.update(.{ .storage = storage, .peer_id = @splat(4), .available = &.{0} });
    try std.testing.expectEqualSlices(u8, &.{0}, workspace.available[0..1]);
    try std.testing.expectEqual(@as(u8, 4), prepared.session.peer_id[0]);
    try std.testing.expectEqual(@as(u64, 5), prepared.session.left_bytes);
    try std.testing.expectEqual(@as(u8, 0xa5), workspace.peer(0).bytes[0]);
    try std.testing.expectEqualDeep(service, prepared.session.service);
    try std.testing.expectEqual(torrent.info_hash[0..20].*, prepared.session.discovery_info_hash.?);
}

test "v2 seed: prepared super-seed updates reject partial availability before mutation" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var storage_workspace: storage_module.Workspace = .{};
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open_native(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &storage_workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var prepared = try prepare_existing(io, torrent, storage, .{
        .options = .{
            .address = .{ .ip4 = .loopback(0) },
            .source_path = "",
            .super_seeding = true,
        },
        .peer_id = @splat(3),
        .catalog = .{},
        .discovery_info_hash = torrent.info_hash[0..20].*,
        .available = &.{0xc0},
        .verify_existing = true,
    }, workspace);
    const original_timeout = prepared.session.timeout;
    try std.testing.expectError(error.SuperSeedingRequiresComplete, prepared.update(.{
        .storage = storage,
        .peer_id = @splat(4),
        .available = &.{0x80},
    }));
    try std.testing.expectEqual(@as(u8, 3), prepared.session.peer_id[0]);
    try std.testing.expectEqualSlices(u8, &.{0xc0}, prepared.session.available.?);
    try std.testing.expectEqual(original_timeout, prepared.session.timeout);
    try std.testing.expect(!prepared.busy.load(.acquire));
    try prepared.update(.{ .storage = storage, .peer_id = @splat(4), .available = &.{0xc0} });
    try std.testing.expectEqual(@as(u8, 4), prepared.session.peer_id[0]);
}

const PreparedEpoch = struct {
    transport: tcp.Transport,
    available: u8,
    piece_index: u32,
    legacy: bool,
};

fn wait_prepared_busy(prepared: *Prepared) !void {
    const io = std.testing.io;
    const finish_ns = Io.Clock.awake.now(io).nanoseconds + 1000000000;
    while (Io.Clock.awake.now(io).nanoseconds < finish_ns) {
        if (prepared.busy.load(.acquire)) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestStartTimeout;
}

fn prepared_epoch(
    prepared: *Prepared,
    server: *seed_server.Server,
    options: PreparedEpoch,
) !void {
    const io = std.testing.io;
    var task = try io.concurrent(Prepared.run, .{ prepared, server });
    var joined = false;
    defer if (!joined) {
        _ = task.cancel(io) catch {};
    };
    try wait_prepared_busy(prepared);
    try std.testing.expectError(error.EngineBusy, prepared.run(server));
    try std.testing.expectError(error.EngineBusy, prepared.attach_server(server));
    try std.testing.expectError(error.EngineBusy, prepared.update(.{
        .storage = prepared.session.storage,
        .peer_id = @splat(9),
        .available = &.{0},
    }));
    const workspace = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var peer: PartialSeedPeer = .{};
    defer peer.close();
    const address = try server.address(io);
    try peer.connect(address, options.transport, workspace, prepared.session.torrent);
    try partial_seed_hello(peer.channel(), prepared.session.torrent, .{
        .legacy = options.legacy,
        .available = &.{options.available},
        .peer_id = prepared.session.peer_id,
    });
    const channel = peer.channel();
    try channel.send(.{ .request = .{
        .piece_index = options.piece_index,
        .begin_bytes = 0,
        .length_bytes = if (options.piece_index == 0) 3 else 2,
    } });
    const response = (try channel.receive()).piece.block;
    try std.testing.expectEqualStrings(if (options.piece_index == 0) "abc" else "de", response);
    try std.testing.expectError(error.Canceled, task.cancel(io));
    joined = true;
    try std.testing.expect(!prepared.busy.load(.acquire));
    try std.testing.expect((try server.address(io)).eql(&address));
}

const PreparedCase = struct { transport: tcp.Transport, hybrid: bool, legacy: bool };

fn prepared_attach_checks(prepared: *Prepared, server: *seed_server.Server) !void {
    const io = std.testing.io;
    try std.testing.expectError(error.InvalidTransportState, prepared.run(server));
    const other: tcp.Transport = if (prepared.session.options.transport == .tcp) .utp else .tcp;
    var wrong = try seed_server.Server.bind(io, other, .{ .ip4 = .loopback(0) });
    defer wrong.stop(io) catch {};
    try std.testing.expectError(error.InvalidTransportState, prepared.attach_server(&wrong));
    try prepared.attach_server(server);
    try prepared.attach_server(server);
    try std.testing.expectError(error.InvalidTransportState, prepared.attach_server(&wrong));
}

fn test_prepared_epochs(options: PreparedCase) !void {
    const io = std.testing.io;
    var server = try seed_server.Server.bind(io, options.transport, .{ .ip4 = .loopback(0) });
    errdefer server.stop(io) catch {};
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const first = try temporary.dir.createFile(io, "first", .{ .read = true });
    defer first.close(io);
    try first.writeStreamingAll(io, "abcXX");
    try first.sync(io);
    const replacement = try temporary.dir.createFile(io, "replacement", .{ .read = true });
    defer replacement.close(io);
    try replacement.writeStreamingAll(io, "BADde");
    try replacement.sync(io);
    var fixture: Fixture = .{ .hybrid = options.hybrid };
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    defer server.stop(io) catch {};
    var monitor: monitor_module.Monitor = .{};
    const address = try server.address(io);
    var prepared = try prepare_existing(io, torrent, .{ .single = first }, .{
        .options = .{
            .transport = options.transport,
            .address = address,
            .source_path = "",
            .persistent = true,
            .connections_limit = 0,
            .monitor = &monitor,
        },
        .peer_id = @splat(3),
        .catalog = .{},
        .available = &.{0x80},
        .discovery_info_hash = torrent.info_hash[0..20].*,
        .verify_existing = true,
    }, workspace);
    try prepared_attach_checks(&prepared, &server);
    try prepared_epoch(&prepared, &server, .{
        .transport = options.transport,
        .available = 0x80,
        .piece_index = 0,
        .legacy = options.legacy,
    });
    const service = prepared.session.service;
    @memset(&workspace.available, 0);
    workspace.available[0] = 0x40;
    try prepared.update(.{
        .storage = .{ .single = replacement },
        .peer_id = @splat(4),
        .available = &workspace.available,
    });
    try std.testing.expectEqualDeep(service, prepared.session.service);
    try std.testing.expectEqual(@as(u64, 3), prepared.session.left_bytes);
    try prepared_epoch(&prepared, &server, .{
        .transport = options.transport,
        .available = 0x40,
        .piece_index = 1,
        .legacy = options.legacy,
    });
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
    try std.testing.expectEqual(@as(u64, 5), monitor.snapshot().uploaded_bytes);
    try std.testing.expect((try server.address(io)).eql(&address));
    try server.stop(io);
    try std.testing.expectError(error.InvalidTransportState, prepared.run(&server));
    var bytes: [2]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), try replacement.readPositionalAll(io, &bytes, 3));
    try std.testing.expectEqualStrings("de", &bytes);
}

test "v2 seed: prepared TCP keeps one listener across cancelled joined epochs and storage updates" {
    try test_prepared_epochs(.{ .transport = .tcp, .hybrid = false, .legacy = false });
    try test_prepared_epochs(.{ .transport = .tcp, .hybrid = true, .legacy = true });
}

test "v2 seed: prepared uTP keeps its dispatcher across cancelled pure and hybrid epochs" {
    try test_prepared_epochs(.{ .transport = .utp, .hybrid = false, .legacy = false });
    try test_prepared_epochs(.{ .transport = .utp, .hybrid = true, .legacy = false });
    try test_prepared_epochs(.{ .transport = .utp, .hybrid = true, .legacy = true });
}

fn routed_client(peer: *PartialSeedPeer, torrent: torrent_module.Torrent, legacy: bool) !void {
    const channel = peer.channel();
    try partial_seed_hello(channel, torrent, .{
        .legacy = legacy,
        .available = &.{0x80},
        .peer_id = @splat(3),
    });
    try channel.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    try std.testing.expectEqualStrings("abc", (try channel.receive()).piece.block);
}

fn route_prepared_client(
    prepared: *Prepared,
    listener: *Io.net.Server,
    route: seed_server.Server.RoutedTcp,
    legacy: bool,
    filter: *@import("../net/ip_filter_controller.zig").Controller,
) !void {
    const io = std.testing.io;
    const workspace = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var peer: PartialSeedPeer = .{};
    try peer.connect(listener.socket.address, .tcp, workspace, prepared.session.torrent);
    defer peer.close();
    var client = try io.concurrent(routed_client, .{ &peer, prepared.session.torrent, legacy });
    defer _ = client.cancel(io) catch {};
    const stream = try @import("../net/tcp_deadline.zig").accept(io, listener, duration_ms(1000));
    var connection = try @import("../net/tcp_peer.zig").Connection.adopt(io, stream, .{
        .address = stream.socket.address,
        .peer_filter = filter,
    });
    var owned = true;
    defer if (owned) connection.close(io);
    var prefix: [handshake.prefix_bytes_len]u8 = undefined;
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = stream, .timeout = duration_ms(1000) },
        .ip_filter_lease = connection.filter_lease,
        .frame = &.{},
        .layout = prepared.session.layout,
    };
    try channel.read_all(&prefix);
    const decoded = try handshake.decode_prefix(&prefix);
    const expected = if (legacy)
        prepared.session.torrent.hybrid.?.info_hash
    else
        prepared.session.torrent.info_hash[0..20].*;
    try std.testing.expectEqualSlices(u8, &expected, &decoded.info_hash);
    try route.queue.offer(io, route.ticket, .{
        .stream = stream,
        .prefix = prefix,
        .filter_lease = connection.filter_lease,
    });
    owned = false;
    try client.await(io);
}

fn test_routed_prepared(hybrid: bool) !void {
    const io = std.testing.io;
    const filter = try std.testing.allocator.create(
        @import("../net/ip_filter_controller.zig").Controller,
    );
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    var listener = try seed_server.Server.bind(io, .tcp, .{ .ip4 = .loopback(0) });
    defer listener.stop(io) catch {};
    var queue: @import("incoming_tcp.zig").Queue = .{};
    const route: seed_server.Server.RoutedTcp = .{
        .queue = &queue,
        .ticket = .{ .index = 0, .generation = 1, .handle = 1 },
        .address = try listener.address(io),
    };
    try queue.activate(io, route.ticket);
    var server: seed_server.Server = .{ .transport = .{ .routed_tcp = route } };
    defer server.stop(io) catch {};
    var fixture: Fixture = .{ .hybrid = hybrid };
    const torrent = try fixture.init();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcXX");
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var prepared = try prepare_existing(io, torrent, .{ .single = file }, .{
        .options = .{
            .address = route.address,
            .source_path = "unused",
            .persistent = true,
            .connections_limit = 0,
            .monitor = &monitor,
        },
        .peer_id = @splat(3),
        .catalog = .{},
        .available = &.{0x80},
        .discovery_info_hash = torrent.info_hash[0..20].*,
        .verify_existing = true,
    }, workspace);
    try prepared.attach_server(&server);
    var task = try io.concurrent(Prepared.run, .{ &prepared, &server });
    defer _ = task.cancel(io) catch {};
    try route_prepared_client(&prepared, &listener.transport.tcp, route, false, filter);
    if (hybrid) try route_prepared_client(&prepared, &listener.transport.tcp, route, true, filter);
    try server.stop(io);
    try std.testing.expectError(error.InvalidIncomingRoute, task.await(io));
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
    try std.testing.expectEqual(@as(u32, 0), filter.snapshot(io).tcp_connections);
}

test "v2 seed routed TCP: pure and hybrid identities reach the existing verified handler" {
    try test_routed_prepared(false);
    try test_routed_prepared(true);
}

const DynamicSyncProbe = struct {
    var calls: std.atomic.Value(u32) = .init(0);

    fn sync(_: ?*anyopaque, _: Io.File) Io.File.SyncError!void {
        _ = calls.fetchAdd(1, .monotonic);
        return error.NoSpaceLeft;
    }
};

const DynamicSeedFixture = struct {
    const Result = @typeInfo(@TypeOf(Prepared.run)).@"fn".return_type.?;
    fixture: Fixture = .{},
    torrent: torrent_module.Torrent = undefined,
    temporary: std.testing.TmpDir = undefined,
    file: Io.File = undefined,
    workspace: *Workspace = undefined,
    transport: *utp.Workspace = undefined,
    server: seed_server.Server = undefined,
    prepared: Prepared = undefined,
    peer: PartialSeedPeer = .{},
    live: stream_module.Live = .{},
    monitor: monitor_module.Monitor = .{},
    vtable: Io.VTable = undefined,
    task: ?Io.Future(Result) = null,

    fn start(self: *DynamicSeedFixture, options: PreparedCase) !void {
        const io = std.testing.io;
        self.fixture.hybrid = options.hybrid;
        self.torrent = try self.fixture.init();
        self.workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.transport = try std.testing.allocator.create(utp.Workspace);
        errdefer std.testing.allocator.destroy(self.transport);
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.file = try self.temporary.dir.createFile(io, "data", .{ .read = true });
        errdefer self.file.close(io);
        try self.file.writeStreamingAll(io, "abcXX");
        try self.file.sync(io);
        self.server = try seed_server.Server.bind(io, options.transport, .{ .ip4 = .loopback(0) });
        errdefer self.server.stop(io) catch {};
        self.live.publish_metadata_v2(self.torrent);
        self.live.publish_storage(.{ .single = self.file });
        self.prepared = try prepare_existing(io, self.torrent, .{ .single = self.file }, .{
            .options = .{
                .address = try self.server.address(io),
                .source_path = "",
                .transport = options.transport,
                .persistent = true,
                .connections_limit = 0,
                .peer_timeout_ms = 2000,
                .monitor = &self.monitor,
            },
            .peer_id = @splat(3),
            .catalog = .{},
            .available = &.{0},
            .discovery_info_hash = self.torrent.info_hash[0..20].*,
            .verify_existing = true,
            .dynamic_live = &self.live,
        }, self.workspace);
        try self.prepared.attach_server(&self.server);
        self.vtable = io.vtable.*;
        self.vtable.fileSync = DynamicSyncProbe.sync;
        self.prepared.session.io = .{ .userdata = io.userdata, .vtable = &self.vtable };
        DynamicSyncProbe.calls.store(0, .monotonic);
        self.task = try io.concurrent(Prepared.run, .{ &self.prepared, &self.server });
        errdefer {
            if (self.task) |*task| _ = task.cancel(io) catch {};
        }
        try wait_prepared_busy(&self.prepared);
        try self.peer.connect(
            try self.server.address(io),
            options.transport,
            self.transport,
            self.torrent,
        );
        errdefer self.peer.close();
        try partial_seed_hello(self.peer.channel(), self.torrent, .{
            .legacy = options.legacy,
            .available = &.{0},
            .peer_id = @splat(3),
        });
    }

    fn stop(self: *DynamicSeedFixture) !void {
        if (self.task) |*task| {
            try std.testing.expectError(error.Canceled, task.cancel(std.testing.io));
        }
        self.task = null;
        try std.testing.expect(!self.prepared.busy.load(.acquire));
        try std.testing.expectEqual(@as(u32, 0), self.monitor.snapshot().active_connections);
    }

    fn deinit(self: *DynamicSeedFixture) void {
        if (self.task) |*task| _ = task.cancel(std.testing.io) catch {};
        self.peer.close();
        self.server.stop(std.testing.io) catch {};
        self.file.close(std.testing.io);
        self.temporary.cleanup();
        std.testing.allocator.destroy(self.transport);
        std.testing.allocator.destroy(self.workspace);
    }
};

const DynamicRequest = struct { piece_index: u32, prefix_bytes: usize, payload: []const u8 };

fn dynamic_fragment(fixture: *DynamicSeedFixture, options: DynamicRequest) !void {
    const io = std.testing.io;
    const channel = fixture.peer.channel();
    var bytes: [17]u8 = undefined;
    const frame = try wire.encode(.{ .request = .{
        .piece_index = options.piece_index,
        .begin_bytes = 0,
        .length_bytes = @intCast(options.payload.len),
    } }, channel.layout, &bytes);
    try channel.write_all(frame[0..options.prefix_bytes]);
    try io.sleep(.fromMilliseconds(75), .awake);
    const info = try layout_module.info_native(fixture.torrent, options.piece_index);
    try fixture.file.writePositionalAll(io, options.payload, info.storage_offset_bytes);
    var verification: [16384]u8 = undefined;
    const finish_ms = Io.Clock.awake.now(io).toMilliseconds() + 2000;
    try v2_piece.verify_storage(
        io,
        .{ .single = fixture.file },
        fixture.torrent,
        options.piece_index,
        &verification,
        finish_ms,
    );
    try fixture.live.mark_verified(options.piece_index);
    try std.testing.expectEqual(options.piece_index, (try channel.receive()).have);
    try channel.write_all(frame[options.prefix_bytes..]);
    try std.testing.expectEqualStrings(options.payload, (try channel.receive()).piece.block);
}

fn dynamic_hash_request(fixture: *DynamicSeedFixture) !void {
    const channel = fixture.peer.channel();
    var bytes: [hash_wire.header_bytes]u8 = undefined;
    const root = fixture.torrent.files[0].pieces_root.?;
    const frame = try hash_wire.encode(.{ .request = .{
        .root = fixture.torrent.source[root.start..][0..32].*,
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 0,
    } }, &bytes);
    try channel.write_all(frame[0..49]);
    try std.testing.io.sleep(.fromMilliseconds(75), .awake);
    try channel.write_all(frame[49..]);
    try std.testing.expect((try hash_wire.decode(try channel.receive_frame())) == .reject);
}

fn test_dynamic_seed(options: PreparedCase) !void {
    const fixture = try std.testing.allocator.create(DynamicSeedFixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{};
    try fixture.start(options);
    defer fixture.deinit();
    const address = try fixture.server.address(std.testing.io);
    try dynamic_fragment(fixture, .{ .piece_index = 0, .prefix_bytes = 2, .payload = "abc" });
    try dynamic_fragment(fixture, .{ .piece_index = 1, .prefix_bytes = 10, .payload = "de" });
    try dynamic_hash_request(fixture);
    try await_existing_upload(&fixture.monitor, 5);
    try std.testing.expectEqual(@as(u32, 1), fixture.monitor.snapshot().connections_accepted);
    try std.testing.expect(fixture.prepared.busy.load(.acquire));
    try std.testing.expectEqualSlices(u8, &.{0}, fixture.workspace.available[0..1]);
    try std.testing.expectEqual(@as(u32, 0), DynamicSyncProbe.calls.load(.monotonic));
    try std.testing.expect((try fixture.server.address(std.testing.io)).eql(&address));
    try fixture.stop();
}

test "v2 seed: dynamic TCP sends HAVE and fragmented requests without reconnect or sync" {
    try test_dynamic_seed(.{ .transport = .tcp, .hybrid = false, .legacy = false });
    try test_dynamic_seed(.{ .transport = .tcp, .hybrid = true, .legacy = false });
    try test_dynamic_seed(.{ .transport = .tcp, .hybrid = true, .legacy = true });
}

test "v2 seed: dynamic uTP preserves fragmented frames across HAVE and hash messages" {
    try test_dynamic_seed(.{ .transport = .utp, .hybrid = false, .legacy = false });
    try test_dynamic_seed(.{ .transport = .utp, .hybrid = true, .legacy = false });
    try test_dynamic_seed(.{ .transport = .utp, .hybrid = true, .legacy = true });
}

fn cross_transport_hello(peer: *UtpSeedPeer, torrent: torrent_module.Torrent, identity: u8) !void {
    const channel = peer.channel();
    _ = try channel.exchange_handshake_features(.{
        .reserved = .{ 0, 0, 0, 0, 0, 0x10, 0, 0 },
        .info_hash = torrent.info_hash[0..20].*,
        .peer_id = @splat(identity),
    });
    try std.testing.expect((try channel.receive()) == .extended);
    try std.testing.expect((try channel.receive()) == .bitfield);
}

fn cross_transport_port(hybrid: bool, ipv6: bool) !void {
    const io = std.testing.io;
    var fixture: UtpSeedFixture = .{
        .listen_address = if (ipv6) .{ .ip6 = .loopback(0) } else .{ .ip4 = .loopback(0) },
    };
    const address = try fixture.start(hybrid);
    defer fixture.deinit();
    var listener = try fixture.listen_address.listen(io, .{ .kernel_backlog = 1 });
    defer listener.deinit(io);
    var first: UtpSeedPeer = .{};
    try first.connect(address, &fixture.transports[0], fixture.torrent);
    defer first.close();
    try cross_transport_hello(&first, fixture.torrent, 0x41);
    var bytes: [128]u8 = undefined;
    const payload = try @import("../peer/extension.zig").encode_handshake(.{
        .metadata_id = 7,
        .listen_port = listener.socket.address.getPort(),
    }, &bytes);
    try first.channel().send(.{ .extended = .{ .id = 0, .payload = payload } });
    try test_metadata(first.channel(), fixture.torrent);
    var second: UtpSeedPeer = .{};
    try second.connect(address, &fixture.transports[1], fixture.torrent);
    defer second.close();
    try cross_transport_hello(&second, fixture.torrent, 0x42);
    try second.channel().send(.{ .extended = .{
        .id = 0,
        .payload = "d1:md6:ut_pexi9eee",
    } });
    const message = try second.channel().receive();
    try std.testing.expect(message == .extended and message.extended.id == 9);
    var nodes: [32]bencode.Node = undefined;
    const received = try @import("../peer/pex.zig").decode(message.extended.payload, &nodes, .{});
    try std.testing.expectEqual(@as(usize, 1), received.added_count());
    const contact = try received.added[@intFromBool(ipv6)].get(0);
    try std.testing.expectEqual(@as(u8, 0), contact.flags);
    try std.testing.expectEqual(listener.socket.address.getPort(), contact.address.getPort());
    const client = try @import("../net/tcp_deadline.zig").connect(
        io,
        contact.address,
        duration_ms(1000),
    );
    defer client.close(io);
    const accepted = try listener.accept(io);
    accepted.close(io);
    first.close();
    second.close();
    try fixture.stop(address);
}

test "v2 seed: uTP peer publishes its different TCP listener over IPv4" {
    try cross_transport_port(false, false);
}

test "v2 seed: uTP hybrid peer publishes its different TCP listener over IPv4" {
    try cross_transport_port(true, false);
}

test "v2 seed: uTP peer publishes its different TCP listener over IPv6" {
    try cross_transport_port(false, true);
}

test "v2 seed: uTP hybrid peer publishes its different TCP listener over IPv6" {
    try cross_transport_port(true, true);
}

test "super seed: v2 withdrawn data and queued requests are silently dropped" {
    const io = std.testing.io;
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const storage = try storage_module.open(io, torrent, .{
        .path = try fixture_path(temporary.dir, &path),
    }, &workspace.storage);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var source = fixture_source(torrent, workspace, storage);
    try workspace.super_seed.init(2);
    source.super_seed = &workspace.super_seed;
    source.super_seed_lease = try workspace.super_seed.register(io, .{
        .index = 0,
        .peer_id = @splat(1),
    });
    source.workspace.withdrawn_piece = 0;
    @memset(&source.workspace.advertised, 0);
    source.workspace.advertised[0] = 0x80;
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &source.workspace.frame,
        .layout = try upload_layout_native(torrent),
    };
    const request: wire.Request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    try serve_block(channel, source, request);
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try std.testing.expectError(error.UploadPieceUnavailable, serve_block(channel, source, .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 2,
    }));
    var rates: transfer_rates.Controller = .{};
    try rates.configure(io, 1, .{ .upload_limit_bytes_s = 0 });
    var uploads = upload_rates.Queue.init(io, .{ .controller = &rates, .index = 1 });
    try uploads.push(channel.layout, request);
    try std.testing.expect((try uploads.take()) == null);
    try flush_uploads(channel, source, &uploads);
    try std.testing.expectEqual(@as(u16, 0), uploads.count);
    try std.testing.expect(!uploads.gate.waiting);
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
}

fn test_fast_remote(channel_value: tcp.Channel, torrent: torrent_module.Torrent) !void {
    var channel = channel_value;
    const remote = try channel.exchange_handshake_features(.{
        .reserved = .{ 0, 0, 0, 0, 0, 0, 0, 4 },
        .info_hash = torrent.info_hash[0..20].*,
        .peer_id = @splat(3),
    });
    try std.testing.expect(handshake.supports_fast(remote.reserved));
    channel.fast_enabled = true;
    try std.testing.expectEqualSlices(u8, "\xc0", (try channel.receive()).bitfield);
    try channel.send(.have_none);
    for (0..2) |_| try std.testing.expect((try channel.receive()) == .allowed_fast);
    const request: wire.Request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 2 };
    try channel.send(.{ .request = request });
    try std.testing.expectEqualStrings("de", (try channel.receive()).piece.block);
    try channel.send(.{ .cancel = request });
    try channel.send(.interested);
    try std.testing.expect((try channel.receive()) == .unchoke);
    try channel.send(.{ .request = request });
    try std.testing.expectEqualStrings("de", (try channel.receive()).piece.block);
}

fn test_fast_static(transport: tcp.Transport) !void {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try fixture_path(temporary.dir, &path);
    const storage = try storage_module.open(io, torrent, .{ .path = root }, &workspace.storage);
    try storage.write(io, "abcde", 0);
    storage.close(io);
    var monitor: monitor_module.Monitor = .{};
    var future = try io.concurrent(serve_with_workspace, .{ io, torrent, Options{
        .transport = transport,
        .address = .{ .ip4 = .loopback(0) },
        .source_path = root,
        .connections_limit = 1,
        .timeout_ms = 3000,
        .monitor = &monitor,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    const address = try await_seed(&monitor);
    var frame: [peer_frame_bytes_max]u8 = undefined;
    const layout = try layout_module.layout_for(torrent);
    if (transport == .tcp) {
        const connection = try @import("../net/tcp_deadline.zig").connect(
            io,
            address,
            duration_ms(2000),
        );
        defer connection.close(io);
        try test_fast_remote(.{
            .network = .{ .io = io, .stream = connection, .timeout = duration_ms(2000) },
            .frame = &frame,
            .layout = layout,
        }, torrent);
    } else {
        const utp_workspace = try std.testing.allocator.create(utp.Workspace);
        defer std.testing.allocator.destroy(utp_workspace);
        var connection = try utp.Stream.connect(io, .{
            .address = address,
            .timeout_ms = 2000,
        }, utp_workspace);
        defer connection.deinit();
        defer connection.finish_or_abort(finish_us_for(io, duration_ms(1000)) catch 0) catch {};
        try test_fast_remote(.{
            .utp = &connection,
            .utp_timeout = duration_ms(2000),
            .frame = &frame,
            .layout = layout,
        }, torrent);
    }
}

test "fast session: v2 TCP allowed data and cancel after completion" {
    try test_fast_static(.tcp);
}

test "fast session: v2 uTP allowed data and cancel after completion" {
    try test_fast_static(.utp);
}

fn test_filtered_tcp_seed(hybrid: bool) !void {
    const io = std.testing.io;
    const filter = try std.testing.allocator.create(
        @import("../net/ip_filter_controller.zig").Controller,
    );
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    var inbox_records: @import("peer_inbox.zig").Records = undefined;
    var inbox: @import("peer_inbox.zig").Inbox = .{ .records = &inbox_records };
    var fixture: PartialSeedFixture = .{ .peer_filter = filter, .peer_inbox = &inbox };
    const address_value = try fixture.start(hybrid, .tcp);
    defer fixture.deinit();
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    try inbox.push(io, listener.socket.address);
    var outgoing: PartialSeedPeer = .{
        .stream = try @import("../net/tcp_deadline.zig").accept(io, &listener, duration_ms(2000)),
        .layout = try upload_layout_native(fixture.torrent),
    };
    defer outgoing.close();
    try partial_seed_hello(outgoing.channel(), fixture.torrent, .{});
    try filtered_piece(&outgoing);
    var incoming: PartialSeedPeer = undefined;
    in_place.assign_defaults(PartialSeedPeer, &incoming);
    try incoming.connect(address_value, .tcp, &fixture.transports[0], fixture.torrent);
    defer incoming.close();
    try partial_seed_hello(incoming.channel(), fixture.torrent, .{ .legacy = hybrid });
    try filtered_piece(&incoming);
    try std.testing.expectEqual(@as(u32, 2), filter.snapshot(io).tcp_connections);
    _ = try filter.ban_peer(io, .{ .ip4 = .loopback(0) });
    for (0..1000) |_| {
        if (fixture.monitor.snapshot().active_connections == 0) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(@as(u32, 0), fixture.monitor.snapshot().active_connections);
    try std.testing.expect(fixture.monitor.snapshot().listening);
    try std.testing.expectError(error.Canceled, fixture.task.?.cancel(io));
    fixture.task = null;
    try std.testing.expectEqual(@as(u32, 0), filter.snapshot(io).tcp_connections);
}

fn filtered_piece(peer: *PartialSeedPeer) !void {
    const channel = peer.channel();
    try channel.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    try std.testing.expectEqualStrings("abc", (try channel.receive()).piece.block);
}

test "v2 seed IP filter: pure and hybrid incoming and outgoing leases survive ban" {
    try test_filtered_tcp_seed(false);
    try test_filtered_tcp_seed(true);
}

fn encrypted_v2_download(hybrid: bool) !void {
    return encrypted_v2_transfer(hybrid, .tcp);
}

fn encrypted_v2_transfer(hybrid: bool, transport: tcp.Transport) !void {
    const io = std.testing.io;
    const forced: mse.policy.Settings = .{
        .out_policy = .forced,
        .in_policy = .forced,
        .allowed_level = .rc4,
    };
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{ .hybrid = hybrid };
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try fixture_path(temporary.dir, &path);
    const storage = try storage_module.open(io, torrent, .{ .path = root }, &workspace.storage);
    try storage.write(io, "abcde", 0);
    storage.close(io);
    var monitor: monitor_module.Monitor = .{};
    var future = try io.concurrent(serve_with_workspace, .{ io, torrent, Options{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = root,
        .connections_limit = 1,
        .timeout_ms = 8000,
        .monitor = &monitor,
        .encryption = forced,
        .transport = transport,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    const address = try await_seed(&monitor);
    const scratch = try std.testing.allocator.create(v2_download.Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [files_module.path_bytes_max]u8 = undefined;
    var parent: [files_module.path_bytes_max]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    try v2_download.fetch(io, torrent, .{
        .address = address,
        .output_path = try std.fmt.bufPrint(&output, "{s}/out", .{parent[0..parent_len]}),
        .timeout_ms = 6000,
        .peer_timeout_ms = 3000,
        .encryption = forced,
        .transport = transport,
    }, scratch);
    try future.await(io);
    try std.testing.expectEqual(@as(u64, 5), monitor.snapshot().uploaded_bytes);
}

test "v2 seed MSE: forced RC4 native v2 and hybrid downloads over uTP" {
    try encrypted_v2_transfer(false, .utp);
    try encrypted_v2_transfer(true, .utp);
}

test "v2 seed MSE: forced RC4 native v2 download from the seed listener" {
    try encrypted_v2_download(false);
}

test "v2 seed MSE: forced RC4 hybrid download resolves the truncated v2 SKEY" {
    try encrypted_v2_download(true);
}

fn trusted_v2_seed(stored: []const u8, bits: []const u8, verified_bytes: u64) !void {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try fixture_path(temporary.dir, &path);
    const storage = try storage_module.open(io, torrent, .{ .path = root }, &workspace.storage);
    try storage.write(io, stored, 0);
    storage.close(io);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    var live: stream_module.Live = .{};
    defer live.close(io);
    var future = try io.concurrent(serve_with_workspace, .{ io, torrent, Options{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = root,
        .persistent = true,
        .connections_limit = 0,
        .peer_timeout_ms = 500,
        .monitor = &monitor,
        .progress = &progress,
        .live = &live,
        .verified_pieces = bits,
    }, workspace });
    defer _ = future.cancel(io) catch {};
    _ = try await_seed(&monitor);
    try std.testing.expectEqual(bits[0], live.verified[0].load(.acquire));
    try std.testing.expectEqual(verified_bytes, progress.snapshot().verified_bytes);
    try std.testing.expectEqualSlices(u8, bits, workspace.available[0..1]);
    try std.testing.expectError(error.Canceled, future.cancel(io));
}

test "v2 seed resume: trusted bits skip rehash and publish only trusted pieces" {
    try trusted_v2_seed("XXXXX", &.{0xc0}, 5);
    try trusted_v2_seed("abcXX", &.{0x80}, 3);
}

test "v2 seed resume: invalid trusted bits fail before storage or listener" {
    const io = std.testing.io;
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var options: Options = .{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = "missing-trusted-v2-seed-source",
        .monitor = &monitor,
    };
    for ([_][]const u8{ &.{ 0xc0, 0 }, &.{0xe0}, &.{0xc1}, "" }) |bits| {
        options.verified_pieces = bits;
        const result = serve_with_workspace(io, torrent, options, workspace);
        try std.testing.expectError(error.InvalidResumeBitfield, result);
    }
    options.verified_pieces = &.{0x80};
    options.super_seeding = true;
    const partial = serve_with_workspace(io, torrent, options, workspace);
    try std.testing.expectError(error.SuperSeedingRequiresComplete, partial);
    try std.testing.expect(monitor.snapshot().bound_address == null);
}

fn class_seed_request(fixture: *PartialSeedFixture, kind: tcp.Transport) !bool {
    const address = try fixture.start(false, kind);
    defer fixture.deinit();
    var peer: PartialSeedPeer = .{};
    try peer.connect(address, kind, &fixture.transports[0], fixture.torrent);
    defer peer.close();
    try partial_seed_hello(peer.channel(), fixture.torrent, .{});
    try peer.channel().send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    const response = peer.channel().receive() catch |err| {
        if (err == error.Timeout) return false;
        return err;
    };
    try std.testing.expectEqualStrings("abc", response.piece.block);
    try std.testing.expect(!fixture.workspace.choker.choker.connected(0));
    return true;
}

test "v2 seed classes: local peers bypass zero unchoke slots on TCP and uTP" {
    var registry: @import("peer_classes.zig").Registry = .{};
    var limiter = class_rates.Limiter.init(&registry);
    for ([_]tcp.Transport{ .tcp, .utp }) |kind| {
        var fixture: PartialSeedFixture = .{
            .class_limiter = &limiter,
            .choking = .{ .unchoke_slots_limit = 0 },
        };
        try std.testing.expect(try class_seed_request(&fixture, kind));
    }
}

test "v2 seed classes: a zero TCP class blocks TCP uploads while uTP still serves" {
    var registry: @import("peer_classes.zig").Registry = .{};
    _ = try registry.set(std.testing.io, .tcp, .{ .upload_limit_bytes_s = 0 });
    var limiter = class_rates.Limiter.init(&registry);
    var tcp_fixture: PartialSeedFixture = .{ .class_limiter = &limiter };
    try std.testing.expect(!try class_seed_request(&tcp_fixture, .tcp));
    var utp_fixture: PartialSeedFixture = .{ .class_limiter = &limiter };
    try std.testing.expect(try class_seed_request(&utp_fixture, .utp));
}

fn with_origin(source: Source, origin: ?relay_origins.Origin) Source {
    var result = source;
    result.origin = origin;
    return result;
}
