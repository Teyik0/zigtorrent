const std = @import("std");
const in_place = @import("../io/in_place.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const trust_bundle = @import("../crypto/trust_bundle.zig");
const transfer_rates = @import("transfer_rates.zig");
const class_rates = @import("class_rates.zig");
const peer_classes = @import("peer_classes.zig");
const upload_rates = @import("upload_rates.zig");
const utp_address = @import("../net/utp/address.zig");
const Io = std.Io;
const seed_server = @import("seed_server.zig");
const availability = @import("seed_availability.zig");
const seed_receive = @import("seed_receive.zig");
const super_seed = @import("super_seed.zig");
const tcp = @import("../net/tcp.zig");
const utp = @import("../net/utp/stream.zig");
const mux = @import("../net/utp/multiplexer.zig");
const seed_peers = @import("seed_peers.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const piece_module = @import("../torrent/piece.zig");
const state = @import("../peer/state.zig");
const wire = @import("../peer/message.zig");
const bencode = @import("../bencode.zig");
const handshake = @import("../peer/handshake.zig");
const peer_id_module = @import("../peer/peer_id.zig");
const metadata_service = @import("../peer/metadata_service.zig");
const files_module = @import("../storage/files.zig");
const stream_module = @import("stream.zig");
const progress_module = @import("progress.zig");
const announcer = @import("../tracker/announcer.zig");
const dht_announcer = @import("../dht/announcer.zig");
const dht_message = @import("../dht/message.zig");
const tracker_tiers = @import("../tracker/tiers.zig");
const monitor_module = @import("seed_monitor.zig");
const failure_scope = @import("../net/peer_failure.zig");
const piece_stage = @import("../storage/piece_stage.zig");
const verified_piece = @import("../storage/verified_piece.zig");
const choker_module = @import("choker.zig");
const seed_mode = @import("seed_mode.zig");
const mse = @import("../net/mse/root.zig");
const proxy = @import("../net/proxy/root.zig");
const seed_utp_relay = @import("seed_utp_relay.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const peer_hooks = @import("peer_hooks.zig");
const relay_origins = @import("relay_origins.zig");
const peer_stats = @import("peer_stats.zig");
const seed_relay = @import("seed_relay.zig");
const pex_publish = @import("v2_pex_publish.zig");
const extension = @import("../peer/extension.zig");
const seed_handoff = @import("seed_handoff.zig");

pub const connections_max = 128;
pub const active_connections_max = seed_server.active_connections_max;
pub const peer_nodes_max = @import("../peer/extension.zig").handshake_bytes_max / 2;
pub const peer_frame_bytes_max = @max(
    wire.extension_bytes_max + 6,
    @max(wire.block_bytes_max + 13, tcp.pieces_max / 8 + 5),
);

const peer_nodes_alignment = 64;
const peer_bytes_alignment = 32;

pub const PeerWorkspace = struct {
    bytes: [tcp.piece_bytes_max]u8 align(peer_bytes_alignment),
    frame: [peer_frame_bytes_max]u8,
    receive: [peer_frame_bytes_max]u8,
    available: [tcp.pieces_max / 8]u8,
    advertised: [tcp.pieces_max / 8]u8,
    nodes: [peer_nodes_max]bencode.Node align(peer_nodes_alignment),
    metadata_output: [metadata_service.output_bytes_max]u8,
    stage_workspace: piece_stage.Workspace,
    stage_cache: ?piece_stage.Stage,
    withdrawn_piece: ?u32,
    choke_uploaded_bytes: u64,
    encryption: mse.duplex.Duplex,
    stats: peer_hooks.Peer,
    uploaded_total_bytes: u64,
    downloaded_total_bytes: u64,
};

const StartupNodes = [65536]bencode.Node;
const PeerWorkspaces = struct {
    peers: [active_connections_max]PeerWorkspace,
    transports: [active_connections_max]utp.Workspace,
    multiplexer: mux.Multiplexer,
};
const scratch_bytes_max = @max(@sizeOf(StartupNodes), @sizeOf(PeerWorkspaces));
const scratch_alignment = @max(@alignOf(StartupNodes), @alignOf(PeerWorkspaces));

pub const choker_alignment = 2048;
pub const hot_alignment = 1024;
pub const relay_alignment = 512;
const lazy_alignment = @alignOf(u64);

pub const Workspace = struct {
    super_seed: super_seed.Controller,
    tracker: announcer.Workspace,
    dht: dht_announcer.Workspace,
    scratch: [scratch_bytes_max]u8 align(scratch_alignment),
    storage: files_module.Workspace,
    available: [8192]u8,
    phase: enum { startup, peers } align(hot_alignment),
    arena: ?seed_peers.Arena align(hot_alignment),
    lazy: seed_mode.Shared align(lazy_alignment),
    verified: seed_mode.Verified,
    super_seed_start: super_seed.Start align(hot_alignment),
    choker: choker_module.Shared align(choker_alignment),
    relay: seed_relay.Relay align(relay_alignment),
    registry: pex_publish.Registry,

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

pub const TrackerPolicy = struct {
    fanout: tracker_tiers.Fanout = .{},
    scrape_interval_ms: u32 = 0,
    announce_interval_s_min: u32 = announcer.announce_interval_s_min_default,
    dns_policy: ?*@import("../tracker/dns_policy.zig").Resolver = null,
    external_address: ?*@import("../tracker/external_address.zig").ExternalAddress = null,
    network: @import("../tracker/announce_network.zig").Network = .{},
    jobs: ?*@import("../io/job_pool.zig").Pool = null,
};

pub const Options = struct {
    relay_origins: ?*relay_origins.Table = null,
    pex: bool = true,
    mirror_board: ?*@import("../tracker/tracker_status.zig").Board = null,
    peer_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    encryption: mse.policy.Settings = .{},
    proxy: ?proxy.Config = null,
    tracker_policy: TrackerPolicy = .{},
    incoming_listener: ?@import("incoming_listener.zig").Binding = null,
    peer_inbox: ?*@import("peer_inbox.zig").Inbox = null,
    file_paths: ?*const @import("../storage/file_paths.zig").Mapping = null,

    transport: tcp.Transport = .tcp,
    address: Io.net.IpAddress,
    source_path: []const u8,
    tls_root_der: []const u8 = &.{},
    status: ?*Io.Writer = null,
    timeout_ms: u32 = 30000,
    peer_timeout_ms: u32 = 30000,
    connections_limit: u16 = 1,
    persistent: bool = false,
    super_seeding: bool = false,
    announce_trackers: bool = false,
    outgoing_only: bool = false,
    tracker_timeout_ms: u32 = 3000,
    dht_bootstrap: ?Io.net.IpAddress = null,
    dht_timeout_ms: u32 = 3000,
    live: ?*stream_module.Live = null,
    progress: ?*progress_module.Progress = null,
    monitor: ?*monitor_module.Monitor = null,
    seed_mode: bool = false,
    choking: ?choker_module.Config = null,
    settings_live: ?@import("swarm_settings.zig").Subscription = null,
    upload_requests_max: u32 = upload_rates.requests_max,
    peer_fingerprint: peer_id_module.Fingerprint = .{},
    client_version: extension.ClientVersion = .{},
    class_limiter: ?*class_rates.Limiter = null,
    verified_pieces: ?[]const u8 = null,
    alert_sink: ?*const @import("alerts.zig").Sink = null,
    peer_stats: ?*@import("peer_stats.zig").Table = null,
    storage: files_module.Tuning = .{},
    peers_max: u8 = 0,
    peer_arena: ?seed_peers.Arena = null,
    startup_nodes: []bencode.Node = &.{},
    apply_ip_filter_to_trackers: bool = true,
    ssl_route: ?@import("ssl_torrents.zig").PeerRoute = null,
    bans: ?*const @import("resume_controls.zig").Bans = null,
    host: ?*@import("seed_host.zig").Host = null,
};

pub fn refuse_banned(
    options: Options,
    address: Io.net.IpAddress,
    origin: ?relay_origins.Origin,
) !void {
    const bans = options.bans orelse return;
    if (bans.banned(address)) return error.PeerBanned;
    const real = (origin orelse return).address orelse return;
    if (bans.banned(real)) return error.PeerBanned;
}

pub fn open_outgoing(io: Io, options: Options, dial: tcp_peer.Options) !tcp_peer.Connection {
    const route = options.ssl_route orelse return tcp_peer.Connection.open(io, dial);
    return route.connect(io, .{
        .address = dial.address,
        .timeout = dial.timeout,
        .peer_filter = dial.peer_filter,
    });
}

pub fn tracker_filter(options: Options) ?*@import("../net/ip_filter_controller.zig").Controller {
    return if (options.apply_ip_filter_to_trackers) options.peer_filter else null;
}

pub fn release_startup_nodes(options: Options) void {
    lazy_memory.discard(options.startup_nodes);
}

pub fn startup_buffer(options: Options, workspace_nodes: []bencode.Node) []bencode.Node {
    if (options.startup_nodes.len > workspace_nodes.len) return options.startup_nodes;
    return workspace_nodes;
}

pub const ExistingOptions = struct {
    dynamic_live: ?*const stream_module.Live = null,
    available: ?[]const u8 = null,
    options: Options,
    peer_id: [20]u8,
    catalog: tracker_tiers.Catalog,
    downloaded_bytes: ?*const std.atomic.Value(u64) = null,
    verify_existing: bool = false,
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
        if (relayed_utp(self.session.options) and server.relay == null)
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
        const left_bytes = try availability.v1_left(session.torrent, update_value.available);
        if (super_seed_enabled(session.options) and left_bytes != 0)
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
        try seed_server.serve(self.session, server, serve_client);
    }

    fn enter(self: *Prepared) !void {
        if (self.busy.swap(true, .acq_rel)) return error.EngineBusy;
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
        host.adopt_v1(prepared.session, null);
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
    const layout = try validated_layout(torrent);
    const available = try copy_available(
        torrent,
        existing.dynamic_live,
        existing.available,
        &workspace.available,
    );
    @memset(workspace.available[available.len..], 0);
    try workspace.super_seed_start.begin(&workspace.super_seed, .{
        .enabled = super_seed_enabled(options),
        .piece_count = layout.piece_count,
        .available = available,
    });
    workspace.phase = .startup;
    try prepare_upload_policy(io, options, layout.piece_count, workspace);
    workspace.tracker.catalog = existing.catalog;
    workspace.tracker.reset_records();
    lazy_memory.reset_defaults(@TypeOf(workspace.dht), &workspace.dht);
    var service = try metadata_service.Service.init(
        try torrent.info_bytes(),
        torrent.info_hash,
        startup_buffer(options, workspace.startup_nodes()),
    );
    service.client_version = options.client_version;
    workspace.enter_peers(options.peer_arena);
    release_startup_nodes(options);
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
        .available = available,
        .left_bytes = try availability.v1_left(torrent, available),
        .downloaded_bytes = existing.downloaded_bytes,
        .key = existing.key,
        .dynamic_live = existing.dynamic_live,
        .handoff = existing.handoff,
    } };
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
    const layout = try validated_layout(torrent);
    const trusted = try trusted_available(torrent, options, &workspace.available);
    workspace.phase = .startup;
    try prepare_upload_policy(io, options, layout.piece_count, workspace);
    try workspace.super_seed_start.begin(&workspace.super_seed, .{
        .enabled = super_seed_enabled(options),
        .piece_count = layout.piece_count,
        .available = trusted,
    });
    workspace.tracker.catalog = if (options.announce_trackers)
        try tracker_tiers.Catalog.init(
            torrent,
            startup_buffer(options, workspace.startup_nodes()),
        )
    else
        .{};
    workspace.tracker.reset_records();
    lazy_memory.reset_defaults(@TypeOf(workspace.dht), &workspace.dht);
    var service = try metadata_service.Service.init(
        try torrent.info_bytes(),
        torrent.info_hash,
        startup_buffer(options, workspace.startup_nodes()),
    );
    service.client_version = options.client_version;
    workspace.enter_peers(options.peer_arena);
    release_startup_nodes(options);
    if (options.live) |live| live.publish_metadata(torrent);
    if (options.progress) |progress| {
        progress.metadata(torrent.length_bytes, torrent.piece_count());
        progress.verifying();
    }
    const storage = try files_module.open(io, torrent, options.storage.apply(false, .{
        .path = options.source_path,
        .file_paths = options.file_paths,
        .read_only = true,
        .virtual_padding = true,
    }), &workspace.storage);
    defer if (options.live == null) storage.close(io);
    if (options.live) |live| live.publish_storage(storage);
    try verify_startup(io, storage, torrent, .{
        .workspace = workspace,
        .live = options.live,
        .progress = options.progress,
        .available = trusted,
    }, options);
    const peer_id = session_peer_id(io, options.peer_fingerprint);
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
        .available = trusted,
        .left_bytes = if (trusted) |bits| try availability.v1_left(torrent, bits) else 0,
    };
    if (options.host) |host| return host.adopt_v1(session, options.progress);
    try serve_bound(session);
    if (options.progress) |progress| progress.completed();
}

fn trusted_available(
    torrent: torrent_module.Torrent,
    options: Options,
    output: []u8,
) !?[]const u8 {
    const bits = options.verified_pieces orelse return null;
    const trusted = try trusted_bitfield(torrent.piece_count(), bits);
    const left_bytes = try availability.v1_left(torrent, trusted);
    if (super_seed_enabled(options) and left_bytes != 0)
        return error.SuperSeedingRequiresComplete;
    const available = try availability.copy(.{
        .piece_count = torrent.piece_count(),
        .available = trusted,
    }, output);
    @memset(output[available.len..], 0);
    return available;
}

fn verify_startup(
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    verification: Verification,
    options: Options,
) !void {
    if (verification.available) |bits| {
        try storage.validate_lengths(io);
        return publish_trusted(torrent, bits, verification);
    }
    if (options.seed_mode) {
        try storage.validate_lengths(io);
        return assume_verified(torrent, torrent.piece_count(), options);
    }
    try verify_file(io, storage, torrent, verification);
}

fn publish_trusted(
    torrent: torrent_module.Torrent,
    bits: []const u8,
    verification: Verification,
) !void {
    var verified_bytes: u64 = 0;
    for (0..torrent.piece_count()) |index| {
        if (!availability.has(bits, @intCast(index))) continue;
        const info = try piece_module.info(torrent, @intCast(index));
        if (verification.live) |live| try live.mark_verified(@intCast(index));
        verified_bytes += info.length_bytes;
        if (verification.progress) |progress| progress.set_verified_bytes(verified_bytes);
    }
}

pub fn prepare_upload_policy(
    io: Io,
    options: Options,
    piece_count: u32,
    workspace: anytype,
) !void {
    if (options.seed_mode) try workspace.lazy.reset(piece_count);
    try workspace.verified.reset_now(io, piece_count);
    var seed_bytes: [8]u8 = undefined;
    io.random(&seed_bytes);
    try workspace.choker.reset(
        options.choking orelse .{},
        std.mem.readInt(u64, &seed_bytes, .little),
    );
    workspace.choker.settings_live = options.settings_live;
    workspace.choker.limits = if (options.live) |live| &live.limits else null;
}

pub fn assume_verified(torrent: anytype, piece_count: u32, options: Options) !void {
    if (options.live) |live| {
        for (0..piece_count) |index| try live.mark_verified(@intCast(index));
    }
    if (options.progress) |progress| progress.set_verified_bytes(torrent.length_bytes);
}

pub fn relayed_utp(options: Options) bool {
    return seed_utp_relay.wanted(
        options.transport,
        options.incoming_listener != null,
        options.proxy,
    );
}

pub fn validate_exposure(options: Options) !void {
    const exposure = proxy.exposure(options.proxy);
    const relayed = relayed_utp(options);
    if (options.transport == .utp and !exposure.outgoing_utp and !relayed)
        return error.SourceRouteDenied;
    if (options.dht_bootstrap != null and !exposure.dht) return error.SourceRouteDenied;
    const active = options.proxy orelse return;
    if (relayed or options.outgoing_only) return;
    if (options.announce_trackers and active.route(.tracker_http) != .direct)
        return error.ProxyTransportUnavailable;
}

pub fn utp_bind(
    options: Options,
    multiplexer: *mux.Multiplexer,
    finish_us: ?u64,
) seed_server.UtpBind {
    return .{
        .multiplexer = multiplexer,
        .address = options.address,
        .finish_us = finish_us,
        .peer_filter = options.peer_filter,
        .relay_proxy = if (relayed_utp(options)) options.proxy else null,
    };
}

fn validate_session(torrent: torrent_module.Torrent, options: Options) !void {
    try validate_options(options);
    if (torrent.private_torrent and options.dht_bootstrap != null)
        return error.PrivateTorrentDhtForbidden;
}

pub fn validate_options(options: Options) !void {
    try validate_exposure(options);
    if (options.incoming_listener) |binding|
        if (binding.owner.peer_filter != options.peer_filter) return error.InvalidPeerFilter;
    if (options.transport == .utp) {
        try utp_address.validate_listen(options.address);
        if (!options.persistent and options.timeout_ms > 60000) return error.InvalidTimeout;
    }
    if (options.tls_root_der.len > trust_bundle.bytes_max) return error.InputTooLarge;
    if (options.dht_timeout_ms == 0 or options.dht_timeout_ms > 60000) {
        return error.InvalidTimeout;
    }
    if (options.dht_bootstrap) |bootstrap| {
        dht_message.validate_address(bootstrap) catch return error.InvalidDhtBootstrap;
        if (std.meta.activeTag(bootstrap) != std.meta.activeTag(options.address)) {
            return error.AddressFamilyUnsupported;
        }
    }
    if (options.tracker_timeout_ms == 0 or options.tracker_timeout_ms > 60000) {
        return error.InvalidTimeout;
    }
    if (options.timeout_ms == 0 or options.peer_timeout_ms == 0 or
        options.peer_timeout_ms > 60000)
    {
        return error.InvalidTimeout;
    }
    if (options.connections_limit > connections_max or
        (!options.persistent and options.connections_limit == 0))
    {
        return error.InvalidConnectionLimit;
    }
}

pub const Session = struct {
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
    key: ?u32 = null,
    available: ?[]const u8 = null,
    left_bytes: u64 = 0,
    dynamic_live: ?*const stream_module.Live = null,
    relay: ?*seed_relay.Relay = null,
    publication: ?*pex_publish.Registry = null,
    handoff: ?*seed_handoff.Stash = null,
};

fn copy_available(
    torrent: torrent_module.Torrent,
    live: ?*const stream_module.Live,
    bits: ?[]const u8,
    output: []u8,
) ![]const u8 {
    if (live) |current| {
        const metadata = try current.metadata();
        if (!std.mem.eql(u8, &metadata.info_hash, &torrent.info_hash))
            return error.InfoHashMismatch;
        return availability.capture(current, torrent.piece_count(), output);
    }
    return availability.copy(.{ .piece_count = torrent.piece_count(), .available = bits }, output);
}

fn validated_layout(torrent: torrent_module.Torrent) !wire.Layout {
    if (torrent.pieces.start > torrent.pieces.end or torrent.pieces.end > torrent.source.len or
        (torrent.pieces.end - torrent.pieces.start) % 20 != 0)
        return error.InvalidMetadata;
    const layout = try tcp.layout_for(torrent);
    if (layout.piece_count == 0) {
        if (torrent.length_bytes != 0) return error.InvalidMetadata;
    } else {
        _ = try piece_module.info(torrent, 0);
    }
    return layout;
}

fn duration_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn finish_us_for(io: Io, timeout: Io.Timeout) !u64 {
    const nanos = (try utp.timeout_finish_ns(io, timeout)) orelse return error.InvalidTimeout;
    if (nanos <= 0 or nanos > @as(i96, std.math.maxInt(u64)) * 1000)
        return error.InvalidTimeout;
    return @intCast(@divTrunc(nanos, 1000));
}

pub fn listen_address(options: Options) Io.net.IpAddress {
    if (!options.outgoing_only) return options.address;
    return switch (options.address) {
        .ip4 => .{ .ip4 = .loopback(0) },
        .ip6 => .{ .ip6 = .loopback(0) },
    };
}

fn bind_server(session: Session) !seed_server.Server {
    if (session.options.incoming_listener) |binding| {
        if (session.options.transport != .tcp) return error.InvalidTransportState;
        const route = try binding.owner.acquire(session.io, .{
            .handle = binding.handle,
            .hashes = &.{session.torrent.info_hash},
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
                .address = listen_address(session.options),
                .kernel_backlog = 1,
            }),
        },
    };
    const finish_us: ?u64 = if (session.options.persistent)
        null
    else
        try finish_us_for(session.io, session.timeout);
    const multiplexer = &session.workspace.peers().multiplexer;
    return seed_server.bind_utp(session.io, utp_bind(session.options, multiplexer, finish_us));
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
    tracker: ?announcer.Handle,
    dht: ?Io.Future(void),
    state: seed_server.State(Session, serve_client),

    pub fn open(self: *Hosted) !void {
        const io = self.session.io;
        self.server = try bind_server(self.session);
        errdefer self.server.stop(io) catch {};
        const address = try self.server.address(io);
        const options = self.session.options;
        if (options.progress) |progress| progress.seeding();
        if (options.monitor) |monitor| monitor.publish_listening(address);
        errdefer if (options.monitor) |monitor| monitor.stop_listening();
        if (options.status) |status| {
            try status.print("listening: {f}\n", .{address});
            try status.flush();
        }
        self.tracker = try start_tracker(self.session, address);
        errdefer if (self.tracker) |*task| task.cancel(io);
        self.dht = try start_dht(self.session, address);
        errdefer if (self.dht) |*task| task.cancel(io);
        try seed_server.open(&self.state, try self.published(address), &self.server);
    }

    fn published(self: *Hosted, address: Io.net.IpAddress) !Session {
        const session = self.session;
        var result = session;
        if (!seed_relay.enabled(session.torrent.private_torrent, session.options.proxy != null))
            return result;
        const workspace = session.workspace;
        workspace.relay.init();
        lazy_memory.reset_defaults(pex_publish.Registry, &workspace.registry);
        try workspace.registry.set_listener(session.io, address);
        result.relay = &workspace.relay;
        result.publication = &workspace.registry;
        if (session.options.pex) result.service.pex_id = @import("v2_pex.zig").local_id;
        result.service.holepunch_id = seed_relay.local_holepunch_id;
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
        if (self.dht) |*task| task.cancel(io);
        if (self.tracker) |*task| task.cancel(io);
        const drained = if (served) |_| self.server.drain(io) else |_| {};
        const stopped = self.server.stop(io);
        if (self.session.options.monitor) |monitor| monitor.stop_listening();
        try served;
        try drained;
        try stopped;
    }
};

fn start_tracker(session: Session, address: Io.net.IpAddress) !?announcer.Handle {
    const monitor = session.options.monitor orelse return error.InvalidSeedOptions;
    if (!session.options.announce_trackers) return null;
    return (announcer.Task{
        .io = session.io,
        .workspace = &session.workspace.tracker,
        .tls_root_der = session.options.tls_root_der,
        .monitor = &monitor.tracker,
        .uploaded_bytes = &monitor.uploaded_bytes,
        .downloaded_bytes = session.downloaded_bytes,
        .left_bytes = session.left_bytes,
        .info_hash = session.torrent.info_hash,
        .peer_id = session.peer_id,
        .address = address,
        .timeout_ms = session.options.tracker_timeout_ms,
        .key = session.key orelse std.mem.readInt(u32, session.peer_id[0..4], .little),
        .fanout = session.options.tracker_policy.fanout,
        .dns_policy = session.options.tracker_policy.dns_policy,
        .scrape_interval_ms = session.options.tracker_policy.scrape_interval_ms,
        .announce_interval_s_min = session.options.tracker_policy.announce_interval_s_min,
        .external_address = session.options.tracker_policy.external_address,
        .network = session.options.tracker_policy.network,
        .ip_filter = tracker_filter(session.options),
        .jobs = session.options.tracker_policy.jobs,
    }).start();
}

fn start_dht(session: Session, address: Io.net.IpAddress) !?Io.Future(void) {
    const monitor = session.options.monitor orelse return error.InvalidSeedOptions;
    const bootstrap = session.options.dht_bootstrap orelse return null;
    var node_id: [20]u8 = undefined;
    session.io.random(&node_id);
    return try (dht_announcer.Task{
        .io = session.io,
        .workspace = &session.workspace.dht,
        .monitor = &monitor.dht,
        .info_hash = session.torrent.info_hash,
        .node_id = node_id,
        .bootstrap = bootstrap,
        .address = address,
        .timeout_ms = session.options.dht_timeout_ms,
    }).start();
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
    if (!incoming_admitted(session.options, connection)) return connection.close(session.io);
    const result = switch (connection) {
        .tcp => |connection_value| serve_tcp(session, .{
            .stream = connection_value.stream,
            .filter_lease = connection_value.filter_lease,
            .origin = listener_origin(session.io, session.options, connection_value.stream),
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

pub fn listener_origin(
    io: Io,
    options: Options,
    stream: Io.net.Stream,
) ?relay_origins.Origin {
    const table = options.relay_origins orelse return null;
    return table.lookup(io, stream.socket.address);
}

pub fn incoming_admitted(options: Options, connection: seed_server.Connection) bool {
    if (connection == .outgoing or connection == .handoff) return true;
    if (options.outgoing_only) return false;
    if (connection == .utp and relayed_utp(options)) return options.ssl_route == null;
    if (!proxy.exposure(options.proxy).incoming_peers) return false;
    const route = options.ssl_route orelse return true;
    return switch (connection) {
        .routed_tcp => |accepted| relay_origins.admits_ssl_peer(
            accepted.remote_override,
            route.info_hash,
        ),
        else => false,
    };
}

fn serve_outgoing(
    session: Session,
    address: Io.net.IpAddress,
    index: u8,
    timeout: Io.Timeout,
) !void {
    try refuse_banned(session.options, address, null);
    var source = try peer_source(session, index, timeout);
    source.outgoing_address = address;
    try serve_outgoing_once(session, source, index, timeout);
    if (super_seed_mode_changed(source)) {
        if (outgoing_inbox(session.options)) |inbox| try inbox.push(session.io, address);
    }
}

fn serve_outgoing_once(session: Session, source: Source, index: u8, timeout: Io.Timeout) !void {
    const address = source.outgoing_address orelse return error.InvalidSeedOptions;
    if (session.options.transport == .tcp or session.options.ssl_route != null) {
        var connection = try open_outgoing(session.io, session.options, .{
            .address = address,
            .timeout = timeout,
            .peer_filter = session.options.peer_filter,
            .encryption = tcp_peer.encryption_for(
                session.options.encryption,
                session.torrent.info_hash,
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
            session.torrent.info_hash,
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
        .relay = if (relayed_utp(session.options))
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
        .available = session.available,
        .dynamic_live = session.dynamic_live,
        .peer_id = session.peer_id,
        .deadline = if (session.options.persistent)
            null
        else
            timeout.toTimestamp(session.io) orelse return error.InvalidTimeout,
        .operation_timeout_ms = session.options.peer_timeout_ms,
        .monitor = session.options.monitor,
        .lazy = if (session.options.seed_mode) &session.workspace.lazy else null,
        .verified = &session.workspace.verified,
        .choker = if (session.options.choking != null) &session.workspace.choker else null,
        .upload_requests_max = session.options.upload_requests_max,
        .class_limiter = session.options.class_limiter,
        .hooks = options_hooks(session.options),
        .relay = session.relay,
        .publication = session.publication,
        .publication_index = index,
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
    try refuse_banned(session.options, input.stream.socket.address, input.origin);
    const duplex = &session.workspace.peer(index).encryption;
    defer if (input.slot == null) duplex.clear();
    var prefix = input.prefix;
    var encryption: ?*mse.duplex.Duplex = if (input.slot) |slot| &slot.duplex else null;
    if (prefix == null and session.options.encryption.in_policy != .disabled) {
        const incoming = try tcp_peer.accept_incoming(session.io, input.stream, .{
            .settings = session.options.encryption,
            .info_hashes = &.{session.torrent.info_hash},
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
    try refuse_banned(session.options, transport.address, null);
    const duplex = &session.workspace.peer(index).encryption;
    defer duplex.clear();
    var prefix: ?[handshake.prefix_bytes_len]u8 = null;
    var encryption: ?*mse.duplex.Duplex = null;
    if (session.options.encryption.in_policy != .disabled) {
        const incoming = try tcp_peer.accept_incoming_utp(session.io, &transport, .{
            .settings = session.options.encryption,
            .info_hashes = &.{session.torrent.info_hash},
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

pub fn serve_connection(
    channel_value: tcp.Channel,
    source: Source,
    template: metadata_service.Service,
) !void {
    track_reset(source);
    return track_finish(source, serve_tracked(channel_value, source, template));
}

fn serve_tracked(
    channel_value: tcp.Channel,
    source: Source,
    template: metadata_service.Service,
) !void {
    var channel = channel_value;
    const layout = try validated_layout(source.torrent);
    if (!std.meta.eql(layout, channel.layout)) return error.InvalidLayout;
    const advertised = try copy_available(
        source.torrent,
        source.dynamic_live,
        source.available,
        &source.workspace.advertised,
    );
    var effective = source;
    effective.available = advertised;
    bind_class(&effective, channel);
    source.workspace.stage_cache = null;
    source.workspace.withdrawn_piece = null;
    source.workspace.choke_uploaded_bytes = 0;
    defer if (source.workspace.stage_cache) |*stage| stage.close();
    var pending: [0]?state.Pending = .{};
    var peer = try state.Peer.init(channel.layout, &source.workspace.available, &pending);
    var service = template;
    service.request_queue_max = advertised_request_queue(effective, false);
    service.upload_only = local_upload_only(source.dynamic_live);
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    const fast_capable = source.super_seed == null and source.dynamic_live == null and
        source.super_seed_mode == null;
    if (fast_capable) reserved[7] |= 0x04;
    const remote = try channel.exchange_handshake_features(.{
        .reserved = reserved,
        .info_hash = source.torrent.info_hash,
        .peer_id = source.peer_id,
    });
    if (source.outgoing_address != null and std.mem.eql(u8, &remote.peer_id, &source.peer_id))
        return error.PeerIdMismatch;
    if (super_seed_mode_changed(source)) return;
    if (source.super_seed) |controller| {
        effective.super_seed_lease = try controller.register(source.io, .{
            .index = source.super_seed_index,
            .peer_id = remote.peer_id,
        });
        effective.available = if (source.dynamic_live != null) null else source.available;
        @memset(source.workspace.advertised[0..advertised.len], 0);
    }
    defer if (effective.super_seed_lease) |lease|
        source.super_seed.?.unregister(source.io, lease);
    track_connect(channel, source, remote);
    try seed_relay.register(channel, source, remote);
    defer seed_relay.unregister(source);
    try peer.negotiate_fast(.{ .local = reserved, .remote = remote.reserved });
    channel.fast_enabled = peer.fast_enabled;
    effective.upload_peer = &peer;
    if (peer.fast_enabled) service.request_queue_max = advertised_request_queue(effective, true);
    if (peer.fast_enabled) try channel.send(.{ .bitfield = advertised });
    peer.extensions_enabled = handshake.supports_extensions(remote.reserved);
    if (peer.extensions_enabled) {
        const payload = try service.handshake(&source.workspace.metadata_output);
        try channel.send(.{ .extended = .{ .id = 0, .payload = payload } });
    }
    if (!peer.fast_enabled) try channel.send(.{ .bitfield = advertised });
    try send_allowed_fast(channel, &peer, source.torrent.info_hash);
    try serve_requests(channel, &peer, effective, &service);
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
    track_adopt(source, handed);
    const channel = handed.channel(session.io, .{
        .frame = &source.workspace.frame,
        .layout = session.layout,
        .timeout = timeout,
        .timeout_ms = session.options.peer_timeout_ms,
    });
    return track_finish(source, serve_handed(channel, source, handed, session.service));
}

fn serve_handed(
    channel_value: tcp.Channel,
    source: Source,
    handed: *const seed_handoff.Peer,
    template: metadata_service.Service,
) !void {
    var channel = channel_value;
    const layout = try validated_layout(source.torrent);
    if (!std.meta.eql(layout, channel.layout)) return error.InvalidLayout;
    const advertised = try copy_available(
        source.torrent,
        source.dynamic_live,
        source.available,
        &source.workspace.advertised,
    );
    var effective = source;
    effective.available = advertised;
    bind_class(&effective, channel);
    if (super_seed_mode_changed(source)) return;
    if (source.super_seed) |controller| {
        effective.super_seed_lease = try controller.register(source.io, .{
            .index = source.super_seed_index,
            .peer_id = handed.remote_peer_id,
        });
        effective.available = if (source.dynamic_live != null) null else source.available;
    }
    defer if (effective.super_seed_lease) |lease|
        source.super_seed.?.unregister(source.io, lease);
    source.workspace.stage_cache = null;
    source.workspace.withdrawn_piece = null;
    source.workspace.choke_uploaded_bytes = 0;
    defer if (source.workspace.stage_cache) |*stage| stage.close();
    var pending: [0]?state.Pending = .{};
    var peer = try handed.adopt(.{
        .layout = channel.layout,
        .available = &source.workspace.available,
        .pending = &pending,
    });
    var service = template;
    service.remote = handed.remote;
    service.request_queue_max = advertised_request_queue(effective, false);
    if (peer.fast_enabled) service.request_queue_max = advertised_request_queue(effective, true);
    service.upload_only = local_upload_only(source.dynamic_live);
    channel.fast_enabled = peer.fast_enabled;
    try seed_relay.register(channel, source, handed.remote_handshake());
    defer seed_relay.unregister(source);
    effective.upload_peer = &peer;
    if (peer.extensions_enabled) {
        const payload = try service.handshake(&source.workspace.metadata_output);
        try channel.send(.{ .extended = .{ .id = 0, .payload = payload } });
        try seed_relay.extension_handshake(source, &service.remote);
    }
    try serve_requests(channel, &peer, effective, &service);
}

pub fn options_hooks(options: Options) peer_hooks.Hooks {
    return .{ .alert_sink = options.alert_sink, .peer_stats = options.peer_stats };
}

pub fn track_reset(source: anytype) void {
    source.workspace.stats = .{};
    source.workspace.uploaded_total_bytes = 0;
    if (@hasField(@TypeOf(source.workspace.*), "downloaded_total_bytes"))
        source.workspace.downloaded_total_bytes = 0;
}

pub fn track_adopt(source: anytype, handed: *seed_handoff.Peer) void {
    source.workspace.stats = handed.stats;
    source.workspace.uploaded_total_bytes = handed.uploaded_total_bytes;
    source.workspace.downloaded_total_bytes = handed.downloaded_total_bytes;
    handed.stats = .{};
}

pub fn track_connect(channel: tcp.Channel, source: anytype, remote: handshake.Handshake) void {
    const routed = source.origin;
    const transport: ?relay_origins.Transport = if (routed) |origin| origin.transport else null;
    const endpoint = if (routed) |origin| origin.address else null;
    const address = endpoint orelse
        seed_relay.remote_endpoint(channel, source.outgoing_address) orelse return;
    const encryption = channel.encryption;
    source.workspace.stats.connect(source.io, source.hooks, .{
        .endpoint = address,
        .utp = channel.utp != null or transport == .utp,
        .ssl = transport == .ssl,
        .i2p = transport == .i2p,
        .rtc = transport == .rtc,
        .outgoing = source.outgoing_address != null or
            if (routed) |origin| !origin.flags.incoming else false,
        .encrypted = encryption != null,
        .rc4 = if (encryption) |duplex| duplex.mode == .rc4 else false,
        .source = if (source.outgoing_address == null) peer_stats.Source.incoming else 0,
    });
    source.workspace.stats.identify(source.io, &remote.peer_id, "");
}

pub fn track_update(source: anytype, peer: *const state.Peer) void {
    const Space = @TypeOf(source.workspace.*);
    source.workspace.stats.update(source.io, peer, .{
        .uploaded_bytes = source.workspace.uploaded_total_bytes,
        .downloaded_bytes = if (@hasField(Space, "downloaded_total_bytes"))
            source.workspace.downloaded_total_bytes
        else
            0,
    });
}

pub fn track_version(source: anytype, remote: *const extension.State) void {
    source.workspace.stats.identify_version(source.io, remote.client_version());
}

pub fn track_finish(source: anytype, result: anyerror!void) anyerror!void {
    result catch |err| {
        source.workspace.stats.disconnect(source.io, err);
        return err;
    };
    source.workspace.stats.disconnect(source.io, null);
}

pub fn bind_class(source: anytype, channel: tcp.Channel) void {
    const limiter = source.class_limiter orelse return;
    const routed: ?relay_origins.Origin = if (@hasField(@TypeOf(source.*), "origin"))
        source.origin
    else
        null;
    const override = if (routed) |origin| origin.address else null;
    const address = source.outgoing_address orelse override orelse
        remote_address(channel) orelse return;
    const routed_utp = if (routed) |origin| origin.transport == .utp else false;
    const transport: peer_classes.Transport = if (channel.utp != null or routed_utp) .utp else .tcp;
    const effective = limiter.resolve(source.io, address, transport);
    source.class_scope = .{ .limiter = limiter, .mask = effective.mask };
    if (effective.ignore_unchoke_slots) source.choker = null;
}

pub fn remote_address(channel: tcp.Channel) ?Io.net.IpAddress {
    if (channel.utp) |transport| return transport.address;
    if (channel.network) |network| return network.stream.socket.address;
    return null;
}

pub fn upload_limited(source: anytype) bool {
    return source.rate_scope != null or source.class_scope != null;
}

pub fn upload_queue(source: anytype) upload_rates.Queue {
    var queue = upload_rates.Queue.init(source.io, source.rate_scope);
    queue.limit = upload_requests_limit(source);
    queue.gate.class = source.class_scope;
    return queue;
}

pub fn upload_requests_limit(source: anytype) u16 {
    return @intCast(std.math.clamp(source.upload_requests_max, 1, upload_rates.requests_max));
}

pub fn advertised_request_queue(source: anytype, fast_enabled: bool) ?u16 {
    const limited: ?u16 = if (upload_limited(source)) upload_requests_limit(source) else null;
    if (!fast_enabled) return limited;
    const fast_max: u16 = @import("../peer/fast.zig").uploads_max;
    return if (limited) |limit| @min(limit, fast_max) else fast_max;
}

pub fn trusted_bitfield(piece_count: u32, bits: []const u8) ![]const u8 {
    if (piece_count > availability.pieces_max) return error.InvalidResumeBitfield;
    const length_bytes = piece_count / 8 + @intFromBool(piece_count % 8 != 0);
    if (bits.len != length_bytes) return error.InvalidResumeBitfield;
    const spare_bits: u3 = @intCast((8 - piece_count % 8) % 8);
    if (spare_bits != 0) {
        const spare_mask = (@as(u8, 1) << spare_bits) - 1;
        if (bits[length_bytes - 1] & spare_mask != 0) return error.InvalidResumeBitfield;
    }
    return bits;
}

pub fn session_peer_id(io: Io, fingerprint: peer_id_module.Fingerprint) [20]u8 {
    var random: [20]u8 = undefined;
    io.random(&random);
    return peer_id_module.fingerprinted(fingerprint, random);
}

pub fn local_peer_id(io: Io) ![20]u8 {
    var random: [peer_id_module.random_bytes_len]u8 = undefined;
    io.random(&random);
    return peer_id_module.generate(.{ .random = random });
}

pub fn local_upload_only(dynamic_live: ?*const stream_module.Live) bool {
    const live = dynamic_live orelse return true;
    return live.verified_complete();
}

pub const Redundancy = struct {
    local_upload_only: bool,
    remote_upload_only: bool,
    message: wire.Message,
};

pub fn redundant_seed_peer(peer: *state.Peer, options: Redundancy) bool {
    if (!options.local_upload_only) return false;
    switch (options.message) {
        .bitfield, .have, .have_all, .extended => {},
        else => return false,
    }
    peer.remote_upload_only = options.remote_upload_only;
    if (!peer.remote_upload_only and !peer.received_message) return false;
    const decision = peer.interest(.{ .local_upload_only = true, .wanted = &.{} }) catch
        return false;
    return decision == .disconnect;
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
    const info = try piece_module.info(torrent, index);
    if (bytes.len < info.length_bytes) return error.BufferTooSmall;
    const piece = bytes[0..info.length_bytes];
    const offset = @as(u64, index) * torrent.piece_length_bytes;
    if (try storage.read(io, piece, offset) != piece.len) {
        return error.FileLengthMismatch;
    }
    try piece_module.verify(info, piece);
    return piece;
}

const Verification = struct {
    available: ?[]const u8 = null,
    workspace: *Workspace,
    live: ?*stream_module.Live,
    progress: ?*progress_module.Progress,
};

fn verify_file(
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    options: Verification,
) !void {
    const layout = try validated_layout(torrent);
    if (options.available) |bits| try availability.validate(layout.piece_count, bits);
    var verified_bytes: u64 = 0;
    for (0..layout.piece_count) |index| {
        if (options.available) |bits| {
            if (!availability.has(bits, @intCast(index))) continue;
        }
        const info = try piece_module.info(torrent, @intCast(index));
        if (info.length_bytes > tcp.piece_bytes_max) {
            try verified_piece.verify_storage(
                io,
                storage,
                torrent,
                @intCast(index),
                options.workspace.peer(0).bytes[0..16384],
                std.math.maxInt(i64),
            );
        } else {
            _ = try read_verified_piece(
                io,
                storage,
                torrent,
                @intCast(index),
                &options.workspace.peer(0).bytes,
            );
        }
        options.workspace.verified.mark(@intCast(index));
        if (options.live) |live| try live.mark_verified(@intCast(index));
        verified_bytes += info.length_bytes;
        if (options.progress) |progress| progress.set_verified_bytes(verified_bytes);
    }
    lazy_memory.discard(&options.workspace.peer(0).bytes);
}

pub const Source = struct {
    upload_peer: ?*state.Peer = null,
    super_seed_mode: ?*const super_seed.Mode = null,
    mode_revision: u64 = 0,
    super_seed: ?*super_seed.Controller = null,
    super_seed_index: u8 = 0,
    super_seed_lease: ?super_seed.Lease = null,
    outgoing_address: ?Io.net.IpAddress = null,
    rate_scope: ?transfer_rates.Scope = null,
    class_limiter: ?*class_rates.Limiter = null,
    class_scope: ?class_rates.Scope = null,
    dynamic_live: ?*const stream_module.Live = null,
    available: ?[]const u8 = null,
    lazy: ?*seed_mode.Shared = null,
    verified: ?*seed_mode.Verified = null,
    choker: ?*choker_module.Shared = null,
    upload_requests_max: u32 = upload_rates.requests_max,
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    workspace: *PeerWorkspace,
    peer_id: [20]u8,
    deadline: ?Io.Clock.Timestamp,
    operation_timeout_ms: u32 = 30000,
    monitor: ?*monitor_module.Monitor = null,
    hooks: peer_hooks.Hooks = .{},
    origin: ?relay_origins.Origin = null,
    relay: ?*seed_relay.Relay = null,
    publication: ?*pex_publish.Registry = null,
    publication_index: u8 = 0,
    carried_uploads: ?*const upload_rates.Queue = null,
};

fn serve_requests(
    channel: tcp.Channel,
    peer: *state.Peer,
    source: Source,
    service: *metadata_service.Service,
) !void {
    var uploads = upload_queue(source);
    adopt_uploads(&uploads, source.carried_uploads);
    var publisher: pex_publish.Publisher = .{};
    defer if (source.choker) |choker| choker.disconnect(source.io, source.super_seed_index);
    var receiver = try upload_receiver(channel, source, polling_required(source));
    var announcement: seed_receive.Announcement = .{};
    while (true) {
        if (super_seed_mode_changed(source)) return;
        try publish_super_seed(channel, peer, source, .{
            .dont_have_id = service.remote.dont_have_id,
        });
        try exchange_peers(channel, peer, source, service, &publisher);
        try refresh_upload_choke(channel, peer, source);
        if (uploads_idle(peer)) uploads.clear();
        try flush_uploads(channel, source, &uploads);
        if (uploads.gate.waiting) if (receiver) |*active| {
            if (active.buffered_bytes == 0)
                active.last_receive_ns = Io.Clock.awake.now(source.io).nanoseconds;
        };
        if (source.deadline) |limit| {
            if (limit.clock.now(source.io).nanoseconds >= limit.raw.nanoseconds)
                return error.Timeout;
        }
        if (source.dynamic_live != null and source.super_seed == null) try announcement.publish(
            source.io,
            channel,
            source.dynamic_live.?,
            source.workspace.advertised[0..channel.layout.bitfield_bytes_len()],
        );
        seed_receive.schedule(&receiver, source.io, connection_wake(.{
            .source = source,
            .peer = peer,
            .service = service,
            .publisher = &publisher,
            .uploads = &uploads,
            .announced_last = announcement.sent_last,
        }));
        const message = (poll_message(&receiver, source.io, channel) catch |err| {
            if (err == error.EndOfStream) return;
            return err;
        }) orelse continue;
        defer if (receiver) |*active| active.release();
        const event = try peer.receive(message);
        try update_upload_choke(channel, peer, source);
        if (event == .extended) try serve_extension(channel, source, service, event.extended);
        if (redundant_seed_peer(peer, .{
            .local_upload_only = service.upload_only,
            .remote_upload_only = service.remote.upload_only,
            .message = message,
        })) return;
        if (event == .extended) continue;
        if (event == .upload_cancel) _ = uploads.cancel(event.upload_cancel);
        try peer.send_upload_rejects(channel);
        if (event == .upload_request) {
            if (upload_limited(source)) {
                try uploads.push(channel.layout, event.upload_request);
            } else try send_request(channel, source, event.upload_request);
        }
    }
}

fn polling_required(source: Source) bool {
    return source.dynamic_live != null or upload_limited(source) or
        source.super_seed != null or source.super_seed_mode != null or source.choker != null or
        source.publication != null or source.relay != null;
}

pub fn upload_receiver(
    channel: tcp.Channel,
    source: anytype,
    polling: bool,
) !?seed_receive.Receiver {
    if (!polling) return null;
    return try seed_receive.Receiver.init(
        source.io,
        channel.layout,
        &source.workspace.receive,
        .{ .deadline = source.deadline, .timeout_ms = source.operation_timeout_ms },
    );
}

pub const pex_recheck_ms = 10_000;

pub fn connection_wake(context: anytype) seed_receive.Wake {
    const source = context.source;
    const live_pending = if (source.dynamic_live) |live| !live.verified_complete() else false;
    const busy = context.uploads.count != 0 or context.uploads.gate.waiting or
        context.announced_last != 0 or source.super_seed != null or live_pending;
    const pex_enabled = context.peer.extensions_enabled and !source.torrent.private_torrent and
        context.service.pex_id != 0 and source.publication != null;
    const choker_ms: ?u64 = if (source.choker) |choker| choker.next_round_ms(source.io) else null;
    const pex_ms: ?u64 = if (pex_enabled)
        context.publisher.due_ms(source.io, context.service.remote.pex_id, pex_recheck_ms)
    else
        null;
    return .{
        .busy = busy,
        .signaled = source.relay != null or source.super_seed_mode != null,
        .deadlines_ms = .{ choker_ms, pex_ms },
    };
}

pub fn adopt_uploads(uploads: *upload_rates.Queue, carried: ?*const upload_rates.Queue) void {
    const queue = carried orelse return;
    uploads.requests = queue.requests;
    uploads.head = queue.head;
    uploads.count = queue.count;
}

pub fn exchange_peers(
    channel: tcp.Channel,
    peer: *const state.Peer,
    source: anytype,
    service: *const metadata_service.Service,
    publisher: *pex_publish.Publisher,
) !void {
    track_update(source, peer);
    if (!peer.extensions_enabled or source.torrent.private_torrent) return;
    try seed_relay.flush(channel, source);
    if (service.pex_id == 0) return;
    const registry = source.publication orelse return;
    try publisher.send(source.io, channel, .{
        .registry = registry,
        .index = source.publication_index,
        .remote_id = service.remote.pex_id,
    });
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
    track_version(source, &service.remote);
    try seed_relay.extension_handshake(source, &service.remote);
}

pub fn uploads_idle(peer: *const state.Peer) bool {
    return (!peer.remote_interested or peer.local_choking) and !peer.fast_enabled;
}

pub fn refresh_upload_choke(channel: tcp.Channel, peer: *state.Peer, source: anytype) !void {
    if (source.choker == null) return;
    return update_upload_choke(channel, peer, source);
}

pub fn update_upload_choke(channel: tcp.Channel, peer: *state.Peer, source: anytype) !void {
    const shared = source.choker orelse {
        if (peer.remote_interested and peer.local_choking) {
            try channel.send(.unchoke);
            peer.local_choking = false;
        }
        return;
    };
    const uploaded_bytes = source.workspace.choke_uploaded_bytes;
    source.workspace.choke_uploaded_bytes = 0;
    var pieces_have: u32 = 0;
    for (peer.available) |byte| pieces_have += @popCount(byte);
    const unchoked = try shared.decide(source.io, .{
        .slot = source.super_seed_index,
        .interested = peer.remote_interested,
        .seeding = true,
        .uploaded_bytes = uploaded_bytes,
        .pieces_have = pieces_have,
        .piece_count = channel.layout.piece_count,
        .piece_length_bytes = channel.layout.piece_length_bytes,
    });
    if (unchoked == !peer.local_choking) return;
    if (unchoked) {
        try channel.send(.unchoke);
        peer.local_choking = false;
        return;
    }
    try channel.send(.choke);
    peer.upload_choke();
    try peer.send_upload_rejects(channel);
}

pub fn super_seed_enabled(options: Options) bool {
    return if (options.live) |live|
        live.super_seed_mode.enabled(options.super_seeding)
    else
        options.super_seeding;
}

pub fn super_seed_mode_changed(source: anytype) bool {
    const mode = source.super_seed_mode orelse return false;
    const revision = mode.current();
    if (revision != source.mode_revision) return true;
    if (source.dynamic_live) |live| {
        const count = if (@hasDecl(@TypeOf(source.torrent), "piece_count"))
            source.torrent.piece_count()
        else
            source.torrent.piece_count;
        if (revision != 0 and count > 1) {
            const active = revision & 1 != 0 and live.verified_complete();
            return active != (source.super_seed != null);
        }
    }
    return false;
}

pub fn outgoing_inbox(options: Options) ?*@import("peer_inbox.zig").Inbox {
    return options.peer_inbox orelse if (options.live) |live| &live.peers else null;
}

pub fn publish_super_seed(
    channel: tcp.Channel,
    peer: *state.Peer,
    source: anytype,
    options: struct { dont_have_id: u8 },
) !void {
    const controller = source.super_seed orelse return;
    try controller.publish(
        source.io,
        source.super_seed_lease orelse return error.InvalidSeedOptions,
        channel,
        .{
            .available = peer.available,
            .advertised = source.workspace.advertised[0..channel.layout.bitfield_bytes_len()],
            .dont_have_id = options.dont_have_id,
            .withdrawn_piece = &source.workspace.withdrawn_piece,
        },
    );
}

fn flush_uploads(
    channel: tcp.Channel,
    source: Source,
    uploads: *upload_rates.Queue,
) !void {
    if (source.super_seed != null) {
        if (source.workspace.withdrawn_piece) |index| uploads.cancel_piece(index);
    }
    for (0..upload_rates.requests_max) |_| {
        const request = try uploads.take() orelse return;
        try send_request(channel, source, request);
    }
}

fn poll_message(receiver: *?seed_receive.Receiver, io: Io, channel: tcp.Channel) !?wire.Message {
    if (receiver.*) |*active| return active.poll(io, channel);
    return try channel.receive();
}

fn send_request(channel: tcp.Channel, source: Source, request: wire.Request) !void {
    send_request_unchecked(channel, source, request) catch |err| {
        if (err != error.UploadPieceUnavailable) return err;
        const peer = source.upload_peer orelse return err;
        if (!peer.fast_enabled) return err;
        var ledger = peer.upload_ledger();
        ledger.cancel(request);
        try peer.send_upload_rejects(channel);
    };
}

fn send_request_unchecked(channel: tcp.Channel, source: Source, request: wire.Request) !void {
    if (source.super_seed != null and source.workspace.withdrawn_piece == request.piece_index)
        return;
    if (source.super_seed != null and
        !availability.has(&source.workspace.advertised, request.piece_index))
        return error.UploadPieceUnavailable;
    if (source.dynamic_live) |live| {
        try seed_receive.publish_piece(
            channel,
            live,
            source.workspace.advertised[0..channel.layout.bitfield_bytes_len()],
            request.piece_index,
        );
        const mask = @as(u8, 0x80) >> @as(u3, @intCast(request.piece_index % 8));
        if (live.verified[request.piece_index / 8].load(.acquire) & mask == 0)
            return error.UploadPieceUnavailable;
    }
    if (source.available) |bits| {
        if (!availability.has(bits, request.piece_index)) return error.UploadPieceUnavailable;
    }
    const info = try piece_module.info(source.torrent, request.piece_index);
    if (!try lazy_servable(source, request.piece_index)) return error.UploadPieceUnavailable;
    const block = read_upload_block(source, info, request) catch |err|
        return lazy_failure(source, request.piece_index, err);
    try lazy_passed(source, request.piece_index);
    try send_upload(channel, source.upload_peer, .{ .piece = .{
        .piece_index = request.piece_index,
        .begin_bytes = request.begin_bytes,
        .block = block,
    } });
    try record_upload(source, request);
}

fn read_upload_block(
    source: Source,
    info: piece_module.Info,
    request: wire.Request,
) ![]const u8 {
    if (verified_known(source, info.index)) {
        if (try read_trusted_block(source, request)) |block| return block;
    }
    const block = if (info.length_bytes > tcp.piece_bytes_max)
        try read_staged_block(source, info, request)
    else
        try read_piece_block(source, info, request);
    mark_verified(source, info.index);
    return block;
}

fn read_trusted_block(source: Source, request: wire.Request) !?[]const u8 {
    const block = try verified_piece.read_trusted(source.io, source.storage, source.torrent, .{
        .piece_index = request.piece_index,
        .begin_bytes = request.begin_bytes,
        .length_bytes = request.length_bytes,
    }, source.workspace.bytes[0..request.length_bytes]);
    const piece_start = @as(u64, request.piece_index) * source.torrent.piece_length_bytes;
    if (!source_unchanged(source, piece_start + request.begin_bytes, block.len)) return null;
    return block;
}

fn read_piece_block(
    source: Source,
    info: piece_module.Info,
    request: wire.Request,
) ![]const u8 {
    const piece = try read_verified_piece(
        source.io,
        source.storage,
        source.torrent,
        info.index,
        &source.workspace.bytes,
    );
    return piece[request.begin_bytes..][0..request.length_bytes];
}

pub fn verified_known(source: anytype, index: u32) bool {
    const verified = source.verified orelse return false;
    return verified.has(index);
}

pub fn mark_verified(source: anytype, index: u32) void {
    if (source.verified) |verified| verified.mark(index);
}

pub fn source_unchanged(source: anytype, start_bytes: u64, length_bytes: u64) bool {
    const verified = source.verified orelse return false;
    return switch (source.storage) {
        .single => |file| verified.unchanged(file.stat(source.io) catch return false),
        .multi => |workspace| entries_unchanged(source.io, workspace, verified, .{
            .start_bytes = start_bytes,
            .length_bytes = length_bytes,
        }),
    };
}

const SourceRange = struct { start_bytes: u64, length_bytes: u64 };

fn entries_unchanged(
    io: Io,
    workspace: *files_module.Workspace,
    verified: *const seed_mode.Verified,
    range: SourceRange,
) bool {
    const entries = workspace.active_entries();
    const end_bytes = range.start_bytes +| range.length_bytes;
    var index = files_module.first_entry_at(entries, range.start_bytes);
    while (index < entries.len and entries[index].offset_bytes < end_bytes) : (index += 1) {
        const entry = entries[index];
        if (entry.virtual or entry.length_bytes == 0) continue;
        const stat = files_module.entry_stat(io, workspace, index) catch return false;
        if (!verified.unchanged(stat)) return false;
    }
    return true;
}

pub fn lazy_servable(source: anytype, index: u32) !bool {
    const lazy = source.lazy orelse return true;
    return lazy.servable(source.io, index);
}

pub fn lazy_passed(source: anytype, index: u32) !void {
    const lazy = source.lazy orelse return;
    if (try lazy.needs_check(source.io, index)) _ = try lazy.record(source.io, index, true);
}

pub fn lazy_failure(source: anytype, index: u32, failure: anyerror) anyerror {
    const lazy = source.lazy orelse return failure;
    if (failure != error.HashMismatch) return failure;
    _ = try lazy.record(source.io, index, false);
    return error.UploadPieceUnavailable;
}

pub fn send_allowed_fast(
    channel: tcp.Channel,
    peer: *state.Peer,
    info_hash: [20]u8,
) !void {
    if (!peer.fast_enabled or channel.layout.piece_count == 0) return;
    const address = if (channel.utp) |transport|
        transport.address
    else if (channel.network) |network| network.stream.socket.address else return;
    if (address != .ip4) return;
    const fast = @import("../peer/fast.zig");
    var indices: [fast.generated_count_max]u32 = undefined;
    const allowed = try fast.generate(.{
        .ipv4 = address.ip4.bytes,
        .info_hash = info_hash,
        .piece_count = channel.layout.piece_count,
        .count = @intCast(@min(fast.generated_count_max, channel.layout.piece_count)),
    }, &indices);
    for (allowed) |index| {
        try channel.send(.{ .allowed_fast = index });
        try peer.upload_allowed.add(index);
    }
}

pub fn send_upload(channel: tcp.Channel, peer: ?*state.Peer, message: wire.Message) !void {
    if (peer) |active| return active.send_upload_response(channel, message);
    try channel.send(message);
}

pub fn record_upload(source: anytype, request: wire.Request) !void {
    const Space = @typeInfo(@TypeOf(source.workspace)).pointer.child;
    if (@hasField(Space, "choke_uploaded_bytes"))
        source.workspace.choke_uploaded_bytes +|= request.length_bytes;
    if (@hasField(Space, "uploaded_total_bytes"))
        source.workspace.uploaded_total_bytes +|= request.length_bytes;
    if (source.monitor) |monitor| try monitor.sent(source.io, request.length_bytes);
    if (source.super_seed) |controller| try controller.mark_uploaded(
        source.io,
        source.super_seed_lease orelse return error.InvalidSeedOptions,
        request.piece_index,
    );
}

fn read_staged_block(source: Source, info: piece_module.Info, request: wire.Request) ![]const u8 {
    const workspace = source.workspace;
    if (workspace.stage_cache == null) {
        workspace.stage_cache = try piece_stage.Stage.open(source.io, &workspace.stage_workspace);
    }
    const stage = &workspace.stage_cache.?;
    const finish_ms = try operation_finish_ms(
        source.io,
        source.deadline,
        source.operation_timeout_ms,
    );
    if (!stage.ready() or stage.expected.piece_index != info.index) {
        try stage.load_verified(
            source.storage,
            @as(u64, info.index) * source.torrent.piece_length_bytes,
            .{
                .piece_index = info.index,
                .data_length_bytes = info.length_bytes,
                .sha1 = info.hash,
            },
            finish_ms,
        );
    }
    return stage.read_verified_block(request, workspace.bytes[0..request.length_bytes], finish_ms);
}

pub fn operation_finish_ms(io: Io, hard_deadline: ?Io.Clock.Timestamp, timeout_ms: u32) !i64 {
    if (timeout_ms == 0 or timeout_ms > 60000) return error.InvalidTimeout;
    const now = Io.Clock.awake.now(io).toMilliseconds();
    var finish = now + timeout_ms;
    if (hard_deadline) |limit| {
        if (limit.clock != .awake) return error.InvalidTimeout;
        finish = @min(finish, limit.raw.toMilliseconds());
    }
    if (finish <= now) return error.Timeout;
    return finish;
}

pub const ServeFatal = failure_scope.Storage ||
    failure_scope.ErrorSetOf(monitor_module.Monitor.peer_failed) || error{
    HashMismatch,
    UploadIntegrityMismatch,
    InvalidLayout,
    InvalidTimeout,
};

pub fn serve_scope(err: anyerror) failure_scope.Scope {
    return failure_scope.scope(ServeFatal, err);
}

test "seed: persistent options keep a bounded peer timeout and optional total limit" {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var options = Options{ .address = address, .source_path = "source" };
    try validate_options(options);
    options.connections_limit = 0;
    try std.testing.expectError(error.InvalidConnectionLimit, validate_options(options));
    options.persistent = true;
    try validate_options(options);
    options.peer_timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, validate_options(options));
    options.peer_timeout_ms = 60001;
    try std.testing.expectError(error.InvalidTimeout, validate_options(options));
    options.peer_timeout_ms = 60000;
    options.connections_limit = connections_max + 1;
    try std.testing.expectError(error.InvalidConnectionLimit, validate_options(options));
}

test "seed: peer isolation never hides storage integrity cancellation or exhaustion" {
    const isolated = [_]anyerror{
        error.IpAddressBlocked,
        error.PeerBanned,
        error.Timeout,
        error.InvalidProtocol,
        error.InvalidBlockRange,
        error.UploadPieceUnavailable,
        error.MetadataNotNegotiated,
        error.DuplicateKey,
        error.ConnectionResetByPeer,
        error.InvalidRequestQueue,
        error.InvalidListenPort,
        error.UploadRequestsFull,
        error.BufferTooSmall,
    };
    try failure_scope.expect_scopes(ServeFatal, &isolated);
    try failure_scope.expect_scopes(ServeFatal, &failure_scope.remote_samples);
    const fatal = [_]anyerror{
        error.Canceled,
        error.HashMismatch,
        error.FileLengthMismatch,
        error.AccessDenied,
        error.InputOutput,
        error.SystemResources,
        error.CounterExhausted,
    };
    for (fatal) |err| try std.testing.expectEqual(failure_scope.Scope.transfer, serve_scope(err));
}

test "seed: full bitfield pads only unused trailing bits" {
    var output: [2]u8 = undefined;
    try std.testing.expectEqualSlices(u8, "", try full_bitfield(0, &output));
    try std.testing.expectEqualSlices(u8, "\x80", try full_bitfield(1, &output));
    try std.testing.expectEqualSlices(u8, "\xff", try full_bitfield(8, &output));
    try std.testing.expectEqualSlices(u8, "\xff\x80", try full_bitfield(9, &output));
    try std.testing.expectEqualSlices(u8, "\xff\xff", try full_bitfield(16, &output));
    try std.testing.expectError(error.BufferTooSmall, full_bitfield(17, &output));
}

fn super_seed_connect(peer: *PersistentPeer, options: struct {
    transport: tcp.Transport,
    address: Io.net.IpAddress,
    torrent: torrent_module.Torrent,
    identity: u8,
    offered: u32,
}) !void {
    try peer.connect(options.transport, options.address);
    errdefer peer.deinit();
    peer.layout = try tcp.layout_for(options.torrent);
    const channel = peer.channel();
    try channel.exchange_handshake(.{
        .info_hash = options.torrent.info_hash,
        .peer_id = @splat(options.identity),
    });
    try std.testing.expectEqualSlices(u8, &.{0}, (try channel.receive()).bitfield);
    try channel.send(.{ .bitfield = &.{0} });
    try std.testing.expectEqual(options.offered, (try channel.receive()).have);
    try channel.send(.interested);
    try std.testing.expect((try channel.receive()) == .unchoke);
}

fn super_seed_block(peer: *PersistentPeer, options: struct {
    index: u32,
    expected: []const u8,
}) !void {
    const channel = peer.channel();
    try channel.send(.{ .request = .{
        .piece_index = options.index,
        .begin_bytes = 0,
        .length_bytes = @intCast(options.expected.len),
    } });
    const message = try channel.receive();
    try std.testing.expectEqual(options.index, message.piece.piece_index);
    try std.testing.expectEqualSlices(u8, options.expected, message.piece.block);
}

fn super_seed_distribution(transport: tcp.Transport) !void {
    var fixture: PersistentFixture = .{
        .super_seeding = true,
        .payload = "abcdefghijkl",
        .peer_timeout_ms = 3000,
    };
    const torrent = try fixture.start(transport);
    defer fixture.deinit();
    const address = try fixture.address();
    var first: PersistentPeer = .{};
    try super_seed_connect(&first, .{
        .transport = transport,
        .address = address,
        .torrent = torrent,
        .identity = 1,
        .offered = 0,
    });
    defer first.deinit();
    var second: PersistentPeer = .{};
    try super_seed_connect(&second, .{
        .transport = transport,
        .address = address,
        .torrent = torrent,
        .identity = 2,
        .offered = 1,
    });
    defer second.deinit();
    try super_seed_block(&first, .{ .index = 0, .expected = "abc" });
    try first.channel().send(.{ .have = 0 });
    var waiting = first.channel();
    if (waiting.network) |*network| network.timeout = duration_ms(50);
    if (waiting.utp != null) waiting.utp_timeout = duration_ms(50);
    try std.testing.expectError(error.Timeout, waiting.receive());
    try second.channel().send(.{ .have = 0 });
    try std.testing.expectEqual(@as(u32, 2), (try first.channel().receive()).have);
    try super_seed_block(&second, .{ .index = 1, .expected = "def" });
    try second.channel().send(.{ .have = 1 });
    try first.channel().send(.{ .have = 1 });
    try std.testing.expectEqual(@as(u32, 3), (try second.channel().receive()).have);
    try super_seed_block(&first, .{ .index = 2, .expected = "ghi" });
    try super_seed_block(&second, .{ .index = 3, .expected = "jkl" });
    try await_uploaded(&fixture.monitor, 12);
    try std.testing.expectEqual(@as(u64, 12), fixture.monitor.snapshot().uploaded_bytes);
}

test "super seed: v1 TCP and uTP advertise empty and gate new HAVE on cross-peer propagation" {
    try super_seed_distribution(.tcp);
    try super_seed_distribution(.utp);
}

test "seed: per-peer parser admits the densest bounded extension handshake" {
    var source: [extension.handshake_bytes_max]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    try writer.writeAll("d1:xl");
    const strings_count = (source.len - 7) / 2;
    for (0..strings_count) |_| try writer.writeAll("0:");
    try writer.writeAll("ee");
    var nodes: [peer_nodes_max]bencode.Node = undefined;
    var remote: extension.State = .{};
    try remote.apply(writer.buffered(), &nodes);
    try std.testing.expectEqual(@as(usize, 4095), writer.end);
    try std.testing.expect(peer_frame_bytes_max >= wire.extension_bytes_max + 6);
    try std.testing.expect(peer_frame_bytes_max >= extension.handshake_bytes_max + 6);
    try std.testing.expect(peer_frame_bytes_max >= wire.block_bytes_max + 13);
    try std.testing.expect(peer_frame_bytes_max >= metadata_service.output_bytes_max + 6);
    try std.testing.expect(peer_frame_bytes_max >= tcp.pieces_max / 8 + 5);
}

test "seed: disk operations renew bounded deadlines without extending a hard limit" {
    const io = std.testing.io;
    const first = try operation_finish_ms(io, null, 500);
    try io.sleep(.fromMilliseconds(10), .awake);
    try std.testing.expect(try operation_finish_ms(io, null, 500) > first);
    const raw = Io.Timestamp{ .nanoseconds = @as(i96, first) * 1000000 };
    const limit = Io.Clock.Timestamp{ .clock = .awake, .raw = raw };
    try std.testing.expectEqual(first, try operation_finish_ms(io, limit, 1000));
    const expired = Io.Clock.Timestamp{ .clock = .awake, .raw = .zero };
    try std.testing.expectError(error.Timeout, operation_finish_ms(io, expired, 500));
    try std.testing.expectError(error.InvalidTimeout, operation_finish_ms(io, null, 0));
    try std.testing.expectError(error.InvalidTimeout, operation_finish_ms(io, null, 60001));
}

const PersistentFixture = struct {
    const ServeResult = @typeInfo(@TypeOf(serve_with_workspace)).@"fn".return_type.?;
    workspace: *Workspace = undefined,
    temporary: std.testing.TmpDir = undefined,
    source: [256]u8 = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,
    path: [files_module.path_bytes_max]u8 = undefined,
    monitor: monitor_module.Monitor = .{},
    live: stream_module.Live = .{},
    live_inboxes: stream_module.InboxRecords = .{},
    progress: progress_module.Progress = .{},
    peer_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    peer_timeout_ms: u32 = 300,
    super_seeding: bool = false,
    payload: []const u8 = "abc",
    connections_limit: u16 = 0,
    status: ?*Io.Writer = null,
    listen_address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    stored: ?[]const u8 = null,
    verified_pieces: ?[]const u8 = null,
    class_limiter: ?*class_rates.Limiter = null,
    choking: ?choker_module.Config = null,
    encryption: mse.policy.Settings = .{},
    peer_arena: ?seed_peers.Arena = null,
    peers_max: u8 = 0,
    task: ?Io.Future(ServeResult) = null,

    fn start(self: *PersistentFixture, transport: tcp.Transport) !torrent_module.Torrent {
        const io = std.testing.io;
        self.live.bind_inboxes(&self.live_inboxes);
        self.workspace = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        var writer: Io.Writer = .fixed(&self.source);
        try writer.print("d4:infod6:lengthi{d}e4:name4:data12:piece lengthi3e6:pieces{d}:", .{
            self.payload.len, ((self.payload.len + 2) / 3) * 20,
        });
        var offset: usize = 0;
        while (offset < self.payload.len) : (offset += 3) {
            var hash: [20]u8 = undefined;
            const block = self.payload[offset..@min(offset + 3, self.payload.len)];
            std.crypto.hash.Sha1.hash(block, &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        const torrent = try torrent_module.parse(writer.buffered(), .{
            .nodes = self.workspace.begin_startup(),
            .files = &self.files,
            .path_components = &self.paths,
        });
        const file = try self.temporary.dir.createFile(io, "source", .{});
        defer file.close(io);
        try file.writeStreamingAll(io, self.stored orelse self.payload);
        var parent: [files_module.path_bytes_max]u8 = undefined;
        const length = try self.temporary.dir.realPath(io, &parent);
        const path = try std.fmt.bufPrint(&self.path, "{s}/source", .{parent[0..length]});
        self.task = try io.concurrent(serve_with_workspace, .{ io, torrent, Options{
            .transport = transport,
            .peer_filter = self.peer_filter,
            .address = self.listen_address,
            .status = self.status,
            .source_path = path,
            .persistent = true,
            .super_seeding = self.super_seeding,
            .connections_limit = self.connections_limit,
            .peer_timeout_ms = self.peer_timeout_ms,
            .monitor = &self.monitor,
            .live = &self.live,
            .progress = &self.progress,
            .verified_pieces = self.verified_pieces,
            .class_limiter = self.class_limiter,
            .choking = self.choking,
            .encryption = self.encryption,
            .peer_arena = self.peer_arena,
            .peers_max = self.peers_max,
        }, self.workspace });
        return torrent;
    }

    fn address(self: *PersistentFixture) !Io.net.IpAddress {
        const io = std.testing.io;
        const end = Io.Clock.awake.now(io).nanoseconds + 3000000000;
        while (Io.Clock.awake.now(io).nanoseconds < end) {
            const snapshot = self.monitor.snapshot();
            if (snapshot.bound_address) |bound| return bound;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.TestStartTimeout;
    }

    fn deinit(self: *PersistentFixture) void {
        if (self.task) |*task| _ = task.cancel(std.testing.io) catch {};
        self.live.close(std.testing.io);
        self.temporary.cleanup();
        std.testing.allocator.destroy(self.workspace);
    }
};

const PersistentPeer = struct {
    raw: union(enum) { tcp: Io.net.Stream, utp: utp.Stream } = undefined,
    workspace: *utp.Workspace = undefined,
    frame: [peer_frame_bytes_max]u8 = undefined,
    layout: wire.Layout = undefined,

    fn connect(self: *PersistentPeer, transport: tcp.Transport, address: Io.net.IpAddress) !void {
        const io = std.testing.io;
        self.workspace = try std.testing.allocator.create(utp.Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.raw = switch (transport) {
            .tcp => .{ .tcp = try @import("../net/tcp_deadline.zig").connect(
                io,
                address,
                duration_ms(1000),
            ) },
            .utp => .{ .utp = try utp.Stream.connect(io, .{
                .address = address,
                .timeout_ms = 1000,
                .connection_finish_us = try finish_us_for(io, duration_ms(3000)),
            }, self.workspace) },
        };
    }

    fn channel(self: *PersistentPeer) tcp.Channel {
        const io = std.testing.io;
        return switch (self.raw) {
            .tcp => |stream| .{
                .network = .{ .io = io, .stream = stream, .timeout = duration_ms(1000) },
                .frame = &self.frame,
                .layout = self.layout,
            },
            .utp => |*stream| .{
                .utp = stream,
                .utp_timeout = duration_ms(1000),
                .frame = &self.frame,
                .layout = self.layout,
            },
        };
    }

    fn hello(self: *PersistentPeer, torrent: torrent_module.Torrent) !void {
        self.layout = try tcp.layout_for(torrent);
        const channel_value = self.channel();
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        _ = try channel_value.exchange_handshake_features(.{
            .reserved = reserved,
            .info_hash = torrent.info_hash,
            .peer_id = @splat(0x41),
        });
        try std.testing.expect((try channel_value.receive()) == .extended);
        try std.testing.expect((try channel_value.receive()) == .bitfield);
        try channel_value.send(.{ .extended = .{
            .id = 0,
            .payload = "d1:md11:ut_metadatai9eee",
        } });
        try channel_value.send(.{ .extended = .{
            .id = 1,
            .payload = "d8:msg_typei0e5:piecei0ee",
        } });
        const response = (try channel_value.receive()).extended;
        try std.testing.expectEqual(@as(u8, 9), response.id);
        var nodes: [32]bencode.Node = undefined;
        const metadata = try @import("../peer/metadata.zig").decode(response.payload, &nodes);
        try std.testing.expectEqualSlices(u8, try torrent.info_bytes(), metadata.data.block);
        try channel_value.send(.interested);
        try std.testing.expect((try channel_value.receive()) == .unchoke);
    }

    fn request(self: *PersistentPeer) !void {
        const connection = self.channel();
        try connection.send(.{ .request = .{
            .piece_index = 0,
            .begin_bytes = 0,
            .length_bytes = 3,
        } });
        const response = try connection.receive();
        try std.testing.expectEqualStrings("abc", response.piece.block);
    }

    fn deinit(self: *PersistentPeer) void {
        const io = std.testing.io;
        switch (self.raw) {
            .tcp => |stream| stream.close(io),
            .utp => |*stream| {
                stream.finish_or_abort(finish_us_for(io, duration_ms(1000)) catch 0) catch {};
                stream.deinit();
            },
        }
        std.testing.allocator.destroy(self.workspace);
    }
};

const forced_rc4: mse.policy.Settings = .{
    .out_policy = .forced,
    .in_policy = .forced,
    .allowed_level = .rc4,
};

fn utp_fetch(
    fixture: *PersistentFixture,
    torrent: torrent_module.Torrent,
    encryption: mse.policy.Settings,
    name: []const u8,
) !void {
    const io = std.testing.io;
    const utp_download = @import("utp_download.zig");
    const workspace = try std.testing.allocator.create(utp_download.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parent: [files_module.path_bytes_max]u8 = undefined;
    const length = try fixture.temporary.dir.realPath(io, &parent);
    var path: [files_module.path_bytes_max]u8 = undefined;
    try utp_download.fetch(io, torrent, .{
        .address = try fixture.address(),
        .output_path = try std.fmt.bufPrint(&path, "{s}/{s}", .{ parent[0..length], name }),
        .timeout_ms = 4000,
        .encryption = encryption,
    }, workspace);
    var output: [8]u8 = undefined;
    const file = try fixture.temporary.dir.openFile(io, name, .{});
    defer file.close(io);
    const count = try file.readPositionalAll(io, &output, 0);
    try std.testing.expectEqualStrings(fixture.payload, output[0..count]);
}

test "seed MSE: forced RC4 v1 uTP download and plaintext uTP refusal" {
    var fixture: PersistentFixture = .{ .encryption = forced_rc4, .peer_timeout_ms = 2000 };
    const torrent = try fixture.start(.utp);
    defer fixture.deinit();
    try utp_fetch(&fixture, torrent, forced_rc4, "encrypted");
    try await_uploaded(&fixture.monitor, 3);
    try std.testing.expectEqual(@as(u64, 3), fixture.monitor.snapshot().uploaded_bytes);
    const refused = utp_fetch(&fixture, torrent, .{}, "plaintext");
    try std.testing.expect(std.meta.isError(refused));
    try std.testing.expectEqual(@as(u64, 3), fixture.monitor.snapshot().uploaded_bytes);
}

test "seed MSE: enabled uTP policies accept MSE and plaintext downloaders" {
    var fixture: PersistentFixture = .{
        .encryption = .{ .in_policy = .enabled, .out_policy = .enabled, .prefer_rc4 = true },
        .peer_timeout_ms = 2000,
    };
    const torrent = try fixture.start(.utp);
    defer fixture.deinit();
    try utp_fetch(&fixture, torrent, .{ .out_policy = .enabled }, "enabled");
    try utp_fetch(&fixture, torrent, .{}, "plaintext");
}

fn test_persistent_peer(transport: tcp.Transport, ipv6: bool) !void {
    const io = std.testing.io;
    var fixture: PersistentFixture = .{
        .listen_address = if (ipv6) .{ .ip6 = .loopback(0) } else .{ .ip4 = .loopback(0) },
    };
    const torrent = try fixture.start(transport);
    defer fixture.deinit();
    const address = try fixture.address();
    var peer: PersistentPeer = .{};
    try peer.connect(transport, address);
    defer peer.deinit();
    try peer.hello(torrent);
    for (0..4) |_| {
        try io.sleep(.fromMilliseconds(150), .awake);
        try peer.request();
    }
    try std.testing.expectEqual(@as(u32, 1), fixture.monitor.snapshot().active_connections);
    for (0..1000) |_| {
        if (fixture.monitor.snapshot().uploaded_bytes == 12) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(@as(u64, 12), fixture.monitor.snapshot().uploaded_bytes);
    try std.testing.expectError(error.Canceled, fixture.task.?.cancel(io));
    fixture.task = null;
    try std.testing.expect(!fixture.monitor.snapshot().listening);
    try std.testing.expectEqual(@as(u32, 0), fixture.monitor.snapshot().active_connections);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try fixture.live.storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abc", &bytes);
    if (transport == .utp) {
        const rebound = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
        rebound.close(io);
    }
}

test "seed: persistent TCP operations outlive peer timeout and cancellation retains live storage" {
    try test_persistent_peer(.tcp, false);
}

test "seed: persistent uTP operations outlive peer timeout and cancellation retains live storage" {
    try test_persistent_peer(.utp, false);
}

test "seed: an invalid extension handshake ends only that peer and seeding continues" {
    const io = std.testing.io;
    var fixture: PersistentFixture = .{};
    const torrent = try fixture.start(.tcp);
    defer fixture.deinit();
    const address = try fixture.address();
    const payloads = [_][]const u8{ "d4:reqqi0ee", "d1:pi70000ee" };
    for (payloads) |payload| {
        var hostile: PersistentPeer = .{};
        try hostile.connect(.tcp, address);
        defer hostile.deinit();
        hostile.layout = try tcp.layout_for(torrent);
        const channel_value = hostile.channel();
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        _ = try channel_value.exchange_handshake_features(.{
            .reserved = reserved,
            .info_hash = torrent.info_hash,
            .peer_id = @splat(0x42),
        });
        try std.testing.expect((try channel_value.receive()) == .extended);
        try std.testing.expect((try channel_value.receive()) == .bitfield);
        try channel_value.send(.{ .extended = .{ .id = 0, .payload = payload } });
        while (channel_value.receive()) |_| {} else |_| {}
    }
    const end = Io.Clock.awake.now(io).nanoseconds + 3000000000;
    while (fixture.monitor.snapshot().peer_errors < payloads.len) {
        if (Io.Clock.awake.now(io).nanoseconds >= end) return error.TestPeerErrorTimeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    var peer: PersistentPeer = .{};
    try peer.connect(.tcp, address);
    defer peer.deinit();
    try peer.hello(torrent);
    try peer.request();
    try std.testing.expectEqual(@as(u32, payloads.len), fixture.monitor.snapshot().peer_errors);
}

test "seed: persistent uTP peers share one port and isolate an idle replacement" {
    const io = std.testing.io;
    var fixture: PersistentFixture = .{ .peer_timeout_ms = 1000 };
    const torrent = try fixture.start(.utp);
    defer fixture.deinit();
    const address = try fixture.address();
    var first: PersistentPeer = .{};
    try first.connect(.utp, address);
    var first_closed = false;
    defer if (!first_closed) first.deinit();
    try first.hello(torrent);
    var second: PersistentPeer = .{};
    try second.connect(.utp, address);
    defer second.deinit();
    try second.hello(torrent);
    try std.testing.expectEqual(@as(u32, 2), fixture.monitor.snapshot().active_connections);
    try second.request();
    try first.request();
    first.deinit();
    first_closed = true;
    const end = Io.Clock.awake.now(io).nanoseconds + 1000000000;
    while (fixture.monitor.snapshot().active_connections != 1) {
        if (Io.Clock.awake.now(io).nanoseconds >= end) return error.TestCloseTimeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    var idle: PersistentPeer = .{};
    try idle.connect(.utp, address);
    defer idle.deinit();
    for (0..6) |_| {
        try io.sleep(.fromMilliseconds(200), .awake);
        try second.request();
    }
    try std.testing.expectEqual(@as(u32, 3), fixture.monitor.snapshot().connections_accepted);
    try std.testing.expectEqual(@as(u32, 1), fixture.monitor.snapshot().active_connections);
    try std.testing.expectEqual(@as(u32, 1), fixture.monitor.snapshot().peer_errors);
    try await_uploaded(&fixture.monitor, 24);
    try std.testing.expectEqual(@as(u64, 24), fixture.monitor.snapshot().uploaded_bytes);
    try std.testing.expectError(error.Canceled, fixture.task.?.cancel(io));
    fixture.task = null;
    try std.testing.expectEqual(@as(u32, 0), fixture.monitor.snapshot().active_connections);
}

test "seed: a startup arena of eight peer workspaces serves eight concurrent downloaders" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var arena = try seed_peers.Arena.init(allocator, 8);
    defer arena.deinit(allocator);
    var fixture: PersistentFixture = .{
        .peer_timeout_ms = 3000,
        .peer_arena = arena,
        .peers_max = 8,
    };
    try fixture.monitor.set_connection_limit(8);
    const torrent = try fixture.start(.tcp);
    defer fixture.deinit();
    const address = try fixture.address();
    const peers = try allocator.create([8]PersistentPeer);
    defer allocator.destroy(peers);
    var connected: usize = 0;
    defer for (peers[0..connected]) |*peer| peer.deinit();
    for (peers) |*peer| {
        peer.* = .{};
        try peer.connect(.tcp, address);
        connected += 1;
        try peer.hello(torrent);
    }
    try std.testing.expectEqual(@as(u32, 8), fixture.monitor.snapshot().active_connections);
    for (peers) |*peer| try peer.request();
    try await_uploaded(&fixture.monitor, 24);
    try std.testing.expectEqual(@as(u64, 24), fixture.monitor.snapshot().uploaded_bytes);
    try std.testing.expectEqual(@as(u32, 0), fixture.monitor.snapshot().peer_errors);
    try std.testing.expectError(error.Canceled, fixture.task.?.cancel(io));
    fixture.task = null;
}

test "seed: persistent IPv6 uTP renews operations and cancellation preserves storage" {
    try test_persistent_peer(.utp, true);
}

const PartialSeedFixture = struct {
    source: [256]u8 = undefined,
    files: [2]torrent_module.File = undefined,
    paths: [2]bencode.Span = undefined,
    nodes: [64]bencode.Node = undefined,
    input: [128]u8 = undefined,
    output: [256]u8 = undefined,
    frame: [64]u8 = undefined,

    fn torrent(self: *PartialSeedFixture) !torrent_module.Torrent {
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod6:lengthi6e4:name4:data12:piece lengthi3e6:pieces40:");
        for ([_][]const u8{ "abc", "def" }) |bytes| {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(bytes, &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        return torrent_module.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }

    fn cross_file_torrent(self: *PartialSeedFixture) !torrent_module.Torrent {
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod5:filesld6:lengthi2e4:pathl4:lefteed6:lengthi4e");
        try writer.writeAll("4:pathl5:righteee4:name4:data12:piece lengthi3e6:pieces40:");
        for ([_][]const u8{ "abc", "def" }) |bytes| {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(bytes, &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        return torrent_module.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }

    fn exchange(self: *PartialSeedFixture, source: Source, request: ?u32) ![]const u8 {
        const layout = try tcp.layout_for(source.torrent);
        var input: Io.Writer = .fixed(&self.input);
        var encoded: [68]u8 = undefined;
        try input.writeAll(try handshake.encode_handshake(.{
            .info_hash = source.torrent.info_hash,
            .peer_id = @splat(2),
        }, &encoded));
        if (request) |index| {
            try input.writeAll(try wire.encode(.interested, layout, &self.frame));
            try input.writeAll(try wire.encode(.{ .request = .{
                .piece_index = index,
                .begin_bytes = 0,
                .length_bytes = 3,
            } }, layout, &self.frame));
        }
        var reader: Io.Reader = .fixed(input.buffered());
        var writer: Io.Writer = .fixed(&self.output);
        const service = try metadata_service.Service.init(
            try source.torrent.info_bytes(),
            source.torrent.info_hash,
            &self.nodes,
        );
        try serve_connection(.{
            .reader = &reader,
            .writer = &writer,
            .frame = &self.frame,
            .layout = layout,
        }, source, service);
        return writer.buffered();
    }
};

test "seed: partial source advertises exactly its authenticated snapshot" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{});
    defer file.close(io);
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    const output = try fixture.exchange(.{
        .io = io,
        .torrent = torrent,
        .storage = .{ .single = file },
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
        .available = "\x80",
    }, null);
    const message = try wire.decode(output[68..], try tcp.layout_for(torrent));
    try std.testing.expectEqualSlices(u8, "\x80", message.message.bitfield);
}

test "seed: unavailable requests are rejected before reading stored bytes" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{});
    defer file.close(io);
    try file.writeStreamingAll(io, "abcdef");
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.UploadPieceUnavailable, fixture.exchange(.{
        .io = io,
        .torrent = torrent,
        .storage = .{ .single = file },
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
        .available = "\x80",
    }, 1));
}

test "seed: partial verification skips absent pieces and authenticates available bytes" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abc");
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.enter_peers(null);
    try verify_file(io, .{ .single = file }, torrent, .{
        .workspace = workspace,
        .live = null,
        .progress = null,
        .available = "\x80",
    });
    try file.writePositionalAll(io, "xyz", 0);
    try std.testing.expectError(error.HashMismatch, verify_file(io, .{ .single = file }, torrent, .{
        .workspace = workspace,
        .live = null,
        .progress = null,
        .available = "\x80",
    }));
    try verify_file(io, .{ .single = file }, torrent, .{
        .workspace = workspace,
        .live = null,
        .progress = null,
        .available = "\x00",
    });
}

fn wait_seed_address(monitor: *monitor_module.Monitor) !Io.net.IpAddress {
    const io = std.testing.io;
    const finish_ns = Io.Clock.awake.now(io).nanoseconds + 3000000000;
    while (Io.Clock.awake.now(io).nanoseconds < finish_ns) {
        if (monitor.snapshot().bound_address) |address| return address;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestStartTimeout;
}

fn reject_partial_peer(
    transport: tcp.Transport,
    address: Io.net.IpAddress,
    torrent: torrent_module.Torrent,
) !void {
    var peer: PersistentPeer = .{};
    try peer.connect(transport, address);
    defer peer.deinit();
    peer.layout = try tcp.layout_for(torrent);
    const channel = peer.channel();
    try channel.exchange_handshake(.{ .info_hash = torrent.info_hash, .peer_id = @splat(3) });
    try std.testing.expectEqualSlices(u8, "\x80", (try channel.receive()).bitfield);
    try channel.send(.interested);
    try std.testing.expect((try channel.receive()) == .unchoke);
    try channel.send(.{ .request = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    if (channel.receive()) |_| {
        return error.TestExpectedRejection;
    } else |err| {
        try std.testing.expectEqual(failure_scope.Scope.peer, serve_scope(err));
    }
}

fn test_partial_existing(transport: tcp.Transport) !void {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abc");
    try file.sync(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var available: [1]u8 = .{0x80};
    var task = try io.concurrent(serve_existing, .{ io, torrent, files_module.Storage{
        .single = file,
    }, ExistingOptions{
        .options = .{
            .transport = transport,
            .address = .{ .ip4 = .loopback(0) },
            .source_path = "unused",
            .monitor = &monitor,
            .timeout_ms = 3000,
            .persistent = true,
            .connections_limit = 2,
        },
        .peer_id = @splat(1),
        .catalog = .{},
        .available = &available,
        .verify_existing = true,
    }, workspace });
    var joined = false;
    defer if (!joined) {
        _ = task.cancel(io) catch {};
    };
    const address = try wait_seed_address(&monitor);
    available[0] = 0;
    try reject_partial_peer(transport, address, torrent);
    var peer: PersistentPeer = .{};
    try peer.connect(transport, address);
    var closed = false;
    defer if (!closed) peer.deinit();
    peer.layout = try tcp.layout_for(torrent);
    const channel = peer.channel();
    try channel.exchange_handshake(.{ .info_hash = torrent.info_hash, .peer_id = @splat(2) });
    const bitfield = try channel.receive();
    try std.testing.expectEqualSlices(u8, "\x80", bitfield.bitfield);
    try channel.send(.interested);
    try std.testing.expect((try channel.receive()) == .unchoke);
    try peer.request();
    peer.deinit();
    closed = true;
    try task.await(io);
    joined = true;
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().peer_errors);
    try std.testing.expectEqualSlices(u8, "\x80", workspace.available[0..1]);
    for (workspace.available[1..]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
}

test "seed: existing TCP partial snapshot is copied and serves only verified storage" {
    try test_partial_existing(.tcp);
}

test "seed: existing uTP partial snapshot is copied and serves only verified storage" {
    try test_partial_existing(.utp);
}

test "seed: partial cross file pieces authenticate sidecar bytes without ignored files" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.cross_file_torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [files_module.path_bytes_max]u8 = undefined;
    const length = try temporary.dir.realPath(io, &path);
    var output_path: [files_module.path_bytes_max]u8 = undefined;
    const destination = try std.fmt.bufPrint(&output_path, "{s}/output", .{path[0..length]});
    var storage_workspace: files_module.Workspace = .{};
    const storage = try files_module.open(io, torrent, .{
        .path = destination,
        .selected_files = 1,
    }, &storage_workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    try storage.sync(io);
    try std.testing.expect(!storage_workspace.entries[1].materialized);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.enter_peers(null);
    const verification = Verification{
        .workspace = workspace,
        .live = null,
        .progress = null,
        .available = "\x80",
    };
    try verify_file(io, storage, torrent, verification);
    const output = try fixture.exchange(.{
        .io = io,
        .torrent = torrent,
        .storage = storage,
        .workspace = workspace.peer(0),
        .peer_id = @splat(1),
        .deadline = null,
        .available = "\x80",
    }, 0);
    const layout = try tcp.layout_for(torrent);
    const bitfield = try wire.decode(output[68..], layout);
    const unchoke = try wire.decode(output[68 + bitfield.consumed_bytes ..], layout);
    const response = try wire.decode(output[68 + bitfield.consumed_bytes +
        unchoke.consumed_bytes ..], layout);
    try std.testing.expectEqualStrings("abc", response.message.piece.block);
    try storage_workspace.sidecar.?.writePositionalAll(
        io,
        "x",
        files_module.sidecar_header_bytes + 2,
    );
    try std.testing.expectError(
        error.HashMismatch,
        verify_file(io, storage, torrent, verification),
    );
}

test "seed: hostile partial bitmaps and layouts fail before the first wire byte" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{});
    defer file.close(io);
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    var source = Source{
        .io = io,
        .torrent = torrent,
        .storage = .{ .single = file },
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
    };
    source.available = "";
    try std.testing.expectError(error.BufferTooSmall, fixture.exchange(source, null));
    for ([_][]const u8{ "\x81", "\x80\x01" }) |bits| {
        source.available = bits;
        try std.testing.expectError(error.InvalidBitfield, fixture.exchange(source, null));
    }
    var reader: Io.Reader = .fixed("");
    var writer: Io.Writer = .fixed(&fixture.output);
    var layout = try tcp.layout_for(torrent);
    layout.piece_count = 1;
    const service = try metadata_service.Service.init(
        try torrent.info_bytes(),
        torrent.info_hash,
        &fixture.nodes,
    );
    try std.testing.expectError(error.InvalidLayout, serve_connection(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &fixture.frame,
        .layout = layout,
    }, source, service));
    try std.testing.expectEqual(@as(usize, 0), writer.end);
    var invalid = torrent;
    invalid.pieces.start = invalid.pieces.end + 1;
    try std.testing.expectError(error.InvalidMetadata, validated_layout(invalid));
    invalid = torrent;
    invalid.length_bytes += 3;
    try std.testing.expectError(error.InvalidMetadata, validated_layout(invalid));
    const unavailable = serve_scope(error.UploadPieceUnavailable);
    try std.testing.expectEqual(failure_scope.Scope.peer, unavailable);
}

test "seed: borrowed availability survives initialization of remote peer bitfields" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{});
    defer file.close(io);
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.available[0] = 0x80;
    const output = try fixture.exchange(.{
        .io = io,
        .torrent = torrent,
        .storage = .{ .single = file },
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
        .available = workspace.available[0..1],
    }, null);
    const message = try wire.decode(output[68..], try tcp.layout_for(torrent));
    try std.testing.expectEqualSlices(u8, "\x80", message.message.bitfield);
}

fn send_truncated_peer(
    transport: tcp.Transport,
    address_value: Io.net.IpAddress,
    torrent: torrent_module.Torrent,
) !void {
    var peer: PersistentPeer = .{};
    try peer.connect(transport, address_value);
    defer peer.deinit();
    peer.layout = try tcp.layout_for(torrent);
    var bytes: [68]u8 = undefined;
    const encoded = try handshake.encode_handshake(.{
        .info_hash = torrent.info_hash,
        .peer_id = @splat(6),
    }, &bytes);
    try peer.channel().write_all(encoded[0..20]);
}

fn prepared_peer(
    peer: *PersistentPeer,
    torrent: torrent_module.Torrent,
    mask: u8,
    index: u32,
    expected_peer_id: [20]u8,
) !void {
    peer.layout = try tcp.layout_for(torrent);
    const channel = peer.channel();
    const remote = try channel.exchange_handshake_features(.{
        .info_hash = torrent.info_hash,
        .peer_id = @splat(5),
    });
    try std.testing.expectEqualSlices(u8, &expected_peer_id, &remote.peer_id);
    try std.testing.expectEqualSlices(u8, &.{mask}, (try channel.receive()).bitfield);
    try channel.send(.interested);
    try std.testing.expect((try channel.receive()) == .unchoke);
    try channel.send(.{ .request = .{
        .piece_index = index,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    const response = try channel.receive();
    try std.testing.expectEqualStrings(if (index == 0) "abc" else "def", response.piece.block);
}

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
    transport: tcp.Transport,
    mask: u8,
    index: u32,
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
        .available = &.{mask},
    }));
    var peer: PersistentPeer = .{};
    const address_value = try server.address(io);
    if (index == 0) try send_truncated_peer(transport, address_value, prepared.session.torrent);
    try peer.connect(transport, address_value);
    defer peer.deinit();
    try prepared_peer(&peer, prepared.session.torrent, mask, index, prepared.session.peer_id);
    try std.testing.expectError(error.Canceled, task.cancel(io));
    joined = true;
    try std.testing.expect(!prepared.busy.load(.acquire));
    try std.testing.expect((try server.address(io)).eql(&address_value));
}

fn test_prepared_epochs(transport: tcp.Transport) !void {
    const io = std.testing.io;
    var server = try seed_server.Server.bind(io, transport, .{ .ip4 = .loopback(0) });
    defer server.stop(io) catch {};
    const address_value = try server.address(io);
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcBAD");
    try file.sync(io);
    const replacement = try temporary.dir.createFile(io, "replacement", .{ .read = true });
    defer replacement.close(io);
    try replacement.writeStreamingAll(io, "BADdef");
    try replacement.sync(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer {
        server.stop(io) catch {};
        std.testing.allocator.destroy(workspace);
    }
    var monitor: monitor_module.Monitor = .{};
    var prepared = try prepare_existing(io, torrent, .{ .single = file }, .{
        .options = .{
            .transport = transport,
            .address = address_value,
            .source_path = "unused",
            .persistent = true,
            .connections_limit = 0,
            .monitor = &monitor,
        },
        .peer_id = @splat(1),
        .catalog = .{},
        .available = "\x80",
    }, workspace);
    try prepared.attach_server(&server);
    try prepared.attach_server(&server);
    try prepared_epoch(&prepared, &server, transport, 0x80, 0);
    const service_source = prepared.session.service.source.ptr;
    try prepared.update(.{
        .storage = .{ .single = replacement },
        .peer_id = @splat(4),
        .available = "\x40",
    });
    try std.testing.expectEqual(service_source, prepared.session.service.source.ptr);
    try prepared_epoch(&prepared, &server, transport, 0x40, 1);
    try std.testing.expect(monitor.snapshot().peer_errors >= 1);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
    try server.stop(io);
}

test "seed: prepared TCP keeps one listener across cancelled joined epochs" {
    try test_prepared_epochs(.tcp);
}

fn route_prepared_peer(
    prepared: *Prepared,
    listener: *Io.net.Server,
    queue: *@import("incoming_tcp.zig").Queue,
    ticket: @import("incoming_routes.zig").Ticket,
    filter: *@import("../net/ip_filter_controller.zig").Controller,
) !void {
    const io = std.testing.io;
    var peer: PersistentPeer = .{};
    try peer.connect(.tcp, listener.socket.address);
    defer peer.deinit();
    var client = try io.concurrent(prepared_peer, .{
        &peer, prepared.session.torrent, @as(u8, 0x80), @as(u32, 0), prepared.session.peer_id,
    });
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
        .layout = try tcp.layout_for(prepared.session.torrent),
    };
    try channel.read_all(&prefix);
    const decoded = try handshake.decode_prefix(&prefix);
    try std.testing.expectEqualSlices(u8, &prepared.session.torrent.info_hash, &decoded.info_hash);
    try queue.offer(io, ticket, .{
        .stream = stream,
        .prefix = prefix,
        .filter_lease = connection.filter_lease,
    });
    owned = false;
    try client.await(io);
}

test "seed routed TCP: prepared handler serves verified bytes after prefix ownership transfer" {
    const io = std.testing.io;
    const filter = try std.testing.allocator.create(
        @import("../net/ip_filter_controller.zig").Controller,
    );
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    var listener = try seed_server.Server.bind(io, .tcp, .{ .ip4 = .loopback(0) });
    defer listener.stop(io) catch {};
    const address_value = try listener.address(io);
    var queue: @import("incoming_tcp.zig").Queue = .{};
    const ticket: @import("incoming_routes.zig").Ticket = .{
        .index = 0,
        .generation = 1,
        .handle = 1,
    };
    try queue.activate(io, ticket);
    var server: seed_server.Server = .{ .transport = .{ .routed_tcp = .{
        .queue = &queue,
        .ticket = ticket,
        .address = address_value,
    } } };
    defer server.stop(io) catch {};
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcBAD");
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var prepared = try prepare_existing(io, torrent, .{ .single = file }, .{
        .options = .{
            .address = address_value,
            .source_path = "unused",
            .persistent = true,
            .connections_limit = 0,
            .monitor = &monitor,
        },
        .peer_id = @splat(1),
        .catalog = .{},
        .available = "\x80",
        .verify_existing = true,
    }, workspace);
    try prepared.attach_server(&server);
    var task = try io.concurrent(Prepared.run, .{ &prepared, &server });
    defer _ = task.cancel(io) catch {};
    for (0..3) |_|
        try route_prepared_peer(&prepared, &listener.transport.tcp, &queue, ticket, filter);
    try server.stop(io);
    try std.testing.expectError(error.InvalidIncomingRoute, task.await(io));
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
    try std.testing.expect((try listener.address(io)).eql(&address_value));
    const resumed: @import("incoming_routes.zig").Ticket = .{
        .index = 0,
        .generation = 2,
        .handle = 1,
    };
    try queue.activate(io, resumed);
    server = .{ .transport = .{ .routed_tcp = .{
        .queue = &queue,
        .ticket = resumed,
        .address = address_value,
    } } };
    task = try io.concurrent(Prepared.run, .{ &prepared, &server });
    try route_prepared_peer(&prepared, &listener.transport.tcp, &queue, resumed, filter);
    try std.testing.expectError(error.Canceled, task.cancel(io));
    try std.testing.expectEqual(@as(u32, 0), filter.snapshot(io).tcp_connections);
}

test "seed: prepared uTP keeps one listener and dispatcher across cancelled joined epochs" {
    try test_prepared_epochs(.utp);
}

test "seed: prepared updates validate before mutation and reject foreign servers" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{});
    defer file.close(io);
    const replacement = try temporary.dir.createFile(io, "replacement", .{});
    defer replacement.close(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var prepared = try prepare_existing(io, torrent, .{ .single = file }, .{
        .options = .{ .address = .{ .ip4 = .loopback(0) }, .source_path = "unused" },
        .peer_id = @splat(1),
        .catalog = .{},
        .available = "\x80",
    }, workspace);
    var server = try seed_server.Server.bind(io, .tcp, .{ .ip4 = .loopback(0) });
    defer server.stop(io) catch {};
    var foreign = try seed_server.Server.bind(io, .tcp, .{ .ip4 = .loopback(0) });
    defer foreign.stop(io) catch {};
    var wrong = try seed_server.Server.bind(io, .utp, .{ .ip4 = .loopback(0) });
    defer wrong.stop(io) catch {};
    try std.testing.expectError(error.InvalidTransportState, prepared.run(&server));
    try std.testing.expectError(error.InvalidTransportState, prepared.attach_server(&wrong));
    try std.testing.expect(wrong.transport == .udp);
    try prepared.attach_server(&server);
    try std.testing.expectError(error.InvalidTransportState, prepared.attach_server(&foreign));
    try std.testing.expectError(error.InvalidTransportState, prepared.run(&foreign));
    const original_timeout = prepared.session.timeout;
    try std.testing.expectError(error.InvalidBitfield, prepared.update(.{
        .storage = .{ .single = replacement },
        .peer_id = @splat(4),
        .available = "\x81",
    }));
    try std.testing.expectEqual(file.handle, prepared.session.storage.single.handle);
    try std.testing.expectEqualSlices(u8, &@as([20]u8, @splat(1)), &prepared.session.peer_id);
    try std.testing.expectEqualSlices(u8, "\x80", prepared.session.available.?);
    try std.testing.expectEqual(original_timeout, prepared.session.timeout);
    try std.testing.expect(!prepared.busy.load(.acquire));
    try prepared.update(.{
        .storage = .{ .single = replacement },
        .peer_id = @splat(4),
        .available = "\x40",
    });
    try std.testing.expectEqual(replacement.handle, prepared.session.storage.single.handle);
    try std.testing.expectEqualSlices(u8, "\x40", prepared.session.available.?);
    try std.testing.expectEqual(@as(u64, 3), prepared.session.left_bytes);
    try server.stop(io);
    try std.testing.expectError(error.InvalidTransportState, prepared.run(&server));
    try std.testing.expectError(error.InvalidTransportState, prepared.attach_server(&server));
}

test "seed: prepared super-seed updates reject partial availability before mutation" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writePositionalAll(io, "abcdef", 0);
    const replacement = try temporary.dir.createFile(io, "replacement", .{});
    defer replacement.close(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var prepared = try prepare_existing(io, torrent, .{ .single = file }, .{
        .options = .{
            .address = .{ .ip4 = .loopback(0) },
            .source_path = "unused",
            .super_seeding = true,
        },
        .peer_id = @splat(1),
        .catalog = .{},
        .available = &.{0xc0},
        .verify_existing = true,
    }, workspace);
    const original_timeout = prepared.session.timeout;
    try std.testing.expectError(error.SuperSeedingRequiresComplete, prepared.update(.{
        .storage = .{ .single = replacement },
        .peer_id = @splat(4),
        .available = &.{0x80},
    }));
    try std.testing.expectEqual(file.handle, prepared.session.storage.single.handle);
    try std.testing.expectEqual(@as(u8, 1), prepared.session.peer_id[0]);
    try std.testing.expectEqualSlices(u8, &.{0xc0}, prepared.session.available.?);
    try std.testing.expectEqual(original_timeout, prepared.session.timeout);
    try std.testing.expect(!prepared.busy.load(.acquire));
    try prepared.update(.{
        .storage = .{ .single = file },
        .peer_id = @splat(4),
        .available = &.{0xc0},
    });
    try std.testing.expectEqual(@as(u8, 4), prepared.session.peer_id[0]);
}

fn dynamic_peer(
    prepared: *Prepared,
    server: *seed_server.Server,
    transport: tcp.Transport,
    live: *stream_module.Live,
) !void {
    const io = std.testing.io;
    var task = try io.concurrent(Prepared.run, .{ prepared, server });
    var joined = false;
    defer if (!joined) {
        _ = task.cancel(io) catch {};
    };
    try wait_prepared_busy(prepared);
    var peer: PersistentPeer = .{};
    try peer.connect(transport, try server.address(io));
    defer peer.deinit();
    try prepared_peer(&peer, prepared.session.torrent, 0x80, 0, prepared.session.peer_id);
    const channel = peer.channel();
    var encoded: [17]u8 = undefined;
    const request = try wire.encode(.{ .request = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 3,
    } }, channel.layout, &encoded);
    try channel.write_all(request[0..2]);
    try io.sleep(.fromMilliseconds(30), .awake);
    try live.mark_verified(1);
    try std.testing.expectEqual(@as(u32, 1), (try channel.receive()).have);
    try channel.write_all(request[2..]);
    const response = try channel.receive();
    try std.testing.expectEqual(@as(u32, 1), response.piece.piece_index);
    try std.testing.expectEqualStrings("def", response.piece.block);
    try std.testing.expectError(error.Canceled, task.cancel(io));
    joined = true;
}

fn test_dynamic_peer(transport: tcp.Transport) !void {
    const io = std.testing.io;
    var server = try seed_server.Server.bind(io, transport, .{ .ip4 = .loopback(0) });
    defer server.stop(io) catch {};
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcdef");
    try file.sync(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer {
        server.stop(io) catch {};
        std.testing.allocator.destroy(workspace);
    }
    var live: stream_module.Live = .{};
    live.publish_metadata(torrent);
    try live.mark_verified(0);
    var prepared = try prepare_existing(io, torrent, .{ .single = file }, .{
        .options = .{
            .transport = transport,
            .address = try server.address(io),
            .source_path = "unused",
            .persistent = true,
            .connections_limit = 0,
        },
        .peer_id = @splat(1),
        .catalog = .{},
        .available = "\x80",
        .dynamic_live = &live,
    }, workspace);
    try prepared.attach_server(&server);
    try dynamic_peer(&prepared, &server, transport, &live);
}

test "seed: dynamic TCP publishes HAVE while retaining a fragmented request" {
    try test_dynamic_peer(.tcp);
}

test "seed: dynamic uTP publishes HAVE while retaining a fragmented request" {
    try test_dynamic_peer(.utp);
}

test "seed: dynamic source captures live bits and still verifies actual bytes" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcBAD");
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    var live: stream_module.Live = .{};
    live.publish_metadata(torrent);
    try live.mark_verified(0);
    const source = Source{
        .io = io,
        .torrent = torrent,
        .storage = .{ .single = file },
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
        .available = "\xc0",
        .dynamic_live = &live,
    };
    const output = try fixture.exchange(source, null);
    const decoded = try wire.decode(output[68..], try tcp.layout_for(torrent));
    try std.testing.expectEqualSlices(u8, "\x80", decoded.message.bitfield);
    try std.testing.expectError(error.UploadPieceUnavailable, fixture.exchange(source, 1));
    try live.mark_verified(1);
    try std.testing.expectError(error.HashMismatch, fixture.exchange(source, 1));
    live.torrent.info_hash[0] ^= 1;
    try std.testing.expectError(error.InfoHashMismatch, fixture.exchange(source, null));
}

const OutgoingTestListener = union(enum) {
    tcp: Io.net.Server,
    utp: utp.Listener,

    fn bind(transport: tcp.Transport) !OutgoingTestListener {
        const io = std.testing.io;
        return switch (transport) {
            .tcp => .{ .tcp = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}) },
            .utp => .{ .utp = try utp.Listener.init(io, .{
                .address = .{ .ip4 = .loopback(0) },
                .timeout_ms = 3000,
            }) },
        };
    }

    fn address(self: *OutgoingTestListener) Io.net.IpAddress {
        return switch (self.*) {
            .tcp => |server| server.socket.address,
            .utp => |server| server.address,
        };
    }

    fn accept(self: *OutgoingTestListener, peer: *PersistentPeer) !void {
        peer.workspace = try std.testing.allocator.create(utp.Workspace);
        errdefer std.testing.allocator.destroy(peer.workspace);
        peer.raw = switch (self.*) {
            .tcp => |*server| .{ .tcp = try @import("../net/tcp_deadline.zig").accept(
                std.testing.io,
                server,
                duration_ms(3000),
            ) },
            .utp => |*server| .{ .utp = try server.accept(peer.workspace) },
        };
    }

    fn deinit(self: *OutgoingTestListener) void {
        switch (self.*) {
            .tcp => |*server| server.deinit(std.testing.io),
            .utp => |*server| server.deinit(),
        }
    }
};

test "seed outgoing: v1 TCP and uTP initiate exact upload while retaining incoming capacity" {
    for (0..16) |_| {
        for ([_]tcp.Transport{ .tcp, .utp }) |transport| {
            var fixture: PersistentFixture = .{ .peer_timeout_ms = 3000 };
            const torrent = try fixture.start(transport);
            defer fixture.deinit();
            const incoming_address = try fixture.address();
            var listener = try OutgoingTestListener.bind(transport);
            defer listener.deinit();
            try fixture.live.peers.push(std.testing.io, listener.address());
            var peer: PersistentPeer = .{};
            try listener.accept(&peer);
            defer peer.deinit();
            try peer.hello(torrent);
            try peer.request();
            var incoming: PersistentPeer = .{};
            try incoming.connect(transport, incoming_address);
            defer incoming.deinit();
            try incoming.hello(torrent);
            try incoming.request();
            for (0..1000) |_| {
                if (fixture.monitor.snapshot().uploaded_bytes == 6) break;
                try std.testing.io.sleep(.fromMilliseconds(1), .awake);
            }
            const snapshot = fixture.monitor.snapshot();
            try std.testing.expectEqual(@as(u32, 2), snapshot.active_connections);
            try std.testing.expectEqual(@as(u32, 1), snapshot.connections_accepted);
            try std.testing.expectEqual(@as(u64, 6), snapshot.uploaded_bytes);
        }
    }
}

test "seed outgoing: finite peer limit cancels an idle accept and joins after upload" {
    for ([_]tcp.Transport{ .tcp, .utp }) |transport| {
        var fixture: PersistentFixture = .{ .peer_timeout_ms = 3000, .connections_limit = 1 };
        const torrent = try fixture.start(transport);
        defer fixture.deinit();
        _ = try fixture.address();
        var listener = try OutgoingTestListener.bind(transport);
        defer listener.deinit();
        try fixture.live.peers.push(std.testing.io, listener.address());
        var peer: PersistentPeer = .{};
        try listener.accept(&peer);
        var peer_open = true;
        defer if (peer_open) peer.deinit();
        try peer.hello(torrent);
        try peer.request();
        peer.deinit();
        peer_open = false;
        try fixture.task.?.await(std.testing.io);
        try std.testing.expect(!fixture.monitor.snapshot().listening);
        try std.testing.expectEqual(@as(u32, 0), fixture.monitor.snapshot().active_connections);
    }
}

const PublicationGate = struct {
    writer: Io.Writer = .{ .vtable = &.{ .drain = drain }, .buffer = &.{} },
    ready: Io.Event = .unset,
    release: Io.Event = .unset,

    fn drain(writer: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
        const self: *PublicationGate = @fieldParentPtr("writer", writer);
        self.ready.set(std.testing.io);
        self.release.wait(std.testing.io) catch return error.WriteFailed;
        if (data.len == 0) return error.WriteFailed;
        writer.end = 0;
        var length: usize = 0;
        for (data[0 .. data.len - 1]) |part| length += part.len;
        return length + data[data.len - 1].len * splat;
    }
};

test "seed publication: ready listening cannot retain the verifying phase" {
    for ([_]tcp.Transport{ .tcp, .utp }) |transport| {
        var gate: PublicationGate = .{};
        var fixture: PersistentFixture = .{ .status = &gate.writer };
        _ = try fixture.start(transport);
        defer fixture.deinit();
        defer gate.release.set(std.testing.io);
        try gate.ready.wait(std.testing.io);
        try std.testing.expect(fixture.monitor.snapshot().listening);
        const phase = fixture.progress.snapshot().phase;
        try std.testing.expectEqual(progress_module.Phase.seeding, phase);
    }
}

test "super seed: v1 withdrawn data and queued requests are silently dropped" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcdef");
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.stage_cache = null;
    workspace.withdrawn_piece = 0;
    @memset(&workspace.advertised, 0);
    workspace.advertised[0] = 0x80;
    var controller: super_seed.Controller = .{};
    try controller.init(2);
    const source: Source = .{
        .io = io,
        .storage = .{ .single = file },
        .torrent = torrent,
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
        .super_seed = &controller,
        .super_seed_lease = try controller.register(io, .{ .index = 0, .peer_id = @splat(1) }),
    };
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const channel: tcp.Channel = .{
        .writer = &writer,
        .frame = &workspace.frame,
        .layout = try validated_layout(torrent),
    };
    const request: wire.Request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    try send_request(channel, source, request);
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try std.testing.expectError(error.UploadPieceUnavailable, send_request(channel, source, .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 3,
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

fn test_live_super_seed_mode(transport: tcp.Transport) !void {
    const io = std.testing.io;
    var fixture: PersistentFixture = .{ .payload = "abcdef", .peer_timeout_ms = 3000 };
    const torrent = try fixture.start(transport);
    defer fixture.deinit();
    const address = try fixture.address();
    {
        var peer: PersistentPeer = .{};
        try peer.connect(transport, address);
        defer peer.deinit();
        try peer.hello(torrent);
        try peer.request();
        try std.testing.expect(try fixture.live.super_seed_mode.set(io, true));
        try std.testing.expectError(error.EndOfStream, peer.channel().receive());
    }
    {
        var peer: PersistentPeer = .{};
        try super_seed_connect(&peer, .{
            .transport = transport,
            .address = address,
            .torrent = torrent,
            .identity = 0x42,
            .offered = 0,
        });
        defer peer.deinit();
        try super_seed_block(&peer, .{ .index = 0, .expected = "abc" });
        try std.testing.expect(!try fixture.live.super_seed_mode.set(io, false));
        try std.testing.expectError(error.EndOfStream, peer.channel().receive());
    }
    {
        var peer: PersistentPeer = .{};
        try peer.connect(transport, address);
        defer peer.deinit();
        try peer.hello(torrent);
        try peer.request();
    }
    try std.testing.expectEqual(@as(u32, 0), fixture.monitor.snapshot().peer_errors);
    try await_uploaded(&fixture.monitor, 9);
    try std.testing.expectEqual(@as(u64, 9), fixture.monitor.snapshot().uploaded_bytes);
}

test "super seed mode: live TCP changes retire peers and preserve listener and stored data" {
    try test_live_super_seed_mode(.tcp);
}

test "super seed mode: live uTP changes retire peers and preserve listener and stored data" {
    try test_live_super_seed_mode(.utp);
}

fn test_fast_static(transport: tcp.Transport) !void {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abc");
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = try io.concurrent(serve_existing, .{ io, torrent, files_module.Storage{
        .single = file,
    }, ExistingOptions{
        .options = .{
            .transport = transport,
            .address = .{ .ip4 = .loopback(0) },
            .source_path = "unused",
            .monitor = &monitor,
            .timeout_ms = 3000,
            .connections_limit = 1,
        },
        .peer_id = @splat(1),
        .catalog = .{},
        .available = "\x80",
        .verify_existing = true,
    }, workspace });
    defer _ = task.cancel(io) catch {};
    var remote: PersistentPeer = .{};
    try remote.connect(transport, try wait_seed_address(&monitor));
    defer remote.deinit();
    remote.layout = try tcp.layout_for(torrent);
    var channel = remote.channel();
    const hello = try channel.exchange_handshake_features(.{
        .reserved = .{ 0, 0, 0, 0, 0, 0, 0, 4 },
        .info_hash = torrent.info_hash,
        .peer_id = @splat(2),
    });
    try std.testing.expect(handshake.supports_fast(hello.reserved));
    channel.fast_enabled = true;
    try std.testing.expectEqualSlices(u8, "\x80", (try channel.receive()).bitfield);
    try channel.send(.have_none);
    for (0..2) |_| try std.testing.expect((try channel.receive()) == .allowed_fast);
    try channel.send(.{ .request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 } });
    try std.testing.expectEqualStrings("abc", (try channel.receive()).piece.block);
    const absent: wire.Request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 3 };
    try channel.send(.{ .request = absent });
    try std.testing.expectEqual(absent, (try channel.receive()).reject_request);
}

test "fast session: v1 TCP allowed data and unavailable reject while choked" {
    try test_fast_static(.tcp);
}

test "fast session: v1 uTP allowed data and unavailable reject while choked" {
    try test_fast_static(.utp);
}

test "seed IP filter: TCP incoming and outgoing exact uploads retain leases through a live ban" {
    const io = std.testing.io;
    const filter = try std.testing.allocator.create(
        @import("../net/ip_filter_controller.zig").Controller,
    );
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    var fixture: PersistentFixture = .{ .peer_filter = filter, .peer_timeout_ms = 3000 };
    const torrent = try fixture.start(.tcp);
    defer fixture.deinit();
    const address_value = try fixture.address();
    var listener = try OutgoingTestListener.bind(.tcp);
    defer listener.deinit();
    try fixture.live.peers.push(io, listener.address());
    var outgoing: PersistentPeer = undefined;
    in_place.assign_defaults(PersistentPeer, &outgoing);
    try listener.accept(&outgoing);
    defer outgoing.deinit();
    try outgoing.hello(torrent);
    try outgoing.request();
    var incoming: PersistentPeer = undefined;
    in_place.assign_defaults(PersistentPeer, &incoming);
    try incoming.connect(.tcp, address_value);
    defer incoming.deinit();
    try incoming.hello(torrent);
    try incoming.request();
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

test "seed IP filter: uTP accepts a filter and an incompatible shared listener fails" {
    const filter = try std.testing.allocator.create(
        @import("../net/ip_filter_controller.zig").Controller,
    );
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    const options: Options = .{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = "unused",
        .transport = .utp,
        .peer_filter = filter,
    };
    try validate_options(options);
    var listener: @import("incoming_listener.zig").Listener = undefined;
    in_place.assign_defaults(@TypeOf(listener), &listener);
    var mismatch = options;
    mismatch.transport = .tcp;
    mismatch.incoming_listener = .{ .owner = &listener, .handle = 1 };
    try std.testing.expectError(error.InvalidPeerFilter, validate_options(mismatch));
    listener.peer_filter = filter;
    try validate_options(mismatch);
}

const UploadOnlyBuffers = struct {
    input: [256]u8 = undefined,
    output: [1024]u8 = undefined,
    frame: [512]u8 = undefined,
    nodes: [64]bencode.Node = undefined,
};

fn upload_only_exchange(
    buffers: *UploadOnlyBuffers,
    source: Source,
    messages: []const wire.Message,
) ![]const u8 {
    const layout = try tcp.layout_for(source.torrent);
    var input: Io.Writer = .fixed(&buffers.input);
    var encoded: [68]u8 = undefined;
    var reserved: [8]u8 = @splat(0);
    reserved[5] = 0x10;
    try input.writeAll(try handshake.encode_handshake(.{
        .reserved = reserved,
        .info_hash = source.torrent.info_hash,
        .peer_id = @splat(2),
    }, &encoded));
    for (messages) |message| try input.writeAll(try wire.encode(message, layout, &buffers.frame));
    var reader: Io.Reader = .fixed(input.buffered());
    var writer: Io.Writer = .fixed(&buffers.output);
    const service = try metadata_service.Service.init(
        try source.torrent.info_bytes(),
        source.torrent.info_hash,
        &buffers.nodes,
    );
    try serve_connection(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &buffers.frame,
        .layout = layout,
    }, source, service);
    return writer.buffered();
}

test "seed BEP 21: seeds advertise upload_only and close seed or upload-only peers" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcdef");
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    const source: Source = .{
        .io = io,
        .torrent = torrent,
        .storage = .{ .single = file },
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
    };
    const request: wire.Message = .{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    } };
    var buffers: UploadOnlyBuffers = .{};
    const seed_peer = [_]wire.Message{ .{ .bitfield = "\xc0" }, .interested, request };
    const closed = try upload_only_exchange(&buffers, source, &seed_peer);
    try std.testing.expect(std.mem.indexOf(u8, closed, "11:upload_onlyi1e") != null);
    try std.testing.expect(std.mem.indexOf(u8, closed, "abc") == null);
    const upload_only_peer = [_]wire.Message{
        .{ .extended = .{ .id = 0, .payload = "d11:upload_onlyi1ee" } },
        .interested,
        request,
    };
    const rejected = try upload_only_exchange(&buffers, source, &upload_only_peer);
    try std.testing.expect(std.mem.indexOf(u8, rejected, "abc") == null);
    const leecher = [_]wire.Message{ .{ .bitfield = "\x40" }, .interested, request };
    const served = try upload_only_exchange(&buffers, source, &leecher);
    try std.testing.expect(std.mem.indexOf(u8, served, "abc") != null);
}

test "seed BEP 20: local peer ids use the ZigTorrent Azureus prefix" {
    const first = try local_peer_id(std.testing.io);
    try std.testing.expectEqualStrings("-ZT0001-", first[0..8]);
    try std.testing.expect(peer_id_module.is_own(&first));
    try std.testing.expect(local_upload_only(null));
}

fn exchanged_messages(
    output: []const u8,
    layout: wire.Layout,
    messages: []wire.Message,
) ![]wire.Message {
    var offset: usize = 68;
    var count: usize = 0;
    while (offset < output.len) : (count += 1) {
        if (count == messages.len) return error.TestUnexpectedResult;
        const decoded = try wire.decode(output[offset..], layout);
        messages[count] = decoded.message;
        offset += decoded.consumed_bytes;
    }
    return messages[0..count];
}

test "seed mode: lazy verification serves good pieces and drops a corrupt one" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcxyz");
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    const ledger = try std.testing.allocator.create(seed_mode.Shared);
    defer std.testing.allocator.destroy(ledger);
    ledger.* = .{};
    try ledger.reset(2);
    const source: Source = .{
        .io = io,
        .torrent = torrent,
        .storage = .{ .single = file },
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
        .lazy = ledger,
    };
    var messages: [8]wire.Message = undefined;
    const layout = try tcp.layout_for(torrent);
    const served = try exchanged_messages(try fixture.exchange(source, 0), layout, &messages);
    try std.testing.expectEqualStrings("abc", served[served.len - 1].piece.block);
    try std.testing.expect(!try ledger.needs_check(io, 0));
    try std.testing.expectError(error.UploadPieceUnavailable, fixture.exchange(source, 1));
    try std.testing.expect(ledger.recheck_required());
    try std.testing.expect(!try ledger.servable(io, 1));
    try file.writePositionalAll(io, "def", 3);
    try std.testing.expectError(error.UploadPieceUnavailable, fixture.exchange(source, 1));
}

test "seed: a verified piece is served by block reads until its file changes on disk" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcdef");
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    const verified = try std.testing.allocator.create(seed_mode.Verified);
    defer std.testing.allocator.destroy(verified);
    const later_ns = Io.Clock.real.now(io).nanoseconds + std.time.ns_per_hour;
    try verified.reset(2, .fromNanoseconds(later_ns));
    const source: Source = .{
        .io = io,
        .torrent = torrent,
        .storage = .{ .single = file },
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
        .verified = verified,
    };
    var messages: [8]wire.Message = undefined;
    const layout = try tcp.layout_for(torrent);
    const served = try exchanged_messages(try fixture.exchange(source, 0), layout, &messages);
    try std.testing.expectEqualStrings("abc", served[served.len - 1].piece.block);
    try std.testing.expect(verified.has(0) and !verified.has(1));
    try file.writePositionalAll(io, "ABCDEX", 0);
    const trusted = try exchanged_messages(try fixture.exchange(source, 0), layout, &messages);
    try std.testing.expectEqualStrings("ABC", trusted[trusted.len - 1].piece.block);
    verified.epoch = .zero;
    try std.testing.expectError(error.HashMismatch, fixture.exchange(source, 0));
    try std.testing.expectError(error.HashMismatch, fixture.exchange(source, 1));
    try std.testing.expect(!verified.has(1));
}

test "seed choker: a zero slot configuration keeps an interested peer choked" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcdef");
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    var shared: choker_module.Shared = .{};
    try shared.reset(.{ .unchoke_slots_limit = 0 }, 1);
    var source: Source = .{
        .io = io,
        .torrent = torrent,
        .storage = .{ .single = file },
        .workspace = workspace,
        .peer_id = @splat(1),
        .deadline = null,
        .choker = &shared,
    };
    var messages: [8]wire.Message = undefined;
    const layout = try tcp.layout_for(torrent);
    const choked = try exchanged_messages(try fixture.exchange(source, 0), layout, &messages);
    for (choked) |message| try std.testing.expect(message != .unchoke and message != .piece);
    try std.testing.expect(!shared.choker.connected(0));
    try shared.reset(.{}, 1);
    source.choker = &shared;
    const open = try exchanged_messages(try fixture.exchange(source, 0), layout, &messages);
    try std.testing.expect(open[open.len - 2] == .unchoke);
    try std.testing.expectEqualStrings("abc", open[open.len - 1].piece.block);
}

test {
    _ = seed_mode;
    _ = @import("peer_security_test.zig");
}

fn class_source(options: struct {
    torrent: torrent_module.Torrent,
    file: Io.File,
    workspace: *PeerWorkspace,
    limiter: *class_rates.Limiter,
    address: Io.net.IpAddress,
}) Source {
    return .{
        .io = std.testing.io,
        .torrent = options.torrent,
        .storage = .{ .single = options.file },
        .workspace = options.workspace,
        .peer_id = @splat(1),
        .deadline = null,
        .class_limiter = options.limiter,
        .outgoing_address = options.address,
    };
}

fn served_piece(messages: []const wire.Message) ?[]const u8 {
    for (messages) |message| if (message == .piece) return message.piece.block;
    return null;
}

const remote_test_address: Io.net.IpAddress = .{ .ip4 = .{
    .bytes = .{ 203, 0, 113, 9 },
    .port = 6881,
} };
const local_test_address: Io.net.IpAddress = .{ .ip4 = .{
    .bytes = .{ 192, 168, 1, 4 },
    .port = 6881,
} };

test "seed classes: a zero global upload limit queues remote peers while local peers serve" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcdef");
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    var registry: peer_classes.Registry = .{};
    _ = try registry.set(io, .global, .{ .upload_limit_bytes_s = 0 });
    var limiter = class_rates.Limiter.init(&registry);
    var source = class_source(.{
        .torrent = torrent,
        .file = file,
        .workspace = workspace,
        .limiter = &limiter,
        .address = remote_test_address,
    });
    var messages: [8]wire.Message = undefined;
    const layout = try tcp.layout_for(torrent);
    const blocked = try exchanged_messages(try fixture.exchange(source, 0), layout, &messages);
    try std.testing.expect(blocked[blocked.len - 1] == .unchoke);
    try std.testing.expectEqual(@as(?[]const u8, null), served_piece(blocked));
    source.outgoing_address = local_test_address;
    const served = try exchanged_messages(try fixture.exchange(source, 0), layout, &messages);
    try std.testing.expectEqualStrings("abc", served_piece(served).?);
}

test "seed classes: local peers are unchoked without consuming a zero slot choker" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcdef");
    const workspace = try std.testing.allocator.create(PeerWorkspace);
    defer std.testing.allocator.destroy(workspace);
    var registry: peer_classes.Registry = .{};
    var limiter = class_rates.Limiter.init(&registry);
    var shared: choker_module.Shared = .{};
    try shared.reset(.{ .unchoke_slots_limit = 0 }, 1);
    var source = class_source(.{
        .torrent = torrent,
        .file = file,
        .workspace = workspace,
        .limiter = &limiter,
        .address = local_test_address,
    });
    source.choker = &shared;
    var messages: [8]wire.Message = undefined;
    const layout = try tcp.layout_for(torrent);
    const open = try exchanged_messages(try fixture.exchange(source, 0), layout, &messages);
    try std.testing.expect(open[open.len - 2] == .unchoke);
    try std.testing.expectEqualStrings("abc", served_piece(open).?);
    try std.testing.expect(!shared.choker.connected(0));
    try std.testing.expectEqual(@as(u32, 0), shared.choker.unchoked_count());
    source.outgoing_address = remote_test_address;
    const choked = try exchanged_messages(try fixture.exchange(source, 0), layout, &messages);
    for (choked) |message| try std.testing.expect(message != .unchoke and message != .piece);
}

fn class_loopback_served(transport: tcp.Transport, limiter: *class_rates.Limiter) !bool {
    var fixture: PersistentFixture = .{ .class_limiter = limiter };
    const torrent = try fixture.start(transport);
    defer fixture.deinit();
    var peer: PersistentPeer = .{};
    try peer.connect(transport, try fixture.address());
    defer peer.deinit();
    try peer.hello(torrent);
    const connection = peer.channel();
    try connection.send(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 3,
    } });
    const response = connection.receive() catch |err| {
        if (err == error.Timeout) return false;
        return err;
    };
    try std.testing.expectEqualStrings("abc", response.piece.block);
    return true;
}

test "seed classes: a zero TCP class blocks loopback TCP uploads while uTP still serves" {
    const io = std.testing.io;
    var registry: peer_classes.Registry = .{};
    _ = try registry.set(io, .tcp, .{ .upload_limit_bytes_s = 0 });
    var limiter = class_rates.Limiter.init(&registry);
    try std.testing.expect(!try class_loopback_served(.tcp, &limiter));
    try std.testing.expect(try class_loopback_served(.utp, &limiter));
}

test "seed classes: a local loopback peer is unchoked by a zero slot seed choker" {
    var registry: peer_classes.Registry = .{};
    var limiter = class_rates.Limiter.init(&registry);
    var fixture: PersistentFixture = .{
        .class_limiter = &limiter,
        .choking = .{ .unchoke_slots_limit = 0 },
    };
    const torrent = try fixture.start(.tcp);
    defer fixture.deinit();
    var peer: PersistentPeer = .{};
    try peer.connect(.tcp, try fixture.address());
    defer peer.deinit();
    try peer.hello(torrent);
    try peer.request();
    try std.testing.expect(!fixture.workspace.choker.choker.connected(0));
}

test "seed resume: trusted bits skip rehash of corrupt storage and publish verified pieces" {
    const io = std.testing.io;
    var fixture: PersistentFixture = .{
        .payload = "abcdef",
        .stored = "abcXYZ",
        .verified_pieces = &.{0xc0},
    };
    _ = try fixture.start(.tcp);
    defer fixture.deinit();
    _ = try fixture.address();
    try std.testing.expectEqual(@as(u8, 0xc0), fixture.live.verified[0].load(.acquire));
    try std.testing.expectEqual(@as(u64, 6), fixture.progress.snapshot().verified_bytes);
    try std.testing.expectError(error.Canceled, fixture.task.?.cancel(io));
    fixture.task = null;
}

test "seed resume: trusted bitfields require exact length and zero spare bits" {
    try std.testing.expectEqualSlices(u8, &.{0xc0}, try trusted_bitfield(2, &.{0xc0}));
    try std.testing.expectEqualSlices(u8, "", try trusted_bitfield(0, ""));
    try std.testing.expectEqualSlices(u8, &.{0xff}, try trusted_bitfield(8, &.{0xff}));
    try std.testing.expectError(error.InvalidResumeBitfield, trusted_bitfield(2, &.{ 0xc0, 0 }));
    try std.testing.expectError(error.InvalidResumeBitfield, trusted_bitfield(9, &.{0xff}));
    try std.testing.expectError(error.InvalidResumeBitfield, trusted_bitfield(2, &.{0xe0}));
    try std.testing.expectError(error.InvalidResumeBitfield, trusted_bitfield(9, &.{ 0xff, 1 }));
    try std.testing.expectError(error.InvalidResumeBitfield, trusted_bitfield(65537, ""));
}

test "seed resume: invalid trusted bits fail before storage or listener" {
    const io = std.testing.io;
    var fixture: PartialSeedFixture = .{};
    const torrent = try fixture.torrent();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var options: Options = .{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = "missing-trusted-seed-source",
        .monitor = &monitor,
    };
    for ([_][]const u8{ &.{ 0xc0, 0 }, &.{0xe0}, "" }) |bits| {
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

fn with_origin(source: Source, origin: ?relay_origins.Origin) Source {
    var result = source;
    result.origin = origin;
    return result;
}

fn await_uploaded(monitor: *monitor_module.Monitor, bytes: u64) !void {
    const io = std.testing.io;
    const deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 5000;
    while (monitor.snapshot().uploaded_bytes < bytes) {
        if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
}

test "seed tracker: announces carry the BEP 7 ipv4 parameter from the announce network" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    const Script = @import("../tracker/download_lifecycle_test.zig").ScriptHttpTracker;
    const reply = "d8:intervali60e5:peers0:e";
    var remote = try Script.init(io, &.{ reply, reply });
    defer remote.server.deinit(io);
    var tracker = try io.concurrent(Script.serve, .{ &remote, io });
    defer _ = tracker.cancel(io) catch {};
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url(&url_bytes);
    var source: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    try writer.print("d8:announce{d}:{s}", .{ url.len, url });
    try writer.writeAll("4:infod6:lengthi3e4:name4:data12:piece lengthi3e6:pieces20:");
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    try writer.writeAll(&hash);
    try writer.writeAll("ee");
    var nodes: [64]bencode.Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try torrent_module.parse(writer.buffered(), .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = "abc" });
    var parent: [files_module.path_bytes_max]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    var monitor: monitor_module.Monitor = .{};
    var task = try io.concurrent(serve_with_workspace, .{ io, torrent, Options{
        .address = .{ .ip4 = .loopback(0) },
        .source_path = try std.fmt.bufPrint(&path, "{s}/source", .{parent[0..length]}),
        .persistent = true,
        .connections_limit = 0,
        .announce_trackers = true,
        .tracker_timeout_ms = 1000,
        .monitor = &monitor,
        .tracker_policy = .{ .network = .{ .addresses = .{ .ipv4 = .{ 198, 51, 100, 4 } } } },
    }, workspace });
    var task_running = true;
    defer if (task_running) {
        _ = task.cancel(io) catch {};
    };
    const finish_ms = Io.Clock.awake.now(io).toMilliseconds() + 10000;
    while (monitor.tracker.announces.load(.acquire) == 0) {
        if (Io.Clock.awake.now(io).toMilliseconds() >= finish_ms) return error.TestAnnounceTimeout;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    task_running = false;
    _ = task.cancel(io) catch {};
    _ = tracker.cancel(io) catch {};
    const started = remote.request(0);
    try std.testing.expect(std.mem.indexOf(u8, started, "&event=started") != null);
    try std.testing.expect(std.mem.indexOf(u8, started, "&ipv4=198.51.100.4") != null);
}

test "seed SSL admission: only TLS relayed peers of the same torrent reach an SSL seed" {
    const ssl_torrents = @import("ssl_torrents.zig");
    const service = try std.testing.allocator.create(ssl_torrents.Service);
    defer std.testing.allocator.destroy(service);
    const hash: [20]u8 = @splat(7);
    var options: Options = .{ .address = .{ .ip4 = .loopback(0) }, .source_path = "" };
    try std.testing.expect(incoming_admitted(options, .{ .utp = undefined }));
    options.ssl_route = .{ .service = service, .info_hash = hash };
    try std.testing.expect(!incoming_admitted(options, .{ .utp = undefined }));
    var accepted: @import("incoming_tcp.zig").Accepted = .{
        .stream = undefined,
        .prefix = undefined,
    };
    try std.testing.expect(!incoming_admitted(options, .{ .routed_tcp = accepted }));
    accepted.remote_override = .{ .address = null, .transport = .ssl, .ssl_info_hash = hash };
    try std.testing.expect(incoming_admitted(options, .{ .routed_tcp = accepted }));
    accepted.remote_override.?.ssl_info_hash = @splat(8);
    try std.testing.expect(!incoming_admitted(options, .{ .routed_tcp = accepted }));
    accepted.remote_override = .{ .address = null, .transport = .utp };
    try std.testing.expect(!incoming_admitted(options, .{ .routed_tcp = accepted }));
    try std.testing.expect(incoming_admitted(options, .{ .outgoing = .{ .ip4 = .loopback(1) } }));
}

test "seed workspace: startup fields share the first page and the registry abuts availability" {
    const page_bytes = 16 * 1024;
    const choker_end = @offsetOf(Workspace, "choker") + @sizeOf(choker_module.Shared);
    const start_end = @offsetOf(Workspace, "super_seed_start") + @sizeOf(super_seed.Start);
    const registry_end = @offsetOf(Workspace, "registry") + @sizeOf(pex_publish.Registry);
    try std.testing.expect(choker_end <= page_bytes);
    try std.testing.expect(@offsetOf(Workspace, "phase") < page_bytes);
    try std.testing.expect(@offsetOf(Workspace, "arena") < page_bytes);
    try std.testing.expect(start_end <= page_bytes);
    try std.testing.expect(@offsetOf(Workspace, "relay") + 64 <= page_bytes);
    try std.testing.expectEqual(@offsetOf(Workspace, "available"), registry_end);
}

test "seed peer workspace: the piece buffer covers whole pages after the nodes" {
    const page_bytes = 16 * 1024;
    const bytes_offset = @offsetOf(PeerWorkspace, "bytes");
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(PeerWorkspace, "nodes"));
    try std.testing.expectEqual(@as(usize, 0), bytes_offset % page_bytes);
    try std.testing.expectEqual(@as(usize, 0), tcp.piece_bytes_max % page_bytes);
}
