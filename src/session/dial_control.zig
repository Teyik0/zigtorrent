const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;

pub const max_failcount_default: u32 = 3;
pub const min_reconnect_time_s_default: u32 = 60;
pub const connection_speed_default: u32 = 30;
pub const torrent_connect_boost_default: u32 = 30;
pub const max_paused_peerlist_size_default: u32 = 1000;
pub const failcount_limit: u32 = 31;
const milli_per_attempt = 1000;

pub const Policy = struct {
    failcount_max: u8 = max_failcount_default,
    reconnect_ms_min: u32 = min_reconnect_time_s_default * std.time.ms_per_s,
    attempts_per_s: u32 = connection_speed_default,
    privileged_ports_blocked: bool = false,
};

pub const Control = struct {
    mutex: Io.Mutex = .init,
    policy: Policy = .{},
    tokens_milli: u64 = connection_speed_default * milli_per_attempt,
    refilled_ms: ?i64 = null,

    pub fn configure(self: *Control, io: Io, policy: Policy) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.policy = policy;
        self.tokens_milli = @min(self.tokens_milli, burst_milli(policy));
    }

    pub fn read(self: *Control, io: Io) Policy {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.policy;
    }

    pub fn take(self: *Control, io: Io, now_ms: i64) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.take_locked(now_ms);
    }

    fn take_locked(self: *Control, now_ms: i64) bool {
        const speed: u64 = self.policy.attempts_per_s;
        if (speed == 0) return false;
        const previous_ms = self.refilled_ms orelse now_ms;
        const elapsed_ms: u64 = @intCast(@max(now_ms - previous_ms, 0));
        self.refilled_ms = now_ms;
        const refill = std.math.mul(u64, elapsed_ms, speed) catch std.math.maxInt(u64);
        self.tokens_milli = @min(self.tokens_milli +| refill, burst_milli(self.policy));
        if (self.tokens_milli < milli_per_attempt) return false;
        self.tokens_milli -= milli_per_attempt;
        return true;
    }
};

fn burst_milli(policy: Policy) u64 {
    return @as(u64, @max(policy.attempts_per_s, 1)) * milli_per_attempt;
}

pub const Dialing = struct {
    control: *Control,
    connect_boost: u32 = 0,
};

pub const Boost = struct {
    remaining: u32 = 0,

    pub fn grant(self: *Boost, control: ?*Control, io: Io, now_ms: i64) bool {
        if (self.remaining > 0) {
            self.remaining -= 1;
            return true;
        }
        const shared = control orelse return true;
        return shared.take(io, now_ms);
    }
};

test "dial control: connection_speed refills one attempt per interval and caps bursts" {
    const io = testing_io;
    var control: Control = .{};
    control.configure(io, .{ .attempts_per_s = 2 });
    try std.testing.expect(control.take(io, 1000));
    try std.testing.expect(control.take(io, 1000));
    try std.testing.expect(!control.take(io, 1000));
    try std.testing.expect(!control.take(io, 1400));
    try std.testing.expect(control.take(io, 1600));
    try std.testing.expect(control.take(io, 100_000));
    try std.testing.expect(control.take(io, 100_000));
    try std.testing.expect(!control.take(io, 100_000));
    control.configure(io, .{ .attempts_per_s = 0 });
    try std.testing.expect(!control.take(io, 200_000));
}

test "dial control: torrent_connect_boost bypasses the session rate first" {
    const io = testing_io;
    var control: Control = .{};
    control.configure(io, .{ .attempts_per_s = 0 });
    var boost: Boost = .{ .remaining = 2 };
    try std.testing.expect(boost.grant(&control, io, 0));
    try std.testing.expect(boost.grant(&control, io, 0));
    try std.testing.expect(!boost.grant(&control, io, 0));
    var unlimited: Boost = .{};
    try std.testing.expect(unlimited.grant(null, io, 0));
}

pub fn counts_as_failure(failure: anyerror) bool {
    return switch (failure) {
        error.ConnectionRefused,
        error.PortUnreachable,
        error.ConnectionTimedOut,
        error.HostUnreachable,
        error.NetworkUnreachable,
        => true,
        else => false,
    };
}

test "dial control: only failures attributable to the peer count toward max_failcount" {
    try std.testing.expect(counts_as_failure(error.ConnectionRefused));
    try std.testing.expect(counts_as_failure(error.HostUnreachable));
    try std.testing.expect(!counts_as_failure(error.NetworkDown));
    try std.testing.expect(!counts_as_failure(error.Timeout));
    try std.testing.expect(!counts_as_failure(error.EndOfStream));
    try std.testing.expect(!counts_as_failure(error.Canceled));
    try std.testing.expect(!counts_as_failure(error.ProxyUdpAssociateFailed));
}
