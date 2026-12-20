const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const policy = @import("../session/file_policy.zig");
const errors = @import("errors.zig");

pub const Request = struct {
    operation: u32,
    handle: u32,
    session: u32,
    priorities: []const u8,
    first_last: bool,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < 40 or !std.mem.eql(u8, bytes[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation != 21 and operation != 22) return error.InvalidEngineOperation;
    const flags = read_u32(bytes, 24);
    const count: usize = read_u32(bytes, 28);
    if (read_u32(bytes, 12) != 0 or read_u32(bytes, 16) != 0 or
        read_u32(bytes, 20) != 0 or read_u32(bytes, 32) != 0 or flags > 1)
        return error.InvalidEngineRequest;
    if (operation == 22 and (flags != 0 or count != 0))
        return error.InvalidEngineRequest;
    if (operation == 21 and (count == 0 or count > policy.files_capacity_max))
        return error.FilePriorityCountMismatch;
    if (bytes.len != 40 + count) return error.InvalidEngineRequest;
    for (bytes[40..]) |priority| {
        if (priority > 7) return error.InvalidFilePriority;
    }
    return .{
        .operation = operation,
        .handle = read_u32(bytes, 8),
        .session = read_u32(bytes, 36),
        .priorities = bytes[40..],
        .first_last = flags != 0,
    };
}

pub const header_bytes = 104;

pub fn tables_capacity(output: []const u8) usize {
    if (output.len < header_bytes) return 0;
    return (output.len - header_bytes) / 2;
}

pub fn requested_table(output: []u8, count: usize) []u8 {
    return output[header_bytes..][0..count];
}

pub fn applied_table(output: []u8, count: usize) []u8 {
    return output[header_bytes + count ..][0..count];
}

pub fn encode(output: []u8, session: u32, handle: u32, value: policy.Snapshot) ![]const u8 {
    const count: usize = value.file_count;
    if (count == 0 or count != value.files_count) return error.FilePolicyNotReady;
    if (output.len < header_bytes + count * 2) return error.OutputTooSmall;
    @memcpy(requested_table(output, count), value.priorities[0..count]);
    @memcpy(applied_table(output, count), value.applied_priorities[0..count]);
    return encode_placed(output, session, handle, value);
}

pub fn encode_placed(
    output: []u8,
    session: u32,
    handle: u32,
    value: policy.Snapshot,
) ![]const u8 {
    const count: usize = value.files_count;
    if (count == 0 or count > policy.files_capacity_max) return error.FilePolicyNotReady;
    const length = header_bytes + count * 2;
    if (output.len < length) return error.OutputTooSmall;
    @memset(output[0..header_bytes], 0);
    @memcpy(output[0..4], "ZTP1");
    write_u32(output, 4, session);
    write_u32(output, 8, handle);
    write_u32(output, 12, @intCast(count));
    write_u64(output, 16, value.requested_generation);
    write_u64(output, 24, value.applied_generation);
    write_u64(output, 32, value.completed_generation);
    write_u64(output, 40, value.selected_files);
    write_u64(output, 48, value.requested_files);
    write_u64(output, 56, value.counters.target_bytes);
    write_u64(output, 64, value.counters.verified_bytes);
    write_u32(output, 72, value.counters.target_pieces);
    write_u32(output, 76, value.counters.verified_pieces);
    write_u32(output, 80, encode_flags(value));
    if (value.failure) |failure|
        write_u32(output, 84, @backingInt(errors.from_name(@errorName(failure))) + 1);
    write_u64(output, 88, value.created_files);
    write_u32(output, 96, value.invalidated_pieces);
    write_u32(output, 100, value.recovered_pieces);
    return output[0..length];
}

fn encode_flags(value: policy.Snapshot) u32 {
    return @as(u32, @intFromBool(value.pending)) |
        (@as(u32, @intFromBool(value.applying)) << 1) |
        (@as(u32, @intFromBool(value.first_last)) << 2) |
        (@as(u32, @intFromBool(value.requested_first_last)) << 3);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn write_u64(bytes: []u8, offset: usize, value: u64) void {
    std.mem.writeInt(u64, bytes[offset..][0..8], value, .little);
}

test "file policy ABI validates every priority byte reserved field and truncation" {
    var bytes: [104]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 21);
    write_u32(&bytes, 8, 7);
    write_u32(&bytes, 24, 1);
    write_u32(&bytes, 28, 64);
    write_u32(&bytes, 36, 11);
    @memset(bytes[40..], 7);
    const request = try decode(&bytes);
    try std.testing.expectEqual(@as(u32, 11), request.session);
    try std.testing.expectEqual(@as(u32, 7), request.handle);
    try std.testing.expect(request.first_last);
    for (0..bytes.len) |length| {
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..length]));
    }
    for (40..bytes.len) |index| {
        bytes[index] = 8;
        try std.testing.expectError(error.InvalidFilePriority, decode(&bytes));
        bytes[index] = 7;
    }
    for ([_]usize{ 12, 16, 20, 32 }) |offset| {
        write_u32(&bytes, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
        write_u32(&bytes, offset, 0);
    }
    write_u32(&bytes, 24, 2);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
    write_u32(&bytes, 24, 0);
    write_u32(&bytes, 28, policy.files_capacity_max + 1);
    try std.testing.expectError(error.FilePriorityCountMismatch, decode(&bytes));
    write_u32(&bytes, 28, 65);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
    write_u32(&bytes, 28, 0);
    try std.testing.expectError(error.FilePriorityCountMismatch, decode(bytes[0..40]));
    write_u32(&bytes, 4, 22);
    _ = try decode(bytes[0..40]);
    write_u32(&bytes, 24, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..40]));
}

test "file policy ABI preserves generations masks counters and owned priority snapshots" {
    var controller: policy.Controller = .{};
    const io = testing_io;
    try controller.configure(io, 64, @as(u64, 1) << 63);
    controller.requested_generation = (@as(u64, 1) << 54) + 3;
    controller.applied_generation = controller.requested_generation - 1;
    controller.completed_generation = controller.applied_generation - 1;
    controller.counters = .{
        .target_bytes = (@as(u64, 1) << 55) + 7,
        .verified_bytes = 42,
        .target_pieces = 65536,
        .verified_pieces = 3,
    };
    controller.failure = error.AccessDenied;
    var bytes: [232]u8 = undefined;
    const result = try encode(&bytes, 5, 19, controller.snapshot(io));
    try std.testing.expectEqual(@as(usize, 232), result.len);
    try std.testing.expectEqualStrings("ZTP1", result[0..4]);
    try std.testing.expectEqual(controller.requested_generation, std.mem.readInt(u64, result[16..24], .little));
    try std.testing.expectEqual(controller.selected_files, std.mem.readInt(u64, result[40..48], .little));
    try std.testing.expectEqual(@as(u32, 91), read_u32(result, 84));
    try std.testing.expectEqual(@as(u8, 4), result[167]);
    try std.testing.expectEqual(@as(u8, 4), result[231]);
    try std.testing.expectError(error.OutputTooSmall, encode(bytes[0..231], 5, 19, controller.snapshot(io)));
}

test "file policy ABI bounded request fuzzing" {
    try std.testing.fuzz({}, fuzz_request, .{});
}

fn fuzz_request(_: void, smith: *std.testing.Smith) !void {
    var bytes: [232]u8 = undefined;
    var length = smith.index(bytes.len + 1);
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        @memset(bytes[0..40], 0);
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, if (smith.value(bool)) 21 else 22);
        const count = smith.index(66);
        write_u32(&bytes, 28, @intCast(count));
        write_u32(&bytes, 24, @intCast(smith.index(3)));
        length = 40 + count;
        for (bytes[40..length]) |*byte| byte.* = @intCast(smith.index(9));
    }
    const value = decode(bytes[0..length]) catch return;
    try std.testing.expect(value.operation == 21 or value.operation == 22);
    try std.testing.expect(value.priorities.len <= 65);
    if (value.operation == 21) try std.testing.expect(value.priorities.len != 0);
    if (value.operation == 22) {
        try std.testing.expectEqual(@as(usize, 0), value.priorities.len);
        try std.testing.expect(!value.first_last);
    }
    for (value.priorities) |priority| try std.testing.expect(priority <= 7);
}

test "file policy ABI places tables beyond sixty four files without truncation" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var memory = try policy.FilePolicyMemory.init(allocator, 200);
    defer memory.deinit(allocator);
    var controller = try policy.Controller.init_with_memory(memory);
    var words: [4]u64 = @splat(0);
    words[2] = 0b101;
    try controller.configure_set(io, 200, &words);
    var output: [header_bytes + 400]u8 = undefined;
    const value = try controller.snapshot_tables(
        io,
        requested_table(&output, 200),
        applied_table(&output, 200),
    );
    const encoded = try encode_placed(&output, 3, 9, value);
    try std.testing.expectEqual(@as(usize, header_bytes + 400), encoded.len);
    try std.testing.expectEqual(@as(u32, 200), read_u32(encoded, 12));
    try std.testing.expectEqual(@as(u8, 4), encoded[header_bytes + 128]);
    try std.testing.expectEqual(@as(u8, 0), encoded[header_bytes + 129]);
    try std.testing.expectEqual(@as(u8, 4), encoded[header_bytes + 200 + 130]);
    try std.testing.expectError(error.FilePolicyNotReady, encode(&output, 3, 9, value));
    try std.testing.expectError(
        error.OutputTooSmall,
        encode_placed(output[0 .. header_bytes + 399], 3, 9, value),
    );
    var request: [40 + 200]u8 = @splat(0);
    @memcpy(request[0..4], "ZTE1");
    write_u32(&request, 4, 21);
    write_u32(&request, 28, 200);
    try std.testing.expectEqual(@as(usize, 200), (try decode(&request)).priorities.len);
}
