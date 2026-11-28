const std = @import("std");
const Io = std.Io;

const Crc32c = std.hash.crc.@"CRC-32/ISCSI";

pub const candidates_max = 1024;

pub const Error = error{ AddressFamilyMismatch, TooManyCandidates };

pub fn priority(local: Io.net.IpAddress, remote: Io.net.IpAddress) Error!u32 {
    return switch (local) {
        .ip4 => |local_v4| switch (remote) {
            .ip4 => |remote_v4| priority_bytes(4, .{
                .local = local_v4.bytes,
                .remote = remote_v4.bytes,
                .local_port = local_v4.port,
                .remote_port = remote_v4.port,
            }),
            .ip6 => error.AddressFamilyMismatch,
        },
        .ip6 => |local_v6| switch (remote) {
            .ip6 => |remote_v6| priority_bytes(16, .{
                .local = local_v6.bytes,
                .remote = remote_v6.bytes,
                .local_port = local_v6.port,
                .remote_port = remote_v6.port,
            }),
            .ip4 => error.AddressFamilyMismatch,
        },
    };
}

fn Pair(comptime bytes_len: usize) type {
    return struct {
        local: [bytes_len]u8,
        remote: [bytes_len]u8,
        local_port: u16,
        remote_port: u16,
    };
}

fn priority_bytes(comptime bytes_len: usize, pair: Pair(bytes_len)) u32 {
    if (std.mem.eql(u8, &pair.local, &pair.remote)) {
        return priority_ports(pair.local_port, pair.remote_port);
    }
    const full_bytes_len = mask_full_bytes_len(bytes_len, shared_prefix_bytes_len(
        &pair.local,
        &pair.remote,
    ));
    var first = pair.local;
    var second = pair.remote;
    apply_mask(&first, full_bytes_len);
    apply_mask(&second, full_bytes_len);
    if (std.mem.order(u8, &second, &first) == .lt) std.mem.swap([bytes_len]u8, &first, &second);
    var crc = Crc32c.init();
    crc.update(&first);
    crc.update(&second);
    return crc.final();
}

fn priority_ports(port_a: u16, port_b: u16) u32 {
    var buffer: [4]u8 = undefined;
    std.mem.writeInt(u16, buffer[0..2], @min(port_a, port_b), .big);
    std.mem.writeInt(u16, buffer[2..4], @max(port_a, port_b), .big);
    return Crc32c.hash(&buffer);
}

fn shared_prefix_bytes_len(a: []const u8, b: []const u8) usize {
    std.debug.assert(a.len == b.len);
    return std.mem.indexOfDiff(u8, a, b) orelse a.len;
}

fn mask_full_bytes_len(bytes_len: usize, shared_bytes_len: usize) usize {
    const full_bytes_base: usize = if (bytes_len == 4) 2 else 6;
    return @max(full_bytes_base, @min(bytes_len, shared_bytes_len + 1));
}

fn apply_mask(bytes: []u8, full_bytes_len: usize) void {
    for (bytes[full_bytes_len..]) |*byte| byte.* &= 0x55;
}

pub fn sort_by_priority_descending(
    local: Io.net.IpAddress,
    candidates: []Io.net.IpAddress,
) Error!void {
    if (candidates.len > candidates_max) return error.TooManyCandidates;
    var priorities: [candidates_max]u32 = undefined;
    for (candidates, 0..) |candidate, index| priorities[index] = try priority(local, candidate);
    for (1..candidates.len) |start| {
        var index = start;
        while (index > 0 and priorities[index - 1] < priorities[index]) : (index -= 1) {
            std.mem.swap(u32, &priorities[index - 1], &priorities[index]);
            std.mem.swap(Io.net.IpAddress, &candidates[index - 1], &candidates[index]);
        }
    }
}

pub fn eviction_index(local: Io.net.IpAddress, connected: []const Io.net.IpAddress) Error!?usize {
    if (connected.len > candidates_max) return error.TooManyCandidates;
    var lowest_index: ?usize = null;
    var lowest_priority: u32 = 0;
    for (connected, 0..) |address, index| {
        const value = try priority(local, address);
        if (lowest_index == null or value < lowest_priority) {
            lowest_index = index;
            lowest_priority = value;
        }
    }
    return lowest_index;
}

pub fn should_replace(
    local: Io.net.IpAddress,
    connected: Io.net.IpAddress,
    candidate: Io.net.IpAddress,
) Error!bool {
    return try priority(local, candidate) > try priority(local, connected);
}

fn v4(text: []const u8, port: u16) !Io.net.IpAddress {
    var address = try Io.net.IpAddress.parseLiteral(text);
    address.setPort(port);
    return address;
}

test "peer priority: BEP 40 IPv4 test vectors" {
    const client = try v4("123.213.32.10", 6881);
    const far = try v4("98.76.54.32", 1);
    try std.testing.expectEqual(@as(u32, 0xec2d7224), try priority(client, far));
    try std.testing.expectEqual(
        @as(u32, 0x99568189),
        try priority(client, try v4("123.213.32.234", 1)),
    );
    var input: [8]u8 = .{ 0x62, 0x4c, 0x14, 0x00, 0x7b, 0xd5, 0x00, 0x00 };
    try std.testing.expectEqual(@as(u32, 0xec2d7224), Crc32c.hash(&input));
    input = .{ 0x7b, 0xd5, 0x20, 0x0a, 0x7b, 0xd5, 0x20, 0xea };
    try std.testing.expectEqual(@as(u32, 0x99568189), Crc32c.hash(&input));
}

test "peer priority: symmetric and same /16 uses partial mask" {
    const a = try v4("10.20.30.40", 1);
    const b = try v4("10.20.99.41", 2);
    try std.testing.expectEqual(try priority(a, b), try priority(b, a));
    var input: [8]u8 = .{ 10, 20, 30, 40 & 0x55, 10, 20, 99, 41 & 0x55 };
    try std.testing.expectEqual(Crc32c.hash(&input), try priority(a, b));
    const c = try v4("10.21.30.40", 3);
    input = .{ 10, 20, 30 & 0x55, 40 & 0x55, 10, 21, 30 & 0x55, 40 & 0x55 };
    try std.testing.expectEqual(Crc32c.hash(&input), try priority(a, c));
}

test "peer priority: equal addresses hash sorted big endian ports" {
    const a = try v4("1.2.3.4", 6882);
    const b = try v4("1.2.3.4", 6881);
    const expected = Crc32c.hash(&[_]u8{ 0x1a, 0xe1, 0x1a, 0xe2 });
    try std.testing.expectEqual(expected, try priority(a, b));
    try std.testing.expectEqual(expected, try priority(b, a));
}

test "peer priority: IPv6 masks follow /48 and /56 rules and reject mixed families" {
    const a = try Io.net.IpAddress.parseLiteral("[2001:db8:1:2::1]:1");
    const far = try Io.net.IpAddress.parseLiteral("[2001:db9:1:2::1]:1");
    const near48 = try Io.net.IpAddress.parseLiteral("[2001:db8:1:ff::7]:1");
    const near56 = try Io.net.IpAddress.parseLiteral("[2001:db8:1:3::7]:1");
    var masked_a = a.ip6.bytes;
    var masked_b = far.ip6.bytes;
    apply_mask(&masked_a, 6);
    apply_mask(&masked_b, 6);
    var crc = Crc32c.init();
    crc.update(&masked_a);
    crc.update(&masked_b);
    try std.testing.expectEqual(crc.final(), try priority(a, far));
    try std.testing.expectEqual(@as(usize, 7), mask_full_bytes_len(16, 6));
    try std.testing.expectEqual(@as(usize, 8), mask_full_bytes_len(16, 7));
    try std.testing.expectEqual(try priority(near48, a), try priority(a, near48));
    try std.testing.expect(try priority(a, near48) != try priority(a, near56));
    try std.testing.expectError(error.AddressFamilyMismatch, priority(a, try v4("1.2.3.4", 1)));
}

test "peer priority: candidate ordering and eviction pick extremes" {
    const client = try v4("123.213.32.10", 6881);
    var candidates = [_]Io.net.IpAddress{
        try v4("98.76.54.32", 1), try v4("123.213.32.234", 1),
        try v4("8.8.8.8", 1),     try v4("1.1.1.1", 1),
    };
    try sort_by_priority_descending(client, &candidates);
    for (1..candidates.len) |index| {
        try std.testing.expect(try priority(client, candidates[index - 1]) >=
            try priority(client, candidates[index]));
    }
    const victim = (try eviction_index(client, &candidates)).?;
    try std.testing.expectEqual(candidates.len - 1, victim);
    try std.testing.expect(try should_replace(client, candidates[victim], candidates[0]));
    try std.testing.expectEqual(@as(?usize, null), try eviction_index(client, &.{}));
}
