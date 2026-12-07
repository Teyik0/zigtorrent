const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");
const Io = std.Io;
const engine = @import("engine.zig");
const errors = @import("errors.zig");

pub const requests_max = 8;
pub const Phase = enum(u32) { free, ready, complete };

pub const Slot = struct {
    phase: std.atomic.Value(Phase) = .init(.free),
    id: u32 = 0,
    input_length: usize = 0,
    output_length: usize = 0,
    code: u32 = 0,
    message: [128]u8 = undefined,
    message_length: usize = 0,
    closes: bool = false,
};

pub const Buffers = struct {
    input: [engine.request_bytes_max]u8 align(std.heap.page_size_max),
    output: [engine.output_bytes_max]u8 align(std.heap.page_size_max),
};

pub fn code(err: anyerror) u32 {
    return @backingInt(errors.from_name(@errorName(err))) + 1;
}

pub fn index_of(slots: *const [requests_max]Slot, slot: *const Slot) usize {
    const index = (@intFromPtr(slot) - @intFromPtr(slots)) / @sizeOf(Slot);
    std.debug.assert(index < requests_max);
    return index;
}

pub fn execute(slot: *Slot, slot_buffers: *Buffers) void {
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

pub fn operation(slot_buffers: *const Buffers) u32 {
    return std.mem.readInt(u32, slot_buffers.input[4..8], .little);
}

pub fn opened_session(slot: *const Slot, slot_buffers: *const Buffers) ?u32 {
    if (slot.code != 0 or operation(slot_buffers) != 0 or slot.output_length < 8) return null;
    return std.mem.readInt(u32, slot_buffers.output[4..8], .little);
}

pub fn closed_session(slot: *const Slot, slot_buffers: *const Buffers) bool {
    return slot.code == 0 and operation(slot_buffers) == 6;
}

pub fn discard_used(slot: *const Slot, slot_buffers: *Buffers) void {
    discard_prefix(&slot_buffers.input, slot.input_length);
    discard_prefix(&slot_buffers.output, slot.output_length);
}

fn discard_prefix(bytes: []u8, used_bytes: usize) void {
    if (used_bytes == 0) return;
    const pages_bytes = std.mem.alignForward(usize, used_bytes, std.heap.pageSize());
    lazy_memory.discard(bytes[0..@min(pages_bytes, bytes.len)]);
}

pub fn shutdown_owned_waiting(io: Io, session: u32) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    while (true) {
        engine.shutdown_owned(session) catch {
            io.sleep(.fromMilliseconds(1), .awake) catch {};
            continue;
        };
        return;
    }
}

test "command slot: released buffers drop secrets from the used pages only" {
    const Fixture = struct {
        var slot_buffers: Buffers = undefined;
    };
    const page = std.heap.pageSize();
    const secret = "-----BEGIN PRIVATE KEY-----";
    @memcpy(Fixture.slot_buffers.input[0..secret.len], secret);
    @memcpy(Fixture.slot_buffers.output[0..secret.len], secret);
    Fixture.slot_buffers.output[page] = 7;
    const slot: Slot = .{ .input_length = secret.len, .output_length = secret.len };
    discard_used(&slot, &Fixture.slot_buffers);
    try std.testing.expect(std.mem.allEqual(u8, Fixture.slot_buffers.input[0..secret.len], 0));
    try std.testing.expect(std.mem.allEqual(u8, Fixture.slot_buffers.output[0..secret.len], 0));
    try std.testing.expectEqual(@as(u8, 7), Fixture.slot_buffers.output[page]);
    const idle: Slot = .{};
    discard_used(&idle, &Fixture.slot_buffers);
    try std.testing.expectEqual(@as(u8, 7), Fixture.slot_buffers.output[page]);
}

test "command slot: slot indices map back to their buffers" {
    const slots: [requests_max]Slot = @splat(.{});
    for (&slots, 0..) |*slot, index| try std.testing.expectEqual(index, index_of(&slots, slot));
}
