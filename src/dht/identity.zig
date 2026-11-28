const std = @import("std");
const Io = std.Io;
const Crc32c = std.hash.crc.@"CRC-32/ISCSI";

pub const Create = struct { address: Io.net.IpAddress, random: [20]u8 };
pub const Verify = struct { address: Io.net.IpAddress, id: [20]u8 };

pub fn create(options: Create) [20]u8 {
    var result = options.random;
    const crc = prefix(options.address, result[19]);
    result[0] = @truncate(crc >> 24);
    result[1] = @truncate(crc >> 16);
    result[2] = @as(u8, @truncate(crc >> 8)) & 0xf8 | (result[2] & 7);
    return result;
}

pub fn validate(options: Verify) !void {
    if (exempt(options.address)) return;
    const crc = prefix(options.address, options.id[19]);
    if (options.id[0] != @as(u8, @truncate(crc >> 24)) or
        options.id[1] != @as(u8, @truncate(crc >> 16)) or
        options.id[2] & 0xf8 != @as(u8, @truncate(crc >> 8)) & 0xf8)
    {
        return error.InvalidDhtNodeId;
    }
}

pub fn exempt(address: Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |value| exempt_ipv4(value.bytes),
        .ip6 => |value| exempt_ipv6(value.bytes),
    };
}

fn exempt_ipv4(bytes: [4]u8) bool {
    return bytes[0] == 10 or bytes[0] == 127 or
        (bytes[0] == 172 and bytes[1] >= 16 and bytes[1] <= 31) or
        (bytes[0] == 192 and bytes[1] == 168) or
        (bytes[0] == 169 and bytes[1] == 254);
}

fn exempt_ipv6(bytes: [16]u8) bool {
    return (std.mem.allEqual(u8, bytes[0..15], 0) and bytes[15] == 1) or
        bytes[0] & 0xfe == 0xfc or (bytes[0] == 0xfe and bytes[1] & 0xc0 == 0x80);
}

fn prefix(address: Io.net.IpAddress, random: u8) u32 {
    var masked: [8]u8 = undefined;
    const source: []const u8 = switch (address) {
        .ip4 => |*value| &value.bytes,
        .ip6 => |*value| value.bytes[0..8],
    };
    const mask: []const u8 = if (address == .ip4)
        &.{ 0x03, 0x0f, 0x3f, 0xff }
    else
        &.{ 0x01, 0x03, 0x07, 0x0f, 0x1f, 0x3f, 0x7f, 0xff };
    for (source, mask, masked[0..source.len]) |byte, mask_byte, *output| {
        output.* = byte & mask_byte;
    }
    masked[0] |= (random & 7) << 5;
    return Crc32c.hash(masked[0..source.len]);
}

const Vector = struct { address: []const u8, id: []const u8 };
const vectors = [_]Vector{
    .{ .address = "124.31.75.21:1", .id = "5fbfbff10c5d6a4ec8a88e4c6ab4c28b95eee401" },
    .{ .address = "21.75.31.124:1", .id = "5a3ce9c14e7a08645677bbd1cfe7d8f956d53256" },
    .{ .address = "65.23.51.170:1", .id = "a5d43220bc8f112a3d426c84764f8c2a1150e616" },
    .{ .address = "84.124.73.14:1", .id = "1b0321dd1bb1fe518101ceef99462b947a01ff41" },
    .{ .address = "43.213.53.83:1", .id = "e56f6cbf5b7c4be0237986d5243b87aa6d51305a" },
};

test "BEP42 identity: five official IPv4 vectors and Castagnoli checksum" {
    try std.testing.expectEqual(@as(u32, 0xe3069283), Crc32c.hash("123456789"));
    for (vectors) |vector| {
        const address = try Io.net.IpAddress.parseLiteral(vector.address);
        var id: [20]u8 = undefined;
        _ = try std.fmt.hexToBytes(&id, vector.id);
        try validate(.{ .address = address, .id = id });
        try std.testing.expectEqualSlices(u8, &id, &create(.{ .address = address, .random = id }));
        for (0..21) |index| {
            var altered = id;
            altered[index / 8] ^= @as(u8, 128) >> @as(u3, @intCast(index % 8));
            try std.testing.expectError(
                error.InvalidDhtNodeId,
                validate(.{ .address = address, .id = altered }),
            );
        }
    }
}

test "BEP42 identity: random suffix and low prefix bits remain caller supplied" {
    const address = try Io.net.IpAddress.parseLiteral("124.31.75.21:1");
    for (0..256) |value| {
        const random: [20]u8 = @splat(@intCast(value));
        const id = create(.{ .address = address, .random = random });
        try validate(.{ .address = address, .id = id });
        try std.testing.expectEqual(random[2] & 7, id[2] & 7);
        try std.testing.expectEqualSlices(u8, random[3..], id[3..]);
    }
}

test "BEP42 identity: IPv6 hashes only masked high 64 bits in network byte order" {
    const address = try Io.net.IpAddress.parseLiteral("[2001:db8:acde:1234:1:2:3:4]:1");
    const random: [20]u8 = @splat(0x65);
    const id = create(.{ .address = address, .random = random });
    const masked = [_]u8{ 0xa0, 0x01, 0x05, 0x08, 0x0c, 0x1e, 0x12, 0x34 };
    const expected = reference_crc(&masked);
    try std.testing.expectEqual(@as(u8, @truncate(expected >> 24)), id[0]);
    try std.testing.expectEqual(@as(u8, @truncate(expected >> 16)), id[1]);
    try std.testing.expectEqual(@as(u8, @truncate(expected >> 8)) & 0xf8, id[2] & 0xf8);
    try validate(.{ .address = address, .id = id });
    var same_prefix = address;
    @memset(same_prefix.ip6.bytes[8..], 0xff);
    same_prefix.ip6.port = 65535;
    same_prefix.ip6.bytes[0] ^= 0xfe;
    try std.testing.expectEqualSlices(u8, &id, &create(.{
        .address = same_prefix,
        .random = random,
    }));
    same_prefix.ip6.bytes[7] ^= 1;
    try std.testing.expectError(
        error.InvalidDhtNodeId,
        validate(.{ .address = same_prefix, .id = id }),
    );
}

fn reference_crc(bytes: []const u8) u32 {
    var crc: u32 = 0xffffffff;
    for (bytes) |byte| {
        crc ^= byte;
        for (0..8) |_| crc = (crc >> 1) ^
            (if (crc & 1 != 0) @as(u32, 0x82f63b78) else 0);
    }
    return crc ^ 0xffffffff;
}

test "BEP42 identity: exemption is restricted to the listed IPv4 network blocks" {
    for ([_][]const u8{
        "10.0.0.0:0",    "10.255.255.255:1",  "127.0.0.0:1",   "127.255.255.255:1",
        "172.16.0.0:1",  "172.31.255.255:1",  "192.168.0.0:1", "192.168.255.255:1",
        "169.254.0.0:1", "169.254.255.255:1",
    }) |source| {
        const address = try Io.net.IpAddress.parseLiteral(source);
        try std.testing.expect(exempt(address));
        try validate(.{ .address = address, .id = @splat(0) });
    }
    for ([_][]const u8{
        "9.255.255.255:1",   "11.0.0.0:1",    "126.255.255.255:1", "128.0.0.0:1",
        "172.15.255.255:1",  "172.32.0.0:1",  "192.167.255.255:1", "192.169.0.0:1",
        "169.253.255.255:1", "169.255.0.0:1",
    }) |source| {
        const address = try Io.net.IpAddress.parseLiteral(source);
        try std.testing.expect(!exempt(address));
        var id = create(.{ .address = address, .random = @splat(0) });
        id[0] ^= 1;
        try std.testing.expectError(
            error.InvalidDhtNodeId,
            validate(.{ .address = address, .id = id }),
        );
    }
}

test "BEP42 identity: port and masked IPv4 bits do not change identity" {
    const first = try Io.net.IpAddress.parseLiteral("124.31.75.21:0");
    const second = try Io.net.IpAddress.parseLiteral("128.47.139.21:65535");
    const random: [20]u8 = @splat(0x5a);
    const id = create(.{ .address = first, .random = random });
    try std.testing.expectEqualSlices(u8, &id, &create(.{ .address = second, .random = random }));
}

test "BEP42 identity: fixed work fuzz validates generated IDs and rejects prefix mutations" {
    try std.testing.fuzz({}, fuzz_identity, .{});
}

fn fuzz_identity(_: void, smith: *std.testing.Smith) !void {
    var address: Io.net.IpAddress = undefined;
    if (smith.value(bool)) {
        address = .{ .ip4 = .{ .bytes = smith.value([4]u8), .port = smith.value(u16) } };
    } else {
        address = .{ .ip6 = .{ .bytes = smith.value([16]u8), .port = smith.value(u16) } };
    }
    const random = smith.value([20]u8);
    var id = create(.{ .address = address, .random = random });
    try validate(.{ .address = address, .id = id });
    try std.testing.expectEqualSlices(u8, random[3..], id[3..]);
    if (exempt(address)) return;
    const bit = smith.index(21);
    id[bit / 8] ^= @as(u8, 128) >> @as(u3, @intCast(bit % 8));
    try std.testing.expectError(
        error.InvalidDhtNodeId,
        validate(.{ .address = address, .id = id }),
    );
}

test "BEP42 identity: deterministic hostile corpus exercises ten thousand inputs" {
    var prng = std.Random.Xoshiro256.init(0x0042_030f_3fff_0064);
    var input: [64]u8 = undefined;
    for (0..10000) |_| {
        prng.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_identity({}, &smith);
    }
}

test "BEP42 identity: local IPv6 policy exempts loopback unique local and link local only" {
    for ([_][]const u8{
        "[::1]:1",
        "[fc00::]:1",
        "[fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff]:1",
        "[fe80::]:1",
        "[febf:ffff:ffff:ffff:ffff:ffff:ffff:ffff]:1",
    }) |source| {
        const address = try Io.net.IpAddress.parseLiteral(source);
        try std.testing.expect(exempt(address));
        try validate(.{ .address = address, .id = @splat(0) });
    }
    for ([_][]const u8{
        "[::]:1",
        "[::2]:1",
        "[fbff:ffff:ffff:ffff:ffff:ffff:ffff:ffff]:1",
        "[fe00::]:1",
        "[fe7f:ffff:ffff:ffff:ffff:ffff:ffff:ffff]:1",
        "[fec0::]:1",
        "[2001:4860:4860::8888]:1",
    }) |source| {
        const address = try Io.net.IpAddress.parseLiteral(source);
        try std.testing.expect(!exempt(address));
        var id = create(.{ .address = address, .random = @splat(0) });
        id[0] ^= 1;
        try std.testing.expectError(
            error.InvalidDhtNodeId,
            validate(.{ .address = address, .id = id }),
        );
    }
}
