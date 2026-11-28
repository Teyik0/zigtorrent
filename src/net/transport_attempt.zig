const std = @import("std");
const Io = std.Io;

pub const Phase = enum { initial, alternate };
pub const Deadlines = struct { operation: Io.Timeout, finish: Io.Timeout };

pub fn timeout(io: Io, limit: Io.Timeout, phase: Phase) !Io.Timeout {
    const finish = limit.toTimestamp(io) orelse return error.InvalidTimeout;
    return deadline(finish, finish.clock.now(io), phase);
}

pub fn deadline(finish: Io.Clock.Timestamp, now: Io.Timestamp, phase: Phase) !Io.Timeout {
    const remaining = std.math.sub(i96, finish.raw.nanoseconds, now.nanoseconds) catch
        return error.TimerOverflow;
    if (remaining <= 0) return error.Timeout;
    const duration = @min(3000000000, if (phase == .initial) @divTrunc(remaining, 2) else remaining);
    if (duration == 0) return error.Timeout;
    var bounded = finish;
    bounded.raw.nanoseconds = now.nanoseconds + duration;
    return .{ .deadline = bounded };
}

test "transport attempt: budgets reserve remaining time and keep global bounds" {
    const finish: Io.Clock.Timestamp = .{ .clock = .awake, .raw = .fromNanoseconds(1000000000) };
    const now: Io.Timestamp = .fromNanoseconds(200000000);
    const first = try deadline(finish, now, .initial);
    const second = try deadline(finish, now, .alternate);
    try std.testing.expectEqual(@as(i96, 600000000), first.deadline.raw.nanoseconds);
    try std.testing.expectEqual(finish.raw.nanoseconds, second.deadline.raw.nanoseconds);
    const wide: Io.Clock.Timestamp = .{ .clock = .awake, .raw = .fromNanoseconds(10000000000) };
    const bounded = try deadline(wide, now, .initial);
    try std.testing.expectEqual(@as(i96, 3200000000), bounded.deadline.raw.nanoseconds);
    try std.testing.expectError(error.Timeout, deadline(finish, finish.raw, .initial));
    try std.testing.expectError(error.Timeout, deadline(finish, finish.raw, .alternate));
    try std.testing.expectError(error.TimerOverflow, deadline(.{
        .clock = .awake,
        .raw = .fromNanoseconds(std.math.maxInt(i96)),
    }, .fromNanoseconds(std.math.minInt(i96)), .initial));
}
