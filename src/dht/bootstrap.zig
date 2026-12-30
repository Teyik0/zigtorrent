const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const dns = @import("../net/dns_client.zig");
const message = @import("message.zig");
const routes = @import("routing_session.zig");

pub const retry_interval_ms = 60000;
pub const good_nodes_min = 64;
pub const routers_max = 8;
pub const host_bytes_max = 253;
pub const router_timeout_ms_max = 5000;
pub const Router = struct { host: []const u8, port: u16 };
pub const default_routers = [_]Router{
    .{ .host = "dht.libtorrent.org", .port = 25401 },
    .{ .host = "router.bittorrent.com", .port = 6881 },
    .{ .host = "router.utorrent.com", .port = 6881 },
    .{ .host = "dht.transmissionbt.com", .port = 6881 },
};
pub const RoutersInit = struct {
    routers: []const Router,
    resolver: ?Io.net.IpAddress = null,
    timeout_ms: u32 = 1000,
};
pub const Routers = struct {
    hosts: [routers_max][host_bytes_max]u8 = undefined,
    hosts_len: [routers_max]u8 = @splat(0),
    ports: [routers_max]u16 = @splat(0),
    len: u8 = 0,
    resolver: ?Io.net.IpAddress = null,
    timeout_ms: u32 = 1000,

    pub fn init(options: RoutersInit) !Routers {
        if (options.routers.len > routers_max) return error.TooManyDhtRouters;
        if (options.timeout_ms == 0 or options.timeout_ms > router_timeout_ms_max)
            return error.InvalidTimeout;
        if (options.resolver) |resolver| try message.validate_address(resolver);
        var result: Routers = .{ .resolver = options.resolver, .timeout_ms = options.timeout_ms };
        for (options.routers, 0..) |router, index| {
            if (router.port == 0) return error.InvalidPort;
            if (router.host.len == 0 or router.host.len > host_bytes_max)
                return error.InvalidDhtRouter;
            if (std.mem.indexOfScalar(u8, router.host, 0) != null) return error.InvalidDhtRouter;
            @memcpy(result.hosts[index][0..router.host.len], router.host);
            result.hosts_len[index] = @intCast(router.host.len);
            result.ports[index] = router.port;
        }
        result.len = @intCast(options.routers.len);
        return result;
    }

    pub fn host(self: *const Routers, index: u8) []const u8 {
        std.debug.assert(index < self.len);
        return self.hosts[index][0..self.hosts_len[index]];
    }
};
pub const Config = struct {
    resolver: Io.net.IpAddress,
    timeout_ms: u32 = 1000,
};
const NameLookup = struct {
    options: dns.Options = undefined,
    result: anyerror![]const Io.net.IpAddress = error.NoAddress,
    packet: [4096]u8 = undefined,
    addresses: [16]Io.net.IpAddress = undefined,
    task: ?Io.Future(void) = null,
    started: bool = false,
    completed: std.atomic.Value(bool) = .init(false),

    fn begin(self: *NameLookup, io: Io, options: dns.Options) void {
        std.debug.assert(!self.started);
        self.options = options;
        self.started = true;
        self.completed.store(false, .release);
        self.task = io.concurrent(run, .{ self, io }) catch null;
        if (self.task == null) self.run(io);
    }

    fn run(self: *NameLookup, io: Io) void {
        self.result = dns.resolve(io, self.options, .{
            .packet = &self.packet,
            .addresses = &self.addresses,
        });
        self.completed.store(true, .release);
    }

    fn resolving(self: *const NameLookup) bool {
        return self.started and !self.completed.load(.acquire);
    }

    fn take(self: *NameLookup, io: Io) ?anyerror![]const Io.net.IpAddress {
        if (!self.started or !self.completed.load(.acquire)) return null;
        if (self.task) |*task| task.await(io);
        self.task = null;
        self.started = false;
        return self.result;
    }

    fn cancel(self: *NameLookup, io: Io) void {
        if (self.task) |*task| task.cancel(io);
        self.task = null;
        self.started = false;
    }
};

pub const State = struct {
    next_ms: u64 = 0,
    host_next: u8 = 0,
    failures: u64 = 0,
    lookup: NameLookup = .{},

    pub fn pending(self: *const State) bool {
        return self.lookup.started;
    }

    pub fn cancel(self: *State, io: Io) void {
        self.lookup.cancel(io);
    }

    pub fn restart(self: *State, io: Io) void {
        self.lookup.cancel(io);
        self.next_ms = 0;
        self.host_next = 0;
    }

    pub fn refresh(
        self: *State,
        io: Io,
        config: Config,
        session: *routes.Session,
        now_ms: u64,
    ) !void {
        if (self.lookup.take(io)) |result| try self.admit(result, session);
        if (self.lookup.started or now_ms < self.next_ms) return;
        const router = default_routers[self.host_next];
        self.host_next = @intCast((self.host_next + 1) % default_routers.len);
        self.next_ms = if (self.host_next == 0) now_ms +| retry_interval_ms else now_ms;
        self.lookup.begin(io, .{
            .server = config.resolver,
            .host = router.host,
            .port = router.port,
            .family = if (session.ipv6) .ip6 else .ip4,
            .timeout_ms = config.timeout_ms,
        });
    }

    fn admit(
        self: *State,
        result: anyerror![]const Io.net.IpAddress,
        session: *routes.Session,
    ) !void {
        const addresses = result catch |err| {
            if (err == error.Canceled) return err;
            self.failures +|= 1;
            return;
        };
        for (addresses) |address| {
            validate_public(address) catch continue;
            session.add(.{ .address = address }) catch |err| {
                if (err == error.TooManyDhtNodes) break;
                return err;
            };
        }
    }
};

pub const RouterRefresh = struct {
    routers: *const Routers,
    session: *routes.Session,
    now_ms: u64,
};

pub const RouterState = struct {
    next_ms: u64 = 0,
    router_next: u8 = 0,
    failures: u64 = 0,
    resolved: u64 = 0,
    lookup: NameLookup = .{},

    pub fn pending(self: *const RouterState) bool {
        return self.lookup.started;
    }

    pub fn cancel(self: *RouterState, io: Io) void {
        self.lookup.cancel(io);
    }

    pub fn restart(self: *RouterState, io: Io) void {
        self.lookup.cancel(io);
        self.next_ms = 0;
        self.router_next = 0;
    }

    pub fn refresh(self: *RouterState, io: Io, options: RouterRefresh) !void {
        if (self.lookup.take(io)) |result| try self.admit(result, .public, options.session);
        const routers = options.routers;
        if (routers.len == 0 or self.lookup.started or options.now_ms < self.next_ms) return;
        const index = self.router_next;
        self.router_next = (self.router_next + 1) % routers.len;
        self.next_ms = if (self.router_next == 0)
            options.now_ms +| retry_interval_ms
        else
            options.now_ms;
        const family: Io.net.IpAddress.Family = if (options.session.ipv6) .ip6 else .ip4;
        const host = routers.host(index);
        const port = routers.ports[index];
        const literal = dns.resolve_local(host, port, family, &self.lookup.addresses) catch |err| {
            if (err != error.NoAddress) self.failures +|= 1;
            return;
        };
        if (literal) |addresses| return self.admit(addresses, .any, options.session);
        const resolver = routers.resolver orelse {
            self.failures +|= 1;
            return;
        };
        self.lookup.begin(io, .{
            .server = resolver,
            .host = host,
            .port = port,
            .family = family,
            .timeout_ms = routers.timeout_ms,
        });
    }

    fn admit(
        self: *RouterState,
        result: anyerror![]const Io.net.IpAddress,
        scope: enum { any, public },
        session: *routes.Session,
    ) !void {
        const addresses = result catch |err| {
            if (err == error.Canceled) return err;
            self.failures +|= 1;
            return;
        };
        for (addresses) |address| {
            if (scope == .public) validate_public(address) catch continue;
            if ((address == .ip6) != session.ipv6) continue;
            session.add(.{ .address = address }) catch |err| switch (err) {
                error.TooManyDhtNodes => break,
                error.InvalidDhtAddress, error.InvalidPort => continue,
                else => return err,
            };
            self.resolved +|= 1;
        }
    }
};

pub fn wanted(good_nodes: u16) bool {
    return good_nodes < good_nodes_min;
}

pub fn validate_public(address: Io.net.IpAddress) !void {
    try message.validate_address(address);
    if (@import("identity.zig").exempt(address)) return error.NonPublicDhtAddress;
    switch (address) {
        .ip4 => |value| {
            if (value.bytes[0] == 0 or value.bytes[0] >= 224 or
                (value.bytes[0] == 100 and value.bytes[1] & 0xc0 == 64))
                return error.NonPublicDhtAddress;
        },
        .ip6 => |value| {
            if (value.bytes[0] & 0xe0 != 0x20) return error.NonPublicDhtAddress;
        },
    }
}

test "DHT public bootstrap tries every public router before the retry interval" {
    var session = routes.Session.init(.{
        .node_id = @splat(1),
        .ipv6 = false,
        .secret = @splat(2),
    });
    var state: State = .{};
    const resolver = try Io.net.IpAddress.parseLiteral("127.0.0.1:9");
    for (0..default_routers.len) |index| {
        try std.testing.expectEqual(@as(u8, @intCast(index)), state.host_next);
        try state.refresh(testing_io, .{ .resolver = resolver, .timeout_ms = 1 }, &session, 0);
        while (state.lookup.resolving()) try testing_io.sleep(.fromMilliseconds(1), .awake);
        const last = index + 1 == default_routers.len;
        const expected_ms: u64 = if (last) retry_interval_ms else 0;
        try std.testing.expectEqual(expected_ms, state.next_ms);
    }
    try state.refresh(testing_io, .{ .resolver = resolver, .timeout_ms = 1 }, &session, 1);
    try std.testing.expectEqual(@as(u64, default_routers.len), state.failures);
    try std.testing.expect(!state.lookup.started);
    try std.testing.expectEqual(@as(u8, 0), state.host_next);
}

test "DHT bootstrap continues until the table holds enough good nodes" {
    try std.testing.expect(wanted(0));
    try std.testing.expect(wanted(1));
    try std.testing.expect(wanted(good_nodes_min - 1));
    try std.testing.expect(!wanted(good_nodes_min));
}

test "DHT public bootstrap rejects local multicast shared and unspecified addresses" {
    for ([_][]const u8{
        "127.0.0.1:1", "10.1.2.3:1", "100.64.0.1:1", "0.1.2.3:1",
        "224.0.0.1:1", "[::1]:1",    "[fc00::1]:1",  "[ff02::1]:1",
    }) |source| {
        const address = try Io.net.IpAddress.parseLiteral(source);
        if (validate_public(address)) |_| return error.AcceptedNonPublicAddress else |_| {}
    }
    try validate_public(try Io.net.IpAddress.parseLiteral("8.8.8.8:6881"));
    try validate_public(try Io.net.IpAddress.parseLiteral("[2001:4860::1]:6881"));
}

test "DHT routers: defaults match libtorrent and hostile router lists are refused" {
    const routers = try Routers.init(.{ .routers = &default_routers });
    try std.testing.expectEqual(@as(u8, 4), routers.len);
    try std.testing.expectEqualStrings("dht.libtorrent.org", routers.host(0));
    try std.testing.expectEqual(@as(u16, 25401), routers.ports[0]);
    const empty = try Routers.init(.{ .routers = &.{} });
    try std.testing.expectEqual(@as(u8, 0), empty.len);
    const zero_port = [_]Router{.{ .host = "a", .port = 0 }};
    try std.testing.expectError(error.InvalidPort, Routers.init(.{ .routers = &zero_port }));
    const nul = [_]Router{.{ .host = "a\x00b", .port = 1 }};
    try std.testing.expectError(error.InvalidDhtRouter, Routers.init(.{ .routers = &nul }));
    const many: [routers_max + 1]Router = @splat(.{ .host = "a", .port = 1 });
    try std.testing.expectError(error.TooManyDhtRouters, Routers.init(.{ .routers = &many }));
}

test "DHT routers: literal routers queue without a resolver and names require one" {
    const listed = [_]Router{
        .{ .host = "127.0.0.1", .port = 7000 },
        .{ .host = "router.example", .port = 6881 },
    };
    const routers = try Routers.init(.{ .routers = &listed });
    var session = routes.Session.init(.{
        .node_id = @splat(1),
        .ipv6 = false,
        .secret = @splat(2),
    });
    var state: RouterState = .{};
    try state.refresh(testing_io, .{ .routers = &routers, .session = &session, .now_ms = 0 });
    try std.testing.expectEqual(@as(u8, 1), session.snapshot().queued);
    try state.refresh(testing_io, .{ .routers = &routers, .session = &session, .now_ms = 0 });
    try std.testing.expectEqual(@as(u64, 1), state.failures);
    try std.testing.expectEqual(@as(u64, retry_interval_ms), state.next_ms);
    try state.refresh(testing_io, .{ .routers = &routers, .session = &session, .now_ms = 1 });
    try std.testing.expectEqual(@as(u64, 1), state.resolved);
}

test "DHT routers: a restart drops the pending lookup and begins again with the first router" {
    const io = testing_io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const silent_resolver = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer silent_resolver.close(io);
    const routers = try Routers.init(.{
        .routers = &default_routers,
        .resolver = silent_resolver.address,
        .timeout_ms = 1,
    });
    var session = routes.Session.init(.{
        .node_id = @splat(1),
        .ipv6 = false,
        .secret = @splat(2),
    });
    const options: RouterRefresh = .{ .routers = &routers, .session = &session, .now_ms = 0 };
    var state: RouterState = .{};
    defer state.cancel(io);
    try state.refresh(io, options);
    try std.testing.expect(state.lookup.started);
    try std.testing.expectEqual(@as(u8, 1), state.router_next);
    state.restart(io);
    try std.testing.expect(state.lookup.take(io) == null);
    try std.testing.expectEqual(@as(u8, 0), state.router_next);
    try std.testing.expectEqual(@as(u64, 0), state.failures);
    try state.refresh(io, options);
    while (state.lookup.resolving()) try io.sleep(.fromMilliseconds(1), .awake);
    try state.refresh(io, options);
    try std.testing.expectEqual(@as(u64, 1), state.failures);
    try std.testing.expectEqual(@as(u8, 2), state.router_next);
    try std.testing.expectEqual(@as(u8, 0), session.snapshot().queued);
}
