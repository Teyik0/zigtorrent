const std = @import("std");

pub const global_timeout_ms_max: u32 = std.math.maxInt(u32);
pub const operation_timeout_ms_max: u32 = 60000;
pub const FinishOptions = struct { now_ms: i64, timeout_ms: u32 };
pub const RemainingOptions = struct { now_ms: i64, finish_ms: i64 };
pub const OperationOptions = struct { now_ms: i64, finish_ms: i64, timeout_ms: u32 };

pub fn finish_ms(options: FinishOptions) !i64 {
    if (options.timeout_ms == 0) return error.InvalidTimeout;
    return std.math.add(i64, options.now_ms, options.timeout_ms) catch error.TimerOverflow;
}

pub fn remaining_ms(options: RemainingOptions) !u32 {
    const remaining = @as(i96, options.finish_ms) - options.now_ms;
    if (remaining <= 0) return error.Timeout;
    return @intCast(@min(remaining, global_timeout_ms_max));
}

pub fn operation_finish_ms(options: OperationOptions) !i64 {
    if (options.timeout_ms == 0 or options.timeout_ms > operation_timeout_ms_max)
        return error.InvalidTimeout;
    if (options.finish_ms <= options.now_ms) return error.Timeout;
    const candidate = @as(i96, options.now_ms) + options.timeout_ms;
    return @intCast(@min(@as(i96, options.finish_ms), candidate));
}

pub const CandidateOptions = struct {
    now_ms: i64,
    finish_ms: i64,
    timeout_ms: u32,
    alternatives: usize,
};

pub fn candidate_finish_ms(options: CandidateOptions) !i64 {
    const finish = try operation_finish_ms(.{
        .now_ms = options.now_ms,
        .finish_ms = options.finish_ms,
        .timeout_ms = options.timeout_ms,
    });
    const count = std.math.add(usize, options.alternatives, 1) catch return error.TimerOverflow;
    const remaining = @as(i96, options.finish_ms) - options.now_ms;
    const budget = @max(1, @divTrunc(remaining, @as(i96, count)));
    return @intCast(@min(@as(i96, finish), @as(i96, options.now_ms) + budget));
}

test "transfer deadline: global timeout accepts all nonzero u32 values with checked addition" {
    try std.testing.expectEqual(@as(i64, 1), try finish_ms(.{ .now_ms = 0, .timeout_ms = 1 }));
    try std.testing.expectEqual(@as(i64, global_timeout_ms_max), try finish_ms(.{
        .now_ms = 0,
        .timeout_ms = global_timeout_ms_max,
    }));
    try std.testing.expectError(error.InvalidTimeout, finish_ms(.{ .now_ms = 0, .timeout_ms = 0 }));
    try std.testing.expectError(error.TimerOverflow, finish_ms(.{
        .now_ms = std.math.maxInt(i64),
        .timeout_ms = 1,
    }));
    try std.testing.expectEqual(std.math.maxInt(i64), try finish_ms(.{
        .now_ms = @as(i64, std.math.maxInt(i64)) - global_timeout_ms_max,
        .timeout_ms = global_timeout_ms_max,
    }));
    try std.testing.expectEqual(std.math.minInt(i64) + 1, try finish_ms(.{
        .now_ms = std.math.minInt(i64),
        .timeout_ms = 1,
    }));
}

test "transfer deadline: remaining uses wide subtraction and saturates rather than wrapping" {
    try std.testing.expectEqual(@as(u32, 1), try remaining_ms(.{ .now_ms = -1, .finish_ms = 0 }));
    try std.testing.expectEqual(global_timeout_ms_max, try remaining_ms(.{
        .now_ms = std.math.minInt(i64),
        .finish_ms = std.math.maxInt(i64),
    }));
    try std.testing.expectEqual(global_timeout_ms_max, try remaining_ms(.{
        .now_ms = 0,
        .finish_ms = @as(i64, global_timeout_ms_max) + 1,
    }));
    try std.testing.expectError(error.Timeout, remaining_ms(.{ .now_ms = 5, .finish_ms = 5 }));
    try std.testing.expectError(error.Timeout, remaining_ms(.{
        .now_ms = std.math.maxInt(i64),
        .finish_ms = std.math.minInt(i64),
    }));
}

test "transfer deadline: operation stays short and clamps before narrowing at i64 boundaries" {
    try std.testing.expectEqual(@as(i64, 60000), try operation_finish_ms(.{
        .now_ms = 0,
        .finish_ms = std.math.maxInt(i64),
        .timeout_ms = 60000,
    }));
    try std.testing.expectEqual(@as(i64, 1), try operation_finish_ms(.{
        .now_ms = 0,
        .finish_ms = 1,
        .timeout_ms = 60000,
    }));
    try std.testing.expectEqual(std.math.maxInt(i64), try operation_finish_ms(.{
        .now_ms = std.math.maxInt(i64) - 1,
        .finish_ms = std.math.maxInt(i64),
        .timeout_ms = 60000,
    }));
    try std.testing.expectEqual(std.math.minInt(i64) + 60000, try operation_finish_ms(.{
        .now_ms = std.math.minInt(i64),
        .finish_ms = std.math.maxInt(i64),
        .timeout_ms = 60000,
    }));
    for ([_]u32{ 0, 60001, global_timeout_ms_max }) |invalid| {
        try std.testing.expectError(error.InvalidTimeout, operation_finish_ms(.{
            .now_ms = 0,
            .finish_ms = 1,
            .timeout_ms = invalid,
        }));
    }
    try std.testing.expectError(error.Timeout, operation_finish_ms(.{
        .now_ms = 1,
        .finish_ms = 1,
        .timeout_ms = 1,
    }));
}

fn fuzz_deadline(_: void, smith: *std.testing.Smith) !void {
    const now = smith.value(i64);
    const end = smith.value(i64);
    const timeout = smith.value(u32);
    const sum = @as(i96, now) + timeout;
    if (timeout == 0) {
        try std.testing.expectError(
            error.InvalidTimeout,
            finish_ms(.{ .now_ms = now, .timeout_ms = timeout }),
        );
    } else if (sum > std.math.maxInt(i64)) {
        try std.testing.expectError(
            error.TimerOverflow,
            finish_ms(.{ .now_ms = now, .timeout_ms = timeout }),
        );
    } else {
        try std.testing.expectEqual(
            @as(i64, @intCast(sum)),
            try finish_ms(.{ .now_ms = now, .timeout_ms = timeout }),
        );
    }
    const remaining = @as(i96, end) - now;
    if (remaining <= 0) {
        try std.testing.expectError(
            error.Timeout,
            remaining_ms(.{ .now_ms = now, .finish_ms = end }),
        );
    } else {
        try std.testing.expectEqual(@as(
            u32,
            @intCast(@min(remaining, global_timeout_ms_max)),
        ), try remaining_ms(.{ .now_ms = now, .finish_ms = end }));
    }
    const options: OperationOptions = .{ .now_ms = now, .finish_ms = end, .timeout_ms = timeout };
    if (timeout == 0 or timeout > operation_timeout_ms_max) {
        try std.testing.expectError(error.InvalidTimeout, operation_finish_ms(options));
    } else if (remaining <= 0) {
        try std.testing.expectError(error.Timeout, operation_finish_ms(options));
    } else {
        const result = try operation_finish_ms(options);
        try std.testing.expect(result > now and result <= end);
        try std.testing.expect(@as(i96, result) - now <= timeout);
        try std.testing.expectEqual(@min(@as(i96, end), sum), @as(i96, result));
    }
}

test "transfer deadline: bounded arithmetic fuzz covers full signed and unsigned inputs" {
    try std.testing.fuzz({}, fuzz_deadline, .{});
}

test "transfer deadline: alternatives reserve global time while preserving configured limits" {
    try std.testing.expectEqual(@as(i64, 600), try candidate_finish_ms(.{
        .now_ms = 100,
        .finish_ms = 1100,
        .timeout_ms = 5000,
        .alternatives = 1,
    }));
    try std.testing.expectEqual(@as(i64, 1100), try candidate_finish_ms(.{
        .now_ms = 100,
        .finish_ms = 10100,
        .timeout_ms = 1000,
        .alternatives = 1,
    }));
    try std.testing.expectEqual(@as(i64, 400), try candidate_finish_ms(.{
        .now_ms = 100,
        .finish_ms = 1000,
        .timeout_ms = 5000,
        .alternatives = 2,
    }));
    try std.testing.expectError(error.TimerOverflow, candidate_finish_ms(.{
        .now_ms = 100,
        .finish_ms = 1000,
        .timeout_ms = 5000,
        .alternatives = std.math.maxInt(usize),
    }));
    try std.testing.expectError(error.Timeout, candidate_finish_ms(.{
        .now_ms = 1000,
        .finish_ms = 1000,
        .timeout_ms = 5000,
        .alternatives = 1,
    }));
    try std.testing.expectError(error.InvalidTimeout, candidate_finish_ms(.{
        .now_ms = 100,
        .finish_ms = 1000,
        .timeout_ms = 0,
        .alternatives = 1,
    }));
    try std.testing.expectEqual(std.math.minInt(i64) + 60000, try candidate_finish_ms(.{
        .now_ms = std.math.minInt(i64),
        .finish_ms = std.math.maxInt(i64),
        .timeout_ms = 60000,
        .alternatives = 1,
    }));
}
