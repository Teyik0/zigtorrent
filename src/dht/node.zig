const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const listener_module = @import("listener.zig");
const bootstrap = @import("bootstrap.zig");
const cache_codec = @import("routing_cache.zig");
const message = @import("message.zig");
const torrents = @import("torrents.zig");
const settings_module = @import("settings.zig");
const persistence = @import("node_state.zig");

pub const Listener = listener_module.Listener;
pub const Settings = settings_module.Settings;
pub const Router = bootstrap.Router;
pub const default_routers = bootstrap.default_routers;
pub const routers_max = bootstrap.routers_max;
pub const router_host_bytes_max = bootstrap.host_bytes_max;
pub const Registration = torrents.Registration;
pub const Handle = torrents.Handle;
pub const Sink = torrents.Sink;
pub const TorrentStats = torrents.Stats;
pub const TorrentUpdate = torrents.Update;
pub const state_bytes_max = persistence.state_bytes_max;
pub const Family = torrents.Family;

pub const Config = struct {
    address_ip4: ?Io.net.IpAddress = null,
    address_ip6: ?Io.net.IpAddress = null,
    public_address_ip4: ?Io.net.IpAddress = null,
    public_address_ip6: ?Io.net.IpAddress = null,
    routers: []const Router = &default_routers,
    resolver: ?Io.net.IpAddress = null,
    router_timeout_ms: u32 = 1000,
    read_only: bool = false,
    settings: Settings = .{},
    state: []const u8 = "",
    address_filter: ?listener_module.AddressFilter = null,
    relay: ?listener_module.Relay = null,
    relay_route: ?*listener_module.RelayRoute = null,
    shared_ip4: ?*listener_module.SharedChannel = null,
    shared_ip6: ?*listener_module.SharedChannel = null,
};
pub const SharedChannel = listener_module.SharedChannel;
pub const Status = struct {
    ip4: listener_module.Status = .{},
    ip6: listener_module.Status = .{},
    ip4_enabled: bool = false,
    ip6_enabled: bool = false,
    torrents: u16 = 0,

    pub fn listening(self: *const Status) bool {
        return (self.ip4_enabled and self.ip4.phase == .listening) or
            (self.ip6_enabled and self.ip6.phase == .listening);
    }

    pub fn routing_nodes(self: *const Status) u32 {
        return @as(u32, self.ip4.traffic.routing_nodes) + self.ip6.traffic.routing_nodes;
    }
};

pub const Node = struct {
    ip4: Listener = .{},
    ip6: Listener = .{},
    registry: torrents.Registry = .{},
    ip4_enabled: bool = false,
    ip6_enabled: bool = false,
    scratch: [cache_codec.bytes_max]u8 = undefined,

    pub fn attach_torrents(self: *Node, storage: []torrents.Slot) void {
        std.debug.assert(!self.ip4_enabled and !self.ip6_enabled);
        self.registry.attach(storage);
    }

    pub fn start(self: *Node, io: Io, config: Config) !Status {
        try validate(config);
        if (self.ip4_enabled or self.ip6_enabled) return error.DhtListenerAlreadyRunning;
        const restored = try persistence.decode(config.state);
        errdefer self.close(io);
        if (config.address_ip4) |address| {
            const saved = try restored.table(.ip4, &self.scratch);
            _ = try self.ip4.start(io, listener_config(self, config, address, saved));
            self.ip4_enabled = true;
        }
        if (config.address_ip6) |address| {
            const saved = try restored.table(.ip6, &self.scratch);
            _ = try self.ip6.start(io, listener_config(self, config, address, saved));
            self.ip6_enabled = true;
        }
        return self.snapshot(io);
    }

    fn listener_config(
        self: *Node,
        config: Config,
        address: Io.net.IpAddress,
        saved: []const u8,
    ) listener_module.Config {
        const ipv6 = address == .ip6;
        return .{
            .address = address,
            .public_address = if (ipv6) config.public_address_ip6 else config.public_address_ip4,
            .read_only = config.read_only,
            .torrents = &self.registry,
            .routers = config.routers,
            .resolver = config.resolver,
            .router_timeout_ms = config.router_timeout_ms,
            .saved_table = saved,
            .settings = config.settings,
            .address_filter = config.address_filter,
            .relay = config.relay,
            .relay_route = config.relay_route,
            .shared = if (ipv6) config.shared_ip6 else config.shared_ip4,
        };
    }

    pub fn snapshot(self: *Node, io: Io) !Status {
        return .{
            .ip4 = try self.ip4.snapshot(io),
            .ip6 = try self.ip6.snapshot(io),
            .ip4_enabled = self.ip4_enabled,
            .ip6_enabled = self.ip6_enabled,
            .torrents = self.registry.registered(io),
        };
    }

    pub fn stop(self: *Node, io: Io) !Status {
        var failure: ?anyerror = null;
        if (self.ip4_enabled) _ = self.ip4.stop(io) catch |err| {
            failure = err;
        };
        if (self.ip6_enabled) _ = self.ip6.stop(io) catch |err| {
            failure = failure orelse err;
        };
        const result = try self.snapshot(io);
        self.ip4_enabled = false;
        self.ip6_enabled = false;
        if (failure) |err| return err;
        return result;
    }

    pub fn close(self: *Node, io: Io) void {
        self.ip4.close(io);
        self.ip6.close(io);
        self.ip4_enabled = false;
        self.ip6_enabled = false;
    }

    pub fn listener(self: *Node, family: Family) ?*Listener {
        return switch (family) {
            .ip4 => if (self.ip4_enabled) &self.ip4 else null,
            .ip6 => if (self.ip6_enabled) &self.ip6 else null,
        };
    }

    pub fn add_torrent(self: *Node, io: Io, registration: Registration) !Handle {
        return self.registry.add(io, registration);
    }

    pub fn remove_torrent(self: *Node, io: Io, handle: Handle) !void {
        return self.registry.remove(io, handle);
    }

    pub fn update_torrent(self: *Node, io: Io, handle: Handle, change: TorrentUpdate) !void {
        return self.registry.update(io, handle, change);
    }

    pub fn announce_torrent(self: *Node, io: Io, handle: Handle) !void {
        return self.registry.request_announce(io, handle);
    }

    pub fn torrent_stats(self: *Node, io: Io, handle: Handle) !TorrentStats {
        return self.registry.stats(io, handle);
    }

    pub fn set_external_address(self: *Node, io: Io, address: Io.net.IpAddress) !void {
        try bootstrap.validate_public(address);
        const target = self.listener(if (address == .ip6) .ip6 else .ip4) orelse return;
        target.set_external_address(io, address);
    }

    pub fn save_state(self: *Node, io: Io, output: []u8) ![]const u8 {
        var encoder = try persistence.Encoder.init(output);
        for ([_]Family{ .ip4, .ip6 }) |family| {
            const source = self.listener(family) orelse continue;
            const table = try source.save_table(io, &self.scratch);
            if (table.len == 0) continue;
            try encoder.append(try cache_codec.decode(table));
        }
        return encoder.finish();
    }
};

fn validate(config: Config) !void {
    if (config.address_ip4 == null and config.address_ip6 == null)
        return error.DhtAddressRequired;
    if (config.address_ip4) |address| if (address != .ip4) return error.AddressFamilyUnsupported;
    if (config.address_ip6) |address| if (address != .ip6) return error.AddressFamilyUnsupported;
    if (config.state.len > state_bytes_max) return error.DhtStateTooLarge;
    try config.settings.validate();
    const relay = config.relay orelse return;
    const relayed = if (relay.address == .ip4) config.address_ip4 else config.address_ip6;
    const unrelayed = if (relay.address == .ip4) config.address_ip6 else config.address_ip4;
    if (relayed == null or unrelayed != null) return error.SourceRouteDenied;
}

pub fn validate_state(state: []const u8) !void {
    _ = try persistence.decode(state);
}

pub fn state_has_nodes(state: []const u8) !bool {
    const decoded = try persistence.decode(state);
    if (decoded.ip4) |family| if (family.nodes.len != 0) return true;
    if (decoded.ip6) |family| if (family.nodes.len != 0) return true;
    return false;
}

pub fn create_in_place(node: *Node) void {
    in_place.assign_defaults(Node, node);
}

test {
    _ = @import("node_state.zig");
    _ = @import("node_test.zig");
}

test "DHT node: configuration requires one family and rejects mismatched addresses" {
    const node = try std.testing.allocator.create(Node);
    defer std.testing.allocator.destroy(node);
    create_in_place(node);
    const io = testing_io;
    try std.testing.expectError(error.DhtAddressRequired, node.start(io, .{}));
    try std.testing.expectError(error.AddressFamilyUnsupported, node.start(io, .{
        .address_ip4 = .{ .ip6 = .loopback(0) },
    }));
    try std.testing.expectError(error.InvalidDhtSettings, node.start(io, .{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .settings = .{ .max_peers_reply = 0 },
    }));
    try std.testing.expectError(error.NonPublicDhtAddress, node.set_external_address(
        io,
        .{ .ip4 = .loopback(1) },
    ));
    try std.testing.expect(!(try node.snapshot(io)).listening());
}
