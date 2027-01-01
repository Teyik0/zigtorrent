const std = @import("std");
const Io = std.Io;

pub const settle_ms = 2000;

const Identity = struct {
    inode: Io.File.INode,
    size_bytes: u64,
    mtime_ns: i96,
    ctime_ns: i96,
};

pub const Now = struct {
    asked_ms: i64,
    answered_ms: i64,
    real_ns: i96,

    pub fn read(io: Io) Now {
        const awake_ms = Io.Clock.awake.now(io).toMilliseconds();
        return .{
            .asked_ms = awake_ms,
            .answered_ms = awake_ms,
            .real_ns = Io.Clock.real.now(io).nanoseconds,
        };
    }

    pub fn answered(self: Now, io: Io) Now {
        return .{
            .asked_ms = self.asked_ms,
            .answered_ms = Io.Clock.awake.now(io).toMilliseconds(),
            .real_ns = self.real_ns,
        };
    }
};

pub const Look = struct {
    identity: Identity = undefined,
    first_ms: i64 = 0,
    phase: enum(u8) { unseen, settling, settled } = .unseen,

    pub const Outcome = struct { settled: bool, invalidates: bool = false };

    pub fn observe(self: *Look, stat: Io.File.Stat, now: Now) Outcome {
        const found: Identity = .{
            .inode = stat.inode,
            .size_bytes = stat.size,
            .mtime_ns = stat.mtime.nanoseconds,
            .ctime_ns = stat.ctime.nanoseconds,
        };
        const before = self.phase;
        if (before == .unseen or !std.meta.eql(self.identity, found)) {
            const settled = before == .unseen and older_than_margin(found, now);
            self.* = .{
                .identity = found,
                .first_ms = now.answered_ms,
                .phase = if (settled) .settled else .settling,
            };
            return .{ .settled = settled, .invalidates = before != .settling };
        }
        if (now.asked_ms -| self.first_ms > settle_ms) self.phase = .settled;
        return .{ .settled = self.phase == .settled };
    }

    fn older_than_margin(identity: Identity, now: Now) bool {
        const old_ns = now.real_ns - settle_ms * std.time.ns_per_ms;
        return identity.mtime_ns < old_ns and identity.ctime_ns < old_ns;
    }
};

const test_start: Now = .{
    .asked_ms = 5000,
    .answered_ms = 5000,
    .real_ns = 900 * std.time.ns_per_s,
};

fn test_stat(changed_ns: i96) Io.File.Stat {
    var stat: Io.File.Stat = undefined;
    stat.inode = 7;
    stat.size = 3;
    stat.mtime = .fromNanoseconds(changed_ns);
    stat.ctime = .fromNanoseconds(changed_ns);
    return stat;
}

fn later(milliseconds: i64) Now {
    return .{
        .asked_ms = test_start.asked_ms + milliseconds,
        .answered_ms = test_start.answered_ms + milliseconds,
        .real_ns = test_start.real_ns + milliseconds * std.time.ns_per_ms,
    };
}

test "file look: a file untouched for more than the margin is settled at once" {
    var look: Look = .{};
    const old = test_stat(test_start.real_ns - settle_ms * std.time.ns_per_ms - 1);
    try std.testing.expectEqual(
        Look.Outcome{ .settled = true, .invalidates = true },
        look.observe(old, test_start),
    );
    try std.testing.expectEqual(Look.Outcome{ .settled = true }, look.observe(old, test_start));
}

test "file look: a date ahead of this computer settles after two looks more than 2 s apart" {
    var look: Look = .{};
    const ahead = test_stat(test_start.real_ns + std.time.ns_per_day);
    try std.testing.expect(!look.observe(ahead, test_start).settled);
    try std.testing.expect(!look.observe(ahead, later(settle_ms)).settled);
    try std.testing.expectEqual(
        Look.Outcome{ .settled = true },
        look.observe(ahead, later(settle_ms + 1)),
    );
}

test "file look: slow answers that end together are not two looks 2 s apart" {
    var look: Look = .{};
    const recent = test_stat(test_start.real_ns);
    var slow = later(0);
    slow.answered_ms = later(10 * settle_ms).answered_ms;
    _ = look.observe(recent, slow);
    slow.asked_ms = later(5 * settle_ms).asked_ms;
    try std.testing.expect(!look.observe(recent, slow).settled);
    try std.testing.expect(look.observe(recent, later(12 * settle_ms)).settled);
}

test "file look: any change of number, size or date starts over and invalidates a settled file" {
    const recent = test_stat(test_start.real_ns);
    var changes: [4]Io.File.Stat = @splat(recent);
    changes[0].inode = 8;
    changes[1].size = 4;
    changes[2].mtime = .fromNanoseconds(test_start.real_ns + std.time.ns_per_day);
    changes[3].ctime = .fromNanoseconds(test_start.real_ns + std.time.ns_per_day);
    for (changes) |changed| {
        var look: Look = .{};
        _ = look.observe(recent, test_start);
        try std.testing.expect(look.observe(recent, later(settle_ms + 1)).settled);
        const restarted = look.observe(changed, later(60 * settle_ms));
        try std.testing.expectEqual(
            Look.Outcome{ .settled = false, .invalidates = true },
            restarted,
        );
        try std.testing.expect(!look.observe(changed, later(61 * settle_ms)).settled);
        try std.testing.expect(look.observe(changed, later(62 * settle_ms)).settled);
    }
}

test "file look: a file that keeps changing never settles and invalidates only once" {
    var look: Look = .{};
    var invalidations: u32 = 0;
    for (0..50) |step| {
        const now = later(@as(i64, @intCast(step)) * 1000);
        const outcome = look.observe(test_stat(now.real_ns), now);
        try std.testing.expect(!outcome.settled);
        invalidations += @intFromBool(outcome.invalidates);
    }
    try std.testing.expectEqual(@as(u32, 1), invalidations);
}
