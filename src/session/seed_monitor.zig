const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const tracker_monitor = @import("../tracker/monitor.zig");
const dht_monitor = @import("../dht/monitor.zig");

pub const active_connections_max = 2;
pub const peers_capacity_max = 255;
pub const combined_connections_max = 4;
pub const connection_limit_max = 2 * peers_capacity_max;
const counter_attempts_max = 64;

pub const Snapshot = struct {
    tracker: tracker_monitor.Snapshot,
    dht: dht_monitor.Snapshot,
    listening: bool,
    bound_address: ?Io.net.IpAddress,
    uploaded_bytes: u64,
    received_bytes: u64 = 0,
    connections_accepted: u32,
    peer_errors: u32,
    active_connections: u32,
};

pub const SessionBudget = struct {
    used: std.atomic.Value(u32) = .init(0),
    limit: std.atomic.Value(u32) = .init(std.math.maxInt(u32)),

    pub fn set_limit(self: *SessionBudget, limit: u32) void {
        std.debug.assert(limit != 0);
        self.limit.store(limit, .release);
    }

    pub fn in_use(self: *const SessionBudget) u32 {
        return self.used.load(.acquire);
    }

    fn acquire(self: *SessionBudget) !void {
        counter_add(u32, &self.used, 1, self.limit.load(.acquire)) catch |err| {
            return if (err == error.CounterExhausted) error.ConnectionCapacityExceeded else err;
        };
    }

    fn release(self: *SessionBudget) void {
        const previous = self.used.fetchSub(1, .acq_rel);
        std.debug.assert(previous > 0);
    }
};

pub const Monitor = struct {
    tracker: tracker_monitor.Monitor = .{},
    dht: dht_monitor.Monitor = .{},
    listening: std.atomic.Value(bool) = .init(false),
    bound_address: Io.net.IpAddress = undefined,
    uploaded_bytes: std.atomic.Value(u64) = .init(0),
    received_bytes: std.atomic.Value(u64) = .init(0),
    counter_mutex: Io.Mutex = .init,
    connections_accepted: std.atomic.Value(u32) = .init(0),
    peer_errors: std.atomic.Value(u32) = .init(0),
    active_connections: std.atomic.Value(u32) = .init(0),
    damage_served: std.atomic.Value(bool) = .init(false),
    connection_limit: u32 = active_connections_max,
    session: ?*SessionBudget = null,

    pub fn set_connection_limit(self: *Monitor, limit: u32) !void {
        if (limit == 0 or limit > connection_limit_max)
            return error.ConnectionCapacityExceeded;
        if (self.active_connections.load(.acquire) != 0) return error.EngineBusy;
        self.connection_limit = limit;
    }

    pub fn reset(self: *Monitor) void {
        self.* = .{};
    }

    pub fn publish_listening(self: *Monitor, address: Io.net.IpAddress) void {
        self.bound_address = address;
        self.listening.store(true, .release);
    }

    pub fn stop_listening(self: *Monitor) void {
        self.listening.store(false, .release);
    }

    pub fn connected(self: *Monitor) !void {
        counter_add(u32, &self.active_connections, 1, self.connection_limit) catch |err| {
            return if (err == error.CounterExhausted) error.ConnectionCapacityExceeded else err;
        };
        const budget = self.session orelse return;
        budget.acquire() catch |err| {
            _ = self.active_connections.fetchSub(1, .acq_rel);
            return err;
        };
    }

    pub fn reserve_session(self: *Monitor) !void {
        const budget = self.session orelse return;
        try budget.acquire();
    }

    pub fn release_session(self: *Monitor) void {
        if (self.session) |budget| budget.release();
    }

    pub fn connected_reserved(self: *Monitor) !void {
        counter_add(u32, &self.active_connections, 1, self.connection_limit) catch |err| {
            return if (err == error.CounterExhausted) error.ConnectionCapacityExceeded else err;
        };
    }

    pub fn disconnected_reserved(self: *Monitor) void {
        const previous = self.active_connections.fetchSub(1, .acq_rel);
        std.debug.assert(previous > 0);
    }

    pub fn accepted(self: *Monitor) !void {
        try self.connected();
        counter_add(u32, &self.connections_accepted, 1, std.math.maxInt(u32)) catch {};
    }

    pub fn disconnected(self: *Monitor) void {
        const previous = self.active_connections.fetchSub(1, .acq_rel);
        std.debug.assert(previous > 0);
        if (self.session) |budget| budget.release();
    }

    pub fn sent(self: *Monitor, io: Io, payload_bytes: u64) !void {
        self.counter_mutex.lockUncancelable(io);
        defer self.counter_mutex.unlock(io);
        const previous = self.uploaded_bytes.load(.monotonic);
        if (payload_bytes > std.math.maxInt(u64) - previous) return error.CounterExhausted;
        self.uploaded_bytes.store(previous + payload_bytes, .release);
    }

    pub fn received(self: *Monitor, io: Io, payload_bytes: u64) !void {
        self.counter_mutex.lockUncancelable(io);
        defer self.counter_mutex.unlock(io);
        const previous = self.received_bytes.load(.monotonic);
        if (payload_bytes > std.math.maxInt(u64) - previous) return error.CounterExhausted;
        self.received_bytes.store(previous + payload_bytes, .release);
    }

    pub fn peer_failed(self: *Monitor, io: Io) !void {
        self.counter_mutex.lockUncancelable(io);
        defer self.counter_mutex.unlock(io);
        const previous = self.peer_errors.load(.monotonic);
        if (previous == std.math.maxInt(u32)) return error.CounterExhausted;
        self.peer_errors.store(previous + 1, .release);
    }

    pub fn snapshot(self: *const Monitor) Snapshot {
        const listening = self.listening.load(.acquire);
        return .{
            .tracker = self.tracker.snapshot(),
            .dht = self.dht.snapshot(),
            .listening = listening,
            .bound_address = if (listening) self.bound_address else null,
            .uploaded_bytes = self.uploaded_bytes.load(.acquire),
            .received_bytes = self.received_bytes.load(.acquire),
            .connections_accepted = self.connections_accepted.load(.acquire),
            .peer_errors = self.peer_errors.load(.acquire),
            .active_connections = self.active_connections.load(.acquire),
        };
    }
};

test "seed monitor: reserved dials hold the session budget before connecting" {
    var budget: SessionBudget = .{};
    budget.set_limit(1);
    var first: Monitor = .{ .session = &budget };
    var second: Monitor = .{ .session = &budget };
    try first.reserve_session();
    try std.testing.expectError(error.ConnectionCapacityExceeded, second.reserve_session());
    try std.testing.expectError(error.ConnectionCapacityExceeded, second.connected());
    try first.connected_reserved();
    try std.testing.expectEqual(@as(u32, 1), first.active_connections.load(.acquire));
    first.disconnected_reserved();
    first.release_session();
    try second.reserve_session();
    second.release_session();
    try std.testing.expectEqual(@as(u32, 0), budget.in_use());
}

test "seed monitor: a session budget bounds connections across monitors" {
    var budget: SessionBudget = .{};
    budget.set_limit(3);
    var first: Monitor = .{ .session = &budget };
    var second: Monitor = .{ .session = &budget };
    try first.connected();
    try first.accepted();
    try second.connected();
    try std.testing.expectError(error.ConnectionCapacityExceeded, second.accepted());
    try std.testing.expectEqual(@as(u32, 1), second.snapshot().active_connections);
    try std.testing.expectEqual(@as(u32, 3), budget.in_use());
    first.disconnected();
    try second.accepted();
    first.disconnected();
    second.disconnected();
    second.disconnected();
    try std.testing.expectEqual(@as(u32, 0), budget.in_use());
}

test "seed monitor: combined transfer capacity is bounded and reset restores seed limit" {
    var monitor: Monitor = .{};
    try std.testing.expectError(error.ConnectionCapacityExceeded, monitor.set_connection_limit(0));
    try std.testing.expectError(
        error.ConnectionCapacityExceeded,
        monitor.set_connection_limit(connection_limit_max + 1),
    );
    try monitor.set_connection_limit(combined_connections_max);
    try monitor.connected();
    try monitor.connected();
    try monitor.accepted();
    try monitor.accepted();
    try std.testing.expectError(error.EngineBusy, monitor.set_connection_limit(2));
    try std.testing.expectError(error.ConnectionCapacityExceeded, monitor.accepted());
    try std.testing.expectEqual(@as(u32, 2), monitor.snapshot().connections_accepted);
    for (0..combined_connections_max) |_| monitor.disconnected();
    monitor.reset();
    try monitor.connected();
    try monitor.connected();
    try std.testing.expectError(error.ConnectionCapacityExceeded, monitor.connected());
    monitor.disconnected();
    monitor.disconnected();
}

fn counter_add(
    comptime T: type,
    counter: *std.atomic.Value(T),
    increment: T,
    limit: T,
) !void {
    var previous = counter.load(.acquire);
    for (0..counter_attempts_max) |_| {
        if (previous > limit or increment > limit - previous) return error.CounterExhausted;
        if (counter.cmpxchgStrong(previous, previous + increment, .acq_rel, .acquire)) |changed| {
            previous = changed;
        } else return;
    }
    return error.CounterContention;
}

test "seed monitor: publication counters and reset have explicit ownership" {
    var monitor: Monitor = .{};
    try std.testing.expect(monitor.snapshot().bound_address == null);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1234) };
    monitor.publish_listening(address);
    try monitor.accepted();
    try monitor.accepted();
    try std.testing.expectError(error.ConnectionCapacityExceeded, monitor.accepted());
    try monitor.sent(testing_io, 16384);
    try monitor.peer_failed(testing_io);
    const active = monitor.snapshot();
    try std.testing.expect(active.listening);
    try std.testing.expectEqual(@as(u16, 1234), active.bound_address.?.getPort());
    try std.testing.expectEqual(@as(u64, 16384), active.uploaded_bytes);
    try std.testing.expectEqual(@as(u32, 2), active.connections_accepted);
    try std.testing.expectEqual(@as(u32, 2), active.active_connections);
    try std.testing.expectEqual(@as(u32, 1), active.peer_errors);
    monitor.disconnected();
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().active_connections);
    monitor.disconnected();
    monitor.stop_listening();
    try std.testing.expect(monitor.snapshot().bound_address == null);
    monitor.reset();
    const cleared = monitor.snapshot();
    try std.testing.expectEqual(@as(u64, 0), cleared.uploaded_bytes);
    try std.testing.expectEqual(@as(u32, 0), cleared.connections_accepted);
    try std.testing.expectEqual(@as(u32, 0), cleared.peer_errors);
    try std.testing.expectEqual(@as(u32, 0), cleared.active_connections);
}

test "seed monitor: exhausted counters never wrap" {
    var monitor: Monitor = .{};
    try monitor.sent(testing_io, std.math.maxInt(u64));
    try std.testing.expectError(error.CounterExhausted, monitor.sent(testing_io, 1));
    try std.testing.expectEqual(std.math.maxInt(u64), monitor.snapshot().uploaded_bytes);
    monitor.connections_accepted.store(std.math.maxInt(u32), .monotonic);
    try monitor.accepted();
    try std.testing.expectEqual(std.math.maxInt(u32), monitor.snapshot().connections_accepted);
    try std.testing.expectEqual(@as(u32, 1), monitor.snapshot().active_connections);
    monitor.disconnected();
    monitor.peer_errors.store(std.math.maxInt(u32), .monotonic);
    try std.testing.expectError(error.CounterExhausted, monitor.peer_failed(testing_io));
    try std.testing.expectEqual(std.math.maxInt(u32), monitor.snapshot().peer_errors);
}

const ConcurrentCounters = struct {
    monitor: Monitor = .{},
    started: std.atomic.Value(u32) = .init(0),
    ready: Io.Event = .unset,

    fn run(self: *ConcurrentCounters, io: Io) !void {
        try self.monitor.accepted();
        defer self.monitor.disconnected();
        if (self.started.fetchAdd(1, .acq_rel) + 1 == 2) self.ready.set(io);
        try self.ready.wait(io);
        for (0..10000) |_| {
            try self.monitor.sent(io, 3);
            try self.monitor.peer_failed(io);
        }
    }
};

test "seed monitor: concurrent uploads and errors preserve every increment" {
    const io = testing_io;
    var counters: ConcurrentCounters = .{};
    var first = try io.concurrent(ConcurrentCounters.run, .{ &counters, io });
    defer _ = first.cancel(io) catch {};
    var second = try io.concurrent(ConcurrentCounters.run, .{ &counters, io });
    defer _ = second.cancel(io) catch {};
    try first.await(io);
    try second.await(io);
    const snapshot = counters.monitor.snapshot();
    try std.testing.expectEqual(@as(u64, 60000), snapshot.uploaded_bytes);
    try std.testing.expectEqual(@as(u32, 20000), snapshot.peer_errors);
    try std.testing.expectEqual(@as(u32, 2), snapshot.connections_accepted);
    try std.testing.expectEqual(@as(u32, 0), snapshot.active_connections);
}

test "network monitor: outgoing connections do not increment listener accepts" {
    var monitor: Monitor = .{};
    try monitor.connected();
    try monitor.connected();
    try std.testing.expectError(error.ConnectionCapacityExceeded, monitor.connected());
    const snapshot = monitor.snapshot();
    try std.testing.expectEqual(@as(u32, 2), snapshot.active_connections);
    try std.testing.expectEqual(@as(u32, 0), snapshot.connections_accepted);
    try std.testing.expect(!snapshot.listening);
    try std.testing.expect(snapshot.bound_address == null);
    monitor.disconnected();
    monitor.disconnected();
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().active_connections);
}

test "seed monitor: received payload counts duplicates without wrapping and resets" {
    var monitor: Monitor = .{};
    try monitor.received(testing_io, 16384);
    try monitor.received(testing_io, 16384);
    try std.testing.expectEqual(@as(u64, 32768), monitor.received_bytes.load(.acquire));
    try std.testing.expectEqual(@as(u64, 0), monitor.uploaded_bytes.load(.acquire));
    monitor.received_bytes.store(std.math.maxInt(u64), .release);
    try std.testing.expectError(error.CounterExhausted, monitor.received(testing_io, 1));
    try std.testing.expectEqual(std.math.maxInt(u64), monitor.received_bytes.load(.acquire));
    monitor.reset();
    try std.testing.expectEqual(@as(u64, 0), monitor.received_bytes.load(.acquire));
}
