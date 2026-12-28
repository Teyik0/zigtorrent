const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const operation_deadline = @import("operation_deadline.zig");
const socket_failure = @import("socket_failure.zig");

const network_deadlines_raced = builtin.os.tag == .windows;
const base = std.testing.io;

pub fn io() Io {
    if (!network_deadlines_raced) return base;
    return .{ .userdata = base.userdata, .vtable = &raced_vtable };
}

pub const SlowClock = struct {
    pub const step_ms = 5000;
    pub var elapsed_ms: i64 = 0;
    const vtable = clock_vtable(now);

    pub fn io() Io {
        elapsed_ms = 0;
        return .{ .userdata = base.userdata, .vtable = &vtable };
    }

    fn now(userdata: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
        defer elapsed_ms += step_ms;
        return shifted(userdata, clock, elapsed_ms);
    }
};

pub const ManualClock = struct {
    var advanced_ms: std.atomic.Value(i64) = .init(0);
    var frozen_ms: std.atomic.Value(i64) = .init(0);
    var reads_waiting: std.atomic.Value(u32) = .init(0);
    const clocked = clock_vtable(now);
    const vtable: Io.VTable = observed: {
        var observed = clocked;
        observed.batchAwaitConcurrent = await_batch;
        break :observed observed;
    };

    pub fn advance(elapsed_ms: i64) void {
        _ = advanced_ms.fetchAdd(elapsed_ms, .acq_rel);
    }

    pub fn read_waiting() bool {
        return reads_waiting.load(.acquire) != 0;
    }

    fn await_batch(
        userdata: ?*anyopaque,
        batch: *Io.Batch,
        timeout: Io.Timeout,
    ) Io.Batch.AwaitConcurrentError!void {
        const reading = network_read(batch);
        if (reading) _ = reads_waiting.fetchAdd(1, .acq_rel);
        defer if (reading) {
            _ = reads_waiting.fetchSub(1, .acq_rel);
        };
        const manual: Io = .{ .userdata = userdata, .vtable = &vtable };
        const remaining = timeout.toDurationFromNow(manual) orelse
            return clocked.batchAwaitConcurrent(userdata, batch, .none);
        return clocked.batchAwaitConcurrent(userdata, batch, .{ .duration = remaining });
    }

    pub fn io() Io {
        advanced_ms.store(0, .release);
        frozen_ms.store(Io.Clock.awake.now(base).toMilliseconds(), .release);
        return .{ .userdata = base.userdata, .vtable = &vtable };
    }

    fn now(userdata: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
        const elapsed_ms = advanced_ms.load(.acquire);
        if (clock != .awake) return shifted(userdata, clock, elapsed_ms);
        const current_ms = frozen_ms.load(.acquire) + elapsed_ms;
        return .{ .nanoseconds = @as(i96, current_ms) * std.time.ns_per_ms };
    }
};

fn network_read(batch: *const Io.Batch) bool {
    const index = operation_deadline.network_submission(batch) orelse return false;
    return batch.storage[index.toIndex()].submission.operation == .net_read;
}

fn clock_vtable(now: *const fn (?*anyopaque, Io.Clock) Io.Timestamp) Io.VTable {
    var vtable = if (network_deadlines_raced) raced_vtable else base.vtable.*;
    vtable.now = now;
    return vtable;
}

fn shifted(userdata: ?*anyopaque, clock: Io.Clock, offset_ms: i64) Io.Timestamp {
    const actual = base.vtable.now(userdata, clock);
    return .{ .nanoseconds = actual.nanoseconds + offset_ms * std.time.ns_per_ms };
}

const raced_vtable: Io.VTable = vtable: {
    var vtable = base.vtable.*;
    vtable.batchAwaitConcurrent = batch_await_concurrent;
    vtable.operate = operate;
    vtable.netConnectIp = net_connect_ip;
    vtable.netAccept = net_accept;
    break :vtable vtable;
};

fn batch_await_concurrent(
    userdata: ?*anyopaque,
    batch: *Io.Batch,
    timeout: Io.Timeout,
) Io.Batch.AwaitConcurrentError!void {
    if (operation_deadline.network_submission(batch) == null)
        return base.vtable.batchAwaitConcurrent(userdata, batch, timeout);
    return operation_deadline.await_network(io(), batch, timeout);
}

fn operate(userdata: ?*anyopaque, operation: Io.Operation) Io.Cancelable!Io.Operation.Result {
    return socket_failure.operate_contained(base.vtable.operate, userdata, operation);
}

fn net_connect_ip(
    userdata: ?*anyopaque,
    address: *const Io.net.IpAddress,
    options: Io.net.IpAddress.ConnectOptions,
) Io.net.IpAddress.ConnectError!Io.net.Socket {
    return base.vtable.netConnectIp(userdata, address, options) catch |err|
        return socket_failure.reset(err);
}

fn net_accept(
    userdata: ?*anyopaque,
    server: Io.net.Socket.Handle,
    options: Io.net.Server.AcceptOptions,
) Io.net.Server.AcceptError!Io.net.Socket {
    return base.vtable.netAccept(userdata, server, options) catch |err|
        return socket_failure.replace_unexpected(err, error.ConnectionAborted);
}

test "testing io: a socket receive deadline expires on every platform" {
    const test_io = io();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try address.bind(test_io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(test_io);
    var buffer: [16]u8 = undefined;
    const timeout: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(20),
    } };
    try std.testing.expectError(error.Timeout, socket.receiveTimeout(test_io, &buffer, timeout));
}

pub fn delete_directory_link(test_io: Io, directory: Io.Dir, sub_path: []const u8) !void {
    if (builtin.os.tag == .windows) return directory.deleteDir(test_io, sub_path);
    return directory.deleteFile(test_io, sub_path);
}
