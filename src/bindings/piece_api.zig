const std = @import("std");
const engine_module = @import("../session/engine.zig");
const piece_controls = engine_module.piece_controls;
const file_policy = @import("../session/file_policy.zig");

pub const header_bytes = 40;
pub const output_header_bytes = 24;
pub const queue_entry_header_bytes = 8;
pub const operation_sequential = 100;
pub const operation_set_sequential = 101;
pub const operation_piece_priorities = 102;
pub const operation_prioritize_pieces = 103;
pub const operation_piece_priority = 104;
pub const operation_set_piece_priority = 105;
pub const operation_set_piece_deadline = 106;
pub const operation_reset_piece_deadline = 107;
pub const operation_clear_piece_deadlines = 108;
pub const operation_have_piece = 109;
pub const operation_read_piece = 110;
pub const operation_read_piece_data = 111;
pub const operation_file_progress = 112;
pub const operation_piece_availability = 113;
pub const operation_download_queue = 114;
pub const operation_upload_mode = 115;
pub const operation_set_upload_mode = 116;
pub const operation_first = operation_sequential;
pub const operation_last = operation_set_upload_mode;
pub const flag_alert_when_available: u32 = 1;
pub const request_bytes_max = header_bytes + piece_controls.pieces_max;
pub const output_bytes_max = output_header_bytes + @max(
    file_policy.files_capacity_max * @sizeOf(u64),
    piece_controls.queue_pieces_max *
        (queue_entry_header_bytes + piece_controls.queue_blocks_max),
);

pub const Command = union(enum) {
    sequential,
    set_sequential: bool,
    upload_mode,
    set_upload_mode: bool,
    piece_priorities,
    prioritize_pieces: []const u8,
    piece_priority: u32,
    set_piece_priority: struct { piece_index: u32, priority: u8 },
    set_piece_deadline: engine_module.PieceDeadline,
    reset_piece_deadline: u32,
    clear_piece_deadlines,
    have_piece: u32,
    read_piece: u32,
    read_piece_data: struct { request: engine_module.PieceRead, length_bytes: u32 },
    file_progress,
    piece_availability,
    download_queue,
};

pub const Request = struct {
    operation: u32,
    handle: u32,
    session: u32,
    command: Command,
};

const Words = struct { first: u32, second: u32, third: u32, fourth: u32, payload: []const u8 };

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < operation_first or operation > operation_last)
        return error.InvalidEngineOperation;
    const handle = read_u32(bytes, 8);
    if (handle == 0) return error.InvalidTransferHandle;
    if (read_u32(bytes, 28) != 0 or read_u32(bytes, 32) != 0) return error.InvalidEngineRequest;
    const words: Words = .{
        .first = read_u32(bytes, 12),
        .second = read_u32(bytes, 16),
        .third = read_u32(bytes, 20),
        .fourth = read_u32(bytes, 24),
        .payload = bytes[header_bytes..],
    };
    return .{
        .operation = operation,
        .handle = handle,
        .session = read_u32(bytes, 36),
        .command = try decode_command(operation, words),
    };
}

fn decode_command(operation: u32, words: Words) !Command {
    if (operation == operation_prioritize_pieces) {
        if (words.first != words.payload.len or words.second != 0 or words.third != 0 or
            words.fourth != 0) return error.InvalidEngineRequest;
        return .{ .prioritize_pieces = words.payload };
    }
    if (words.payload.len != 0) return error.InvalidEngineRequest;
    return switch (operation) {
        operation_set_piece_priority => {
            try zero(&.{ words.third, words.fourth });
            if (words.second > piece_controls.priority_max) return error.InvalidPiecePriority;
            return .{ .set_piece_priority = .{
                .piece_index = words.first,
                .priority = @intCast(words.second),
            } };
        },
        operation_set_piece_deadline => {
            try zero(&.{words.fourth});
            if (words.third & ~flag_alert_when_available != 0) return error.InvalidEngineRequest;
            return .{ .set_piece_deadline = .{
                .piece_index = words.first,
                .deadline_ms = words.second,
                .alert_when_available = words.third & flag_alert_when_available != 0,
            } };
        },
        operation_read_piece_data => {
            if (words.second == 0 or words.second > engine_module.read_bytes_max)
                return error.InvalidReadLength;
            return .{ .read_piece_data = .{
                .request = .{
                    .piece_index = words.first,
                    .offset_bytes = @as(u64, words.fourth) << 32 | words.third,
                },
                .length_bytes = words.second,
            } };
        },
        else => decode_simple(operation, words),
    };
}

fn decode_simple(operation: u32, words: Words) !Command {
    try zero(&.{ words.second, words.third, words.fourth });
    return switch (operation) {
        operation_set_sequential => {
            if (words.first > 1) return error.InvalidEngineRequest;
            return .{ .set_sequential = words.first == 1 };
        },
        operation_set_upload_mode => {
            if (words.first > 1) return error.InvalidEngineRequest;
            return .{ .set_upload_mode = words.first == 1 };
        },
        operation_piece_priority => .{ .piece_priority = words.first },
        operation_reset_piece_deadline => .{ .reset_piece_deadline = words.first },
        operation_have_piece => .{ .have_piece = words.first },
        operation_read_piece => .{ .read_piece = words.first },
        else => {
            try zero(&.{words.first});
            return switch (operation) {
                operation_sequential => .sequential,
                operation_upload_mode => .upload_mode,
                operation_piece_priorities => .piece_priorities,
                operation_clear_piece_deadlines => .clear_piece_deadlines,
                operation_file_progress => .file_progress,
                operation_piece_availability => .piece_availability,
                operation_download_queue => .download_queue,
                else => error.InvalidEngineOperation,
            };
        },
    };
}

fn zero(values: []const u32) !void {
    for (values) |value| if (value != 0) return error.InvalidEngineRequest;
}

pub const Scratch = struct {
    file_bytes: [file_policy.files_capacity_max]u64 = undefined,
    queue: [piece_controls.queue_pieces_max]piece_controls.QueueEntry = undefined,
};

pub fn execute(
    engine: *engine_module.Engine,
    request: Request,
    scratch: *Scratch,
    output: []u8,
) ![]const u8 {
    std.debug.assert(output.len >= output_bytes_max);
    const handle = request.handle;
    const body = output[output_header_bytes..];
    var header: Header = .{ .session = request.session, .handle = handle, .op = request.operation };
    const length: usize = switch (request.command) {
        .sequential => value: {
            header.value = @intFromBool(try engine.sequential_download(handle));
            break :value 0;
        },
        .set_sequential => |enabled| value: {
            try engine.set_sequential_download(handle, enabled);
            header.value = @intFromBool(enabled);
            break :value 0;
        },
        .upload_mode => value: {
            header.value = @intFromBool(try engine.upload_mode(handle));
            break :value 0;
        },
        .set_upload_mode => |enabled| value: {
            try engine.set_upload_mode(handle, enabled);
            header.value = @intFromBool(enabled);
            break :value 0;
        },
        .piece_priorities => try counted(&header, try engine.piece_priorities(handle, body)),
        .prioritize_pieces => |values| empty: {
            try engine.prioritize_pieces(handle, values);
            break :empty 0;
        },
        .piece_priority => |index| value: {
            header.value = try engine.piece_priority(handle, index);
            break :value 0;
        },
        .set_piece_priority => |value| empty: {
            try engine.set_piece_priority(handle, value.piece_index, value.priority);
            break :empty 0;
        },
        else => try execute_more(engine, request, scratch, &header, body),
    };
    header.write(output);
    return output[0 .. output_header_bytes + length];
}

fn execute_more(
    engine: *engine_module.Engine,
    request: Request,
    scratch: *Scratch,
    header: *Header,
    body: []u8,
) !usize {
    const handle = request.handle;
    switch (request.command) {
        .set_piece_deadline => |deadline| try engine.set_piece_deadline(handle, deadline),
        .reset_piece_deadline => |index| try engine.reset_piece_deadline(handle, index),
        .clear_piece_deadlines => try engine.clear_piece_deadlines(handle),
        .have_piece => |index| header.value = @intFromBool(try engine.have_piece(handle, index)),
        .read_piece => |index| try engine.read_piece(handle, index),
        .read_piece_data => |value| {
            const total = try engine.piece_size(handle, value.request.piece_index);
            header.value = @intCast(@min(total, std.math.maxInt(u32)));
            const bytes = try engine.read_piece_data(
                handle,
                value.request,
                body[0..value.length_bytes],
            );
            return counted(header, bytes);
        },
        .file_progress => {
            const values = try engine.file_progress(handle, &scratch.file_bytes);
            for (values, 0..) |value, index| write_u64(body, index * 8, value);
            header.count = @intCast(values.len);
            return values.len * 8;
        },
        .piece_availability => {
            const counts = try engine.piece_availability(handle, body) orelse return 0;
            header.value = 1;
            return counted(header, counts);
        },
        .download_queue => {
            const entries = try engine.download_queue(handle, &scratch.queue) orelse return 0;
            header.value = 1;
            header.count = @intCast(entries.len);
            return encode_queue(entries, body);
        },
        else => return error.InvalidEngineOperation,
    }
    return 0;
}

fn counted(header: *Header, bytes: []const u8) !usize {
    header.count = @intCast(bytes.len);
    return bytes.len;
}

fn encode_queue(entries: []const piece_controls.QueueEntry, body: []u8) usize {
    var cursor: usize = 0;
    for (entries) |*entry| {
        const blocks = entry.blocks();
        write_u32(body, cursor, entry.piece_index);
        write_u32(body, cursor + 4, @intCast(blocks.len));
        cursor += queue_entry_header_bytes;
        for (blocks, body[cursor..][0..blocks.len]) |state, *byte| byte.* = @backingInt(state);
        cursor += blocks.len;
    }
    return cursor;
}

const Header = struct {
    session: u32,
    handle: u32,
    op: u32,
    count: u32 = 0,
    value: u32 = 0,

    fn write(self: Header, output: []u8) void {
        @memcpy(output[0..4], "ZTQ1");
        write_u32(output, 4, self.session);
        write_u32(output, 8, self.handle);
        write_u32(output, 12, self.op);
        write_u32(output, 16, self.count);
        write_u32(output, 20, self.value);
    }
};

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn write_u64(bytes: []u8, offset: usize, value: u64) void {
    std.mem.writeInt(u64, bytes[offset..][0..8], value, .little);
}

fn test_request(operation: u32, fields: [6]u32, payload: []const u8, output: []u8) []const u8 {
    @memset(output[0..header_bytes], 0);
    @memcpy(output[0..4], "ZTE1");
    write_u32(output, 4, operation);
    for (fields, 0..) |value, index| write_u32(output, 8 + index * 4, value);
    write_u32(output, 36, 1);
    @memcpy(output[header_bytes..][0..payload.len], payload);
    return output[0 .. header_bytes + payload.len];
}

test "piece ABI: requests decode with strict bounds" {
    var buffer: [header_bytes + 8]u8 = undefined;
    const deadline = try decode(test_request(106, .{ 2, 5, 250, 1, 0, 0 }, "", &buffer));
    try std.testing.expectEqual(@as(u32, 5), deadline.command.set_piece_deadline.piece_index);
    try std.testing.expect(deadline.command.set_piece_deadline.alert_when_available);
    try std.testing.expectError(error.InvalidEngineRequest, decode(test_request(
        106,
        .{ 2, 5, 250, 2, 0, 0 },
        "",
        &buffer,
    )));
    const set = try decode(test_request(103, .{ 2, 3, 0, 0, 0, 0 }, "\x00\x04\x07", &buffer));
    try std.testing.expectEqualSlices(u8, "\x00\x04\x07", set.command.prioritize_pieces);
    try std.testing.expectError(error.InvalidEngineRequest, decode(test_request(
        103,
        .{ 2, 2, 0, 0, 0, 0 },
        "\x00\x04\x07",
        &buffer,
    )));
    try std.testing.expectError(error.InvalidPiecePriority, decode(test_request(
        105,
        .{ 2, 0, 8, 0, 0, 0 },
        "",
        &buffer,
    )));
    const read = try decode(test_request(111, .{ 2, 1, 512, 16, 1, 0 }, "", &buffer));
    const expected_offset = (@as(u64, 1) << 32) | 16;
    try std.testing.expectEqual(expected_offset, read.command.read_piece_data.request.offset_bytes);
    try std.testing.expectError(error.InvalidReadLength, decode(test_request(
        111,
        .{ 2, 1, 0, 0, 0, 0 },
        "",
        &buffer,
    )));
    try std.testing.expectError(error.InvalidTransferHandle, decode(test_request(
        100,
        .{ 0, 0, 0, 0, 0, 0 },
        "",
        &buffer,
    )));
    try std.testing.expectError(error.InvalidEngineRequest, decode(test_request(
        108,
        .{ 2, 1, 0, 0, 0, 0 },
        "",
        &buffer,
    )));
    try std.testing.expectEqual(Command.download_queue, (try decode(test_request(
        114,
        .{ 2, 0, 0, 0, 0, 0 },
        "",
        &buffer,
    ))).command);
}

test "piece ABI: upload mode query and toggle decode as strict flags" {
    var buffer: [header_bytes]u8 = undefined;
    try std.testing.expectEqual(Command.upload_mode, (try decode(test_request(
        operation_upload_mode,
        .{ 2, 0, 0, 0, 0, 0 },
        "",
        &buffer,
    ))).command);
    const enabled = try decode(test_request(
        operation_set_upload_mode,
        .{ 2, 1, 0, 0, 0, 0 },
        "",
        &buffer,
    ));
    try std.testing.expect(enabled.command.set_upload_mode);
    try std.testing.expectError(error.InvalidEngineRequest, decode(test_request(
        operation_set_upload_mode,
        .{ 2, 2, 0, 0, 0, 0 },
        "",
        &buffer,
    )));
    try std.testing.expectError(error.InvalidEngineRequest, decode(test_request(
        operation_upload_mode,
        .{ 2, 1, 0, 0, 0, 0 },
        "",
        &buffer,
    )));
}
