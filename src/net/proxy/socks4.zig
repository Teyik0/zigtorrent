const std = @import("std");
const socks5 = @import("socks5.zig");

pub fn request(buffer: []u8, endpoint: socks5.Endpoint, user: []const u8) ![]const u8 {
    if (user.len > 255 or std.mem.indexOfScalar(u8, user, 0) != null)
        return error.InvalidCredentials;
    if (endpoint.port == 0) return error.InvalidPort;
    var address: [4]u8 = undefined;
    var hostname: ?[]const u8 = null;
    switch (endpoint.address) {
        .ipv4 => |value| address = value,
        .ipv6 => return error.AddressUnsupported,
        .hostname => |value| {
            try socks5.validate_hostname(value);
            hostname = value;
            address = .{ 0, 0, 0, 1 };
        },
    }
    const length = 9 + user.len + if (hostname) |name| name.len + 1 else @as(usize, 0);
    if (buffer.len < length) return error.BufferTooSmall;
    buffer[0] = 4;
    buffer[1] = 1;
    std.mem.writeInt(u16, buffer[2..4], endpoint.port, .big);
    @memcpy(buffer[4..8], &address);
    @memcpy(buffer[8..][0..user.len], user);
    buffer[8 + user.len] = 0;
    if (hostname) |name| {
        @memcpy(buffer[9 + user.len ..][0..name.len], name);
        buffer[length - 1] = 0;
    }
    return buffer[0..length];
}

pub fn reply(bytes: []const u8) !void {
    if (bytes.len < 8) return error.Truncated;
    if (bytes[0] != 0) return error.InvalidReply;
    if (bytes[1] != 90) return error.ProxyRefused;
}

test "SOCKS4a hostname and refusal" {
    var buffer: [300]u8 = undefined;
    const bytes = try request(&buffer, .{ .address = .{ .hostname = "x.test" }, .port = 80 }, "");
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 1 }, bytes[4..8]);
    try std.testing.expectError(error.ProxyRefused, reply(&.{ 0, 91, 0, 0, 0, 0, 0, 0 }));
}
