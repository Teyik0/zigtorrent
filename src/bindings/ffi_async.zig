const std = @import("std");
const in_place = @import("../io/in_place.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const io_event = @import("../io/event.zig");
const Io = std.Io;
const engine = @import("engine.zig");
const errors = @import("errors.zig");
const pool_module = @import("../io/pool.zig");
const stack_trim = @import("../io/stack_trim.zig");

pub const requests_max = 8;
const reserved = std.math.maxInt(u32);
const Phase = enum(u8) { free, ready, complete };
const Slot = struct {
    phase: std.atomic.Value(Phase) = .init(.free),
    id: u32 = 0,
    input_length: usize = 0,
    output_length: usize = 0,
    code: u32 = 0,
    message: [128]u8 = undefined,
    message_length: usize = 0,
    closes: bool = false,
};

const Buffers = struct {
    input: [engine.request_bytes_max]u8 align(std.heap.page_size_max),
    output: [engine.output_bytes_max]u8 align(std.heap.page_size_max),
};

const Notify = *const fn () callconv(.c) void;

const Bridge = struct {
    owner: std.atomic.Value(u32) = .init(0),
    notify: std.atomic.Value(usize) = .init(0),
    gate: std.atomic.Value(bool) = .init(false),
    stopping: std.atomic.Value(bool) = .init(false),
    stopped: std.atomic.Value(bool) = .init(false),
    pool: pool_module.Pool = .{},
    threaded: Io.Threaded = undefined,
    future: ?Io.Future(void) = null,
    wake: Io.Event = .unset,
    started: Io.Event = .unset,
    tail: usize = 0,
    received: std.atomic.Value(usize) = .init(0),
    generation: u32 = 0,
    closing: bool = false,
    owned_session: u32 = 0,
    slots: [requests_max]Slot = @splat(.{}),

    fn io(self: *Bridge) Io {
        return self.threaded.io();
    }

    fn run(self: *Bridge) void {
        defer self.cleanup();
        self.started.set(self.io());
        var head: usize = 0;
        while (!self.stopping.load(.acquire)) {
            const slot = &self.slots[head % requests_max];
            const slot_buffers = &buffers[head % requests_max];
            if (slot.phase.load(.acquire) != .ready) {
                stack_trim.release_unused();
                io_event.rearm(&self.wake);
                if (!self.stopping.load(.acquire) and slot.phase.load(.acquire) != .ready)
                    self.wake.wait(self.io()) catch return;
                continue;
            }
            execute(slot, slot_buffers);
            const operation = std.mem.readInt(u32, slot_buffers.input[4..8], .little);
            if (slot.code == 0 and operation == 0 and slot.output_length >= 8)
                self.owned_session = std.mem.readInt(u32, slot_buffers.output[4..8], .little);
            if (slot.code == 0 and operation == 6) self.owned_session = 0;
            const closes = slot.closes;
            slot.phase.store(.complete, .release);
            head += 1;
            self.announce();
            if (closes) return;
        }
    }

    fn announce(self: *Bridge) void {
        const address = self.notify.load(.acquire);
        if (address == 0) return;
        const callback: Notify = @ptrFromInt(address);
        callback();
    }

    fn valid(self: *const Bridge, token: u32) bool {
        return token != 0 and token != reserved and self.owner.load(.acquire) == token;
    }

    fn result(self: *Bridge, token: u32, id: u32) ?*Slot {
        if (!self.valid(token) or id == 0) return null;
        const slot = &self.slots[self.received.load(.acquire) % requests_max];
        if (slot.phase.load(.acquire) != .complete or slot.id != id) return null;
        return slot;
    }

    fn cleanup(self: *Bridge) void {
        while (true) {
            engine.shutdown_owned(self.owned_session) catch {
                self.io().sleep(.fromMilliseconds(1), .awake) catch continue;
                continue;
            };
            self.owned_session = 0;
            self.stopped.store(true, .release);
            return;
        }
    }

    fn finish(self: *Bridge, cancel: bool) !void {
        if (cancel) {
            self.stopping.store(true, .release);
            self.wake.set(self.io());
        }
        if (!self.stopped.load(.acquire)) return error.EngineBusy;
        if (self.future) |*future| future.await(self.io());
        self.future = null;
        self.threaded.deinit();
        self.notify.store(0, .release);
        self.owner.store(0, .release);
    }
};

pub const storage_bytes = @sizeOf(Bridge) + @sizeOf(@TypeOf(buffers));
var bridge: Bridge = .{};
var buffers: [requests_max]Buffers = undefined;

fn buffers_of(slot: *const Slot) *Buffers {
    const index = (@intFromPtr(slot) - @intFromPtr(&bridge.slots)) / @sizeOf(Slot);
    std.debug.assert(index < requests_max);
    return &buffers[index];
}

fn code(err: anyerror) u32 {
    return @backingInt(errors.from_name(@errorName(err))) + 1;
}

fn open() !void {
    if (bridge.owner.cmpxchgStrong(0, reserved, .acq_rel, .acquire) != null)
        return error.EngineAlreadyOpen;
    errdefer bridge.owner.store(0, .release);
    if (bridge.generation == reserved - 1) return error.GenerationExhausted;
    bridge.generation += 1;
    in_place.assign_defaults(@TypeOf(bridge.pool), &bridge.pool);
    bridge.tail = 0;
    bridge.notify.store(0, .release);
    bridge.received.store(0, .release);
    bridge.closing = false;
    bridge.owned_session = 0;
    bridge.stopping.store(false, .release);
    bridge.stopped.store(false, .release);
    bridge.wake = .unset;
    bridge.started = .unset;
    for (&bridge.slots) |*slot| slot.phase.store(.free, .release);
    bridge.threaded = .init(bridge.pool.allocator(), .{
        .stack_size = engine.bridge_stack_bytes,
        .async_limit = .limited(1),
        .concurrent_limit = .limited(1),
    });
    errdefer bridge.threaded.deinit();
    bridge.future = try bridge.io().concurrent(Bridge.run, .{&bridge});
    errdefer {
        bridge.future.?.cancel(bridge.io());
        bridge.future = null;
    }
    try bridge.started.wait(bridge.io());
    bridge.owner.store(bridge.generation, .release);
}

fn submit(token: u32, id: u32, source: ?[*]const u8, length: usize) !void {
    if (!bridge.valid(token) or bridge.closing) return error.EngineClosed;
    if (length > engine.request_bytes_max) return error.InputTooLarge;
    if (source == null or length < 40 or id == 0) return error.InvalidEngineRequest;
    const slot = &bridge.slots[bridge.tail % requests_max];
    if (slot.phase.load(.acquire) != .free) return error.QueueFull;
    const input = &buffers[bridge.tail % requests_max].input;
    @memcpy(input[0..length], source.?[0..length]);
    slot.input_length = length;
    slot.id = id;
    slot.closes = std.mem.readInt(u32, input[4..8], .little) == 6;
    bridge.closing = slot.closes;
    slot.phase.store(.ready, .release);
    bridge.tail += 1;
    bridge.wake.set(bridge.io());
}

fn execute(slot: *Slot, slot_buffers: *Buffers) void {
    slot.code = 0;
    slot.message_length = 0;
    slot.output_length = 0;
    const lease = engine.zt_engine_begin(&slot_buffers.input, slot.input_length);
    if (lease == 0) {
        slot.code = code(error.EngineBusy);
        return;
    }
    defer _ = engine.zt_engine_release(lease);
    if (engine.zt_engine_status(lease) != 0) {
        const pointer = engine.zt_engine_error_ptr(lease);
        const length = engine.zt_engine_error_len(lease);
        if (pointer != 0 and length != 0) {
            const message: [*]const u8 = @ptrFromInt(pointer);
            slot.message_length = @min(length, slot.message.len);
            @memcpy(slot.message[0..slot.message_length], message[0..slot.message_length]);
        }
        slot.code = @backingInt(errors.from_name(slot.message[0..slot.message_length])) + 1;
        return;
    }
    const pointer = engine.zt_engine_result_ptr(lease);
    const length = engine.zt_engine_result_len(lease);
    if (pointer == 0 or length == 0 or length > slot_buffers.output.len) {
        slot.code = code(error.InvalidNativeResult);
        return;
    }
    const output: [*]const u8 = @ptrFromInt(pointer);
    @memcpy(slot_buffers.output[0..length], output[0..length]);
    slot.output_length = length;
}

pub export fn zt_async_open() callconv(.c) u32 {
    if (bridge.gate.cmpxchgStrong(false, true, .acquire, .monotonic) != null)
        return code(error.EngineBusy);
    defer bridge.gate.store(false, .release);
    open() catch |err| return code(err);
    return 0;
}

pub export fn zt_async_token() callconv(.c) u32 {
    const token = bridge.owner.load(.acquire);
    return if (token == reserved) 0 else token;
}

pub export fn zt_async_submit(
    token: u32,
    id: u32,
    source: ?[*]const u8,
    length: usize,
) callconv(.c) u32 {
    if (bridge.gate.cmpxchgStrong(false, true, .acquire, .monotonic) != null)
        return code(error.EngineBusy);
    defer bridge.gate.store(false, .release);
    submit(token, id, source, length) catch |err| return code(err);
    return 0;
}

pub export fn zt_async_notify(token: u32, callback: usize) callconv(.c) u32 {
    if (!bridge.valid(token)) return code(error.EngineClosed);
    bridge.notify.store(callback, .release);
    return 0;
}

pub export fn zt_async_poll(token: u32) callconv(.c) u32 {
    if (!bridge.valid(token)) return 0;
    const slot = &bridge.slots[bridge.received.load(.acquire) % requests_max];
    return if (slot.phase.load(.acquire) == .complete) slot.id else 0;
}

pub export fn zt_async_status(token: u32, id: u32) callconv(.c) u32 {
    const slot = bridge.result(token, id) orelse return code(error.InvalidEngineRequest);
    return slot.code;
}

pub export fn zt_async_result_ptr(token: u32, id: u32) callconv(.c) usize {
    const slot = bridge.result(token, id) orelse return 0;
    if (slot.code != 0 or slot.output_length == 0) return 0;
    return @intFromPtr(&buffers_of(slot).output);
}

pub export fn zt_async_result_len(token: u32, id: u32) callconv(.c) u32 {
    const slot = bridge.result(token, id) orelse return 0;
    return if (slot.code == 0) @intCast(slot.output_length) else 0;
}

pub export fn zt_async_error_ptr(token: u32, id: u32) callconv(.c) usize {
    const slot = bridge.result(token, id) orelse return 0;
    return if (slot.message_length != 0) @intFromPtr(&slot.message) else 0;
}

pub export fn zt_async_error_len(token: u32, id: u32) callconv(.c) u32 {
    const slot = bridge.result(token, id) orelse return 0;
    return @intCast(slot.message_length);
}

pub export fn zt_async_release(token: u32, id: u32) callconv(.c) u32 {
    if (bridge.gate.cmpxchgStrong(false, true, .acquire, .monotonic) != null)
        return code(error.EngineBusy);
    defer bridge.gate.store(false, .release);
    const slot = bridge.result(token, id) orelse return code(error.InvalidEngineRequest);
    if (slot.closes) bridge.finish(false) catch |err| return code(err);
    const slot_buffers = buffers_of(slot);
    trim(&slot_buffers.input, slot.input_length);
    trim(&slot_buffers.output, slot.output_length);
    slot.phase.store(.free, .release);
    _ = bridge.received.fetchAdd(1, .release);
    return 0;
}

fn trim(bytes: []u8, used_bytes: usize) void {
    if (used_bytes == 0) return;
    const pages_bytes = std.mem.alignForward(usize, used_bytes, std.heap.pageSize());
    lazy_memory.discard(bytes[0..@min(pages_bytes, bytes.len)]);
}

pub export fn zt_async_abort(token: u32) callconv(.c) u32 {
    if (bridge.gate.cmpxchgStrong(false, true, .acquire, .monotonic) != null)
        return code(error.EngineBusy);
    defer bridge.gate.store(false, .release);
    if (!bridge.valid(token)) return code(error.EngineClosed);
    bridge.finish(true) catch |err| return code(err);
    return 0;
}

fn abort_bridge(token: u32) !void {
    for (0..1000) |_| {
        const status = zt_async_abort(token);
        if (status == 0) return;
        if (status != code(error.EngineBusy)) return error.InvalidNativeResult;
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

fn await_result(token: u32, id: u32) !void {
    for (0..1000) |_| {
        if (zt_async_poll(token) == id) return;
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "FFI actor: bounded queue copies input and leases output without new allocations" {
    try std.testing.expectEqual(@as(u32, 0), zt_async_open());
    const token = zt_async_token();
    defer abort_bridge(token) catch {};
    try std.testing.expect(token != 0);
    try std.testing.expectEqual(code(error.EngineAlreadyOpen), zt_async_open());
    const allocations = bridge.pool.snapshot().calls;
    var source: [40]u8 = @splat(0);
    for (0..2) |cycle| {
        for (0..requests_max) |index| {
            const id: u32 = @intCast(1 + cycle * requests_max + index);
            try std.testing.expectEqual(
                @as(u32, 0),
                zt_async_submit(token, id, &source, source.len),
            );
            source[0] = 123;
            try std.testing.expectEqual(@as(u8, 0), buffers[index].input[0]);
            source[0] = 0;
        }
        try std.testing.expectEqual(
            code(error.QueueFull),
            zt_async_submit(token, 99, &source, source.len),
        );
        for (0..requests_max) |index| {
            const id: u32 = @intCast(1 + cycle * requests_max + index);
            try await_result(token, id);
            try std.testing.expect(zt_async_status(token, id) != 0);
            try std.testing.expectEqual(@as(usize, 0), zt_async_result_ptr(token, id));
            try std.testing.expectEqual(@as(u32, 0), zt_async_result_len(token, id));
            try std.testing.expectEqual(@as(u32, 0), zt_async_release(token, id));
            try std.testing.expectEqual(
                code(error.InvalidEngineRequest),
                zt_async_release(token, id),
            );
        }
    }
    try std.testing.expectEqual(allocations, bridge.pool.snapshot().calls);
    try std.testing.expectEqual(
        code(error.InvalidEngineRequest),
        zt_async_submit(token, 1, null, 40),
    );
    try std.testing.expectEqual(
        code(error.InputTooLarge),
        zt_async_submit(token, 1, null, engine.request_bytes_max + 1),
    );
}

test "FFI actor: stale generations cannot abort or submit into a replacement bridge" {
    try std.testing.expectEqual(@as(u32, 0), zt_async_open());
    const previous = zt_async_token();
    try abort_bridge(previous);
    try std.testing.expectEqual(@as(u32, 0), zt_async_open());
    const current = zt_async_token();
    defer abort_bridge(current) catch {};
    try std.testing.expect(current != previous);
    try std.testing.expectEqual(code(error.EngineClosed), zt_async_abort(previous));
    var source: [40]u8 = @splat(0);
    try std.testing.expectEqual(
        code(error.EngineClosed),
        zt_async_submit(previous, 1, &source, source.len),
    );
    try std.testing.expectEqual(@as(u32, 0), zt_async_submit(current, 1, &source, source.len));
    try await_result(current, 1);
    try std.testing.expectEqual(@as(u32, 0), zt_async_release(current, 1));
}

var notified_count: std.atomic.Value(u32) = .init(0);

fn count_notification() callconv(.c) void {
    _ = notified_count.fetchAdd(1, .release);
}

fn await_notified(expected: u32) !void {
    for (0..1000) |_| {
        if (notified_count.load(.acquire) == expected) return;
        try std.testing.io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "FFI actor: completion notifies the registered callback instead of requiring polls" {
    try std.testing.expectEqual(@as(u32, 0), zt_async_open());
    const token = zt_async_token();
    defer abort_bridge(token) catch {};
    try std.testing.expectEqual(code(error.EngineClosed), zt_async_notify(token +% 1, 0));
    notified_count.store(0, .release);
    try std.testing.expectEqual(
        @as(u32, 0),
        zt_async_notify(token, @intFromPtr(&count_notification)),
    );
    var source: [40]u8 = @splat(0);
    try std.testing.expectEqual(@as(u32, 0), zt_async_submit(token, 1, &source, source.len));
    try await_result(token, 1);
    try await_notified(1);
    try std.testing.expectEqual(@as(u32, 0), zt_async_release(token, 1));
    try std.testing.expectEqual(@as(u32, 0), zt_async_notify(token, 0));
    try std.testing.expectEqual(@as(u32, 0), zt_async_submit(token, 2, &source, source.len));
    try await_result(token, 2);
    try std.testing.expectEqual(@as(u32, 1), notified_count.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), zt_async_release(token, 2));
}

fn engine_request(operation: u32, session: u32) [40]u8 {
    var source: [40]u8 = @splat(0);
    @memcpy(source[0..4], "ZTE1");
    std.mem.writeInt(u32, source[4..8], operation, .little);
    std.mem.writeInt(u32, source[36..40], session, .little);
    return source;
}

fn raw_command(operation: u32, session: u32) !u32 {
    const source = engine_request(operation, session);
    const lease = engine.zt_engine_begin(&source, source.len);
    if (lease == 0) return error.EngineBusy;
    defer _ = engine.zt_engine_release(lease);
    if (engine.zt_engine_status(lease) != 0) return error.TransferFailed;
    const pointer = engine.zt_engine_result_ptr(lease);
    if (pointer == 0 or engine.zt_engine_result_len(lease) < 8) return error.InvalidNativeResult;
    const bytes: [*]const u8 = @ptrFromInt(pointer);
    return std.mem.readInt(u32, bytes[4..8], .little);
}

test "FFI actor: held foreign ABI lease retains cleanup ownership until the worker can close" {
    try std.testing.expectEqual(@as(u32, 0), zt_async_open());
    const token = zt_async_token();
    defer abort_bridge(token) catch {};
    const source = engine_request(0, 0);
    try std.testing.expectEqual(@as(u32, 0), zt_async_submit(token, 1, &source, source.len));
    try await_result(token, 1);
    try std.testing.expectEqual(@as(u32, 0), zt_async_status(token, 1));
    try std.testing.expectEqual(@as(u32, 0), zt_async_release(token, 1));
    const held = engine.zt_engine_empty();
    try std.testing.expect(held != 0);
    try std.testing.expectEqual(code(error.EngineBusy), zt_async_abort(token));
    try std.testing.expectEqual(token, zt_async_token());
    try std.testing.expectEqual(@as(u32, 0), engine.zt_engine_release(held));
    try abort_bridge(token);
    try std.testing.expectEqual(@as(u32, 0), zt_async_token());
}

test "FFI actor: cleanup never closes a replacement session opened through the raw ABI" {
    try std.testing.expectEqual(@as(u32, 0), zt_async_open());
    const token = zt_async_token();
    defer abort_bridge(token) catch {};
    const source = engine_request(0, 0);
    try std.testing.expectEqual(@as(u32, 0), zt_async_submit(token, 1, &source, source.len));
    try await_result(token, 1);
    try std.testing.expectEqual(@as(u32, 0), zt_async_status(token, 1));
    const pointer = zt_async_result_ptr(token, 1);
    try std.testing.expect(pointer != 0);
    const bytes: [*]const u8 = @ptrFromInt(pointer);
    const original = std.mem.readInt(u32, bytes[4..8], .little);
    try std.testing.expectEqual(@as(u32, 0), zt_async_release(token, 1));
    _ = try raw_command(6, original);
    const replacement = try raw_command(0, 0);
    defer _ = raw_command(6, replacement) catch {};
    try std.testing.expect(replacement != original);
    try abort_bridge(token);
    try std.testing.expectEqual(replacement, try raw_command(6, replacement));
}

test "FFI actor: idle abort notifications survive repeated startup races" {
    for (0..32) |_| {
        try std.testing.expectEqual(@as(u32, 0), zt_async_open());
        const token = zt_async_token();
        try abort_bridge(token);
        try std.testing.expectEqual(@as(u32, 0), zt_async_token());
    }
}
