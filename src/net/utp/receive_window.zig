const std = @import("std");

pub const Options = struct { bytes_min: u32, bytes_max: u32 };

pub fn Window(comptime options: Options) type {
    comptime std.debug.assert(options.bytes_min != 0 and options.bytes_min <= options.bytes_max);
    return struct {
        const Self = @This();

        limit_bytes: u32 = options.bytes_min,
        round_trip_us: u32 = 0,
        started_us: u64 = 0,
        received_bytes: u32 = 0,
        carried_bytes: u64 = 0,

        pub fn measured(self: *Self, round_trip_us: u64) void {
            const sample_us: u32 = @intCast(std.math.clamp(round_trip_us, 1, std.math.maxInt(u32)));
            self.round_trip_us = if (self.round_trip_us == 0)
                sample_us
            else
                @min(self.round_trip_us, sample_us);
        }

        pub fn received(self: *Self, now_us: u64, bytes: u32) void {
            if (self.limit_bytes == options.bytes_max) return;
            if (self.received_bytes == 0) self.started_us = now_us;
            self.received_bytes +|= bytes;
            if (self.round_trip_us == 0) return;
            const elapsed_us = now_us -| self.started_us;
            if (elapsed_us < self.round_trip_us) return;
            const carried = @as(u64, self.received_bytes) * self.round_trip_us / elapsed_us;
            const sustained = @min(carried, self.carried_bytes);
            self.carried_bytes = carried;
            const wanted = @min(sustained * 2, options.bytes_max);
            self.limit_bytes = @max(self.limit_bytes, @as(u32, @intCast(wanted)));
            self.received_bytes = 0;
        }

        pub fn advertised(self: *const Self, held_bytes: u32) u32 {
            return self.limit_bytes -| held_bytes;
        }
    };
}

const Tested = Window(.{ .bytes_min = 512 * 1024, .bytes_max = 2 * 1024 * 1024 });

fn deliver(window: *Tested, now_us: *u64, bytes_per_ms: u32, duration_ms: u32) void {
    for (0..duration_ms) |_| {
        now_us.* += 1000;
        window.received(now_us.*, bytes_per_ms);
    }
}

test "uTP receive window: it grows to twice the bytes a path carries in one round trip" {
    var window: Tested = .{};
    var now_us: u64 = 1000;
    deliver(&window, &now_us, 100_000, 200);
    try std.testing.expectEqual(@as(u32, 512 * 1024), window.limit_bytes);
    window = .{};
    window.measured(50_000);
    window.measured(150_000);
    deliver(&window, &now_us, 2_000, 500);
    try std.testing.expectEqual(@as(u32, 512 * 1024), window.limit_bytes);
    deliver(&window, &now_us, 10_000, 500);
    try std.testing.expect(window.limit_bytes >= 1_000_000 and window.limit_bytes <= 1_050_000);
    deliver(&window, &now_us, 100_000, 500);
    try std.testing.expectEqual(@as(u32, 2 * 1024 * 1024), window.limit_bytes);
    try std.testing.expectEqual(@as(u32, 1024 * 1024), window.advertised(1024 * 1024));
    try std.testing.expectEqual(@as(u32, 0), window.advertised(3 * 1024 * 1024));
}

test "uTP receive window: one fast round trip alone never grows it" {
    var window: Tested = .{};
    var now_us: u64 = 1000;
    window.measured(50_000);
    for (0..20) |_| {
        deliver(&window, &now_us, 5_000, 180);
        deliver(&window, &now_us, 40_000, 20);
    }
    try std.testing.expect(window.limit_bytes < 1280 * 1024);
}

test "uTP receive window: a burst after a stall is spread over the time it took" {
    var window: Tested = .{};
    window.measured(10_000);
    window.received(1000, 1000);
    window.received(501_000, 1024 * 1024);
    try std.testing.expectEqual(@as(u32, 512 * 1024), window.limit_bytes);
    window.received(std.math.maxInt(u64), std.math.maxInt(u32));
    try std.testing.expect(window.limit_bytes <= 2 * 1024 * 1024);
}
