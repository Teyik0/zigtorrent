const std = @import("std");

pub const Address = union(enum) {
    ipv4: [4]u8,
    ipv6: [16]u8,
    hostname: []const u8,
};
pub const Endpoint = struct { address: Address, port: u16 };
pub const Credentials = struct { username: []const u8, password: []const u8 };
pub const Reply = struct { endpoint: Endpoint, consumed: usize };

pub fn encode_address(buffer: []u8, endpoint: Endpoint) ![]const u8 {
    if (endpoint.port == 0) return error.InvalidPort;
    return encode_address_any_port(buffer, endpoint);
}

fn encode_address_any_port(buffer: []u8, endpoint: Endpoint) ![]const u8 {
    const length: usize = switch (endpoint.address) {
        .ipv4 => 7,
        .ipv6 => 19,
        .hostname => |name| blk: {
            try validate_hostname(name);
            break :blk name.len + 4;
        },
    };
    if (buffer.len < length) return error.BufferTooSmall;
    switch (endpoint.address) {
        .ipv4 => |address| {
            buffer[0] = 1;
            @memcpy(buffer[1..5], &address);
        },
        .ipv6 => |address| {
            buffer[0] = 4;
            @memcpy(buffer[1..17], &address);
        },
        .hostname => |name| {
            buffer[0] = 3;
            buffer[1] = @intCast(name.len);
            @memcpy(buffer[2..][0..name.len], name);
        },
    }
    std.mem.writeInt(u16, buffer[length - 2 ..][0..2], endpoint.port, .big);
    return buffer[0..length];
}

pub fn validate_hostname(name: []const u8) !void {
    if (name.len == 0 or name.len > 255) return error.InvalidHostname;
    for (name) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '.')
            return error.InvalidHostname;
    }
}

pub fn decode_address(bytes: []const u8) !Reply {
    const result = try decode_endpoint(bytes);
    if (result.endpoint.port == 0) return error.InvalidPort;
    return result;
}

fn decode_endpoint(bytes: []const u8) !Reply {
    if (bytes.len < 1) return error.Truncated;
    const length: usize = switch (bytes[0]) {
        1 => 7,
        4 => 19,
        3 => if (bytes.len < 2) return error.Truncated else @as(usize, bytes[1]) + 4,
        else => return error.InvalidAddress,
    };
    if (bytes.len < length) return error.Truncated;
    const address: Address = switch (bytes[0]) {
        1 => .{ .ipv4 = bytes[1..5].* },
        4 => .{ .ipv6 = bytes[1..17].* },
        3 => blk: {
            const name = bytes[2 .. length - 2];
            try validate_hostname(name);
            break :blk .{ .hostname = name };
        },
        else => return error.InvalidAddress,
    };
    const port = std.mem.readInt(u16, bytes[length - 2 ..][0..2], .big);
    return .{ .endpoint = .{ .address = address, .port = port }, .consumed = length };
}

pub fn request(buffer: []u8, endpoint: Endpoint, udp: bool) ![]const u8 {
    if (buffer.len < 3) return error.BufferTooSmall;
    const address = if (udp)
        try encode_address_any_port(buffer[3..], endpoint)
    else
        try encode_address(buffer[3..], endpoint);
    @memcpy(buffer[0..3], &[_]u8{ 5, if (udp) 3 else 1, 0 });
    return buffer[0 .. 3 + address.len];
}

pub fn reply(bytes: []const u8) !Reply {
    if (bytes.len < 3) return error.Truncated;
    if (bytes[0] != 5 or bytes[2] != 0) return error.InvalidReply;
    if (bytes[1] != 0) return error.ProxyRefused;
    var result = try decode_endpoint(bytes[3..]);
    result.consumed += 3;
    return result;
}

pub fn authenticate(buffer: []u8, credentials: Credentials) ![]const u8 {
    const user = credentials.username;
    const pass = credentials.password;
    if (user.len == 0 or user.len > 255 or pass.len == 0 or pass.len > 255)
        return error.InvalidCredentials;
    const length = 3 + user.len + pass.len;
    if (buffer.len < length) return error.BufferTooSmall;
    buffer[0] = 1;
    buffer[1] = @intCast(user.len);
    @memcpy(buffer[2..][0..user.len], user);
    buffer[2 + user.len] = @intCast(pass.len);
    @memcpy(buffer[3 + user.len ..][0..pass.len], pass);
    return buffer[0..length];
}

test "SOCKS5 hostname preserves proxy DNS and rejects every truncated prefix" {
    var buffer: [300]u8 = undefined;
    const bytes = try request(&buffer, .{ .address = .{ .hostname = "peer.test" }, .port = 6881 }, false);
    buffer[1] = 0;
    for (0..bytes.len) |length| try std.testing.expectError(error.Truncated, reply(bytes[0..length]));
    const result = try reply(bytes);
    try std.testing.expectEqualStrings("peer.test", result.endpoint.address.hostname);
}

test "SOCKS5 UDP associate may leave the client port unspecified" {
    var buffer: [32]u8 = undefined;
    const unknown: Endpoint = .{ .address = .{ .ipv4 = @splat(0) }, .port = 0 };
    const bytes = try request(&buffer, unknown, true);
    try std.testing.expectEqualSlices(u8, "\x05\x03\x00\x01\x00\x00\x00\x00\x00\x00", bytes);
    try std.testing.expectError(error.InvalidPort, request(&buffer, unknown, false));
}

test "SOCKS5 CONNECT replies may leave the bound port unspecified" {
    const bytes = "\x05\x00\x00\x01\x7f\x00\x00\x01\x00\x00";
    const result = try reply(bytes);
    try std.testing.expectEqual(@as(u16, 0), result.endpoint.port);
    try std.testing.expectEqual(@as(usize, bytes.len), result.consumed);
    try std.testing.expectError(error.InvalidPort, decode_address(bytes[3..]));
}
