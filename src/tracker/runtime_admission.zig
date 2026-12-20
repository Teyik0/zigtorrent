const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const dns = @import("../net/dns_client.zig");
const http_url = @import("http_url.zig");
const tracker_url = @import("url.zig");

pub const Target = struct {
    host: []const u8,
    port: u16,
    literal: ?Io.net.IpAddress,
    http: ?http_url.Http,
    url_data: []const u8,
};

pub const Buffers = struct {
    packet: []u8,
    addresses: []Io.net.IpAddress,
    resolvers: []Io.net.IpAddress,
};

pub const Timing = struct {
    family: ?Io.net.IpAddress.Family,
    timeout_ms: u32,
    deadline_ms: i64,
};

pub fn target(url: []const u8, tls_trusted: bool) !Target {
    const secure = std.ascii.startsWithIgnoreCase(url, "https://");
    if (secure and !tls_trusted) return error.TlsTrustRequired;
    if (secure or std.ascii.startsWithIgnoreCase(url, "http://")) {
        const parsed = try http_url.parse(url);
        return .{
            .host = parsed.host,
            .port = parsed.port,
            .literal = parsed.literal,
            .http = parsed,
            .url_data = &.{},
        };
    }
    const parsed = try tracker_url.parse_udp(url);
    return .{
        .host = parsed.host,
        .port = parsed.port,
        .literal = parsed.literal,
        .http = null,
        .url_data = parsed.url_data,
    };
}

pub fn resolve(io: Io, value: Target, timing: Timing, buffers: Buffers) !Io.net.IpAddress {
    if (value.port == 0) return error.InvalidPort;
    if (value.literal) |address| {
        var result = address;
        result.setPort(value.port);
        return result;
    }
    if (std.ascii.eqlIgnoreCase(value.host, "localhost")) {
        if (timing.family == .ip6) return .{ .ip6 = .loopback(value.port) };
        return .{ .ip4 = .loopback(value.port) };
    }
    const local = try dns.resolve_local(value.host, value.port, timing.family, buffers.addresses);
    if (local) |addresses| return first(addresses);
    const hosts: ?[]const Io.net.IpAddress = dns.load_hosts(io, .{
        .host = value.host,
        .port = value.port,
        .family = timing.family,
    }, buffers.addresses) catch |err| switch (err) {
        error.NoAddress, error.FileNotFound => null,
        else => return err,
    };
    if (hosts) |addresses| return first(addresses);
    return resolve_remote(io, value, timing, buffers);
}

fn resolve_remote(io: Io, value: Target, timing: Timing, buffers: Buffers) !Io.net.IpAddress {
    const servers = try dns.load_resolvers(io, buffers.resolvers);
    var last_error: anyerror = error.NoNameServers;
    for (servers) |server| {
        const addresses = dns.resolve(io, .{
            .server = server,
            .host = value.host,
            .port = value.port,
            .timeout_ms = timing.timeout_ms,
            .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, timing.deadline_ms) * std.time.ns_per_ms),
            },
            .family = timing.family,
        }, .{ .packet = buffers.packet, .addresses = buffers.addresses }) catch |err| {
            if (err == error.Canceled) return err;
            last_error = err;
            continue;
        };
        return first(addresses);
    }
    return last_error;
}

fn first(addresses: []const Io.net.IpAddress) !Io.net.IpAddress {
    if (addresses.len == 0) return error.NoAddress;
    return addresses[0];
}

test "runtime tracker admission: literal localhost and scheme policy resolve without I/O" {
    var packet: [512]u8 = undefined;
    var addresses: [4]Io.net.IpAddress = undefined;
    var resolvers: [3]Io.net.IpAddress = undefined;
    const buffers: Buffers = .{
        .packet = &packet,
        .addresses = &addresses,
        .resolvers = &resolvers,
    };
    const timing: Timing = .{ .family = null, .timeout_ms = 100, .deadline_ms = 0 };
    const udp = try target("udp://127.0.0.1:6969/announce", false);
    try std.testing.expect(udp.http == null);
    const address = try resolve(testing_io, udp, timing, buffers);
    try std.testing.expectEqual(@as(u16, 6969), address.getPort());
    const http = try target("http://localhost:8080/announce", false);
    try std.testing.expect(http.http != null);
    const local = try resolve(testing_io, http, timing, buffers);
    try std.testing.expect(local.eql(&.{ .ip4 = .loopback(8080) }));
    try std.testing.expectError(error.TlsTrustRequired, target("https://a/announce", false));
    try std.testing.expectError(error.InvalidPort, resolve(testing_io, .{
        .host = "x",
        .port = 0,
        .literal = null,
        .http = null,
        .url_data = &.{},
    }, timing, buffers));
}
