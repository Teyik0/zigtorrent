const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const mutual = @import("../tls/mutual.zig");
const tcp = @import("../net/tcp_deadline.zig");
const tcp_listener = @import("../net/tcp_listener.zig");
const stream_abort = @import("../net/stream_abort.zig");
const ip_filter_controller = @import("../net/ip_filter_controller.zig");

pub const buffer_bytes = 16 * 1024;
pub const idle_timeout_ms_default: u32 = 120_000;
pub const idle_timeout_ms_max: u32 = 3_600_000;

pub const Endpoint = union(enum) {
    plain: Io.net.Stream,
    tls: *mutual.Connection,

    fn socket(self: Endpoint) Io.net.Stream {
        return switch (self) {
            .plain => |stream| stream,
            .tls => |connection| connection.stream,
        };
    }

    fn read(self: Endpoint, io: Io, output: []u8, timeout: Io.Timeout) !usize {
        switch (self) {
            .plain => |stream| {
                var slices = [_][]u8{output};
                const result = try io.operateTimeout(.{ .net_read = .{
                    .socket_handle = stream.socket.handle,
                    .data = &slices,
                } }, timeout);
                return (try result.net_read).data_len;
            },
            .tls => |connection| return connection.read(output),
        }
    }

    fn write_all(self: Endpoint, io: Io, bytes: []const u8, timeout: Io.Timeout) !void {
        switch (self) {
            .plain => |stream| {
                var offset: usize = 0;
                while (offset < bytes.len) {
                    const result = try io.operateTimeout(.{ .net_write = .{
                        .socket_handle = stream.socket.handle,
                        .data = &.{bytes[offset..]},
                        .header = &.{},
                    } }, timeout);
                    const count = try result.net_write;
                    if (count == 0) return error.EndOfStream;
                    offset += count;
                }
            },
            .tls => |connection| try connection.write(bytes),
        }
    }

    fn finish_send(self: Endpoint, io: Io) void {
        switch (self) {
            .plain => |stream| stream.shutdown(io, .send) catch {},
            .tls => |connection| connection.shutdown() catch {},
        }
    }

    fn abort(self: Endpoint, io: Io) void {
        stream_abort.abort(io, self.socket()) catch {};
    }

    fn close(self: Endpoint, io: Io) void {
        switch (self) {
            .plain => |stream| stream.close(io),
            .tls => |connection| connection.close(),
        }
    }
};

pub const Pair = struct {
    local: Endpoint,
    remote: Endpoint,
    remote_lease: ?ip_filter_controller.TcpLease = null,
};

pub const ConnectFn = *const fn (
    context: *anyopaque,
    io: Io,
    initial: Io.net.Stream,
) anyerror!Pair;
pub const FinishFn = *const fn (context: *anyopaque, io: Io) void;

pub const Establish = struct {
    context: *anyopaque,
    connect: ConnectFn,
    finish: FinishFn,
};

pub const Launch = struct {
    establish: Establish,
    accept_timeout: Io.Timeout,
    idle_timeout_ms: u32 = idle_timeout_ms_default,
};

pub const Snapshot = struct {
    reserved: u32 = 0,
    establishing: u32 = 0,
    piping: u32 = 0,
    started: u64 = 0,
    failed: u64 = 0,
    completed: u64 = 0,
    expired: u64 = 0,
    bytes_outbound: u64 = 0,
    bytes_inbound: u64 = 0,
    last_failure: ?anyerror = null,
};

const State = enum { free, reserved, establishing, piping };

pub const Relay = struct {
    state: State = .free,
    listener: ?Io.net.Server = null,
    initial: ?Io.net.Stream = null,
    establish: Establish = undefined,
    accept_timeout: Io.Timeout = .none,
    idle_timeout_ms: u32 = idle_timeout_ms_default,
    last_activity_ms: std.atomic.Value(i64) = .init(0),
    expired: std.atomic.Value(bool) = .init(false),
    bytes_outbound: std.atomic.Value(u64) = .init(0),
    bytes_inbound: std.atomic.Value(u64) = .init(0),
    outbound_buffer: [buffer_bytes]u8 = undefined,
    inbound_buffer: [buffer_bytes]u8 = undefined,

    fn idle_timeout(self: *const Relay) Io.Timeout {
        return .{ .duration = .{
            .clock = .awake,
            .raw = .fromMilliseconds(self.idle_timeout_ms),
        } };
    }

    fn touch(self: *Relay, io: Io) void {
        self.last_activity_ms.store(now_ms(io), .release);
    }

    fn idle_expired(self: *const Relay, io: Io) bool {
        const elapsed_ms = now_ms(io) - self.last_activity_ms.load(.acquire);
        return elapsed_ms >= self.idle_timeout_ms;
    }
};

const Route = struct {
    source: Endpoint,
    target: Endpoint,
    buffer: []u8,
    counter: *std.atomic.Value(u64),
};

fn now_ms(io: Io) i64 {
    return @intCast(Io.Clock.awake.now(io).toMilliseconds());
}

fn validate_launch(launch: Launch) !void {
    if (launch.idle_timeout_ms == 0) return error.InvalidTimeout;
    if (launch.idle_timeout_ms > idle_timeout_ms_max) return error.InvalidTimeout;
}

pub fn Pool(comptime capacity: u32) type {
    std.debug.assert(capacity > 0);
    return struct {
        const Self = @This();
        pub const relays_max = capacity;

        core: Core = .{},
        relays: [capacity]Relay = undefined,

        pub fn reserve(self: *Self, io: Io) !u32 {
            return self.core.reserve(io, &self.relays);
        }

        pub fn release(self: *Self, io: Io, index: u32) void {
            self.core.release(io, &self.relays[index]);
        }

        pub fn launch_loopback(
            self: *Self,
            io: Io,
            index: u32,
            launch: Launch,
        ) !Io.net.IpAddress {
            return self.core.launch_loopback(io, &self.relays[index], launch);
        }

        pub fn launch_stream(
            self: *Self,
            io: Io,
            index: u32,
            stream: Io.net.Stream,
            launch: Launch,
        ) !void {
            return self.core.launch_stream(io, &self.relays[index], stream, launch);
        }

        pub fn snapshot(self: *Self, io: Io) Snapshot {
            return self.core.snapshot(io, &self.relays);
        }

        pub fn stop(self: *Self, io: Io) void {
            self.core.stop(io);
        }

        pub fn reopen(self: *Self, io: Io) void {
            self.core.reopen(io);
        }
    };
}

pub const Slab = struct {
    core: Core = .{},
    relays: []Relay = &.{},

    pub fn bind(self: *Slab, relays: []Relay) void {
        if (self.relays.ptr == relays.ptr and self.relays.len == relays.len) return;
        std.debug.assert(self.idle());
        self.relays = relays;
        self.core.relays_used = 0;
    }

    fn idle(self: *const Slab) bool {
        for (self.relays[0..self.core.relays_used]) |*relay| {
            if (relay.state != .free) return false;
        }
        return true;
    }

    pub fn capacity(self: *const Slab) u32 {
        return @intCast(self.relays.len);
    }

    pub fn reserve(self: *Slab, io: Io) !u32 {
        return self.core.reserve(io, self.relays);
    }

    pub fn release(self: *Slab, io: Io, index: u32) void {
        self.core.release(io, &self.relays[index]);
    }

    pub fn launch_loopback(self: *Slab, io: Io, index: u32, launch: Launch) !Io.net.IpAddress {
        return self.core.launch_loopback(io, &self.relays[index], launch);
    }

    pub fn launch_stream(
        self: *Slab,
        io: Io,
        index: u32,
        stream: Io.net.Stream,
        launch: Launch,
    ) !void {
        return self.core.launch_stream(io, &self.relays[index], stream, launch);
    }

    pub fn snapshot(self: *Slab, io: Io) Snapshot {
        return self.core.snapshot(io, self.relays);
    }

    pub fn stop(self: *Slab, io: Io) void {
        self.core.stop(io);
    }

    pub fn reopen(self: *Slab, io: Io) void {
        self.core.reopen(io);
    }
};

const Core = struct {
    mutex: Io.Mutex = .init,
    group: Io.Group = .init,
    stopping: bool = false,
    totals: Snapshot = .{},
    relays_used: u32 = 0,

    fn reserve(self: *Core, io: Io, relays: []Relay) !u32 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.stopping) return error.PeerRelayStopped;
        for (relays[0..self.relays_used], 0..) |*relay, index| {
            if (relay.state != .free) continue;
            relay.state = .reserved;
            return @intCast(index);
        }
        if (self.relays_used == relays.len) return error.PeerRelayFull;
        const index = self.relays_used;
        in_place.assign_defaults(Relay, &relays[index]);
        relays[index].state = .reserved;
        self.relays_used += 1;
        return index;
    }

    fn release(self: *Core, io: Io, relay: *Relay) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        std.debug.assert(relay.state == .reserved);
        relay.state = .free;
    }

    fn launch_loopback(self: *Core, io: Io, relay: *Relay, launch: Launch) !Io.net.IpAddress {
        validate_launch(launch) catch |err| {
            self.release(io, relay);
            return err;
        };
        relay.listener = tcp_listener.listen(io, .{
            .address = .{ .ip4 = .loopback(0) },
            .kernel_backlog = 1,
        }) catch |err| {
            self.release(io, relay);
            return err;
        };
        const address = relay.listener.?.socket.address;
        self.start_task(io, relay, launch) catch |err| {
            relay.listener.?.deinit(io);
            relay.listener = null;
            self.release(io, relay);
            return err;
        };
        return address;
    }

    fn launch_stream(
        self: *Core,
        io: Io,
        relay: *Relay,
        stream: Io.net.Stream,
        launch: Launch,
    ) !void {
        relay.initial = stream;
        errdefer {
            stream.close(io);
            relay.initial = null;
            self.release(io, relay);
        }
        try validate_launch(launch);
        try self.start_task(io, relay, launch);
    }

    fn start_task(self: *Core, io: Io, relay: *Relay, launch: Launch) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.stopping) return error.PeerRelayStopped;
        std.debug.assert(relay.state == .reserved);
        relay.establish = launch.establish;
        relay.accept_timeout = launch.accept_timeout;
        relay.idle_timeout_ms = launch.idle_timeout_ms;
        relay.bytes_outbound.store(0, .release);
        relay.bytes_inbound.store(0, .release);
        relay.expired.store(false, .release);
        relay.state = .establishing;
        self.group.concurrent(io, run, .{ self, io, relay }) catch |err| {
            relay.state = .reserved;
            return err;
        };
        self.totals.started +|= 1;
    }

    fn snapshot(self: *Core, io: Io, relays: []Relay) Snapshot {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        var result = self.totals;
        for (relays[0..self.relays_used]) |*relay| {
            switch (relay.state) {
                .free => continue,
                .reserved => result.reserved += 1,
                .establishing => result.establishing += 1,
                .piping => result.piping += 1,
            }
            result.bytes_outbound +|= relay.bytes_outbound.load(.acquire);
            result.bytes_inbound +|= relay.bytes_inbound.load(.acquire);
        }
        return result;
    }

    fn stop(self: *Core, io: Io) void {
        self.mutex.lockUncancelable(io);
        self.stopping = true;
        self.mutex.unlock(io);
        self.group.cancel(io);
    }

    fn reopen(self: *Core, io: Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.stopping = false;
    }

    fn run(self: *Core, io: Io, relay: *Relay) void {
        const failure: ?anyerror = if (establish_pair(io, relay)) |pair| blk: {
            self.pipe(io, relay, pair);
            break :blk null;
        } else |err| err;
        relay.establish.finish(relay.establish.context, io);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (failure) |err| {
            self.totals.failed +|= 1;
            self.totals.last_failure = err;
        } else {
            self.totals.completed +|= 1;
        }
        if (relay.expired.load(.acquire)) self.totals.expired +|= 1;
        self.totals.bytes_outbound +|= relay.bytes_outbound.load(.acquire);
        self.totals.bytes_inbound +|= relay.bytes_inbound.load(.acquire);
        relay.bytes_outbound.store(0, .release);
        relay.bytes_inbound.store(0, .release);
        relay.state = .free;
    }

    fn pipe(self: *Core, io: Io, relay: *Relay, pair: Pair) void {
        defer pair.local.close(io);
        defer pair.remote.close(io);
        defer if (pair.remote_lease) |lease| lease.release();
        for ([_]Endpoint{ pair.local, pair.remote }) |endpoint| switch (endpoint) {
            .tls => |connection| connection.timeout = relay.idle_timeout(),
            .plain => {},
        };
        relay.touch(io);
        self.mutex.lockUncancelable(io);
        relay.state = .piping;
        self.mutex.unlock(io);
        const outbound: Route = .{
            .source = pair.local,
            .target = pair.remote,
            .buffer = &relay.outbound_buffer,
            .counter = &relay.bytes_outbound,
        };
        const inbound: Route = .{
            .source = pair.remote,
            .target = pair.local,
            .buffer = &relay.inbound_buffer,
            .counter = &relay.bytes_inbound,
        };
        var reverse = io.concurrent(pump, .{ relay, io, inbound }) catch return;
        pump(relay, io, outbound);
        reverse.cancel(io);
    }
};

fn establish_pair(io: Io, relay: *Relay) !Pair {
    const initial = try take_initial(io, relay);
    return relay.establish.connect(relay.establish.context, io, initial);
}

fn take_initial(io: Io, relay: *Relay) !Io.net.Stream {
    if (relay.initial) |stream| {
        relay.initial = null;
        return stream;
    }
    defer {
        relay.listener.?.deinit(io);
        relay.listener = null;
    }
    return tcp.accept(io, &relay.listener.?, relay.accept_timeout);
}

fn pump(relay: *Relay, io: Io, route: Route) void {
    defer route.source.abort(io);
    defer route.target.abort(io);
    transfer(relay, io, route) catch |err| {
        if (err == error.Timeout) relay.expired.store(true, .release);
        return;
    };
    route.target.finish_send(io);
}

fn transfer(relay: *Relay, io: Io, route: Route) !void {
    while (true) {
        const count = route.source.read(io, route.buffer, relay.idle_timeout()) catch |err| {
            if (err == error.Timeout and !relay.idle_expired(io)) continue;
            return err;
        };
        if (count == 0) return;
        try route.target.write_all(io, route.buffer[0..count], relay.idle_timeout());
        _ = route.counter.fetchAdd(count, .monotonic);
        relay.touch(io);
    }
}

const echo = @import("testing/relay_echo.zig");

fn test_timeout() Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
}

const PlainContext = struct {
    target: Io.net.IpAddress,
    finished: std.atomic.Value(u32) = .init(0),

    fn establish(self: *PlainContext) Establish {
        return .{ .context = self, .connect = connect, .finish = finish };
    }

    fn connect(context: *anyopaque, io: Io, initial: Io.net.Stream) anyerror!Pair {
        const self: *PlainContext = @ptrCast(@alignCast(context));
        errdefer initial.close(io);
        const remote = try tcp.connect(io, self.target, test_timeout());
        return .{ .local = .{ .plain = initial }, .remote = .{ .plain = remote } };
    }

    fn finish(context: *anyopaque, io: Io) void {
        _ = io;
        const self: *PlainContext = @ptrCast(@alignCast(context));
        _ = self.finished.fetchAdd(1, .acq_rel);
    }
};

fn wait_idle(pool: anytype, io: Io) !Snapshot {
    for (0..500) |_| {
        const status = pool.snapshot(io);
        if (status.establishing == 0 and status.piping == 0) return status;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.TestRelayStillBusy;
}

test "peer relay: pipes bytes both ways, closes on peer exit and stops cleanly" {
    const io = testing_io;
    var server: echo.Server = .{};
    try server.start(io);
    defer server.stop(io);
    const pool = try std.testing.allocator.create(Pool(2));
    defer std.testing.allocator.destroy(pool);
    in_place.assign_defaults(@TypeOf(pool.*), pool);
    defer pool.stop(io);
    var context: PlainContext = .{ .target = server.address() };
    const launch: Launch = .{ .establish = context.establish(), .accept_timeout = test_timeout() };
    const index = try pool.reserve(io);
    const relay_address = try pool.launch_loopback(io, index, launch);
    const client = try tcp.connect(io, relay_address, test_timeout());
    var payload: [40000]u8 = undefined;
    for (&payload, 0..) |*byte, offset| byte.* = @truncate(offset *% 7);
    try echo.round_trip(io, client, &payload);
    client.close(io);
    const after_close = try wait_idle(pool, io);
    try std.testing.expectEqual(@as(u64, 1), after_close.completed);
    try std.testing.expectEqual(@as(u64, payload.len), after_close.bytes_outbound);
    try std.testing.expectEqual(@as(u64, payload.len), after_close.bytes_inbound);
    try std.testing.expectEqual(@as(u32, 1), context.finished.load(.acquire));
    _ = try pool.launch_loopback(io, try pool.reserve(io), launch);
    const second = try pool.launch_loopback(io, try pool.reserve(io), launch);
    try std.testing.expectError(error.PeerRelayFull, pool.reserve(io));
    const held = try tcp.connect(io, second, test_timeout());
    defer held.close(io);
    try echo.round_trip(io, held, "hello");
    pool.stop(io);
    var tail: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try echo.read_some(io, held, &tail));
    const stopped = pool.snapshot(io);
    try std.testing.expectEqual(@as(u32, 0), stopped.piping + stopped.establishing);
    try std.testing.expectEqual(@as(u32, 3), context.finished.load(.acquire));
    try std.testing.expectError(error.PeerRelayStopped, pool.reserve(io));
}

test "peer relay: idle relays expire and invalid launches release the slot" {
    const io = testing_io;
    var server: echo.Server = .{};
    try server.start(io);
    defer server.stop(io);
    const pool = try std.testing.allocator.create(Pool(1));
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.stop(io);
    var context: PlainContext = .{ .target = server.address() };
    var launch: Launch = .{ .establish = context.establish(), .accept_timeout = test_timeout() };
    launch.idle_timeout_ms = 0;
    const rejected = try pool.reserve(io);
    try std.testing.expectError(error.InvalidTimeout, pool.launch_loopback(io, rejected, launch));
    launch.idle_timeout_ms = 50;
    const address = try pool.launch_loopback(io, try pool.reserve(io), launch);
    const client = try tcp.connect(io, address, test_timeout());
    defer client.close(io);
    try echo.round_trip(io, client, "ping");
    var tail: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), try echo.read_some(io, client, &tail));
    const status = try wait_idle(pool, io);
    try std.testing.expectEqual(@as(u64, 1), status.completed);
    try std.testing.expectEqual(@as(u64, 1), status.expired);
}
