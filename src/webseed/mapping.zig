const std = @import("std");
const bencode = @import("../bencode.zig");
const url = @import("../tracker/http_url.zig");

pub fn file_url(
    base: []const u8,
    name: []const u8,
    components: []const bencode.Span,
    source: []const u8,
    multi_file: bool,
    output: []u8,
) ![]const u8 {
    const parsed = try url.parse(base);
    if (std.mem.indexOfScalar(u8, parsed.target, '?') != null) return error.QueryUnsupported;
    const directory = std.mem.endsWith(u8, base, "/");
    if (multi_file and !directory) return error.DirectoryUrlRequired;
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll(base);
    if (directory) try component(&writer, name);
    if (multi_file) {
        if (components.len == 0 or components.len > 64) return error.InvalidPath;
        for (components) |span| {
            if (span.start > span.end or span.end > source.len) return error.InvalidPath;
            try writer.writeByte('/');
            try component(&writer, source[span.start..span.end]);
        }
    }
    const result = writer.buffered();
    _ = try url.parse(result);
    return result;
}

fn component(writer: *std.Io.Writer, bytes: []const u8) !void {
    if (bytes.len == 0 or bytes.len > 255 or std.mem.eql(u8, bytes, ".") or
        std.mem.eql(u8, bytes, "..")) return error.InvalidPath;
    for (bytes) |byte| {
        if (byte == '/' or byte == '\\' or byte == 0) return error.InvalidPath;
        if (std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_' or
            byte == '.' or byte == '~')
        {
            try writer.writeByte(byte);
        } else try writer.print("%{X:0>2}", .{byte});
    }
}

pub const Segment = struct { file_index: u32, offset_bytes: u64, length_bytes: u32 };

pub fn locate(files: anytype, offset_bytes: u64, length_bytes: u32) !Segment {
    if (length_bytes == 0 or files.len > 4096) return error.InvalidRange;
    var offset = offset_bytes;
    for (files, 0..) |file, index| {
        if (offset >= file.length_bytes) {
            offset -= file.length_bytes;
            continue;
        }
        return .{
            .file_index = @intCast(index),
            .offset_bytes = offset,
            .length_bytes = @intCast(@min(length_bytes, file.length_bytes - offset)),
        };
    }
    return error.InvalidRange;
}

test "BEP19 escapes components and maps crossing and zero-length files" {
    var output: [2048]u8 = undefined;
    const actual = try file_url(
        "http://a/base/",
        "a b",
        &.{.{ .start = 0, .end = 3 }},
        "x#%",
        true,
        &output,
    );
    try std.testing.expectEqualStrings("http://a/base/a%20b/x%23%25", actual);
    const File = struct { length_bytes: u64 };
    const files = [_]File{ .{ .length_bytes = 2 }, .{ .length_bytes = 0 }, .{ .length_bytes = 5 } };
    try std.testing.expectEqual(
        Segment{
            .file_index = 0,
            .offset_bytes = 1,
            .length_bytes = 1,
        },
        try locate(&files, 1, 4),
    );
    try std.testing.expectEqual(
        Segment{
            .file_index = 2,
            .offset_bytes = 0,
            .length_bytes = 3,
        },
        try locate(&files, 2, 3),
    );
}
