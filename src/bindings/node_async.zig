const std = @import("std");
const in_place = @import("../io/in_place.zig");
const api = @import("node_api.zig");
const engine = @import("engine.zig");
const errors = @import("errors.zig");
const pool_module = @import("../io/pool.zig");

pub const requests_max = 8;
const Phase = enum(u32) { free, ready, complete };
const Slot = struct {
    phase: std.atomic.Value(Phase) = .init(.free),
    id: u32 = 0,
    input_length: usize = 0,
    output_length: usize = 0,
    code: u32 = 0,
    message: [128]u8 = undefined,
    message_length: usize = 0,
    closes: bool = false,
    input: [engine.request_bytes_max]u8 = undefined,
    output: [engine.output_bytes_max]u8 = undefined,
};

const Bridge = struct {
    owner: std.atomic.Value(usize) = .init(0),
    environment: std.atomic.Value(usize) = .init(0),
    pool: pool_module.Pool = .{},
    threaded: std.Io.Threaded = undefined,
    future: ?std.Io.Future(void) = null,
    function: api.ThreadsafeFunction = undefined,
    tail: usize = 0,
    generation: usize = 0,
    closing: bool = false,
    slots: [requests_max]Slot = @splat(.{}),

    fn io(self: *Bridge) std.Io {
        return self.threaded.io();
    }

    fn run(self: *Bridge) void {
        defer _ = api.napi_release_threadsafe_function(self.function, 0);
        var owned_session: u32 = 0;
        defer engine.shutdown_owned(owned_session) catch {};
        var head: usize = 0;
        while (true) {
            const slot = &self.slots[head % requests_max];
            const phase = slot.phase.load(.acquire);
            if (phase != .ready) {
                self.io().futexWait(Phase, &slot.phase.raw, phase) catch return;
                continue;
            }
            execute(slot);
            const operation = std.mem.readInt(u32, slot.input[4..8], .little);
            if (slot.code == 0 and operation == 0)
                owned_session = std.mem.readInt(u32, slot.output[4..8], .little);
            if (slot.code == 0 and operation == 6) owned_session = 0;
            const closes = slot.closes;
            slot.phase.store(.complete, .release);
            if (api.napi_call_threadsafe_function(self.function, slot, 0) != 0) {
                slot.phase.store(.free, .release);
                return;
            }
            head += 1;
            if (closes) return;
        }
    }
};

pub const storage_bytes = @sizeOf(Bridge);
var bridge: Bridge = .{};

pub fn open(env: api.Env, callback: api.Value) !void {
    if (bridge.owner.cmpxchgStrong(0, std.math.maxInt(usize), .acq_rel, .acquire) != null) {
        return error.EngineAlreadyOpen;
    }
    errdefer bridge.owner.store(0, .release);
    if (bridge.generation == std.math.maxInt(usize) - 1) return error.GenerationExhausted;
    bridge.generation += 1;
    bridge.environment.store(@intFromPtr(env), .release);
    in_place.assign_defaults(@TypeOf(bridge.pool), &bridge.pool);
    bridge.tail = 0;
    bridge.closing = false;
    for (&bridge.slots) |*slot| slot.phase.store(.free, .release);
    bridge.threaded = .init(bridge.pool.allocator(), .{
        .stack_size = engine.bridge_stack_bytes,
        .async_limit = .limited(1),
        .concurrent_limit = .limited(1),
    });
    errdefer bridge.threaded.deinit();
    var name: api.Value = null;
    if (api.napi_create_string_utf8(env, "zigtorrent", 10, &name) != 0) {
        return error.NodeApiFailure;
    }
    if (api.napi_create_threadsafe_function(
        env,
        callback,
        null,
        name,
        requests_max,
        1,
        @ptrFromInt(bridge.generation),
        finalized,
        null,
        complete,
        &bridge.function,
    ) != 0) return error.NodeApiFailure;
    errdefer _ = api.napi_release_threadsafe_function(bridge.function, 1);
    if (api.napi_add_env_cleanup_hook(env, cleanup, null) != 0) return error.NodeApiFailure;
    errdefer _ = api.napi_remove_env_cleanup_hook(env, cleanup, null);
    if (api.napi_acquire_threadsafe_function(bridge.function) != 0) return error.NodeApiFailure;
    errdefer _ = api.napi_release_threadsafe_function(bridge.function, 0);
    bridge.future = try bridge.io().concurrent(Bridge.run, .{&bridge});
    bridge.owner.store(bridge.generation, .release);
}

pub fn submit(env: api.Env, source: []const u8, id: u32) !void {
    const owner = bridge.owner.load(.acquire);
    if (owner == 0 or owner == std.math.maxInt(usize) or
        bridge.environment.load(.acquire) != @intFromPtr(env)) return error.EngineClosed;
    if (bridge.closing) {
        return error.EngineClosed;
    }
    try validate_request(source, id);
    const slot = &bridge.slots[bridge.tail % requests_max];
    if (slot.phase.load(.acquire) != .free) return error.QueueFull;
    @memcpy(slot.input[0..source.len], source);
    slot.input_length = source.len;
    slot.id = id;
    slot.closes = std.mem.readInt(u32, source[4..8], .little) == 6;
    bridge.closing = slot.closes;
    slot.phase.store(.ready, .release);
    bridge.tail += 1;
    bridge.io().futexWake(Phase, &slot.phase.raw, 1);
}

fn validate_request(source: []const u8, id: u32) !void {
    if (source.len > engine.request_bytes_max) return error.InputTooLarge;
    if (source.len < 40 or id == 0) return error.InvalidEngineRequest;
}

fn execute(slot: *Slot) void {
    slot.code = 0;
    slot.message_length = 0;
    slot.output_length = 0;
    const lease = engine.zt_engine_begin(&slot.input, slot.input_length);
    if (lease == 0) {
        slot.code = @backingInt(errors.Code.EngineBusy) + 1;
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
    if (pointer == 0 or length == 0 or length > slot.output.len) {
        slot.code = @backingInt(errors.Code.InvalidNativeResult) + 1;
        return;
    }
    const output: [*]const u8 = @ptrFromInt(pointer);
    @memcpy(slot.output[0..length], output[0..length]);
    slot.output_length = length;
}

fn finish(env: api.Env) void {
    if (bridge.future) |*future| future.await(bridge.io());
    bridge.future = null;
    _ = api.napi_remove_env_cleanup_hook(env, cleanup, null);
    bridge.threaded.deinit();
    _ = api.napi_release_threadsafe_function(bridge.function, 0);
    bridge.owner.store(0, .release);
}

fn cleanup(_: ?*anyopaque) callconv(.c) void {
    if (bridge.future) |*future| future.cancel(bridge.io());
    bridge.future = null;
    bridge.threaded.deinit();
    _ = api.napi_release_threadsafe_function(bridge.function, 1);
}

fn finalized(_: ?api.Env, data: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
    _ = bridge.owner.cmpxchgStrong(@intFromPtr(data), 0, .release, .monotonic);
}

fn complete(
    environment: ?api.Env,
    callback: api.Value,
    _: ?*anyopaque,
    data: ?*anyopaque,
) callconv(.c) void {
    const slot: *Slot = @ptrCast(@alignCast(data orelse return));
    std.debug.assert(slot.phase.load(.acquire) == .complete);
    const env = environment orelse {
        slot.phase.store(.free, .release);
        return;
    };
    var args: [4]api.Value = @splat(null);
    var receiver: api.Value = null;
    var result: api.Value = null;
    const valid = api.napi_create_uint32(env, slot.id, &args[0]) == 0 and
        api.napi_create_uint32(env, slot.code, &args[1]) == 0 and
        api.napi_create_string_utf8(env, &slot.message, slot.message_length, &args[2]) == 0 and
        api.napi_create_buffer_copy(env, slot.output_length, &slot.output, null, &args[3]) == 0 and
        api.napi_get_undefined(env, &receiver) == 0;
    const closes = slot.closes;
    slot.phase.store(.free, .release);
    if (closes) finish(env);
    if (valid) _ = api.napi_call_function(env, receiver, callback, args.len, &args, &result);
}

test "native command bridge: rejects truncated oversized and unidentifiable requests" {
    const source: [40]u8 = @splat(0);
    for (0..source.len) |length| {
        try std.testing.expectError(
            error.InvalidEngineRequest,
            validate_request(source[0..length], 1),
        );
    }
    try std.testing.expectError(error.InvalidEngineRequest, validate_request(&source, 0));
    try validate_request(&source, 1);
    const Oversized = struct {
        var bytes: [engine.request_bytes_max + 1]u8 = undefined;
    };
    try std.testing.expectError(error.InputTooLarge, validate_request(&Oversized.bytes, 1));
}
