const std = @import("std");
const bencode = @import("../bencode.zig");
const legacy = @import("metadata.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const metadata_v2 = @import("metadata_v2.zig");

pub const source_bytes_max = legacy.source_bytes_max;
pub const input = &legacy.input;
const header_bytes = 8;
var nodes: [65536]bencode.Node = undefined;
var files: [metadata_v2.files_max]metainfo.File = undefined;
var paths: [metadata_v2.paths_max]bencode.Span = undefined;
var output: [header_bytes + metadata_v2.output_bytes_max]u8 = undefined;
var output_length: usize = 0;
var last_error: []const u8 = "";

pub fn inspect(length: u32) u32 {
    output_length = 0;
    last_error = "";
    if (legacy.inspect(length) == 0) return 0;
    if (!std.mem.eql(u8, legacy.error_name(), "UnsupportedFormat")) {
        last_error = legacy.error_name();
        return 1;
    }
    encode_v2(input[0..length]) catch |err| {
        last_error = @errorName(err);
        return 1;
    };
    return 0;
}

fn encode_v2(source: []const u8) !void {
    const torrent = try metainfo.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const records = try metadata_v2.encode_torrent(torrent, output[header_bytes..]);
    @memcpy(output[0..4], "ZTI2");
    std.mem.writeInt(u32, output[4..8], @intFromBool(torrent.private_torrent), .little);
    output_length = header_bytes + records.len;
}

pub fn result() []const u8 {
    if (last_error.len != 0) return &.{};
    return if (output_length != 0) output[0..output_length] else legacy.result();
}

pub fn error_name() []const u8 {
    return last_error;
}

test "native inspector: private v2 records and failure invalidate earlier output" {
    const info = "d9:file treed1:ad0:d6:lengthi0eeee" ++
        "12:meta versioni2e4:name1:t12:piece lengthi16384e7:privatei1ee";
    const source = "d4:info" ++ info ++ "12:piece layersdee";
    @memcpy(input[0..source.len], source);
    try std.testing.expectEqual(@as(u32, 0), inspect(source.len));
    const encoded = result();
    try std.testing.expectEqualStrings("ZTI2", encoded[0..4]);
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, encoded[4..8], .little));
    try std.testing.expectEqualStrings("ZT02", encoded[8..12]);
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, encoded[12..16], .little));
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
    try std.testing.expectEqualSlices(u8, &hash, encoded[48..80]);
    for (0..source.len) |length| {
        try std.testing.expectEqual(@as(u32, 1), inspect(@intCast(length)));
        try std.testing.expectEqual(@as(usize, 0), result().len);
    }
    try std.testing.expectEqual(@as(u32, 1), inspect(source_bytes_max + 1));
    try std.testing.expectEqualStrings("InputTooLarge", error_name());
    try std.testing.expectEqual(@as(usize, 0), result().len);
    try std.testing.expectEqual(@as(u32, 1), inspect(0));
    try std.testing.expectEqual(@as(usize, 0), result().len);
}

test "native inspector: v1 keeps its original record format after v2 failure" {
    const source = "d4:infod6:lengthi3e4:name1:a12:piece lengthi3e" ++
        "6:pieces20:01234567890123456789ee";
    const invalid = "d4:infod12:meta versioni3eee";
    @memcpy(input[0..invalid.len], invalid);
    try std.testing.expectEqual(@as(u32, 1), inspect(invalid.len));
    try std.testing.expectEqual(@as(usize, 0), result().len);
    @memcpy(input[0..source.len], source);
    try std.testing.expectEqual(@as(u32, 0), inspect(source.len));
    try std.testing.expectEqualStrings("ZT01", result()[0..4]);
    try std.testing.expectEqualStrings("", error_name());
}
