const std = @import("std");

pub const buckets_len = 5;
pub const bucket_ms = 1000;

pub const Meter = struct {
    buckets: [buckets_len]u64 = @splat(0),
    epoch_ms: ?u64 = null,
    current: u32 = 0,
    completed: u32 = 0,
    total_bytes: u64 = 0,

    pub fn record(self: *Meter, now_ms: u64, bytes: u64) error{ClockWentBackwards}!void {
        try self.advance(now_ms);
        self.buckets[self.current] +|= bytes;
        self.total_bytes +|= bytes;
    }

    pub fn advance(self: *Meter, now_ms: u64) error{ClockWentBackwards}!void {
        const epoch = self.epoch_ms orelse {
            self.epoch_ms = now_ms;
            return;
        };
        if (now_ms < epoch) return error.ClockWentBackwards;
        const elapsed = (now_ms - epoch) / bucket_ms;
        if (elapsed == 0) return;
        const steps: u32 = @intCast(@min(elapsed, buckets_len));
        for (0..steps) |_| {
            self.current = (self.current + 1) % buckets_len;
            self.buckets[self.current] = 0;
        }
        self.completed = @min(self.completed + steps, buckets_len - 1);
        self.epoch_ms = epoch + elapsed * bucket_ms;
    }

    pub fn rate_bytes_s(self: *Meter, now_ms: u64) error{ClockWentBackwards}!?u64 {
        try self.advance(now_ms);
        if (self.completed == 0) return null;
        var sum: u64 = 0;
        for (1..self.completed + 1) |offset| {
            const index = (self.current + buckets_len - offset) % buckets_len;
            sum +|= self.buckets[index];
        }
        return sum * 1000 / (@as(u64, self.completed) * bucket_ms);
    }

    pub fn estimated_bytes_s(self: *Meter, now_ms: u64) error{ClockWentBackwards}!?u64 {
        if (try self.rate_bytes_s(now_ms)) |rate| return rate;
        const elapsed_ms = now_ms - (self.epoch_ms orelse return null);
        if (elapsed_ms == 0) return null;
        return self.total_bytes *| std.time.ms_per_s / elapsed_ms;
    }

    pub fn latest_rate_bytes_s(self: *Meter, now_ms: u64) error{ClockWentBackwards}!?u64 {
        try self.advance(now_ms);
        if (self.completed == 0) return null;
        const index = (self.current + buckets_len - 1) % buckets_len;
        return self.buckets[index] * 1000 / bucket_ms;
    }
};

test "rate meter: unknown before one bucket then averages completed seconds" {
    var meter: Meter = .{};
    try std.testing.expect((try meter.rate_bytes_s(0)) == null);
    try meter.record(0, 4000);
    try meter.record(999, 1000);
    try std.testing.expect((try meter.rate_bytes_s(999)) == null);
    try std.testing.expectEqual(@as(?u64, 5000), try meter.rate_bytes_s(1000));
    try meter.record(1500, 1000);
    try std.testing.expectEqual(@as(?u64, 3000), try meter.rate_bytes_s(2000));
    try std.testing.expectEqual(@as(u64, 6000), meter.total_bytes);
}

test "rate meter: the estimate covers the first second then follows the rate" {
    var meter: Meter = .{};
    try meter.record(100, 3000);
    try std.testing.expect((try meter.estimated_bytes_s(100)) == null);
    try std.testing.expectEqual(@as(?u64, 12_000), try meter.estimated_bytes_s(350));
    try std.testing.expectEqual(@as(?u64, 3000), try meter.estimated_bytes_s(1100));
}

test "rate meter: the latest rate follows the last completed second alone" {
    var meter: Meter = .{};
    try meter.record(0, 1000);
    try std.testing.expect((try meter.latest_rate_bytes_s(999)) == null);
    try meter.record(1000, 9000);
    try std.testing.expectEqual(@as(?u64, 1000), try meter.latest_rate_bytes_s(1999));
    try std.testing.expectEqual(@as(?u64, 9000), try meter.latest_rate_bytes_s(2000));
    try std.testing.expectEqual(@as(?u64, 5000), try meter.rate_bytes_s(2000));
    try std.testing.expectEqual(@as(?u64, 0), try meter.latest_rate_bytes_s(3000));
}

test "rate meter: idle gaps decay the window and clock regressions fail" {
    var meter: Meter = .{};
    try meter.record(10, 8000);
    try std.testing.expectEqual(@as(?u64, 8000), try meter.rate_bytes_s(1010));
    try std.testing.expectEqual(@as(?u64, 2000), try meter.rate_bytes_s(4010));
    try std.testing.expectEqual(@as(?u64, 0), try meter.rate_bytes_s(60_000));
    try std.testing.expectError(error.ClockWentBackwards, meter.record(5, 1));
    try meter.record(60_000, std.math.maxInt(u64));
    try meter.record(60_000, 1);
    try std.testing.expectEqual(std.math.maxInt(u64), meter.total_bytes);
}
