const std = @import("std");
const Io = std.Io;
const lazy_memory = @import("../io/lazy_memory.zig");
const announcer = @import("announcer.zig");
const reputation = @import("reputation.zig");
const download_race = @import("download_race.zig");

pub const attempts_max = 32;
pub const crowd_max = 3;
pub const lone_max = attempts_max / 4;
pub const head_start_ms_default: i64 = 1000;

const Kind = enum { seed, download };

pub const Attempt = struct {
    busy: bool = false,
    kind: Kind = .seed,
    lone: bool = false,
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
        io.futexWake(u32, &crowd.changes.raw, std.math.maxInt(u32));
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
    flights: []download_race.Flight = &.{},
    head_start_ms: i64 = head_start_ms_default,
    active: u32 = 0,
    active_max: u32 = 0,

    pub fn init(allocator: std.mem.Allocator) !Table {
        std.debug.assert(lazy_memory.zeroed(allocator));
        const seeds = try lazy_memory.reserve(allocator, announcer.Workspace, attempts_max);
        errdefer lazy_memory.free(allocator, seeds);
        return .{
            .seeds = seeds,
            .flights = try lazy_memory.reserve(allocator, download_race.Flight, attempts_max),
        };
    }

    pub fn deinit(self: *Table, allocator: std.mem.Allocator) void {
        std.debug.assert(self.active == 0);
        lazy_memory.free(allocator, self.seeds);
        lazy_memory.free(allocator, self.flights);
        self.* = .{};
    }

    pub fn claim(self: *Table, io: Io) ?*Attempt {
        return self.claim_kind(io, .seed, false);
    }

    pub fn claim_download(self: *Table, io: Io, lone: bool) ?*Attempt {
        return self.claim_kind(io, .download, lone);
    }

    fn lone_count(self: *const Table) usize {
        var count: usize = 0;
        for (&self.attempts) |*attempt| count += @intFromBool(attempt.busy and attempt.lone);
        return count;
    }

    fn claim_kind(self: *Table, io: Io, kind: Kind, lone: bool) ?*Attempt {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.seeds.len == 0) return null;
        if (lone and self.lone_count() >= lone_max) return null;
        for (&self.attempts) |*attempt| {
            if (attempt.busy) continue;
            attempt.* = .{ .kind = kind, .lone = lone };
            lazy_memory.commit(self.memory(attempt)) catch return null;
            attempt.busy = true;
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
        lazy_memory.decommit(self.memory(attempt));
        attempt.busy = false;
        self.active -= 1;
    }

    fn memory(self: *const Table, attempt: *const Attempt) []u8 {
        return switch (attempt.kind) {
            .seed => std.mem.asBytes(self.workspace(attempt)),
            .download => std.mem.asBytes(self.flight(attempt)),
        };
    }

    fn index_of(self: *const Table, attempt: *const Attempt) usize {
        return (@intFromPtr(attempt) - @intFromPtr(&self.attempts[0])) / @sizeOf(Attempt);
    }

    pub fn workspace(self: *const Table, attempt: *const Attempt) *announcer.Workspace {
        return &self.seeds[self.index_of(attempt)];
    }

    pub fn flight(self: *const Table, attempt: *const Attempt) *download_race.Flight {
        return &self.flights[self.index_of(attempt)];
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
        try self.wait_change(io, observed, timeout);
    }

    pub fn wait_change(
        self: *Crowd,
        io: Io,
        observed: u32,
        timeout: Io.Timeout,
    ) Io.Cancelable!void {
        try io.futexWaitTimeout(u32, &self.changes.raw, observed, timeout);
    }
};

test "tracker race: the table lends 32 attempts and takes them back" {
    const io = @import("../io/testing.zig").io();
    const allocator = std.heap.page_allocator;
    var table: Table = try .init(allocator);
    defer table.deinit(allocator);
    std.debug.print("seed attempt {d} bytes, download attempt {d} bytes\n", .{
        @sizeOf(announcer.Workspace),
        @sizeOf(download_race.Flight),
    });
    var taken: [attempts_max]*Attempt = undefined;
    for (&taken) |*attempt| attempt.* = table.claim(io) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(?*Attempt, null), table.claim(io));
    table.release(io, taken[7]);
    try std.testing.expectEqual(@as(?*Attempt, taken[7]), table.claim(io));
    for (taken) |attempt| table.release(io, attempt);
    try std.testing.expectEqual(@as(u32, 0), table.active);
    try std.testing.expectEqual(@as(u32, attempts_max), table.active_max);
}

test "tracker race: downloads with one tracker take a quarter of the table" {
    const io = @import("../io/testing.zig").io();
    const allocator = std.heap.page_allocator;
    var table: Table = try .init(allocator);
    defer table.deinit(allocator);
    var taken: [attempts_max]*Attempt = undefined;
    for (taken[0..lone_max]) |*attempt|
        attempt.* = table.claim_download(io, true) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(?*Attempt, null), table.claim_download(io, true));
    for (taken[lone_max..]) |*attempt|
        attempt.* = table.claim_download(io, false) orelse return error.TestUnexpectedResult;
    table.release(io, taken[0]);
    try std.testing.expectEqual(@as(?*Attempt, taken[0]), table.claim_download(io, true));
    for (taken) |attempt| table.release(io, attempt);
}

test {
    _ = @import("race_test.zig");
}
