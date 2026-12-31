const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const farewell = @import("farewell.zig");
const http_url = @import("http_url.zig");

pub const limit_default: u32 = 50;
pub const answer_ms_default: i64 = 10 * std.time.ms_per_min;
const answers_max = 256;

pub const Tracker = u64;

pub fn tracker_of(url: http_url.Http) Tracker {
    var hasher: std.hash.Wyhash = .init(@intFromBool(url.secure));
    for (url.host) |byte| hasher.update(&.{std.ascii.toLower(byte)});
    hasher.update(std.mem.asBytes(&url.port));
    return hasher.final();
}

pub const Outcome = enum { answered, silent, unclear };

pub const Place = struct { tracker: Tracker, answering: bool, waited_ms: i64 };

const Answer = struct { tracker: Tracker = 0, end_ms: i64 = 0 };

pub const Gate = struct {
    mutex: Io.Mutex = .init,
    answering_released: Io.Condition = .init,
    unproven_released: Io.Condition = .init,
    active: u32 = 0,
    unproven_active: u32 = 0,
    limit: u32 = limit_default,
    answer_ms: i64 = answer_ms_default,
    answers: [answers_max]Answer = @splat(.{}),
    farewells: ?*farewell.Board = null,

    pub fn configure(self: *Gate, io: Io, limit: u32) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.limit = @max(limit, 1);
        self.answering_released.broadcast(io);
        self.unproven_released.broadcast(io);
    }

    pub fn enter(self: *Gate, io: Io, tracker: Tracker, timeout: Io.Timeout) !Place {
        const start_ms = now_ms(io);
        const finish = timeout.toDeadline(io);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        errdefer self.wake(io);
        var expired = false;
        while (true) {
            const current_ms = now_ms(io);
            const answering = self.answers_at(tracker, current_ms);
            if (self.has_room(answering)) {
                self.active += 1;
                if (!answering) self.unproven_active += 1;
                return .{
                    .tracker = tracker,
                    .answering = answering,
                    .waited_ms = current_ms - start_ms,
                };
            }
            if (expired) return error.TrackerDeferred;
            self.wake(io);
            const released = if (answering) &self.answering_released else &self.unproven_released;
            released.waitTimeout(io, &self.mutex, finish) catch |err| {
                if (err == error.Canceled) return err;
                expired = true;
            };
        }
    }

    pub fn leave(self: *Gate, io: Io, place: Place, outcome: Outcome) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        std.debug.assert(self.active > 0);
        self.active -= 1;
        if (!place.answering) {
            std.debug.assert(self.unproven_active > 0);
            self.unproven_active -= 1;
        }
        switch (outcome) {
            .answered => self.remember(io, place.tracker),
            .silent => self.forget(place.tracker),
            .unclear => {},
        }
        self.wake(io);
    }

    fn has_room(self: *const Gate, answering: bool) bool {
        if (self.active >= self.limit) return false;
        return answering or self.unproven_active < @max(self.limit / 2, 1);
    }

    fn wake(self: *Gate, io: Io) void {
        if (self.has_room(true)) self.answering_released.signal(io);
        if (self.has_room(false)) self.unproven_released.signal(io);
    }

    fn answers_at(self: *const Gate, tracker: Tracker, current_ms: i64) bool {
        for (self.answers) |answer| {
            if (answer.tracker == tracker) return current_ms < answer.end_ms;
        }
        return false;
    }

    fn remember(self: *Gate, io: Io, tracker: Tracker) void {
        const current_ms = now_ms(io);
        const answering = self.answers_at(tracker, current_ms);
        var chosen = &self.answers[0];
        for (&self.answers) |*answer| {
            if (answer.tracker == tracker) {
                chosen = answer;
                break;
            }
            if (answer.end_ms < chosen.end_ms) chosen = answer;
        }
        chosen.* = .{ .tracker = tracker, .end_ms = current_ms +| self.answer_ms };
        if (!answering) self.unproven_released.broadcast(io);
    }

    fn forget(self: *Gate, tracker: Tracker) void {
        for (&self.answers) |*answer| {
            if (answer.tracker == tracker) answer.end_ms = 0;
        }
    }
};

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn gate_timeout(ms: i64) Io.Timeout {
    return .{ .duration = .{ .raw = .fromMilliseconds(ms), .clock = .awake } };
}

fn gate_waiter(gate: *Gate, io: Io, tracker: Tracker, ready: *Io.Event) !Place {
    ready.set(io);
    return gate.enter(io, tracker, gate_timeout(5000));
}

test "HTTP gate: two unproven trackers fill half the places and a third defers" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 4);
    const first = try gate.enter(io, 1, gate_timeout(10));
    try std.testing.expect(!first.answering);
    try std.testing.expectEqual(@as(u32, 1), gate.active);
    try std.testing.expectEqual(@as(u32, 1), gate.unproven_active);
    const second = try gate.enter(io, 2, gate_timeout(10));
    try std.testing.expect(!second.answering);
    try std.testing.expectEqual(@as(u32, 2), gate.active);
    try std.testing.expectEqual(@as(u32, 2), gate.unproven_active);
    try std.testing.expectError(error.TrackerDeferred, gate.enter(io, 3, gate_timeout(10)));
    try std.testing.expectEqual(@as(u32, 2), gate.active);
    try std.testing.expectEqual(@as(u32, 2), gate.unproven_active);
    gate.leave(io, first, .unclear);
    try std.testing.expectEqual(@as(u32, 1), gate.active);
    try std.testing.expectEqual(@as(u32, 1), gate.unproven_active);
    gate.leave(io, second, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    try std.testing.expectEqual(@as(u32, 0), gate.unproven_active);
}

test "HTTP gate: an answered tracker fills every place while an unproven tracker keeps half" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 4);
    const answered = try gate.enter(io, 1, gate_timeout(10));
    gate.leave(io, answered, .answered);
    var places: [4]Place = undefined;
    for (&places) |*place| {
        place.* = try gate.enter(io, 1, gate_timeout(10));
        try std.testing.expect(place.answering);
        try std.testing.expectEqual(@as(Tracker, 1), place.tracker);
    }
    try std.testing.expectEqual(@as(u32, 4), gate.active);
    try std.testing.expectEqual(@as(u32, 0), gate.unproven_active);
    for (&places) |place| gate.leave(io, place, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    const unproven_first = try gate.enter(io, 2, gate_timeout(10));
    const unproven_second = try gate.enter(io, 2, gate_timeout(10));
    try std.testing.expect(!unproven_first.answering);
    try std.testing.expect(!unproven_second.answering);
    try std.testing.expectEqual(@as(u32, 2), gate.active);
    try std.testing.expectEqual(@as(u32, 2), gate.unproven_active);
    try std.testing.expectError(error.TrackerDeferred, gate.enter(io, 2, gate_timeout(10)));
    gate.leave(io, unproven_first, .unclear);
    gate.leave(io, unproven_second, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    try std.testing.expectEqual(@as(u32, 0), gate.unproven_active);
}

test "HTTP gate: an answered place wakes its tracker behind the unproven half limit" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 4);
    const silent = try gate.enter(io, 1, gate_timeout(10));
    const leaving = try gate.enter(io, 2, gate_timeout(10));
    try std.testing.expect(!silent.answering and !leaving.answering);
    try std.testing.expectEqual(@as(u32, 2), gate.unproven_active);
    var ready: Io.Event = .unset;
    var waiter = try io.concurrent(gate_waiter, .{ &gate, io, @as(Tracker, 2), &ready });
    defer _ = waiter.cancel(io) catch {};
    try ready.wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    gate.leave(io, leaving, .answered);
    const place = try waiter.await(io);
    try std.testing.expect(place.answering);
    try std.testing.expectEqual(@as(Tracker, 2), place.tracker);
    try std.testing.expectEqual(@as(u32, 2), gate.active);
    try std.testing.expectEqual(@as(u32, 1), gate.unproven_active);
    gate.leave(io, place, .unclear);
    gate.leave(io, silent, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    try std.testing.expectEqual(@as(u32, 0), gate.unproven_active);
}

test "HTTP gate: silent removes the right unclear keeps it and answer_ms expires it" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 4);
    const first = try gate.enter(io, 7, gate_timeout(10));
    gate.leave(io, first, .answered);
    const kept = try gate.enter(io, 7, gate_timeout(10));
    try std.testing.expect(kept.answering);
    gate.leave(io, kept, .unclear);
    const still_kept = try gate.enter(io, 7, gate_timeout(10));
    try std.testing.expect(still_kept.answering);
    gate.leave(io, still_kept, .silent);
    const removed = try gate.enter(io, 7, gate_timeout(10));
    try std.testing.expect(!removed.answering);
    gate.leave(io, removed, .unclear);
    gate.answer_ms = 500;
    const short_lived = try gate.enter(io, 8, gate_timeout(10));
    gate.leave(io, short_lived, .answered);
    const before = try gate.enter(io, 8, gate_timeout(10));
    try std.testing.expect(before.answering);
    gate.leave(io, before, .unclear);
    try io.sleep(.fromMilliseconds(600), .awake);
    const expired = try gate.enter(io, 8, gate_timeout(10));
    try std.testing.expect(!expired.answering);
    gate.leave(io, expired, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    try std.testing.expectEqual(@as(u32, 0), gate.unproven_active);
}

test "HTTP gate: configure wakes a waiter and limit one still admits an unproven tracker" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 1);
    const alone = try gate.enter(io, 1, gate_timeout(10));
    try std.testing.expect(!alone.answering);
    try std.testing.expectEqual(@as(u32, 1), gate.active);
    try std.testing.expectEqual(@as(u32, 1), gate.unproven_active);
    gate.leave(io, alone, .unclear);
    const held = try gate.enter(io, 1, gate_timeout(10));
    var ready: Io.Event = .unset;
    var waiter = try io.concurrent(gate_waiter, .{ &gate, io, @as(Tracker, 2), &ready });
    defer _ = waiter.cancel(io) catch {};
    try ready.wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    try std.testing.expectError(error.TrackerDeferred, gate.enter(io, 2, gate_timeout(10)));
    gate.configure(io, 4);
    const place = try waiter.await(io);
    try std.testing.expect(!place.answering);
    try std.testing.expectEqual(@as(u32, 2), gate.active);
    try std.testing.expectEqual(@as(u32, 2), gate.unproven_active);
    gate.leave(io, place, .unclear);
    gate.leave(io, held, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    try std.testing.expectEqual(@as(u32, 0), gate.unproven_active);
}

test "HTTP gate: a canceled waiter returns Canceled and does not block the next waiter" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 4);
    const first = try gate.enter(io, 1, gate_timeout(10));
    const second = try gate.enter(io, 2, gate_timeout(10));
    try std.testing.expectEqual(@as(u32, 2), gate.unproven_active);
    var canceled_ready: Io.Event = .unset;
    var canceled = try io.concurrent(
        gate_waiter,
        .{ &gate, io, @as(Tracker, 3), &canceled_ready },
    );
    defer _ = canceled.cancel(io) catch {};
    try canceled_ready.wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    try std.testing.expectError(error.Canceled, canceled.cancel(io));
    var next_ready: Io.Event = .unset;
    var next = try io.concurrent(
        gate_waiter,
        .{ &gate, io, @as(Tracker, 3), &next_ready },
    );
    defer _ = next.cancel(io) catch {};
    try next_ready.wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    try std.testing.expectEqual(@as(u32, 2), gate.active);
    try std.testing.expectEqual(@as(u32, 2), gate.unproven_active);
    gate.leave(io, first, .answered);
    const place = try next.await(io);
    try std.testing.expect(!place.answering);
    try std.testing.expectEqual(@as(Tracker, 3), place.tracker);
    try std.testing.expectEqual(@as(u32, 2), gate.active);
    try std.testing.expectEqual(@as(u32, 2), gate.unproven_active);
    gate.leave(io, place, .unclear);
    gate.leave(io, second, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    try std.testing.expectEqual(@as(u32, 0), gate.unproven_active);
}
