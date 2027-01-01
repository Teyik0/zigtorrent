const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const farewell = @import("farewell.zig");
const reputation = @import("reputation.zig");
const race = @import("race.zig");

pub const limit_default: u32 = 50;
const silent_wait_ms_min = 1000;
const tracker_share_divisor = 12;

pub const Tracker = reputation.Tracker;

pub const Outcome = enum { answered, unanswered, unanswered_by_proxy, unclear };

pub const Sent = struct {
    start_ms: i64,
    timeout_ms: u32,
    proxied: bool,

    pub fn outcome(self: Sent, io: Io, failure: anyerror) Outcome {
        if (failure != error.Timeout) return .unclear;
        if (now_ms(io) - self.start_ms < @min(silent_wait_ms_min, self.timeout_ms / 2)) {
            return .unclear;
        }
        return if (self.proxied) .unanswered_by_proxy else .unanswered;
    }
};

pub const Place = struct {
    tracker: Tracker,
    answering: bool,
    counted: bool,
    start_ms: i64,
    waited_ms: i64,
};

const Entry = struct {
    timeout: Io.Timeout,
    share: u32 = std.math.maxInt(u32),
    counted: bool = true,
};

fn duration(ms: i64) Io.Timeout {
    return .{ .duration = .{ .raw = .fromMilliseconds(ms), .clock = .awake } };
}

pub const Gate = struct {
    mutex: Io.Mutex = .init,
    answering_released: Io.Condition = .init,
    unproven_released: Io.Condition = .init,
    active: u32 = 0,
    unproven_active: u32 = 0,
    limit: u32 = limit_default,
    closing: std.atomic.Value(bool) = .init(false),
    trackers: reputation.Table = .{},
    farewells: ?*farewell.Board = null,
    race: ?*race.Table = null,

    pub fn configure(self: *Gate, io: Io, limit: u32) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.limit = @max(limit, 1);
        self.answering_released.broadcast(io);
        self.unproven_released.broadcast(io);
    }

    pub fn enter(self: *Gate, io: Io, tracker: Tracker, timeout: Io.Timeout) !Place {
        return self.enter_within(io, tracker, .{ .timeout = timeout });
    }

    pub fn enter_shared(self: *Gate, io: Io, tracker: Tracker, wait_ms: i64) !Place {
        return self.enter_within(io, tracker, .{
            .timeout = duration(wait_ms),
            .share = self.tracker_share(),
        });
    }

    pub fn enter_udp(self: *Gate, io: Io, tracker: Tracker, wait_ms: i64) !Place {
        return self.enter_within(io, tracker, .{
            .timeout = duration(wait_ms),
            .share = self.tracker_share(),
            .counted = false,
        });
    }

    fn enter_within(self: *Gate, io: Io, tracker: Tracker, entry: Entry) !Place {
        const start_ms = now_ms(io);
        const finish = entry.timeout.toDeadline(io);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        errdefer self.wake(io);
        const silent_before = self.trackers.silent(tracker, now_ms(io));
        var expired = false;
        while (true) {
            const current_ms = now_ms(io);
            if (!silent_before and self.trackers.silent(tracker, current_ms)) {
                return error.TrackerDeferred;
            }
            const answering = self.trackers.answering(tracker, current_ms);
            const allowed = answering or
                self.trackers.unproven_active(tracker) < entry.share;
            if (allowed and self.has_room_for(entry, answering)) {
                if (entry.counted) self.active += 1;
                if (!answering) {
                    if (entry.counted) self.unproven_active += 1;
                    self.trackers.asked(tracker, current_ms);
                }
                return .{
                    .tracker = tracker,
                    .answering = answering,
                    .counted = entry.counted,
                    .start_ms = current_ms,
                    .waited_ms = current_ms - start_ms,
                };
            }
            if (expired) return error.TrackerDeferred;
            if (allowed) self.wake(io);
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
        if (place.counted) {
            std.debug.assert(self.active > 0);
            self.active -= 1;
            if (!place.answering) {
                std.debug.assert(self.unproven_active > 0);
                self.unproven_active -= 1;
            }
        }
        if (!place.answering) self.trackers.left(place.tracker);
        self.record(io, .{
            .tracker = place.tracker,
            .start_ms = place.start_ms,
            .outcome = outcome,
        });
        if (place.counted) self.wake(io) else self.unproven_released.broadcast(io);
    }

    pub const Settled = struct { tracker: Tracker, start_ms: i64, outcome: Outcome };

    pub fn settle(self: *Gate, io: Io, sent: Settled) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.record(io, sent);
    }

    pub fn silent(self: *Gate, io: Io, tracker: Tracker) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.trackers.silent(tracker, now_ms(io));
    }

    pub fn proven(self: *Gate, io: Io, tracker: Tracker) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.trackers.answering(tracker, now_ms(io));
    }

    pub fn forget_silence(self: *Gate, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.trackers.forget_silence(now_ms(io));
    }

    fn has_room_for(self: *const Gate, entry: Entry, answering: bool) bool {
        if (entry.counted) return self.has_room(answering);
        return !self.closing.load(.acquire);
    }

    fn has_room(self: *const Gate, answering: bool) bool {
        if (self.closing.load(.acquire)) return false;
        if (self.active >= self.limit) return false;
        return answering or self.unproven_active < @max(self.limit / 2, 1);
    }

    fn wake(self: *Gate, io: Io) void {
        if (self.has_room(true)) self.answering_released.signal(io);
        if (self.has_room(false)) self.unproven_released.broadcast(io);
    }

    fn tracker_share(self: *const Gate) u32 {
        return @max(self.limit / tracker_share_divisor, 2);
    }

    fn record(self: *Gate, io: Io, sent: Settled) void {
        const current_ms = now_ms(io);
        switch (sent.outcome) {
            .answered => {
                const known = self.trackers.answering(sent.tracker, current_ms);
                self.trackers.answered(sent.tracker, current_ms);
                if (!known) self.unproven_released.broadcast(io);
            },
            .unanswered, .unanswered_by_proxy => if (self.trackers.missed(.{
                .tracker = sent.tracker,
                .start_ms = sent.start_ms,
                .current_ms = current_ms,
                .marks = sent.outcome == .unanswered,
            })) {
                self.answering_released.broadcast(io);
                self.unproven_released.broadcast(io);
            },
            .unclear => {},
        }
    }
};

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn gate_timeout(ms: i64) Io.Timeout {
    return duration(ms);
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

fn answers_after(gate: *Gate, io: Io, tracker: Tracker, outcome: Outcome) !bool {
    try io.sleep(.fromMilliseconds(5), .awake);
    gate.leave(io, try gate.enter(io, tracker, gate_timeout(10)), outcome);
    const place = try gate.enter(io, tracker, gate_timeout(10));
    gate.leave(io, place, .unclear);
    return place.answering;
}

test "HTTP gate: a tracker that has not answered leaves places for another one" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 8);
    try std.testing.expectEqual(@as(u32, 2), gate.tracker_share());
    const first = try gate.enter_shared(io, 1, 10);
    const second = try gate.enter_shared(io, 1, 10);
    try std.testing.expectError(error.TrackerDeferred, gate.enter_shared(io, 1, 10));
    const other = try gate.enter_shared(io, 2, 10);
    const alone = try gate.enter(io, 1, gate_timeout(10));
    try std.testing.expectEqual(@as(u32, 4), gate.unproven_active);
    for ([_]Place{ first, second, other, alone }) |place| gate.leave(io, place, .unclear);
    const again = try gate.enter_shared(io, 1, 10);
    gate.leave(io, again, .answered);
    var places: [8]Place = undefined;
    for (&places) |*place| place.* = try gate.enter_shared(io, 1, 10);
    for (places) |place| gate.leave(io, place, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    try std.testing.expectEqual(@as(u32, 0), gate.unproven_active);
    try std.testing.expectEqual(@as(u32, 0), gate.trackers.unproven_active(1));
}

test "HTTP gate: a UDP tracker that has not answered has a few turns and takes no HTTP place" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 8);
    const first = try gate.enter_udp(io, 1, 10);
    const second = try gate.enter_udp(io, 1, 10);
    try std.testing.expectError(error.TrackerDeferred, gate.enter_udp(io, 1, 10));
    const other = try gate.enter_udp(io, 2, 10);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
    gate.leave(io, other, .unclear);
    const sent: Gate.Settled = .{ .tracker = 1, .start_ms = first.start_ms, .outcome = .answered };
    gate.settle(io, sent);
    for (0..20) |_| _ = try gate.enter_udp(io, 1, 10);
    for ([_]Place{ first, second }) |place| gate.leave(io, place, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.trackers.unproven_active(1));
    gate.closing.store(true, .release);
    try std.testing.expectError(error.TrackerDeferred, gate.enter_udp(io, 1, 10));
}

fn shared_waiter(gate: *Gate, io: Io, tracker: Tracker, ready: *Io.Event) !Place {
    ready.set(io);
    return gate.enter_shared(io, tracker, 5000);
}

fn udp_waiter(gate: *Gate, io: Io, tracker: Tracker, ready: *Io.Event) !Place {
    ready.set(io);
    return gate.enter_udp(io, tracker, 5000);
}

test "HTTP gate: a UDP waiter that is canceled leaves at once and takes no turn" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 8);
    var held: [2]Place = undefined;
    for (&held) |*place| place.* = try gate.enter_udp(io, 1, 10);
    var ready: Io.Event = .unset;
    var waiting = try io.concurrent(udp_waiter, .{ &gate, io, 1, &ready });
    defer _ = waiting.cancel(io) catch {};
    try ready.wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    const start_ms = now_ms(io);
    try std.testing.expectError(error.Canceled, waiting.cancel(io));
    try std.testing.expect(now_ms(io) - start_ms < 2000);
    try std.testing.expectEqual(@as(u32, 2), gate.trackers.unproven_active(1));
    for (held) |place| gate.leave(io, place, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.trackers.unproven_active(1));
}

test "HTTP gate: a free place goes past the waiter of a tracker with a full share" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 8);
    var held: [4]Place = undefined;
    for (&held, [_]Tracker{ 1, 1, 2, 2 }) |*place, tracker|
        place.* = try gate.enter_shared(io, tracker, 10);
    var ready: [2]Io.Event = @splat(.unset);
    var full = try io.concurrent(shared_waiter, .{ &gate, io, 1, &ready[0] });
    defer _ = full.cancel(io) catch {};
    try ready[0].wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    var other = try io.concurrent(shared_waiter, .{ &gate, io, 3, &ready[1] });
    defer _ = other.cancel(io) catch {};
    try ready[1].wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    const start_ms = now_ms(io);
    gate.leave(io, held[3], .unclear);
    const place = try other.await(io);
    try std.testing.expect(now_ms(io) - start_ms < 2000);
    for ([_]Place{ held[2], held[1], held[0], place }) |taken| gate.leave(io, taken, .unclear);
    gate.leave(io, try full.await(io), .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
}

test "HTTP gate: a gate that closes gives no place back and still lets stopped through" {
    const places_test = @import("http_gate_test.zig");
    const http_client = @import("http_client.zig");
    const io = testing_io;
    var live = try places_test.LiveTracker.init(io);
    defer live.deinit(io);
    var serving = try io.concurrent(places_test.serve_live, .{ &live, io });
    defer _ = serving.cancel(io) catch {};
    var gate: Gate = .{};
    gate.configure(io, 1);
    const held = try gate.enter(io, 1, .none);
    gate.closing.store(true, .release);
    gate.leave(io, held, .unclear);
    try std.testing.expectError(error.TrackerDeferred, gate.enter(io, 1, gate_timeout(10)));
    const workspace = try std.testing.allocator.create(http_client.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var url_bytes: [128]u8 = undefined;
    const response = try http_client.announce(io, .{
        .address = live.server.socket.address,
        .url = try @import("http_url.zig").parse(try live.url(&url_bytes)),
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .port = 6881,
        .left_bytes = 0,
        .key = 3,
        .event = .stopped,
        .limits = .{ .gate = &gate },
    }, workspace);
    try std.testing.expect(response == .success);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
}

test "HTTP gate: a place given back within the share goes to a waiter of that tracker" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 8);
    const first = try gate.enter_shared(io, 1, 10);
    const second = try gate.enter_shared(io, 1, 10);
    var ready: Io.Event = .unset;
    var waiter = try io.concurrent(shared_waiter, .{ &gate, io, 1, &ready });
    defer _ = waiter.cancel(io) catch {};
    try ready.wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    const start_ms = now_ms(io);
    gate.leave(io, first, .unclear);
    gate.leave(io, try waiter.await(io), .unclear);
    try std.testing.expect(now_ms(io) - start_ms < 2000);
    gate.leave(io, second, .unclear);
    try std.testing.expectEqual(@as(u32, 0), gate.active);
}

test "HTTP gate: two misses in a row remove the right, unclear keeps it and time expires it" {
    const io = testing_io;
    for ([_]Outcome{ .unanswered, .unanswered_by_proxy }) |missed| {
        var gate: Gate = .{};
        gate.configure(io, 4);
        try std.testing.expect(try answers_after(&gate, io, 7, .answered));
        try std.testing.expect(try answers_after(&gate, io, 7, .unclear));
        try std.testing.expect(try answers_after(&gate, io, 7, missed));
        try std.testing.expect(!gate.silent(io, 7));
        try std.testing.expect(!try answers_after(&gate, io, 7, missed));
        try std.testing.expectEqual(missed == .unanswered, gate.silent(io, 7));
        gate.trackers.answer_ms = 500;
        try std.testing.expect(try answers_after(&gate, io, 8, .answered));
        try io.sleep(.fromMilliseconds(600), .awake);
        try std.testing.expect(!try answers_after(&gate, io, 8, .unclear));
        try std.testing.expectEqual(@as(u32, 0), gate.active);
        try std.testing.expectEqual(@as(u32, 0), gate.unproven_active);
    }
}

test "HTTP gate: a waiter leaves when its tracker turns silent and one that knew it stays" {
    const io = testing_io;
    var gate: Gate = .{};
    gate.configure(io, 1);
    const held = try gate.enter(io, 1, gate_timeout(10));
    var ready: [2]Io.Event = @splat(.unset);
    var leaving = try io.concurrent(gate_waiter, .{ &gate, io, @as(Tracker, 2), &ready[0] });
    defer _ = leaving.cancel(io) catch {};
    try ready[0].wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    for (0..2) |_| {
        gate.settle(io, .{ .tracker = 2, .start_ms = now_ms(io), .outcome = .unanswered });
    }
    try std.testing.expectError(error.TrackerDeferred, leaving.await(io));
    var staying = try io.concurrent(gate_waiter, .{ &gate, io, @as(Tracker, 2), &ready[1] });
    defer _ = staying.cancel(io) catch {};
    try ready[1].wait(io);
    try io.sleep(.fromMilliseconds(50), .awake);
    gate.leave(io, held, .unclear);
    gate.leave(io, try staying.await(io), .answered);
    try std.testing.expect(!gate.silent(io, 2));
    try std.testing.expectEqual(@as(u32, 0), gate.active);
}

test "HTTP gate: only a timeout that waited for the tracker is a miss" {
    const io = testing_io;
    const current_ms = now_ms(io);
    const waited: Sent = .{ .start_ms = current_ms - 1500, .timeout_ms = 3000, .proxied = false };
    try std.testing.expectEqual(Outcome.unanswered, waited.outcome(io, error.Timeout));
    for ([_]anyerror{
        error.Canceled,
        error.NetworkUnreachable,
        error.HostUnreachable,
        error.ConnectionRefused,
        error.TrackerDeferred,
    }) |failure| try std.testing.expectEqual(Outcome.unclear, waited.outcome(io, failure));
    var short = waited;
    short.start_ms = current_ms - 100;
    try std.testing.expectEqual(Outcome.unclear, short.outcome(io, error.Timeout));
    var proxied = waited;
    proxied.proxied = true;
    try std.testing.expectEqual(Outcome.unanswered_by_proxy, proxied.outcome(io, error.Timeout));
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

test {
    _ = reputation;
    _ = race;
}
