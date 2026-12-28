const std = @import("std");
const candidates = @import("candidates.zig");
const lookup = @import("lookup.zig");
const Resend = @import("resend.zig").Resend;

pub const nodes_max = 8;
pub const Job = struct {
    record: u8,
    state: enum { queued, active, done, failed } = .queued,
    transaction: [4]u8,
    deadline_ms: i64 = 0,
    resend: Resend = .start(0),
};

pub const Jobs = struct {
    entries: [nodes_max]Job = undefined,
    len: u8 = 0,
    active: u8 = 0,

    pub fn init(
        records: *const candidates.Candidates,
        tokens: *const [lookup.nodes_max]lookup.Token,
        target: [20]u8,
    ) Jobs {
        var result: Jobs = .{};
        for (records.records[0..records.len], 0..) |record, index| {
            if (record.status != .done or record.id == null or !tokens[index].valid) continue;
            var position: usize = 0;
            while (position < result.len) : (position += 1) {
                const other = records.records[result.entries[position].record].id.?;
                if (closer(record.id.?, other, target)) break;
            }
            if (position == nodes_max) continue;
            var end = @min(result.len, nodes_max - 1);
            while (end > position) : (end -= 1) result.entries[end] = result.entries[end - 1];
            var transaction = record.transaction;
            transaction[0] ^= 0x80;
            result.entries[position] = .{ .record = @intCast(index), .transaction = transaction };
            result.len = @min(result.len + 1, nodes_max);
        }
        return result;
    }

    pub fn take(self: *Jobs, finish_ms: i64) ?u8 {
        if (self.active == lookup.queries_in_flight_max) return null;
        for (self.entries[0..self.len], 0..) |*job, index| {
            if (job.state != .queued) continue;
            job.state = .active;
            job.deadline_ms = finish_ms;
            self.active += 1;
            return @intCast(index);
        }
        return null;
    }

    pub fn finish(self: *Jobs, index: u8, successful: bool) void {
        std.debug.assert(index < self.len and self.entries[index].state == .active);
        self.entries[index].state = if (successful) .done else .failed;
        self.active -= 1;
    }

    pub fn expire(self: *Jobs, now_ms: i64) u8 {
        var count: u8 = 0;
        for (self.entries[0..self.len], 0..) |job, index| {
            if (job.state != .active or now_ms < job.deadline_ms) continue;
            self.finish(@intCast(index), false);
            count += 1;
        }
        return count;
    }

    pub fn next_deadline(self: *const Jobs, global_ms: i64) i64 {
        var result = global_ms;
        for (self.entries[0..self.len]) |job| {
            if (job.state == .active) result = @min(result, job.deadline_ms);
        }
        return result;
    }

    pub fn next_resend(self: *const Jobs, global_ms: i64) i64 {
        var result = global_ms;
        for (self.entries[0..self.len]) |job| {
            if (job.state == .active) result = @min(result, job.resend.next_ms);
        }
        return result;
    }

    pub fn matches(self: *const Jobs, transaction: []const u8) ?u8 {
        for (self.entries[0..self.len], 0..) |job, index| {
            if (job.state == .active and std.mem.eql(u8, &job.transaction, transaction)) {
                return @intCast(index);
            }
        }
        return null;
    }
};

fn closer(left: [20]u8, right: [20]u8, target: [20]u8) bool {
    for (left, right, target) |a, b, value| {
        if (a ^ value != b ^ value) return a ^ value < b ^ value;
    }
    return false;
}

test "DHT announcements: closest eight tokens and three active jobs stay bounded" {
    var records: candidates.Candidates = .{};
    var tokens: [lookup.nodes_max]lookup.Token = @splat(.{});
    for (0..12) |index| {
        var id: [20]u8 = @splat(0);
        id[19] = @intCast(12 - index);
        try records.add(.{ .ip4 = .loopback(@intCast(1000 + index)) }, id);
        records.records[index].status = .done;
        records.records[index].transaction = .{ 0, 0, 0, @intCast(index) };
        tokens[index].valid = true;
    }
    var jobs = Jobs.init(&records, &tokens, @splat(0));
    try std.testing.expectEqual(@as(u8, 8), jobs.len);
    for (jobs.entries[0..jobs.len], 0..) |job, index| {
        try std.testing.expectEqual(@as(u8, @intCast(11 - index)), job.record);
        try std.testing.expectEqual(@as(u8, 128), job.transaction[0]);
    }
    for (0..3) |_| _ = jobs.take(1000).?;
    try std.testing.expect(jobs.take(1000) == null);
    jobs.finish(0, true);
    try std.testing.expectEqual(@as(u8, 3), jobs.take(1000).?);
    tokens[11].valid = false;
    const replaced = Jobs.init(&records, &tokens, @splat(0));
    try std.testing.expectEqual(@as(u8, 10), replaced.entries[0].record);
}

test "DHT announcements: virtual expiry frees silent slots without expiring fresh jobs" {
    var jobs: Jobs = .{};
    jobs.len = 5;
    for (jobs.entries[0..jobs.len], 0..) |*job, index| {
        job.* = .{ .record = @intCast(index), .transaction = .{ 0, 0, 0, @intCast(index) } };
    }
    _ = jobs.take(1000);
    _ = jobs.take(1200);
    _ = jobs.take(1300);
    try std.testing.expectEqual(@as(i64, 1000), jobs.next_deadline(5000));
    try std.testing.expectEqual(@as(u8, 0), jobs.expire(999));
    try std.testing.expectEqual(@as(u8, 1), jobs.expire(1000));
    try std.testing.expectEqual(@as(u8, 3), jobs.take(1500).?);
    try std.testing.expectEqual(@as(u8, 1), jobs.expire(1200));
    try std.testing.expectEqual(@as(u8, 4), jobs.take(1600).?);
    try std.testing.expectEqual(@as(u8, 3), jobs.active);
    try std.testing.expectEqual(@as(u8, 1), jobs.expire(1300));
    try std.testing.expectEqual(.active, jobs.entries[3].state);
    try std.testing.expectEqual(.active, jobs.entries[4].state);
}

test "DHT announcements: fuzz bounded token selection and response expiry" {
    try std.testing.fuzz({}, fuzz_jobs, .{});
}

fn fuzz_jobs(_: void, smith: *std.testing.Smith) !void {
    var records: candidates.Candidates = .{};
    var tokens: [lookup.nodes_max]lookup.Token = @splat(.{});
    for (0..32) |index| {
        var id: [20]u8 = @splat(0);
        id[19] = @intCast(index);
        try records.add(.{ .ip4 = .loopback(@intCast(index + 1)) }, id);
        records.records[index].status = if (smith.index(2) == 0) .done else .failed;
        records.records[index].transaction = .{ 0, 0, 0, @intCast(index) };
        tokens[index].valid = smith.index(2) == 0;
    }
    var jobs = Jobs.init(&records, &tokens, @splat(0));
    try std.testing.expect(jobs.len <= nodes_max);
    var now: i64 = 0;
    for (0..64) |_| {
        now += @intCast(smith.index(50));
        _ = jobs.expire(now);
        _ = jobs.take(now + 100);
        if (smith.index(2) == 0) {
            for (jobs.entries[0..jobs.len], 0..) |job, index| {
                if (job.state != .active) continue;
                jobs.finish(@intCast(index), true);
                break;
            }
        }
        var active: u8 = 0;
        for (jobs.entries[0..jobs.len]) |job| {
            if (job.state == .active) active += 1;
            try std.testing.expect(tokens[job.record].valid);
            try std.testing.expectEqual(.done, records.records[job.record].status);
        }
        try std.testing.expectEqual(active, jobs.active);
        try std.testing.expect(jobs.active <= lookup.queries_in_flight_max);
    }
}
