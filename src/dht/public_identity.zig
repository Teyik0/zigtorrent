const std = @import("std");
const Io = std.Io;
const public = @import("bootstrap.zig");

pub const lifetime_ms = 300000;
pub const votes_min = 3;
const Vote = struct { observer: Io.net.IpAddress, address: Io.net.IpAddress };
pub const Evidence = struct {
    votes: [8]Vote = undefined,
    count: u8 = 0,
    expires_ms: u64 = 0,

    pub fn observe(
        self: *Evidence,
        observer: Io.net.IpAddress,
        address: Io.net.IpAddress,
        now_ms: u64,
    ) ?Io.net.IpAddress {
        public.validate_public(observer) catch return null;
        public.validate_public(address) catch return null;
        if ((observer == .ip6) != (address == .ip6)) return null;
        if (now_ms >= self.expires_ms) {
            self.count = 0;
            self.expires_ms = now_ms +| lifetime_ms;
        }
        for (self.votes[0..self.count]) |vote| {
            if (same_network(vote.observer, observer)) return null;
        }
        if (self.count == self.votes.len) return null;
        var normalized = address;
        normalized.setPort(1);
        self.votes[self.count] = .{ .observer = observer, .address = normalized };
        self.count += 1;
        var matches: u8 = 0;
        for (self.votes[0..self.count]) |vote| {
            if (vote.address.eql(&normalized)) matches += 1;
        }
        const majority = @as(u16, matches) * 2 > self.count;
        return if (matches >= votes_min and majority) normalized else null;
    }
};

fn same_network(a: Io.net.IpAddress, b: Io.net.IpAddress) bool {
    return switch (a) {
        .ip4 => |value| b == .ip4 and std.mem.eql(u8, value.bytes[0..3], b.ip4.bytes[0..3]),
        .ip6 => |value| b == .ip6 and std.mem.eql(u8, value.bytes[0..6], b.ip6.bytes[0..6]),
    };
}

test "DHT identity evidence bounds votes and rejects one observer subnet port churn" {
    var evidence: Evidence = .{};
    const address = try Io.net.IpAddress.parseLiteral("8.8.8.8:50");
    for (1..255) |last| {
        const observer: Io.net.IpAddress = .{ .ip4 = .{
            .bytes = .{ 9, 1, 1, @intCast(last) },
            .port = @intCast(last),
        } };
        try std.testing.expect(evidence.observe(observer, address, 1) == null);
    }
    try std.testing.expectEqual(@as(u8, 1), evidence.count);
    try std.testing.expect(evidence.observe(
        try Io.net.IpAddress.parseLiteral("11.2.3.4:1"),
        address,
        2,
    ) == null);
    const accepted = evidence.observe(
        try Io.net.IpAddress.parseLiteral("12.2.3.4:1"),
        address,
        3,
    ) orelse return error.MissingConsensus;
    try std.testing.expectEqual(@as(u16, 1), accepted.getPort());
    try std.testing.expect(evidence.observe(
        try Io.net.IpAddress.parseLiteral("13.2.3.4:1"),
        address,
        lifetime_ms + 1,
    ) == null);
    try std.testing.expectEqual(@as(u8, 1), evidence.count);
}

test "DHT identity evidence needs a strict majority so a minority cannot flip the address" {
    var evidence: Evidence = .{};
    const honest = try Io.net.IpAddress.parseLiteral("8.8.8.8:50");
    const forged = try Io.net.IpAddress.parseLiteral("9.9.9.9:50");
    for ([_][]const u8{ "11.0.0.1:1", "12.0.0.1:1" }) |text| {
        try std.testing.expect(evidence.observe(try .parseLiteral(text), honest, 1) == null);
    }
    try std.testing.expect(evidence.observe(try .parseLiteral("13.0.0.1:1"), honest, 1) != null);
    for ([_][]const u8{ "21.0.0.1:1", "22.0.0.1:1", "23.0.0.1:1" }) |text| {
        try std.testing.expect(evidence.observe(try .parseLiteral(text), forged, 2) == null);
    }
    try std.testing.expect(evidence.observe(try .parseLiteral("14.0.0.1:1"), honest, 3) != null);
}
