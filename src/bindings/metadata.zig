const std = @import("std");
const bencode = @import("../bencode.zig");
const torrent_module = @import("../torrent/metainfo.zig");

pub const source_bytes_max = 1024 * 1024;
pub const files_max = 4096;
pub const paths_max = 16384;
pub const header_bytes = 68;
pub const file_bytes = 24;
pub const span_bytes = 8;
pub const output_bytes_max = header_bytes + files_max * file_bytes + paths_max * span_bytes;

pub var input: [source_bytes_max]u8 = undefined;
var nodes: [65536]bencode.Node = undefined;
var files: [files_max]torrent_module.File = undefined;
var paths: [paths_max]bencode.Span = undefined;
var output: [output_bytes_max]u8 = undefined;
var output_length: u32 = 0;
var last_error: []const u8 = "";

pub fn result() []const u8 {
    return output[0..output_length];
}

pub fn error_name() []const u8 {
    return last_error;
}

pub fn inspect(length: u32) u32 {
    output_length = 0;
    last_error = "";
    if (length > input.len) {
        last_error = "InputTooLarge";
        return 1;
    }
    const torrent = torrent_module.parse(input[0..length], .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    }) catch |err| {
        last_error = @errorName(err);
        return 1;
    };
    const encoded = encode_torrent(torrent, &output) catch |err| {
        last_error = @errorName(err);
        return 1;
    };
    output_length = @intCast(encoded.len);
    return 0;
}

pub fn encode_torrent(torrent: torrent_module.Torrent, bytes: []u8) ![]const u8 {
    if (torrent.source.len > source_bytes_max or torrent.files.len > files_max or
        torrent.path_components.len > paths_max) return error.InputTooLarge;
    const required = header_bytes + torrent.files.len * file_bytes +
        torrent.path_components.len * span_bytes;
    if (bytes.len < required) return error.BufferTooSmall;
    if (torrent.pieces.start > torrent.pieces.end or torrent.pieces.end > torrent.source.len or
        (torrent.pieces.end - torrent.pieces.start) % 20 != 0) return error.InvalidMetadata;
    if (!span_valid(torrent.name, torrent.source) or
        !span_valid(torrent.announce, torrent.source)) return error.InvalidMetadata;
    @memcpy(bytes[0..4], "ZT01");
    put(bytes, u32, 4, @intCast(torrent.files.len));
    put(bytes, u32, 8, torrent.piece_count());
    put(bytes, u32, 12, torrent.name.start);
    put(bytes, u32, 16, torrent.name.end);
    put(bytes, u32, 20, @intCast(torrent.path_components.len));
    put(bytes, u64, 24, torrent.length_bytes);
    put(bytes, u64, 32, torrent.piece_length_bytes);
    @memcpy(bytes[40..60], &torrent.info_hash);
    put(bytes, u32, 60, torrent.announce.start);
    put(bytes, u32, 64, torrent.announce.end);
    var offset_bytes: u64 = 0;
    for (torrent.files, 0..) |file, index| {
        const start = header_bytes + index * file_bytes;
        put(bytes, u64, start, file.length_bytes);
        put(bytes, u64, start + 8, offset_bytes);
        put(bytes, u32, start + 16, file.path_components_start);
        put(bytes, u32, start + 20, file.path_components_count);
        if (file.path_components_start > torrent.path_components.len or
            file.path_components_count > torrent.path_components.len -
                file.path_components_start) return error.InvalidMetadata;
        const sum = @addWithOverflow(offset_bytes, file.length_bytes);
        if (sum[1] != 0) return error.InvalidMetadata;
        offset_bytes = sum[0];
    }
    if (offset_bytes != torrent.length_bytes) return error.InvalidMetadata;
    const paths_start = header_bytes + torrent.files.len * file_bytes;
    for (torrent.path_components, 0..) |path, index| {
        if (!span_valid(path, torrent.source)) return error.InvalidMetadata;
        const start = paths_start + index * span_bytes;
        put(bytes, u32, start, path.start);
        put(bytes, u32, start + 4, path.end);
    }
    return bytes[0..required];
}

fn put(bytes: []u8, comptime T: type, offset: usize, value: T) void {
    std.mem.writeInt(T, bytes[offset..][0..@sizeOf(T)], value, .little);
}

fn span_valid(span: bencode.Span, source: []const u8) bool {
    return span.start <= span.end and span.end <= source.len;
}

test "metadata ABI: caller-owned output stays independent and rejects insufficient capacity" {
    const source = "d4:infod6:lengthi3e4:name1:a12:piece lengthi3e" ++
        "6:pieces20:01234567890123456789ee";
    var local_nodes: [32]bencode.Node = undefined;
    var local_files: [1]torrent_module.File = undefined;
    var local_paths: [1]bencode.Span = undefined;
    var torrent = try torrent_module.parse(source, .{
        .nodes = &local_nodes,
        .files = &local_files,
        .path_components = &local_paths,
    });
    var encoded: [100]u8 = undefined;
    const bytes = try encode_torrent(torrent, &encoded);
    try std.testing.expectEqual(@as(usize, 100), bytes.len);
    try std.testing.expectEqualStrings("ZT01", bytes[0..4]);
    try std.testing.expectError(error.BufferTooSmall, encode_torrent(torrent, encoded[0..99]));
    torrent.name.end = std.math.maxInt(u32);
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &encoded));
    torrent.name = .{ .start = 0, .end = 0 };
    local_files[0].path_components_count = 2;
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &encoded));
}

test "metadata ABI: stable records, source spans and failed result invalidation" {
    const source = "d8:announce1:x4:infod6:lengthi3e4:name1:a12:piece lengthi3e" ++
        "6:pieces20:01234567890123456789ee";
    @memcpy(input[0..source.len], source);
    try std.testing.expectEqual(@as(u32, 0), inspect(source.len));
    const encoded = result();
    try std.testing.expectEqualStrings("ZT01", encoded[0..4]);
    try std.testing.expectEqual(@as(usize, 100), encoded.len);
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, encoded[4..8], .little));
    try std.testing.expectEqual(@as(u64, 3), std.mem.readInt(u64, encoded[24..32], .little));
    try std.testing.expectEqual(@as(u64, 3), std.mem.readInt(u64, encoded[68..76], .little));
    try std.testing.expectEqual(@as(u64, 0), std.mem.readInt(u64, encoded[76..84], .little));
    const start = std.mem.readInt(u32, encoded[92..96], .little);
    const end = std.mem.readInt(u32, encoded[96..100], .little);
    try std.testing.expectEqualStrings("a", source[start..end]);
    try std.testing.expectEqual(@as(u32, 1), inspect(source_bytes_max + 1));
    try std.testing.expectEqualStrings("InputTooLarge", error_name());
    try std.testing.expectEqual(@as(usize, 0), result().len);
    try std.testing.expectEqual(@as(u32, 1), inspect(0));
    try std.testing.expect(error_name().len != 0);
}
