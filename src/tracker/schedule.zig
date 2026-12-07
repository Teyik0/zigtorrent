const std = @import("std");

pub const backoff_ms_min: i64 = 15000;
pub const backoff_shift_max: u8 = 8;
pub const backoff_ms_max: i64 = backoff_ms_min << backoff_shift_max;
pub const retry_in_minutes_min: u32 = 1;
pub const retry_in_minutes_max: u32 = 24 * 60;
pub const manual_delay_ms_min: i64 = 1000;
pub const backoff_pct_default: u32 = 250;
pub const announce_interval_s_min_default: u32 = 300;

pub const RetryHint = union(enum) {
    unspecified,
    never,
    minutes: u32,
};

pub fn backoff_delay_ms(failed_rounds: u8) i64 {
    const shift: u5 = @intCast(@min(failed_rounds, backoff_shift_max));
    return backoff_ms_min << shift;
}

pub fn scaled_backoff_delay_ms(failed_rounds: u8, backoff_pct: u32) i64 {
    const base_ms = backoff_delay_ms(failed_rounds);
    if (backoff_pct == backoff_pct_default) return base_ms;
    const scaled_ms = @divTrunc(@as(i64, base_ms) * backoff_pct, backoff_pct_default);
    return @max(scaled_ms, manual_delay_ms_min);
}

pub fn retry_in_delay_ms(minutes: u32) i64 {
    const bounded = std.math.clamp(minutes, retry_in_minutes_min, retry_in_minutes_max);
    return @as(i64, bounded) * std.time.ms_per_min;
}

pub const Interval = struct {
    interval_seconds: u32,
    min_interval_seconds: u32 = 0,
    floor_seconds: u32 = 0,
};

pub const Schedule = struct {
    failed_rounds: u8 = 0,
    next_ms: i64 = 0,
    manual_ms_min: i64 = 0,
    retired: bool = false,
    backoff_pct: u32 = backoff_pct_default,

    pub fn succeeded(self: *Schedule, now_ms: i64, interval_seconds: u32) !void {
        return self.succeeded_interval(now_ms, .{ .interval_seconds = interval_seconds });
    }

    pub fn succeeded_interval(self: *Schedule, now_ms: i64, interval: Interval) !void {
        const regular_seconds = @max(
            @max(interval.interval_seconds, interval.min_interval_seconds),
            @max(interval.floor_seconds, 1),
        );
        const delay_ms = @as(i64, regular_seconds) * 1000;
        const manual_ms = @max(manual_delay_ms_min, @as(i64, interval.min_interval_seconds) * 1000);
        const next_ms = std.math.add(i64, now_ms, delay_ms) catch return error.TimerOverflow;
        const manual_ms_min = std.math.add(i64, now_ms, manual_ms) catch
            return error.TimerOverflow;
        self.next_ms = next_ms;
        self.manual_ms_min = manual_ms_min;
        self.failed_rounds = 0;
        self.retired = false;
    }

    pub fn failed(self: *Schedule, now_ms: i64) !void {
        return self.failed_with_hint(now_ms, .unspecified);
    }

    pub fn failed_with_hint(self: *Schedule, now_ms: i64, hint: RetryHint) !void {
        const delay_ms = switch (hint) {
            .unspecified => scaled_backoff_delay_ms(self.failed_rounds, self.backoff_pct),
            .minutes => |minutes| retry_in_delay_ms(minutes),
            .never => {
                self.retired = true;
                self.next_ms = std.math.maxInt(i64);
                self.manual_ms_min = std.math.maxInt(i64);
                self.failed_rounds = @min(self.failed_rounds +| 1, backoff_shift_max);
                return;
            },
        };
        self.next_ms = std.math.add(i64, now_ms, delay_ms) catch return error.TimerOverflow;
        self.manual_ms_min = now_ms + manual_delay_ms_min;
        self.failed_rounds = @min(self.failed_rounds +| 1, backoff_shift_max);
    }

    pub fn request(self: *Schedule, now_ms: i64) void {
        if (self.retired) return;
        self.next_ms = @min(self.next_ms, @max(now_ms, self.manual_ms_min));
    }
};

test "tracker schedule: virtual clock intervals retry backoff and recovery are bounded" {
    var schedule: Schedule = .{};
    try schedule.succeeded(1000, 0);
    try std.testing.expectEqual(@as(i64, 2000), schedule.next_ms);
    var now_ms: i64 = schedule.next_ms;
    for (0..12) |attempt| {
        try schedule.failed(now_ms);
        const shift: u5 = @intCast(@min(attempt, 8));
        try std.testing.expectEqual((@as(i64, 15000) << shift), schedule.next_ms - now_ms);
        now_ms = schedule.next_ms;
    }
    try schedule.succeeded(now_ms, std.math.maxInt(u32));
    try std.testing.expectEqual(@as(u8, 0), schedule.failed_rounds);
    try std.testing.expectError(error.TimerOverflow, schedule.succeeded(std.math.maxInt(i64), 1));
    try std.testing.expectError(error.TimerOverflow, schedule.failed(std.math.maxInt(i64)));
}

test "tracker schedule: tracker_backoff scales failure retries around the default curve" {
    var schedule: Schedule = .{ .backoff_pct = 500 };
    try schedule.failed(0);
    try std.testing.expectEqual(@as(i64, 2 * backoff_ms_min), schedule.next_ms);
    var quick: Schedule = .{ .backoff_pct = 0 };
    try quick.failed(0);
    try std.testing.expectEqual(manual_delay_ms_min, quick.next_ms);
    try std.testing.expectEqual(backoff_delay_ms(3), scaled_backoff_delay_ms(3, 250));
}

test "tracker schedule: fuzz hostile interval and clock arithmetic" {
    try std.testing.fuzz({}, fuzz_schedule, .{});
}

fn fuzz_schedule(_: void, smith: *std.testing.Smith) !void {
    var schedule: Schedule = .{ .failed_rounds = smith.value(u8) };
    const now_ms = smith.value(i64);
    const interval = smith.value(u32);
    schedule.succeeded(now_ms, interval) catch return;
    try std.testing.expect(schedule.next_ms > now_ms);
    try std.testing.expectEqual(@as(u8, 0), schedule.failed_rounds);
    schedule.failed(now_ms) catch return;
    try std.testing.expectEqual(@as(i64, 15000), schedule.next_ms - now_ms);
}

test "tracker reannounce: manual requests shorten long intervals without flooding" {
    var schedule: Schedule = .{};
    try schedule.succeeded(100, 3600);
    try std.testing.expectEqual(@as(i64, 3600100), schedule.next_ms);
    schedule.request(101);
    try std.testing.expectEqual(@as(i64, 1100), schedule.next_ms);
    schedule.request(200);
    try std.testing.expectEqual(@as(i64, 1100), schedule.next_ms);
    try schedule.succeeded(1100, 3600);
    schedule.request(1100);
    try std.testing.expectEqual(@as(i64, 2100), schedule.next_ms);
    try schedule.failed(2200);
    schedule.request(2200);
    try std.testing.expectEqual(@as(i64, 3200), schedule.next_ms);
    const previous = schedule;
    try std.testing.expectError(error.TimerOverflow, schedule.failed(std.math.maxInt(i64)));
    try std.testing.expectEqualDeep(previous, schedule);
}

test "tracker schedule: min interval bounds manual reannounce and floors regular interval" {
    var schedule: Schedule = .{};
    try schedule.succeeded_interval(1000, .{
        .interval_seconds = 1800,
        .min_interval_seconds = 600,
    });
    try std.testing.expectEqual(@as(i64, 1000 + 1800 * 1000), schedule.next_ms);
    schedule.request(2000);
    try std.testing.expectEqual(@as(i64, 1000 + 600 * 1000), schedule.next_ms);
    try schedule.succeeded_interval(0, .{ .interval_seconds = 60, .min_interval_seconds = 120 });
    try std.testing.expectEqual(@as(i64, 120 * 1000), schedule.next_ms);
    try schedule.succeeded_interval(0, .{ .interval_seconds = 60, .floor_seconds = 300 });
    try std.testing.expectEqual(@as(i64, 300 * 1000), schedule.next_ms);
    schedule.request(10);
    try std.testing.expectEqual(manual_delay_ms_min, schedule.next_ms);
    const previous = schedule;
    try std.testing.expectError(error.TimerOverflow, schedule.succeeded_interval(
        std.math.maxInt(i64) - 10,
        .{ .interval_seconds = 1 },
    ));
    try std.testing.expectEqualDeep(previous, schedule);
}

test "tracker schedule: retry in hints override backoff within bounds and never retires" {
    var schedule: Schedule = .{};
    try schedule.failed_with_hint(1000, .{ .minutes = 5 });
    try std.testing.expectEqual(@as(i64, 1000 + 5 * 60000), schedule.next_ms);
    try std.testing.expectEqual(@as(u8, 1), schedule.failed_rounds);
    try schedule.failed_with_hint(1000, .{ .minutes = 0 });
    try std.testing.expectEqual(@as(i64, 1000 + 60000), schedule.next_ms);
    try schedule.failed_with_hint(1000, .{ .minutes = std.math.maxInt(u32) });
    try std.testing.expectEqual(@as(i64, 1000 + 24 * 3600 * 1000), schedule.next_ms);
    try schedule.failed_with_hint(1000, .unspecified);
    try std.testing.expectEqual(1000 + backoff_delay_ms(3), schedule.next_ms);
    try schedule.failed_with_hint(1000, .never);
    try std.testing.expect(schedule.retired);
    try std.testing.expectEqual(@as(i64, std.math.maxInt(i64)), schedule.next_ms);
    schedule.request(2000);
    try std.testing.expectEqual(@as(i64, std.math.maxInt(i64)), schedule.next_ms);
    try schedule.succeeded(3000, 60);
    try std.testing.expect(!schedule.retired);
    try std.testing.expectEqual(@as(u8, 0), schedule.failed_rounds);
    try std.testing.expectError(
        error.TimerOverflow,
        schedule.failed_with_hint(std.math.maxInt(i64), .{ .minutes = 1 }),
    );
}

test "tracker schedule: deterministic backoff saturates at the documented maximum" {
    var previous_ms: i64 = 0;
    for (0..20) |rounds| {
        const delay_ms = backoff_delay_ms(@intCast(rounds));
        try std.testing.expect(delay_ms >= previous_ms);
        try std.testing.expect(delay_ms >= backoff_ms_min and delay_ms <= backoff_ms_max);
        previous_ms = delay_ms;
    }
    try std.testing.expectEqual(backoff_ms_max, backoff_delay_ms(255));
}
