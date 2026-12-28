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

pub const ReceiveFaults = struct {
    pub const endless = std.math.maxInt(u32);

    inner_await: *const fn (
        ?*anyopaque,
        *Io.Batch,
        Io.Timeout,
    ) Io.Batch.AwaitConcurrentError!void,
    inner_operate: *const fn (
        ?*anyopaque,
        Io.Operation,
    ) Io.Cancelable!Io.Operation.Result,
    vtable: Io.VTable,
    pending: std.atomic.Value(u32) = .init(0),
    raised: std.atomic.Value(u32) = .init(0),

    var installed: std.atomic.Value(?*ReceiveFaults) = .init(null);

    pub fn install(self: *ReceiveFaults, inner: Io) Io {
        self.* = .{
            .inner_await = inner.vtable.batchAwaitConcurrent,
            .inner_operate = inner.vtable.operate,
            .vtable = inner.vtable.*,
        };
        self.vtable.batchAwaitConcurrent = await_batch;
        self.vtable.operate = operate_one;
        installed.store(self, .release);
        return .{ .userdata = inner.userdata, .vtable = &self.vtable };
    }

    pub fn uninstall(_: *ReceiveFaults) void {
        installed.store(null, .release);
    }

    pub fn raise(self: *ReceiveFaults, count: u32) void {
        self.pending.store(count, .release);
    }

    pub fn raised_count(self: *const ReceiveFaults) u32 {
        return self.raised.load(.acquire);
    }

    fn await_batch(
        userdata: ?*anyopaque,
        batch: *Io.Batch,
        timeout: Io.Timeout,
    ) Io.Batch.AwaitConcurrentError!void {
        const self = installed.load(.acquire) orelse return error.ConcurrencyUnavailable;
        if (operation_deadline.network_submission(batch)) |index| {
            const operation = batch.storage[index.toIndex()].submission.operation;
            if (try self.fault(operation)) |result|
                return operation_deadline.complete(batch, index, result);
        }
        return self.inner_await(userdata, batch, timeout);
    }

    fn operate_one(
        userdata: ?*anyopaque,
        operation: Io.Operation,
    ) Io.Cancelable!Io.Operation.Result {
        const self = installed.load(.acquire) orelse return error.Canceled;
        if (try self.fault(operation)) |result| return result;
        return self.inner_operate(userdata, operation);
    }

    fn fault(
        self: *ReceiveFaults,
        operation: Io.Operation,
    ) Io.Cancelable!?Io.Operation.Result {
        if (operation != .net_receive) return null;
        const result = try socket_failure.operate_contained(fail_receive, self, operation);
        return if (result.net_receive[0] == null) null else result;
    }

    fn fail_receive(
        context: ?*anyopaque,
        _: Io.Operation,
    ) Io.Cancelable!Io.Operation.Result {
        const self: *ReceiveFaults = @ptrCast(@alignCast(context.?));
        var pending = self.pending.load(.acquire);
        while (pending != 0 and pending != endless) {
            pending = self.pending.cmpxchgWeak(
                pending,
                pending - 1,
                .acq_rel,
                .acquire,
            ) orelse break;
        }
        if (pending == 0) return .{ .net_receive = .{ null, 0 } };
        _ = self.raised.fetchAdd(1, .acq_rel);
        return .{ .net_receive = .{ error.Unexpected, 0 } };
    }
};
