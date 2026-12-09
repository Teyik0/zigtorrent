const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const Io = std.Io;
const policy = @import("policy.zig");
const socks5 = @import("socks5.zig");
const client = @import("client.zig");
const tcp_deadline = @import("../tcp_deadline.zig");

pub const Config = struct {
    address: Io.net.IpAddress,
    policy: policy.Config,
    credentials: ?socks5.Credentials = null,
    privacy: policy.Privacy = .public,

    pub fn route(self: Config, use: policy.Use) policy.Route {
        return policy.decide(self.policy, .{ .use = use, .privacy = self.privacy });
    }

    pub fn dial_options(
        self: Config,
        use: policy.Use,
        destination: socks5.Endpoint,
        finish: Io.Clock.Timestamp,
    ) client.DialOptions {
        return .{
            .proxy_address = self.address,
            .config = self.policy,
            .request = .{ .use = use, .privacy = self.privacy },
            .destination = destination,
            .credentials = self.credentials,
            .deadline = finish,
        };
    }
};

pub const Exposure = struct {
    incoming_peers: bool = true,
    outgoing_utp: bool = true,
    udp_trackers: bool = true,
    dht: bool = true,
    lsd: bool = true,
    port_mapping: bool = true,
    local_hostname_resolution: bool = true,
    relayed_utp: bool = false,
    relayed_dht: bool = false,
};

pub fn exposure(config: ?Config) Exposure {
    const active = config orelse return .{};
    const required = active.policy.require_proxy;
    return .{
        .incoming_peers = !required,
        .outgoing_utp = active.route(.peer_utp) == .direct,
        .udp_trackers = active.route(.tracker_udp) != .deny,
        .dht = active.route(.dht) == .direct,
        .lsd = active.route(.lsd) == .direct,
        .port_mapping = active.route(.nat_mapping) == .direct,
        .local_hostname_resolution = !required and active.policy.dns == .local,
        .relayed_utp = active.route(.peer_utp) == .udp_relay,
        .relayed_dht = active.route(.dht) == .udp_relay,
    };
}

pub fn endpoint(address: Io.net.IpAddress) socks5.Endpoint {
    return switch (address) {
        .ip4 => |value| .{ .address = .{ .ipv4 = value.bytes }, .port = value.port },
        .ip6 => |value| .{ .address = .{ .ipv6 = value.bytes }, .port = value.port },
    };
}

pub const StreamOptions = struct {
    config: ?Config,
    use: policy.Use,
    address: Io.net.IpAddress,
    hostname: ?[]const u8 = null,
    timeout: Io.Timeout,
};

pub fn connect(io: Io, options: StreamOptions) !Io.net.Stream {
    const active = options.config orelse return connect_direct(io, options);
    switch (active.route(options.use)) {
        .deny, .udp_relay => return error.SourceRouteDenied,
        .direct => return connect_direct(io, options),
        .tunnel => {},
    }
    const finish = options.timeout.toTimestamp(io) orelse return error.InvalidTimeout;
    var destination = endpoint(options.address);
    if (options.hostname) |name| {
        if (active.policy.dns == .proxy and !numeric_host(name))
            destination.address = .{ .hostname = name };
    }
    if (destination.address != .hostname and unresolved(options.address))
        return error.UnresolvedAddress;
    return client.dial(io, active.dial_options(options.use, destination, finish));
}

fn connect_direct(io: Io, options: StreamOptions) !Io.net.Stream {
    if (unresolved(options.address)) return error.UnresolvedAddress;
    return tcp_deadline.connect(io, options.address, options.timeout);
}

pub fn unresolved(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| std.mem.allEqual(u8, &value.bytes, 0),
        .ip6 => |value| std.mem.allEqual(u8, &value.bytes, 0),
    };
}

fn numeric_host(name: []const u8) bool {
    _ = Io.net.IpAddress.parse(name, 0) catch return false;
    return true;
}

test "proxy route: fail-closed exposure disables every direct side channel" {
    const config: Config = .{
        .address = .{ .ip4 = .loopback(1080) },
        .policy = .{ .kind = .socks5 },
    };
    const closed = exposure(config);
    try std.testing.expect(!closed.incoming_peers);
    try std.testing.expect(!closed.outgoing_utp);
    try std.testing.expect(!closed.udp_trackers);
    try std.testing.expect(!closed.dht);
    try std.testing.expect(!closed.lsd);
    try std.testing.expect(!closed.port_mapping);
    try std.testing.expect(!closed.local_hostname_resolution);
    var relayed = config;
    relayed.policy.udp_associate = true;
    try std.testing.expect(exposure(relayed).udp_trackers);
    try std.testing.expect(exposure(relayed).relayed_utp);
    try std.testing.expect(!exposure(relayed).outgoing_utp);
    try std.testing.expect(!exposure(relayed).relayed_dht);
    relayed.policy.discovery = true;
    try std.testing.expect(exposure(relayed).relayed_dht);
    try std.testing.expect(!exposure(relayed).dht);
    var relaxed = config;
    relaxed.policy.require_proxy = false;
    relaxed.policy.peers = false;
    const open = exposure(relaxed);
    try std.testing.expect(open.incoming_peers);
    try std.testing.expect(open.outgoing_utp);
    try std.testing.expect(!open.lsd);
    try std.testing.expect(exposure(null).dht);
}

test "proxy route: denied use never opens a direct socket" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const config: Config = .{
        .address = .{ .ip4 = .loopback(1) },
        .policy = .{ .kind = .socks5, .peers = false },
    };
    try std.testing.expectError(error.SourceRouteDenied, connect(io, .{
        .config = config,
        .use = .peer_tcp,
        .address = server.socket.address,
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(500) } },
    }));
    try std.testing.expectError(error.Timeout, tcp_deadline.accept(io, &server, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(50) },
    }));
}

test "proxy route: a direct dial never reaches an unspecified address" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const port = server.socket.address.getPort();
    const timeout: Io.Timeout = .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(500) },
    };
    const direct_proxy: Config = .{
        .address = .{ .ip4 = .loopback(1) },
        .policy = .{ .kind = .socks5, .peers = false, .require_proxy = false },
    };
    for ([_]Io.net.IpAddress{
        .{ .ip4 = .{ .bytes = @splat(0), .port = port } },
        .{ .ip6 = .{ .bytes = @splat(0), .port = port } },
    }) |placeholder| {
        try std.testing.expectError(error.UnresolvedAddress, connect(io, .{
            .config = null,
            .use = .peer_tcp,
            .address = placeholder,
            .hostname = "tracker.test",
            .timeout = timeout,
        }));
        try std.testing.expectEqual(policy.Route.direct, direct_proxy.route(.peer_tcp));
        try std.testing.expectError(error.UnresolvedAddress, connect(io, .{
            .config = direct_proxy,
            .use = .peer_tcp,
            .address = placeholder,
            .hostname = "tracker.test",
            .timeout = timeout,
        }));
    }
    try std.testing.expectError(error.Timeout, tcp_deadline.accept(io, &server, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(50) },
    }));
}

test "proxy route: a tunnel carries the placeholder only with a proxy-resolved hostname" {
    const io = testing_io;
    var proxy = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer proxy.deinit(io);
    const config: Config = .{
        .address = proxy.socket.address,
        .policy = .{ .kind = .socks5 },
    };
    const placeholder: Io.net.IpAddress = .{ .ip4 = .{ .bytes = @splat(0), .port = 6969 } };
    const timeout: Io.Timeout = .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(200) },
    };
    try std.testing.expectError(error.UnresolvedAddress, connect(io, .{
        .config = config,
        .use = .tracker_http,
        .address = placeholder,
        .hostname = "127.0.0.1",
        .timeout = timeout,
    }));
    try std.testing.expectError(error.Timeout, tcp_deadline.accept(io, &proxy, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(50) },
    }));
    var dialed = try io.concurrent(connect, .{ io, StreamOptions{
        .config = config,
        .use = .tracker_http,
        .address = placeholder,
        .hostname = "tracker.test",
        .timeout = timeout,
    } });
    const accepted = try tcp_deadline.accept(io, &proxy, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
    });
    accepted.close(io);
    if (dialed.await(io)) |stream| stream.close(io) else |_| {}
}

test "proxy route: endpoint keeps numeric family and port" {
    const v4 = endpoint(.{ .ip4 = .{ .bytes = .{ 10, 0, 0, 2 }, .port = 6881 } });
    try std.testing.expectEqualSlices(u8, &.{ 10, 0, 0, 2 }, &v4.address.ipv4);
    try std.testing.expectEqual(@as(u16, 6881), v4.port);
    try std.testing.expect(numeric_host("127.0.0.1"));
    try std.testing.expect(!numeric_host("tracker.test"));
}
