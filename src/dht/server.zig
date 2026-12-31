const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const protocol = @import("server_protocol.zig");
const quota = @import("server_quota.zig");
const message = @import("message.zig");
const identity = @import("identity.zig");
const bootstrap_module = @import("bootstrap.zig");
const routing = @import("routing_table.zig");
const routing_session = @import("routing_session.zig");
const cache_codec = @import("routing_cache.zig");
const cache_store = @import("routing_store.zig");
const shared_state = @import("server_state.zig");
const item_store = @import("item_store.zig");
const torrents = @import("torrents.zig");
const torrent_search = @import("torrent_search.zig");
const settings_module = @import("settings.zig");
const udp_relay = @import("../net/proxy/udp_relay.zig");
const udp_share = @import("../net/udp_share.zig");
const udp_send = @import("../net/udp_send.zig");

pub const packets_per_turn_max = 32;
pub const turn_pause_ms = 1;
pub const network_error_pause_ms = 10;
pub const send_timeout_ms_max = 100;
pub const amplification_factor_max = 3;
pub const identity_change_interval_ms_min = 30 * std.time.ms_per_min;
pub const maintenance_interval_ms = 1000;
pub const checkpoint_interval_ms = 5000;
const resolve_poll_ms = 50;
pub const AddressFilter = struct {
    context: *anyopaque,
    allows: *const fn (context: *anyopaque, io: Io, address: Io.net.IpAddress) bool,

    pub fn blocks(self: AddressFilter, io: Io, address: Io.net.IpAddress) bool {
        return !self.allows(self.context, io, address);
    }
};
pub const Options = struct {
    address: Io.net.IpAddress,
    timeout_ms: ?u32 = 30000,
    status: ?*Io.Writer = null,
    bootstrap: ?Io.net.IpAddress = null,
    public_bootstrap: ?bootstrap_module.Config = null,
    public_address: ?Io.net.IpAddress = null,
    read_only: bool = false,
    cache: ?*cache_store.Store = null,
    control: ?*shared_state.Control = null,
    torrents: ?*torrents.Registry = null,
    routers: ?*const bootstrap_module.Routers = null,
    saved: ?cache_codec.Decoded = null,
    settings: settings_module.Settings = .{},
    address_filter: ?AddressFilter = null,
    relay: ?udp_relay.Relay = null,
    relay_route: ?*udp_relay.Route = null,
    shared: ?*udp_share.Channel = null,
};
pub const Relay = udp_relay.Relay;
pub const RelayRoute = udp_relay.Route;
pub const relay_keepalive_port: u16 = 9;
pub const SharedChannel = udp_share.Channel;
const Received = struct { source: Io.net.IpAddress, bytes: []const u8, trunc: bool };
pub const Snapshot = shared_state.Snapshot;
pub const Workspace = struct {
    state: protocol.Server,
    parser: protocol.Workspace,
    quota: quota.Quota,
    incoming: [protocol.packet_bytes_max + 1]u8,
    outgoing: [protocol.output_bytes_max]u8,
    relay_incoming: [protocol.packet_bytes_max + 1 + udp_relay.header_ip_bytes_max]u8,
    relay_outgoing: [protocol.output_bytes_max + udp_relay.header_ip_bytes_max]u8,
    items: item_store.Store,
    table: routing.Table,
    routes: routing_session.Session,
    route_parser: routing_session.Workspace,
    searches: torrent_search.Searches,
};
const RouteInit = struct {
    node_id: [20]u8,
    ipv6: bool,
    now_ms: u64,
    secret: [32]u8,
    policy: routing.Policy = .{},
};

fn initialize_routes(workspace: *Workspace, options: RouteInit) void {
    workspace.table.init(.{
        .node_id = options.node_id,
        .ipv6 = options.ipv6,
        .now_ms = options.now_ms,
        .policy = options.policy,
    });
    workspace.routes = .init(.{
        .node_id = options.node_id,
        .ipv6 = options.ipv6,
        .secret = options.secret,
    });
}

pub fn serve(io: Io, options: Options, workspace: *Workspace) !Snapshot {
    try validate_options(options, workspace);
    var secret: [32]u8 = undefined;
    defer @memset(&secret, 0);
    var random: [20]u8 = undefined;
    io.random(&secret);
    io.random(&random);
    const cached = options.saved orelse if (options.cache) |cache| try cache.loaded() else null;
    try cached_identity(cached, options.address == .ip6, &random);
    const initial_ms = try now_ms(io);
    workspace.quota = .init_limited(initial_ms, options.settings.limits());
    const finish_ms = if (options.timeout_ms) |timeout_ms|
        std.math.add(u64, initial_ms, timeout_ms) catch return error.DhtTimerOverflow
    else
        std.math.maxInt(u64);
    const socket = try open_socket(io, options);
    defer close_socket(io, options, socket);
    workspace.state = .init(.{
        .node_id = identity.create(.{
            .address = options.public_address orelse socket.address,
            .random = random,
        }),
        .secret = secret,
    });
    defer @memset(&workspace.state.peers.secret, 0);
    apply_settings(workspace, options.settings);
    workspace.items.reset();
    initialize_lookups(workspace, options, initial_ms, &secret);
    defer @memset(&workspace.routes.secret, 0);
    if (options.bootstrap) |bootstrap| try workspace.routes.add(.{ .address = bootstrap });
    if (options.control) |control|
        control.started(io, socket.address, workspace.state.node_id);
    if (options.status) |writer| {
        try writer.print("listening: {f}\n", .{socket.address});
        try writer.flush();
    }
    var service: Service = .{
        .io = io,
        .socket = socket,
        .workspace = workspace,
        .finish_ms = finish_ms,
        .last_maintenance_ms = initial_ms,
        .last_checkpoint_ms = initial_ms,
        .cache = options.cache,
        .cached = cached,
        .public_bootstrap = options.public_bootstrap,
        .public_address = options.public_address,
        .control = options.control,
        .torrents = options.torrents,
        .routers = options.routers,
        .upload = .init(options.settings.upload_rate_limit, initial_ms),
        .announce_interval_ms = options.settings.announce_interval_ms,
        .address_filter = options.address_filter,
        .ignore_dark_internet = options.settings.ignore_dark_internet,
        .relay = options.relay,
        .relay_route = options.relay_route,
        .shared = options.shared,
    };
    defer if (service.torrents) |registry|
        workspace.searches.abandon(io, registry, now_ms(io) catch initial_ms);
    return service.run();
}

fn open_socket(io: Io, options: Options) !Io.net.Socket {
    const channel = options.shared orelse
        return options.address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    const socket = try channel.begin_consuming(io);
    if (std.meta.activeTag(socket.address) != std.meta.activeTag(options.address)) {
        channel.end_consuming(io);
        return error.AddressFamilyUnsupported;
    }
    return socket;
}

fn close_socket(io: Io, options: Options, socket: Io.net.Socket) void {
    if (options.shared) |channel| return channel.end_consuming(io);
    socket.close(io);
}

fn apply_settings(workspace: *Workspace, settings: settings_module.Settings) void {
    workspace.state.peers_reply_max = settings.max_peers_reply;
    workspace.state.peers.torrents_limit = settings.max_torrents;
    workspace.items.items_limit = settings.max_dht_items;
    workspace.items.lifetime_ms = settings.item_lifetime_ms();
    workspace.state.peers.peers_per_hash_limit = settings.peers_per_hash_limit();
    workspace.state.sample_interval_s = settings.sample_interval_s;
    workspace.state.samples_limit = settings.samples_limit();
}

fn initialize_lookups(
    workspace: *Workspace,
    options: Options,
    now: u64,
    secret: *const [32]u8,
) void {
    initialize_routes(workspace, .{
        .node_id = workspace.state.node_id,
        .ipv6 = options.address == .ip6,
        .now_ms = now,
        .secret = secret.*,
        .policy = options.settings.routing_policy(),
    });
    workspace.routes.read_only = options.read_only;
    workspace.searches.init(.{
        .node_id = workspace.state.node_id,
        .ipv6 = options.address == .ip6,
        .read_only = options.read_only,
        .branching = options.settings.search_branching,
    });
    workspace.searches.counters = .{};
}

fn cached_identity(cached: ?cache_codec.Decoded, ipv6: bool, random: *[20]u8) !void {
    const saved = cached orelse return;
    if (saved.ipv6 != ipv6) return error.DhtWrongAddressFamily;
    random.* = saved.node_id;
}

fn validate_options(options: Options, workspace: *Workspace) !void {
    if (options.cache) |cache| {
        if (overlap(std.mem.asBytes(cache), std.mem.asBytes(workspace)))
            return error.BufferOverlap;
    }
    if (options.timeout_ms) |timeout_ms| {
        if (timeout_ms == 0) return error.InvalidTimeout;
    }
    if (options.shared != null and options.relay != null) return error.SharedSocketRelayed;
    if (options.public_address) |address| {
        try bootstrap_module.validate_public(address);
        if ((address == .ip6) != (options.address == .ip6))
            return error.AddressFamilyUnsupported;
    }
    if (options.public_bootstrap) |config| {
        try message.validate_address(config.resolver);
        if (config.timeout_ms == 0 or config.timeout_ms > 1000) return error.InvalidTimeout;
    }
    try validate_bind(options.address);
    if (options.bootstrap) |bootstrap| {
        try message.validate_address(bootstrap);
        if ((bootstrap == .ip6) != (options.address == .ip6))
            return error.AddressFamilyUnsupported;
    }
    try options.settings.validate();
    if (options.control) |control| {
        if (overlap(std.mem.asBytes(control), std.mem.asBytes(workspace)))
            return error.BufferOverlap;
        if (options.cache) |cache| {
            if (overlap(std.mem.asBytes(control), std.mem.asBytes(cache)))
                return error.BufferOverlap;
        }
    }
}

fn validate_bind(address: Io.net.IpAddress) !void {
    const wildcard = switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0) and value.interface.index == 0,
    };
    if (wildcard) return;
    var checked = address;
    checked.setPort(1);
    try message.validate_address(checked);
}

pub fn dark_internet(address: Io.net.IpAddress) bool {
    const ip4 = switch (address) {
        .ip4 => |value| value,
        .ip6 => return false,
    };
    const unrouted = [_]u8{ 3, 6, 7, 9, 11, 19, 21, 22, 25, 26, 28, 29, 30, 33, 34, 48, 51, 56 };
    return std.mem.indexOfScalar(u8, &unrouted, ip4.bytes[0]) != null;
}

const Service = struct {
    io: Io,
    ignore_dark_internet: bool = true,
    socket: Io.net.Socket,
    workspace: *Workspace,
    finish_ms: u64,
    last_maintenance_ms: u64,
    last_checkpoint_ms: u64 = 0,
    last_publish_ms: u64 = 0,
    last_table_ms: u64 = 0,
    last_table_nodes: u16 = 0,
    cache: ?*cache_store.Store = null,
    cached: ?cache_codec.Decoded = null,
    control: ?*shared_state.Control = null,
    public_bootstrap: ?bootstrap_module.Config = null,
    bootstrap_state: bootstrap_module.State = .{},
    public_address: ?Io.net.IpAddress = null,
    cached_cursor: u16 = 0,
    cache_replay_complete: bool = false,
    snapshot: Snapshot = .{},
    torrents: ?*torrents.Registry = null,
    routers: ?*const bootstrap_module.Routers = null,
    router_state: bootstrap_module.RouterState = .{},
    upload: settings_module.Upload = .init(0, 0),
    announce_interval_ms: u32 = torrents.announce_interval_ms_default,
    external_revision: u64 = 0,
    address_filter: ?AddressFilter = null,
    relay: ?udp_relay.Relay = null,
    relay_route: ?*udp_relay.Route = null,
    relay_revision: u64 = 0,
    shared: ?*udp_share.Channel = null,
    last_identity_change_ms: ?u64 = null,

    fn rebootstrap_on_reopen(self: *Service) void {
        const route = self.relay_route orelse return;
        if (!route.reopened_since(self.io, &self.relay_revision)) return;
        self.bootstrap_state.restart(self.io);
        self.router_state.restart(self.io);
        self.last_maintenance_ms = 0;
        const relay = route.load(self.io) orelse return;
        const sink: Io.net.IpAddress = switch (relay.address) {
            .ip4 => .{ .ip4 = .loopback(relay_keepalive_port) },
            .ip6 => .{ .ip6 = .loopback(relay_keepalive_port) },
        };
        const current_ms = now_ms(self.io) catch return;
        self.send_to(sink, &.{}, deadline(current_ms + send_timeout_ms_max)) catch {
            self.snapshot.network_errors +|= 1;
        };
    }

    fn routed_relay(self: *Service, configured: udp_relay.Relay) ?udp_relay.Relay {
        const route = self.relay_route orelse return configured;
        return route.load(self.io);
    }

    fn send_to(
        self: *Service,
        destination: Io.net.IpAddress,
        bytes: []const u8,
        timeout: Io.Timeout,
    ) !void {
        const configured = self.relay orelse {
            if (!reachable(self.socket.address, destination)) return error.NetworkUnreachable;
            return self.transmit(&destination, bytes, timeout);
        };
        const relay = self.routed_relay(configured) orelse return error.RelayUnavailable;
        const wrapped = relay.wrap_address(&self.workspace.relay_outgoing, destination, bytes) catch
            return error.RelayEncodingFailed;
        return self.transmit(&relay.address, wrapped, timeout);
    }

    fn transmit(
        self: *Service,
        destination: *const Io.net.IpAddress,
        bytes: []const u8,
        timeout: Io.Timeout,
    ) !void {
        self.socket.sendTimeout(self.io, destination, bytes, timeout) catch |err| {
            if (!udp_send.refused(err)) return err;
            self.snapshot.network_errors +|= 1;
        };
    }

    fn receive_datagram(self: *Service, receive_ms: u64) !?Received {
        if (self.shared) |channel| {
            const datagram = try channel.receive(
                self.io,
                &self.workspace.incoming,
                deadline(receive_ms),
            );
            return .{ .source = datagram.source, .bytes = datagram.bytes, .trunc = datagram.trunc };
        }
        const relay = self.relay orelse {
            const packet = try self.socket.receiveTimeout(
                self.io,
                &self.workspace.incoming,
                deadline(receive_ms),
            );
            return .{ .source = packet.from, .bytes = packet.data, .trunc = packet.flags.trunc };
        };
        const packet = try self.socket.receiveTimeout(
            self.io,
            &self.workspace.relay_incoming,
            deadline(receive_ms),
        );
        const current = self.routed_relay(relay) orelse {
            self.snapshot.relay_rejected +|= 1;
            return null;
        };
        const datagram = current.unwrap(packet.from, packet.data) catch {
            self.snapshot.relay_rejected +|= 1;
            return null;
        };
        return .{
            .source = datagram.source,
            .bytes = datagram.payload,
            .trunc = packet.flags.trunc,
        };
    }

    fn run(self: *Service) !Snapshot {
        defer if (self.cache) |cache| cache.finish(self.io) catch {};
        defer self.bootstrap_state.cancel(self.io);
        defer self.router_state.cancel(self.io);
        defer self.publish(true) catch {};
        var turn_count: u8 = 0;
        while (try now_ms(self.io) < self.finish_ms and !self.stopping()) {
            try self.io.checkCancel();
            if (turn_count == packets_per_turn_max) {
                try self.io.sleep(.fromMilliseconds(turn_pause_ms), .awake);
                turn_count = 0;
                continue;
            }
            turn_count += 1;
            const current_ms = try now_ms(self.io);
            try self.drive_cache(current_ms);
            try self.drive_routes(current_ms);
            try self.publish(false);
            if (self.stopping()) break;
            const receive_ms = self.next_receive_ms(current_ms);
            const received = self.receive_datagram(receive_ms) catch |err| {
                if (err == error.Timeout) continue;
                if (!peer_failure(err)) return err;
                self.snapshot.network_errors +|= 1;
                try self.io.sleep(.fromMilliseconds(network_error_pause_ms), .awake);
                continue;
            };
            if (self.stopping()) break;
            const packet = received orelse continue;
            self.snapshot.received +|= 1;
            self.snapshot.received_bytes +|= packet.bytes.len;
            if (packet.trunc or packet.bytes.len > protocol.packet_bytes_max) {
                self.snapshot.truncated +|= 1;
                continue;
            }
            try self.process(packet.source, packet.bytes);
        }
        if (self.cache) |cache| {
            try cache.finish(self.io);
            self.snapshot.cache_replay_pending = !self.finish_cache_replay();
            if (!self.snapshot.cache_replay_pending) {
                try cache.begin_checkpoint(self.io, &self.workspace.table, try now_ms(self.io));
                try cache.finish(self.io);
            }
        }
        try self.refresh_snapshot();
        return self.snapshot;
    }

    fn next_receive_ms(self: *const Service, current_ms: u64) u64 {
        const routes_ms = self.workspace.routes.next_deadline(@min(
            self.finish_ms,
            current_ms + self.wake_interval_ms(),
        ));
        if (self.torrents == null) return routes_ms;
        return self.workspace.searches.next_deadline(routes_ms);
    }

    fn wake_interval_ms(self: *const Service) u64 {
        const pending = self.bootstrap_state.pending() or self.router_state.pending();
        return if (pending) resolve_poll_ms else maintenance_interval_ms;
    }

    fn stopping(self: *const Service) bool {
        return if (self.control) |control| control.stop_requested.load(.acquire) else false;
    }

    fn refresh_snapshot(self: *Service) !void {
        self.snapshot.quota = self.workspace.quota.snapshot;
        self.snapshot.routing = self.workspace.routes.snapshot();
        self.snapshot.routing_nodes = try self.workspace.table.good_count(try now_ms(self.io));
        if (self.torrents != null) {
            self.snapshot.searches = self.workspace.searches.counters;
            self.snapshot.searches_active = self.workspace.searches.active_count();
        }
        if (self.cache != null)
            self.snapshot.cache_replay_pending = !self.finish_cache_replay();
    }

    fn publish(self: *Service, force: bool) !void {
        const control = self.control orelse return;
        const current_ms = try now_ms(self.io);
        if (current_ms < self.last_publish_ms) return error.DhtClockBackwards;
        if (!force and current_ms - self.last_publish_ms < maintenance_interval_ms) return;
        try self.refresh_snapshot();
        control.publish(self.io, self.snapshot);
        var nearest: [shared_state.contacts_max]message.Contact = undefined;
        const contacts = try self.workspace.table.nearest(.{
            .target = self.workspace.state.node_id,
            .now_ms = current_ms,
            .output = &nearest,
        });
        control.publish_contacts(self.io, contacts);
        const first_nodes = self.last_table_nodes == 0 and self.snapshot.routing_nodes != 0;
        if (force or first_nodes or current_ms - self.last_table_ms >= checkpoint_interval_ms) {
            try control.publish_table(self.io, &self.workspace.table, current_ms);
            self.last_table_ms = current_ms;
            self.last_table_nodes = self.snapshot.routing_nodes;
        }
        self.last_publish_ms = current_ms;
    }

    fn drive_cache(self: *Service, current_ms: u64) !void {
        if (self.cache) |cache| try cache.poll(self.io);
        if (self.cached) |saved| {
            while (self.cached_cursor < saved.count) {
                const counts = self.workspace.routes.snapshot();
                if (@as(u16, counts.queued) + counts.active >= routing_session.candidates_max)
                    break;
                const contact = try saved.contact_at(self.cached_cursor);
                self.workspace.routes.add(.{ .address = contact.address }) catch |err| {
                    if (err == error.TooManyDhtNodes) break;
                    return err;
                };
                self.cached_cursor += 1;
            }
        }
        if (!self.finish_cache_replay()) return;
        const cache = self.cache orelse return;
        if (current_ms < self.last_checkpoint_ms) return error.DhtClockBackwards;
        if (current_ms - self.last_checkpoint_ms < checkpoint_interval_ms or cache.busy())
            return;
        try cache.begin_checkpoint(self.io, &self.workspace.table, current_ms);
        self.last_checkpoint_ms = current_ms;
    }

    fn finish_cache_replay(self: *Service) bool {
        if (self.cache_replay_complete) return true;
        if (self.cached) |saved| {
            if (self.cached_cursor < saved.count) return false;
            const counts = self.workspace.routes.snapshot();
            if (counts.queued != 0 or counts.active != 0) return false;
        }
        self.cache_replay_complete = true;
        return true;
    }

    fn process(self: *Service, source: Io.net.IpAddress, bytes: []const u8) !void {
        message.validate_address(source) catch {
            self.snapshot.protocol_dropped +|= 1;
            return;
        };
        if (self.address_filter) |filter| if (filter.blocks(self.io, source)) {
            self.snapshot.filtered +|= 1;
            return;
        };
        if (self.ignore_dark_internet and dark_internet(source)) {
            self.snapshot.filtered +|= 1;
            return;
        }
        const received_ms = try now_ms(self.io);
        if (try self.receive_search(source, bytes, received_ms)) return;
        if (try self.workspace.routes.receive(.{
            .source = source,
            .packet = bytes,
            .now_ms = received_ms,
            .table = &self.workspace.table,
        }, &self.workspace.route_parser)) {
            try self.update_identity(received_ms);
            self.snapshot.routing_responses +|= 1;
            return;
        }
        if (!try self.workspace.quota.admit(source, received_ms)) return;
        if (self.workspace.routes.read_only) return;
        const response = try self.workspace.state.handle(.{
            .source = source,
            .packet = bytes,
            .now_ms = received_ms,
            .output = &self.workspace.outgoing,
            .routing = &self.workspace.table,
            .items = &self.workspace.items,
        }, &self.workspace.parser) orelse {
            self.snapshot.protocol_dropped +|= 1;
            return;
        };
        const extended = self.workspace.parser.extended;
        if (!extended and response.len > bytes.len * amplification_factor_max) {
            self.snapshot.amplification_dropped +|= 1;
            return;
        }
        if (self.workspace.parser.withheld) self.snapshot.amplification_withheld +|= 1;
        try self.observe_route(received_ms);
        const sent_ms = try now_ms(self.io);
        if (sent_ms >= self.finish_ms) return;
        if (!self.upload.admit(response.len, sent_ms)) {
            self.snapshot.upload_limited +|= 1;
            self.snapshot.upload_limited_bytes +|= response.len;
            return;
        }
        const send_finish_ms = @min(self.finish_ms, sent_ms + send_timeout_ms_max);
        self.send_to(source, response, deadline(send_finish_ms)) catch |err| {
            if (!peer_failure(err)) return err;
            self.snapshot.network_errors +|= 1;
            return;
        };
        self.snapshot.sent +|= 1;
        self.snapshot.sent_bytes +|= response.len;
    }

    fn receive_search(
        self: *Service,
        source: Io.net.IpAddress,
        bytes: []const u8,
        received_ms: u64,
    ) !bool {
        const registry = self.torrents orelse return false;
        const consumed = try self.workspace.searches.receive(self.io, .{
            .registry = registry,
            .source = source,
            .packet = bytes,
            .now_ms = received_ms,
        }) orelse return false;
        self.snapshot.routing_responses +|= 1;
        const responder = consumed.responder orelse return true;
        if (try self.workspace.table.find(responder.address) != null) return true;
        self.workspace.routes.add(.{ .address = responder.address, .id = responder.id }) catch |err|
            {
                if (!route_refusal(err)) return err;
                self.snapshot.routing_ignored +|= 1;
            };
        return true;
    }

    fn drive_searches(self: *Service, current_ms: u64) !void {
        const registry = self.torrents orelse return;
        const searches = &self.workspace.searches;
        try searches.advance(self.io, .{
            .registry = registry,
            .now_ms = current_ms,
            .interval_ms = self.announce_interval_ms,
        });
        try self.start_searches(registry, current_ms);
        for (0..torrent_search.searches_max * 3) |_| {
            const request = try searches.take(current_ms, &self.workspace.outgoing) orelse break;
            const send_ms = @min(self.finish_ms, current_ms + send_timeout_ms_max);
            const timeout = deadline(send_ms);
            self.send_to(request.address, request.data, timeout) catch |err|
                {
                    if (!peer_failure(err)) return err;
                    self.snapshot.network_errors +|= 1;
                    searches.send_failed(request.address);
                    continue;
                };
            self.snapshot.routing_sent +|= 1;
            self.snapshot.routing_sent_bytes +|= request.data.len;
        }
    }

    fn start_searches(self: *Service, registry: *torrents.Registry, current_ms: u64) !void {
        const searches = &self.workspace.searches;
        const family: torrents.Family = if (searches.ipv6) .ip6 else .ip4;
        while (searches.has_free_slot()) {
            if (try self.workspace.table.good_count(current_ms) == 0) return;
            const claim = registry.claim_due(self.io, .{
                .family = family,
                .now_ms = current_ms,
            }) orelse return;
            var nearest: [routing.bucket_nodes_max]message.Contact = undefined;
            const seeds = try self.workspace.table.nearest(.{
                .target = claim.info_hash,
                .now_ms = current_ms,
                .output = &nearest,
            });
            var entropy: [4]u8 = undefined;
            self.io.random(&entropy);
            try searches.start(.{
                .claim = claim,
                .seeds = seeds,
                .now_ms = current_ms,
                .transaction_seed = std.mem.readInt(u32, &entropy, .big),
            });
        }
    }

    fn update_identity(self: *Service, current_ms: u64) !void {
        if (self.public_address != null) return;
        const address = self.workspace.routes.public_address orelse return;
        if (self.last_identity_change_ms) |changed_ms| {
            if (current_ms -| changed_ms < identity_change_interval_ms_min) return;
        }
        try self.apply_identity(address, current_ms);
    }

    fn take_external(self: *Service, current_ms: u64) !void {
        const control = self.control orelse return;
        const address = control.take_external(self.io, &self.external_revision) orelse return;
        if (self.public_address != null) return;
        if ((address == .ip6) != self.workspace.routes.ipv6) return;
        bootstrap_module.validate_public(address) catch return;
        try self.apply_identity(address, current_ms);
    }

    fn apply_identity(self: *Service, address: Io.net.IpAddress, current_ms: u64) !void {
        const previous = self.workspace.state.node_id;
        const next = identity.create(.{ .address = address, .random = previous });
        if (std.mem.eql(u8, &previous, &next)) return;
        const routes = &self.workspace.routes;
        const evidence = routes.evidence;
        const read_only = routes.read_only;
        const secret = routes.secret;
        self.workspace.state.node_id = next;
        _ = try self.workspace.table.rebase(next, current_ms);
        routes.* = .init(.{ .node_id = next, .ipv6 = address == .ip6, .secret = secret });
        routes.read_only = read_only;
        routes.evidence = evidence;
        self.last_identity_change_ms = current_ms;
        if (self.torrents != null) try self.reset_searches(next, current_ms);
        for (evidence.votes[0..evidence.count]) |vote| {
            routes.add(.{ .address = vote.observer }) catch |err| {
                if (!route_refusal(err)) return err;
            };
        }
        self.bootstrap_state.restart(self.io);
        self.router_state.restart(self.io);
        self.snapshot.identity_changes +|= 1;
        if (self.control) |control| {
            control.mutex.lockUncancelable(self.io);
            control.status.node_id = next;
            control.mutex.unlock(self.io);
        }
    }

    fn reset_searches(self: *Service, node_id: [20]u8, current_ms: u64) !void {
        const searches = &self.workspace.searches;
        if (self.torrents) |registry| searches.abandon(self.io, registry, current_ms);
        searches.init(.{
            .node_id = node_id,
            .ipv6 = searches.ipv6,
            .read_only = searches.read_only,
            .branching = searches.branching,
        });
    }

    fn refresh_routers(self: *Service, current_ms: u64) !void {
        const workspace = self.workspace;
        if (!bootstrap_module.wanted(try workspace.table.good_count(current_ms))) {
            self.bootstrap_state.cancel(self.io);
            self.router_state.cancel(self.io);
            return;
        }
        if (self.public_bootstrap) |config| {
            if (!self.router_state.pending())
                try self.bootstrap_state.refresh(self.io, config, &workspace.routes, current_ms);
        }
        const routers = self.routers orelse return;
        if (self.bootstrap_state.pending()) return;
        try self.router_state.refresh(self.io, .{
            .routers = routers,
            .session = &workspace.routes,
            .now_ms = current_ms,
        });
    }

    fn drive_routes(self: *Service, current_ms: u64) !void {
        const workspace = self.workspace;
        try self.take_external(current_ms);
        self.rebootstrap_on_reopen();
        try self.refresh_routers(current_ms);
        try workspace.routes.expire(current_ms, &workspace.table);
        if (current_ms < self.last_maintenance_ms) return error.DhtClockBackwards;
        if (current_ms - self.last_maintenance_ms >= maintenance_interval_ms) {
            self.last_maintenance_ms = current_ms;
            var random: [20]u8 = undefined;
            self.io.random(&random);
            _ = try workspace.routes.maintain(.{
                .now_ms = current_ms,
                .table = &workspace.table,
                .random = random,
            });
        }
        for (0..routing_session.active_max) |_| {
            if (self.stopping()) return;
            const request_ms = try now_ms(self.io);
            if (request_ms >= self.finish_ms) return;
            const request = try workspace.routes.take(.{
                .now_ms = request_ms,
                .table = &workspace.table,
                .output = &workspace.outgoing,
            }) orelse break;
            const sent_ms = try now_ms(self.io);
            if (sent_ms >= self.finish_ms) return;
            const send_ms = @min(self.finish_ms, sent_ms + send_timeout_ms_max);
            self.send_to(request.address, request.data, deadline(send_ms)) catch |err| {
                if (!peer_failure(err)) return err;
                self.snapshot.network_errors +|= 1;
                try workspace.routes.send_failed(
                    request.address,
                    try now_ms(self.io),
                    &workspace.table,
                );
                continue;
            };
            self.snapshot.routing_sent +|= 1;
            self.snapshot.routing_sent_bytes +|= request.data.len;
        }
        try self.drive_searches(try now_ms(self.io));
    }

    fn observe_route(self: *Service, current_ms: u64) !void {
        const observation = self.workspace.parser.observation orelse return;
        if (observation.read_only) {
            self.workspace.routes.forget(observation.contact.address);
            return;
        }
        self.workspace.table.observe_query(.{
            .contact = observation.contact,
            .now_ms = current_ms,
        }) catch |err| {
            const conflict = err == error.DhtAddressConflict or err == error.DhtIdentityConflict;
            const retry_bad = conflict and bad_conflict(
                &self.workspace.table,
                observation.contact,
                current_ms,
            );
            if (err != error.DhtNodeNotFound and !retry_bad) {
                if (!route_refusal(err)) return err;
                self.snapshot.routing_ignored +|= 1;
                return;
            }
            self.workspace.routes.add(.{
                .address = observation.contact.address,
                .id = observation.contact.id,
            }) catch |failure| {
                if (!route_refusal(failure)) return failure;
                self.snapshot.routing_ignored +|= 1;
            };
        };
    }
};

fn bad_conflict(table: *const routing.Table, contact: message.Contact, current_ms: u64) bool {
    var found = false;
    for (&table.entries) |*entry| {
        if (!entry.active) continue;
        const same_id = std.mem.eql(u8, &entry.contact.id, &contact.id);
        if (!same_id and !entry.contact.address.eql(&contact.address)) continue;
        if (entry.health(current_ms) != .bad) return false;
        found = true;
    }
    return found;
}

fn route_refusal(failure: anyerror) bool {
    return switch (failure) {
        error.InvalidDhtAddress,
        error.InvalidDhtNodeId,
        error.InvalidPort,
        error.DhtWrongAddressFamily,
        error.OwnDhtNode,
        error.DhtIdentityConflict,
        error.DhtAddressConflict,
        error.TooManyDhtNodes,
        error.DhtRoutingCapacity,
        => true,
        else => false,
    };
}

fn now_ms(io: Io) !u64 {
    return std.math.cast(u64, Io.Clock.awake.now(io).toMilliseconds()) orelse
        error.DhtClockBackwards;
}

fn deadline(finish_ms: u64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
}

fn reachable(bound: Io.net.IpAddress, destination: Io.net.IpAddress) bool {
    return !loopback(bound) or loopback(destination);
}

fn loopback(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| value.bytes[0] == 127,
        .ip6 => |value| std.mem.eql(u8, &value.bytes, &Io.net.Ip6Address.loopback(0).bytes),
    };
}

test "DHT server: a loopback listener treats non-loopback destinations as unreachable" {
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    const public = try Io.net.IpAddress.parseLiteral("67.215.246.10:6881");
    const local6: Io.net.IpAddress = .{ .ip6 = .loopback(6881) };
    const public6 = try Io.net.IpAddress.parseLiteral("[2001:db8::1]:6881");
    const wildcard: Io.net.IpAddress = .{ .ip4 = .unspecified(6881) };
    try std.testing.expect(!reachable(local, public));
    try std.testing.expect(!reachable(local6, public6));
    try std.testing.expect(reachable(local, .{ .ip4 = .loopback(7000) }));
    try std.testing.expect(reachable(local6, .{ .ip6 = .loopback(7000) }));
    try std.testing.expect(reachable(wildcard, public));
    try std.testing.expect(peer_failure(error.NetworkUnreachable));
}

fn peer_failure(failure: anyerror) bool {
    return switch (failure) {
        error.Timeout,
        error.ConnectionRefused,
        error.PortUnreachable,
        error.HostUnreachable,
        error.NetworkUnreachable,
        error.NetworkDown,
        error.MessageOversize,
        error.RelayEncodingFailed,
        error.RelayUnavailable,
        => true,
        else => false,
    };
}

test "DHT server: a Windows ICMP port-unreachable receive is a peer failure" {
    try std.testing.expect(peer_failure(error.PortUnreachable));
    try std.testing.expect(peer_failure(error.ConnectionRefused));
    try std.testing.expect(!peer_failure(error.Canceled));
}

test "DHT server I/O: UDP response deadline and quiescence use only the warmed task pool" {
    const Runtime = @import("../io/runtime.zig").Runtime;
    const runtime = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(runtime);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const remote = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer remote.close(io);
    const client = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer client.close(io);
    const initial_ms = try now_ms(io);
    workspace.state = .init(.{ .node_id = @splat(3), .secret = @splat(4) });
    workspace.quota = .init(initial_ms);
    initialize_routes(workspace, .{
        .node_id = workspace.state.node_id,
        .ipv6 = false,
        .now_ms = initial_ms,
        .secret = @splat(5),
    });
    var service: Service = .{
        .io = io,
        .socket = remote,
        .workspace = workspace,
        .finish_ms = initial_ms + 1000,
        .last_maintenance_ms = initial_ms,
    };
    const before = runtime.pool.snapshot();
    var running = try io.concurrent(Service.run, .{&service});
    defer _ = running.cancel(io) catch {};
    const packet = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping2:roi1e1:t2:p01:y1:qe";
    try client.sendTimeout(io, &remote.address, packet, deadline(initial_ms + 1000));
    var output: [protocol.response_bytes_max]u8 = undefined;
    const response = try client.receiveTimeout(io, &output, deadline(initial_ms + 1000));
    try std.testing.expect(response.from.eql(&remote.address));
    try std.testing.expect(std.mem.indexOf(u8, response.data, "1:t2:p0") != null);
    const snapshot = try running.await(io);
    try std.testing.expectEqual(@as(u64, 1), snapshot.received);
    try std.testing.expectEqual(@as(u64, 1), snapshot.sent);
    try runtime.quiesce();
    const after = runtime.pool.snapshot();
    try std.testing.expectEqual(@as(u32, 0), after.used);
    try std.testing.expectEqual(@as(usize, 0), after.denied);
    try std.testing.expect(after.calls > before.calls);
    try std.testing.expectEqual(after.calls - before.calls, after.releases - before.releases);
}

test "DHT server I/O: a reply refused for lack of system buffers does not stop the service" {
    const testing = @import("../io/testing.zig");
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(testing_io, .{ .period = 2 });
    defer refusal.uninstall();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const remote = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer remote.close(io);
    const client = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer client.close(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const initial_ms = try now_ms(io);
    workspace.state = .init(.{ .node_id = @splat(3), .secret = @splat(4) });
    workspace.quota = .init(initial_ms);
    initialize_routes(workspace, .{
        .node_id = workspace.state.node_id,
        .ipv6 = false,
        .now_ms = initial_ms,
        .secret = @splat(5),
    });
    var service: Service = .{
        .io = io,
        .socket = remote,
        .workspace = workspace,
        .finish_ms = initial_ms + 1500,
        .last_maintenance_ms = initial_ms,
    };
    var running = try io.concurrent(Service.run, .{&service});
    defer _ = running.cancel(io) catch {};
    const packet = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping2:roi1e1:t2:p01:y1:qe";
    for (0..2) |_|
        try client.sendTimeout(testing_io, &remote.address, packet, deadline(initial_ms + 1500));
    var output: [protocol.response_bytes_max]u8 = undefined;
    const response = try client.receiveTimeout(testing_io, &output, deadline(initial_ms + 1500));
    try std.testing.expect(std.mem.indexOf(u8, response.data, "1:t2:p0") != null);
    const snapshot = try running.await(io);
    try std.testing.expectEqual(@as(u64, 2), snapshot.received);
    try std.testing.expectEqual(@as(u32, 1), refusal.refused_count());
}

test "DHT server routing: query identity or readonly flags cannot evict a live contact" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.state = .init(.{ .node_id = @splat(1), .secret = @splat(4) });
    initialize_routes(workspace, .{
        .node_id = workspace.state.node_id,
        .ipv6 = false,
        .now_ms = 0,
        .secret = @splat(5),
    });
    const peer: message.Contact = .{
        .id = @splat(2),
        .address = .{ .ip4 = .loopback(2000) },
    };
    const admitted = try workspace.table.admit(.{ .contact = peer, .now_ms = 0 });
    if (admitted != .added) return error.UnexpectedAdmission;
    var changed = peer;
    changed.id = @splat(3);
    workspace.parser.observation = .{ .contact = changed, .read_only = false };
    var service: Service = .{
        .io = testing_io,
        .socket = undefined,
        .workspace = workspace,
        .finish_ms = 1000,
        .last_maintenance_ms = 0,
    };
    try service.observe_route(0);
    try std.testing.expectEqual(@as(u8, 0), workspace.routes.snapshot().queued);
    try std.testing.expectEqual(@as(u16, 1), try workspace.table.good_count(0));
    workspace.parser.observation = .{ .contact = peer, .read_only = true };
    try service.observe_route(0);
    try std.testing.expectEqual(@as(u16, 1), try workspace.table.good_count(0));
    try workspace.table.note_failure(admitted.added, 0);
    try workspace.table.note_failure(admitted.added, 0);
    workspace.parser.observation = .{ .contact = changed, .read_only = false };
    try service.observe_route(0);
    try std.testing.expectEqual(@as(u8, 1), workspace.routes.snapshot().queued);
    const retained = try workspace.table.contact_at(admitted.added);
    try std.testing.expectEqualSlices(u8, &peer.id, &retained.id);
}

test "DHT server quota: replies to our routing queries bypass a saturated inbound quota" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const initial_ms = try now_ms(testing_io);
    workspace.state = .init(.{ .node_id = @splat(3), .secret = @splat(4) });
    workspace.quota = .init_limited(initial_ms, .{
        .global = .{ .packets_per_second = 1, .burst_packets = 1 },
    });
    initialize_routes(workspace, .{
        .node_id = workspace.state.node_id,
        .ipv6 = false,
        .now_ms = initial_ms,
        .secret = @splat(5),
    });
    var service: Service = .{
        .io = testing_io,
        .socket = undefined,
        .workspace = workspace,
        .finish_ms = initial_ms + 60_000,
        .last_maintenance_ms = initial_ms,
    };
    const router: Io.net.IpAddress = .{ .ip4 = .loopback(7000) };
    try workspace.routes.add(.{ .address = router });
    const outbound = (try workspace.routes.take(.{
        .now_ms = initial_ms,
        .table = &workspace.table,
        .output = &workspace.outgoing,
    })).?;
    var nodes: [64]@import("../bencode.zig").Node = undefined;
    const parsed = try message.envelope(outbound.data, &nodes);
    const responder_id: [20]u8 = @splat(9);
    var reply_bytes: [128]u8 = undefined;
    const reply = try std.fmt.bufPrint(&reply_bytes, "d1:rd2:id20:{s}e1:t8:{s}1:y1:re", .{
        &responder_id,
        parsed.transaction[0..8],
    });
    try std.testing.expect(try workspace.quota.admit(.{ .ip4 = .loopback(7001) }, initial_ms));
    try std.testing.expect(!try workspace.quota.admit(router, initial_ms));
    try service.process(router, reply);
    try std.testing.expectEqual(@as(u64, 1), service.snapshot.routing_responses);
    try std.testing.expectEqual(@as(u64, 1), workspace.routes.snapshot().verified);
}

test "DHT server identity: votes change the node ID at a bounded rate and keep contacts" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.state = .init(.{ .node_id = @splat(1), .secret = @splat(4) });
    initialize_routes(workspace, .{
        .node_id = workspace.state.node_id,
        .ipv6 = false,
        .now_ms = 0,
        .secret = @splat(5),
    });
    for (0..6) |index| {
        var id: [20]u8 = @splat(0x40);
        id[0] = @intCast(0x80 + index * 7);
        _ = try workspace.table.admit(.{
            .contact = .{ .id = id, .address = .{ .ip4 = .loopback(@intCast(3000 + index)) } },
            .now_ms = 0,
        });
    }
    const contacts_before = try workspace.table.good_count(0);
    var service: Service = .{
        .io = testing_io,
        .socket = undefined,
        .workspace = workspace,
        .finish_ms = std.math.maxInt(u64),
        .last_maintenance_ms = 0,
    };
    workspace.routes.public_address = try Io.net.IpAddress.parseLiteral("8.8.8.8:1");
    try service.update_identity(10);
    try std.testing.expectEqual(@as(u32, 1), service.snapshot.identity_changes);
    const first_id = workspace.state.node_id;
    try std.testing.expectEqualSlices(u8, &first_id, &workspace.table.node_id);
    try std.testing.expectEqual(contacts_before, try workspace.table.good_count(10));
    workspace.routes.public_address = try Io.net.IpAddress.parseLiteral("9.9.9.9:1");
    try service.update_identity(20);
    try std.testing.expectEqual(@as(u32, 1), service.snapshot.identity_changes);
    try std.testing.expectEqualSlices(u8, &first_id, &workspace.state.node_id);
    try service.update_identity(10 + identity_change_interval_ms_min);
    try std.testing.expectEqual(@as(u32, 2), service.snapshot.identity_changes);
    try std.testing.expect(!std.mem.eql(u8, &first_id, &workspace.state.node_id));
    try std.testing.expectEqual(contacts_before, workspace.table.node_count);
}

test "DHT server identity: search counters start at zero and survive a new node ID" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.state = .init(.{ .node_id = @splat(1), .secret = @splat(4) });
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    initialize_lookups(workspace, .{ .address = address }, 0, &@splat(5));
    try std.testing.expectEqual(torrent_search.Snapshot{}, workspace.searches.counters);
    var registry: torrents.Registry = .{};
    var service: Service = .{
        .io = testing_io,
        .socket = undefined,
        .workspace = workspace,
        .finish_ms = std.math.maxInt(u64),
        .last_maintenance_ms = 0,
        .torrents = &registry,
    };
    const counters: torrent_search.Snapshot = .{ .started = 2, .responses = 3 };
    workspace.searches.counters = counters;
    workspace.routes.public_address = try Io.net.IpAddress.parseLiteral("8.8.8.8:1");
    try service.update_identity(10);
    try std.testing.expectEqual(@as(u32, 1), service.snapshot.identity_changes);
    try std.testing.expectEqualSlices(u8, &workspace.state.node_id, &workspace.searches.node_id);
    try std.testing.expectEqual(counters, workspace.searches.counters);
}

test "DHT routing cache: replay cursor respects candidate saturation without trusting hints" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const store = try std.testing.allocator.create(cache_store.Store);
    defer std.testing.allocator.destroy(store);
    in_place.assign_defaults(@TypeOf(store.*), store);
    initialize_routes(workspace, .{
        .node_id = @splat(0),
        .ipv6 = false,
        .now_ms = 0,
        .secret = @splat(1),
    });
    var encoder = try cache_codec.Encoder.init(&store.input, .{
        .node_id = workspace.table.node_id,
        .ipv6 = false,
    });
    for (0..cache_codec.nodes_max) |index| {
        var id: [20]u8 = @splat(2);
        std.mem.writeInt(u16, id[18..20], @intCast(index), .big);
        try encoder.append(.{
            .id = id,
            .address = .{ .ip4 = .loopback(@intCast(index + 1)) },
        });
    }
    const saved = try cache_codec.decode(try encoder.finish());
    var service: Service = .{
        .io = testing_io,
        .socket = undefined,
        .workspace = workspace,
        .finish_ms = 1000,
        .last_maintenance_ms = 0,
        .cache = store,
        .cached = saved,
    };
    var completed: u16 = 0;
    while (completed < saved.count) {
        try service.drive_cache(0);
        const cursor = service.cached_cursor;
        try std.testing.expect(!service.finish_cache_replay());
        try std.testing.expect(cursor > completed);
        try std.testing.expect(cursor - completed <= routing_session.candidates_max);
        try service.drive_cache(0);
        try std.testing.expectEqual(cursor, service.cached_cursor);
        try std.testing.expectEqual(@as(u16, 0), try workspace.table.good_count(0));
        for (completed..cursor) |index| {
            const contact = try saved.contact_at(@intCast(index));
            workspace.routes.forget(contact.address);
        }
        completed = cursor;
    }
    try std.testing.expectEqual(@as(u16, cache_codec.nodes_max), completed);
    try std.testing.expect(service.finish_cache_replay());
}

fn overlap(first: []const u8, second: []const u8) bool {
    const first_start = @intFromPtr(first.ptr);
    const second_start = @intFromPtr(second.ptr);
    return if (first_start <= second_start)
        second_start - first_start < first.len
    else
        first_start - second_start < second.len;
}

test "DHT routing cache: overlapping service memory is rejected before state access" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const store: *cache_store.Store = @ptrCast(@alignCast(workspace));
    try std.testing.expectError(error.BufferOverlap, serve(testing_io, .{
        .address = .{ .ip4 = .loopback(0) },
        .cache = store,
    }, workspace));
}

test "DHT listener: overlapping control state is refused before uninitialized reads" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const control: *shared_state.Control = @ptrCast(@alignCast(workspace));
    try std.testing.expectError(error.BufferOverlap, serve(testing_io, .{
        .address = .{ .ip4 = .loopback(0) },
        .control = control,
        .timeout_ms = null,
    }, workspace));
}

test {
    _ = @import("public_identity.zig");
    _ = @import("bootstrap.zig");
}

test "BEP44 server I/O: only token verified sources receive item replies above three times" {
    const Runtime = @import("../io/runtime.zig").Runtime;
    const item_message = @import("item_message.zig");
    const runtime = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(runtime);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const remote = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer remote.close(io);
    const client = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer client.close(io);
    const initial_ms = try now_ms(io);
    workspace.state = .init(.{ .node_id = @splat(3), .secret = @splat(4) });
    workspace.quota = .init(initial_ms);
    workspace.items.reset();
    initialize_routes(workspace, .{
        .node_id = workspace.state.node_id,
        .ipv6 = false,
        .now_ms = initial_ms,
        .secret = @splat(5),
    });
    var value: [600]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&value, "{d}:", .{value.len - 4});
    @memset(value[prefix.len..], 'v');
    const target = try workspace.items.put_immutable(.{ .value = &value, .now_ms = initial_ms });
    var service: Service = .{
        .io = io,
        .socket = remote,
        .workspace = workspace,
        .finish_ms = initial_ms + 1000,
        .last_maintenance_ms = initial_ms,
    };
    var running = try io.concurrent(Service.run, .{&service});
    defer _ = running.cancel(io) catch {};
    var packet: [256]u8 = undefined;
    var output: [protocol.output_bytes_max]u8 = undefined;
    const token = workspace.state.peers.token(initial_ms, client.address);
    for ([_][]const u8{ "", &token }) |query_token| {
        const query = try item_message.encode_get(.{
            .id = "abcdefghijklmnopqrst".*,
            .target = target,
            .transaction = "item".*,
            .ipv6 = false,
            .token = query_token,
        }, &packet);
        try client.sendTimeout(io, &remote.address, query, deadline(initial_ms + 1000));
        const response = try client.receiveTimeout(io, &output, deadline(initial_ms + 1000));
        const verified = query_token.len != 0;
        const amplified = response.data.len > query.len * amplification_factor_max;
        try std.testing.expectEqual(verified, amplified);
        try std.testing.expectEqual(verified, std.mem.indexOf(u8, response.data, &value) != null);
    }
    const snapshot = try running.await(io);
    try std.testing.expectEqual(@as(u64, 0), snapshot.amplification_dropped);
    try std.testing.expectEqual(@as(u64, 1), snapshot.amplification_withheld);
    try runtime.quiesce();
}

test "DHT server: dht_ignore_dark_internet matches libtorrent's unrouted class A list" {
    try std.testing.expect(dark_internet(.{ .ip4 = .{ .bytes = .{ 3, 1, 2, 3 }, .port = 1 } }));
    try std.testing.expect(dark_internet(.{ .ip4 = .{ .bytes = .{ 56, 0, 0, 1 }, .port = 1 } }));
    try std.testing.expect(!dark_internet(.{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 1 } }));
    try std.testing.expect(!dark_internet(.{ .ip6 = .{ .bytes = @splat(0), .port = 1 } }));
}
