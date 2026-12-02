const std = @import("std");
const Io = std.Io;
const message = @import("message.zig");

pub const nodes_max = 64;
pub const peers_max = 64;
pub const queries_in_flight_max = 3;
pub const Record = struct {
    address: Io.net.IpAddress,
    id: ?[20]u8,
    status: enum { queued, active, done, failed } = .queued,
    transaction: [4]u8 = undefined,
    deadline_ms: i64 = 0,
    attempts: u8 = 0,
};
pub const Timing = struct { now_ms: i64, timeout_ms: u32, transaction_seed: u32 };

pub const Candidates = struct {
    records: [nodes_max]Record = undefined,
    peers: [peers_max]Io.net.IpAddress = undefined,
    len: u8 = 0,
    peers_len: u8 = 0,
    active: u8 = 0,
    sequence: u32 = 0,
    branching: u8 = 0,

    pub fn add(self: *Candidates, address: Io.net.IpAddress, id: ?[20]u8) !void {
        try message.validate_address(address);
        for (self.records[0..self.len]) |record| {
            if (record.address.eql(&address)) return;
            if (id) |value| if (record.id) |previous| {
                if (std.mem.eql(u8, &value, &previous)) return;
            };
        }
        if (self.len == nodes_max) return error.TooManyDhtNodes;
        self.records[self.len] = .{ .address = address, .id = id };
        self.len += 1;
    }

    pub fn admit(
        self: *Candidates,
        contact: message.Contact,
        target: [20]u8,
    ) !?u8 {
        try message.validate_address(contact.address);
        for (self.records[0..self.len]) |record| {
            if (record.address.eql(&contact.address)) return null;
            if (record.id) |previous| {
                if (std.mem.eql(u8, &contact.id, &previous)) return null;
            }
        }
        if (self.len < nodes_max) {
            self.records[self.len] = .{ .address = contact.address, .id = contact.id };
            self.len += 1;
            return self.len - 1;
        }
        var victim: ?u8 = null;
        for (self.records[0..self.len], 0..) |record, index| {
            if (record.status != .queued or record.attempts != 0 or record.id == null) continue;
            if (victim) |previous| {
                if (!closer(self.records[previous].id, record.id, target)) continue;
            }
            victim = @intCast(index);
        }
        const index = victim orelse return null;
        if (!closer(contact.id, self.records[index].id, target)) return null;
        self.records[index] = .{ .address = contact.address, .id = contact.id };
        return index;
    }

    pub fn requeue(self: *Candidates, index: u8) void {
        std.debug.assert(index < self.len);
        std.debug.assert(self.records[index].status == .active);
        self.records[index].status = .queued;
        self.active -= 1;
    }

    pub fn add_peer(self: *Candidates, address: Io.net.IpAddress) !void {
        try message.validate_address(address);
        for (self.peers[0..self.peers_len]) |previous| {
            if (previous.eql(&address)) return;
        }
        if (self.peers_len == peers_max) return error.TooManyDhtPeers;
        self.peers[self.peers_len] = address;
        self.peers_len += 1;
    }

    fn in_flight_max(self: *const Candidates) u8 {
        return if (self.branching == 0) queries_in_flight_max else self.branching;
    }

    pub fn take(self: *Candidates, target: [20]u8, timing: Timing) !?u8 {
        if (self.active >= self.in_flight_max()) return null;
        var selected: ?u8 = null;
        for (self.records[0..self.len], 0..) |record, index| {
            if (record.status != .queued) continue;
            if (selected) |previous| {
                if (!closer(record.id, self.records[previous].id, target)) continue;
            }
            selected = @intCast(index);
        }
        const index = selected orelse return null;
        const finish_ms = std.math.add(i64, timing.now_ms, timing.timeout_ms) catch
            return error.TimerOverflow;
        const record = &self.records[index];
        record.status = .active;
        record.deadline_ms = finish_ms;
        record.attempts +|= 1;
        std.mem.writeInt(u32, &record.transaction, timing.transaction_seed ^ self.sequence, .big);
        self.sequence += 1;
        self.active += 1;
        return index;
    }

    pub fn finish(self: *Candidates, index: u8, success: bool) void {
        std.debug.assert(index < self.len);
        std.debug.assert(self.records[index].status == .active);
        self.records[index].status = if (success) .done else .failed;
        self.active -= 1;
    }

    pub fn expire(self: *Candidates, now_ms: i64) void {
        for (self.records[0..self.len], 0..) |record, index| {
            if (record.status == .active and now_ms >= record.deadline_ms) {
                self.finish(@intCast(index), false);
            }
        }
    }

    pub fn matches(
        self: *const Candidates,
        address: Io.net.IpAddress,
        transaction: []const u8,
    ) ?u8 {
        for (self.records[0..self.len], 0..) |record, index| {
            if (record.status == .active and record.address.eql(&address) and
                std.mem.eql(u8, &record.transaction, transaction)) return @intCast(index);
        }
        return null;
    }

    pub fn expected_source(self: *const Candidates, address: Io.net.IpAddress) bool {
        for (self.records[0..self.len]) |record| {
            if (record.status == .active and record.address.eql(&address)) return true;
        }
        return false;
    }

    pub fn next_deadline(self: *const Candidates, global_ms: i64) i64 {
        var finish_ms = global_ms;
        for (self.records[0..self.len]) |record| {
            if (record.status == .active) finish_ms = @min(finish_ms, record.deadline_ms);
        }
        return finish_ms;
    }
};

pub fn closer(left: ?[20]u8, right: ?[20]u8, target: [20]u8) bool {
    const a = left orelse return true;
    const b = right orelse return false;
    for (a, b, target) |a_byte, b_byte, target_byte| {
        const a_distance = a_byte ^ target_byte;
        const b_distance = b_byte ^ target_byte;
        if (a_distance != b_distance) return a_distance < b_distance;
    }
    return false;
}

test "DHT candidates: virtual clock bounds three concurrent queries and exact matching" {
    var candidates: Candidates = .{};
    for (0..4) |index| {
        var id: [20]u8 = @splat(0);
        id[19] = @intCast(4 - index);
        try candidates.add(.{ .ip4 = .loopback(@intCast(1000 + index)) }, id);
    }
    const timing = Timing{ .now_ms = 100, .timeout_ms = 1000, .transaction_seed = 123 };
    const first = (try candidates.take(@splat(0), timing)).?;
    try std.testing.expectEqual(@as(u8, 3), first);
    _ = try candidates.take(@splat(0), timing);
    _ = try candidates.take(@splat(0), timing);
    try std.testing.expect((try candidates.take(@splat(0), timing)) == null);
    try std.testing.expectEqual(@as(u8, 3), candidates.active);
    const record = candidates.records[first];
    try std.testing.expectEqual(
        first,
        candidates.matches(record.address, &record.transaction).?,
    );
    try std.testing.expect(candidates.matches(record.address, "bad!") == null);
    const wrong_address: Io.net.IpAddress = .{ .ip4 = .loopback(9999) };
    try std.testing.expect(candidates.matches(wrong_address, &record.transaction) == null);
    candidates.expire(1099);
    try std.testing.expectEqual(@as(u8, 3), candidates.active);
    candidates.expire(1100);
    try std.testing.expectEqual(@as(u8, 0), candidates.active);
    try std.testing.expectEqual(@as(u8, 0), (try candidates.take(@splat(0), timing)).?);
    try std.testing.expectEqual(@as(u32, 4), candidates.sequence);
}

test "DHT candidates: address and identity deduplication preserve finite admission" {
    var candidates: Candidates = .{};
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1000) };
    try candidates.add(address, @splat(1));
    try candidates.add(address, @splat(2));
    try candidates.add(.{ .ip4 = .loopback(1001) }, @splat(1));
    try std.testing.expectEqual(@as(u8, 1), candidates.len);
    for (1..nodes_max) |index| {
        var id: [20]u8 = @splat(0);
        id[0] = @intCast(index + 1);
        try candidates.add(.{ .ip4 = .loopback(@intCast(1000 + index)) }, id);
    }
    try std.testing.expectError(error.TooManyDhtNodes, candidates.add(
        .{ .ip4 = .loopback(9999) },
        null,
    ));
    for (0..peers_max) |index| {
        try candidates.add_peer(.{ .ip4 = .loopback(@intCast(2000 + index)) });
    }
    try candidates.add_peer(.{ .ip4 = .loopback(2000) });
    try std.testing.expectError(error.TooManyDhtPeers, candidates.add_peer(
        .{ .ip4 = .loopback(9999) },
    ));
}

test "DHT candidates: fuzz deterministic expiry response and refill schedules" {
    try std.testing.fuzz({}, fuzz_candidates, .{});
}

fn fuzz_candidates(_: void, smith: *std.testing.Smith) !void {
    var candidates: Candidates = .{};
    for (0..nodes_max) |index| {
        var id: [20]u8 = @splat(0);
        id[19] = @intCast(index);
        try candidates.add(.{ .ip4 = .loopback(@intCast(index + 1)) }, id);
    }
    var now: i64 = 0;
    for (0..256) |_| {
        now += @intCast(smith.index(100));
        candidates.expire(now);
        if (smith.index(2) == 0) {
            _ = try candidates.take(@splat(0), .{
                .now_ms = now,
                .timeout_ms = 200,
                .transaction_seed = 123,
            });
        } else {
            for (candidates.records[0..candidates.len], 0..) |record, index| {
                if (record.status != .active) continue;
                candidates.finish(@intCast(index), true);
                break;
            }
        }
        var active: usize = 0;
        for (candidates.records[0..candidates.len]) |record| {
            if (record.status == .active) active += 1;
        }
        try std.testing.expectEqual(active, candidates.active);
        try std.testing.expect(active <= queries_in_flight_max);
        try std.testing.expect(candidates.sequence <= nodes_max);
    }
}

test "DHT candidates: full admission evicts only farther unsent records and requeue is exact" {
    var candidates: Candidates = .{};
    for (0..nodes_max) |index| {
        var id: [20]u8 = @splat(0);
        id[0] = @intCast(index + 2);
        try candidates.add(.{ .ip4 = .loopback(@intCast(1000 + index)) }, id);
    }
    const timing = Timing{ .now_ms = 0, .timeout_ms = 1000, .transaction_seed = 1 };
    const sent = (try candidates.take(@splat(0), timing)).?;
    var close: [20]u8 = @splat(0);
    close[0] = 1;
    const replaced = (try candidates.admit(.{
        .id = close,
        .address = .{ .ip4 = .loopback(3000) },
    }, @splat(0))).?;
    try std.testing.expectEqual(@as(u8, nodes_max - 1), replaced);
    try std.testing.expect(candidates.records[replaced].address.eql(&.{ .ip4 = .loopback(3000) }));
    var far: [20]u8 = @splat(0xff);
    far[19] = 0;
    try std.testing.expect(try candidates.admit(.{
        .id = far,
        .address = .{ .ip4 = .loopback(3001) },
    }, @splat(0)) == null);
    try std.testing.expect(try candidates.admit(.{
        .id = close,
        .address = .{ .ip4 = .loopback(3002) },
    }, @splat(0)) == null);
    candidates.requeue(sent);
    try std.testing.expectEqual(@as(u8, 0), candidates.active);
    try std.testing.expectEqual(.queued, candidates.records[sent].status);
    try std.testing.expectEqual(@as(u8, 1), candidates.records[sent].attempts);
}

test "DHT candidates: an explicit branching bounds queries and the zero default needs no write" {
    var candidates: Candidates = .{ .branching = 1 };
    try candidates.add(.{ .ip4 = .loopback(1000) }, @splat(1));
    try candidates.add(.{ .ip4 = .loopback(1001) }, @splat(2));
    const timing = Timing{ .now_ms = 0, .timeout_ms = 1000, .transaction_seed = 7 };
    try std.testing.expect((try candidates.take(@splat(0), timing)) != null);
    try std.testing.expect((try candidates.take(@splat(0), timing)) == null);
    const defaults: Candidates = .{};
    try std.testing.expectEqual(@as(u8, 0), defaults.branching);
}
