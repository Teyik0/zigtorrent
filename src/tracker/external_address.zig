const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const udp = @import("udp.zig");

pub const voters_max = 16;
pub const vote_ttl_ms: i64 = 2 * 60 * 60 * 1000;

pub const Leader = struct { address: udp.ExternalIp, votes: u32, voters: u32 };

const Vote = struct {
    voter: u64 = 0,
    address: udp.ExternalIp = .{ .ipv4 = @splat(0) },
    observed_ms: i64 = 0,
    used: bool = false,

    fn live(self: Vote, now_ms: i64) bool {
        return self.used and now_ms -| self.observed_ms < vote_ttl_ms;
    }
};

pub fn host_key(host: []const u8) u64 {
    var hasher = std.hash.Wyhash.init(0);
    var trimmed = host;
    if (trimmed.len != 0 and trimmed[trimmed.len - 1] == '.') trimmed.len -= 1;
    for (trimmed) |byte| hasher.update(&.{std.ascii.toLower(byte)});
    return hasher.final();
}

pub fn validate(address: udp.ExternalIp) !void {
    const bytes: []const u8 = switch (address) {
        .ipv4 => |*value| value,
        .ipv6 => |*value| value,
    };
    if (std.mem.allEqual(u8, bytes, 0)) return error.InvalidExternalAddress;
    if (address == .ipv4 and (bytes[0] == 0 or bytes[0] >= 224)) {
        return error.InvalidExternalAddress;
    }
    if (address == .ipv6 and bytes[0] == 0xff) return error.InvalidExternalAddress;
}

fn same(first: udp.ExternalIp, second: udp.ExternalIp) bool {
    return switch (first) {
        .ipv4 => |value| second == .ipv4 and std.mem.eql(u8, &value, &second.ipv4),
        .ipv6 => |value| second == .ipv6 and std.mem.eql(u8, &value, &second.ipv6),
    };
}

pub const Tally = struct {
    ipv4: [voters_max]Vote = @splat(.{}),
    ipv6: [voters_max]Vote = @splat(.{}),

    pub fn record(self: *Tally, voter: u64, address: udp.ExternalIp, now_ms: i64) !void {
        try validate(address);
        const votes = switch (address) {
            .ipv4 => &self.ipv4,
            .ipv6 => &self.ipv6,
        };
        const slot = select_slot(votes, voter, now_ms);
        slot.* = .{ .voter = voter, .address = address, .observed_ms = now_ms, .used = true };
    }

    pub fn leader(self: *const Tally, family: udp.Family, now_ms: i64) ?Leader {
        const votes = switch (family) {
            .ipv4 => &self.ipv4,
            .ipv6 => &self.ipv6,
        };
        var voters: u32 = 0;
        var best: ?Leader = null;
        for (votes) |vote| {
            if (!vote.live(now_ms)) continue;
            voters += 1;
            var count: u32 = 0;
            for (votes) |other| {
                if (other.live(now_ms) and same(other.address, vote.address)) count += 1;
            }
            if (best == null or count > best.?.votes) {
                best = .{ .address = vote.address, .votes = count, .voters = 0 };
            }
        }
        var winner = best orelse return null;
        winner.voters = voters;
        if (winner.votes * 2 <= voters) return null;
        return winner;
    }
};

fn select_slot(votes: *[voters_max]Vote, voter: u64, now_ms: i64) *Vote {
    for (votes) |*vote| {
        if (vote.used and vote.voter == voter) return vote;
    }
    var oldest = &votes[0];
    for (votes) |*vote| {
        if (!vote.live(now_ms)) return vote;
        if (vote.observed_ms < oldest.observed_ms) oldest = vote;
    }
    return oldest;
}

pub const ExternalAddress = struct {
    mutex: Io.Mutex = .init,
    tally: Tally = .{},

    pub fn vote(self: *ExternalAddress, io: Io, host: []const u8, ip: udp.ExternalIp) !void {
        try validate(ip);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        try self.tally.record(host_key(host), ip, awake_ms(io));
    }

    pub fn leader(self: *ExternalAddress, io: Io, family: udp.Family) !?Leader {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        return self.tally.leader(family, awake_ms(io));
    }

    pub fn address(
        self: *ExternalAddress,
        io: Io,
        family: udp.Family,
        port: u16,
    ) !?Io.net.IpAddress {
        const winner = try self.leader(io, family) orelse return null;
        return switch (winner.address) {
            .ipv4 => |bytes| .{ .ip4 = .{ .bytes = bytes, .port = port } },
            .ipv6 => |bytes| .{ .ip6 = .{ .bytes = bytes, .port = port } },
        };
    }
};

fn awake_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

const first_ip: udp.ExternalIp = .{ .ipv4 = .{ 192, 0, 2, 1 } };
const second_ip: udp.ExternalIp = .{ .ipv4 = .{ 198, 51, 100, 7 } };

test "external address: strict majority of distinct trackers elects per family" {
    var tally: Tally = .{};
    try std.testing.expect(tally.leader(.ipv4, 0) == null);
    try tally.record(host_key("a.example"), first_ip, 0);
    try std.testing.expectEqual(@as(u32, 1), tally.leader(.ipv4, 0).?.votes);
    try tally.record(host_key("b.example"), second_ip, 0);
    try std.testing.expect(tally.leader(.ipv4, 0) == null);
    try tally.record(host_key("A.Example."), second_ip, 1);
    const winner = tally.leader(.ipv4, 1).?;
    try std.testing.expect(same(winner.address, second_ip));
    try std.testing.expectEqual(@as(u32, 2), winner.votes);
    try std.testing.expectEqual(@as(u32, 2), winner.voters);
    try std.testing.expect(tally.leader(.ipv6, 1) == null);
    const ipv6_bytes = [4]u8{ 0x20, 0x01, 0x0d, 0xb8 } ++ @as([12]u8, @splat(1));
    const ipv6: udp.ExternalIp = .{ .ipv6 = ipv6_bytes };
    try tally.record(host_key("a.example"), ipv6, 1);
    try std.testing.expect(same(tally.leader(.ipv6, 1).?.address, ipv6));
    try std.testing.expect(same(tally.leader(.ipv4, 1).?.address, second_ip));
}

test "external address: votes expire and capacity evicts the oldest voter" {
    var tally: Tally = .{};
    try tally.record(host_key("old.example"), first_ip, 0);
    try std.testing.expect(tally.leader(.ipv4, vote_ttl_ms - 1) != null);
    try std.testing.expect(tally.leader(.ipv4, vote_ttl_ms) == null);
    var text: [24]u8 = undefined;
    for (0..voters_max) |index| {
        const host = try std.fmt.bufPrint(&text, "t{d}.example", .{index});
        const address = if (index < voters_max / 2) first_ip else second_ip;
        try tally.record(host_key(host), address, @intCast(10 + index));
    }
    try std.testing.expect(tally.leader(.ipv4, 100) == null);
    try tally.record(host_key("late.example"), second_ip, 100);
    const winner = tally.leader(.ipv4, 100).?;
    try std.testing.expect(same(winner.address, second_ip));
    try std.testing.expectEqual(@as(u32, voters_max), winner.voters);
    try std.testing.expectEqual(@as(u32, voters_max / 2 + 1), winner.votes);
}

test "external address: unusable addresses are rejected before counting" {
    var tally: Tally = .{};
    for ([_]udp.ExternalIp{
        .{ .ipv4 = @splat(0) },
        .{ .ipv4 = .{ 0, 1, 2, 3 } },
        .{ .ipv4 = .{ 224, 0, 0, 1 } },
        .{ .ipv4 = @splat(255) },
        .{ .ipv6 = @splat(0) },
        .{ .ipv6 = [1]u8{0xff} ++ @as([15]u8, @splat(1)) },
    }) |address| {
        try std.testing.expectError(error.InvalidExternalAddress, tally.record(1, address, 0));
    }
    try std.testing.expect(tally.leader(.ipv4, 0) == null);
    try std.testing.expect(tally.leader(.ipv6, 0) == null);
}

test "external address: shared ballot exposes socket addresses for DHT consumers" {
    const io = testing_io;
    var shared: ExternalAddress = .{};
    try std.testing.expect((try shared.address(io, .ipv4, 6881)) == null);
    try shared.vote(io, "tracker.example", first_ip);
    const address = (try shared.address(io, .ipv4, 6881)).?;
    try std.testing.expectEqualSlices(u8, &first_ip.ipv4, &address.ip4.bytes);
    try std.testing.expectEqual(@as(u16, 6881), address.getPort());
    try std.testing.expectError(
        error.InvalidExternalAddress,
        shared.vote(io, "tracker.example", .{ .ipv4 = @splat(0) }),
    );
}
