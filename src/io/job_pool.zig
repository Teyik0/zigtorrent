const std = @import("std");
const testing_io = @import("testing.zig").io();
const Io = std.Io;

pub const jobs_max = 512;
pub const spawn_retry_ms = 5;
pub const never_ms = std.math.maxInt(i64);

pub const Outcome = union(enum) { parked_until_ms: i64, finished };

pub const Job = struct {
    context: *anyopaque,
    step: *const fn (context: *anyopaque, entry: *Entry, io: Io) Outcome,
};

const State = enum { free, parked, ready, running, finished, closing };

pub const Entry = struct {
    pool: *Pool = undefined,
    job: Job = undefined,
    state: State = .free,
    wake_pending: bool = false,
    deadline_ms: i64 = never_ms,
    future: ?Io.Future(void) = null,

    pub fn wake(self: *Entry, io: Io) void {
        const pool = self.pool;
        pool.mutex.lockUncancelable(io);
        switch (self.state) {
            .parked => self.state = .ready,
            .running => self.wake_pending = true,
            .free, .ready, .finished, .closing => {},
        }
        pool.mutex.unlock(io);
        pool.signal(io);
    }

    pub fn cancel(self: *Entry, io: Io) void {
        const pool = self.pool;
        pool.mutex.lockUncancelable(io);
        std.debug.assert(self.state != .free and self.state != .closing);
        self.state = .closing;
        var future = self.future;
        self.future = null;
        pool.mutex.unlock(io);
        if (future) |*value| value.cancel(io);
        pool.mutex.lockUncancelable(io);
        self.state = .free;
        pool.active -= 1;
        var scheduler = if (pool.active == 0) pool.scheduler else null;
        if (pool.active == 0) pool.scheduler = null;
        pool.mutex.unlock(io);
        if (scheduler) |*value| value.cancel(io);
    }

    fn run(self: *Entry, io: Io) void {
        const outcome = self.job.step(self.job.context, self, io);
        const pool = self.pool;
        pool.mutex.lockUncancelable(io);
        defer pool.mutex.unlock(io);
        if (self.state != .running) return;
        switch (outcome) {
            .finished => self.state = .finished,
            .parked_until_ms => |deadline_ms| {
                self.deadline_ms = deadline_ms;
                self.state = if (self.wake_pending) .ready else .parked;
            },
        }
        self.wake_pending = false;
        pool.signal(io);
    }
};

pub const Pool = struct {
    mutex: Io.Mutex = .init,
    changes: std.atomic.Value(u32) = .init(0),
    entries: [jobs_max]Entry = undefined,
    used: usize = 0,
    active: usize = 0,
    scheduler: ?Io.Future(void) = null,

    pub fn add(self: *Pool, io: Io, job: Job) !*Entry {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const index = self.free_index() orelse return error.ConcurrencyUnavailable;
        if (self.scheduler == null) self.scheduler = try io.concurrent(schedule, .{ self, io });
        const entry = &self.entries[index];
        entry.* = .{ .pool = self, .job = job, .state = .ready };
        self.used = @max(self.used, index + 1);
        self.active += 1;
        self.signal(io);
        return entry;
    }

    fn free_index(self: *const Pool) ?usize {
        for (self.entries[0..self.used], 0..) |*entry, index| {
            if (entry.state == .free) return index;
        }
        if (self.used == jobs_max) return null;
        return self.used;
    }

    pub fn close(self: *Pool, io: Io) void {
        if (self.scheduler) |*future| future.cancel(io);
        self.scheduler = null;
        for (self.entries[0..self.used]) |entry| std.debug.assert(entry.state == .free);
    }

    fn signal(self: *Pool, io: Io) void {
        _ = self.changes.fetchAdd(1, .release);
        io.futexWake(u32, &self.changes.raw, std.math.maxInt(u32));
    }

    fn schedule(self: *Pool, io: Io) void {
        while (true) {
            io.checkCancel() catch return;
            const observed = self.changes.load(.acquire);
            const deadline_ms = self.launch_due(io);
            const timeout: Io.Timeout = if (deadline_ms == never_ms) .none else .{ .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, deadline_ms) * std.time.ns_per_ms),
            } };
            io.futexWaitTimeout(u32, &self.changes.raw, observed, timeout) catch return;
        }
    }

    fn launch_due(self: *Pool, io: Io) i64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const now_ms = Io.Clock.awake.now(io).toMilliseconds();
        var earliest_ms: i64 = never_ms;
        for (self.entries[0..self.used]) |*entry| {
            if (entry.state == .parked and entry.deadline_ms <= now_ms) entry.state = .ready;
            if (entry.state == .parked) earliest_ms = @min(earliest_ms, entry.deadline_ms);
            if (entry.state != .ready) continue;
            if (launch(entry, io)) continue;
            earliest_ms = @min(earliest_ms, now_ms + spawn_retry_ms);
        }
        return earliest_ms;
    }

    fn launch(entry: *Entry, io: Io) bool {
        if (entry.future) |*future| future.await(io);
        entry.future = null;
        entry.state = .running;
        entry.future = io.concurrent(Entry.run, .{ entry, io }) catch {
            entry.state = .ready;
            return false;
        };
        return true;
    }
};

const Probe = struct {
    steps: std.atomic.Value(u32) = .init(0),
    deadline_ms: i64 = never_ms,
    blocked: bool = false,
    canceled: std.atomic.Value(bool) = .init(false),
    finishes: bool = false,

    fn job(self: *Probe) Job {
        return .{ .context = self, .step = step };
    }

    fn step(context: *anyopaque, _: *Entry, io: Io) Outcome {
        const self: *Probe = @ptrCast(@alignCast(context));
        _ = self.steps.fetchAdd(1, .acq_rel);
        if (self.blocked) io.sleep(.fromSeconds(30), .awake) catch {
            self.canceled.store(true, .release);
            return .finished;
        };
        if (self.finishes) return .finished;
        return .{ .parked_until_ms = self.deadline_ms };
    }

    fn expect_steps(self: *Probe, io: Io, count: u32) !void {
        for (0..2000) |_| {
            if (self.steps.load(.acquire) >= count) return;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.TestUnexpectedResult;
    }
};

test "job pool: blocked jobs never delay others and parked jobs wake once per signal" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var stuck: [4]Probe = @splat(.{ .blocked = true });
    var stuck_entries: [4]*Entry = undefined;
    for (&stuck, &stuck_entries) |*probe, *entry| entry.* = try pool.add(io, probe.job());
    defer for (stuck_entries) |entry| entry.cancel(io);
    var quick: Probe = .{};
    const entry = try pool.add(io, quick.job());
    try quick.expect_steps(io, 1);
    try io.sleep(.fromMilliseconds(20), .awake);
    try std.testing.expectEqual(@as(u32, 1), quick.steps.load(.acquire));
    entry.wake(io);
    try quick.expect_steps(io, 2);
    entry.cancel(io);
    entry.wake(io);
    try io.sleep(.fromMilliseconds(20), .awake);
    try std.testing.expectEqual(@as(u32, 2), quick.steps.load(.acquire));
}

test "job pool: deadlines rerun a job, finished jobs stay idle and cancel joins a running step" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var timed: Probe = .{ .deadline_ms = 0 };
    const timed_entry = try pool.add(io, timed.job());
    try timed.expect_steps(io, 3);
    timed_entry.cancel(io);
    var finished: Probe = .{ .finishes = true };
    const finished_entry = try pool.add(io, finished.job());
    try finished.expect_steps(io, 1);
    finished_entry.wake(io);
    try io.sleep(.fromMilliseconds(20), .awake);
    try std.testing.expectEqual(@as(u32, 1), finished.steps.load(.acquire));
    finished_entry.cancel(io);
    var running: Probe = .{ .blocked = true };
    const running_entry = try pool.add(io, running.job());
    try running.expect_steps(io, 1);
    running_entry.cancel(io);
    try std.testing.expect(running.canceled.load(.acquire));
}
