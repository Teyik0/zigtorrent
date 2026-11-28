const std = @import("std");
const local = @import("../session/local_availability.zig");
const bits_module = @import("../session/seed_availability.zig");

pub const header_bytes = 48;
pub const output_bytes_max = header_bytes + bits_module.bytes_max;
pub const Request = struct { handle: u32, session: u32 };

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len != 40 or !std.mem.eql(u8, bytes[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    if (read_u32(bytes, 4) != 29) return error.InvalidEngineOperation;
    for ([_]usize{ 12, 16, 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    return .{ .handle = read_u32(bytes, 8), .session = read_u32(bytes, 36) };
}

pub fn encode(output: []u8, session: u32, handle: u32, value: local.Snapshot) ![]const u8 {
    if (session == 0) return error.InvalidEngineSession;
    if (handle == 0) return error.InvalidTransferHandle;
    try bits_module.validate(value.piece_count, value.piece_bits);
    const bitmap_length = (value.piece_count + 7) / 8;
    if (value.piece_bits.len != bitmap_length) return error.InvalidBitfield;
    const length = header_bytes + bitmap_length;
    if (output.len < length) return error.OutputTooSmall;
    var count: u32 = 0;
    for (value.piece_bits) |byte| count += @popCount(byte);
    if (count != value.verified_piece_count or value.verified_bytes > value.total_bytes or
        ((value.piece_count == 0) != (value.total_bytes == 0)) or
        ((count == 0) != (value.verified_bytes == 0)) or
        ((count == value.piece_count) != (value.verified_bytes == value.total_bytes)))
        return error.InvalidMetadata;
    @memmove(output[header_bytes..length], value.piece_bits);
    @memset(output[0..header_bytes], 0);
    @memcpy(output[0..4], "ZTA1");
    write_u32(output, 4, session);
    write_u32(output, 8, handle);
    write_u32(output, 12, @backingInt(value.format));
    write_u32(output, 16, value.piece_count);
    write_u32(output, 20, bitmap_length);
    write_u32(output, 24, count);
    write_u32(output, 28, @intFromBool(value.storage_ready));
    std.mem.writeInt(u64, output[32..40], value.total_bytes, .little);
    std.mem.writeInt(u64, output[40..48], value.verified_bytes, .little);
    return output[0..length];
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

test "availability ABI: exact strict request and reserved fields" {
    var source: [41]u8 = @splat(0);
    @memcpy(source[0..4], "ZTE1");
    write_u32(&source, 4, 29);
    write_u32(&source, 8, 3);
    write_u32(&source, 36, 7);
    for (0..40) |length| try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(source[0..length]),
    );
    const request = try decode(source[0..40]);
    try std.testing.expectEqual(@as(u32, 3), request.handle);
    try std.testing.expectEqual(@as(u32, 7), request.session);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&source));
    for ([_]usize{ 12, 16, 20, 24, 28, 32 }) |offset| {
        write_u32(&source, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(source[0..40]));
        write_u32(&source, offset, 0);
    }
}

test "availability ABI: borrowed result encodes in place with exact wide counters" {
    var output: [50]u8 = @splat(0xa5);
    output[48] = 0x80;
    const value: local.Snapshot = .{
        .format = .v2_native,
        .piece_count = 2,
        .total_bytes = 9007199254741001,
        .verified_piece_count = 1,
        .verified_bytes = 9007199254740993,
        .piece_bits = output[48..49],
        .storage_ready = false,
    };
    const encoded = try encode(&output, 7, 3, value);
    try std.testing.expectEqual(@as(usize, 49), encoded.len);
    try std.testing.expectEqualStrings("ZTA1", encoded[0..4]);
    try std.testing.expectEqual(@as(u32, 7), read_u32(encoded, 4));
    try std.testing.expectEqual(@as(u32, 3), read_u32(encoded, 8));
    try std.testing.expectEqual(@as(u32, 1), read_u32(encoded, 12));
    try std.testing.expectEqual(@as(u32, 0), read_u32(encoded, 28));
    try std.testing.expectEqual(value.total_bytes, std.mem.readInt(u64, encoded[32..40], .little));
    try std.testing.expectEqual(
        value.verified_bytes,
        std.mem.readInt(u64, encoded[40..48], .little),
    );
    try std.testing.expectEqual(@as(u8, 0x80), encoded[48]);
    try std.testing.expectEqual(@as(u8, 0xa5), output[49]);
}

test "availability ABI: hostile counters padding and short outputs publish no header" {
    var output: [50]u8 = @splat(0xa5);
    var value: local.Snapshot = .{
        .format = .v1,
        .piece_count = 2,
        .total_bytes = 5,
        .verified_piece_count = 2,
        .verified_bytes = 1,
        .piece_bits = &.{0x40},
        .storage_ready = true,
    };
    try std.testing.expectError(error.InvalidMetadata, encode(&output, 1, 2, value));
    value.verified_piece_count = 1;
    value.verified_bytes = 5;
    try std.testing.expectError(error.InvalidMetadata, encode(&output, 1, 2, value));
    value.verified_bytes = 6;
    try std.testing.expectError(error.InvalidMetadata, encode(&output, 1, 2, value));
    value.verified_bytes = 1;
    value.piece_bits = &.{0x41};
    try std.testing.expectError(error.InvalidBitfield, encode(&output, 1, 2, value));
    value.piece_bits = &.{0x40};
    try std.testing.expectError(error.OutputTooSmall, encode(output[0..48], 1, 2, value));
    value.piece_bits = &.{0};
    value.total_bytes = 0;
    value.verified_bytes = 0;
    value.verified_piece_count = 0;
    try std.testing.expectError(error.InvalidMetadata, encode(&output, 1, 2, value));
    try std.testing.expectError(error.InvalidEngineSession, encode(&output, 0, 2, value));
    try std.testing.expectError(error.InvalidTransferHandle, encode(&output, 1, 0, value));
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
}
