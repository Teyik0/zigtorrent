const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const pex_publish = @import("v2_pex_publish.zig");
const tcp = @import("../net/tcp.zig");
const seed = @import("seed.zig");
const v2_seed = @import("v2_seed.zig");
const auto_seed = @import("auto_seed.zig");
const seed_server = @import("seed_server.zig");
const availability = @import("seed_availability.zig");
const stream = @import("stream.zig");
const controller_module = @import("file_policy.zig");
const monitor_module = @import("seed_monitor.zig");
const storage_module = @import("../storage/files.zig");
const v1 = @import("../torrent/metainfo.zig");
const v2 = @import("../torrent/metainfo_v2.zig");
const dht_announcer = @import("../dht/announcer.zig");
const tracker_announcer = @import("../tracker/announcer.zig");
const incoming_listener = @import("incoming_listener.zig");
const incoming_tcp = @import("incoming_tcp.zig");
const seed_handoff = @import("seed_handoff.zig");

pub const Tracker = struct {
    policy: seed.TrackerPolicy = .{},
    tls_root_der: []const u8 = &.{},
    timeout_ms: u32 = 3000,
    ip_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
};

pub const Config = struct {
    tracker: ?Tracker = null,
    peer_filter: ?*@import("../net/ip_filter_controller.zig").Controller = null,
    encryption: @import("../net/mse/policy.zig").Settings = .{},
    proxy: ?@import("../net/proxy/root.zig").Config = null,
    incoming_listener: ?incoming_listener.Binding = null,
    transport: tcp.Transport = .tcp,
    address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    peer_timeout_ms: u32 = 30000,
    dht_bootstrap: ?Io.net.IpAddress = null,
    dht_timeout_ms: u32 = 3000,
    live: *stream.Live,
    controller: *controller_module.Controller,
    monitor: *monitor_module.Monitor,
    workspace: *auto_seed.Workspace,
    ssl_route: ?@import("ssl_torrents.zig").PeerRoute = null,
    pex: bool = true,
};

const Prepared = union(enum) { none, v1: seed.Prepared, v2: v2_seed.Prepared };

pub const Retired = struct {
    stash: ?*seed_handoff.Stash = null,
    address: ?Io.net.IpAddress = null,
};

fn relayed(config: Config) bool {
    return @import("seed_utp_relay.zig").wanted(
        config.transport,
        config.incoming_listener != null,
        config.proxy,
    );
}

pub const Manager = struct {
    pex: ?*pex_publish.Registry = null,
    config: ?Config = null,
    server: ?seed_server.Server = null,
    bound_address: ?Io.net.IpAddress = null,
    prepared: Prepared = .none,
    future: ?Io.Future(void) = null,
    dht_future: ?Io.Future(void) = null,
    tracker_future: ?tracker_announcer.Handle = null,
    node_id: [20]u8 = undefined,
    identity_ready: bool = false,
    done: std.atomic.Value(bool) = .init(true),
    stop_requested: std.atomic.Value(bool) = .init(false),
    failure: ?anyerror = null,

    pub fn init(config: Config) !Manager {
        if (config.incoming_listener) |binding|
            if (binding.owner.peer_filter != config.peer_filter) return error.InvalidPeerFilter;
        if (config.incoming_listener != null and config.transport != .tcp)
            return error.InvalidTransportState;
        if (config.ssl_route != null and config.transport != .tcp)
            return error.InvalidTransportState;
        if (config.peer_timeout_ms == 0 or config.peer_timeout_ms > 60000)
            return error.InvalidTimeout;
        if (config.dht_timeout_ms == 0 or config.dht_timeout_ms > 60000)
            return error.InvalidTimeout;
        if (config.dht_bootstrap) |bootstrap| {
            try @import("../dht/message.zig").validate_address(bootstrap);
            if (std.meta.activeTag(bootstrap) != std.meta.activeTag(config.address))
                return error.AddressFamilyUnsupported;
        }
        return .{ .config = config };
    }

    pub fn reconfigure(self: *Manager, config: Config) !void {
        std.debug.assert(self.config == null);
        const identity = self.dht_identity();
        const registry = self.pex;
        self.* = try init(config);
        self.adopt_identity(identity);
        self.pex = registry;
        if (registry) |value| in_place.assign_defaults(pex_publish.Registry, value);
    }

    fn adopt_identity(self: *Manager, identity: ?[20]u8) void {
        self.node_id = identity orelse return;
        self.identity_ready = true;
    }

    pub fn require_peer_filter(
        self: *const Manager,
        filter: ?*@import("../net/ip_filter_controller.zig").Controller,
    ) !void {
        const config = self.config orelse return error.InvalidSeedOptions;
        if (filter != null and config.peer_filter != filter) return error.InvalidPeerFilter;
    }

    pub fn ensure_bound(self: *Manager, io: Io) !Io.net.IpAddress {
        const config = self.config orelse return error.InvalidSeedOptions;
        if (!self.identity_ready) {
            io.random(&self.node_id);
            self.identity_ready = true;
        }
        if (self.bound_address) |address| return address;
        if (config.incoming_listener) |binding| {
            const status = binding.owner.snapshot(io);
            if (status.failure) |failure| return failure;
            self.bound_address = status.address orelse return error.InvalidTransportState;
            config.monitor.bound_address = self.bound_address.?;
            return self.bound_address.?;
        }
        self.server = if (relayed(config))
            try seed_server.Server.bind_relayed(io, config.proxy.?)
        else
            try seed_server.Server.bind(io, config.transport, config.address);
        errdefer {
            self.server.?.stop(io) catch {};
            self.server = null;
        }
        try self.server.?.validate_peer_filter(config.peer_filter);
        self.server.?.peer_filter = config.peer_filter;
        self.bound_address = try self.server.?.address(io);
        config.monitor.bound_address = self.bound_address.?;
        return self.bound_address.?;
    }

    pub fn tcp_listen_port(self: *const Manager) ?u16 {
        const config = self.config orelse return null;
        if (config.transport != .tcp) return null;
        const address = self.bound_address orelse return null;
        if (address.getPort() == 0) return null;
        return address.getPort();
    }

    pub fn port(self: *const Manager) !u16 {
        return (self.bound_address orelse return error.StorageNotReady).getPort();
    }

    pub fn prepare_v1(
        self: *Manager,
        io: Io,
        torrent: v1.Torrent,
        storage: storage_module.Storage,
        peer_id: [20]u8,
    ) !void {
        try self.idle(io);
        const config = self.config orelse return error.InvalidSeedOptions;
        if (torrent.private_torrent and config.dht_bootstrap != null)
            return error.PrivateTorrentDhtForbidden;
        _ = try self.ensure_bound(io);
        var bits: [availability.bytes_max]u8 = undefined;
        const available = try availability.capture(config.live, torrent.piece_count(), &bits);
        switch (self.prepared) {
            .none => {
                config.workspace.handoff.reset();
                self.prepared = .{ .v1 = try seed.prepare_existing(io, torrent, storage, .{
                    .options = self.options(config),
                    .peer_id = peer_id,
                    .catalog = .{},
                    .available = available,
                    .dynamic_live = config.live,
                    .handoff = &config.workspace.handoff,
                }, config.workspace.prepare_v1()) };
            },
            .v1 => |*prepared| {
                if (!std.mem.eql(u8, &prepared.session.torrent.info_hash, &torrent.info_hash))
                    return error.InfoHashMismatch;
                try prepared.update(.{
                    .storage = storage,
                    .peer_id = peer_id,
                    .available = available,
                });
            },
            .v2 => return error.UnsupportedFormat,
        }
        try self.attach_prepared(io);
    }

    pub fn prepare_v2(
        self: *Manager,
        io: Io,
        torrent: v2.Torrent,
        storage: storage_module.Storage,
        peer_id: [20]u8,
        discovery_info_hash: [20]u8,
    ) !void {
        try self.idle(io);
        const config = self.config orelse return error.InvalidSeedOptions;
        if (torrent.private_torrent and config.dht_bootstrap != null)
            return error.PrivateTorrentDhtForbidden;
        _ = try self.ensure_bound(io);
        var bits: [availability.bytes_max]u8 = undefined;
        const available = try availability.capture(config.live, torrent.piece_count, &bits);
        switch (self.prepared) {
            .none => {
                config.workspace.handoff.reset();
                self.prepared = .{ .v2 = try v2_seed.prepare_existing(io, torrent, storage, .{
                    .publication = self.pex,
                    .options = self.options(config),
                    .peer_id = peer_id,
                    .discovery_info_hash = discovery_info_hash,
                    .catalog = .{},
                    .available = available,
                    .dynamic_live = config.live,
                    .handoff = &config.workspace.handoff,
                }, config.workspace.prepare_v2()) };
            },
            .v2 => |*prepared| {
                if (!std.mem.eql(u8, &prepared.session.torrent.info_hash, &torrent.info_hash) or
                    !std.mem.eql(u8, &prepared.session.discovery_info_hash.?, &discovery_info_hash))
                    return error.InfoHashMismatch;
                try prepared.update(.{
                    .storage = storage,
                    .peer_id = peer_id,
                    .available = available,
                });
            },
            .v1 => return error.UnsupportedFormat,
        }
        try self.attach_prepared(io);
    }

    fn attach_prepared(self: *Manager, io: Io) !void {
        const config = self.config orelse return error.InvalidSeedOptions;
        if (config.incoming_listener) |binding| {
            if (self.server == null or self.server.?.closed) {
                var hashes: [2][20]u8 = undefined;
                var count: usize = 1;
                switch (self.prepared) {
                    .none => return error.MetadataNotReady,
                    .v1 => |*prepared| hashes[0] = prepared.session.torrent.info_hash,
                    .v2 => |*prepared| {
                        hashes[0] = prepared.session.torrent.info_hash[0..20].*;
                        if (prepared.session.torrent.hybrid) |hybrid| {
                            hashes[1] = hybrid.info_hash;
                            count = 2;
                        }
                    },
                }
                const route = try binding.owner.acquire(io, .{
                    .handle = binding.handle,
                    .hashes = hashes[0..count],
                });
                self.server = .{ .transport = .{ .routed_tcp = .{
                    .queue = route.queue,
                    .ticket = route.ticket,
                    .address = route.address,
                    .listener = binding.owner,
                } } };
            }
        }
        errdefer self.stop_shared_server(io);
        switch (self.prepared) {
            .none => return error.MetadataNotReady,
            .v1 => |*prepared| try prepared.attach_server(&self.server.?),
            .v2 => |*prepared| try prepared.attach_server(&self.server.?),
        }
    }

    fn stop_shared_server(self: *Manager, io: Io) void {
        const config = self.config orelse return;
        if (config.incoming_listener == null) return;
        if (self.server) |*server| server.stop(io) catch {};
    }

    pub fn start_epoch(self: *Manager, io: Io) !void {
        try self.check(io);
        if (self.future != null) return;
        if (self.prepared == .none) return error.MetadataNotReady;
        const config = self.config orelse return error.InvalidSeedOptions;
        _ = self.bound_address orelse return error.InvalidTransportState;
        try self.attach_prepared(io);
        errdefer self.stop_shared_server(io);
        try self.start_publication(io);
        errdefer self.stop_publication(io);
        self.stop_requested.store(false, .release);
        self.done.store(false, .release);
        config.monitor.listening.store(true, .release);
        self.future = io.concurrent(run, .{ self, io }) catch |err| {
            self.done.store(true, .release);
            config.monitor.stop_listening();
            return err;
        };
    }

    pub fn start_seeding_epoch(self: *Manager, io: Io) !void {
        try self.start_epoch(io);
        self.start_tracker(io);
    }

    fn start_tracker(self: *Manager, io: Io) void {
        if (self.tracker_future != null) return;
        const config = self.config orelse return;
        const tracker = config.tracker orelse return;
        const board = config.monitor.tracker.board orelse return;
        if (board.consumed()) return;
        const prepared = switch (self.prepared) {
            .v1 => |*value| value,
            .none, .v2 => return,
        };
        const address = self.bound_address orelse return;
        const session = &prepared.session;
        const workspace = &session.workspace.tracker;
        workspace.catalog = .{};
        workspace.completion.reset();
        workspace.reset_records();
        board.requeue(io);
        self.tracker_future = (tracker_announcer.Task{
            .io = io,
            .workspace = workspace,
            .tls_root_der = tracker.tls_root_der,
            .monitor = &config.monitor.tracker,
            .uploaded_bytes = &config.monitor.uploaded_bytes,
            .downloaded_bytes = &config.monitor.received_bytes,
            .left_bytes = session.left_bytes,
            .info_hash = session.torrent.info_hash,
            .peer_id = session.peer_id,
            .address = address,
            .timeout_ms = tracker.timeout_ms,
            .key = session.key orelse std.mem.readInt(u32, session.peer_id[0..4], .little),
            .fanout = tracker.policy.fanout,
            .dns_policy = tracker.policy.dns_policy,
            .scrape_interval_ms = tracker.policy.scrape_interval_ms,
            .announce_interval_s_min = tracker.policy.announce_interval_s_min,
            .external_address = tracker.policy.external_address,
            .network = tracker.policy.network,
            .ip_filter = tracker.ip_filter,
            .private = session.torrent.private_torrent,
            .jobs = tracker.policy.jobs,
        }).start() catch null;
    }

    fn stop_tracker(self: *Manager, io: Io) void {
        if (self.tracker_future) |*future| future.cancel(io);
        self.tracker_future = null;
    }

    pub fn start_swarm_epoch(self: *Manager, io: Io) !?incoming_tcp.Inbound {
        const config = self.config orelse return error.InvalidSeedOptions;
        if (config.incoming_listener == null or self.prepared == .none) {
            try self.start_epoch(io);
            return null;
        }
        try self.check(io);
        if (self.future != null) return error.EngineBusy;
        const bound = self.bound_address orelse return error.InvalidTransportState;
        try self.attach_prepared(io);
        errdefer self.stop_shared_server(io);
        try self.start_publication(io);
        config.monitor.listening.store(true, .release);
        const routed = self.server.?.transport.routed_tcp;
        return .{ .queue = routed.queue, .ticket = routed.ticket, .listen_port = bound.getPort() };
    }

    pub fn dht_identity(self: *const Manager) ?[20]u8 {
        return if (self.identity_ready) self.node_id else null;
    }

    fn start_publication(self: *Manager, io: Io) !void {
        if (self.dht_future != null) return;
        const config = self.config orelse return error.InvalidSeedOptions;
        const bootstrap = config.dht_bootstrap orelse return;
        const address = self.bound_address orelse return error.StorageNotReady;
        const workspace, const info_hash = switch (self.prepared) {
            .none => return error.MetadataNotReady,
            .v1 => |*prepared| .{
                &prepared.session.workspace.dht, prepared.session.torrent.info_hash,
            },
            .v2 => |*prepared| .{
                &prepared.session.workspace.dht, prepared.session.discovery_info_hash.?,
            },
        };
        self.dht_future = try (dht_announcer.Task{
            .io = io,
            .workspace = workspace,
            .monitor = &config.monitor.dht,
            .peer_inbox = &config.live.peers,
            .info_hash = info_hash,
            .node_id = self.node_id,
            .bootstrap = bootstrap,
            .address = address,
            .timeout_ms = config.dht_timeout_ms,
        }).start();
    }

    pub fn stop_publication(self: *Manager, io: Io) void {
        if (self.dht_future) |*future| future.cancel(io);
        self.dht_future = null;
    }

    pub fn stop_epoch(self: *Manager, io: Io) !void {
        self.halt_epoch(io);
        if (self.config) |config| config.monitor.stop_listening();
        self.stop_shared_server(io);
        if (self.failure) |failure| return failure;
    }

    pub fn hold_epoch(self: *Manager, io: Io) !void {
        self.halt_epoch(io);
        self.stop_shared_server(io);
        if (self.failure) |failure| return failure;
    }

    fn halt_epoch(self: *Manager, io: Io) void {
        self.stop_tracker(io);
        if (self.future) |*future| {
            self.stop_requested.store(true, .release);
            future.cancel(io);
            self.future = null;
        }
        self.recycle_handoffs(io);
    }

    pub fn handoff_stash(self: *const Manager) ?*seed_handoff.Stash {
        const config = self.config orelse return null;
        if (self.prepared == .none) return null;
        return &config.workspace.handoff;
    }

    fn recycle_handoffs(self: *Manager, io: Io) void {
        if (self.future != null) return;
        const stash = self.handoff_stash() orelse return;
        stash.recycle_adopted(io);
    }

    fn release_handoffs(self: *Manager, io: Io) void {
        if (self.future != null) return;
        const stash = self.handoff_stash() orelse return;
        stash.close_stored(io);
        stash.reset();
    }

    pub fn check(self: *Manager, io: Io) !void {
        if (self.future != null and !self.done.load(.acquire)) return;
        if (self.future != null) {
            self.stop_tracker(io);
            self.future.?.await(io);
            self.future = null;
            self.recycle_handoffs(io);
            if (self.config) |config| config.monitor.stop_listening();
        }
        if (self.failure) |failure| return failure;
    }

    pub fn stop(self: *Manager, io: Io) !void {
        self.stop_publication(io);
        var failure: ?anyerror = null;
        self.stop_epoch(io) catch |err| {
            failure = err;
        };
        if (self.server) |*server| server.stop(io) catch |err| {
            if (failure == null) failure = err;
        };
        self.release_handoffs(io);
        const identity = self.dht_identity();
        self.* = .{};
        self.adopt_identity(identity);
        if (failure) |err| return err;
    }

    pub fn publish_bound(self: *const Manager) void {
        const config = self.config orelse return;
        const address = self.bound_address orelse return;
        config.monitor.publish_listening(address);
    }

    pub fn retire(self: *Manager, io: Io) !Retired {
        const retired: Retired = .{
            .stash = self.handoff_stash(),
            .address = if (self.config) |config|
                if (config.incoming_listener == null) self.bound_address else null
            else
                null,
        };
        const monitor = if (self.config) |config| config.monitor else null;
        const listening = if (monitor) |value| value.listening.load(.acquire) else false;
        const endpoint = if (listening) self.bound_address else null;
        errdefer if (monitor) |value| value.stop_listening();
        self.stop_publication(io);
        try self.hold_epoch(io);
        if (endpoint == null) if (monitor) |value| value.stop_listening();
        if (self.server) |*server| try server.stop(io);
        self.server = null;
        self.prepared = .none;
        self.bound_address = null;
        if (endpoint) |address| monitor.?.publish_listening(address);
        return retired;
    }

    fn idle(self: *Manager, io: Io) !void {
        try self.check(io);
        if (self.future != null) return error.EngineBusy;
    }

    fn options(self: *const Manager, config: Config) seed.Options {
        return .{
            .peer_filter = config.peer_filter,
            .encryption = config.encryption,
            .proxy = config.proxy,
            .peer_inbox = &config.live.seed_peers,
            .transport = config.transport,
            .address = self.bound_address orelse config.address,
            .source_path = "",
            .persistent = true,
            .pex = config.pex,
            .connections_limit = 0,
            .peer_timeout_ms = config.peer_timeout_ms,
            .monitor = config.monitor,
            .ssl_route = config.ssl_route,
        };
    }

    pub fn require_ssl(self: *Manager, route: @import("ssl_torrents.zig").PeerRoute) !void {
        const config = if (self.config) |*value| value else return;
        if (self.server != null and config.transport != .tcp) return error.InvalidTransportState;
        config.transport = .tcp;
        config.ssl_route = route;
    }

    fn run(self: *Manager, io: Io) void {
        const result = switch (self.prepared) {
            .v1 => |*prepared| prepared.run(&self.server.?),
            .v2 => |*prepared| prepared.run(&self.server.?),
            .none => error.MetadataNotReady,
        };
        const failure: ?anyerror = if (result) |_| null else |err| err;
        self.finish_worker(io, failure);
    }

    fn finish_worker(self: *Manager, io: Io, result: ?anyerror) void {
        const intentional = self.stop_requested.load(.acquire);
        const canceled = if (result) |failure| failure == error.Canceled else false;
        self.failure = if (intentional and canceled)
            null
        else
            result orelse error.EndOfStream;
        if (self.failure != null) if (self.config) |config| {
            if (config.incoming_listener) |binding| {
                if (binding.owner.snapshot(io).failure) |failure| self.failure = failure;
            }
        };
        self.stop_shared_server(io);
        self.done.store(true, .release);
        if (self.failure) |failure| {
            if (self.config) |config| config.controller.report_external_failure(io, failure);
        }
    }
};

const Test = struct {
    live: stream.Live = .{},
    controller: controller_module.Controller = .{},
    monitor: monitor_module.Monitor = .{},
    manager: Manager = .{},
    workspace: *auto_seed.Workspace = undefined,
    source: [256]u8 = undefined,
    files: [2]v1.File = undefined,
    v2_files: [2]v2.File = undefined,
    paths: [2]@import("../bencode.zig").Span = undefined,
    nodes: [64]@import("../bencode.zig").Node = undefined,

    fn init(self: *Test, transport: tcp.Transport) !void {
        self.workspace = try std.testing.allocator.create(auto_seed.Workspace);
        errdefer std.testing.allocator.destroy(self.workspace);
        self.manager = try Manager.init(.{
            .transport = transport,
            .live = &self.live,
            .controller = &self.controller,
            .monitor = &self.monitor,
            .workspace = self.workspace,
        });
    }

    fn deinit(self: *Test) void {
        self.manager.stop(testing_io) catch {};
        std.testing.allocator.destroy(self.workspace);
    }

    fn torrent(self: *Test) !v1.Torrent {
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod6:lengthi6e4:name4:data12:piece lengthi3e6:pieces40:");
        for ([_][]const u8{ "abc", "def" }) |bytes| {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(bytes, &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        return v1.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }

    fn torrent_v2(self: *Test) !v2.Torrent {
        var writer: Io.Writer = .fixed(&self.source);
        const merkle = @import("../torrent/merkle.zig");
        try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi3e11:pieces root32:");
        try writer.writeAll(&(try merkle.root("abc")));
        try writer.writeAll("ee1:bd0:d6:lengthi2e11:pieces root32:");
        try writer.writeAll(&(try merkle.root("de")));
        try writer.writeAll("eee12:meta versioni2e4:name4:data12:piece lengthi16384ee");
        try writer.writeAll("12:piece layersdee");
        return v2.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.v2_files,
            .path_components = &self.paths,
        });
    }
};

fn bound_lifetime(transport: tcp.Transport) !void {
    const io = testing_io;
    var fixture: Test = .{};
    try fixture.init(transport);
    defer fixture.deinit();
    try std.testing.expectEqual(@as(?u16, null), fixture.manager.tcp_listen_port());
    const first = try fixture.manager.ensure_bound(io);
    const advertised: ?u16 = if (transport == .tcp) first.getPort() else null;
    try std.testing.expectEqual(advertised, fixture.manager.tcp_listen_port());
    try std.testing.expect(first.getPort() != 0);
    try std.testing.expectEqual(first.getPort(), try fixture.manager.port());
    try std.testing.expect((try fixture.manager.ensure_bound(io)).eql(&first));
    try std.testing.expect(!fixture.monitor.snapshot().listening);
    try fixture.manager.stop_epoch(io);
    try std.testing.expect(!fixture.monitor.snapshot().listening);
    try std.testing.expect((try fixture.manager.ensure_bound(io)).eql(&first));
    try fixture.manager.stop(io);
    try fixture.manager.stop(io);
    var rebound = try seed_server.Server.bind(io, transport, first);
    defer rebound.stop(io) catch {};
    try std.testing.expectError(error.StorageNotReady, fixture.manager.port());
    try std.testing.expectEqual(@as(?u16, null), fixture.manager.tcp_listen_port());
}

test "incoming seed: TCP bind precedes metadata and survives pause until stop" {
    try bound_lifetime(.tcp);
}

test "incoming seed: UDP bind precedes metadata and survives pause until stop" {
    try bound_lifetime(.utp);
}

test "incoming seed: a whole handover keeps the published listener until retire returns" {
    const io = testing_io;
    var fixture: Test = undefined;
    in_place.assign_defaults(Test, &fixture);
    try fixture.init(.tcp);
    defer fixture.deinit();
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    defer fixture.manager.stop(io) catch {};
    try file.writeStreamingAll(io, "abcdef");
    try file.sync(io);
    fixture.live.publish_metadata(torrent);
    fixture.live.publish_storage(.{ .single = file });
    try fixture.live.publish_verified(&.{0xc0});
    const manager = &fixture.manager;
    const bound = try manager.ensure_bound(io);
    try manager.prepare_v1(io, torrent, .{ .single = file }, @splat(1));
    try manager.start_epoch(io);
    try manager.stop_epoch(io);
    try std.testing.expect(!fixture.monitor.snapshot().listening);
    manager.publish_bound();
    try manager.hold_epoch(io);
    try std.testing.expect(fixture.monitor.snapshot().listening);
    _ = try manager.retire(io);
    const retired = fixture.monitor.snapshot();
    try std.testing.expect(retired.listening);
    try std.testing.expect(retired.bound_address.?.eql(&bound));
}

fn prepared_lifetime(transport: tcp.Transport, shared: bool) !void {
    const io = testing_io;
    var fixture: Test = undefined;
    in_place.assign_defaults(Test, &fixture);
    try fixture.init(transport);
    defer fixture.deinit();
    var listener: incoming_listener.Listener = undefined;
    in_place.assign_defaults(incoming_listener.Listener, &listener);
    defer listener.stop(io);
    if (shared) {
        _ = try listener.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
        fixture.manager.config.?.incoming_listener = .{ .owner = &listener, .handle = 1 };
    }
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    defer fixture.manager.stop(io) catch {};
    try file.writeStreamingAll(io, "abcdef");
    try file.sync(io);
    fixture.live.publish_metadata(torrent);
    fixture.live.publish_storage(.{ .single = file });
    try fixture.live.publish_verified(&.{0x80});
    const manager = &fixture.manager;
    const first = try manager.ensure_bound(io);
    if (shared) {
        try std.testing.expect(manager.server == null);
        try shared_peer_rejected(first, torrent.info_hash);
    }
    try manager.prepare_v1(io, torrent, .{ .single = file }, @splat(1));
    const service = manager.prepared.v1.session.service.source.ptr;
    try manager.start_epoch(io);
    try manager.start_epoch(io);
    if (transport == .tcp) try tcp_peer(first, torrent.info_hash, try tcp.layout_for(torrent));
    try std.testing.expectError(
        error.EngineBusy,
        manager.prepare_v1(io, torrent, .{ .single = file }, @splat(2)),
    );
    try manager.stop_epoch(io);
    if (shared) try shared_peer_rejected(first, torrent.info_hash);
    try std.testing.expectEqual(@as(?anyerror, null), fixture.controller.external_error(io));
    try fixture.live.publish_verified(&.{0x40});
    try manager.prepare_v1(io, torrent, .{ .single = file }, @splat(2));
    try std.testing.expectEqual(service, manager.prepared.v1.session.service.source.ptr);
    try std.testing.expectEqualSlices(u8, &.{0x40}, manager.prepared.v1.session.available.?);
    try manager.start_epoch(io);
    try manager.stop_epoch(io);
    try std.testing.expect((try manager.ensure_bound(io)).eql(&first));
    try manager.stop(io);
    if (shared) {
        try shared_peer_rejected(first, torrent.info_hash);
        listener.stop(io);
    }
    var rebound = try seed_server.Server.bind(io, transport, first);
    defer rebound.stop(io) catch {};
}

test "incoming seed: TCP prepared epochs update availability without rebuilding metadata" {
    try prepared_lifetime(.tcp, false);
}

test "incoming seed: uTP prepared epochs keep their attached dispatcher and bound port" {
    try prepared_lifetime(.utp, false);
}

test "incoming shared TCP: v1 epochs release only their route and preserve the global socket" {
    try prepared_lifetime(.tcp, true);
}

test "incoming shared TCP: failed launch retires its route and a duplicate owner remains isolated" {
    const io = testing_io;
    var first: Test = undefined;
    in_place.assign_defaults(Test, &first);
    try first.init(.tcp);
    defer first.deinit();
    var second: Test = undefined;
    in_place.assign_defaults(Test, &second);
    try second.init(.tcp);
    defer second.deinit();
    var listener: incoming_listener.Listener = undefined;
    in_place.assign_defaults(incoming_listener.Listener, &listener);
    defer listener.stop(io);
    const address = (try listener.start(io, .{ .address = .{ .ip4 = .loopback(0) } })).address.?;
    first.manager.config.?.incoming_listener = .{ .owner = &listener, .handle = 1 };
    second.manager.config.?.incoming_listener = .{ .owner = &listener, .handle = 2 };
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    defer first.manager.stop(io) catch {};
    defer second.manager.stop(io) catch {};
    try file.writeStreamingAll(io, "abcdef");
    try file.sync(io);
    const torrent = try first.torrent();
    first.live.publish_metadata(torrent);
    try first.live.publish_verified(&.{0x80});
    second.live.publish_metadata(try second.torrent());
    try second.live.publish_verified(&.{0x80});
    try first.manager.prepare_v1(io, torrent, .{ .single = file }, @splat(1));
    const generation = first.manager.server.?.transport.routed_tcp.ticket.generation;
    var vtable = io.vtable.*;
    vtable.concurrent = Io.failing.vtable.concurrent;
    const exhausted: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try std.testing.expectError(error.ConcurrencyUnavailable, first.manager.start_epoch(exhausted));
    try shared_peer_rejected(address, torrent.info_hash);
    try first.manager.start_epoch(io);
    const replacement = first.manager.server.?.transport.routed_tcp.ticket;
    try std.testing.expect(replacement.generation > generation);
    try tcp_peer(address, torrent.info_hash, try tcp.layout_for(torrent));
    try std.testing.expectError(error.DuplicateIncomingHash, second.manager.prepare_v1(
        io,
        try second.torrent(),
        .{ .single = file },
        @splat(2),
    ));
    try std.testing.expect(second.manager.server == null);
    try tcp_peer(address, torrent.info_hash, try tcp.layout_for(torrent));
    try first.manager.stop_epoch(io);
    try second.manager.prepare_v1(io, try second.torrent(), .{ .single = file }, @splat(2));
    try second.manager.start_epoch(io);
    try tcp_peer(address, torrent.info_hash, try tcp.layout_for(torrent));
}

test "incoming seed: fatal result survives concurrent stop and is reported before collection" {
    const io = testing_io;
    var fixture: Test = .{};
    try fixture.init(.tcp);
    defer fixture.deinit();
    fixture.manager.stop_requested.store(true, .release);
    fixture.manager.finish_worker(io, error.InputOutput);
    try std.testing.expect(fixture.manager.done.load(.acquire));
    try std.testing.expectError(error.InputOutput, fixture.manager.check(io));
    try std.testing.expectError(error.InputOutput, fixture.manager.stop_epoch(io));
    try std.testing.expectEqual(error.InputOutput, fixture.controller.external_error(io).?);
    try std.testing.expectError(error.InputOutput, fixture.manager.stop(io));
    try std.testing.expect(fixture.manager.config == null);
}

test "incoming seed: only requested cancellation suppresses external failure" {
    const io = testing_io;
    var fixture: Test = .{};
    try fixture.init(.tcp);
    defer fixture.deinit();
    fixture.manager.stop_requested.store(true, .release);
    fixture.manager.finish_worker(io, error.Canceled);
    try fixture.manager.check(io);
    try std.testing.expectEqual(@as(?anyerror, null), fixture.controller.external_error(io));
    fixture.manager.stop_requested.store(false, .release);
    fixture.manager.finish_worker(io, error.Canceled);
    try std.testing.expectError(error.Canceled, fixture.manager.check(io));
    try std.testing.expectEqual(error.Canceled, fixture.controller.external_error(io).?);
}

test "incoming seed: unprepared epochs cannot launch a worker" {
    var manager: Manager = .{};
    try std.testing.expectError(error.InvalidSeedOptions, manager.ensure_bound(testing_io));
    try std.testing.expectError(error.MetadataNotReady, manager.start_epoch(testing_io));
    try manager.stop(testing_io);
}

test "incoming seed: invalid timeout is rejected before binding or worker acquisition" {
    var fixture: Test = .{};
    try fixture.init(.tcp);
    defer fixture.deinit();
    var config = fixture.manager.config.?;
    for ([_]u32{ 0, 60001 }) |timeout_ms| {
        config.peer_timeout_ms = timeout_ms;
        try std.testing.expectError(error.InvalidTimeout, Manager.init(config));
    }
    try std.testing.expect(fixture.manager.server == null);
    try std.testing.expect(fixture.manager.future == null);
}

fn tcp_peer(
    address: Io.net.IpAddress,
    info_hash: [20]u8,
    layout: @import("../peer/message.zig").Layout,
) !void {
    const io = testing_io;
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };
    const socket = try @import("../net/tcp_deadline.zig").connect(io, address, timeout);
    defer socket.close(io);
    var frame: [128]u8 = undefined;
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = socket, .timeout = timeout },
        .frame = &frame,
        .layout = layout,
    };
    try channel.exchange_handshake(.{ .info_hash = info_hash, .peer_id = @splat(9) });
    try std.testing.expectEqualSlices(u8, &.{0x80}, (try channel.receive()).bitfield);
    try channel.send(.interested);
    try std.testing.expect((try channel.receive()) == .unchoke);
    try channel.send(.{ .request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 } });
    try std.testing.expectEqualSlices(u8, "abc", (try channel.receive()).piece.block);
    try socket.shutdown(io, .send);
    try std.testing.expectError(error.EndOfStream, channel.receive());
}

fn shared_peer_rejected(address: Io.net.IpAddress, info_hash: [20]u8) !void {
    const io = testing_io;
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };
    const socket = try @import("../net/tcp_deadline.zig").connect(io, address, timeout);
    defer socket.close(io);
    var frame: [128]u8 = undefined;
    const channel: tcp.Channel = .{
        .network = .{ .io = io, .stream = socket, .timeout = timeout },
        .frame = &frame,
        .layout = .{ .piece_count = 2, .piece_length_bytes = 3, .last_piece_length_bytes = 3 },
    };
    channel.exchange_handshake(.{ .info_hash = info_hash, .peer_id = @splat(9) }) catch |err|
        return switch (err) {
            error.EndOfStream,
            error.ConnectionResetByPeer,
            error.ConnectionReset,
            error.BrokenPipe,
            => {},
            else => err,
        };
    return error.TestUnexpectedAcceptedPeer;
}

fn prepared_v2_lifetime(transport: tcp.Transport, shared: bool) !void {
    const io = testing_io;
    var fixture: Test = undefined;
    in_place.assign_defaults(Test, &fixture);
    try fixture.init(transport);
    defer fixture.deinit();
    var listener: incoming_listener.Listener = undefined;
    in_place.assign_defaults(incoming_listener.Listener, &listener);
    defer listener.stop(io);
    if (shared) {
        _ = try listener.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
        fixture.manager.config.?.incoming_listener = .{ .owner = &listener, .handle = 1 };
    }
    const torrent = try fixture.torrent_v2();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    defer fixture.manager.stop(io) catch {};
    try file.writeStreamingAll(io, "abcde");
    try file.sync(io);
    fixture.live.publish_metadata_v2(torrent);
    fixture.live.publish_storage(.{ .single = file });
    try fixture.live.publish_verified(&.{0x80});
    const manager = &fixture.manager;
    const first = try manager.ensure_bound(io);
    if (shared) {
        try std.testing.expect(manager.server == null);
        try shared_peer_rejected(first, torrent.info_hash[0..20].*);
    }
    try manager.prepare_v2(io, torrent, .{ .single = file }, @splat(1), torrent.info_hash[0..20].*);
    const service = manager.prepared.v2.session.service.source.ptr;
    try manager.start_epoch(io);
    if (transport == .tcp) try tcp_peer(
        first,
        torrent.info_hash[0..20].*,
        try @import("../torrent/v2_layout.zig").layout_for_native(torrent),
    );
    try manager.stop_epoch(io);
    if (shared) try shared_peer_rejected(first, torrent.info_hash[0..20].*);
    try fixture.live.publish_verified(&.{0x40});
    try manager.prepare_v2(io, torrent, .{ .single = file }, @splat(2), torrent.info_hash[0..20].*);
    try std.testing.expectEqual(service, manager.prepared.v2.session.service.source.ptr);
    try std.testing.expectEqualSlices(u8, &.{0x40}, manager.prepared.v2.session.available.?);
    try manager.start_epoch(io);
    try manager.stop_epoch(io);
    try std.testing.expectEqual(@as(?anyerror, null), fixture.controller.external_error(io));
    try std.testing.expect((try manager.ensure_bound(io)).eql(&first));
    try manager.stop(io);
    if (shared) {
        try shared_peer_rejected(first, torrent.info_hash[0..20].*);
        listener.stop(io);
    }
    var rebound = try seed_server.Server.bind(io, transport, first);
    defer rebound.stop(io) catch {};
}

test "incoming seed: v2 TCP manager preserves metadata while serving a verified incoming piece" {
    try prepared_v2_lifetime(.tcp, false);
}

test "incoming seed: v2 uTP manager joins repeated epochs before stopping the dispatcher" {
    try prepared_v2_lifetime(.utp, false);
}

test "incoming shared TCP: v2 epochs release only their route and preserve the global socket" {
    try prepared_v2_lifetime(.tcp, true);
}

fn routed_handshake(address: Io.net.IpAddress, info_hash: [20]u8) !Io.net.Stream {
    const io = testing_io;
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };
    const socket = try @import("../net/tcp_deadline.zig").connect(io, address, timeout);
    errdefer socket.close(io);
    var bytes: [68]u8 = undefined;
    const encoded = try @import("../peer/handshake.zig").encode_handshake(.{
        .info_hash = info_hash,
        .peer_id = @splat(7),
    }, &bytes);
    var buffer: [68]u8 = undefined;
    var writer = socket.writer(io, &buffer);
    try writer.interface.writeAll(encoded);
    try writer.interface.flush();
    return socket;
}

fn take_routed(inbound: incoming_tcp.Inbound) !incoming_tcp.Accepted {
    const io = testing_io;
    for (0..2000) |_| {
        if (try inbound.queue.take(io, inbound.ticket)) |accepted| return accepted;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestInboundMissing;
}

test "incoming shared TCP: v2 swarm epochs route inbound download peers to the transfer" {
    const io = testing_io;
    var fixture: Test = undefined;
    in_place.assign_defaults(Test, &fixture);
    try fixture.init(.tcp);
    defer fixture.deinit();
    var listener: incoming_listener.Listener = undefined;
    in_place.assign_defaults(incoming_listener.Listener, &listener);
    defer listener.stop(io);
    _ = try listener.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
    fixture.manager.config.?.incoming_listener = .{ .owner = &listener, .handle = 1 };
    const torrent = try fixture.torrent_v2();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    defer fixture.manager.stop(io) catch {};
    fixture.live.publish_metadata_v2(torrent);
    fixture.live.publish_storage(.{ .single = file });
    const manager = &fixture.manager;
    const address = try manager.ensure_bound(io);
    const truncated = torrent.info_hash[0..20].*;
    try manager.prepare_v2(io, torrent, .{ .single = file }, @splat(1), truncated);
    const inbound = (try manager.start_swarm_epoch(io)) orelse return error.TestInboundMissing;
    try std.testing.expectEqual(address.getPort(), inbound.listen_port);
    try std.testing.expect(manager.future == null);
    const socket = try routed_handshake(address, truncated);
    defer socket.close(io);
    const accepted = try take_routed(inbound);
    defer accepted.close(io);
    try std.testing.expectEqualSlices(u8, &truncated, accepted.prefix[28..48]);
    try manager.stop_epoch(io);
    try shared_peer_rejected(address, truncated);
}

test "incoming seed: private metadata cannot start publication or bind" {
    var fixture: Test = .{};
    try fixture.init(.tcp);
    defer fixture.deinit();
    fixture.manager.config.?.dht_bootstrap = .{ .ip4 = .loopback(1) };
    var first = try fixture.torrent();
    first.private_torrent = true;
    try std.testing.expectError(error.PrivateTorrentDhtForbidden, fixture.manager.prepare_v1(
        testing_io,
        first,
        undefined,
        @splat(1),
    ));
    var second = try fixture.torrent_v2();
    second.private_torrent = true;
    try std.testing.expectError(error.PrivateTorrentDhtForbidden, fixture.manager.prepare_v2(
        testing_io,
        second,
        undefined,
        @splat(1),
        second.info_hash[0..20].*,
    ));
    try std.testing.expect(fixture.manager.server == null);
    try std.testing.expect(fixture.manager.dht_future == null);
    try std.testing.expect(fixture.manager.dht_identity() == null);
}

test "incoming seed: DHT identity survives stop and reconfiguration" {
    const io = testing_io;
    var fixture: Test = .{};
    try fixture.init(.tcp);
    defer fixture.deinit();
    const config = fixture.manager.config.?;
    _ = try fixture.manager.ensure_bound(io);
    const identity = fixture.manager.dht_identity().?;
    try fixture.manager.stop(io);
    try std.testing.expect(fixture.manager.config == null);
    try fixture.manager.reconfigure(config);
    _ = try fixture.manager.ensure_bound(io);
    try std.testing.expectEqualSlices(u8, &identity, &fixture.manager.dht_identity().?);
}

test "incoming seed: publisher saturation leaves listener retryable without another workspace" {
    const io = testing_io;
    var fixture: Test = .{};
    try fixture.init(.tcp);
    defer fixture.deinit();
    fixture.manager.config.?.dht_bootstrap = .{ .ip4 = .loopback(1) };
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    defer fixture.manager.stop(io) catch {};
    fixture.live.publish_metadata(torrent);
    try fixture.live.publish_verified(&.{0});
    try fixture.manager.prepare_v1(io, torrent, .{ .single = file }, @splat(1));
    const address = try fixture.manager.ensure_bound(io);
    const identity = fixture.manager.dht_identity().?;
    var vtable = io.vtable.*;
    vtable.concurrent = Io.failing.vtable.concurrent;
    const exhausted: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try std.testing.expectError(
        error.ConcurrencyUnavailable,
        fixture.manager.start_epoch(exhausted),
    );
    try std.testing.expect(fixture.manager.future == null and fixture.manager.dht_future == null);
    try std.testing.expect(!fixture.monitor.snapshot().listening);
    try std.testing.expect((try fixture.manager.ensure_bound(io)).eql(&address));
    try std.testing.expectEqualSlices(u8, &identity, &fixture.manager.dht_identity().?);
    try fixture.manager.start_epoch(io);
    try fixture.manager.stop_epoch(io);
    fixture.manager.stop_publication(io);
    try std.testing.expect(fixture.manager.dht_future == null);
}

const WorkerGate = struct {
    ready: Io.Event = .unset,
    release: Io.Event = .unset,
    full: Io.Event = .unset,
    ready_count: u32 = @import("../io/runtime.zig").tasks_max,
    count: std.atomic.Value(u32) = .init(0),

    fn run(self: *WorkerGate, io: Io) !void {
        const count = self.count.fetchAdd(1, .acq_rel) + 1;
        if (count == self.ready_count) self.ready.set(io);
        if (count == @import("../io/runtime.zig").tasks_max) self.full.set(io);
        try self.release.wait(io);
    }
};

test "incoming seed: simulated two-slot budget leaves two workers and rejects overflow cleanly" {
    const runtime_module = @import("../io/runtime.zig");
    var runtime: runtime_module.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    var fixture: Test = .{};
    try fixture.init(.tcp);
    defer fixture.deinit();
    fixture.manager.config.?.dht_bootstrap = .{ .ip4 = .loopback(1) };
    const torrent = try fixture.torrent();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    defer fixture.manager.stop(io) catch {};
    fixture.live.publish_metadata(torrent);
    try fixture.live.publish_verified(&.{0});
    try fixture.manager.prepare_v1(io, torrent, .{ .single = file }, @splat(1));
    const two_slot_workers = 2 * 10;
    const global_workers = 2;
    var gate: WorkerGate = .{ .ready_count = two_slot_workers + global_workers };
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..gate.ready_count) |_| try group.concurrent(io, WorkerGate.run, .{ &gate, io });
    try gate.ready.wait(io);
    try std.testing.expectEqual(@as(u32, 22), runtime.pool.snapshot().used);
    for (gate.ready_count..runtime_module.tasks_max) |_|
        try group.concurrent(io, WorkerGate.run, .{ &gate, io });
    try gate.full.wait(io);
    try std.testing.expectError(error.ConcurrencyUnavailable, fixture.manager.start_epoch(io));
    try std.testing.expect(fixture.manager.dht_future == null and fixture.manager.future == null);
    gate.release.set(io);
    try group.await(io);
    try runtime.quiesce();
    try fixture.manager.start_epoch(io);
    try fixture.manager.stop_epoch(io);
    fixture.manager.stop_publication(io);
    try runtime.quiesce();
    const budget = runtime.pool.snapshot();
    try std.testing.expectEqual(@as(u32, 0), budget.used);
    try std.testing.expectEqual(@as(usize, 0), budget.denied);
    try std.testing.expect(budget.used_max <= @import("../io/pool.zig").slots_max);
    try std.testing.expectEqual(budget.calls, budget.releases);
}

test "incoming seed IP filter: parent policy cannot disappear during manager handoff" {
    const module = @import("../net/ip_filter_controller.zig");
    const first = try std.testing.allocator.create(module.Controller);
    defer std.testing.allocator.destroy(first);
    const second = try std.testing.allocator.create(module.Controller);
    defer std.testing.allocator.destroy(second);
    in_place.assign_defaults(@TypeOf(first.*), first);
    in_place.assign_defaults(@TypeOf(second.*), second);
    var fixture: Test = undefined;
    in_place.assign_defaults(Test, &fixture);
    try fixture.init(.tcp);
    defer fixture.deinit();
    try fixture.manager.require_peer_filter(null);
    try std.testing.expectError(
        error.InvalidPeerFilter,
        fixture.manager.require_peer_filter(first),
    );
    fixture.manager.config.?.peer_filter = first;
    try fixture.manager.require_peer_filter(first);
    try fixture.manager.require_peer_filter(null);
    try std.testing.expectError(
        error.InvalidPeerFilter,
        fixture.manager.require_peer_filter(second),
    );
    var config = fixture.manager.config.?;
    config.transport = .utp;
    const filtered = try Manager.init(config);
    try std.testing.expectEqual(first, filtered.config.?.peer_filter.?);
    config.transport = .tcp;
    var listener: incoming_listener.Listener = undefined;
    in_place.assign_defaults(incoming_listener.Listener, &listener);
    config.incoming_listener = .{ .owner = &listener, .handle = 1 };
    try std.testing.expectError(error.InvalidPeerFilter, Manager.init(config));
    listener.peer_filter = first;
    _ = try Manager.init(config);
}
