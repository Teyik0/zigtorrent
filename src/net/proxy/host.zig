const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const Io = std.Io;
const dns = @import("../dns.zig");
const dns_client = @import("../dns_client.zig");
const socks5 = @import("socks5.zig");

pub const host_bytes_max = 255;
pub const resolvers_max = 4;
pub const addresses_max = 8;

pub const ResolveOptions = struct {
    host: []const u8,
    port: u16,
    resolver: ?Io.net.IpAddress = null,
    timeout_ms: u32 = 5000,
    family: ?Io.net.IpAddress.Family = null,
};

pub fn resolve(io: Io, options: ResolveOptions) !Io.net.IpAddress {
    if (options.port == 0) return error.InvalidPort;
    if (Io.net.IpAddress.parse(options.host, options.port)) |literal| return literal else |_| {}
    try socks5.validate_hostname(options.host);
    var addresses: [addresses_max]Io.net.IpAddress = undefined;
    const local = try dns_client.resolve_local(
        options.host,
        options.port,
        options.family,
        &addresses,
    );
    if (local) |found| return found[0];
    if (options.resolver == null) {
        const hosts = dns_client.load_hosts(io, .{
            .host = options.host,
            .port = options.port,
            .family = options.family,
        }, &addresses) catch |err| switch (err) {
            error.NoAddress, error.FileNotFound => null,
            else => return err,
        };
        if (hosts) |found| return found[0];
    }
    const server = options.resolver orelse try system_resolver(io);
    var packet: [dns.packet_bytes_max]u8 = undefined;
    const found = try dns_client.resolve(io, .{
        .server = server,
        .host = options.host,
        .port = options.port,
        .timeout_ms = options.timeout_ms,
        .family = options.family,
    }, .{ .packet = &packet, .addresses = &addresses });
    if (found.len == 0) return error.NoAddress;
    return found[0];
}

fn system_resolver(io: Io) !Io.net.IpAddress {
    var resolvers: [resolvers_max]Io.net.IpAddress = undefined;
    const found = try dns_client.load_resolvers(io, &resolvers);
    if (found.len == 0) return error.NoNameServers;
    return found[0];
}

const test_timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };

fn serve_answer(io: Io, socket: Io.net.Socket) !void {
    var bytes: [512]u8 = undefined;
    const request = try socket.receiveTimeout(io, &bytes, test_timeout);
    var response: [1024]u8 = undefined;
    @memcpy(response[0..request.data.len], request.data);
    std.mem.writeInt(u16, response[2..4], 0x8180, .big);
    std.mem.writeInt(u16, response[6..8], 1, .big);
    const answer = "\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04\xc0\x00\x02\x05";
    @memcpy(response[request.data.len..][0..answer.len], answer);
    const packet = response[0 .. request.data.len + answer.len];
    try socket.sendTimeout(io, &request.from, packet, test_timeout);
}

test "proxy host: names resolve once through the configured resolver with the proxy port" {
    const io = testing_io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const server = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer server.close(io);
    var future = try io.concurrent(serve_answer, .{ io, server });
    defer future.cancel(io) catch {};
    const resolved = try resolve(io, .{
        .host = "proxy.example",
        .port = 1080,
        .resolver = server.address,
        .timeout_ms = 1000,
        .family = .ip4,
    });
    try future.await(io);
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 5 }, &resolved.ip4.bytes);
    try std.testing.expectEqual(@as(u16, 1080), resolved.getPort());
    const literal = try resolve(io, .{ .host = "::1", .port = 9050 });
    try std.testing.expectEqual(@as(u16, 9050), literal.getPort());
    try std.testing.expectError(error.InvalidHostname, resolve(io, .{ .host = "a b", .port = 1 }));
    const unset = resolve(io, .{ .host = "proxy.test", .port = 0 });
    try std.testing.expectError(error.InvalidPort, unset);
}
