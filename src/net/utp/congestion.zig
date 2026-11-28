const std = @import("std");

pub const payload_bytes_max = 1200;
pub const window_bytes_max = 256 * payload_bytes_max;
pub const window_bytes_min = 10;
pub const pacing_scale: u64 = 1 << 32;
pub const pacing_credit_max = payload_bytes_max * pacing_scale;
pub const target_delay_us = 100000;
pub const rto_us_min = 500000;
pub const rto_us_max = 60000000;
pub const gain_factor_default = 3000;
pub const loss_multiplier_pct_default = 50;
pub const cwnd_reduce_timer_us_default = 100000;
const history_count = 13;

pub const Tuning = struct {
    target_delay_us: u32 = target_delay_us,
    gain_factor: u32 = gain_factor_default,
    min_timeout_us: u32 = rto_us_min,
    loss_multiplier_pct: u8 = loss_multiplier_pct_default,
    cwnd_reduce_timer_us: u32 = cwnd_reduce_timer_us_default,

    pub fn valid(self: Tuning) bool {
        if (self.target_delay_us == 0 or self.target_delay_us > rto_us_max) return false;
        if (self.gain_factor == 0 or self.gain_factor > window_bytes_max) return false;
        if (self.min_timeout_us == 0 or self.min_timeout_us > rto_us_max) return false;
        if (self.loss_multiplier_pct == 0 or self.loss_multiplier_pct > 100) return false;
        return self.cwnd_reduce_timer_us <= rto_us_max;
    }
};
const history_period_us = 60000000;

pub const Ack = struct {
    now_us: u64,
    bytes: u32,
    rtt_us: ?u64 = null,
    delay_us: u32,
    window_limited: bool,
};

pub const Controller = struct {
    tuning: Tuning = .{},
    window_bytes: u32 = 2 * payload_bytes_max,
    rto_us: u64 = 1000000,
    smoothed_rtt_us: u64 = 0,
    variance_us: u64 = 0,
    queue_delay_us: u32 = 0,
    losses: u32 = 0,
    slow_start_enabled: bool = true,
    slow_start_threshold_bytes: u32 = window_bytes_max,
    history: [history_count]?u32 = @splat(null),
    recent: [3]u32 = @splat(0),
    recent_count: u8 = 0,
    recent_index: u8 = 0,
    history_index: u8 = 0,
    history_started_us: u64,
    last_now_us: u64,
    last_loss_us: ?u64 = null,

    pub fn init(now_us: u64) Controller {
        return .{ .history_started_us = now_us, .last_now_us = now_us };
    }

    pub fn acked(self: *Controller, ack: Ack) !void {
        try self.clock(ack.now_us);
        if (ack.bytes > window_bytes_max) return error.InvalidAck;
        if (ack.rtt_us) |sample| self.rtt(sample);
        if (ack.delay_us == 0 or ack.delay_us == std.math.maxInt(i32)) return;
        self.delay(ack.now_us, ack.delay_us);
        const target_us = self.tuning.target_delay_us;
        if (self.slow_start_enabled and self.queue_delay_us >= target_us) {
            self.slow_start_enabled = false;
            self.slow_start_threshold_bytes = @max(self.window_bytes / 2, 2 * payload_bytes_max);
        }
        if (ack.bytes == 0) return;
        const delay_us = @min(self.queue_delay_us, 1000000);
        const off_target = @as(i64, target_us) - delay_us;
        if (off_target > 0 and !ack.window_limited) return;
        const gain_factor: i64 = self.tuning.gain_factor;
        const numerator = gain_factor * @min(ack.bytes, self.window_bytes) * off_target;
        const denominator = @as(i64, target_us) * self.window_bytes;
        var gain = @divTrunc(numerator, denominator);
        if (self.slow_start_enabled and off_target > 0) {
            const remaining_bytes = self.slow_start_threshold_bytes -| self.window_bytes;
            gain = @min(@max(gain, @as(i64, ack.bytes)), remaining_bytes);
            if (gain == remaining_bytes) self.slow_start_enabled = false;
        }
        self.window_bytes = @intCast(std.math.clamp(
            @as(i64, self.window_bytes) + gain,
            window_bytes_min,
            window_bytes_max,
        ));
    }

    pub fn lost(self: *Controller, now_us: u64, timed_out: bool) !void {
        try self.clock(now_us);
        if (!timed_out) {
            if (self.last_loss_us) |previous| {
                if (now_us - previous < self.reduce_interval_us()) return;
            }
        }
        self.last_loss_us = now_us;
        self.losses +|= 1;
        self.slow_start_threshold_bytes = @max(self.window_bytes / 2, 2 * payload_bytes_max);
        self.slow_start_enabled = timed_out;
        self.window_bytes = if (timed_out)
            payload_bytes_max
        else
            @max(self.reduced_window_bytes(), window_bytes_min);
        if (timed_out) self.rto_us = @min(self.rto_us * 2, rto_us_max);
    }

    fn reduce_interval_us(self: *const Controller) u64 {
        const floor_us = @max(self.tuning.min_timeout_us, self.tuning.cwnd_reduce_timer_us);
        return @max(self.smoothed_rtt_us, floor_us);
    }

    fn reduced_window_bytes(self: *const Controller) u32 {
        const scaled = @as(u64, self.window_bytes) * self.tuning.loss_multiplier_pct / 100;
        return @intCast(scaled);
    }

    pub fn pacing_refill_q32(self: *const Controller, elapsed_us: u64) u128 {
        const rtt_us = if (self.smoothed_rtt_us != 0) self.smoothed_rtt_us else self.rto_us;
        const numerator = @as(u128, elapsed_us) * self.window_bytes * pacing_scale;
        return numerator / @max(rtt_us, 1);
    }

    fn clock(self: *Controller, now_us: u64) !void {
        if (now_us < self.last_now_us) return error.ClockWentBackwards;
        self.last_now_us = now_us;
    }

    fn rtt(self: *Controller, sample_us: u64) void {
        const sample = std.math.clamp(sample_us, 1, rto_us_max);
        if (self.smoothed_rtt_us == 0) {
            self.smoothed_rtt_us = sample;
            self.variance_us = sample / 2;
        } else {
            const delta = @as(i64, @intCast(sample)) - @as(i64, @intCast(self.smoothed_rtt_us));
            self.smoothed_rtt_us = @intCast(@as(i64, @intCast(self.smoothed_rtt_us)) +
                @divTrunc(delta, 8));
            const variance = @as(i64, @intCast(@abs(delta))) -
                @as(i64, @intCast(self.variance_us));
            self.variance_us = @intCast(@as(i64, @intCast(self.variance_us)) +
                @divTrunc(variance, 4));
        }
        self.rto_us = std.math.clamp(
            self.smoothed_rtt_us + 4 * self.variance_us,
            self.tuning.min_timeout_us,
            rto_us_max,
        );
    }

    fn delay(self: *Controller, now_us: u64, sample: u32) void {
        const periods = (now_us - self.history_started_us) / history_period_us;
        if (periods >= history_count) {
            self.history = @splat(null);
        } else {
            for (0..@intCast(periods)) |_| {
                self.history_index = (self.history_index + 1) % history_count;
                self.history[self.history_index] = null;
            }
        }
        self.history_started_us = now_us - (now_us - self.history_started_us) % history_period_us;
        const current = &self.history[self.history_index];
        if (current.* == null or before(sample, current.*.?)) current.* = sample;
        var minimum = sample;
        for (self.history) |entry| {
            if (entry) |value| if (before(value, minimum)) {
                minimum = value;
            };
        }
        self.recent[self.recent_index] = sample -% minimum;
        self.recent_index = (self.recent_index + 1) % 3;
        self.recent_count = @min(self.recent_count + 1, 3);
        var filtered = self.recent[0];
        for (self.recent[0..self.recent_count]) |value| filtered = @min(filtered, value);
        self.queue_delay_us = filtered;
    }
};

fn before(left: u32, right: u32) bool {
    return @as(i32, @bitCast(left -% right)) < 0;
}

test "uTP congestion: RTT RTO Karn caller policy and timeout loss remain bounded" {
    var control = Controller.init(0);
    try control.acked(.{
        .now_us = 100000,
        .bytes = 1200,
        .rtt_us = 100000,
        .delay_us = 0xfffffff0,
        .window_limited = true,
    });
    try std.testing.expectEqual(@as(u64, 100000), control.smoothed_rtt_us);
    try std.testing.expectEqual(@as(u64, rto_us_min), control.rto_us);
    try std.testing.expect(control.window_bytes > 2400);
    const increased = control.window_bytes;
    try control.lost(200000, false);
    try std.testing.expectEqual(@max(increased / 2, window_bytes_min), control.window_bytes);
    const decreased = control.window_bytes;
    try control.lost(200001, false);
    try std.testing.expectEqual(decreased, control.window_bytes);
    for (0..20) |index| try control.lost(300000 + index, true);
    try std.testing.expectEqual(@as(u64, rto_us_max), control.rto_us);
    try std.testing.expectEqual(@as(u32, payload_bytes_max), control.window_bytes);
    try std.testing.expectError(error.ClockWentBackwards, control.lost(0, true));
}

test "uTP congestion: tuning scales loss reduction gain and the reduction interval" {
    var control = Controller.init(0);
    control.tuning = .{ .loss_multiplier_pct = 80, .cwnd_reduce_timer_us = 2000000 };
    control.window_bytes = 10000;
    try control.lost(1000, false);
    try std.testing.expectEqual(@as(u32, 8000), control.window_bytes);
    try control.lost(1000 + rto_us_min, false);
    try std.testing.expectEqual(@as(u32, 8000), control.window_bytes);
    try control.lost(3000 + 2000000, false);
    try std.testing.expectEqual(@as(u32, 6400), control.window_bytes);
    try std.testing.expect(!(Tuning{ .loss_multiplier_pct = 0 }).valid());
    try std.testing.expect(!(Tuning{ .target_delay_us = 0 }).valid());
    try std.testing.expect((Tuning{}).valid());
}

test "uTP congestion: timestamp rollover delay filtering aging and hostile samples" {
    var control = Controller.init(0);
    for ([_]u32{ 0xfffffff0, 0x10, 0x40010, 0x40020, 0x40030 }) |sample| {
        try control.acked(.{
            .now_us = 100,
            .bytes = 1200,
            .delay_us = sample,
            .window_limited = true,
        });
    }
    try std.testing.expect(control.queue_delay_us > target_delay_us);
    const before_decrease = control.window_bytes;
    for (0..32) |_| try control.acked(.{
        .now_us = 100,
        .bytes = 1200,
        .delay_us = 0x40030,
        .window_limited = true,
    });
    try std.testing.expect(control.window_bytes < before_decrease);
    try std.testing.expectEqual(@as(u32, window_bytes_min), control.window_bytes);
    try control.acked(.{
        .now_us = 14 * history_period_us,
        .bytes = window_bytes_max,
        .rtt_us = std.math.maxInt(u64),
        .delay_us = 0x80000000,
        .window_limited = false,
    });
    try std.testing.expectEqual(@as(u64, rto_us_max), control.rto_us);
    try std.testing.expectError(error.InvalidAck, control.acked(.{
        .now_us = 14 * history_period_us,
        .bytes = window_bytes_max + 1,
        .delay_us = 0,
        .window_limited = false,
    }));
}

test "uTP congestion: fractional credit rounds conservatively and widens refill arithmetic" {
    var control = Controller.init(0);
    control.window_bytes = window_bytes_min;
    try std.testing.expectEqual(@as(u128, pacing_credit_max), control.pacing_refill_q32(120000000));
    control.smoothed_rtt_us = 100000;
    try std.testing.expect(control.pacing_refill_q32(11999999) < pacing_credit_max);
    try std.testing.expectEqual(@as(u128, pacing_credit_max), control.pacing_refill_q32(12000000));
    control.window_bytes = 11;
    try std.testing.expect(control.pacing_refill_q32(10909090) < pacing_credit_max);
    try std.testing.expect(control.pacing_refill_q32(10909091) >= pacing_credit_max);
    control.window_bytes = window_bytes_max;
    control.smoothed_rtt_us = 1;
    try std.testing.expect(control.pacing_refill_q32(std.math.maxInt(u64)) >
        std.math.maxInt(u64));
    control.smoothed_rtt_us = 100000;
    for (0..16) |index| try control.lost(index * rto_us_min, false);
    try std.testing.expectEqual(@as(u32, window_bytes_min), control.window_bytes);
    try control.lost(16 * rto_us_min, true);
    try std.testing.expectEqual(@as(u32, payload_bytes_max), control.window_bytes);
}

test "uTP congestion: missing delay samples preserve RTT without inventing a zero baseline" {
    var control = Controller.init(0);
    for ([_]u32{ 0, std.math.maxInt(i32) }, 0..) |missing, index| {
        try control.acked(.{
            .now_us = 100000 + index * 100000,
            .bytes = 1200,
            .rtt_us = 100000,
            .delay_us = missing,
            .window_limited = true,
        });
    }
    try std.testing.expectEqual(@as(u64, 100000), control.smoothed_rtt_us);
    try std.testing.expectEqual(@as(u32, 2400), control.window_bytes);
    for (control.history) |entry| try std.testing.expectEqual(@as(?u32, null), entry);
    for (0..4) |index| try control.acked(.{
        .now_us = 300000 + index * 100000,
        .bytes = 1200,
        .rtt_us = 100000,
        .delay_us = 3000000000,
        .window_limited = true,
    });
    try std.testing.expectEqual(@as(u32, 0), control.queue_delay_us);
    try std.testing.expect(control.window_bytes > 2400);
}

test "uTP congestion: slow start grows a saturated flight within fixed capacity" {
    var control = Controller.init(0);
    for (0..8) |round| {
        const previous_bytes = control.window_bytes;
        try control.acked(.{
            .now_us = round * 10000,
            .bytes = previous_bytes,
            .rtt_us = 10000,
            .delay_us = 1000,
            .window_limited = true,
        });
        try std.testing.expect(control.window_bytes >= @min(2 * previous_bytes, window_bytes_max));
        try std.testing.expect(control.window_bytes <= window_bytes_max);
    }
    try std.testing.expectEqual(@as(u32, window_bytes_max), control.window_bytes);
}

test "uTP congestion: application limits and missing samples cannot inflate startup" {
    var control = Controller.init(0);
    for ([_]u32{ 1000, 0, std.math.maxInt(i32) }, 0..) |delay_us, index| {
        try control.acked(.{
            .now_us = index,
            .bytes = 1200,
            .delay_us = delay_us,
            .window_limited = false,
        });
        try std.testing.expectEqual(@as(u32, 2400), control.window_bytes);
        try std.testing.expect(control.slow_start_enabled);
    }
    try std.testing.expectEqual(@as(u32, window_bytes_max), control.slow_start_threshold_bytes);
}

test "uTP congestion: filtered target delay stops startup even without new bytes" {
    var control = Controller.init(0);
    try control.acked(.{ .now_us = 0, .bytes = 0, .delay_us = 1000, .window_limited = false });
    for (0..3) |index| try control.acked(.{
        .now_us = index + 1,
        .bytes = 0,
        .delay_us = 1000 + target_delay_us,
        .window_limited = false,
    });
    try std.testing.expectEqual(@as(u32, target_delay_us), control.queue_delay_us);
    try std.testing.expect(!control.slow_start_enabled);
    try std.testing.expectEqual(@as(u32, 2400), control.window_bytes);
    control.window_bytes = 12000;
    try control.acked(.{
        .now_us = 4,
        .bytes = 1200,
        .delay_us = 1000,
        .window_limited = true,
    });
    try std.testing.expectEqual(@as(u32, 12300), control.window_bytes);
    try std.testing.expect(!control.slow_start_enabled);
}

test "uTP congestion: timeout startup stops at its reduced threshold" {
    var control = Controller.init(0);
    control.window_bytes = 19200;
    try control.lost(1, false);
    try std.testing.expect(!control.slow_start_enabled);
    try std.testing.expectEqual(@as(u32, 9600), control.window_bytes);
    try std.testing.expectEqual(@as(u32, 9600), control.slow_start_threshold_bytes);
    try control.lost(2, false);
    try std.testing.expectEqual(@as(u32, 1), control.losses);
    try control.lost(rto_us_min + 1, true);
    try std.testing.expect(control.slow_start_enabled);
    try std.testing.expectEqual(@as(u32, 1200), control.window_bytes);
    try std.testing.expectEqual(@as(u32, 4800), control.slow_start_threshold_bytes);
    for (0..2) |index| try control.acked(.{
        .now_us = rto_us_min + 2 + index,
        .bytes = control.window_bytes,
        .delay_us = 1000,
        .window_limited = true,
    });
    try std.testing.expectEqual(@as(u32, 4800), control.window_bytes);
    try std.testing.expect(!control.slow_start_enabled);
}

test "uTP congestion: invalid acknowledgements cannot alter startup state" {
    var control = Controller.init(0);
    try std.testing.expectError(error.InvalidAck, control.acked(.{
        .now_us = 1,
        .bytes = window_bytes_max + 1,
        .rtt_us = 1,
        .delay_us = 1,
        .window_limited = true,
    }));
    try std.testing.expectEqual(@as(u32, 2400), control.window_bytes);
    try std.testing.expectEqual(@as(u64, 0), control.smoothed_rtt_us);
    try std.testing.expect(control.slow_start_enabled);
    const before_invalid_clock = control;
    try std.testing.expectError(error.ClockWentBackwards, control.lost(0, true));
    try std.testing.expectEqualDeep(before_invalid_clock, control);
}

test "uTP congestion: bounded startup delay loss and acknowledgement transitions fuzz" {
    try std.testing.fuzz({}, fuzz_congestion, .{});
}

fn fuzz_congestion(_: void, smith: *std.testing.Smith) !void {
    var control = Controller.init(0);
    var now_us: u64 = 0;
    for (0..smith.index(256)) |_| {
        now_us +|= smith.value(u32);
        const previous_window_bytes = control.window_bytes;
        if (smith.value(bool)) {
            const valid = smith.value(bool);
            const sampled_bytes: u32 = @intCast(smith.index(window_bytes_max + 1));
            const ack: Ack = .{
                .now_us = now_us,
                .bytes = if (valid) sampled_bytes else window_bytes_max + 1,
                .rtt_us = if (smith.value(bool)) smith.value(u64) else null,
                .delay_us = switch (smith.index(4)) {
                    0 => 0,
                    1 => std.math.maxInt(i32),
                    2 => 1000,
                    else => smith.value(u32),
                },
                .window_limited = smith.value(bool),
            };
            if (valid) {
                try control.acked(ack);
                if (!ack.window_limited)
                    try std.testing.expect(control.window_bytes <= previous_window_bytes);
            } else {
                const previous_threshold_bytes = control.slow_start_threshold_bytes;
                const previous_startup = control.slow_start_enabled;
                try std.testing.expectError(error.InvalidAck, control.acked(ack));
                try std.testing.expectEqual(previous_window_bytes, control.window_bytes);
                try std.testing.expectEqual(previous_startup, control.slow_start_enabled);
                try std.testing.expectEqual(
                    previous_threshold_bytes,
                    control.slow_start_threshold_bytes,
                );
            }
        } else {
            const timed_out = smith.value(bool);
            const previous_losses = control.losses;
            try control.lost(now_us, timed_out);
            if (timed_out) {
                try std.testing.expect(control.slow_start_enabled);
                try std.testing.expectEqual(@as(u32, payload_bytes_max), control.window_bytes);
            } else if (control.losses != previous_losses) {
                try std.testing.expect(!control.slow_start_enabled);
            }
        }
        try std.testing.expect(control.window_bytes >= window_bytes_min);
        try std.testing.expect(control.window_bytes <= window_bytes_max);
        try std.testing.expect(control.slow_start_threshold_bytes >= 2 * payload_bytes_max);
        try std.testing.expect(control.slow_start_threshold_bytes <= window_bytes_max);
        if (control.slow_start_enabled)
            try std.testing.expect(control.window_bytes < control.slow_start_threshold_bytes);
        if (now_us != 0) {
            const before_invalid_clock = control;
            try std.testing.expectError(error.ClockWentBackwards, control.lost(now_us - 1, true));
            try std.testing.expectEqualDeep(before_invalid_clock, control);
        }
    }
}
