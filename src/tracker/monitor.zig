const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const io_event = @import("../io/event.zig");
const job_pool = @import("../io/job_pool.zig");
const alerts = @import("../session/alerts.zig");
const tracker_status = @import("tracker_status.zig");

pub const Phase = enum(u32) { disabled, announcing, waiting, stopped };
pub const swarm_read_attempts_max = 8;
pub const scrape_all: u32 = std.math.maxInt(u32);

pub const Swarm = struct {
    complete: u32,
    incomplete: u32,
    downloaded: u32,
    observed_ms: i64,
};

pub const Snapshot = struct {
    phase: Phase,
    announces: u32,
    failures: u32,
    error_name: []const u8,
    scrapes: u32 = 0,
    scrape_failures: u32 = 0,
    swarm: ?Swarm = null,
};

pub const ScrapeRequest = struct { tracker_index: ?u8 };

pub const Monitor = struct {
    phase: std.atomic.Value(Phase) = .init(.disabled),
    announces: std.atomic.Value(u32) = .init(0),
    failures: std.atomic.Value(u32) = .init(0),
    failure: std.atomic.Value(u16) = .init(0),
    reannounce_requested: Io.Event = .unset,
    reannounce_pending: std.atomic.Value(bool) = .init(false),
    mirror: std.atomic.Value(?*Monitor) = .init(null),
    job: std.atomic.Value(?*job_pool.Entry) = .init(null),
    scrape_pending: std.atomic.Value(u32) = .init(0),
    landing_pending: std.atomic.Value(bool) = .init(false),
    alert_sink: ?*const alerts.Sink = null,
    board: ?*tracker_status.Board = null,
    scrapes: std.atomic.Value(u32) = .init(0),
    scrape_failures: std.atomic.Value(u32) = .init(0),
    swarm_revision: std.atomic.Value(u32) = .init(0),
    swarm_complete: std.atomic.Value(u32) = .init(0),
    swarm_incomplete: std.atomic.Value(u32) = .init(0),
    swarm_downloaded: std.atomic.Value(u32) = .init(0),
    swarm_observed_ms: std.atomic.Value(i64) = .init(0),

    pub fn scraped(self: *Monitor, value: Swarm) !void {
        const count = self.scrapes.load(.monotonic);
        if (count == std.math.maxInt(u32)) return error.CounterExhausted;
        const revision = self.swarm_revision.fetchAdd(1, .acq_rel);
        std.debug.assert(revision % 2 == 0);
        self.swarm_complete.store(value.complete, .monotonic);
        self.swarm_incomplete.store(value.incomplete, .monotonic);
        self.swarm_downloaded.store(value.downloaded, .monotonic);
        self.swarm_observed_ms.store(value.observed_ms, .monotonic);
        self.swarm_revision.store(revision +% 2, .release);
        self.scrapes.store(count + 1, .release);
    }

    pub fn scrape_failed(self: *Monitor) !void {
        const count = self.scrape_failures.load(.monotonic);
        if (count == std.math.maxInt(u32)) return error.CounterExhausted;
        self.scrape_failures.store(count + 1, .release);
    }

    pub fn swarm(self: *const Monitor) ?Swarm {
        if (self.scrapes.load(.acquire) == 0) return null;
        var value: Swarm = undefined;
        for (0..swarm_read_attempts_max) |_| {
            const before = self.swarm_revision.load(.acquire);
            value = .{
                .complete = self.swarm_complete.load(.acquire),
                .incomplete = self.swarm_incomplete.load(.acquire),
                .downloaded = self.swarm_downloaded.load(.acquire),
                .observed_ms = self.swarm_observed_ms.load(.acquire),
            };
            const after = self.swarm_revision.load(.monotonic);
            if (before == after and before % 2 == 0) return value;
        }
        return value;
    }

    pub fn request_reannounce(self: *Monitor, io: Io) !void {
        switch (self.phase.load(.acquire)) {
            .announcing, .waiting => self.wake(io, &self.reannounce_pending),
            .disabled, .stopped => return error.InvalidTrackerStatus,
        }
        const other = self.mirror.load(.acquire) orelse return;
        other.request_reannounce(io) catch {};
    }

    pub fn queue_reannounce(self: *Monitor, io: Io) bool {
        switch (self.phase.load(.acquire)) {
            .announcing, .waiting, .disabled => self.wake(io, &self.reannounce_pending),
            .stopped => return false,
        }
        return true;
    }

    pub fn request_scrape(self: *Monitor, io: Io, tracker_index: ?u8) !void {
        switch (self.phase.load(.acquire)) {
            .announcing, .waiting => {},
            .disabled, .stopped => return error.InvalidTrackerStatus,
        }
        const encoded: u32 = if (tracker_index) |index| @as(u32, index) + 1 else scrape_all;
        self.scrape_pending.store(encoded, .release);
        self.signal(io);
    }

    pub fn notify_board(self: *Monitor, io: Io) void {
        self.signal(io);
        const other = self.mirror.load(.acquire) orelse return;
        other.signal(io);
    }

    fn wake(self: *Monitor, io: Io, flag: *std.atomic.Value(bool)) void {
        flag.store(true, .release);
        self.signal(io);
    }

    fn signal(self: *Monitor, io: Io) void {
        self.reannounce_requested.set(io);
        const entry = self.job.load(.acquire) orelse return;
        entry.wake(io);
    }

    pub fn land(self: *Monitor, io: Io) void {
        self.wake(io, &self.landing_pending);
    }

    pub fn take_landing(self: *Monitor) void {
        if (!self.landing_pending.swap(false, .acq_rel)) return;
        if (!self.wake_pending()) self.reannounce_requested.reset();
    }

    pub fn take_reannounce(self: *Monitor) bool {
        if (!self.reannounce_pending.swap(false, .acq_rel)) return false;
        if (!self.wake_pending()) self.reannounce_requested.reset();
        return true;
    }

    pub fn take_scrape(self: *Monitor) ?ScrapeRequest {
        const encoded = self.scrape_pending.swap(0, .acq_rel);
        if (encoded == 0) return null;
        if (encoded == scrape_all) return .{ .tracker_index = null };
        return .{ .tracker_index = @intCast(encoded - 1) };
    }

    pub fn wake_pending(self: *const Monitor) bool {
        if (self.reannounce_pending.load(.acquire)) return true;
        if (self.scrape_pending.load(.acquire) != 0) return true;
        if (self.landing_pending.load(.acquire)) return true;
        const board = self.board orelse return false;
        return board.has_pending();
    }

    pub fn wait_until(self: *Monitor, io: Io, deadline_ms: i64) !void {
        while (true) {
            try io.checkCancel();
            if (self.wake_pending()) return;
            if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return;
            io_event.rearm(&self.reannounce_requested);
            if (self.wake_pending()) return;
            self.reannounce_requested.waitTimeout(io, .{ .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, deadline_ms) * std.time.ns_per_ms),
            } }) catch |err| {
                if (err != error.Timeout) return err;
            };
        }
    }

    pub fn success(self: *Monitor) !void {
        const count = self.announces.load(.monotonic);
        if (count == std.math.maxInt(u32)) return error.CounterExhausted;
        self.announces.store(count + 1, .release);
        self.failure.store(0, .release);
    }

    pub fn failed(self: *Monitor, err: anyerror) !void {
        self.failure.store(@intFromError(err), .release);
        const count = self.failures.load(.monotonic);
        if (count == std.math.maxInt(u32)) return error.CounterExhausted;
        self.failures.store(count + 1, .release);
    }

    pub fn snapshot(self: *const Monitor) Snapshot {
        const failure = self.failure.load(.acquire);
        return .{
            .phase = self.phase.load(.acquire),
            .announces = self.announces.load(.acquire),
            .failures = self.failures.load(.acquire),
            .error_name = if (failure == 0) "" else @errorName(@errorFromInt(failure)),
            .scrapes = self.scrapes.load(.acquire),
            .scrape_failures = self.scrape_failures.load(.acquire),
            .swarm = self.swarm(),
        };
    }
};

test "tracker monitor: failures remain visible and exhausted counters never wrap" {
    var monitor: Monitor = .{};
    try monitor.failed(error.Timeout);
    try std.testing.expectEqualStrings("Timeout", monitor.snapshot().error_name);
    try monitor.success();
    try std.testing.expectEqualStrings("", monitor.snapshot().error_name);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().announces);
    monitor.announces.store(std.math.maxInt(u32), .monotonic);
    try std.testing.expectError(error.CounterExhausted, monitor.success());
    monitor.failures.store(std.math.maxInt(u32), .monotonic);
    try std.testing.expectError(error.CounterExhausted, monitor.failed(error.TrackerFailure));
    try std.testing.expectEqual(std.math.maxInt(u32), monitor.snapshot().failures);
}

test "tracker reannounce: queued requests survive until the service starts" {
    const io = testing_io;
    var monitor: Monitor = .{};
    try std.testing.expect(monitor.queue_reannounce(io));
    monitor.phase.store(.announcing, .release);
    try monitor.wait_until(io, std.math.maxInt(i64));
    try std.testing.expect(monitor.take_reannounce());
    monitor.phase.store(.stopped, .release);
    try std.testing.expect(!monitor.queue_reannounce(io));
    try std.testing.expect(!monitor.take_reannounce());
}

test "tracker reannounce: inactive services reject requests and active requests coalesce" {
    const io = testing_io;
    var monitor: Monitor = .{};
    try std.testing.expectError(error.InvalidTrackerStatus, monitor.request_reannounce(io));
    for ([_]Phase{ .announcing, .waiting }) |phase| {
        monitor.phase.store(phase, .release);
        for (0..3) |_| try monitor.request_reannounce(io);
        try monitor.wait_until(io, std.math.maxInt(i64));
        try std.testing.expect(monitor.take_reannounce());
        try std.testing.expect(!monitor.take_reannounce());
    }
    try monitor.wait_until(io, Io.Clock.awake.now(io).toMilliseconds());
    monitor.phase.store(.stopped, .release);
    try std.testing.expectError(error.InvalidTrackerStatus, monitor.request_reannounce(io));
    try std.testing.expect(!monitor.take_reannounce());
}

test "tracker reannounce: a hybrid mirror announcer receives the same manual request" {
    const io = testing_io;
    var primary: Monitor = .{};
    var mirror: Monitor = .{};
    primary.phase.store(.waiting, .release);
    mirror.phase.store(.waiting, .release);
    primary.mirror.store(&mirror, .release);
    try primary.request_reannounce(io);
    try std.testing.expect(primary.take_reannounce());
    try std.testing.expect(mirror.take_reannounce());
    mirror.phase.store(.stopped, .release);
    try primary.request_reannounce(io);
    try std.testing.expect(!mirror.take_reannounce());
}

const ReannounceClock = struct {
    now_ms: i64 = 0,
    wakes: u32 = 0,
    canceled: bool = false,

    fn now(context: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        const self: *ReannounceClock = @ptrCast(@alignCast(context.?));
        return .fromNanoseconds(@as(i96, self.now_ms) * std.time.ns_per_ms);
    }

    fn check_cancel(context: ?*anyopaque) Io.Cancelable!void {
        const self: *ReannounceClock = @ptrCast(@alignCast(context.?));
        if (self.canceled) return error.Canceled;
    }

    fn wait(context: ?*anyopaque, _: *const u32, _: u32, _: Io.Timeout) Io.Cancelable!void {
        const self: *ReannounceClock = @ptrCast(@alignCast(context.?));
        self.now_ms += 1;
        self.wakes += 1;
    }
};

test "tracker reannounce: spurious waits preserve absolute expiry and cancellation" {
    var clock: ReannounceClock = .{};
    var vtable = testing_io.vtable.*;
    vtable.now = ReannounceClock.now;
    vtable.checkCancel = ReannounceClock.check_cancel;
    vtable.futexWait = ReannounceClock.wait;
    const io = Io{ .userdata = &clock, .vtable = &vtable };
    var monitor: Monitor = .{};
    try monitor.wait_until(io, 5);
    try std.testing.expectEqual(@as(i64, 5), clock.now_ms);
    try std.testing.expectEqual(@as(u32, 5), clock.wakes);
    try std.testing.expect(!monitor.take_reannounce());
    clock.canceled = true;
    try std.testing.expectError(error.Canceled, monitor.wait_until(io, 10));
    try std.testing.expectEqual(@as(u32, 5), clock.wakes);
}

test "tracker monitor: scrape statistics publish consistent swarm snapshots" {
    var monitor: Monitor = .{};
    try std.testing.expect(monitor.snapshot().swarm == null);
    try monitor.scraped(.{ .complete = 3, .incomplete = 4, .downloaded = 5, .observed_ms = 6 });
    try monitor.scraped(.{ .complete = 7, .incomplete = 8, .downloaded = 9, .observed_ms = 10 });
    const snapshot = monitor.snapshot();
    try std.testing.expectEqual(@as(u32, 2), snapshot.scrapes);
    try std.testing.expectEqualDeep(
        Swarm{ .complete = 7, .incomplete = 8, .downloaded = 9, .observed_ms = 10 },
        snapshot.swarm.?,
    );
    try std.testing.expectEqual(@as(u32, 4), monitor.swarm_revision.load(.acquire));
    monitor.scrapes.store(std.math.maxInt(u32), .monotonic);
    try std.testing.expectError(
        error.CounterExhausted,
        monitor.scraped(.{ .complete = 0, .incomplete = 0, .downloaded = 0, .observed_ms = 0 }),
    );
    try std.testing.expectEqual(@as(u32, 7), monitor.snapshot().swarm.?.complete);
    try monitor.scrape_failed();
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().scrape_failures);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().failures);
}
