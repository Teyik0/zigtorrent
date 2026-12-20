const std = @import("std");
const in_place = @import("in_place.zig");
const Io = std.Io;
const builtin = @import("builtin");
const io_pool = @import("pool.zig");
const thread_budget = @import("thread_budget.zig");
const stack_trim = @import("stack_trim.zig");
const operation_deadline = @import("operation_deadline.zig");
const socket_failure = @import("socket_failure.zig");

pub const workers_max = 96;
pub const tasks_max = workers_max * io_pool.tasks_per_worker;
pub const workers_capacity_max = (io_pool.slots_capacity_max - io_pool.slots_max) /
    io_pool.tasks_per_worker;
pub const worker_stack_bytes = 1024 * 1024;
pub const reaper_stack_bytes = 256 * 1024;
pub const idle_retire_ms_default = 5000;
pub const idle_kept_max = 8;
const idle_samples = 5;
const quiet_samples_max = idle_samples * 3;
const gate_retiring: u32 = 1 << 31;
const retire_poll_us = 1000;
const RetireWait = struct { yields_max: u32, polls_max: u32 };
const retire_wait_default: RetireWait = .{ .yields_max = 1024, .polls_max = 60_000 };
const envelope_bytes_max = io_pool.slot_bytes;
const retire_supported = builtin.os.tag != .windows and !builtin.single_threaded;
const network_deadlines_raced = builtin.os.tag == .windows;
const socket_failures_contained = builtin.os.tag == .windows;

comptime {
    std.debug.assert(workers_max * io_pool.tasks_per_worker < io_pool.slots_max);
    std.debug.assert(network_deadlines_raced == (io_pool.tasks_per_worker == 2));
}

pub const Options = struct {
    workers: u32 = workers_max,
    storage: ?io_pool.Storage = null,
    idle_retire_ms: u32 = idle_retire_ms_default,

    pub fn slots_for(workers: u32) u32 {
        const tasks = io_pool.tasks_per_worker;
        return std.mem.alignForward(u32, (workers - workers_max) * tasks + io_pool.slots_max, 64);
    }
};

pub const Runtime = struct {
    pool: io_pool.Pool,
    threaded: Io.Threaded,
    vtable: Io.VTable,
    workers: u32,
    gate: std.atomic.Value(u32),
    running: std.atomic.Value(u32),
    live_published: std.atomic.Value(u32),
    idle_retire_ms: u32,
    reaper: ?std.Thread,
    reaper_wake: std.atomic.Value(u32),

    pub fn init(self: *Runtime) !void {
        return self.init_with(.{});
    }

    pub fn init_with(self: *Runtime, options: Options) !void {
        if (options.workers < workers_max or options.workers > workers_capacity_max)
            return error.InvalidWorkerCount;
        if (options.storage == null and options.workers != workers_max)
            return error.InvalidWorkerCount;
        if (options.storage) |storage| if (storage.blocks.len < Options.slots_for(options.workers))
            return error.InvalidWorkerCount;
        in_place.assign_defaults(io_pool.Pool, &self.pool);
        if (options.storage) |storage| self.pool.attach(storage);
        self.workers = options.workers;
        self.gate = .init(0);
        self.running = .init(0);
        self.live_published = .init(0);
        self.idle_retire_ms = options.idle_retire_ms;
        self.reaper = null;
        self.reaper_wake = .init(0);
        self.threaded = .init(self.pool.allocator(), .{
            .stack_size = worker_stack_bytes,
            .async_limit = .limited(options.workers * io_pool.tasks_per_worker),
            .concurrent_limit = .limited(options.workers * io_pool.tasks_per_worker),
        });
        errdefer self.threaded.deinit();
        self.vtable = self.threaded.io().vtable.*;
        self.vtable.async = task_async;
        self.vtable.concurrent = task_concurrent;
        self.vtable.await = task_await;
        self.vtable.cancel = task_cancel;
        self.vtable.groupAsync = task_group_async;
        self.vtable.groupConcurrent = task_group_concurrent;
        self.vtable.groupAwait = task_group_await;
        self.vtable.groupCancel = task_group_cancel;
        if (network_deadlines_raced) self.vtable.batchAwaitConcurrent = task_batch_await_concurrent;
        if (socket_failures_contained) {
            self.vtable.operate = task_operate;
            self.vtable.netConnectIp = task_net_connect_ip;
            self.vtable.netAccept = task_net_accept;
        }
        var seed: [32]u8 = undefined;
        self.io().random(&seed);
        if (retire_supported) self.reaper = try std.Thread.spawn(
            .{ .stack_size = reaper_stack_bytes },
            run_reaper,
            .{self},
        );
        thread_budget.reserve(self.workers);
    }

    pub fn deinit(self: *Runtime) void {
        if (self.reaper) |thread| {
            self.reaper_wake.store(1, .release);
            self.threaded.io().futexWake(u32, &self.reaper_wake.raw, 1);
            thread.join();
            self.reaper = null;
        }
        self.threaded.deinit();
        thread_budget.release(self.workers);
        thread_budget.publish(&self.live_published, 0);
    }

    pub fn io(self: *Runtime) Io {
        return .{ .userdata = &self.threaded, .vtable = &self.vtable };
    }

    pub fn threads_live(self: *Runtime) u32 {
        return @intCast(self.threaded.wait_group.state.load(.monotonic) / 2);
    }

    pub fn quiesce(self: *Runtime) !void {
        const runtime_io = self.io();
        for (0..1000) |_| {
            if (self.workers_idle()) return;
            try runtime_io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.WorkersNotIdle;
    }

    fn workers_idle(self: *Runtime) bool {
        self.lock_pool();
        defer self.unlock_pool();
        return self.threaded.busy_count == 0;
    }

    fn lock_pool(self: *Runtime) void {
        self.threaded.mutex.lockUncancelable(self.threaded.io());
    }

    fn unlock_pool(self: *Runtime) void {
        self.threaded.mutex.unlock(self.threaded.io());
    }

    fn enter(self: *Runtime) void {
        var state = self.gate.load(.monotonic);
        while (true) {
            if (state & gate_retiring != 0) {
                self.threaded.io().futexWaitUncancelable(u32, &self.gate.raw, state);
                state = self.gate.load(.monotonic);
                continue;
            }
            state = self.gate.cmpxchgWeak(state, state + 1, .acquire, .monotonic) orelse return;
        }
    }

    fn leave(self: *Runtime) void {
        const previous = self.gate.fetchSub(1, .release);
        std.debug.assert(previous & ~gate_retiring != 0);
    }

    fn close_gate(self: *Runtime) bool {
        return self.gate.cmpxchgStrong(0, gate_retiring, .acquire, .monotonic) == null;
    }

    fn open_gate(self: *Runtime) void {
        self.gate.store(0, .release);
        self.threaded.io().futexWake(u32, &self.gate.raw, std.math.maxInt(u32));
    }

    fn run_reaper(self: *Runtime) void {
        const runtime_io = self.threaded.io();
        const window_ms: u32 = @max(self.idle_retire_ms / idle_samples, 1);
        var samples: u32 = 0;
        var quiet_samples: u32 = 0;
        while (self.reaper_wake.load(.acquire) == 0) {
            runtime_io.futexWaitTimeout(u32, &self.reaper_wake.raw, 0, .{ .duration = .{
                .raw = .fromMilliseconds(window_ms),
                .clock = .awake,
            } }) catch return;
            const idle = self.idle_threads();
            samples = if (idle > idle_kept_max) samples + 1 else 0;
            quiet_samples = if (idle != 0) quiet_samples + 1 else 0;
            if (samples < idle_samples and quiet_samples < quiet_samples_max) continue;
            if (!self.retire_idle()) continue;
            samples = 0;
            quiet_samples = 0;
        }
    }

    fn idle_threads(self: *Runtime) usize {
        self.lock_pool();
        defer self.unlock_pool();
        return self.threads_live() - self.threaded.busy_count;
    }

    pub fn retire_idle(self: *Runtime) bool {
        if (!retire_supported or !self.close_gate()) return false;
        defer self.open_gate();
        self.lock_pool();
        if (!self.retire_allowed()) {
            self.unlock_pool();
            return false;
        }
        const kept = self.detach_running();
        self.threaded.join_requested = true;
        self.unlock_pool();
        self.threaded.cond.broadcast(self.threaded.io());
        if (!self.await_idle_gone(kept, retire_wait_default))
            std.debug.panic("idle runtime workers did not exit after a join request", .{});
        thread_budget.publish(&self.live_published, self.threads_live());
        return true;
    }

    fn await_idle_gone(self: *Runtime, kept: ?Worker, wait: RetireWait) bool {
        for (0..wait.yields_max) |_| {
            if (self.idle_gone(kept)) return true;
            std.Thread.yield() catch {};
        }
        for (0..wait.polls_max) |_| {
            if (self.idle_gone(kept)) return true;
            self.threaded.io().sleep(.fromMicroseconds(retire_poll_us), .awake) catch {};
        }
        return self.idle_gone(kept);
    }

    fn retire_allowed(self: *Runtime) bool {
        const threaded = &self.threaded;
        if (threaded.run_queue.first != null) return false;
        const running = self.running.load(.acquire);
        if (threaded.busy_count != running) return false;
        var found: u32 = 0;
        var cursor = threaded.worker_threads.load(.acquire);
        while (cursor) |thread| : (cursor = thread.next) {
            if (thread.status.load(.acquire).awaitable != .null) found += 1;
        }
        return found == running;
    }

    const WorkerHead = @FieldType(Io.Threaded, "worker_threads");
    const Worker = @typeInfo(@FieldType(WorkerHead, "raw")).optional.child;

    fn detach_running(self: *Runtime) ?Worker {
        var kept: ?Worker = null;
        var cursor = self.threaded.worker_threads.load(.acquire);
        while (cursor) |thread| {
            cursor = thread.next;
            if (thread.status.load(.acquire).awaitable == .null) continue;
            thread.next = kept;
            kept = thread;
        }
        return kept;
    }

    fn idle_gone(self: *Runtime, kept: ?Worker) bool {
        self.lock_pool();
        defer self.unlock_pool();
        if (self.threads_live() != self.threaded.busy_count) return false;
        self.threaded.worker_threads.store(kept, .release);
        self.threaded.join_requested = false;
        return true;
    }
};

const FutureStart = *const fn (context: *const anyopaque, result: *anyopaque) void;
const GroupStart = *const fn (context: *const anyopaque) void;

fn Envelope(comptime Start: type) type {
    return struct {
        const Self = @This();

        runtime: *Runtime,
        start: Start,
        context_offset: usize,

        fn pack(
            buffer: *align(io_pool.alignment_bytes) [envelope_bytes_max]u8,
            runtime: *Runtime,
            context: []const u8,
            alignment: std.mem.Alignment,
            start: Start,
        ) ?[]const u8 {
            if (alignment.toByteUnits() > io_pool.alignment_bytes) return null;
            const offset = alignment.forward(@sizeOf(Self));
            if (context.len > envelope_bytes_max - offset) return null;
            const self: *Self = @ptrCast(buffer);
            self.* = .{ .runtime = runtime, .start = start, .context_offset = offset };
            @memcpy(buffer[offset..][0..context.len], context);
            return buffer[0 .. offset + context.len];
        }

        fn payload(self: *const Self) *const anyopaque {
            const base: [*]const u8 = @ptrCast(self);
            return base + self.context_offset;
        }
    };
}

fn envelope_alignment(alignment: std.mem.Alignment) std.mem.Alignment {
    return alignment.max(.of(usize));
}

fn runtime_of(userdata: ?*anyopaque) *Runtime {
    const threaded: *Io.Threaded = @ptrCast(@alignCast(userdata));
    return @alignCast(@fieldParentPtr("threaded", threaded));
}

threadlocal var worker_runtime: ?*Runtime = null;

fn begin_task(runtime: *Runtime) void {
    worker_runtime = runtime;
    runtime.enter();
    defer runtime.leave();
    _ = runtime.running.fetchAdd(1, .acq_rel);
}

fn finish_task(runtime: *Runtime) void {
    stack_trim.release_unused();
    runtime.enter();
    defer runtime.leave();
    _ = runtime.running.fetchSub(1, .acq_rel);
}

fn run_future(context: *const anyopaque, result: *anyopaque) void {
    const envelope: *const Envelope(FutureStart) = @ptrCast(@alignCast(context));
    const runtime = envelope.runtime;
    begin_task(runtime);
    defer finish_task(runtime);
    envelope.start(envelope.payload(), result);
}

fn run_group(context: *const anyopaque) void {
    const envelope: *const Envelope(GroupStart) = @ptrCast(@alignCast(context));
    const runtime = envelope.runtime;
    begin_task(runtime);
    defer finish_task(runtime);
    envelope.start(envelope.payload());
}

fn task_concurrent(
    userdata: ?*anyopaque,
    result_len: usize,
    result_alignment: std.mem.Alignment,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: FutureStart,
) Io.ConcurrentError!*Io.AnyFuture {
    const runtime = runtime_of(userdata);
    var buffer: [envelope_bytes_max]u8 align(io_pool.alignment_bytes) = undefined;
    const packed_context = Envelope(FutureStart).pack(
        &buffer,
        runtime,
        context,
        context_alignment,
        start,
    ) orelse return error.ConcurrencyUnavailable;
    runtime.enter();
    defer runtime.leave();
    defer thread_budget.publish(&runtime.live_published, runtime.threads_live());
    return runtime.threaded.io().vtable.concurrent(
        userdata,
        result_len,
        result_alignment,
        packed_context,
        envelope_alignment(context_alignment),
        run_future,
    );
}

fn task_batch_await_concurrent(
    userdata: ?*anyopaque,
    batch: *Io.Batch,
    timeout: Io.Timeout,
) Io.Batch.AwaitConcurrentError!void {
    const runtime = runtime_of(userdata);
    if (operation_deadline.network_submission(batch) == null)
        return runtime.threaded.io().vtable.batchAwaitConcurrent(userdata, batch, timeout);
    return operation_deadline.await_network(runtime.io(), batch, timeout);
}

fn task_operate(userdata: ?*anyopaque, operation: Io.Operation) Io.Cancelable!Io.Operation.Result {
    const runtime = runtime_of(userdata);
    const result = try runtime.threaded.io().vtable.operate(userdata, operation);
    return socket_failure.contain(operation, result);
}

fn task_net_connect_ip(
    userdata: ?*anyopaque,
    address: *const Io.net.IpAddress,
    options: Io.net.IpAddress.ConnectOptions,
) Io.net.IpAddress.ConnectError!Io.net.Socket {
    const runtime = runtime_of(userdata);
    const connect = runtime.threaded.io().vtable.netConnectIp;
    return connect(userdata, address, options) catch |err| return socket_failure.reset(err);
}

fn task_net_accept(
    userdata: ?*anyopaque,
    server: Io.net.Socket.Handle,
    options: Io.net.Server.AcceptOptions,
) Io.net.Server.AcceptError!Io.net.Socket {
    const runtime = runtime_of(userdata);
    const accept = runtime.threaded.io().vtable.netAccept;
    return accept(userdata, server, options) catch |err|
        return socket_failure.replace_unexpected(err, error.ConnectionAborted);
}

fn task_async(
    userdata: ?*anyopaque,
    result: []u8,
    result_alignment: std.mem.Alignment,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: FutureStart,
) ?*Io.AnyFuture {
    return task_concurrent(
        userdata,
        result.len,
        result_alignment,
        context,
        context_alignment,
        start,
    ) catch {
        start(context.ptr, result.ptr);
        return null;
    };
}

fn task_group_concurrent(
    userdata: ?*anyopaque,
    group: *Io.Group,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: GroupStart,
) Io.ConcurrentError!void {
    const runtime = runtime_of(userdata);
    var buffer: [envelope_bytes_max]u8 align(io_pool.alignment_bytes) = undefined;
    const packed_context = Envelope(GroupStart).pack(
        &buffer,
        runtime,
        context,
        context_alignment,
        start,
    ) orelse return error.ConcurrencyUnavailable;
    runtime.enter();
    defer runtime.leave();
    defer thread_budget.publish(&runtime.live_published, runtime.threads_live());
    return runtime.threaded.io().vtable.groupConcurrent(
        userdata,
        group,
        packed_context,
        envelope_alignment(context_alignment),
        run_group,
    );
}

fn task_group_async(
    userdata: ?*anyopaque,
    group: *Io.Group,
    context: []const u8,
    context_alignment: std.mem.Alignment,
    start: GroupStart,
) void {
    task_group_concurrent(userdata, group, context, context_alignment, start) catch
        start(context.ptr);
}

fn task_cancel(
    userdata: ?*anyopaque,
    future: *Io.AnyFuture,
    result: []u8,
    result_alignment: std.mem.Alignment,
) void {
    const runtime = runtime_of(userdata);
    runtime.enter();
    defer runtime.leave();
    runtime.threaded.io().vtable.cancel(userdata, future, result, result_alignment);
}

fn task_await(
    userdata: ?*anyopaque,
    future: *Io.AnyFuture,
    result: []u8,
    result_alignment: std.mem.Alignment,
) void {
    const runtime = runtime_of(userdata);
    const foreign = worker_runtime != runtime;
    if (foreign) runtime.enter();
    defer if (foreign) runtime.leave();
    runtime.threaded.io().vtable.await(userdata, future, result, result_alignment);
}

fn task_group_await(
    userdata: ?*anyopaque,
    group: *Io.Group,
    token: *anyopaque,
) Io.Cancelable!void {
    const runtime = runtime_of(userdata);
    const foreign = worker_runtime != runtime;
    if (foreign) runtime.enter();
    defer if (foreign) runtime.leave();
    return runtime.threaded.io().vtable.groupAwait(userdata, group, token);
}

fn task_group_cancel(userdata: ?*anyopaque, group: *Io.Group, token: *anyopaque) void {
    const runtime = runtime_of(userdata);
    runtime.enter();
    defer runtime.leave();
    runtime.threaded.io().vtable.groupCancel(userdata, group, token);
}

const Warm = struct {
    target: u32 = tasks_max,
    count: std.atomic.Value(u32) = .init(0),
    ready: Io.Event = .unset,
    release: Io.Event = .unset,
};

fn warm_worker(io: Io, warm: *Warm) void {
    if (warm.count.fetchAdd(1, .acq_rel) + 1 == warm.target) warm.ready.set(io);
    warm.release.wait(io) catch {};
}

test "I/O runtime: timed network operations complete through runtime workers" {
    var runtime: Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const loopback: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = 0 } };
    const receiver = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer receiver.close(io);
    const sender = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer sender.close(io);
    var message: Io.net.IncomingMessage = .init;
    var buffer: [16]u8 = undefined;
    var storage: [1]Io.Operation.Storage = undefined;
    var batch: Io.Batch = .init(&storage);
    batch.addAt(0, .{ .net_receive = .{
        .socket_handle = receiver.handle,
        .message_buffer = (&message)[0..1],
        .data_buffer = &buffer,
        .flags = .{},
    } });
    const idle: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(20) } };
    try std.testing.expectError(
        error.Timeout,
        task_batch_await_concurrent(&runtime.threaded, &batch, idle),
    );
    try sender.send(io, &receiver.address, "ok");
    const ready: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
    try task_batch_await_concurrent(&runtime.threaded, &batch, ready);
    const completion = batch.next().?;
    try std.testing.expectEqual(@as(usize, 1), completion.result.net_receive[1]);
    try std.testing.expectEqualStrings("ok", message.data);
    try std.testing.expectError(error.Timeout, receiver.receiveTimeout(io, &buffer, idle));
}

test "I/O runtime: opening spawns no worker and reserves no task slot" {
    var runtime: Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const snapshot = runtime.pool.snapshot();
    try std.testing.expectEqual(@as(u32, 0), snapshot.used);
    try std.testing.expectEqual(@as(usize, 0), snapshot.denied);
    try std.testing.expectEqual(@as(usize, 0), snapshot.calls);
    try std.testing.expectEqual(@as(u32, 0), runtime.threads_live());
}

test "I/O runtime: idle workers exit and blocked tasks survive retirement" {
    if (!retire_supported) return error.SkipZigTest;
    var runtime: Runtime = undefined;
    try runtime.init_with(.{ .idle_retire_ms = 25 });
    defer runtime.deinit();
    const io = runtime.io();
    var blocked: Warm = .{ .target = 1 };
    var held: Io.Group = .init;
    defer held.cancel(io);
    try held.concurrent(io, warm_worker, .{ io, &blocked });
    try blocked.ready.wait(io);
    for (0..3) |_| {
        var burst: Warm = .{};
        burst.target = workers_max - 1;
        var group: Io.Group = .init;
        defer group.cancel(io);
        for (0..workers_max - 1) |_| try group.concurrent(io, warm_worker, .{ io, &burst });
        try burst.ready.wait(io);
        try std.testing.expectEqual(@as(u32, workers_max), runtime.threads_live());
        burst.release.set(io);
        try group.await(io);
        for (0..400) |_| {
            if (runtime.threads_live() == 1) break;
            try io.sleep(.fromMilliseconds(5), .awake);
        }
        try std.testing.expectEqual(@as(u32, 1), runtime.threads_live());
    }
    try std.testing.expectEqual(@as(u32, 1), blocked.count.load(.acquire));
}

test "I/O runtime: waiting for idle workers to exit gives up after its bound" {
    if (!retire_supported) return error.SkipZigTest;
    var runtime: Runtime = undefined;
    try runtime.init_with(.{ .idle_retire_ms = 60_000 });
    defer runtime.deinit();
    const io = runtime.io();
    var burst: Warm = .{ .target = 1 };
    var group: Io.Group = .init;
    defer group.cancel(io);
    try group.concurrent(io, warm_worker, .{ io, &burst });
    try burst.ready.wait(io);
    burst.release.set(io);
    try group.await(io);
    try runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 1), runtime.threads_live());
    const wait: RetireWait = .{ .yields_max = 4, .polls_max = 2 };
    try std.testing.expect(!runtime.await_idle_gone(null, wait));
    try std.testing.expectEqual(@as(u32, 1), runtime.threads_live());
    try std.testing.expect(runtime.retire_idle());
    try std.testing.expectEqual(@as(u32, 0), runtime.threads_live());
}

test "I/O runtime: a few idle workers exit after a longer quiet period" {
    if (!retire_supported) return error.SkipZigTest;
    var runtime: Runtime = undefined;
    try runtime.init_with(.{ .idle_retire_ms = 25 });
    defer runtime.deinit();
    const io = runtime.io();
    var burst: Warm = .{ .target = 2 };
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..2) |_| try group.concurrent(io, warm_worker, .{ io, &burst });
    try burst.ready.wait(io);
    burst.release.set(io);
    try group.await(io);
    try std.testing.expect(runtime.threads_live() <= idle_kept_max);
    for (0..400) |_| {
        if (runtime.threads_live() == 0) break;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    try std.testing.expectEqual(@as(u32, 0), runtime.threads_live());
}

const Churn = struct {
    io: Io,
    stop: std.atomic.Value(bool) = .init(false),
    completed: std.atomic.Value(u32) = .init(0),

    fn nap(self: *Churn, index: u32) void {
        self.io.sleep(.fromMicroseconds(index * 50), .awake) catch return;
        _ = self.completed.fetchAdd(1, .acq_rel);
    }

    fn wait_forever(self: *Churn) Io.Cancelable!void {
        while (true) try self.io.sleep(.fromSeconds(60), .awake);
    }

    fn spin(self: *Churn) void {
        while (!self.stop.load(.acquire)) {
            var group: Io.Group = .init;
            var future = self.io.concurrent(wait_forever, .{self}) catch return;
            for (0..12) |index|
                group.concurrent(self.io, nap, .{ self, @as(u32, @intCast(index)) }) catch {};
            self.io.sleep(.fromMicroseconds(200), .awake) catch {};
            group.cancel(self.io);
            future.cancel(self.io) catch {};
        }
    }
};

test "I/O runtime: retirement races spawning, completion and cancelation safely" {
    if (!retire_supported) return error.SkipZigTest;
    var runtime: Runtime = undefined;
    try runtime.init_with(.{ .idle_retire_ms = 60_000 });
    defer runtime.deinit();
    const io = runtime.io();
    var churn: Churn = .{ .io = io };
    var group: Io.Group = .init;
    for (0..3) |_| try group.concurrent(io, Churn.spin, .{&churn});
    var retired: u32 = 0;
    for (0..20_000) |_| {
        if (runtime.retire_idle()) retired += 1;
        if (retired >= 200 and churn.completed.load(.acquire) > 2000) break;
        try io.sleep(.fromMicroseconds(100), .awake);
    }
    churn.stop.store(true, .release);
    try group.await(io);
    try std.testing.expect(retired >= 20);
    try std.testing.expect(churn.completed.load(.acquire) > 100);
    try runtime.quiesce();
    try std.testing.expectEqual(@as(u32, 0), runtime.pool.snapshot().used);
    try std.testing.expectEqual(@as(u32, 0), runtime.running.load(.acquire));
}

test "I/O runtime: worker saturation fails without growing the pool" {
    var runtime: Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    var warm: Warm = .{};
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..tasks_max) |_| try group.concurrent(io, warm_worker, .{ io, &warm });
    try warm.ready.wait(io);
    try std.testing.expectError(
        error.ConcurrencyUnavailable,
        group.concurrent(io, warm_worker, .{ io, &warm }),
    );
    warm.release.set(io);
    try group.await(io);
    try runtime.quiesce();
    try std.testing.expectEqual(@as(u32, tasks_max), warm.count.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), runtime.pool.snapshot().used);
    try std.testing.expectEqual(@as(usize, 0), runtime.pool.snapshot().denied);
}

test "I/O runtime: attached task storage raises the worker ceiling" {
    const allocator = std.testing.allocator;
    const workers: u32 = 160;
    var storage = try io_pool.Storage.init(allocator, Options.slots_for(workers));
    defer storage.deinit(allocator);
    const runtime = try allocator.create(Runtime);
    defer allocator.destroy(runtime);
    try runtime.init_with(.{ .workers = workers, .storage = storage });
    defer runtime.deinit();
    const io = runtime.io();
    var warm: Warm = .{ .target = workers };
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..workers) |_| try group.concurrent(io, warm_worker, .{ io, &warm });
    try warm.ready.wait(io);
    warm.release.set(io);
    try group.await(io);
    try std.testing.expectEqual(@as(u32, workers), runtime.pool.snapshot().used_max);
    try std.testing.expectEqual(@as(usize, 0), runtime.pool.snapshot().denied);
    try std.testing.expectError(error.InvalidWorkerCount, runtime.init_with(.{ .workers = 200 }));
}
