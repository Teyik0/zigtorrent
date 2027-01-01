const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const proxy_route = @import("../net/proxy/route.zig");
const policy = @import("../net/proxy/policy.zig");
const dns_client = @import("../net/dns_client.zig");
const ssrf = @import("../tracker/ssrf.zig");

pub const Resolution = enum { local, proxy, deny };

pub const Options = struct {
    config: ?proxy_route.Config,
    address: Io.net.IpAddress,
    host: []const u8,
    timeout: Io.Timeout,
    local_network_allowed: bool = false,
};

pub fn resolution(config: ?proxy_route.Config) Resolution {
    const active = config orelse return .local;
    const request: policy.Request = .{ .use = .webseed_http, .privacy = active.privacy };
    return switch (policy.plan(active.policy, request, true).resolution) {
        .local => .local,
        .proxy => .proxy,
        .none, .deny => .deny,
    };
}

pub fn deadline_after(io: Io, timeout_ms: u32) Io.Clock.Timestamp {
    const now = Io.Clock.awake.now(io).nanoseconds;
    const finish = now + @as(i96, timeout_ms) * std.time.ns_per_ms;
    return .{ .clock = .awake, .raw = .fromNanoseconds(finish) };
}

pub fn deferred(port: u16) Io.net.IpAddress {
    return .{ .ip4 = .{ .bytes = @splat(0), .port = port } };
}

pub fn connect(io: Io, options: Options) !Io.net.Stream {
    var address = options.address;
    if (proxy_route.unresolved(address)) switch (resolution(options.config)) {
        .local => address = try resolve(io, options.host, address.getPort(), options.timeout),
        .proxy => if (numeric(options.host)) return error.UnresolvedAddress,
        .deny => return error.SourceRouteDenied,
    };
    try ssrf.admit_webseed(address, options.local_network_allowed);
    return proxy_route.connect(io, .{
        .config = options.config,
        .use = .webseed_http,
        .address = address,
        .hostname = options.host,
        .timeout = options.timeout,
    });
}

fn numeric(host: []const u8) bool {
    _ = Io.net.IpAddress.parse(host, 0) catch return false;
    return true;
}

fn resolve(io: Io, host: []const u8, port: u16, timeout: Io.Timeout) !Io.net.IpAddress {
    var addresses: [dns_client.addresses_max]Io.net.IpAddress = undefined;
    if (dns_client.resolve_local(host, port, null, &addresses) catch null) |found|
        return found[0];
    const deadline = switch (timeout) {
        .deadline => |value| value,
        else => return error.InvalidDeadline,
    };
    var servers: [dns_client.resolvers_max]Io.net.IpAddress = undefined;
    const listed = dns_client.load_resolvers(io, &servers) catch |err|
        return if (err == error.Canceled) error.Canceled else error.WebseedUnresolved;
    if (listed.len == 0) return error.WebseedUnresolved;
    var packet: [512]u8 = undefined;
    const found = dns_client.resolve(io, .{
        .server = listed[0],
        .host = host,
        .port = port,
        .deadline = deadline,
    }, .{ .packet = &packet, .addresses = &addresses }) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => return error.WebseedUnresolved,
    };
    if (found.len == 0) return error.WebseedUnresolved;
    return found[0];
}

test "webseed dial: resolution follows proxy hostnames and fails closed" {
    try std.testing.expectEqual(Resolution.local, resolution(null));
    var config: proxy_route.Config = .{
        .address = .{ .ip4 = .loopback(1080) },
        .policy = .{ .kind = .socks5 },
    };
    try std.testing.expectEqual(Resolution.proxy, resolution(config));
    config.policy.dns = .local;
    try std.testing.expectEqual(Resolution.local, resolution(config));
    config.policy.dns = .proxy;
    config.policy.webseeds = false;
    try std.testing.expectEqual(Resolution.deny, resolution(config));
    config.policy.kind = .socks4;
    config.policy.webseeds = true;
    try std.testing.expectEqual(Resolution.deny, resolution(config));
    try std.testing.expect(proxy_route.unresolved(deferred(80)));
    try std.testing.expectEqual(@as(u16, 80), deferred(80).getPort());
}

test "webseed dial: deferred endpoints never dial unspecified addresses directly" {
    const io = testing_io;
    const timeout: Io.Timeout = .{ .deadline = deadline_after(io, 500) };
    const config: proxy_route.Config = .{
        .address = .{ .ip4 = .loopback(1) },
        .policy = .{ .kind = .socks5, .webseeds = false },
    };
    try std.testing.expectError(error.SourceRouteDenied, connect(io, .{
        .config = config,
        .address = deferred(80),
        .host = "example.invalid",
        .timeout = timeout,
    }));
    try std.testing.expectError(error.UnresolvedAddress, connect(io, .{
        .config = .{ .address = .{ .ip4 = .loopback(1) }, .policy = .{ .kind = .socks5 } },
        .address = deferred(80),
        .host = "127.0.0.1",
        .timeout = timeout,
    }));
}

test "webseed dial: an unspecified web seed host is never dialed directly" {
    const io = testing_io;
    const timeout: Io.Timeout = .{ .deadline = deadline_after(io, 500) };
    for ([_]bool{ false, true }) |local_network_allowed| {
        try std.testing.expectError(error.UnresolvedAddress, connect(io, .{
            .config = null,
            .address = deferred(80),
            .host = "0.0.0.0",
            .timeout = timeout,
            .local_network_allowed = local_network_allowed,
        }));
        try std.testing.expectError(error.UnresolvedAddress, connect(io, .{
            .config = null,
            .address = .{ .ip6 = .{ .bytes = @splat(0), .port = 80 } },
            .host = "::",
            .timeout = timeout,
            .local_network_allowed = local_network_allowed,
        }));
    }
    const adapter = @import("adapter.zig");
    try std.testing.expect(adapter.lookup_failure(error.UnresolvedAddress));
    try std.testing.expect(adapter.source_failure(error.UnresolvedAddress));
}

test "webseed dial: local addresses need an explicit opt in after resolution" {
    const io = testing_io;
    const timeout: Io.Timeout = .{ .deadline = deadline_after(io, 500) };
    try std.testing.expectError(error.SsrfRejected, connect(io, .{
        .config = null,
        .address = .{ .ip4 = .{ .bytes = .{ 192, 168, 1, 1 }, .port = 80 } },
        .host = "192.168.1.1",
        .timeout = timeout,
    }));
    try std.testing.expectError(error.SsrfRejected, connect(io, .{
        .config = null,
        .address = deferred(1),
        .host = "localhost",
        .timeout = timeout,
    }));
}
