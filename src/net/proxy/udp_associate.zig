const std = @import("std");
const socks5 = @import("socks5.zig");
pub const Packet = struct { destination: socks5.Endpoint, payload: []const u8 };
pub const Association = struct {
    relay: socks5.Endpoint,
    active: bool = true,

    pub fn init(relay: socks5.Endpoint) !Association {
        try validate_relay(relay);
        return .{ .relay = relay };
    }

    pub fn receive_from(self: Association, source: socks5.Endpoint, expected: socks5.Endpoint, bytes: []const u8) !Packet {
        const packet = try self.receive(source, bytes);
        if (!equal(packet.destination, expected)) return error.UnexpectedDestination;
        return packet;
    }

    pub fn close(self: *Association) void {
        self.active = false;
    }

    pub fn receive(self: Association, source: socks5.Endpoint, bytes: []const u8) !Packet {
        if (!self.active) return error.AssociationClosed;
        try validate_relay(self.relay);
        if (!equal(self.relay, source)) return error.UnexpectedRelay;
        if (bytes.len < 3) return error.Truncated;
        if (bytes[0] != 0 or bytes[1] != 0) return error.InvalidReserved;
        if (bytes[2] != 0) return error.FragmentUnsupported;
        const parsed = try socks5.decode_address(bytes[3..]);
        return .{ .destination = parsed.endpoint, .payload = bytes[3 + parsed.consumed ..] };
    }
};

pub fn equal(left: socks5.Endpoint, right: socks5.Endpoint) bool {
    if (left.port != right.port or std.meta.activeTag(left.address) !=
        std.meta.activeTag(right.address)) return false;
    return switch (left.address) {
        .ipv4 => |value| std.mem.eql(u8, &value, &right.address.ipv4),
        .ipv6 => |value| std.mem.eql(u8, &value, &right.address.ipv6),
        .hostname => |value| std.mem.eql(u8, value, right.address.hostname),
    };
}

pub fn encode(buffer: []u8, packet: Packet) ![]const u8 {
    if (buffer.len < 3) return error.BufferTooSmall;
    const address = try socks5.encode_address(buffer[3..], packet.destination);
    const length = 3 + address.len + packet.payload.len;
    if (length > buffer.len or length > 65507) return error.BufferTooSmall;
    @memset(buffer[0..3], 0);
    @memcpy(buffer[3 + address.len ..][0..packet.payload.len], packet.payload);
    return buffer[0..length];
}

test "UDP relay source pin and control lifecycle" {
    const endpoint: socks5.Endpoint = .{ .address = .{ .ipv4 = .{ 127, 0, 0, 1 } }, .port = 9000 };
    var association: Association = .{ .relay = endpoint };
    var buffer: [128]u8 = undefined;
    const bytes = try encode(&buffer, .{ .destination = endpoint, .payload = "data" });
    try std.testing.expectEqualStrings("data", (try association.receive(endpoint, bytes)).payload);
    var wrong = endpoint;
    wrong.port += 1;
    try std.testing.expectError(error.UnexpectedRelay, association.receive(wrong, bytes));
    association.close();
    try std.testing.expectError(error.AssociationClosed, association.receive(endpoint, bytes));
}

pub fn validate_relay(relay: socks5.Endpoint) !void {
    if (relay.port == 0) return error.InvalidPort;
    switch (relay.address) {
        .hostname => return error.RelayAddressRequiresResolution,
        .ipv4 => |address| {
            if (address[0] == 0 or address[0] >= 224) return error.InvalidRelay;
        },
        .ipv6 => |address| {
            if (std.mem.allEqual(u8, &address, 0) or address[0] == 255)
                return error.InvalidRelay;
        },
    }
}

test "UDP relay rejects wildcard relay and unrelated datagram target" {
    try std.testing.expectError(error.InvalidRelay, Association.init(.{
        .address = .{ .ipv4 = .{ 0, 0, 0, 0 } },
        .port = 1000,
    }));
    const endpoint: socks5.Endpoint = .{
        .address = .{ .ipv4 = .{ 127, 0, 0, 1 } },
        .port = 9000,
    };
    const association = try Association.init(endpoint);
    var buffer: [128]u8 = undefined;
    const bytes = try encode(&buffer, .{ .destination = endpoint, .payload = "test" });
    var wrong = endpoint;
    wrong.port = 9001;
    try std.testing.expectError(error.UnexpectedDestination, association.receive_from(endpoint, wrong, bytes));
    buffer[2] = 1;
    try std.testing.expectError(error.FragmentUnsupported, association.receive(endpoint, bytes));
}
