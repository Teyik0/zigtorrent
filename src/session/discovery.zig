const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const transfer_deadline = @import("transfer_deadline.zig");
const trust_bundle = @import("../crypto/trust_bundle.zig");
const Io = std.Io;
const selection = @import("../torrent/selection.zig");
const magnet_module = @import("../torrent/magnet.zig");
const endpoint = @import("../net/endpoint.zig");
const dns = @import("../net/dns_client.zig");
const http_url = @import("../tracker/http_url.zig");
const http_client = @import("../tracker/http_client.zig");
const tracker_url = @import("../tracker/url.zig");
const tracker = @import("../tracker/udp_client.zig");
const udp = @import("../tracker/udp.zig");
const lifecycle = @import("../tracker/download_lifecycle.zig");
const download_race = @import("../tracker/download_race.zig");
const race = @import("../tracker/race.zig");
const schedule = @import("../tracker/schedule.zig");
const announce_network = @import("../tracker/announce_network.zig");
const obfuscation = @import("../tracker/obfuscation.zig");
const dht_lookup = @import("../dht/lookup.zig");
const dht_monitor = @import("../dht/monitor.zig");
const dht_node = @import("../dht/node.zig");
const peer_inbox_module = @import("peer_inbox.zig");
const swarm = @import("swarm.zig");
const peer_failure = @import("../net/peer_failure.zig");
const tracker_tiers = @import("../tracker/tiers.zig");

pub const peers_max = 64;
pub const trackers_max = tracker_tiers.trackers_max;
pub const TrackerMask = u64;

comptime {
    std.debug.assert(trackers_max <= @bitSizeOf(TrackerMask));
}

pub const Tracker = union(enum) {
    udp: tracker_url.Udp,
    http: http_url.Http,

    pub fn eql(self: Tracker, other: Tracker) bool {
        return switch (self) {
            .udp => |url| other == .udp and url.eql(other.udp),
            .http => |url| other == .http and url.eql(other.http),
        };
    }

    fn endpoint_for(self: Tracker) endpoint.Endpoint {
        return switch (self) {
            inline else => |url| .{ .host = url.host, .port = url.port, .literal = url.literal },
        };
    }
};

fn websocket_tracker(source: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(source, "ws://") or
        std.ascii.startsWithIgnoreCase(source, "wss://");
}

pub fn tracker_refusal(source: []const u8, tls_root_der: []const u8) ?anyerror {
    if (websocket_tracker(source)) return null;
    _ = parse_tracker(source, tls_root_der) catch |err| return err;
    return null;
}

fn parse_tracker(source: []const u8, tls_root_der: []const u8) !Tracker {
    const secure = std.ascii.startsWithIgnoreCase(source, "https://");
    if (secure and tls_root_der.len == 0) return error.UnsupportedTrackerScheme;
    if (secure or std.ascii.startsWithIgnoreCase(source, "http://")) {
        return .{ .http = try http_url.parse(source) };
    }
    return .{ .udp = try tracker_url.parse_udp(source) };
}

pub const Workspace = struct {
    endpoints: [peers_max]endpoint.Endpoint,
    trackers: [trackers_max]Tracker,
    tracker_urls: [trackers_max][]const u8,
    tracker_tiers: [trackers_max]u8,
    http: http_client.Workspace,
    peers: [peers_max]Io.net.IpAddress,
    addresses: [16]Io.net.IpAddress,
    resolvers: [3]Io.net.IpAddress,
    packet: [4096]u8,
    udp_peers: [http_client.peers_max]udp.Peer,
};

pub const Context = struct {
    listening_port: ?u16 = null,
    listening_address: ?Io.net.IpAddress = null,
    info_hash: [20]u8,
    peer_id: [20]u8,
    key: u32,
    deadline_ms: i64,
    operation_timeout_ms: u32,
    dns_server: ?Io.net.IpAddress = null,
    left_bytes: u64 = 1,
    announce_only: bool = false,
    num_want: i32 = lifecycle.num_want_default,
};

pub const Batch = struct { start: usize, end: usize };

pub const Dht = struct {
    bootstrap: Io.net.IpAddress,
    workspace: *dht_lookup.Workspace,
    monitor: ?*dht_monitor.Monitor = null,
    queried: bool = false,
    node_id: ?[20]u8 = null,
    manages_phase: bool = true,
    mutex: Io.Mutex = .init,
};

pub const SharedDhtOptions = struct {
    node: *dht_node.Node,
    info_hash: [20]u8,
    port: u16,
    implied_port: bool = false,
    seed: bool = false,
};

pub const known_retry_ms_min = 1000;
pub const known_retry_ms_max = 60_000;

pub fn known_retry_delay_ms(retries: u8) i64 {
    const shift: u6 = @intCast(@min(retries, 6));
    return @min(@as(i64, known_retry_ms_min) << shift, known_retry_ms_max);
}

pub const SharedDht = struct {
    node: *dht_node.Node,
    handle: dht_node.Handle,

    fn deliver(context: *anyopaque, io: Io, address: Io.net.IpAddress) void {
        const inbox: *peer_inbox_module.Inbox = @ptrCast(@alignCast(context));
        inbox.push(io, address) catch |err| if (err == error.Canceled) io.recancel();
    }
};

pub const Source = struct {
    workspace: *Workspace,
    peer_inbox: ?*@import("peer_inbox.zig").Inbox = null,
    wait_for_peers: bool = false,
    peer_revision: u64 = 0,
    peer_retries: ?Batch = null,
    known_retry_due_ms: i64 = 0,
    known_retries: u8 = 0,
    replayed_peers: ?Batch = null,
    replayed_trackers: TrackerMask = 0,
    selection: selection.Files = .{},
    tracking: ?*lifecycle.Service = null,
    tracker_exchange: ?*swarm.TrackerExchange = null,
    private_torrent: bool = false,
    tls_root_der: []const u8 = &.{},
    network: announce_network.Network = .{},
    network_admitted: bool = false,
    obfuscated_failures: TrackerMask = 0,
    fanout: ?tracker_tiers.Fanout = null,
    walk: tracker_tiers.Walk = .{},
    dht: ?Dht = null,
    dht_refresh: ?Io.Future(void) = null,
    shared_dht: ?SharedDht = null,
    endpoints_len: usize = 0,
    trackers_len: usize = 0,
    peers_len: usize = 0,
    endpoint_next: usize = 0,
    tracker_next: usize = 0,
    delayed_trackers: TrackerMask = 0,
    active_tracker: ?usize = null,
    queried_trackers: TrackerMask = 0,
    flying_trackers: TrackerMask = 0,
    failed_trackers: TrackerMask = 0,
    waited_trackers: TrackerMask = 0,
    raced_tracker: ?usize = null,
    addresses_len: usize = 0,
    address_next: usize = 0,
    resolvers_len: usize = 0,
    listener_ip4: ?Io.net.Server = null,
    listener_ip6: ?Io.net.Server = null,
    endpoints_dropped: u32 = 0,
    trackers_dropped: u32 = 0,
    last_error: anyerror = error.NoPeers,

    pub fn init(magnet: magnet_module.Magnet, workspace: *Workspace) !Source {
        return init_with_dht(magnet, workspace, null);
    }

    pub fn init_with_dht(
        magnet: magnet_module.Magnet,
        workspace: *Workspace,
        dht: ?Dht,
    ) !Source {
        return init_with_trust(magnet, workspace, dht, &.{});
    }

    pub fn init_with_trust(
        magnet: magnet_module.Magnet,
        workspace: *Workspace,
        dht: ?Dht,
        tls_root_der: []const u8,
    ) !Source {
        if (tls_root_der.len > trust_bundle.bytes_max) return error.InputTooLarge;
        if (dht) |value| if (value.bootstrap.getPort() == 0) return error.InvalidPort;
        if (magnet.info_hash_v2 != null or magnet.info_hash_v1 == null) {
            return error.UnsupportedFormat;
        }
        const files = try selection.from_magnet(magnet);
        return init_sources(magnet, workspace, .{
            .dht = dht,
            .files = files,
            .tls_root_der = tls_root_der,
        });
    }

    pub const Cached = struct {
        dht: ?Dht = null,
        tls_root_der: []const u8 = &.{},
        catalog: @import("../tracker/tiers.zig").Catalog,
        private_torrent: bool,
        replace_magnet_trackers: bool = false,
    };

    pub fn init_cached(
        magnet: magnet_module.Magnet,
        workspace: *Workspace,
        options: Cached,
    ) !Source {
        if (magnet.info_hash_v1 == null and magnet.info_hash_v2 == null)
            return error.UnsupportedFormat;
        if (options.tls_root_der.len > trust_bundle.bytes_max) return error.InputTooLarge;
        if (options.dht) |source| if (source.bootstrap.getPort() == 0) return error.InvalidPort;
        if (options.catalog.len > trackers_max) return error.TooManyTrackers;
        if (options.private_torrent) try validate_private(magnet, options);
        var result = try init_sources(magnet, workspace, .{
            .dht = options.dht,
            .files = try selection.from_magnet(magnet),
            .tls_root_der = options.tls_root_der,
            .allow_empty = true,
            .skip_trackers = true,
        });
        var refused: ?anyerror = null;
        for (options.catalog.entries[0..options.catalog.len]) |entry| {
            const parsed = parse_tracker(entry.url, options.tls_root_der) catch |err| {
                refused = refused orelse err;
                continue;
            };
            result.add_tracker_fitting(parsed, entry.url, entry.tier);
        }
        if (!options.replace_magnet_trackers and !options.private_torrent) {
            const refused_magnet = result.add_magnet_trackers(magnet);
            refused = refused orelse refused_magnet;
        }
        result.private_torrent = options.private_torrent;
        if (result.trackers_len == 0) result.last_error = refused orelse result.last_error;
        return result;
    }

    fn validate_private(magnet: magnet_module.Magnet, options: Cached) !void {
        if (options.dht != null) return error.PrivateTorrentDhtForbidden;
        if (options.catalog.len == 0) return error.PrivateTorrentUnsupported;
        const ignores_magnet = options.replace_magnet_trackers or options.catalog.truncated;
        for (magnet.parameters) |parameter| {
            const key = magnet.text(parameter.key);
            if (std.mem.eql(u8, key, "x.pe")) return error.PrivateTorrentUnsupported;
            if (!std.mem.eql(u8, key, "tr") or ignores_magnet) continue;
            if (!options.catalog.contains(magnet.text(parameter.value)))
                return error.PrivateTorrentUnsupported;
        }
    }

    pub fn init_v2_with_trust(
        magnet: magnet_module.Magnet,
        workspace: *Workspace,
        dht: ?Dht,
        tls_root_der: []const u8,
    ) !Source {
        return init_v2_sources(magnet, workspace, .{ .dht = dht, .tls_root_der = tls_root_der });
    }

    pub const V2Sources = struct {
        dht: ?Dht = null,
        tls_root_der: []const u8 = &.{},
        allow_empty: bool = false,
    };

    pub fn init_v2_sources(
        magnet: magnet_module.Magnet,
        workspace: *Workspace,
        options: V2Sources,
    ) !Source {
        if (options.tls_root_der.len > trust_bundle.bytes_max) return error.InputTooLarge;
        if (options.dht) |value| if (value.bootstrap.getPort() == 0) return error.InvalidPort;
        if (magnet.info_hash_v2 == null) return error.UnsupportedFormat;
        const files = try selection.from_magnet(magnet);
        return init_sources(magnet, workspace, .{
            .dht = options.dht,
            .files = files,
            .tls_root_der = options.tls_root_der,
            .allow_empty = options.allow_empty,
        });
    }

    pub fn init_catalog(
        catalog: @import("../tracker/tiers.zig").Catalog,
        workspace: *Workspace,
        tls_root_der: []const u8,
    ) !Source {
        if (catalog.len > trackers_max) return error.TooManyTrackers;
        if (tls_root_der.len > trust_bundle.bytes_max) return error.InputTooLarge;
        var result: Source = .{ .workspace = workspace, .tls_root_der = tls_root_der };
        var refused: ?anyerror = null;
        for (catalog.entries[0..catalog.len]) |entry| {
            const parsed = parse_tracker(entry.url, tls_root_der) catch |err| {
                refused = refused orelse err;
                continue;
            };
            try result.add_tracker(parsed, entry.url, entry.tier);
        }
        if (result.trackers_len == 0) result.last_error = refused orelse result.last_error;
        return result;
    }

    const Admission = struct {
        dht: ?Dht,
        files: selection.Files,
        tls_root_der: []const u8,
        allow_empty: bool = false,
        skip_trackers: bool = false,
    };

    fn init_sources(
        magnet: magnet_module.Magnet,
        workspace: *Workspace,
        options: Admission,
    ) !Source {
        var result = Source{
            .workspace = workspace,
            .dht = options.dht,
            .selection = options.files,
            .tls_root_der = options.tls_root_der,
        };
        for (magnet.parameters) |parameter| {
            const key = magnet.text(parameter.key);
            const value = magnet.text(parameter.value);
            if (std.mem.eql(u8, key, "x.pe")) {
                const peer = endpoint.parse(value) catch |err| switch (err) {
                    error.InvalidPort => return error.InvalidPort,
                    else => return error.UnsupportedPeerAddress,
                };
                result.add_endpoint(peer) catch |err| switch (err) {
                    error.TooManyPeers => result.endpoints_dropped +|= 1,
                };
            }
        }
        const refused = if (options.skip_trackers) null else result.add_magnet_trackers(magnet);
        if (!options.allow_empty and result.endpoints_len == 0 and
            result.trackers_len == 0 and options.dht == null)
        {
            return refused orelse error.PeerDiscoveryUnsupported;
        }
        return result;
    }

    fn add_magnet_trackers(self: *Source, magnet: magnet_module.Magnet) ?anyerror {
        var refused: ?anyerror = null;
        for (magnet.parameters) |parameter| {
            if (!std.mem.eql(u8, magnet.text(parameter.key), "tr")) continue;
            const url = magnet.text(parameter.value);
            const parsed = parse_tracker(url, self.tls_root_der) catch |err| {
                refused = refused orelse err;
                continue;
            };
            self.add_tracker_fitting(parsed, url, self.next_tier());
        }
        return refused;
    }

    fn next_tier(self: *const Source) u8 {
        if (self.trackers_len == 0) return 0;
        return self.workspace.tracker_tiers[self.trackers_len - 1] +| 1;
    }

    pub fn attach_shared_dht(self: *Source, io: Io, options: SharedDhtOptions) !void {
        if (self.private_torrent) return error.PrivateTorrentDhtForbidden;
        if (self.shared_dht != null) return error.DhtTorrentAlreadyRegistered;
        const inbox = self.peer_inbox orelse return error.InvalidDiscoveryState;
        const handle = try options.node.add_torrent(io, .{
            .info_hash = options.info_hash,
            .port = options.port,
            .implied_port = options.implied_port,
            .seed = options.seed,
            .sink = .{ .context = inbox, .deliver = SharedDht.deliver },
        });
        self.shared_dht = .{ .node = options.node, .handle = handle };
        self.wait_for_peers = true;
    }

    pub fn detach_shared_dht(self: *Source, io: Io) void {
        const shared = self.shared_dht orelse return;
        shared.node.remove_torrent(io, shared.handle) catch {};
        self.shared_dht = null;
    }

    pub fn shared_dht_stats(self: *Source, io: Io) !?dht_node.TorrentStats {
        const shared = self.shared_dht orelse return null;
        return try shared.node.torrent_stats(io, shared.handle);
    }

    pub fn deinit(self: *Source, io: Io) void {
        self.detach_shared_dht(io);
        self.stop_peer_refresh(io);
        if (self.listener_ip4) |*server| server.deinit(io);
        if (self.listener_ip6) |*server| server.deinit(io);
        self.listener_ip4 = null;
        self.listener_ip6 = null;
    }

    pub fn peers(self: *const Source) []const Io.net.IpAddress {
        return self.workspace.peers[0..self.peers_len];
    }

    pub fn start_peer_refresh(
        self: *Source,
        io: Io,
        context: Context,
        policy_deadline_ms: ?*std.atomic.Value(i64),
    ) !void {
        if (self.dht_refresh != null) return;
        const source = if (self.dht) |*value| value else return;
        if (!source.manages_phase) return;
        const monitor = source.monitor orelse return;
        const inbox = self.peer_inbox orelse return;
        const task: @import("../dht/peer_refresh.zig").Task = .{
            .bootstrap = source.bootstrap,
            .workspace = source.workspace,
            .mutex = &source.mutex,
            .monitor = monitor,
            .inbox = inbox,
            .info_hash = context.info_hash,
            .node_id = source.node_id,
            .deadline_ms = context.deadline_ms,
            .policy_deadline_ms = policy_deadline_ms,
            .timeout_ms = context.operation_timeout_ms,
        };
        self.dht_refresh = try task.start(io);
    }

    pub fn stop_peer_refresh(self: *Source, io: Io) void {
        if (self.dht_refresh) |*future| future.cancel(io);
        self.dht_refresh = null;
    }

    pub fn exhausted_failure(
        self: *const Source,
        io: Io,
        last_error: anyerror,
        deadline_ms: i64,
    ) anyerror {
        const failure = if (last_error == error.NoPeers) self.last_error else last_error;
        if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return failure;
        return peer_failure.peer_budget_failure(failure);
    }

    pub fn next_available_batch(self: *Source, io: Io, context: Context) !?Batch {
        while (true) {
            if (try self.next_batch(io, context)) |batch| {
                self.known_retries = 0;
                self.known_retry_due_ms = 0;
                return batch;
            }
            if (!self.wait_for_peers) return null;
            if (try self.waiting_batch(io, context)) |batch| return batch;
            if (self.known_retry_batch(Io.Clock.awake.now(io).toMilliseconds())) |batch|
                return batch;
            const time = try operation_time(io, context);
            try io.sleep(.fromMilliseconds(@min(time.timeout_ms, 25)), .awake);
        }
    }

    fn waiting_batch(self: *Source, io: Io, context: Context) !?Batch {
        if (self.peer_inbox == null) return error.InvalidDiscoveryState;
        if (self.tracking) |tracking| try tracking.refresh_waiting(context.deadline_ms);
        return self.injected_batch(io);
    }

    fn known_retry_batch(self: *Source, now_ms: i64) ?Batch {
        if (self.peers_len == 0) return null;
        if (self.known_retry_due_ms == 0) {
            self.known_retry_due_ms = now_ms + known_retry_delay_ms(self.known_retries);
            return null;
        }
        if (now_ms < self.known_retry_due_ms) return null;
        self.known_retry_due_ms = 0;
        self.known_retries +|= 1;
        return .{ .start = 0, .end = self.peers_len };
    }

    pub fn poll_batch(self: *Source, io: Io, context: Context) !?Batch {
        const sources: BatchSources = .{ .dht = !self.refreshes_dht() or self.peers_len == 0 };
        if (try self.next_batch_using(io, context, sources)) |batch| return batch;
        if (!self.waits_for_peers()) return null;
        return self.waiting_batch(io, context);
    }

    pub fn waits_for_peers(self: *const Source) bool {
        return self.wait_for_peers or self.refreshes_dht();
    }

    fn refreshes_dht(self: *const Source) bool {
        return self.dht_refresh != null and self.peer_inbox != null;
    }

    pub fn next_batch(self: *Source, io: Io, context: Context) !?Batch {
        return self.next_batch_using(io, context, .{ .dht = true });
    }

    const BatchSources = struct { dht: bool };

    fn next_batch_using(self: *Source, io: Io, context: Context, sources: BatchSources) !?Batch {
        _ = try operation_time(io, context);
        try self.admit_network();
        if (self.tracking) |tracking| try tracking.refresh_pending(context.deadline_ms);
        if (try self.injected_batch(io)) |batch| return batch;
        if (self.replayed_peers) |batch| {
            self.replayed_peers = null;
            return batch;
        }
        while (self.endpoint_next < self.endpoints_len) {
            const current = self.workspace.endpoints[self.endpoint_next];
            self.endpoint_next += 1;
            const addresses = self.resolve(io, current, context) catch |err| {
                if (scope(err) == .transfer) return err;
                self.last_error = err;
                continue;
            };
            const start = self.peers_len;
            for (addresses) |address| self.admit_discovered(address);
            self.admit_literals();
            if (self.peers_len != start) return .{ .start = start, .end = self.peers_len };
        }
        if (self.races()) {
            if (try self.race_batch(io, context)) |batch| return batch;
        } else while (try self.next_tracker_address(io, context)) |address| {
            if (try self.address_batch(io, address, context)) |batch| return batch;
        }
        if (try self.injected_batch(io)) |batch| return batch;
        if (sources.dht) if (try self.next_dht_batch(io, context)) |batch| return batch;
        if (self.tracking) |tracking| try tracking.refresh_pending(context.deadline_ms);
        return self.injected_batch(io);
    }

    fn address_batch(
        self: *Source,
        io: Io,
        address: Io.net.IpAddress,
        context: Context,
    ) !?Batch {
        const index = self.active_tracker orelse return error.InvalidDiscoveryState;
        const start = self.peers_len;
        self.queried_trackers |= tracker_bit(index);
        const alternatives = self.addresses_len - self.address_next + self.unasked_trackers();
        const candidate = try candidate_context(io, context, alternatives);
        self.query(io, address, index, candidate) catch |err| {
            if (scope(err) == .transfer) return err;
            self.tracker_failed(index, err);
            return null;
        };
        try self.tracker_succeeded(io, index);
        if (self.peers_len == start) return null;
        return .{ .start = start, .end = self.peers_len };
    }

    fn unasked_trackers(self: *const Source) usize {
        return self.trackers_len - self.tracker_next + @popCount(self.delayed_trackers);
    }

    fn races(self: *const Source) bool {
        const service = self.tracking orelse return false;
        if (self.private_torrent or self.trackers_len == 0) return false;
        if (self.network.obfuscated_urls.len != 0) return false;
        if (self.peer_inbox == null or service.peer_inbox != self.peer_inbox) return false;
        return download_race.table_of(service.*) != null;
    }

    fn race_batch(self: *Source, io: Io, context: Context) !?Batch {
        const service = self.tracking.?.*;
        const inbox = self.peer_inbox.?;
        const changes = &service.workspace.crowd.changes;
        inbox.watch(io, changes);
        defer inbox.unwatch(io, changes);
        while (true) {
            if (self.address_next < self.addresses_len) {
                const address = self.workspace.addresses[self.address_next];
                self.address_next += 1;
                if (try self.address_batch(io, address, context)) |batch| return batch;
                continue;
            }
            const observed = try self.collect_flights(io);
            if (try self.injected_batch(io)) |batch| return batch;
            const index = self.next_raced(io) orelse {
                if (self.flying_trackers == 0 or self.answered_enough()) return null;
                try await_flight(service, observed, null, context);
                continue;
            };
            if (self.failed_trackers & tracker_bit(index) != 0) {
                if (self.flying_trackers != 0) {
                    try await_flight(service, observed, null, context);
                    continue;
                }
                if (try self.left_to_schedule(index)) {
                    self.raced_tracker = null;
                    continue;
                }
            }
            const open_ms = try download_race.first_open_ms(
                service,
                self.workspace.tracker_urls[index],
            );
            if (open_ms == null or open_ms.? > lifecycle.now_ms(io)) {
                try await_flight(service, observed, open_ms, context);
                continue;
            }
            self.raced_tracker = null;
            if (try self.launch_flight(io, context, index, self.unasked_trackers())) continue;
            try self.open_addresses(io, index, context);
        }
    }

    fn left_to_schedule(self: *const Source, index: usize) !bool {
        if (!self.wait_for_peers) return false;
        const url = self.workspace.tracker_urls[index];
        const service = (self.tracking orelse return false).*;
        const next_ms = try download_race.scheduled_ms(service, url) orelse return false;
        if (self.waited_trackers & tracker_bit(index) == 0) return true;
        return next_ms > lifecycle.now_ms(service.io) + schedule.manual_delay_ms_min;
    }

    fn await_flight(
        service: lifecycle.Service,
        observed: u32,
        open_ms: ?i64,
        context: Context,
    ) !void {
        _ = try operation_time(service.io, context);
        const finish_ms = @min(open_ms orelse context.deadline_ms, context.deadline_ms);
        try service.workspace.crowd.wait_change(service.io, observed, .{ .deadline = .{
            .clock = .awake,
            .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
        } });
    }

    fn answered_enough(self: *const Source) bool {
        return self.fanout != null and self.walk.succeeded_tier != null;
    }

    fn next_raced(self: *Source, io: Io) ?usize {
        while (self.raced_tracker orelse self.next_tracker_index(io)) |index| {
            self.raced_tracker = null;
            switch (self.tier_step(index)) {
                .attempt => {
                    self.raced_tracker = index;
                    return index;
                },
                .skip => continue,
                .stop => {
                    self.tracker_next = self.trackers_len;
                    self.delayed_trackers = 0;
                    return null;
                },
            }
        }
        return null;
    }

    fn launch_flight(
        self: *Source,
        io: Io,
        context: Context,
        index: usize,
        alternatives: usize,
    ) !bool {
        _ = try operation_time(io, context);
        var announced = context;
        if (context.listening_port == null and context.listening_address == null) {
            announced.listening_port = self.listening_port(io, true) catch |err| {
                if (scope(err) == .transfer) return err;
                return false;
            };
        }
        if (announced.listening_port) |port|
            self.tracking.?.listen_port = port
        else if (announced.listening_address) |listener|
            self.tracking.?.listen_port = listener.getPort();
        if (!try download_race.launch_first(self.tracking.?.*, .{
            .source = self,
            .context = announced,
            .index = index,
            .alternatives = alternatives,
        })) return false;
        self.queried_trackers |= tracker_bit(index);
        self.flying_trackers |= tracker_bit(index);
        return true;
    }

    fn collect_flights(self: *Source, io: Io) !u32 {
        const service = self.tracking.?.*;
        const observed = try download_race.harvest(service);
        for (0..self.trackers_len) |index| {
            const bit = tracker_bit(index);
            if (self.flying_trackers & bit == 0) continue;
            const outcome = try download_race.outcome(service, index);
            if (outcome == .flying) continue;
            self.flying_trackers &= ~bit;
            switch (outcome) {
                .none, .flying => {},
                .answered => try self.tracker_succeeded(io, index),
                .failed => |err| {
                    if (scope(err) == .transfer) return err;
                    self.replayed_trackers &= ~bit;
                    self.tracker_failed(index, err);
                },
            }
        }
        return observed;
    }

    fn open_addresses(self: *Source, io: Io, index: usize, context: Context) !void {
        self.active_tracker = index;
        const addresses = self.tracker_addresses(io, index, context) catch |err| {
            if (scope(err) == .transfer) return err;
            return self.tracker_failed(index, err);
        };
        self.addresses_len = addresses.len;
        self.address_next = 0;
    }

    fn injected_batch(self: *Source, io: Io) !?Batch {
        const inbox = self.peer_inbox orelse return null;
        var addresses: [@import("peer_inbox.zig").peers_max]Io.net.IpAddress = undefined;
        const changed = try inbox.copy_since(io, &self.peer_revision, &addresses);
        const start = self.peers_len;
        var retry_start = start;
        for (changed) |address| {
            for (self.peers(), 0..) |previous, index| {
                if (previous.eql(&address)) retry_start = @min(retry_start, index);
            }
            self.admit_discovered(address);
        }
        if (retry_start < start) {
            const previous = self.peer_retries orelse Batch{ .start = retry_start, .end = start };
            self.peer_retries = .{
                .start = @min(previous.start, retry_start),
                .end = @max(previous.end, start),
            };
        }
        if (self.peers_len != start) return .{ .start = start, .end = self.peers_len };
        const retry = self.peer_retries orelse return null;
        self.peer_retries = null;
        return retry;
    }

    pub fn admit_addresses(self: *Source) bool {
        const start = self.peers_len;
        var kept = self.endpoint_next;
        for (self.workspace.endpoints[self.endpoint_next..self.endpoints_len]) |value| {
            if (value.literal) |address| {
                self.admit_discovered(address);
            } else {
                self.workspace.endpoints[kept] = value;
                kept += 1;
            }
        }
        self.endpoints_len = kept;
        return self.peers_len != start;
    }

    pub fn forward_hosts(self: *Source, io: Io, context: Context) !void {
        const inbox = self.peer_inbox orelse return;
        while (self.endpoint_next < self.endpoints_len) : (self.endpoint_next += 1) {
            const value = self.workspace.endpoints[self.endpoint_next];
            const addresses = self.resolve(io, value, context) catch |err| {
                if (scope(err) == .transfer) return err;
                self.last_error = err;
                continue;
            };
            for (addresses) |address| inbox.push(io, address) catch |err| switch (err) {
                error.InvalidPort, error.TooManyPeers => self.last_error = err,
                else => return err,
            };
        }
    }

    pub fn replay_trackers(self: *Source, io: Io, context: Context, mask: TrackerMask) !void {
        if (self.trackers_len > trackers_max) return error.InvalidDiscoveryState;
        if (mask & ~trackers_below(self.trackers_len) != 0) return error.InvalidDiscoveryState;
        try self.admit_network();
        const start = self.peers_len;
        defer self.remember_replayed(start);
        for (0..self.trackers_len) |index| {
            if (mask & tracker_bit(index) == 0) continue;
            _ = try operation_time(io, context);
            if (try self.replay_flight(io, index, context, mask)) continue;
            const addresses = self.tracker_addresses(io, index, context) catch |err| {
                if (scope(err) == .transfer) return err;
                self.tracker_failed(index, err);
                continue;
            };
            for (addresses, 0..) |address, address_index| {
                self.queried_trackers |= tracker_bit(index);
                const candidate = try candidate_context(
                    io,
                    context,
                    addresses.len - address_index - 1 + remaining_trackers(mask, index),
                );
                self.query(io, address, index, candidate) catch |err| {
                    if (scope(err) == .transfer) return err;
                    self.tracker_failed(index, err);
                    continue;
                };
                try self.tracker_succeeded(io, index);
                self.replayed_trackers |= tracker_bit(index);
                break;
            }
        }
    }

    fn replay_flight(
        self: *Source,
        io: Io,
        index: usize,
        context: Context,
        mask: TrackerMask,
    ) !bool {
        if (!self.races()) return false;
        const service = self.tracking.?.*;
        while (true) {
            const observed = try self.collect_flights(io);
            if (self.flying_trackers & tracker_bit(index) != 0) return true;
            const open_ms = try download_race.first_open_ms(
                service,
                self.workspace.tracker_urls[index],
            );
            if (open_ms != null and open_ms.? <= lifecycle.now_ms(io)) break;
            try await_flight(service, observed, open_ms, context);
        }
        if (!try self.launch_flight(io, context, index, remaining_trackers(mask, index)))
            return false;
        self.replayed_trackers |= tracker_bit(index);
        return true;
    }

    fn remember_replayed(self: *Source, start: usize) void {
        if (self.peers_len == start) return;
        const previous = self.replayed_peers orelse Batch{ .start = start, .end = start };
        self.replayed_peers = .{ .start = @min(previous.start, start), .end = self.peers_len };
    }

    fn next_dht_batch(self: *Source, io: Io, context: Context) !?Batch {
        const source = if (self.dht) |*value| value else return null;
        if (source.queried) return null;
        source.queried = true;
        try source.mutex.lock(io);
        defer source.mutex.unlock(io);
        if (source.monitor) |monitor| try monitor.begin_peer_lookup(source.manages_phase);
        defer if (source.monitor) |monitor| monitor.end_peer_lookup(source.manages_phase);
        var identity: [20]u8 = undefined;
        if (source.node_id) |node_id| {
            identity = node_id;
        } else io.random(&identity);
        const time = try operation_time(io, context);
        const addresses = dht_lookup.get_peers(io, .{
            .bootstrap = source.bootstrap,
            .info_hash = context.info_hash,
            .node_id = identity,
            .deadline_ms = time.deadline_ms,
            .timeout_ms = time.timeout_ms,
        }, source.workspace) catch |err| {
            if (source.monitor) |monitor| {
                if (dht_lookup_failed(err)) try monitor.failed(err);
            }
            if (scope(err) == .transfer) return err;
            self.last_error = err;
            return null;
        };
        const start = self.peers_len;
        for (addresses) |address| self.admit_discovered(address);
        return if (self.peers_len != start) .{ .start = start, .end = self.peers_len } else null;
    }

    fn add_endpoint(self: *Source, peer: endpoint.Endpoint) !void {
        for (self.workspace.endpoints[0..self.endpoints_len]) |previous| {
            if (previous.eql(peer)) return;
        }
        if (self.endpoints_len == peers_max) return error.TooManyPeers;
        self.workspace.endpoints[self.endpoints_len] = peer;
        self.endpoints_len += 1;
    }

    fn add_tracker(self: *Source, value: Tracker, url: []const u8, tier: u8) !void {
        if (self.has_tracker(value)) return;
        if (!urls_fit(self.workspace.tracker_urls[0..self.trackers_len], url))
            return error.TooManyTrackers;
        self.workspace.trackers[self.trackers_len] = value;
        self.workspace.tracker_urls[self.trackers_len] = url;
        self.workspace.tracker_tiers[self.trackers_len] = tier;
        self.trackers_len += 1;
    }

    fn add_tracker_fitting(self: *Source, value: Tracker, url: []const u8, tier: u8) void {
        if (self.trackers_dropped != 0) {
            if (!self.has_tracker(value)) self.trackers_dropped +|= 1;
            return;
        }
        self.add_tracker(value, url, tier) catch |err| switch (err) {
            error.TooManyTrackers => self.trackers_dropped = 1,
        };
    }

    pub fn shuffle_tiers(self: *Source, entropy: [32]u8) void {
        std.debug.assert(self.trackers_len <= trackers_max);
        const positions: [trackers_max]u8 = std.simd.iota(u8, trackers_max);
        var catalog: tracker_tiers.Catalog = .{ .len = self.trackers_len };
        for (0..self.trackers_len) |index| catalog.entries[index] = .{
            .url = positions[index..][0..1],
            .tier = self.workspace.tracker_tiers[index],
        };
        catalog.shuffle(entropy);
        const trackers = self.workspace.trackers;
        const urls = self.workspace.tracker_urls;
        const prefer_udp = if (self.fanout) |fanout| fanout.prefer_udp else true;
        if (prefer_udp) catalog.prefer_udp(.{ .urls = urls[0..self.trackers_len] });
        for (catalog.entries[0..self.trackers_len], 0..) |entry, index| {
            const origin = entry.url[0];
            self.workspace.trackers[index] = trackers[origin];
            self.workspace.tracker_urls[index] = urls[origin];
            self.workspace.tracker_tiers[index] = entry.tier;
        }
    }

    pub fn tracker_url_at(self: *const Source, index: usize) ?[]const u8 {
        if (index >= self.trackers_len) return null;
        return self.workspace.tracker_urls[index];
    }

    pub fn tracker_tier_at(self: *const Source, index: usize) ?u8 {
        if (index >= self.trackers_len) return null;
        return self.workspace.tracker_tiers[index];
    }

    fn tier_step(self: *const Source, index: usize) tracker_tiers.Step {
        const fanout = self.fanout orelse return .attempt;
        const walk: tracker_tiers.Walk = .{
            .fanout = fanout,
            .succeeded_tier = self.walk.succeeded_tier,
        };
        return walk.step(self.workspace.tracker_tiers[index]);
    }

    fn tracker_succeeded(self: *Source, io: Io, index: usize) !void {
        self.walk.succeeded(self.workspace.tracker_tiers[index]);
        try self.record_contacted(io, index);
    }

    fn has_tracker(self: *const Source, value: Tracker) bool {
        for (self.workspace.trackers[0..self.trackers_len]) |previous| {
            if (previous.eql(value)) return true;
        }
        return false;
    }

    fn record_contacted(self: *Source, io: Io, index: usize) !void {
        if (self.private_torrent) return;
        const book = self.tracker_exchange orelse return;
        book.record_contacted(io, self.workspace.tracker_urls[index]) catch |err| switch (err) {
            error.TooManyTrackers, error.InvalidTrackerUrl => return,
            else => return err,
        };
    }

    pub fn adopt_exchanged(self: *Source, io: Io) !u32 {
        if (self.private_torrent) return 0;
        const book = self.tracker_exchange orelse return 0;
        try self.admit_network();
        try book.mutex.lock(io);
        defer book.mutex.unlock(io);
        var adopted: u32 = 0;
        for (0..book.list.len) |index| {
            if (book.list.sources[index] != .exchanged) continue;
            if (self.trackers_len == trackers_max) break;
            const url = book.list.url(index);
            const parsed = parse_tracker(url, self.tls_root_der) catch continue;
            if (self.has_tracker(parsed)) continue;
            self.add_tracker(parsed, url, self.next_tier()) catch |err| switch (err) {
                error.TooManyTrackers => break,
            };
            adopted += 1;
        }
        return adopted;
    }

    pub fn admit_literals(self: *Source) void {
        while (self.endpoint_next < self.endpoints_len) : (self.endpoint_next += 1) {
            const next = self.workspace.endpoints[self.endpoint_next];
            self.admit_discovered(next.literal orelse return);
        }
    }

    fn admit_discovered(self: *Source, address: Io.net.IpAddress) void {
        self.add_peer(address) catch |err| switch (err) {
            error.InvalidPort, error.TooManyPeers => self.last_error = err,
        };
    }

    fn add_peer(self: *Source, value: Io.net.IpAddress) !void {
        if (value.getPort() == 0) return error.InvalidPort;
        for (self.peers()) |previous| if (previous.eql(&value)) return;
        if (self.peers_len == peers_max) return error.TooManyPeers;
        self.workspace.peers[self.peers_len] = value;
        self.peers_len += 1;
    }

    fn next_tracker_address(self: *Source, io: Io, context: Context) !?Io.net.IpAddress {
        while (true) {
            if (self.address_next < self.addresses_len) {
                const address = self.workspace.addresses[self.address_next];
                self.address_next += 1;
                return address;
            }
            const index = self.next_tracker_index(io) orelse return null;
            const failed = self.failed_trackers & tracker_bit(index) != 0;
            if (failed and try self.left_to_schedule(index)) continue;
            switch (self.tier_step(index)) {
                .attempt => {},
                .skip => continue,
                .stop => {
                    self.tracker_next = self.trackers_len;
                    self.delayed_trackers = 0;
                    return null;
                },
            }
            try self.open_addresses(io, index, context);
        }
    }

    fn next_tracker_index(self: *Source, io: Io) ?usize {
        const failed = if (self.races()) self.failed_trackers else 0;
        while (self.tracker_next < self.trackers_len) {
            const index = self.tracker_next;
            self.tracker_next += 1;
            const asked = self.replayed_trackers | self.flying_trackers;
            self.delayed_trackers &= ~tracker_bit(index);
            if (asked & tracker_bit(index) != 0) continue;
            const silent = self.network.silent(io, self.workspace.tracker_urls[index]);
            if (!silent and failed & tracker_bit(index) == 0) return index;
            self.delayed_trackers |= tracker_bit(index);
        }
        if (self.delayed_trackers == 0) return null;
        const never_failed = self.delayed_trackers & ~failed;
        const index = @ctz(if (never_failed != 0) never_failed else self.delayed_trackers);
        self.delayed_trackers &= ~tracker_bit(index);
        return index;
    }

    pub fn set_network(self: *Source, network: announce_network.Network) !void {
        try network.validate();
        self.network = network;
        self.network_admitted = false;
        try self.admit_network();
    }

    fn admit_network(self: *Source) !void {
        if (self.network_admitted) return;
        try self.network.validate();
        self.network_admitted = true;
        if (self.network.obfuscated_urls.len == 0) return;
        if (self.tracker_next != 0 or self.queried_trackers != 0)
            return error.InvalidDiscoveryState;
        var ordered: Ordered = .{};
        for (self.network.obfuscated_urls) |url| {
            const parsed = parse_tracker(url, self.tls_root_der) catch |err| {
                self.last_error = err;
                continue;
            };
            if (parsed != .http) continue;
            ordered.insert(parsed, url, 0);
        }
        const len = self.trackers_len;
        for (0..len) |index| ordered.insert(
            self.workspace.trackers[index],
            self.workspace.tracker_urls[index],
            self.workspace.tracker_tiers[index],
        );
        const count = ordered.count;
        @memcpy(self.workspace.trackers[0..count], ordered.trackers[0..count]);
        @memcpy(self.workspace.tracker_urls[0..count], ordered.urls[0..count]);
        @memcpy(self.workspace.tracker_tiers[0..count], ordered.tiers[0..count]);
        self.trackers_len = count;
        self.trackers_dropped +|= ordered.dropped;
    }

    fn tracker_obfuscated(self: *const Source, index: usize) bool {
        const value = self.workspace.trackers[index];
        return value == .http and self.network.obfuscated(value.http);
    }

    fn tracker_failed(self: *Source, index: usize, err: anyerror) void {
        self.last_error = err;
        self.failed_trackers |= tracker_bit(index);
        if (err == error.TrackerDeferred) return self.delay_deferred(index);
        if (!self.tracker_obfuscated(index)) return;
        self.obfuscated_failures |= tracker_bit(index);
    }

    fn delay_deferred(self: *Source, index: usize) void {
        const leaves = self.leaves_place(index);
        self.waited_trackers |= tracker_bit(index);
        if (leaves) self.delayed_trackers |= tracker_bit(index);
    }

    fn place_wait_ms(self: *const Source, index: usize) ?i64 {
        if (!self.leaves_place(index) or self.unasked_trackers() == 0) return null;
        return race.head_start_ms_default;
    }

    fn leaves_place(self: *const Source, index: usize) bool {
        if (self.private_torrent or self.trackers_len < 2) return false;
        return self.waited_trackers & tracker_bit(index) == 0;
    }

    fn legacy_deferred(self: *const Source, index: usize) bool {
        if (self.obfuscated_failures == 0 or self.tracker_obfuscated(index)) return false;
        const legacy = self.workspace.tracker_urls[index];
        for (self.workspace.tracker_urls[0..self.trackers_len], 0..) |url, failed| {
            const bit = tracker_bit(failed);
            if (self.obfuscated_failures & bit == 0) continue;
            if (obfuscation.defer_legacy(url, legacy)) return true;
        }
        return false;
    }

    pub fn tracker_addresses(
        self: *Source,
        io: Io,
        index: usize,
        context: Context,
    ) ![]const Io.net.IpAddress {
        if (self.legacy_deferred(index)) return error.TrackerDeferred;
        const value = self.workspace.trackers[index];
        const use: announce_network.Use = switch (value) {
            .udp => .tracker_udp,
            .http => .tracker_http,
        };
        return self.resolve_tracker(io, value.endpoint_for(), use, context);
    }

    pub fn resolve_tracker(
        self: *Source,
        io: Io,
        value: endpoint.Endpoint,
        use: announce_network.Use,
        context: Context,
    ) ![]const Io.net.IpAddress {
        const admission = try self.network.admit(value.host, use, value.literal != null);
        if (admission == .local) return self.resolve(io, value, context);
        const ipv6 = if (context.listening_address) |listener| listener == .ip6 else false;
        self.workspace.addresses[0] = announce_network.proxied_address(value.port, ipv6);
        return self.workspace.addresses[0..1];
    }

    pub fn resolve(
        self: *Source,
        io: Io,
        value: endpoint.Endpoint,
        context: Context,
    ) ![]const Io.net.IpAddress {
        if (value.literal) |address| {
            self.workspace.addresses[0] = address;
            return self.workspace.addresses[0..1];
        }
        const local = try dns.resolve_local(
            value.host,
            value.port,
            null,
            &self.workspace.addresses,
        );
        if (local) |addresses| return addresses;
        if (context.dns_server) |server| {
            return self.resolve_with(io, value, server, context);
        }
        const hosts: ?[]const Io.net.IpAddress = dns.load_hosts(io, .{
            .host = value.host,
            .port = value.port,
        }, &self.workspace.addresses) catch |err| switch (err) {
            error.NoAddress, error.FileNotFound => null,
            else => return err,
        };
        if (hosts) |addresses| return addresses;
        if (self.resolvers_len == 0) {
            const loaded = try dns.load_resolvers(io, &self.workspace.resolvers);
            self.resolvers_len = loaded.len;
        }
        var last_error: anyerror = error.NoNameServers;
        for (self.workspace.resolvers[0..self.resolvers_len]) |server| {
            return self.resolve_with(io, value, server, context) catch |err| {
                if (scope(err) == .transfer) return err;
                last_error = err;
                continue;
            };
        }
        return last_error;
    }

    fn resolve_with(
        self: *Source,
        io: Io,
        value: endpoint.Endpoint,
        server: Io.net.IpAddress,
        context: Context,
    ) ![]const Io.net.IpAddress {
        const time = try operation_time(io, context);
        return dns.resolve(io, .{
            .server = server,
            .host = value.host,
            .port = value.port,
            .timeout_ms = time.timeout_ms,
            .deadline = time.deadline,
        }, .{ .packet = &self.workspace.packet, .addresses = &self.workspace.addresses });
    }

    fn query(
        self: *Source,
        io: Io,
        address: Io.net.IpAddress,
        index: usize,
        context: Context,
    ) !void {
        try check_listener(address, context);
        switch (self.workspace.trackers[index]) {
            .udp => |value| try self.query_udp(io, address, value, index, context),
            .http => |value| try self.query_http(io, address, value, index, context),
        }
    }

    fn check_listener(address: Io.net.IpAddress, context: Context) !void {
        const listener = context.listening_address orelse return;
        if (std.meta.activeTag(listener) != std.meta.activeTag(address))
            return error.AddressFamilyUnsupported;
        if (listener.getPort() == 0) return error.InvalidPort;
        if (context.listening_port) |port|
            if (port != listener.getPort()) return error.InvalidDiscoveryState;
    }

    pub fn tracked_query(
        self: *Source,
        io: Io,
        address: Io.net.IpAddress,
        index: usize,
        context: Context,
    ) !lifecycle.Query {
        try check_listener(address, context);
        const port = context.listening_port orelse if (context.listening_address) |listener|
            listener.getPort()
        else
            try self.listening_port(io, address == .ip4);
        var tracked = self.lifecycle_query(address, index, port, context);
        switch (self.workspace.trackers[index]) {
            .http => |url| tracked.http_url = url,
            .udp => |url| {
                tracked.url_data = url.url_data;
                tracked.host = url.host;
            },
        }
        return tracked;
    }

    fn requested_peers(self: *const Source, context: Context) i32 {
        if (context.announce_only and self.peer_inbox == null) return 0;
        if (context.num_want < 0) return peers_max;
        return @min(context.num_want, peers_max);
    }

    fn admit_tracker_peers(
        self: *Source,
        io: Io,
        announced: []const udp.Peer,
        context: Context,
    ) !void {
        if (!context.announce_only) {
            for (announced) |peer| {
                self.add_peer(tracker.peer_address(peer)) catch |err| switch (err) {
                    error.TooManyPeers => return,
                    error.InvalidPort => continue,
                };
            }
            return;
        }
        const inbox = self.peer_inbox orelse return;
        for (announced) |peer| {
            inbox.push(io, tracker.peer_address(peer)) catch |err| switch (err) {
                error.TooManyPeers => return,
                error.InvalidPort => continue,
                else => return err,
            };
        }
    }

    fn lifecycle_query(
        self: *const Source,
        address: Io.net.IpAddress,
        index: usize,
        port: u16,
        context: Context,
    ) lifecycle.Query {
        return .{
            .address = address,
            .port = port,
            .left_bytes = context.left_bytes,
            .num_want = self.requested_peers(context),
            .url = self.workspace.tracker_urls[index],
            .tier = self.workspace.tracker_tiers[index],
            .tracker_index = @intCast(index),
            .place_wait_ms = self.place_wait_ms(index),
        };
    }

    fn query_http(
        self: *Source,
        io: Io,
        address: Io.net.IpAddress,
        url: http_url.Http,
        index: usize,
        context: Context,
    ) !void {
        const time = try operation_time(io, context);
        const port = context.listening_port orelse if (context.listening_address) |listener|
            listener.getPort()
        else
            try self.listening_port(io, address == .ip4);
        const options = self.network.announce_options(.{
            .address = address,
            .tls_root_der = self.tls_root_der,
            .url = url,
            .info_hash = context.info_hash,
            .peer_id = context.peer_id,
            .key = context.key,
            .left_bytes = context.left_bytes,
            .port = port,
            .num_want = self.requested_peers(context),
            .timeout_ms = time.timeout_ms,
            .deadline = time.deadline,
        });
        var tracked = self.lifecycle_query(address, index, port, context);
        tracked.http_url = url;
        const response = if (self.tracking) |service| try service.query_copy_until(
            tracked,
            &self.workspace.udp_peers,
            time.deadline_ms,
        ) else try http_client.announce(
            io,
            options,
            &self.workspace.http,
        );
        if (response == .failure) return error.TrackerFailure;
        try self.admit_tracker_peers(io, response.success.peers, context);
    }

    fn query_udp(
        self: *Source,
        io: Io,
        address: Io.net.IpAddress,
        url: tracker_url.Udp,
        index: usize,
        context: Context,
    ) !void {
        const time = try operation_time(io, context);
        const port = context.listening_port orelse if (context.listening_address) |listener|
            listener.getPort()
        else
            try self.listening_port(io, address == .ip4);
        var tracked = self.lifecycle_query(address, index, port, context);
        tracked.url_data = url.url_data;
        tracked.host = url.host;
        const response = if (self.tracking) |service| try service.query_copy_until(
            tracked,
            &self.workspace.udp_peers,
            time.deadline_ms,
        ) else try tracker.discover(io, .{
            .address = address,
            .info_hash = context.info_hash,
            .peer_id = context.peer_id,
            .key = context.key,
            .left_bytes = context.left_bytes,
            .port = port,
            .num_want = self.requested_peers(context),
            .timeout_ms = time.timeout_ms,
            .deadline = time.deadline,
            .url_data = url.url_data,
            .proxy = self.network.proxy,
            .hostname = url.host,
        }, .{ .packet = &self.workspace.packet, .peers = &self.workspace.udp_peers });
        if (response == .failure) return error.TrackerFailure;
        try self.admit_tracker_peers(io, response.success.peers, context);
    }

    fn listening_port(self: *Source, io: Io, ipv4: bool) !u16 {
        const slot = if (ipv4) &self.listener_ip4 else &self.listener_ip6;
        if (slot.* == null) {
            const local: Io.net.IpAddress = if (ipv4)
                .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } }
            else
                .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } };
            slot.* = try local.listen(io, .{ .kernel_backlog = 1 });
        }
        return slot.*.?.socket.address.getPort();
    }
};

pub const Timing = struct { timeout_ms: u32, deadline_ms: i64, deadline: Io.Clock.Timestamp };

const Ordered = struct {
    trackers: [trackers_max]Tracker = undefined,
    urls: [trackers_max][]const u8 = undefined,
    tiers: [trackers_max]u8 = undefined,
    count: usize = 0,
    dropped: u32 = 0,

    fn insert(self: *Ordered, value: Tracker, url: []const u8, tier: u8) void {
        for (self.trackers[0..self.count]) |previous| if (previous.eql(value)) return;
        if (self.dropped != 0 or !urls_fit(self.urls[0..self.count], url)) {
            self.dropped += 1;
            return;
        }
        self.trackers[self.count] = value;
        self.urls[self.count] = url;
        self.tiers[self.count] = tier;
        self.count += 1;
    }
};

fn urls_fit(urls: []const []const u8, url: []const u8) bool {
    if (urls.len == trackers_max) return false;
    var urls_bytes = url.len;
    for (urls) |kept| urls_bytes += kept.len;
    return urls_bytes <= tracker_tiers.urls_bytes_max;
}

fn tracker_bit(index: usize) TrackerMask {
    std.debug.assert(index < trackers_max);
    return @as(TrackerMask, 1) << @intCast(index);
}

pub fn trackers_below(count: usize) TrackerMask {
    std.debug.assert(count <= trackers_max);
    if (count == @bitSizeOf(TrackerMask)) return std.math.maxInt(TrackerMask);
    return (@as(TrackerMask, 1) << @intCast(count)) - 1;
}

fn remaining_trackers(mask: TrackerMask, index: usize) usize {
    return @popCount(mask & ~trackers_below(index + 1));
}

test "discovery: tracker masks cover the first and the last admitted tracker" {
    try std.testing.expectEqual(@as(TrackerMask, 0), trackers_below(0));
    try std.testing.expectEqual(@as(TrackerMask, 7), trackers_below(3));
    const all = trackers_below(trackers_max);
    try std.testing.expectEqual(@as(usize, trackers_max), @popCount(all));
    try std.testing.expectEqual(@as(usize, trackers_max - 1), remaining_trackers(all, 0));
    try std.testing.expectEqual(@as(usize, 0), remaining_trackers(all, trackers_max - 1));
    try std.testing.expect(all & tracker_bit(trackers_max - 1) != 0);
}

pub fn candidate_context(io: Io, context: Context, alternatives: usize) !Context {
    if (alternatives == 0) return context;
    if (alternatives >= dns.addresses_max + trackers_max) return error.InvalidDiscoveryState;
    var bounded = context;
    bounded.deadline_ms = try transfer_deadline.candidate_finish_ms(.{
        .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
        .finish_ms = context.deadline_ms,
        .timeout_ms = context.operation_timeout_ms,
        .alternatives = alternatives,
    });
    return bounded;
}

pub fn operation_time(io: Io, context: Context) !Timing {
    if (context.operation_timeout_ms == 0 or context.operation_timeout_ms > 60000) {
        return error.InvalidTimeout;
    }
    const now = Io.Clock.awake.now(io).toMilliseconds();
    const remaining = @as(i96, context.deadline_ms) - now;
    if (remaining <= 0) return error.Timeout;
    const timeout_ms: u32 = @intCast(@min(remaining, context.operation_timeout_ms));
    return .{ .timeout_ms = timeout_ms, .deadline_ms = now + timeout_ms, .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, now + timeout_ms) * std.time.ns_per_ms),
    } };
}

pub const Fatal = peer_failure.Storage || error{
    InvalidDiscoveryState,
    InvalidTimeout,
    PrivateTorrentDhtForbidden,
    DhtTorrentAlreadyRegistered,
};

pub fn scope(err: anyerror) peer_failure.Scope {
    return peer_failure.scope(Fatal, err);
}

test "discovery: remote tracker DNS and peer failures skip one item while local faults stop" {
    try peer_failure.expect_scopes(Fatal, &peer_failure.remote_samples);
    try peer_failure.expect_scopes(Fatal, &.{
        error.NameNotFound,
        error.HttpInvalidResponse,
        error.HttpBodyTooLarge,
        error.TrackerFailure,
        error.InvalidPeers,
        error.InvalidPort,
        error.AddressFamilyUnsupported,
        error.ProxyRefused,
    });
}

test "discovery: source admission deduplicates and preserves URL authentication" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [16]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const magnet = try magnet_module.parse(
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" ++
            "&x.pe=127.0.0.1:80&x.pe=127.0.0.1:80&x.pe=localhost:90" ++
            "&tr=udp://127.0.0.1:80/a?auth=first&tr=udp://127.0.0.1:80/a?auth=second" ++
            "&tr=udp://127.0.0.1:80/a?auth=first&tr=https://example/announce",
        .{
            .parameters = &parameters,
            .decoded = &decoded,
        },
    );
    const source = try Source.init(magnet, workspace);
    try std.testing.expectEqual(@as(usize, 2), source.endpoints_len);
    try std.testing.expectEqual(@as(usize, 2), source.trackers_len);
    try std.testing.expectEqualStrings("/a?auth=first", workspace.trackers[0].udp.url_data);
    try std.testing.expectEqualStrings("/a?auth=second", workspace.trackers[1].udp.url_data);
    try std.testing.expectEqual(peer_failure.Scope.peer, scope(error.NameNotFound));
    try std.testing.expectEqual(peer_failure.Scope.transfer, scope(error.Canceled));
    try std.testing.expectEqual(peer_failure.Scope.transfer, scope(error.SystemResources));
    try std.testing.expectEqual(peer_failure.Scope.peer, scope(error.BufferTooSmall));
}

test "discovery: invalid sources and finite admission capacities fail before I/O" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [256]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const prefix = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567";
    const cases = .{
        .{ prefix, error.PeerDiscoveryUnsupported },
        .{ prefix ++ "&tr=https://example", error.UnsupportedTrackerScheme },
        .{ prefix ++ "&tr=udp://example:0", error.InvalidPort },
        .{ prefix ++ "&x.pe=bad/name:90", error.UnsupportedPeerAddress },
        .{ prefix ++ "&x.pe=localhost:0", error.InvalidPort },
        .{ prefix ++ "&x.pe=localhost:80&so=bad", error.InvalidParameter },
    };
    inline for (cases) |case| {
        const magnet = try magnet_module.parse(case[0], .{
            .parameters = &parameters,
            .decoded = &decoded,
        });
        try std.testing.expectError(case[1], Source.init(magnet, workspace));
    }
    var bytes: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.writeAll(prefix);
    for (0..peers_max + 1) |index| try writer.print("&x.pe=127.0.0.1:{d}", .{index + 1});
    const overflow = try magnet_module.parse(writer.buffered(), .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const peers_kept = try Source.init(overflow, workspace);
    try std.testing.expectEqual(@as(usize, peers_max), peers_kept.endpoints_len);
    try std.testing.expectEqual(@as(u32, 1), peers_kept.endpoints_dropped);
    writer = .fixed(&bytes);
    try writer.writeAll(prefix);
    for (0..trackers_max + 4) |index| try writer.print("&tr=udp://127.0.0.1:{d}", .{index + 1});
    const trackers = try magnet_module.parse(writer.buffered(), .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const trackers_kept = try Source.init(trackers, workspace);
    try std.testing.expectEqual(@as(usize, trackers_max), trackers_kept.trackers_len);
    try std.testing.expectEqual(@as(u32, 4), trackers_kept.trackers_dropped);
    try std.testing.expectEqualStrings(
        "udp://127.0.0.1:64",
        trackers_kept.tracker_url_at(trackers_max - 1).?,
    );
}

test "discovery: HTTP and UDP catalogues share finite admission without merging protocols" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [16]magnet_module.Parameter = undefined;
    var decoded: [1024]u8 = undefined;
    const magnet = try magnet_module.parse(
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" ++
            "&tr=http://localhost/a?auth=first&tr=HTTP://LOCALHOST:80/a?auth=first" ++
            "&tr=udp://localhost:80/a?auth=first&tr=http://localhost/a?auth=second",
        .{ .parameters = &parameters, .decoded = &decoded },
    );
    const source = try Source.init(magnet, workspace);
    try std.testing.expectEqual(@as(usize, 3), source.trackers_len);
    try std.testing.expectEqualStrings("/a?auth=first", workspace.trackers[0].http.target);
    try std.testing.expectEqualStrings("/a?auth=first", workspace.trackers[1].udp.url_data);
    try std.testing.expectEqualStrings("/a?auth=second", workspace.trackers[2].http.target);
    try std.testing.expectEqual(peer_failure.Scope.peer, scope(error.HttpInvalidResponse));
    try std.testing.expectEqual(peer_failure.Scope.peer, scope(error.HttpBodyTooLarge));
    try std.testing.expectEqual(peer_failure.Scope.peer, scope(error.BufferTooSmall));
}

test "discovery: BEP 12 shuffle permutes trackers only within their tier" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const urls = [_][]const u8{
        "http://localhost/a", "http://localhost/b", "http://localhost/c",
        "http://localhost/d", "http://localhost/e",
    };
    var catalog: tracker_tiers.Catalog = .{};
    for (urls, 0..) |url, index| try catalog.append(url, if (index < 4) 0 else 1);
    var reordered = false;
    for (0..16) |round| {
        var source = try Source.init_catalog(catalog, workspace, &.{});
        source.shuffle_tiers(@splat(@intCast(round)));
        try std.testing.expectEqual(@as(usize, 5), source.trackers_len);
        try std.testing.expectEqualStrings(urls[4], source.tracker_url_at(4).?);
        try std.testing.expectEqual(@as(?u8, 1), source.tracker_tier_at(4));
        var seen: u8 = 0;
        for (0..4) |index| {
            const url = source.tracker_url_at(index).?;
            try std.testing.expectEqual(@as(?u8, 0), source.tracker_tier_at(index));
            try std.testing.expectEqualStrings(url[16..], workspace.trackers[index].http.target);
            seen |= @as(u8, 1) << @intCast(url[url.len - 1] - 'a');
            if (!std.mem.eql(u8, url, urls[index])) reordered = true;
        }
        try std.testing.expectEqual(@as(u8, 0b1111), seen);
    }
    try std.testing.expect(reordered);
}

test "discovery: uncached magnet trackers keep one tier each through the load shuffle" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [16]magnet_module.Parameter = undefined;
    var decoded: [1024]u8 = undefined;
    const magnet = try magnet_module.parse(
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" ++
            "&tr=http://localhost/a&tr=http://localhost/b&tr=udp://localhost:80/c",
        .{ .parameters = &parameters, .decoded = &decoded },
    );
    var source = try Source.init(magnet, workspace);
    source.shuffle_tiers(@splat(9));
    try std.testing.expectEqualStrings("http://localhost/a", source.tracker_url_at(0).?);
    try std.testing.expectEqualStrings("http://localhost/b", source.tracker_url_at(1).?);
    try std.testing.expectEqualStrings("udp://localhost:80/c", source.tracker_url_at(2).?);
    try std.testing.expectEqual(@as(?u8, 2), source.tracker_tier_at(2));
}

test "discovery: magnet trackers added to a full metainfo catalog are dropped, not fatal" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [magnet_module.parameters_max]magnet_module.Parameter = undefined;
    var decoded: [4096]u8 = undefined;
    var source: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    try writer.writeAll("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567");
    for (0..40) |index| try writer.print("&tr=udp://127.0.0.1:{d}", .{1000 + index});
    const magnet = try magnet_module.parse(writer.buffered(), .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var catalog: tracker_tiers.Catalog = .{};
    var urls: [trackers_max][32]u8 = undefined;
    for (&urls, 0..) |*url, index| try catalog.append(
        try std.fmt.bufPrint(url, "udp://127.0.0.1:{d}", .{2000 + index}),
        @intCast(index),
    );
    var result = try Source.init_cached(magnet, workspace, .{
        .catalog = catalog,
        .private_torrent = false,
    });
    try std.testing.expectEqual(@as(usize, trackers_max), result.trackers_len);
    try std.testing.expectEqual(@as(u32, 40), result.trackers_dropped);
    try std.testing.expectEqualStrings("udp://127.0.0.1:2063", result.tracker_url_at(63).?);
    var private: Source.Cached = .{ .catalog = catalog, .private_torrent = true };
    try std.testing.expectError(
        error.PrivateTorrentUnsupported,
        Source.init_cached(magnet, workspace, private),
    );
    private.replace_magnet_trackers = true;
    _ = try Source.init_cached(magnet, workspace, private);
    private.replace_magnet_trackers = false;
    _ = try private.catalog.append_new_fitting("udp://127.0.0.1:1000", trackers_max);
    const truncated = try Source.init_cached(magnet, workspace, private);
    try std.testing.expectEqual(@as(u32, 0), truncated.trackers_dropped);
    try std.testing.expectEqualStrings("udp://127.0.0.1:2063", truncated.tracker_url_at(63).?);
    try result.set_network(.{ .obfuscated_urls = &.{"http://127.0.0.1/hidden"} });
    try std.testing.expectEqual(@as(usize, trackers_max), result.trackers_len);
    try std.testing.expectEqualStrings("http://127.0.0.1/hidden", result.tracker_url_at(0).?);
    try std.testing.expectEqual(@as(u32, 41), result.trackers_dropped);
}

test "discovery: magnet and obfuscated trackers share the URL budget of the catalog" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [magnet_module.parameters_max]magnet_module.Parameter = undefined;
    const url_bytes = 1024;
    const fitting = tracker_tiers.urls_bytes_max / url_bytes;
    var urls: [fitting + 1][url_bytes]u8 = @splat(@splat('x'));
    for (&urls, 0..) |*url, index|
        _ = try std.fmt.bufPrint(url, "http://127.0.0.1:{d}/", .{1000 + index});
    const decoded = try std.testing.allocator.alloc(u8, 2 * tracker_tiers.urls_bytes_max);
    defer std.testing.allocator.free(decoded);
    const source = try std.testing.allocator.alloc(u8, 2 * tracker_tiers.urls_bytes_max);
    defer std.testing.allocator.free(source);
    var writer: Io.Writer = .fixed(source);
    try writer.writeAll("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567");
    for (&urls) |*url| try writer.print("&tr={s}", .{url});
    try writer.writeAll("&tr=udp://127.0.0.1:1");
    const magnet = try magnet_module.parse(writer.buffered(), .{
        .parameters = &parameters,
        .decoded = decoded,
    });
    var result = try Source.init(magnet, workspace);
    const catalog = try tracker_tiers.Catalog.from_magnet(magnet);
    try std.testing.expectEqual(@as(usize, fitting), catalog.len);
    try std.testing.expectEqual(catalog.len, result.trackers_len);
    try std.testing.expectEqual(@as(u32, 2), result.trackers_dropped);
    try std.testing.expectEqualStrings(&urls[fitting - 1], result.tracker_url_at(fitting - 1).?);
    try result.set_network(.{ .obfuscated_urls = &.{"http://127.0.0.1/hidden"} });
    try std.testing.expectEqual(@as(usize, fitting), result.trackers_len);
    try std.testing.expectEqualStrings("http://127.0.0.1/hidden", result.tracker_url_at(0).?);
    try std.testing.expectEqualStrings(&urls[fitting - 2], result.tracker_url_at(fitting - 1).?);
}

test "discovery: HTTPS admission requires explicit bounded borrowed trust" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [16]magnet_module.Parameter = undefined;
    var decoded: [1024]u8 = undefined;
    const magnet = try magnet_module.parse(
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" ++
            "&tr=https://localhost/a&tr=HTTPS://LOCALHOST:443/a&tr=http://localhost/a",
        .{ .parameters = &parameters, .decoded = &decoded },
    );
    const untrusted = try Source.init(magnet, workspace);
    try std.testing.expectEqual(@as(usize, 1), untrusted.trackers_len);
    try std.testing.expect(!workspace.trackers[0].http.secure);
    const root_der = "caller owned root";
    const trusted = try Source.init_with_trust(magnet, workspace, null, root_der);
    try std.testing.expectEqual(@as(usize, 2), trusted.trackers_len);
    try std.testing.expect(workspace.trackers[0].http.secure);
    try std.testing.expect(!workspace.trackers[1].http.secure);
    try std.testing.expectEqual(@as(u16, 443), workspace.trackers[0].http.port);
    try std.testing.expectEqual(@intFromPtr(root_der.ptr), @intFromPtr(trusted.tls_root_der.ptr));
    const oversized: [trust_bundle.bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(
        error.InputTooLarge,
        Source.init_with_trust(magnet, workspace, null, &oversized),
    );
}

const v2_prefix = "magnet:?xt=urn:btmh:1220" ++
    "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

test "v2 discovery: shared admission preserves sources trust and v1 rejection" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [32]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const magnet = try magnet_module.parse(v2_prefix ++
        "&x.pe=localhost:90&x.pe=localhost:90&x.pe=[::1]:91" ++
        "&tr=http://localhost/a?auth=one&tr=HTTP://LOCALHOST:80/a?auth=one" ++
        "&tr=udp://localhost:80/a?auth=one&tr=https://localhost/a", .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    try std.testing.expectError(error.UnsupportedFormat, Source.init(magnet, workspace));
    const trust = "borrowed trust";
    const source = try Source.init_v2_with_trust(magnet, workspace, null, trust);
    try std.testing.expectEqual(@as(usize, 2), source.endpoints_len);
    try std.testing.expectEqual(@as(usize, 3), source.trackers_len);
    try std.testing.expectEqual(@as(u16, 0), source.queried_trackers);
    try std.testing.expectEqualStrings("/a?auth=one", workspace.trackers[0].http.target);
    try std.testing.expect(workspace.trackers[2].http.secure);
    try std.testing.expectEqual(@intFromPtr(trust.ptr), @intFromPtr(source.tls_root_der.ptr));
    const untrusted = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    try std.testing.expectEqual(@as(usize, 2), untrusted.trackers_len);
}

test "v2 discovery: invalid routes and selection fail before I O" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [32]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const cases = .{
        .{ v2_prefix, error.PeerDiscoveryUnsupported },
        .{ v2_prefix ++ "&tr=https://localhost/a", error.UnsupportedTrackerScheme },
        .{ v2_prefix ++ "&x.pe=localhost:0", error.InvalidPort },
        .{ v2_prefix ++ "&x.pe=bad/name:80", error.UnsupportedPeerAddress },
        .{ v2_prefix ++ "&tr=http://user@localhost/a", error.InvalidTrackerUrl },
        .{ v2_prefix ++ "&x.pe=localhost:80&so=64", error.InvalidFileIndex },
        .{
            v2_prefix ++ "&xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
            error.PeerDiscoveryUnsupported,
        },
        .{
            "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&x.pe=localhost:80",
            error.UnsupportedFormat,
        },
    };
    inline for (cases) |case| {
        const magnet = try magnet_module.parse(case[0], .{
            .parameters = &parameters,
            .decoded = &decoded,
        });
        try std.testing.expectError(case[1], Source.init_v2_with_trust(
            magnet,
            workspace,
            null,
            &.{},
        ));
    }
}

test "v2 discovery: hostname and literal peers share bounded local resolution" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(v2_prefix ++
        "&x.pe=localhost:90&x.pe=127.0.0.1:91", .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var source = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    defer source.deinit(io);
    const batch = (try source.next_batch(io, v2_context(io))).?;
    try std.testing.expectEqual(@as(usize, 0), batch.start);
    try std.testing.expectEqual(@as(usize, 3), batch.end);
    try std.testing.expectEqual(@as(u16, 90), source.peers()[0].getPort());
    try std.testing.expectEqual(@as(u16, 90), source.peers()[1].getPort());
    try std.testing.expectEqual(@as(u16, 91), source.peers()[2].getPort());
    try std.testing.expectEqual(@as(?Batch, null), try source.next_batch(io, v2_context(io)));
    try std.testing.expectEqual(@as(u16, 0), source.queried_trackers);
}

fn v2_context(io: Io) Context {
    return .{
        .info_hash = .{
            1,  35,  69,  103, 137, 171, 205, 239, 1,  35,
            69, 103, 137, 171, 205, 239, 1,   35,  69, 103,
        },
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 2000,
        .operation_timeout_ms = 1000,
    };
}

const ReplayTracker = struct {
    socket: Io.net.Socket,
    expected_hash: [20]u8,
    announces: u32 = 0,
    messages_max: usize = 4,
    expected_port: ?u16 = null,
    expected_num_want: ?i32 = null,
    announced_peers: []const [6]u8 = &.{.{ 127, 0, 0, 1, 0, 80 }},

    const announced_peers_max = 8;

    fn serve(self: *ReplayTracker, io: Io) !void {
        std.debug.assert(self.announced_peers.len <= announced_peers_max);
        var bytes: [256]u8 = undefined;
        for (0..self.messages_max) |_| {
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            try std.testing.expect(message.data.len >= 16);
            var response: [20 + 6 * announced_peers_max]u8 = @splat(0);
            @memcpy(response[4..8], bytes[12..16]);
            const action = std.mem.readInt(u32, bytes[8..12], .big);
            var length: usize = 16;
            if (action == 0) {
                try std.testing.expectEqual(@as(usize, 16), message.data.len);
                std.mem.writeInt(u64, response[8..16], 123, .big);
            } else {
                try std.testing.expectEqual(@as(u32, 1), action);
                try std.testing.expectEqual(@as(usize, 98), message.data.len);
                try std.testing.expectEqualSlices(u8, &self.expected_hash, bytes[16..36]);
                if (self.expected_port) |port| try std.testing.expectEqual(
                    port,
                    std.mem.readInt(u16, message.data[96..98], .big),
                );
                if (self.expected_num_want) |num_want| try std.testing.expectEqual(
                    num_want,
                    std.mem.readInt(i32, message.data[92..96], .big),
                );
                std.mem.writeInt(u32, response[0..4], 1, .big);
                std.mem.writeInt(u32, response[8..12], 1, .big);
                for (self.announced_peers, 0..) |peer, index| {
                    @memcpy(response[20 + 6 * index ..][0..6], &peer);
                }
                length = 20 + 6 * self.announced_peers.len;
                self.announces += 1;
            }
            try self.socket.sendTimeout(io, &message.from, response[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }
};

fn replay_isolation(options: struct { announce_only: bool }) !void {
    const io = testing_io;
    var context = v2_context(io);
    context.announce_only = options.announce_only;
    var remote = ReplayTracker{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .expected_hash = context.info_hash,
        .expected_num_want = if (options.announce_only) 0 else peers_max,
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(ReplayTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var bytes: [512]u8 = undefined;
    const uri = try std.fmt.bufPrint(&bytes, v2_prefix ++ "&x.pe=unresolved.invalid:80" ++
        "&tr=udp://127.0.0.1:1&tr=udp://{f}", .{remote.socket.address});
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(uri, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var dht_workspace: dht_lookup.Workspace = undefined;
    var source = try Source.init_v2_with_trust(magnet, workspace, .{
        .bootstrap = .{ .ip4 = .loopback(1) },
        .workspace = &dht_workspace,
    }, &.{});
    defer source.deinit(io);
    if (options.announce_only) try source.add_peer(.{ .ip4 = .loopback(777) });
    const borrowed = source.peers();
    try source.replay_trackers(io, context, 0);
    try std.testing.expectEqual(@as(u16, 0), source.queried_trackers);
    try source.replay_trackers(io, context, 2);
    try std.testing.expectEqual(@as(u16, 2), source.queried_trackers);
    try std.testing.expectEqual(@as(usize, 0), source.endpoint_next);
    try std.testing.expect(!source.dht.?.queried);
    try std.testing.expectEqual(@as(usize, 1), source.peers().len);
    if (options.announce_only) try std.testing.expectEqual(@as(u16, 777), borrowed[0].getPort());
    try source.replay_trackers(io, context, 2);
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 2), remote.announces);
    try std.testing.expectEqual(
        @as(u16, if (options.announce_only) 777 else 80),
        source.peers()[0].getPort(),
    );
    try std.testing.expectEqual(@as(usize, 0), source.tracker_next);
    try std.testing.expectEqual(@as(usize, 1), source.peers().len);
    try std.testing.expectError(
        error.InvalidDiscoveryState,
        source.replay_trackers(io, context, 4),
    );
}

test "v2 discovery: replay only reannounces selected tracker without DHT or endpoints" {
    try replay_isolation(.{ .announce_only = false });
}

test "torrent envelope: announcement only replay ignores peers and preserves discovery cursor" {
    try replay_isolation(.{ .announce_only = true });
}

test "torrent envelope: announcement only replay feeds tracker peers to the live inbox" {
    const io = testing_io;
    var context = v2_context(io);
    context.announce_only = true;
    var remote = ReplayTracker{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .expected_hash = context.info_hash,
        .expected_num_want = peers_max,
        .messages_max = 2,
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(ReplayTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var bytes: [256]u8 = undefined;
    const uri = try std.fmt.bufPrint(&bytes, v2_prefix ++ "&tr=udp://{f}", .{
        remote.socket.address,
    });
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(uri, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var source = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    defer source.deinit(io);
    var inbox_records: peer_inbox_module.Records = undefined;
    var inbox: peer_inbox_module.Inbox = .{ .records = &inbox_records };
    source.peer_inbox = &inbox;
    try source.replay_trackers(io, context, 1);
    try future.await(io);
    try std.testing.expectEqual(@as(usize, 0), source.peers().len);
    var revision: u64 = 0;
    const delivered = (try inbox.next_since(io, &revision)) orelse return error.TestExpectedPeer;
    try std.testing.expect(delivered.eql(&.{ .ip4 = .loopback(80) }));
    try std.testing.expectEqual(@as(?Io.net.IpAddress, null), try inbox.next_since(io, &revision));
}

test "discovery: peers named by the magnet are given out once, hosts through the inbox" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" ++
            "&x.pe=localhost:90&x.pe=127.0.0.1:80&x.pe=127.0.0.1:81",
        .{ .parameters = &parameters, .decoded = &decoded },
    );
    var source = try Source.init(magnet, workspace);
    const context = v2_context(io);
    try source.forward_hosts(io, context);
    try std.testing.expect(source.admit_addresses());
    try std.testing.expect(!source.admit_addresses());
    try std.testing.expectEqual(@as(usize, 2), source.peers_len);
    try std.testing.expect(source.peers()[0].eql(&.{ .ip4 = .loopback(80) }));
    try std.testing.expect(source.peers()[1].eql(&.{ .ip4 = .loopback(81) }));
    var inbox_records: peer_inbox_module.Records = undefined;
    var inbox: peer_inbox_module.Inbox = .{ .records = &inbox_records };
    source.peer_inbox = &inbox;
    var revision: u64 = 0;
    var addresses: [peer_inbox_module.peers_max]Io.net.IpAddress = undefined;
    try source.forward_hosts(io, context);
    const named = try inbox.copy_since(io, &revision, &addresses);
    try std.testing.expect(named.len != 0);
    for (named) |address| try std.testing.expectEqual(@as(u16, 90), address.getPort());
    try source.forward_hosts(io, context);
    try std.testing.expectEqual(revision, try inbox.current_revision(io));
}

test "v2 discovery: finite capacities and initialization budgets reject excess" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [256]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    var bytes: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.writeAll(v2_prefix);
    for (0..peers_max + 1) |index| try writer.print("&x.pe=127.0.0.1:{d}", .{index + 1});
    const peers_magnet = try magnet_module.parse(writer.buffered(), .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const peers_kept = try Source.init_v2_with_trust(peers_magnet, workspace, null, &.{});
    try std.testing.expectEqual(@as(usize, peers_max), peers_kept.endpoints_len);
    try std.testing.expectEqual(@as(u32, 1), peers_kept.endpoints_dropped);
    writer = .fixed(&bytes);
    try writer.writeAll(v2_prefix);
    for (0..trackers_max + 1) |index| try writer.print("&tr=udp://127.0.0.1:{d}", .{index + 1});
    const trackers_magnet = try magnet_module.parse(writer.buffered(), .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const trackers_kept = try Source.init_v2_with_trust(trackers_magnet, workspace, null, &.{});
    try std.testing.expectEqual(@as(usize, trackers_max), trackers_kept.trackers_len);
    try std.testing.expectEqual(@as(u32, 1), trackers_kept.trackers_dropped);
    const oversized: [trust_bundle.bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(
        error.InputTooLarge,
        Source.init_v2_with_trust(trackers_magnet, workspace, null, &oversized),
    );
    var dht_workspace: dht_lookup.Workspace = undefined;
    try std.testing.expectError(error.InvalidPort, Source.init_v2_with_trust(
        trackers_magnet,
        workspace,
        .{ .bootstrap = .{ .ip4 = .loopback(0) }, .workspace = &dht_workspace },
        &.{},
    ));
}

test "v2 discovery: normal tracker query records mask and SHA256 prefix" {
    const io = testing_io;
    const context = v2_context(io);
    var remote = ReplayTracker{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .expected_hash = context.info_hash,
        .messages_max = 2,
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(ReplayTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var bytes: [256]u8 = undefined;
    const uri = try std.fmt.bufPrint(&bytes, v2_prefix ++ "&tr=udp://{f}", .{
        remote.socket.address,
    });
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(uri, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var source = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    defer source.deinit(io);
    const batch = (try source.next_batch(io, context)).?;
    try future.await(io);
    try std.testing.expectEqual(@as(usize, 0), batch.start);
    try std.testing.expectEqual(@as(usize, 1), batch.end);
    try std.testing.expectEqual(@as(u16, 1), source.queried_trackers);
    try std.testing.expectEqual(@as(u32, 1), remote.announces);
    try std.testing.expectEqual(@as(u16, 80), source.peers()[0].getPort());
}

test "tracker exchange: successful announces are recorded and exchanged URLs feed discovery" {
    const io = testing_io;
    const context = v2_context(io);
    var remote = ReplayTracker{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .expected_hash = context.info_hash,
        .messages_max = 2,
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(ReplayTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const book = try std.testing.allocator.create(swarm.TrackerExchange);
    defer std.testing.allocator.destroy(book);
    book.* = .{ .list = .{ .local_hosts_allowed = true } };
    var bytes: [256]u8 = undefined;
    const uri = try std.fmt.bufPrint(&bytes, v2_prefix ++ "&tr=udp://{f}", .{
        remote.socket.address,
    });
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(uri, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    var source = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    defer source.deinit(io);
    source.tracker_exchange = book;
    _ = (try source.next_batch(io, context)).?;
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), book.list.len);
    try std.testing.expect(book.list.contacted.isSet(0));
    _ = try book.merge(io, &.{ "udp://127.0.0.1:9/announce", "http://127.0.0.1:9/a", "bogus" });
    try std.testing.expectEqual(@as(u32, 2), try source.adopt_exchanged(io));
    try std.testing.expectEqual(@as(usize, 3), source.trackers_len);
    try std.testing.expectEqual(@as(u32, 0), try source.adopt_exchanged(io));
    source.private_torrent = true;
    _ = try book.merge(io, &.{"udp://127.0.0.1:10/announce"});
    try std.testing.expectEqual(@as(u32, 0), try source.adopt_exchanged(io));
    try std.testing.expectEqual(@as(usize, 3), source.trackers_len);
}

test "v2 discovery: dual hashes share v2 sources while legacy discovery stays strict" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const magnet = try magnet_module.parse(v2_prefix ++
        "&xt=urn:btih:0123456789abcdef0123456789abcdef01234567&x.pe=localhost:6881", .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const source = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    try std.testing.expectEqual(@as(usize, 1), source.endpoints_len);
    try std.testing.expectError(error.UnsupportedFormat, Source.init(magnet, workspace));
}

test "direct discovery: metainfo catalogue is bounded deduplicated and independent of magnet text" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var catalog: @import("../tracker/tiers.zig").Catalog = .{};
    catalog.entries[0] = .{ .url = "udp://127.0.0.1:1234/direct", .tier = 0 };
    catalog.entries[1] = catalog.entries[0];
    catalog.entries[2] = .{ .url = "http://127.0.0.1:1235/announce", .tier = 1 };
    catalog.len = 3;
    const source = try Source.init_catalog(catalog, workspace, &.{});
    try std.testing.expectEqual(@as(usize, 2), source.trackers_len);
    try std.testing.expectEqual(@as(usize, 0), source.endpoints_len);
    try std.testing.expectEqual(@as(usize, 0), source.peers_len);
    catalog.len = trackers_max + 1;
    try std.testing.expectError(
        error.TooManyTrackers,
        Source.init_catalog(catalog, workspace, &.{}),
    );
    catalog.entries[0].url = "https://127.0.0.1:1234/direct";
    catalog.len = 1;
    const refused = try Source.init_catalog(catalog, workspace, &.{});
    try std.testing.expectEqual(@as(usize, 0), refused.trackers_len);
    try std.testing.expectEqual(@as(anyerror, error.UnsupportedTrackerScheme), refused.last_error);
}

test "discovery: a refused tracker leaves the others in their tiers" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    const magnet = try magnet_module.parse(
        "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567" ++
            "&tr=http://127.0.0.1:7/a%3Fkey%3D1&tr=udp://127.0.0.1:8",
        .{ .parameters = &parameters, .decoded = &decoded },
    );
    var catalog: tracker_tiers.Catalog = .{};
    try catalog.append("http://127.0.0.1:1/a?key=1", 0);
    try catalog.append("udp://127.0.0.1:2", 0);
    try catalog.append("udp://127.0.0.1:0", 1);
    try catalog.append("http://127.0.0.1:3/a", 2);
    const mixed = try Source.init_cached(magnet, workspace, .{
        .catalog = catalog,
        .private_torrent = false,
    });
    try std.testing.expectEqual(@as(usize, 3), mixed.trackers_len);
    try std.testing.expectEqualStrings("udp://127.0.0.1:2", mixed.tracker_url_at(0).?);
    try std.testing.expectEqualStrings("http://127.0.0.1:3/a", mixed.tracker_url_at(1).?);
    try std.testing.expectEqualStrings("udp://127.0.0.1:8", mixed.tracker_url_at(2).?);
    for ([_]u8{ 0, 2, 3 }, 0..) |tier, index|
        try std.testing.expectEqual(tier, mixed.tracker_tier_at(index).?);
    try std.testing.expectEqual(@as(anyerror, error.NoPeers), mixed.last_error);
    try std.testing.expectEqual(@as(usize, 1), (try Source.init(magnet, workspace)).trackers_len);
    const direct = try Source.init_catalog(catalog, workspace, &.{});
    try std.testing.expectEqual(@as(usize, 2), direct.trackers_len);
    catalog.len = 1;
    const private = try Source.init_cached(magnet, workspace, .{
        .catalog = catalog,
        .private_torrent = true,
        .replace_magnet_trackers = true,
    });
    try std.testing.expectEqual(@as(usize, 0), private.trackers_len);
    try std.testing.expectEqual(@as(anyerror, error.InvalidTrackerUrl), private.last_error);
}

test "direct discovery: WebSocket-only catalogues are left to WebRTC discovery" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var catalog: @import("../tracker/tiers.zig").Catalog = .{};
    catalog.entries[0] = .{ .url = "ws://127.0.0.1:8000/announce", .tier = 0 };
    catalog.entries[1] = .{ .url = "WSS://tracker.example/announce", .tier = 1 };
    catalog.len = 2;
    const source = try Source.init_catalog(catalog, workspace, &.{});
    try std.testing.expectEqual(@as(usize, 0), source.trackers_len);
    catalog.entries[2] = .{ .url = "https://127.0.0.1:1234/direct", .tier = 2 };
    catalog.len = 3;
    const refused = try Source.init_catalog(catalog, workspace, &.{});
    try std.testing.expectEqual(@as(usize, 0), refused.trackers_len);
    try std.testing.expectEqual(@as(anyerror, error.UnsupportedTrackerScheme), refused.last_error);
}

test "direct discovery: incompatible tracker family sends nothing and compatible tracker proceeds" {
    const io = testing_io;
    var context = v2_context(io);
    context.listening_address = .{ .ip4 = .loopback(6881) };
    const wrong = try (Io.net.IpAddress{ .ip6 = .loopback(0) }).bind(
        io,
        .{ .mode = .dgram, .protocol = .udp },
    );
    defer wrong.close(io);
    var remote: ReplayTracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(
            io,
            .{ .mode = .dgram, .protocol = .udp },
        ),
        .expected_hash = context.info_hash,
        .messages_max = 2,
        .expected_port = 6881,
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(ReplayTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var wrong_url: [128]u8 = undefined;
    var compatible_url: [128]u8 = undefined;
    var catalog: @import("../tracker/tiers.zig").Catalog = .{};
    catalog.entries[0] = .{
        .url = try std.fmt.bufPrint(&wrong_url, "udp://{f}", .{wrong.address}),
        .tier = 0,
    };
    catalog.entries[1] = .{
        .url = try std.fmt.bufPrint(&compatible_url, "udp://{f}", .{remote.socket.address}),
        .tier = 1,
    };
    catalog.len = 2;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = try Source.init_catalog(catalog, workspace, &.{});
    defer source.deinit(io);
    try source.replay_trackers(io, context, 3);
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), remote.announces);
    try std.testing.expectEqual(error.AddressFamilyUnsupported, source.last_error);
    try std.testing.expectEqual(peer_failure.Scope.peer, scope(source.last_error));
    try std.testing.expect(source.listener_ip4 == null and source.listener_ip6 == null);
    var bytes: [64]u8 = undefined;
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(25) } };
    try std.testing.expectError(error.Timeout, wrong.receiveTimeout(io, &bytes, timeout));
}

test "discovery: a replayed tracker hands its peers to the walk without a second announce" {
    const io = testing_io;
    var context = v2_context(io);
    context.listening_address = .{ .ip4 = .loopback(6881) };
    var remote: ReplayTracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(
            io,
            .{ .mode = .dgram, .protocol = .udp },
        ),
        .expected_hash = context.info_hash,
        .messages_max = 2,
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(ReplayTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url: [128]u8 = undefined;
    var catalog: @import("../tracker/tiers.zig").Catalog = .{};
    catalog.entries[0] = .{
        .url = try std.fmt.bufPrint(&url, "udp://{f}", .{remote.socket.address}),
        .tier = 0,
    };
    catalog.len = 1;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = try Source.init_catalog(catalog, workspace, &.{});
    defer source.deinit(io);
    try source.replay_trackers(io, context, 1);
    try future.await(io);
    const batch = (try source.next_available_batch(io, context)) orelse
        return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 1), batch.end - batch.start);
    try std.testing.expectEqual(@as(u16, 80), source.peers()[batch.start].getPort());
    try std.testing.expect(try source.next_available_batch(io, context) == null);
    try std.testing.expectEqual(@as(u32, 1), remote.announces);
}

fn replay_announced_peers(
    announced: []const [6]u8,
    prefilled_len: usize,
    admitted: *[peers_max]Io.net.IpAddress,
) ![]const Io.net.IpAddress {
    const io = testing_io;
    var context = v2_context(io);
    context.listening_address = .{ .ip4 = .loopback(6881) };
    var remote: ReplayTracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(
            io,
            .{ .mode = .dgram, .protocol = .udp },
        ),
        .expected_hash = context.info_hash,
        .messages_max = 2,
        .announced_peers = announced,
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(ReplayTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url: [128]u8 = undefined;
    var catalog: @import("../tracker/tiers.zig").Catalog = .{};
    catalog.entries[0] = .{
        .url = try std.fmt.bufPrint(&url, "udp://{f}", .{remote.socket.address}),
        .tier = 0,
    };
    catalog.len = 1;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = try Source.init_catalog(catalog, workspace, &.{});
    defer source.deinit(io);
    for (0..prefilled_len) |index| {
        try source.add_peer(.{ .ip4 = .loopback(@intCast(2000 + index)) });
    }
    try source.replay_trackers(io, context, 1);
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), remote.announces);
    const peers = source.peers();
    @memcpy(admitted[0..peers.len], peers);
    return admitted[0..peers.len];
}

test "discovery: a tracker peer with port zero is dropped and the walk continues" {
    var admitted: [peers_max]Io.net.IpAddress = undefined;
    const peers = try replay_announced_peers(&.{
        .{ 146, 70, 197, 95, 0, 0 },
        .{ 127, 0, 0, 1, 0, 80 },
    }, 0, &admitted);
    try std.testing.expectEqual(@as(usize, 1), peers.len);
    try std.testing.expect(peers[0].eql(&.{ .ip4 = .loopback(80) }));
}

test "discovery: tracker peers beyond the discovery capacity are dropped without failing" {
    var admitted: [peers_max]Io.net.IpAddress = undefined;
    const peers = try replay_announced_peers(&.{
        .{ 127, 0, 0, 1, 0, 80 },
        .{ 127, 0, 0, 1, 0, 81 },
        .{ 127, 0, 0, 1, 0, 82 },
    }, peers_max - 1, &admitted);
    try std.testing.expectEqual(@as(usize, peers_max), peers.len);
    try std.testing.expect(peers[peers_max - 1].eql(&.{ .ip4 = .loopback(80) }));
}

test "discovery: injected peers beyond the discovery capacity are dropped without failing" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var inbox_records: @import("peer_inbox.zig").Records = undefined;
    var inbox: @import("peer_inbox.zig").Inbox = .{ .records = &inbox_records };
    var source: Source = .{ .workspace = workspace, .peer_inbox = &inbox };
    for (0..peers_max - 1) |index| {
        try source.add_peer(.{ .ip4 = .loopback(@intCast(3000 + index)) });
    }
    try inbox.push(io, .{ .ip4 = .loopback(4001) });
    try inbox.push(io, .{ .ip4 = .loopback(4002) });
    const batch = (try source.injected_batch(io)) orelse return error.TestExpectedPeer;
    try std.testing.expectEqual(@as(usize, peers_max - 1), batch.start);
    try std.testing.expectEqual(@as(usize, peers_max), batch.end);
    try std.testing.expectEqual(error.TooManyPeers, source.last_error);
}

test "discovery: injected metadata peers retry known endpoints and prioritize new contacts" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var inbox_records: @import("peer_inbox.zig").Records = undefined;
    var inbox: @import("peer_inbox.zig").Inbox = .{ .records = &inbox_records };
    var source: Source = .{ .workspace = workspace, .peer_inbox = &inbox };
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(5001) };
    const second: Io.net.IpAddress = .{ .ip4 = .loopback(5002) };
    try source.add_peer(first);
    try inbox.push(io, first);
    try std.testing.expectEqual(@as(usize, 0), (try source.injected_batch(io)).?.start);
    try std.testing.expect(try source.injected_batch(io) == null);
    try inbox.push(io, second);
    try inbox.push(io, first);
    const appended = (try source.injected_batch(io)).?;
    try std.testing.expectEqual(@as(usize, 1), appended.start);
    try std.testing.expectEqual(@as(usize, 2), appended.end);
    const deferred = try source.injected_batch(io) orelse return error.TestMissingRetry;
    try std.testing.expectEqual(@as(usize, 0), deferred.start);
    try std.testing.expectEqual(@as(usize, 1), deferred.end);
    try inbox.push(io, second);
    const retry = (try source.injected_batch(io)).?;
    try std.testing.expectEqual(@as(usize, 1), retry.start);
    try std.testing.expectEqual(@as(usize, 2), retry.end);
    try std.testing.expectEqual(@as(usize, 2), source.peers_len);
}

fn deliver_delayed_peer(inbox: *@import("peer_inbox.zig").Inbox, io: Io) !void {
    try io.sleep(.fromMilliseconds(15), .awake);
    try inbox.push(io, .{ .ip4 = .loopback(5001) });
}

test "discovery: managed waiting accepts late contacts preserves deadline and cancels" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var inbox_records: @import("peer_inbox.zig").Records = undefined;
    var inbox: @import("peer_inbox.zig").Inbox = .{ .records = &inbox_records };
    var source: Source = .{
        .workspace = workspace,
        .peer_inbox = &inbox,
        .wait_for_peers = true,
    };
    var context: Context = .{
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 1000,
        .operation_timeout_ms = 100,
    };
    var producer = try io.concurrent(deliver_delayed_peer, .{ &inbox, io });
    defer producer.cancel(io) catch {};
    const batch = (try source.next_available_batch(io, context)).?;
    try producer.await(io);
    try std.testing.expectEqual(@as(usize, 0), batch.start);
    try std.testing.expectEqual(@as(usize, 1), batch.end);
    try std.testing.expectEqual(@as(u16, 5001), source.peers()[0].getPort());
    var waiter = try io.concurrent(Source.next_available_batch, .{ &source, io, context });
    try std.testing.expectError(error.Canceled, waiter.cancel(io));
    context.deadline_ms = Io.Clock.awake.now(io).toMilliseconds() - 1;
    try std.testing.expectError(error.Timeout, source.next_available_batch(io, context));
    context.deadline_ms += 1000;
    source.wait_for_peers = false;
    try std.testing.expect(try source.next_available_batch(io, context) == null);
}

test "discovery: waiting retries known peers with exponential backoff" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source: Source = .{ .workspace = workspace, .wait_for_peers = true };
    try std.testing.expect(source.known_retry_batch(1000) == null);
    try source.add_peer(.{ .ip4 = .loopback(6001) });
    try source.add_peer(.{ .ip4 = .loopback(6002) });
    try std.testing.expect(source.known_retry_batch(1000) == null);
    try std.testing.expect(source.known_retry_batch(1999) == null);
    const first = source.known_retry_batch(2000) orelse return error.TestMissingRetry;
    try std.testing.expectEqual(@as(usize, 0), first.start);
    try std.testing.expectEqual(@as(usize, 2), first.end);
    try std.testing.expect(source.known_retry_batch(2000) == null);
    try std.testing.expect(source.known_retry_batch(3999) == null);
    try std.testing.expect(source.known_retry_batch(4000) != null);
    source.known_retries = 255;
    try std.testing.expect(source.known_retry_batch(5000) == null);
    try std.testing.expect(source.known_retry_batch(64_999) == null);
    try std.testing.expect(source.known_retry_batch(65_000) != null);
}

const FamilyTracker = struct {
    socket: Io.net.Socket,
    connections: u32 = 0,
    announces: u32 = 0,

    fn serve(self: *FamilyTracker, io: Io) !void {
        var bytes: [256]u8 = undefined;
        for (0..2) |_| {
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) },
            });
            try std.testing.expect(message.data.len >= 16);
            var response: [38]u8 = @splat(0);
            @memcpy(response[4..8], bytes[12..16]);
            const action = std.mem.readInt(u32, bytes[8..12], .big);
            var length: usize = 16;
            if (action == 0) {
                std.mem.writeInt(u64, response[8..16], 123, .big);
                self.connections += 1;
            } else {
                try std.testing.expectEqual(@as(u32, 1), action);
                std.mem.writeInt(u32, response[0..4], 1, .big);
                std.mem.writeInt(u32, response[8..12], 1800, .big);
                if (self.socket.address == .ip6) {
                    response[35] = 1;
                    std.mem.writeInt(u16, response[36..38], 80, .big);
                    length = 38;
                } else {
                    @memcpy(response[20..26], &[_]u8{ 127, 0, 0, 1, 0, 80 });
                    length = 26;
                }
                self.announces += 1;
            }
            try self.socket.sendTimeout(io, &message.from, response[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }
};

const FamilyCaseOptions = struct {
    tracking: bool = false,
    replay: bool = false,
    reverse: bool = false,
};

fn family_tracker_case(options: FamilyCaseOptions) !void {
    var runtime: @import("../io/runtime.zig").Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const listening: Io.net.IpAddress = if (options.reverse)
        .{ .ip4 = .loopback(0) }
    else
        .{ .ip6 = .loopback(0) };
    var remote: FamilyTracker = .{
        .socket = try listening.bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
    };
    defer remote.socket.close(io);
    const port = remote.socket.address.getPort();
    const silent_address: Io.net.IpAddress = if (options.reverse)
        .{ .ip6 = .loopback(port) }
    else
        .{ .ip4 = .loopback(port) };
    const silent = try silent_address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer silent.close(io);
    var task = try io.concurrent(FamilyTracker.serve, .{ &remote, io });
    defer task.cancel(io) catch {};
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var urls: [2][128]u8 = undefined;
    var catalog: @import("../tracker/tiers.zig").Catalog = .{};
    catalog.entries[0] = .{
        .url = if (options.reverse)
            try std.fmt.bufPrint(&urls[0], "udp://{f}", .{silent.address})
        else
            try std.fmt.bufPrint(&urls[0], "udp://localhost:{d}", .{port}),
        .tier = 0,
    };
    catalog.len = 1;
    if (options.reverse) {
        catalog.entries[1] = .{
            .url = try std.fmt.bufPrint(&urls[1], "udp://{f}", .{remote.socket.address}),
            .tier = 1,
        };
        catalog.len = 2;
    }
    var source = try Source.init_catalog(catalog, workspace, &.{});
    defer source.deinit(io);
    try family_tracker_query(io, &source, options);
    try task.await(io);
    try std.testing.expectEqual(
        std.meta.activeTag(remote.socket.address),
        std.meta.activeTag(source.peers()[0]),
    );
    try std.testing.expectEqual(@as(u32, 1), remote.connections);
    try std.testing.expectEqual(@as(u32, 1), remote.announces);
    var packet: [256]u8 = undefined;
    const observed = try silent.receiveTimeout(io, &packet, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(25) },
    });
    try std.testing.expectEqual(@as(usize, 16), observed.data.len);
}

test "discovery family fallback: silent IPv4 leaves time for IPv6 tracker" {
    try family_tracker_case(.{});
}

fn family_tracker_query(io: Io, source: *Source, options: FamilyCaseOptions) !void {
    const workspace = try std.testing.allocator.create(lifecycle.Workspace);
    defer std.testing.allocator.destroy(workspace);
    in_place.assign_defaults(@TypeOf(workspace.*), workspace);
    defer for (workspace.live_records()) |*record| {
        if (record.session) |*session| session.deinit(io);
    };
    var context = v2_context(io);
    context.deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 1000;
    context.operation_timeout_ms = 5000;
    var monitor: @import("../tracker/monitor.zig").Monitor = .{};
    var progress: @import("progress.zig").Progress = .{};
    var policy: std.atomic.Value(i64) = .init(context.deadline_ms + 10000);
    var service: lifecycle.Service = .{
        .io = io,
        .workspace = workspace,
        .monitor = &monitor,
        .progress = &progress,
        .info_hash = context.info_hash,
        .peer_id = context.peer_id,
        .key = context.key,
        .deadline_ms = policy.load(.acquire),
        .policy_deadline_ms = &policy,
        .timeout_ms = 5000,
    };
    const original = service.deadline_ms;
    source.tracking = if (options.tracking) &service else null;
    defer source.tracking = null;
    if (options.replay) {
        const mask: TrackerMask = if (options.reverse) 3 else 1;
        try source.replay_trackers(io, context, mask);
    } else {
        const batch = (try source.next_batch(io, context)) orelse return error.NoPeers;
        try std.testing.expectEqual(@as(usize, 1), batch.end - batch.start);
    }
    try std.testing.expectEqual(@as(usize, 1), source.peers().len);
    try std.testing.expectEqual(original, service.deadline_ms);
    try std.testing.expectEqual(original, policy.load(.acquire));
}

test "discovery family fallback: shared tracker service respects first address budget" {
    try family_tracker_case(.{ .tracking = true });
}

test "discovery family fallback: replay preserves alternate family and policy deadline" {
    try family_tracker_case(.{ .replay = true });
    try family_tracker_case(.{ .replay = true, .tracking = true });
}

test "discovery family fallback: silent IPv6 tracker leaves time for IPv4 tracker" {
    try family_tracker_case(.{ .reverse = true });
    try family_tracker_case(.{ .reverse = true, .tracking = true });
    try family_tracker_case(.{ .reverse = true, .replay = true });
    try family_tracker_case(.{ .reverse = true, .replay = true, .tracking = true });
}

test "discovery family fallback: bounded alternatives retain masks and reject exhausted budgets" {
    const io = testing_io;
    const context = v2_context(io);
    try std.testing.expectEqualDeep(context, try candidate_context(io, context, 0));
    const bounded = try candidate_context(io, context, 1);
    try std.testing.expect(bounded.deadline_ms <= context.deadline_ms);
    try std.testing.expect(bounded.deadline_ms > Io.Clock.awake.now(io).toMilliseconds());
    try std.testing.expectEqualSlices(u8, &context.peer_id, &bounded.peer_id);
    try std.testing.expectEqual(@as(usize, 1), remaining_trackers(0x8001, 0));
    try std.testing.expectEqual(@as(usize, 0), remaining_trackers(0xffff, 15));
    try std.testing.expectEqual(@as(usize, 1), remaining_trackers(0x0015, 2));
    try std.testing.expectError(
        error.InvalidDiscoveryState,
        candidate_context(io, context, dns.addresses_max + trackers_max),
    );
    var expired = context;
    expired.deadline_ms = 0;
    try std.testing.expectError(error.Timeout, candidate_context(io, expired, 1));
    expired = context;
    expired.operation_timeout_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, candidate_context(io, expired, 1));
}

const FakeHttpTracker = struct {
    server: Io.net.Server,
    body: []const u8 = &.{},
    proxy_connect: bool = false,
    connect_bytes: [512]u8 = undefined,
    connect_len: usize = 0,
    request_bytes: [4096]u8 = undefined,
    request_len: usize = 0,

    fn init(io: Io) !FakeHttpTracker {
        return .{ .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
            .kernel_backlog = 1,
        }) };
    }

    fn serve(self: *FakeHttpTracker, io: Io) !void {
        const stream = try @import("../net/tcp_deadline.zig").accept(io, &self.server, .{
            .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
        });
        defer stream.close(io);
        if (self.proxy_connect) {
            self.connect_len = try fake_read_head(io, stream, &self.connect_bytes);
            try fake_write_all(io, stream, "HTTP/1.1 200 Connection established\r\n\r\n");
        }
        self.request_len = try fake_read_head(io, stream, &self.request_bytes);
        var header: [128]u8 = undefined;
        const head = try std.fmt.bufPrint(
            &header,
            "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n",
            .{self.body.len},
        );
        try fake_write_all(io, stream, head);
        try fake_write_all(io, stream, self.body);
    }

    fn request(self: *const FakeHttpTracker) []const u8 {
        return self.request_bytes[0..self.request_len];
    }
};

fn fake_read_head(io: Io, stream: Io.net.Stream, output: []u8) !usize {
    var count: usize = 0;
    while (count < output.len) {
        var slices = [_][]u8{output[count .. count + 1]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) } });
        const received = try result.net_read;
        if (received.data_len == 0) return error.EndOfStream;
        count += received.data_len;
        if (std.mem.endsWith(u8, output[0..count], "\r\n\r\n")) return count;
    }
    return error.BufferTooSmall;
}

fn fake_write_all(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
        } }, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) } });
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

fn fake_magnet(
    uri: []const u8,
    parameters: []magnet_module.Parameter,
    decoded: []u8,
) !magnet_module.Magnet {
    return magnet_module.parse(uri, .{ .parameters = parameters, .decoded = decoded });
}

test "announce network: BEP 8 tracker is admitted first and masked peers are decoded" {
    const io = testing_io;
    const context = v2_context(io);
    var remote = try FakeHttpTracker.init(io);
    defer remote.server.deinit(io);
    var peers = [_]u8{ 127, 0, 0, 1, 0x1a, 0xe9 };
    const masked = try obfuscation.encode_peers(.{
        .info_hash = context.info_hash,
        .pairs = 1,
    }, .ip4, &peers);
    var body: [128]u8 = undefined;
    remote.body = try std.fmt.bufPrint(&body, "d1:ii{d}e8:intervali60e1:ni{d}e5:peers6:{s}e", .{
        masked.i, masked.n, peers,
    });
    var future = try io.concurrent(FakeHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var url_bytes: [64]u8 = undefined;
    const obfuscated_url = try std.fmt.bufPrint(&url_bytes, "http://{f}/announce", .{
        remote.server.socket.address,
    });
    var uri_bytes: [256]u8 = undefined;
    const uri = try std.fmt.bufPrint(&uri_bytes, v2_prefix ++ "&tr=http://{f}/legacy", .{
        remote.server.socket.address,
    });
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try fake_magnet(uri, &parameters, &decoded);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    defer source.deinit(io);
    try source.set_network(.{ .obfuscated_urls = &.{obfuscated_url} });
    try std.testing.expectEqual(@as(usize, 2), source.trackers_len);
    try std.testing.expectEqualStrings(obfuscated_url, workspace.tracker_urls[0]);
    const batch = (try source.next_batch(io, context)).?;
    try future.await(io);
    try std.testing.expectEqual(@as(usize, 1), batch.end - batch.start);
    try std.testing.expectEqual(@as(u16, 6889), source.peers()[0].getPort());
    try std.testing.expect(std.mem.startsWith(u8, remote.request(), "GET /announce?sha_ih="));
    try std.testing.expect(std.mem.indexOf(u8, remote.request(), "info_hash=") == null);
}

test "announce network: failed BEP 8 endpoint defers legacy URL and ssl port is sent" {
    const io = testing_io;
    const context = v2_context(io);
    var remote = try FakeHttpTracker.init(io);
    defer remote.server.deinit(io);
    remote.body = "d8:intervali60e5:peers6:\x7f\x00\x00\x01\x1a\xeae";
    var future = try io.concurrent(FakeHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var uri_bytes: [256]u8 = undefined;
    const uri = try std.fmt.bufPrint(&uri_bytes, v2_prefix ++
        "&tr=http://127.0.0.1:1/legacy&tr=http://{f}/announce", .{remote.server.socket.address});
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try fake_magnet(uri, &parameters, &decoded);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    defer source.deinit(io);
    source.network = .{ .ssl_port = 4433, .obfuscated_urls = &.{"http://127.0.0.1:1/announce"} };
    const batch = (try source.next_batch(io, context)).?;
    try future.await(io);
    try std.testing.expectEqual(@as(usize, 3), source.trackers_len);
    try std.testing.expectEqual(@as(u16, 0b101), source.queried_trackers);
    try std.testing.expectEqual(@as(u16, 1), source.obfuscated_failures);
    try std.testing.expectEqual(@as(usize, 1), batch.end - batch.start);
    try std.testing.expect(std.mem.indexOf(u8, remote.request(), "&ssl_port=4433") != null);
    try std.testing.expect(std.mem.indexOf(u8, remote.request(), "info_hash=") != null);
}

test "announce network: proxy denies UDP offline and forwards tracker hostnames" {
    const io = testing_io;
    const context = v2_context(io);
    var remote = try FakeHttpTracker.init(io);
    defer remote.server.deinit(io);
    remote.proxy_connect = true;
    remote.body = "d8:intervali60e5:peers6:\x7f\x00\x00\x01\x1a\xebe";
    var future = try io.concurrent(FakeHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const silent = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer silent.close(io);
    var uri_bytes: [256]u8 = undefined;
    const uri = try std.fmt.bufPrint(&uri_bytes, v2_prefix ++ "&tr=udp://{f}" ++
        "&tr=http://tracker.i2p/a&tr=http://tracker.invalid:6969/announce", .{silent.address});
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try fake_magnet(uri, &parameters, &decoded);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    defer source.deinit(io);
    try source.set_network(.{ .proxy = .{
        .address = remote.server.socket.address,
        .policy = .{ .kind = .http_connect },
    } });
    const batch = (try source.next_batch(io, context)).?;
    try future.await(io);
    try std.testing.expectEqual(@as(usize, 1), batch.end - batch.start);
    try std.testing.expectEqual(@as(u16, 0b100), source.queried_trackers);
    const connect = remote.connect_bytes[0..remote.connect_len];
    try std.testing.expect(std.mem.startsWith(u8, connect, "CONNECT tracker.invalid:6969 "));
    var packet: [64]u8 = undefined;
    try std.testing.expectError(error.Timeout, silent.receiveTimeout(io, &packet, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(20) },
    }));
    try std.testing.expectEqual(@as(?Batch, null), try source.next_batch(io, context));
}

test "announce network: I2P trackers fail explicitly without network access" {
    const io = testing_io;
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try fake_magnet(v2_prefix ++ "&tr=http://tracker.i2p/a", &parameters, &decoded);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = try Source.init_v2_with_trust(magnet, workspace, null, &.{});
    defer source.deinit(io);
    try std.testing.expectEqual(@as(?Batch, null), try source.next_batch(io, v2_context(io)));
    try std.testing.expectEqual(@as(anyerror, error.I2pTrackerRequiresSam), source.last_error);
    try std.testing.expectEqual(@as(u16, 0), source.queried_trackers);
    try std.testing.expectError(
        error.I2pInvalidBase64,
        source.set_network(.{ .i2p_destination = "bad" }),
    );
}

const SharedDhtFixture = struct {
    const Runtime = @import("../io/runtime.zig").Runtime;
    runtime: *Runtime,
    nodes: [3]*dht_node.Node,
    started: usize = 0,

    fn init(self: *SharedDhtFixture) !void {
        const allocator = std.testing.allocator;
        self.started = 0;
        self.runtime = try allocator.create(Runtime);
        errdefer allocator.destroy(self.runtime);
        try self.runtime.init();
        errdefer self.deinit_nodes();
        var first_port: u16 = 0;
        for (&self.nodes, 0..) |*slot, index| {
            slot.* = try allocator.create(dht_node.Node);
            dht_node.create_in_place(slot.*);
            self.started = index + 1;
            const routers: [1]dht_node.Router = .{.{ .host = "127.0.0.1", .port = first_port }};
            const status = try slot.*.start(self.runtime.io(), .{
                .address_ip4 = .{ .ip4 = .loopback(0) },
                .routers = if (index == 0) &.{} else &routers,
                .settings = .{ .upload_rate_limit = 0, .announce_interval_ms = 1000 },
            });
            if (index == 0) first_port = status.ip4.bound_address.?.getPort();
        }
    }

    fn deinit_nodes(self: *SharedDhtFixture) void {
        for (self.nodes[0..self.started]) |node| {
            node.close(self.runtime.io());
            std.testing.allocator.destroy(node);
        }
        self.started = 0;
    }

    fn deinit(self: *SharedDhtFixture) void {
        self.deinit_nodes();
        self.runtime.deinit();
        std.testing.allocator.destroy(self.runtime);
    }
};

fn dht_lookup_failed(err: anyerror) bool {
    return err != error.Canceled and err != error.NoPeers;
}

test "discovery: an empty DHT lookup is not a lookup failure" {
    try std.testing.expect(!dht_lookup_failed(error.NoPeers));
    try std.testing.expect(!dht_lookup_failed(error.Canceled));
    try std.testing.expect(dht_lookup_failed(error.Timeout));
}

test "discovery: shared session DHT node delivers torrent peers through the inbox" {
    var fixture: SharedDhtFixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const io = fixture.runtime.io();
    const info_hash: [20]u8 = @splat(0x5d);
    _ = try fixture.nodes[1].add_torrent(io, .{ .info_hash = info_hash, .port = 7001 });
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var inbox_records: peer_inbox_module.Records = undefined;
    var inbox: peer_inbox_module.Inbox = .{ .records = &inbox_records };
    var source: Source = .{ .workspace = workspace, .peer_inbox = &inbox };
    defer source.deinit(io);
    try source.attach_shared_dht(io, .{
        .node = fixture.nodes[2],
        .info_hash = info_hash,
        .port = 7002,
    });
    try std.testing.expectError(error.DhtTorrentAlreadyRegistered, source.attach_shared_dht(io, .{
        .node = fixture.nodes[2],
        .info_hash = info_hash,
        .port = 7002,
    }));
    const context: Context = .{
        .info_hash = info_hash,
        .peer_id = @splat(1),
        .key = 1,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 30000,
        .operation_timeout_ms = 1000,
    };
    const expected: Io.net.IpAddress = .{ .ip4 = .loopback(7001) };
    while (try source.next_available_batch(io, context)) |batch| {
        for (source.peers()[batch.start..batch.end]) |peer| {
            if (peer.eql(&expected)) break;
        } else continue;
        break;
    }
    try std.testing.expect((try source.shared_dht_stats(io)).?.responders >= 1);
    source.detach_shared_dht(io);
    try std.testing.expect(try source.shared_dht_stats(io) == null);
    var private: Source = .{
        .workspace = workspace,
        .peer_inbox = &inbox,
        .private_torrent = true,
    };
    try std.testing.expectError(error.PrivateTorrentDhtForbidden, private.attach_shared_dht(io, .{
        .node = fixture.nodes[2],
        .info_hash = info_hash,
        .port = 7002,
    }));
}

const TierTracker = struct {
    socket: Io.net.Socket,
    peer_port: u16,
    announces: u32 = 0,

    fn serve(self: *TierTracker, io: Io) anyerror!void {
        for (0..2) |_| {
            var bytes: [256]u8 = undefined;
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) },
            });
            var response: [26]u8 = @splat(0);
            @memcpy(response[4..8], message.data[12..16]);
            const action = std.mem.readInt(u32, message.data[8..12], .big);
            var length: usize = 16;
            if (action == 1) {
                std.mem.writeInt(u32, response[0..4], 1, .big);
                std.mem.writeInt(u32, response[8..12], 60, .big);
                @memcpy(response[20..24], &[_]u8{ 127, 0, 0, 1 });
                std.mem.writeInt(u16, response[24..26], self.peer_port, .big);
                length = 26;
                self.announces += 1;
            } else std.mem.writeInt(u64, response[8..16], 5, .big);
            try self.socket.sendTimeout(io, &message.from, response[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }
};

fn tier_walk_case(fanout: ?tracker_tiers.Fanout) !u32 {
    const io = testing_io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var trackers: [2]TierTracker = undefined;
    var urls: [2][64]u8 = undefined;
    var catalog: tracker_tiers.Catalog = .{};
    for (&trackers, 0..) |*remote, index| {
        remote.* = .{
            .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .peer_port = @intCast(7000 + index),
        };
        const url = try std.fmt.bufPrint(&urls[index], "udp://{f}", .{remote.socket.address});
        try catalog.append(url, @intCast(index));
    }
    defer for (&trackers) |*remote| remote.socket.close(io);
    var futures: [2]Io.Future(anyerror!void) = undefined;
    for (&trackers, &futures) |*remote, *future| {
        future.* = try io.concurrent(TierTracker.serve, .{ remote, io });
    }
    defer for (&futures) |*future| {
        _ = future.cancel(io) catch {};
    };
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var source = try Source.init_catalog(catalog, workspace, &.{});
    defer source.deinit(io);
    source.fanout = fanout;
    var context = v2_context(io);
    context.listening_port = 6881;
    const first = (try source.next_batch(io, context)).?;
    try std.testing.expectEqual(@as(u16, 7000), source.peers()[first.start].getPort());
    try std.testing.expectEqual(@as(u8, 1), source.tracker_tier_at(1).?);
    try std.testing.expect(source.tracker_url_at(2) == null);
    if (try source.next_batch(io, context)) |second| {
        try std.testing.expectEqual(@as(u16, 7001), source.peers()[second.start].getPort());
    }
    return trackers[0].announces + trackers[1].announces;
}

test "discovery tiers: BEP 12 walk stops after the first working tier unless fanned out" {
    try std.testing.expectEqual(@as(u32, 2), try tier_walk_case(null));
    try std.testing.expectEqual(@as(u32, 1), try tier_walk_case(.{}));
    const all: tracker_tiers.Fanout = .{ .announce_to_all_tiers = true };
    try std.testing.expectEqual(@as(u32, 2), try tier_walk_case(all));
}

test "silent tracker: a download's first announces leave it for the end" {
    const io = testing_io;
    const gate_test = @import("../tracker/http_gate_test.zig");
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var catalog: tracker_tiers.Catalog = .{};
    try catalog.append("http://127.0.0.1:1/a", 0);
    try catalog.append("http://127.0.0.1:2/a", 1);
    try catalog.append("http://127.0.0.1:3/a", 2);
    var source = try Source.init_catalog(catalog, workspace, &.{});
    defer source.deinit(io);
    var gate: http_client.Gate = .{};
    source.network.limits.gate = &gate;
    try gate_test.mark_silent(&gate, io, source.tracker_url_at(0).?);
    try std.testing.expectEqual(@as(?usize, 1), source.next_tracker_index(io));
    try std.testing.expectEqual(@as(?usize, 2), source.next_tracker_index(io));
    try std.testing.expectEqual(@as(?usize, 0), source.next_tracker_index(io));
    try std.testing.expectEqual(@as(?usize, null), source.next_tracker_index(io));
    for ([_]usize{ 1, 2 }) |index| {
        try gate_test.mark_silent(&gate, io, source.tracker_url_at(index).?);
    }
    source.tracker_next = 0;
    source.delayed_trackers = 0;
    try std.testing.expectEqual(@as(?usize, 0), source.next_tracker_index(io));
    try std.testing.expectEqual(@as(?usize, 1), source.next_tracker_index(io));
    try std.testing.expectEqual(@as(?usize, 2), source.next_tracker_index(io));
    try std.testing.expectEqual(@as(?usize, null), source.next_tracker_index(io));
}
