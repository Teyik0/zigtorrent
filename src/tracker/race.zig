const std = @import("std");
const Io = std.Io;
const lazy_memory = @import("../io/lazy_memory.zig");
const announcer = @import("announcer.zig");
const reputation = @import("reputation.zig");

pub const attempts_max = 32;
pub const crowd_max = 3;
pub const head_start_ms_default: i64 = 1000;

pub const Attempt = struct {
    busy: bool = false,
    finished: std.atomic.Value(bool) = .init(false),
    future: ?Io.Future(void) = null,
    crowd: *Crowd = undefined,
    tracker: ?reputation.Tracker = null,
    slot: u8 = 0,
    interval: anyerror!u32 = 0,

    pub fn finish(self: *Attempt, io: Io) void {
        const crowd = self.crowd;
        self.finished.store(true, .release);
        _ = crowd.changes.fetchAdd(1, .release);
        io.futexWake(u32, &crowd.changes.raw, 1);
    }

    fn join(self: *Attempt, io: Io, cancel: bool) void {
        if (self.future) |*future| if (cancel) future.cancel(io) else future.await(io);
        self.future = null;
    }
};

pub const Table = struct {
    mutex: Io.Mutex = .init,
    attempts: [attempts_max]Attempt = @splat(.{}),
    seeds: []announcer.Workspace = &.{},
    head_start_ms: i64 = head_start_ms_default,
    active: u32 = 0,
    active_max: u32 = 0,

    pub fn init(allocator: std.mem.Allocator) !Table {
        std.debug.assert(lazy_memory.zeroed(allocator));
        return .{
            .seeds = try lazy_memory.reserve(allocator, announcer.Workspace, attempts_max),
        };
    }

    pub fn deinit(self: *Table, allocator: std.mem.Allocator) void {
        std.debug.assert(self.active == 0);
        lazy_memory.free(allocator, self.seeds);
        self.* = .{};
    }

    pub fn claim(self: *Table, io: Io) ?*Attempt {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.seeds.len == 0) return null;
        for (&self.attempts, self.seeds) |*attempt, *seed| {
            if (attempt.busy) continue;
            lazy_memory.commit(std.mem.asBytes(seed)) catch return null;
            attempt.* = .{ .busy = true };
            self.active += 1;
            self.active_max = @max(self.active_max, self.active);
            return attempt;
        }
        return null;
    }

    pub fn release(self: *Table, io: Io, attempt: *Attempt) void {
        std.debug.assert(attempt.future == null);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        lazy_memory.decommit(std.mem.asBytes(self.workspace(attempt)));
        attempt.busy = false;
        self.active -= 1;
    }

    pub fn workspace(self: *const Table, attempt: *const Attempt) *announcer.Workspace {
        const offset = @intFromPtr(attempt) - @intFromPtr(&self.attempts[0]);
        return &self.seeds[offset / @sizeOf(Attempt)];
    }
};

pub const Crowd = struct {
    changes: std.atomic.Value(u32) = .init(0),
    attempts: [crowd_max]?*Attempt = @splat(null),
    start_ms: i64 = 0,

    pub fn flying(self: *const Crowd) u32 {
        var count: u32 = 0;
        for (self.attempts) |entry| count += @intFromBool(entry != null);
        return count;
    }

    pub fn holds(self: *const Crowd, tracker: ?reputation.Tracker) bool {
        for (self.attempts) |entry| {
            const attempt = entry orelse continue;
            if (attempt.tracker == tracker) return true;
        }
        return false;
    }

    pub fn start(
        self: *Crowd,
        io: Io,
        attempt: *Attempt,
        function: anytype,
        arguments: anytype,
    ) !void {
        const place = std.mem.indexOfScalar(?*Attempt, &self.attempts, null) orelse
            return error.ConcurrencyUnavailable;
        attempt.crowd = self;
        attempt.future = try io.concurrent(function, arguments);
        self.attempts[place] = attempt;
    }

    pub fn take_finished(self: *Crowd, io: Io) ?*Attempt {
        for (&self.attempts) |*entry| {
            const attempt = entry.* orelse continue;
            if (!attempt.finished.load(.acquire)) continue;
            attempt.join(io, false);
            entry.* = null;
            return attempt;
        }
        return null;
    }

    pub fn take_canceled(self: *Crowd, io: Io) ?*Attempt {
        for (&self.attempts) |*entry| {
            const attempt = entry.* orelse continue;
            attempt.join(io, true);
            entry.* = null;
            return attempt;
        }
        return null;
    }

    pub fn wait(self: *Crowd, io: Io, timeout: Io.Timeout) Io.Cancelable!void {
        const observed = self.changes.load(.acquire);
        for (self.attempts) |entry| {
            const attempt = entry orelse continue;
            if (attempt.finished.load(.acquire)) return;
        }
        try io.futexWaitTimeout(u32, &self.changes.raw, observed, timeout);
    }
};

test "tracker race: the table lends 32 attempts and takes them back" {
    const io = @import("../io/testing.zig").io();
    const allocator = std.heap.page_allocator;
    var table: Table = try .init(allocator);
    defer table.deinit(allocator);
    errdefer std.debug.print("{d} bytes for each attempt\n", .{@sizeOf(announcer.Workspace)});
    var taken: [attempts_max]*Attempt = undefined;
    for (&taken) |*attempt| attempt.* = table.claim(io) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(?*Attempt, null), table.claim(io));
    table.release(io, taken[7]);
    try std.testing.expectEqual(@as(?*Attempt, taken[7]), table.claim(io));
    for (taken) |attempt| table.release(io, attempt);
    try std.testing.expectEqual(@as(u32, 0), table.active);
    try std.testing.expectEqual(@as(u32, attempts_max), table.active_max);
}
