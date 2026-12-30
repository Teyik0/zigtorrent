const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const job_pool = @import("../io/job_pool.zig");
const Io = std.Io;

pub const helpers_max = 3;
pub const jobs_max = 8;
const linger_ms = 50;
const assist_wait_ms = 5;

pub fn Queue(comptime Job: type) type {
    return struct {
        const Self = @This();

        pub const Runner = struct {
            context: *anyopaque,
            run: *const fn (context: *anyopaque, job: Job) void,
        };
        const Phase = enum { parked, lingering, running };
        const Helper = struct {
            queue: *Self = undefined,
            entry: ?*job_pool.Entry = null,
            phase: Phase = .parked,
        };

        mutex: Io.Mutex = .init,
        runner: Runner = undefined,
        helpers: [helpers_max]Helper = @splat(.{}),
        pool: ?*job_pool.Pool = null,
        jobs: [jobs_max]Job = undefined,
        jobs_limit: u8 = 0,
        head: u8 = 0,
        len: u8 = 0,
        running: u8 = 0,
        arrivals: std.atomic.Value(u32) = .init(0),
        progress: std.atomic.Value(u32) = .init(0),

        pub const Open = struct { pool: ?*job_pool.Pool, runner: Runner, jobs_limit: u8 };

        pub fn open(self: *Self, options: Open) void {
            self.* = .{ .runner = options.runner, .pool = options.pool };
            for (&self.helpers) |*helper| helper.queue = self;
            if (options.pool != null) self.jobs_limit = @min(options.jobs_limit, jobs_max);
        }

        fn summon(self: *Self, io: Io) error{ConcurrencyUnavailable}!?*job_pool.Entry {
            var parked: ?*Helper = null;
            var lingering: u8 = 0;
            var running: u8 = 0;
            for (&self.helpers) |*helper| switch (helper.phase) {
                .parked => parked = parked orelse helper,
                .lingering => lingering += 1,
                .running => running += 1,
            };
            if (self.len <= lingering) return null;
            const helper = parked orelse return null;
            if (helper.entry == null) {
                const job: job_pool.Job = .{ .context = helper, .step = step };
                helper.entry = self.pool.?.add(io, job) catch
                    return if (lingering + running == 0) error.ConcurrencyUnavailable else null;
                helper.phase = .running;
                return null;
            }
            helper.phase = .running;
            return helper.entry;
        }

        pub fn close(self: *Self, io: Io, drain: bool) void {
            if (drain) while (self.assist(io)) {};
            self.drop_waiting(io);
            for (&self.helpers) |*helper| {
                if (helper.entry) |entry| entry.cancel(io);
                helper.entry = null;
            }
            self.jobs_limit = 0;
        }

        fn drop_waiting(self: *Self, io: Io) void {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.len = 0;
        }

        pub fn push(self: *Self, io: Io, job: Job) bool {
            var woken: ?*job_pool.Entry = null;
            {
                self.mutex.lockUncancelable(io);
                defer self.mutex.unlock(io);
                if (self.len >= self.jobs_limit) return false;
                self.jobs[(self.head + self.len) % jobs_max] = job;
                self.len += 1;
                woken = self.summon(io) catch {
                    self.len -= 1;
                    return false;
                };
            }
            _ = self.arrivals.fetchAdd(1, .release);
            io.futexWake(u32, &self.arrivals.raw, 1);
            if (woken) |entry| entry.wake(io);
            return true;
        }

        pub fn assist(self: *Self, io: Io) bool {
            io.checkCancel() catch {
                io.recancel();
                return false;
            };
            const observed = self.progress.load(.acquire);
            if (self.take(io, null, .running)) |job| {
                self.run_job(io, job);
                return true;
            }
            if (!self.busy(io)) return false;
            io.futexWaitTimeout(u32, &self.progress.raw, observed, .{ .duration = .{
                .raw = .fromMilliseconds(assist_wait_ms),
                .clock = .awake,
            } }) catch {
                io.recancel();
                return false;
            };
            return true;
        }

        pub fn busy(self: *Self, io: Io) bool {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            return self.len != 0 or self.running != 0;
        }

        fn take(self: *Self, io: Io, helper: ?*Helper, otherwise: Phase) ?Job {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            if (helper) |own| own.phase = if (self.len == 0) otherwise else .running;
            if (self.len == 0) return null;
            const job = self.jobs[self.head];
            self.head = (self.head + 1) % jobs_max;
            self.len -= 1;
            self.running += 1;
            return job;
        }

        fn run_job(self: *Self, io: Io, job: Job) void {
            const protection = io.swapCancelProtection(.blocked);
            self.runner.run(self.runner.context, job);
            _ = io.swapCancelProtection(protection);
            self.mutex.lockUncancelable(io);
            self.running -= 1;
            self.mutex.unlock(io);
            _ = self.progress.fetchAdd(1, .release);
            io.futexWake(u32, &self.progress.raw, std.math.maxInt(u32));
        }

        fn step(context: *anyopaque, _: *job_pool.Entry, io: Io) job_pool.Outcome {
            const helper: *Helper = @ptrCast(@alignCast(context));
            const self = helper.queue;
            var lingered = false;
            while (true) {
                const observed = self.arrivals.load(.acquire);
                if (self.take(io, helper, if (lingered) .parked else .lingering)) |job| {
                    lingered = false;
                    self.run_job(io, job);
                    continue;
                }
                if (lingered) return .{ .parked_until_ms = job_pool.never_ms };
                lingered = true;
                io.futexWaitTimeout(u32, &self.arrivals.raw, observed, .{ .duration = .{
                    .raw = .fromMilliseconds(linger_ms),
                    .clock = .awake,
                } }) catch {};
            }
        }
    };
}

const Counter = struct {
    sum: std.atomic.Value(u32) = .init(0),

    fn run(context: *anyopaque, job: u32) void {
        const self: *Counter = @ptrCast(@alignCast(context));
        _ = self.sum.fetchAdd(job, .acq_rel);
    }
};

test "verify queue: without helpers every push is refused and nothing is pending" {
    var counter: Counter = .{};
    var queue: Queue(u32) = .{};
    queue.open(.{
        .pool = null,
        .runner = .{ .context = &counter, .run = Counter.run },
        .jobs_limit = 4,
    });
    try std.testing.expect(!queue.push(testing_io, 1));
    try std.testing.expect(!queue.assist(testing_io));
    queue.close(testing_io, true);
}

test "verify queue: helpers start on demand and only when the ones at hand are busy" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var counter: Counter = .{};
    var queue: Queue(u32) = .{};
    queue.open(.{
        .pool = pool,
        .runner = .{ .context = &counter, .run = Counter.run },
        .jobs_limit = 4,
    });
    try std.testing.expectEqual(@as(usize, 0), pool.active);
    for (1..5) |sum| {
        try std.testing.expect(queue.push(io, 1));
        while (counter.sum.load(.acquire) != sum) try io.sleep(.fromMilliseconds(1), .awake);
        try io.sleep(.fromMilliseconds(5), .awake);
        try std.testing.expectEqual(@as(usize, 1), pool.active);
    }
    queue.close(io, true);
}

const SlowJob = struct {
    started: Io.Event = .unset,
    interrupted: bool = false,
    runs: u32 = 0,
    queue: Queue(u32) = .{},

    fn run(context: *anyopaque, _: u32) void {
        const self: *SlowJob = @ptrCast(@alignCast(context));
        self.runs += 1;
        self.started.set(testing_io);
        testing_io.sleep(.fromMilliseconds(200), .awake) catch {
            self.interrupted = true;
        };
    }

    fn help(self: *SlowJob) Io.Cancelable!void {
        while (self.queue.assist(testing_io)) {}
        try testing_io.checkCancel();
    }
};

test "verify queue: a caller canceled during a job finishes only that job and stays canceled" {
    const io = testing_io;
    var slow: SlowJob = .{};
    slow.queue.open(.{
        .pool = null,
        .runner = .{ .context = &slow, .run = SlowJob.run },
        .jobs_limit = 1,
    });
    slow.queue.len = 3;
    slow.queue.jobs[0..3].* = .{ 1, 2, 3 };
    var helping = try io.concurrent(SlowJob.help, .{&slow});
    slow.started.waitUncancelable(io);
    try std.testing.expectError(error.Canceled, helping.cancel(io));
    try std.testing.expect(!slow.interrupted);
    try std.testing.expectEqual(@as(u32, 1), slow.runs);
    try std.testing.expectEqual(@as(u8, 2), slow.queue.len);
}

const HeldJob = struct {
    released: Io.Event = .unset,
    runs: std.atomic.Value(u32) = .init(0),
    queue: Queue(u32) = .{},

    fn run(context: *anyopaque, _: u32) void {
        const self: *HeldJob = @ptrCast(@alignCast(context));
        _ = self.runs.fetchAdd(1, .acq_rel);
        self.released.waitUncancelable(testing_io);
    }

    fn waiting(self: *HeldJob) u8 {
        self.queue.mutex.lockUncancelable(testing_io);
        defer self.queue.mutex.unlock(testing_io);
        return self.queue.len;
    }

    fn release_once_dropped(self: *HeldJob) void {
        defer self.released.set(testing_io);
        for (0..2000) |_| {
            if (self.waiting() == 0) return;
            testing_io.sleep(.fromMilliseconds(1), .awake) catch return;
        }
    }
};

test "verify queue: closing without draining waits for the running jobs only" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var held: HeldJob = .{};
    held.queue.open(.{
        .pool = pool,
        .runner = .{ .context = &held, .run = HeldJob.run },
        .jobs_limit = jobs_max,
    });
    for (0..jobs_max) |_| try std.testing.expect(held.queue.push(io, 1));
    while (held.runs.load(.acquire) != helpers_max) try io.sleep(.fromMilliseconds(1), .awake);
    var releasing = try io.concurrent(HeldJob.release_once_dropped, .{&held});
    defer releasing.await(io);
    held.queue.close(io, false);
    try std.testing.expectEqual(@as(u32, helpers_max), held.runs.load(.acquire));
}

test "verify queue: helpers and assisting callers run every accepted job once" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var counter: Counter = .{};
    var queue: Queue(u32) = .{};
    queue.open(.{
        .pool = pool,
        .runner = .{ .context = &counter, .run = Counter.run },
        .jobs_limit = 3,
    });
    var expected: u32 = 0;
    for (1..200) |value| {
        if (value % 50 == 0) try io.sleep(.fromMilliseconds(2 * linger_ms), .awake);
        const job: u32 = @intCast(value);
        while (!queue.push(io, job)) _ = queue.assist(io);
        expected += job;
    }
    queue.close(io, true);
    try std.testing.expectEqual(expected, counter.sum.load(.acquire));
}
