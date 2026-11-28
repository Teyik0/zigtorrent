const std = @import("std");
const Io = std.Io;

pub fn validate_peer(address: Io.net.IpAddress) !void {
    if (address.getPort() == 0) return error.InvalidPort;
    try validate_scope(address);
    if (!unicast(address, false)) return error.UnsupportedPeerAddress;
}

pub fn validate_listen(address: Io.net.IpAddress) !void {
    try validate_scope(address);
    if (!unicast(address, true)) return error.InvalidListenAddress;
}

pub fn source_valid(address: Io.net.IpAddress) bool {
    validate_peer(address) catch return false;
    return true;
}

pub fn same_family(first: Io.net.IpAddress, second: Io.net.IpAddress) bool {
    return std.meta.activeTag(first) == std.meta.activeTag(second);
}

fn validate_scope(address: Io.net.IpAddress) !void {
    if (address != .ip6) return;
    const bytes = address.ip6.bytes;
    if (address.ip6.interface.index != 0 or (bytes[0] == 0xfe and bytes[1] & 0xc0 == 0x80))
        return error.ScopedAddressUnsupported;
}

fn unicast(address: Io.net.IpAddress, allow_unspecified: bool) bool {
    return switch (address) {
        .ip4 => |value| (allow_unspecified and std.mem.allEqual(u8, &value.bytes, 0)) or
            (value.bytes[0] != 0 and value.bytes[0] < 224),
        .ip6 => |value| value.bytes[0] != 0xff and !mapped(value.bytes) and
            (allow_unspecified or !std.mem.allEqual(u8, &value.bytes, 0)),
    };
}

fn mapped(bytes: [16]u8) bool {
    return std.mem.allEqual(u8, bytes[0..10], 0) and bytes[10] == 0xff and bytes[11] == 0xff;
}

test "uTP address: peers accept IPv4 and unscoped IPv6 unicast only" {
    for ([_][]const u8{
        "127.0.0.1:1", "192.0.2.7:6881", "[::1]:6881", "[2001:db8::7]:6881", "[fd12::7]:1",
    }) |text| try validate_peer(try Io.net.IpAddress.parseLiteral(text));
    for ([_][]const u8{
        "0.0.0.0:1", "0.1.2.3:1",   "224.0.0.1:1",          "255.255.255.255:1",
        "[::]:1",    "[ff02::1]:1", "[::ffff:127.0.0.1]:1",
    }) |text| {
        const address = try Io.net.IpAddress.parseLiteral(text);
        try std.testing.expectError(error.UnsupportedPeerAddress, validate_peer(address));
        try std.testing.expect(!source_valid(address));
    }
    try std.testing.expectError(error.InvalidPort, validate_peer(.{ .ip6 = .loopback(0) }));
}

test "uTP address: listening permits wildcard and ephemeral ports without mapped or multicast" {
    for ([_][]const u8{ "0.0.0.0:0", "[::]:0", "127.0.0.1:0", "[::1]:0", "[fd12::7]:0" }) |text| {
        try validate_listen(try Io.net.IpAddress.parseLiteral(text));
    }
    const invalid = [_][]const u8{
        "224.0.0.1:0",
        "255.255.255.255:0",
        "[ff02::1]:0",
        "[::ffff:0.0.0.0]:0",
    };
    for (invalid) |text| {
        try std.testing.expectError(error.InvalidListenAddress, validate_listen(
            try Io.net.IpAddress.parseLiteral(text),
        ));
    }
}

test "uTP address: scopes and link local addresses reject before equality can alias them" {
    for ([_][]const u8{ "[fe80::1]:1", "[febf::1]:1" }) |text| {
        const address = try Io.net.IpAddress.parseLiteral(text);
        try std.testing.expectError(error.ScopedAddressUnsupported, validate_peer(address));
        try std.testing.expectError(error.ScopedAddressUnsupported, validate_listen(address));
    }
    var first: Io.net.IpAddress = .{ .ip6 = .loopback(1) };
    var second = first;
    first.ip6.interface.index = 1;
    second.ip6.interface.index = 2;
    try std.testing.expect(first.eql(&second));
    try std.testing.expectError(error.ScopedAddressUnsupported, validate_peer(first));
    try std.testing.expectError(error.ScopedAddressUnsupported, validate_listen(second));
    try std.testing.expect(!same_family(first, .{ .ip4 = .loopback(1) }));
}
