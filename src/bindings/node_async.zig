const std = @import("std");
const in_place = @import("../io/in_place.zig");
const api = @import("node_api.zig");
const engine = @import("engine.zig");
const command_slot = @import("command_slot.zig");
const pool_module = @import("../io/pool.zig");

pub const requests_max = command_slot.requests_max;
const Phase = command_slot.Phase;
const Slot = command_slot.Slot;
const Buffers = command_slot.Buffers;

const Bridge = struct {
    owner: std.atomic.Value(usize) = .init(0),
    environment: std.atomic.Value(usize) = .init(0),
    pool: pool_module.Pool = .{},
    threaded: std.Io.Threaded = undefined,
    future: ?std.Io.Future(void) = null,
    function: api.ThreadsafeFunction = undefined,
    tail: usize = 0,
    completed: usize = 0,
    generation: usize = 0,
    closing: bool = false,
    slots: [requests_max]Slot = @splat(.{}),

    fn io(self: *Bridge) std.Io {
        return self.threaded.io();
    }

    fn run(self: *Bridge) void {
        defer _ = api.napi_release_threadsafe_function(self.function, 0);
        var owned_session: u32 = 0;
        defer command_slot.shutdown_owned_waiting(self.io(), owned_session);
        var head: usize = 0;
        while (true) {
            const slot = &self.slots[head % requests_max];
            const slot_buffers = &buffers[head % requests_max];
            const phase = slot.phase.load(.acquire);
            if (phase != .ready) {
                self.io().futexWait(Phase, &slot.phase.raw, phase) catch return;
                continue;
            }
            command_slot.execute(slot, slot_buffers);
            if (command_slot.opened_session(slot, slot_buffers)) |session| owned_session = session;
            if (command_slot.closed_session(slot, slot_buffers)) owned_session = 0;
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

pub const storage_bytes = @sizeOf(Bridge) + @sizeOf(@TypeOf(buffers));
var bridge: Bridge = .{};
var buffers: [requests_max]Buffers = undefined;

fn buffers_of(slot: *const Slot) *Buffers {
    return &buffers[command_slot.index_of(&bridge.slots, slot)];
}

fn hold_event_loop(env: api.Env, busy: bool) void {
    _ = if (busy)
        api.napi_ref_threadsafe_function(env, bridge.function)
    else
        api.napi_unref_threadsafe_function(env, bridge.function);
}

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
    bridge.completed = 0;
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
    hold_event_loop(env, false);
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
    @memcpy(buffers[bridge.tail % requests_max].input[0..source.len], source);
    slot.input_length = source.len;
    slot.id = id;
    slot.closes = std.mem.readInt(u32, source[4..8], .little) == 6;
    bridge.closing = slot.closes;
    slot.phase.store(.ready, .release);
    bridge.tail += 1;
    hold_event_loop(env, true);
    bridge.io().futexWake(Phase, &slot.phase.raw, 1);
}

fn validate_request(source: []const u8, id: u32) !void {
    if (source.len > engine.request_bytes_max) return error.InputTooLarge;
    if (source.len < 40 or id == 0) return error.InvalidEngineRequest;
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
        command_slot.discard_used(slot, buffers_of(slot));
        slot.phase.store(.free, .release);
        return;
    };
    var args: [4]api.Value = @splat(null);
    var receiver: api.Value = null;
    var result: api.Value = null;
    const slot_buffers = buffers_of(slot);
    const output = &slot_buffers.output;
    const valid = api.napi_create_uint32(env, slot.id, &args[0]) == 0 and
        api.napi_create_uint32(env, slot.code, &args[1]) == 0 and
        api.napi_create_string_utf8(env, &slot.message, slot.message_length, &args[2]) == 0 and
        api.napi_create_buffer_copy(env, slot.output_length, output, null, &args[3]) == 0 and
        api.napi_get_undefined(env, &receiver) == 0;
    const closes = slot.closes;
    command_slot.discard_used(slot, slot_buffers);
    slot.phase.store(.free, .release);
    bridge.completed += 1;
    if (closes) {
        finish(env);
    } else if (bridge.completed == bridge.tail) {
        hold_event_loop(env, false);
    }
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
