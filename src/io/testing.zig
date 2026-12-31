const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const operation_deadline = @import("operation_deadline.zig");
const socket_failure = @import("socket_failure.zig");

const network_deadlines_raced = builtin.os.tag == .windows;
const cancels_lost_in_stack_traces = builtin.os.tag == .macos;
const base = std.testing.io;
const platform_vtable: *const Io.VTable = if (network_deadlines_raced)
    &raced_vtable
else if (cancels_lost_in_stack_traces)
    &protected_start_vtable
else
    base.vtable;

pub fn io() Io {
    return .{ .userdata = base.userdata, .vtable = platform_vtable };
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
    var vtable = platform_vtable.*;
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

const protected_start_vtable: Io.VTable = vtable: {
    var vtable = base.vtable.*;
    vtable.concurrent = concurrent_protected;
    vtable.groupConcurrent = group_concurrent_protected;
    break :vtable vtable;
};

fn concurrent_protected(
    userdata: ?*anyopaque,
    result_bytes: usize,
    result_alignment: std.mem.Alignment,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: *const fn (context: *const anyopaque, result: *anyopaque) void,
) Io.ConcurrentError!*Io.AnyFuture {
    const protection = base.swapCancelProtection(.blocked);
    defer _ = base.swapCancelProtection(protection);
    return base.vtable.concurrent(
        userdata,
        result_bytes,
        result_alignment,
        context,
        context_alignment,
        start,
    );
}

fn group_concurrent_protected(
    userdata: ?*anyopaque,
    group: *Io.Group,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: *const fn (context: *const anyopaque) void,
) Io.ConcurrentError!void {
    const protection = base.swapCancelProtection(.blocked);
    defer _ = base.swapCancelProtection(protection);
    return base.vtable.groupConcurrent(userdata, group, context, context_alignment, start);
}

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

pub const CpuUse = struct {
    awake: Io.Timestamp,
    process: Io.Timestamp,

    pub fn start() CpuUse {
        return .{
            .awake = Io.Clock.awake.now(base),
            .process = Io.Clock.cpu_process.now(base),
        };
    }

    pub fn expect_mostly_idle(self: CpuUse) !void {
        const elapsed_ms = self.awake.durationTo(Io.Clock.awake.now(base)).toMilliseconds();
        const used_ms = self.process.durationTo(Io.Clock.cpu_process.now(base)).toMilliseconds();
        if (used_ms * 2 < elapsed_ms) return;
        std.debug.print("{d} ms of CPU used in {d} ms\n", .{ used_ms, elapsed_ms });
        return error.TestUnexpectedResult;
    }
};

pub const SendRefusal = struct {
    pub const Options = struct {
        first: u32 = 0,
        period: u32,
        failure: Io.net.Socket.SendError = error.SystemResources,
    };

    inner_await: *const fn (
        ?*anyopaque,
        *Io.Batch,
        Io.Timeout,
    ) Io.Batch.AwaitConcurrentError!void,
    vtable: Io.VTable,
    options: Options,
    sends: std.atomic.Value(u32) = .init(0),
    refused: std.atomic.Value(u32) = .init(0),
    active: std.atomic.Value(bool) = .init(true),

    var installed: std.atomic.Value(?*SendRefusal) = .init(null);

    pub fn install(self: *SendRefusal, inner: Io, options: Options) Io {
        self.* = .{
            .inner_await = inner.vtable.batchAwaitConcurrent,
            .vtable = inner.vtable.*,
            .options = options,
        };
        self.vtable.batchAwaitConcurrent = await_batch;
        installed.store(self, .release);
        return .{ .userdata = inner.userdata, .vtable = &self.vtable };
    }

    pub fn uninstall(_: *SendRefusal) void {
        installed.store(null, .release);
    }

    pub fn set_active(self: *SendRefusal, active: bool) void {
        self.active.store(active, .release);
    }

    pub fn refused_count(self: *const SendRefusal) u32 {
        return self.refused.load(.acquire);
    }

    fn await_batch(
        userdata: ?*anyopaque,
        batch: *Io.Batch,
        timeout: Io.Timeout,
    ) Io.Batch.AwaitConcurrentError!void {
        const self = installed.load(.acquire) orelse return error.ConcurrencyUnavailable;
        if (self.refuses(batch)) |index| {
            operation_deadline.complete(batch, index, .{ .net_send = .{
                self.options.failure,
                0,
            } });
            return;
        }
        return self.inner_await(userdata, batch, timeout);
    }

    fn refuses(self: *SendRefusal, batch: *const Io.Batch) ?Io.Operation.OptionalIndex {
        const index = operation_deadline.network_submission(batch) orelse return null;
        const operation = batch.storage[index.toIndex()].submission.operation;
        if (operation != .net_send or !self.active.load(.acquire)) return null;
        const send_index = self.sends.fetchAdd(1, .acq_rel);
        if (send_index < self.options.first) return null;
        if ((send_index - self.options.first) % self.options.period != 0) return null;
        _ = self.refused.fetchAdd(1, .acq_rel);
        return index;
    }
};

const Starter = struct {
    const tasks = 4;
    const rounds = 100;

    fn start_until_canceled(test_io: Io) anyerror!void {
        var group: Io.Group = .init;
        defer group.cancel(test_io);
        const finish_ms = Io.Clock.awake.now(test_io).toMilliseconds() + 5000;
        while (Io.Clock.awake.now(test_io).toMilliseconds() < finish_ms) {
            for (0..2) |_| try group.concurrent(test_io, finish_at_once, .{});
            try group.await(test_io);
        }
        return error.Timeout;
    }

    fn finish_at_once() void {}
};

test "testing io: a cancel that arrives while a task starts others is not lost" {
    const test_io = io();
    for (0..Starter.rounds) |_| {
        var futures: [Starter.tasks]Io.Future(anyerror!void) = undefined;
        for (&futures) |*future|
            future.* = try test_io.concurrent(Starter.start_until_canceled, .{test_io});
        test_io.sleep(.fromMilliseconds(1), .awake) catch {};
        var lost: u32 = 0;
        for (&futures) |*future| if (future.cancel(test_io)) |_| {
            lost += 1;
        } else |err| if (err != error.Canceled) {
            lost += 1;
        };
        try std.testing.expectEqual(@as(u32, 0), lost);
    }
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
