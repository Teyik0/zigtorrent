const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const io_event = @import("../io/event.zig");

pub const counter_attempts_max = 64;

pub const Phase = enum(u32) { disabled, looking_up, announcing, waiting, stopped };
pub const Snapshot = struct {
    phase: Phase,
    lookups: u32,
    announces: u32,
    failures: u32,
    error_name: []const u8,
};

pub const Monitor = struct {
    phase: std.atomic.Value(Phase) = .init(.disabled),
    peer_phase: std.atomic.Value(Phase) = .init(.disabled),
    peer_lookups_active: std.atomic.Value(u32) = .init(0),
    lookups: std.atomic.Value(u32) = .init(0),
    announces: std.atomic.Value(u32) = .init(0),
    failures: std.atomic.Value(u32) = .init(0),
    failure: std.atomic.Value(u16) = .init(0),

    reannounce_requested: Io.Event = .unset,
    peer_refresh_active: std.atomic.Value(bool) = .init(false),
    peer_refresh_requested: std.atomic.Value(bool) = .init(false),
    peer_refresh_wake: Io.Event = .unset,

    pub fn request_reannounce(self: *Monitor, io: Io) bool {
        switch (self.phase.load(.acquire)) {
            .looking_up, .announcing, .waiting => self.reannounce_requested.set(io),
            .disabled, .stopped => {
                if (!self.peer_refresh_active.load(.acquire)) return false;
                self.peer_refresh_requested.store(true, .release);
                self.peer_refresh_wake.set(io);
            },
        }
        return true;
    }

    pub fn take_reannounce(self: *Monitor) bool {
        if (!self.reannounce_requested.isSet()) return false;
        self.reannounce_requested.reset();
        return true;
    }

    pub fn wait_peer_refresh(self: *Monitor, io: Io, deadline_ms: i64) !bool {
        while (true) {
            try io.checkCancel();
            io_event.rearm(&self.peer_refresh_wake);
            if (self.peer_refresh_requested.swap(false, .acq_rel)) return true;
            if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return false;
            self.peer_refresh_wake.waitTimeout(io, .{ .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, deadline_ms) * std.time.ns_per_ms),
            } }) catch |err| {
                if (err != error.Timeout) return err;
            };
        }
    }

    pub fn stop_peer_refresh(self: *Monitor) void {
        self.peer_refresh_active.store(false, .release);
        self.peer_refresh_requested.store(false, .release);
        self.peer_phase.store(.stopped, .release);
    }

    pub fn wait_until(self: *Monitor, io: Io, deadline_ms: i64) !void {
        while (!self.reannounce_requested.isSet()) {
            try io.checkCancel();
            if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return;
            self.reannounce_requested.waitTimeout(io, .{ .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, deadline_ms) * std.time.ns_per_ms),
            } }) catch |err| {
                if (err != error.Timeout) return err;
            };
        }
        try io.checkCancel();
    }

    pub fn begin_lookup(self: *Monitor) !void {
        try increment(&self.lookups);
        self.phase.store(.looking_up, .release);
    }

    pub fn begin_peer_lookup(self: *Monitor, manages_phase: bool) !void {
        try increment(&self.peer_lookups_active);
        errdefer _ = self.peer_lookups_active.fetchSub(1, .acq_rel);
        try increment(&self.lookups);
        if (manages_phase) self.peer_phase.store(.looking_up, .release);
    }

    pub fn end_peer_lookup(self: *Monitor, manages_phase: bool) void {
        const previous = self.peer_lookups_active.fetchSub(1, .acq_rel);
        std.debug.assert(previous > 0);
        if (manages_phase) self.peer_phase.store(
            if (self.peer_refresh_active.load(.acquire)) .waiting else .stopped,
            .release,
        );
    }

    pub fn announced(self: *Monitor) !void {
        try increment(&self.announces);
        self.failure.store(0, .release);
    }

    pub fn failed(self: *Monitor, err: anyerror) !void {
        try increment(&self.failures);
        self.failure.store(@intFromError(err), .release);
    }

    pub fn snapshot(self: *const Monitor) Snapshot {
        const failure = self.failure.load(.acquire);
        return .{
            .phase = self.snapshot_phase(),
            .lookups = self.lookups.load(.acquire),
            .announces = self.announces.load(.acquire),
            .failures = self.failures.load(.acquire),
            .error_name = if (failure == 0) "" else @errorName(@errorFromInt(failure)),
        };
    }

    fn snapshot_phase(self: *const Monitor) Phase {
        const publisher = self.phase.load(.acquire);
        switch (publisher) {
            .looking_up, .announcing, .waiting => return publisher,
            .disabled, .stopped => {},
        }
        if (self.peer_lookups_active.load(.acquire) != 0) return .looking_up;
        return if (publisher == .stopped) .stopped else self.peer_phase.load(.acquire);
    }
};

fn increment(value: *std.atomic.Value(u32)) !void {
    var previous = value.load(.monotonic);
    for (0..counter_attempts_max) |_| {
        if (previous == std.math.maxInt(u32)) return error.CounterExhausted;
        if (value.cmpxchgStrong(previous, previous + 1, .acq_rel, .monotonic)) |changed| {
            previous = changed;
            continue;
        }
        return;
    }
    return error.CounterExhausted;
}

test "DHT monitor: lookup attempts ACKs and failures remain separate" {
    var monitor: Monitor = .{};
    try monitor.begin_lookup();
    try monitor.failed(error.Timeout);
    try std.testing.expectEqualStrings("Timeout", monitor.snapshot().error_name);
    try monitor.announced();
    const snapshot = monitor.snapshot();
    try std.testing.expectEqual(@as(u32, 1), snapshot.lookups);
    try std.testing.expectEqual(@as(u32, 1), snapshot.announces);
    try std.testing.expectEqual(@as(u32, 1), snapshot.failures);
    try std.testing.expectEqualStrings("", snapshot.error_name);
    monitor.lookups.store(std.math.maxInt(u32), .monotonic);
    try std.testing.expectError(error.CounterExhausted, monitor.begin_lookup());
    monitor.announces.store(std.math.maxInt(u32), .monotonic);
    try std.testing.expectError(error.CounterExhausted, monitor.announced());
    monitor.failures.store(std.math.maxInt(u32), .monotonic);
    try std.testing.expectError(error.CounterExhausted, monitor.failed(error.Timeout));
}

test "DHT monitor: peer lookups preserve publisher phases and finish independently" {
    var monitor: Monitor = .{};
    try monitor.begin_peer_lookup(true);
    try std.testing.expectEqual(Phase.looking_up, monitor.snapshot().phase);
    monitor.end_peer_lookup(true);
    try std.testing.expectEqual(Phase.stopped, monitor.snapshot().phase);
    for ([_]Phase{ .looking_up, .announcing, .waiting }) |phase| {
        monitor.phase.store(phase, .release);
        try monitor.begin_peer_lookup(false);
        try std.testing.expectEqual(phase, monitor.snapshot().phase);
        monitor.end_peer_lookup(false);
        try std.testing.expectEqual(phase, monitor.phase.load(.acquire));
        try std.testing.expectEqual(phase, monitor.snapshot().phase);
    }
    try monitor.begin_peer_lookup(false);
    monitor.phase.store(.stopped, .release);
    try std.testing.expectEqual(Phase.looking_up, monitor.snapshot().phase);
    monitor.end_peer_lookup(false);
    try std.testing.expectEqual(Phase.stopped, monitor.snapshot().phase);
    try std.testing.expectEqual(@as(u32, 0), monitor.peer_lookups_active.load(.acquire));
    try std.testing.expectEqual(@as(u32, 5), monitor.snapshot().lookups);
}

test "DHT monitor: rejected increments preserve counters phases and diagnostics" {
    var monitor: Monitor = .{};
    try monitor.failed(error.NoPeers);
    monitor.phase.store(.waiting, .release);
    monitor.lookups.store(std.math.maxInt(u32), .release);
    try std.testing.expectError(error.CounterExhausted, monitor.begin_peer_lookup(true));
    try std.testing.expectEqual(@as(u32, 0), monitor.peer_lookups_active.load(.acquire));
    try std.testing.expectEqual(Phase.waiting, monitor.snapshot().phase);
    try std.testing.expectEqual(Phase.disabled, monitor.peer_phase.load(.acquire));
    monitor.announces.store(std.math.maxInt(u32) - 1, .release);
    try monitor.announced();
    try std.testing.expectEqual(std.math.maxInt(u32), monitor.snapshot().announces);
    try monitor.failed(error.NoPeers);
    try std.testing.expectError(error.CounterExhausted, monitor.announced());
    try std.testing.expectEqualStrings("NoPeers", monitor.snapshot().error_name);
    monitor.failures.store(std.math.maxInt(u32), .release);
    try std.testing.expectError(error.CounterExhausted, monitor.failed(error.Timeout));
    try std.testing.expectEqualStrings("NoPeers", monitor.snapshot().error_name);
    monitor.peer_lookups_active.store(std.math.maxInt(u32), .release);
    monitor.lookups.store(7, .release);
    try std.testing.expectError(error.CounterExhausted, monitor.begin_peer_lookup(false));
    try std.testing.expectEqual(@as(u32, 7), monitor.lookups.load(.acquire));
}

const ConcurrentWorker = struct {
    monitor: *Monitor,
    gate: *std.Io.Event,
    peer: bool,
    lookups: u32 = 0,
    announces: u32 = 0,
    failures: u32 = 0,
    unexpected: bool = false,

    fn run(self: *ConcurrentWorker, io: std.Io) void {
        self.gate.wait(io) catch {
            self.unexpected = true;
            return;
        };
        for (0..2048) |_| self.step() catch |err| {
            if (err != error.CounterExhausted) self.unexpected = true;
        };
    }

    fn step(self: *ConcurrentWorker) !void {
        if (self.peer) {
            try self.monitor.begin_peer_lookup(false);
        } else try self.monitor.begin_lookup();
        self.lookups += 1;
        defer if (self.peer) self.monitor.end_peer_lookup(false);
        try self.monitor.announced();
        self.announces += 1;
        try self.monitor.failed(error.Timeout);
        self.failures += 1;
    }
};

test "DHT monitor: concurrent successful increments are never lost" {
    const io = testing_io;
    var monitor: Monitor = .{};
    var gate: std.Io.Event = .unset;
    var workers: [4]ConcurrentWorker = undefined;
    var group: std.Io.Group = .init;
    defer group.cancel(io);
    for (&workers, 0..) |*worker, index| {
        worker.* = .{ .monitor = &monitor, .gate = &gate, .peer = index != 0 };
        try group.concurrent(io, ConcurrentWorker.run, .{ worker, io });
    }
    gate.set(io);
    try group.await(io);
    var expected_lookups: u32 = 0;
    var expected_announces: u32 = 0;
    var expected_failures: u32 = 0;
    for (workers) |worker| {
        try std.testing.expect(!worker.unexpected);
        expected_lookups += worker.lookups;
        expected_announces += worker.announces;
        expected_failures += worker.failures;
    }
    const snapshot = monitor.snapshot();
    try std.testing.expectEqual(expected_lookups, snapshot.lookups);
    try std.testing.expectEqual(expected_announces, snapshot.announces);
    try std.testing.expectEqual(expected_failures, snapshot.failures);
    try std.testing.expectEqual(@as(u32, 0), monitor.peer_lookups_active.load(.acquire));
    try std.testing.expect(expected_lookups != 0);
    try std.testing.expect(expected_announces != 0);
    try std.testing.expect(expected_failures != 0);
}

test "DHT reannounce: only active publishers accept coalesced requests" {
    const io = testing_io;
    var monitor: Monitor = .{};
    try std.testing.expect(!monitor.request_reannounce(io));
    try monitor.begin_peer_lookup(true);
    try std.testing.expectEqual(Phase.looking_up, monitor.snapshot().phase);
    try std.testing.expect(!monitor.request_reannounce(io));
    monitor.end_peer_lookup(true);
    for ([_]Phase{ .looking_up, .announcing, .waiting }) |phase| {
        monitor.phase.store(phase, .release);
        for (0..3) |_| try std.testing.expect(monitor.request_reannounce(io));
        try monitor.wait_until(io, std.math.maxInt(i64));
        try std.testing.expect(monitor.take_reannounce());
        try std.testing.expect(!monitor.take_reannounce());
    }
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().lookups);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().announces);
    try monitor.wait_until(io, Io.Clock.awake.now(io).toMilliseconds());
    monitor.phase.store(.stopped, .release);
    try std.testing.expect(!monitor.request_reannounce(io));
}

test "DHT reannounce: readonly worker requests stay separate from publisher requests" {
    const io = testing_io;
    var monitor: Monitor = .{};
    monitor.peer_refresh_active.store(true, .release);
    for (0..3) |_| try std.testing.expect(monitor.request_reannounce(io));
    try std.testing.expect(try monitor.wait_peer_refresh(io, std.math.maxInt(i64)));
    try std.testing.expect(!try monitor.wait_peer_refresh(
        io,
        Io.Clock.awake.now(io).toMilliseconds(),
    ));
    try std.testing.expect(!monitor.take_reannounce());
    monitor.phase.store(.announcing, .release);
    try std.testing.expect(monitor.request_reannounce(io));
    try std.testing.expect(monitor.take_reannounce());
    try std.testing.expect(!monitor.peer_refresh_requested.load(.acquire));
    monitor.phase.store(.disabled, .release);
    try std.testing.expect(monitor.request_reannounce(io));
    monitor.stop_peer_refresh();
    try std.testing.expect(!monitor.request_reannounce(io));
    try std.testing.expect(!monitor.peer_refresh_requested.load(.acquire));
}

const DhtReannounceClock = struct {
    now_ms: i64 = 0,
    wakes: u32 = 0,
    canceled: bool = false,

    fn now(context: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        const self: *DhtReannounceClock = @ptrCast(@alignCast(context.?));
        return .fromNanoseconds(@as(i96, self.now_ms) * std.time.ns_per_ms);
    }

    fn check_cancel(context: ?*anyopaque) Io.Cancelable!void {
        const self: *DhtReannounceClock = @ptrCast(@alignCast(context.?));
        if (self.canceled) return error.Canceled;
    }

    fn wait(context: ?*anyopaque, _: *const u32, _: u32, _: Io.Timeout) Io.Cancelable!void {
        const self: *DhtReannounceClock = @ptrCast(@alignCast(context.?));
        self.now_ms += 1;
        self.wakes += 1;
    }
};

test "DHT reannounce: spurious waits preserve absolute expiry and cancellation" {
    var clock: DhtReannounceClock = .{};
    var vtable = testing_io.vtable.*;
    vtable.now = DhtReannounceClock.now;
    vtable.checkCancel = DhtReannounceClock.check_cancel;
    vtable.futexWait = DhtReannounceClock.wait;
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
