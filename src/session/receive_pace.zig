const std = @import("std");

pub const read_bytes_max = 256 * 1024;
pub const held_bytes_max = 6 * 1024 * 1024;
const read_bytes_min = 32 * 1024;
const held_bytes_min = 384 * 1024;
const interval_ms = 8;
const smoothing_ms = 32;
const reads_per_ms = 4;
const held_ms = 5;
const relaxed_bytes_per_ms_max = 200_000;

pub const Pace = struct {
    started_ms: ?i64 = null,
    interval_bytes: u64 = 0,
    bytes_per_ms: u64 = 0,

    pub fn record(self: *Pace, current_ms: i64, bytes_len: usize) void {
        const started_ms = self.started_ms orelse {
            self.started_ms = current_ms;
            self.interval_bytes = bytes_len;
            return;
        };
        const elapsed_ms: u64 = @intCast(@max(current_ms -| started_ms, 0));
        if (elapsed_ms >= interval_ms) {
            const weighted = self.bytes_per_ms *| smoothing_ms +| self.interval_bytes;
            self.bytes_per_ms = weighted / (elapsed_ms +| smoothing_ms);
            self.started_ms = current_ms;
            self.interval_bytes = 0;
        }
        self.interval_bytes +|= bytes_len;
    }

    pub fn relaxed(self: *const Pace) bool {
        return self.bytes_per_ms <= relaxed_bytes_per_ms_max;
    }

    pub fn transfer_ms(self: *const Pace, bytes_len: u64) u64 {
        return bytes_len / @max(self.bytes_per_ms, 1);
    }

    pub fn read_bytes(self: *const Pace) usize {
        const wanted = self.bytes_per_ms / reads_per_ms;
        return @intCast(std.math.clamp(wanted, read_bytes_min, read_bytes_max));
    }

    pub fn held_bytes(self: *const Pace) u64 {
        if (self.relaxed()) return held_bytes_min;
        return @min(self.bytes_per_ms *| held_ms, held_bytes_max);
    }
};

test "receive pace: sustained speed grows the buffers up to their limits" {
    var pace: Pace = .{};
    try std.testing.expectEqual(read_bytes_min, pace.read_bytes());
    try std.testing.expectEqual(held_bytes_min, pace.held_bytes());
    for (0..16) |interval| pace.record(@intCast(interval * interval_ms), 1 << 25);
    try std.testing.expect(!pace.relaxed());
    try std.testing.expectEqual(read_bytes_max, pace.read_bytes());
    try std.testing.expectEqual(held_bytes_max, pace.held_bytes());
}

test "receive pace: a burst followed by silence stays relaxed" {
    var pace: Pace = .{};
    for (1..8) |round| {
        const start_ms: i64 = @intCast(round * 100);
        pace.record(start_ms, 3 << 20);
        pace.record(start_ms + interval_ms, 3 << 20);
        try std.testing.expect(pace.relaxed());
    }
    try std.testing.expectEqual(held_bytes_min, pace.held_bytes());
}

test "receive pace: a clock step back keeps the measured rate" {
    var pace: Pace = .{ .bytes_per_ms = 1 << 24, .started_ms = 100 };
    pace.record(50, 1 << 20);
    try std.testing.expectEqual(@as(u64, 1 << 24), pace.bytes_per_ms);
}
