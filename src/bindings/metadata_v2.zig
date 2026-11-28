const std = @import("std");
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");

pub const source_bytes_max = 1024 * 1024;
pub const files_max = @import("metadata.zig").files_max;
pub const paths_max = @import("metadata.zig").paths_max;
pub const header_bytes = 80;
pub const hybrid_header_bytes = 108;
pub const file_bytes = 40;
pub const span_bytes = 8;
pub const path_bytes_max = 4096;
pub const paths_bytes_max = 8 * source_bytes_max;
pub const output_bytes_max = hybrid_header_bytes + files_max * file_bytes + paths_max * span_bytes;

pub fn encode_torrent(torrent: metainfo.Torrent, bytes: []u8) ![]const u8 {
    try validate(torrent);
    const records_start: usize = if (torrent.hybrid != null) hybrid_header_bytes else header_bytes;
    const required = records_start + torrent.files.len * file_bytes +
        torrent.path_components.len * span_bytes;
    if (bytes.len < required) return error.BufferTooSmall;
    @memcpy(bytes[0..4], if (torrent.hybrid != null) "ZT03" else "ZT02");
    put(bytes, u32, 4, @intCast(torrent.files.len));
    put(bytes, u32, 8, torrent.piece_count);
    put(bytes, u32, 12, torrent.name.start);
    put(bytes, u32, 16, torrent.name.end);
    put(bytes, u32, 20, @intCast(torrent.path_components.len));
    put(bytes, u64, 24, torrent.length_bytes);
    put(bytes, u64, 32, torrent.piece_length_bytes);
    @memcpy(bytes[40..72], &torrent.info_hash);
    put(bytes, u32, 72, torrent.announce.start);
    put(bytes, u32, 76, torrent.announce.end);
    if (torrent.hybrid) |hybrid| {
        @memcpy(bytes[80..100], &hybrid.info_hash);
        put(bytes, u64, 100, hybrid.length_bytes);
    }
    encode_files(torrent, bytes, records_start);
    const paths_start = records_start + torrent.files.len * file_bytes;
    for (torrent.path_components, 0..) |path, index| {
        const start = paths_start + index * span_bytes;
        put(bytes, u32, start, path.start);
        put(bytes, u32, start + 4, path.end);
    }
    return bytes[0..required];
}

fn validate(torrent: metainfo.Torrent) !void {
    if (torrent.source.len > source_bytes_max or torrent.files.len > files_max or
        torrent.path_components.len > paths_max) return error.InputTooLarge;
    if (torrent.files.len == 0 or !valid_span(torrent.name, torrent.source) or
        !valid_span(torrent.announce, torrent.source)) return error.InvalidMetadata;
    const piece_bytes = torrent.piece_length_bytes;
    if (piece_bytes < 16384 or piece_bytes > 64 * 1024 * 1024 or
        !std.math.isPowerOfTwo(piece_bytes)) return error.InvalidMetadata;
    var offset_bytes: u64 = 0;
    var piece_count: u64 = 0;
    for (torrent.files) |file| {
        const expected = file.length_bytes / piece_bytes +
            @intFromBool(file.length_bytes % piece_bytes != 0);
        if (file.piece_start != piece_count or file.piece_count != expected or
            file.path_components_count == 0 or
            file.path_components_start > torrent.path_components.len or
            file.path_components_count >
                torrent.path_components.len - file.path_components_start)
        {
            return error.InvalidMetadata;
        }
        try validate_file_path(torrent, file);
        try validate_root(torrent.source, file);
        offset_bytes = std.math.add(u64, offset_bytes, file.length_bytes) catch
            return error.InvalidMetadata;
        piece_count = std.math.add(u64, piece_count, expected) catch return error.InvalidMetadata;
        if (piece_count > metainfo.pieces_max) return error.InvalidMetadata;
    }
    if (offset_bytes != torrent.length_bytes or piece_count != torrent.piece_count or
        torrent.aligned_length_bytes != piece_count * piece_bytes) return error.InvalidMetadata;
    try validate_hybrid(torrent);
    var path_bytes: usize = 0;
    for (torrent.path_components) |path| {
        if (path.start == path.end or !valid_span(path, torrent.source))
            return error.InvalidMetadata;
        path_bytes += path.end - path.start;
        if (path_bytes > paths_bytes_max) return error.PathTooLong;
    }
}

fn validate_hybrid(torrent: metainfo.Torrent) !void {
    const hybrid = torrent.hybrid orelse return;
    if (!valid_span(hybrid.pieces, torrent.source) or
        hybrid.pieces.end - hybrid.pieces.start != @as(u64, torrent.piece_count) * 20 or
        hybrid.length_bytes > torrent.aligned_length_bytes) return error.InvalidMetadata;
    if (torrent.piece_count == 0) {
        if (hybrid.length_bytes != 0) return error.InvalidMetadata;
        return;
    }
    var tail: u64 = 0;
    for (torrent.files) |file| if (file.length_bytes != 0) {
        tail = (file.length_bytes - 1) % torrent.piece_length_bytes + 1;
    };
    const minimum = @as(u64, torrent.piece_count - 1) * torrent.piece_length_bytes + tail;
    if (hybrid.length_bytes < minimum) return error.InvalidMetadata;
}

fn validate_file_path(torrent: metainfo.Torrent, file: metainfo.File) !void {
    if (file.path_components_count > metainfo.depth_max) return error.InvalidMetadata;
    const first: usize = file.path_components_start;
    var length_bytes: usize = 0;
    for (torrent.path_components[first..][0..file.path_components_count]) |path| {
        if (path.start == path.end or !valid_span(path, torrent.source))
            return error.InvalidMetadata;
        length_bytes += path.end - path.start + 1;
        if (length_bytes > path_bytes_max) return error.PathTooLong;
    }
}

fn validate_root(source: []const u8, file: metainfo.File) !void {
    if (file.length_bytes == 0) {
        if (file.pieces_root != null) return error.InvalidMetadata;
        return;
    }
    const root = file.pieces_root orelse return error.InvalidMetadata;
    if (!valid_span(root, source) or root.end - root.start != 32) return error.InvalidMetadata;
}

fn encode_files(torrent: metainfo.Torrent, bytes: []u8, records_start: usize) void {
    var offset_bytes: u64 = 0;
    for (torrent.files, 0..) |file, index| {
        const start = records_start + index * file_bytes;
        const root = file.pieces_root orelse bencode.Span{};
        put(bytes, u64, start, file.length_bytes);
        put(bytes, u64, start + 8, offset_bytes);
        put(bytes, u32, start + 16, file.path_components_start);
        put(bytes, u32, start + 20, file.path_components_count);
        put(bytes, u32, start + 24, file.piece_start);
        put(bytes, u32, start + 28, file.piece_count);
        put(bytes, u32, start + 32, root.start);
        put(bytes, u32, start + 36, root.end);
        offset_bytes += file.length_bytes;
    }
}

fn valid_span(span: bencode.Span, source: []const u8) bool {
    return span.start <= span.end and span.end <= source.len;
}

fn put(bytes: []u8, comptime T: type, offset: usize, value: T) void {
    std.mem.writeInt(T, bytes[offset..][0..@sizeOf(T)], value, .little);
}

const Fixture = struct {
    source: [75]u8 = @splat(0),
    files: [3]metainfo.File = undefined,
    paths: [4]bencode.Span = .{
        .{ .start = 64, .end = 65 }, .{ .start = 65, .end = 70 },
        .{ .start = 70, .end = 71 }, .{ .start = 71, .end = 72 },
    },

    fn init(self: *Fixture) metainfo.Torrent {
        @memcpy(self.source[64..75], "aemptybdv2x");
        self.source[0..32].* = @splat(11);
        self.source[32..64].* = @splat(22);
        self.files = .{
            .{
                .length_bytes = 3,
                .piece_start = 0,
                .piece_count = 1,
                .path_components_start = 0,
                .path_components_count = 1,
                .pieces_root = .{ .start = 0, .end = 32 },
            },
            .{
                .length_bytes = 0,
                .piece_start = 1,
                .piece_count = 0,
                .path_components_start = 1,
                .path_components_count = 1,
                .pieces_root = null,
            },
            .{
                .length_bytes = 2,
                .piece_start = 1,
                .piece_count = 1,
                .path_components_start = 2,
                .path_components_count = 2,
                .pieces_root = .{ .start = 32, .end = 64 },
            },
        };
        return .{
            .source = &self.source,
            .info = .{},
            .name = .{ .start = 72, .end = 74 },
            .announce = .{ .start = 74, .end = 75 },
            .files = &self.files,
            .path_components = &self.paths,
            .info_hash = @splat(33),
            .piece_length_bytes = 16384,
            .length_bytes = 5,
            .aligned_length_bytes = 32768,
            .piece_count = 2,
            .private_torrent = false,
        };
    }
};

test "metadata v2 ABI: full hash roots packed offsets and empty file records" {
    var fixture: Fixture = .{};
    const torrent = fixture.init();
    var output: [232]u8 = undefined;
    const encoded = try encode_torrent(torrent, &output);
    try std.testing.expectEqual(output.len, encoded.len);
    try std.testing.expectEqualStrings("ZT02", encoded[0..4]);
    try std.testing.expectEqualSlices(u8, &torrent.info_hash, encoded[40..72]);
    try std.testing.expectEqual(@as(u64, 5), std.mem.readInt(u64, encoded[24..32], .little));
    try std.testing.expectEqual(@as(u64, 3), std.mem.readInt(u64, encoded[128..136], .little));
    try std.testing.expectEqual(@as(u64, 3), std.mem.readInt(u64, encoded[168..176], .little));
    try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, encoded[152..156], .little));
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, encoded[184..188], .little));
    try std.testing.expectEqual(@as(u32, 32), std.mem.readInt(u32, encoded[192..196], .little));
    const saved = output;
    @memset(&fixture.source, 0);
    try std.testing.expectEqualSlices(u8, &saved, &output);
}

test "metadata v2 ABI: every short output and hostile table fails explicitly" {
    var fixture: Fixture = .{};
    var torrent = fixture.init();
    var output: [232]u8 = undefined;
    for (0..output.len) |length| {
        try std.testing.expectError(
            error.BufferTooSmall,
            encode_torrent(torrent, output[0..length]),
        );
    }
    fixture.files[0].path_components_count = 0;
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
    torrent = fixture.init();
    fixture.files[0].pieces_root = .{ .start = 74, .end = 106 };
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
    torrent = fixture.init();
    torrent.length_bytes = (@as(u64, 1) << 53) + 1;
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
    torrent = fixture.init();
    fixture.files[0].length_bytes = std.math.maxInt(u64);
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
    torrent = fixture.init();
    torrent.piece_length_bytes = 32769;
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
    torrent = fixture.init();
    fixture.paths[0].end = std.math.maxInt(u32);
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
}

test "metadata v2 ABI: native large piece geometry keeps the source capacity independent" {
    var fixture: Fixture = .{};
    var torrent = fixture.init();
    var output: [232]u8 = undefined;
    for ([_]u64{ 2 * 1024 * 1024, 4 * 1024 * 1024, 64 * 1024 * 1024 }) |length| {
        torrent.piece_length_bytes = length;
        torrent.aligned_length_bytes = @as(u64, torrent.piece_count) * length;
        const encoded = try encode_torrent(torrent, &output);
        try std.testing.expectEqual(length, std.mem.readInt(u64, encoded[32..40], .little));
    }
    torrent.piece_length_bytes = 128 * 1024 * 1024;
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
    torrent = fixture.init();
    torrent.piece_length_bytes = 64 * 1024 * 1024 + 1;
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
}

const CapacityFixture = struct {
    files: [files_max + 1]metainfo.File,
    paths: [paths_max + 1]bencode.Span,
    output: [output_bytes_max]u8,
};

test "metadata v2 ABI: fixed maximum empty catalogue and explicit capacity errors" {
    var fixture: Fixture = .{};
    var torrent = fixture.init();
    const scratch = try std.testing.allocator.create(CapacityFixture);
    defer std.testing.allocator.destroy(scratch);
    @memset(&scratch.files, fixture.files[1]);
    @memset(&scratch.paths, fixture.paths[0]);
    for (&scratch.files) |*file| file.piece_start = 0;
    torrent.files = scratch.files[0..files_max];
    torrent.path_components = scratch.paths[0..paths_max];
    torrent.length_bytes = 0;
    torrent.aligned_length_bytes = 0;
    torrent.piece_count = 0;
    const pure_bytes_max = header_bytes + files_max * file_bytes + paths_max * span_bytes;
    const encoded = try encode_torrent(torrent, &scratch.output);
    try std.testing.expectEqual(pure_bytes_max, encoded.len);
    try std.testing.expect(files_max > 64);
    torrent.files = &scratch.files;
    try std.testing.expectError(error.InputTooLarge, encode_torrent(torrent, &scratch.output));
    torrent.files = scratch.files[0..files_max];
    torrent.path_components = &scratch.paths;
    try std.testing.expectError(error.InputTooLarge, encode_torrent(torrent, &scratch.output));
}

test "metadata v2 ABI: paths obey storage capacity before JS string expansion" {
    var fixture: Fixture = .{};
    var torrent = fixture.init();
    var source: [path_bytes_max]u8 = @splat('a');
    torrent.source = &source;
    fixture.paths[0] = .{ .start = 0, .end = path_bytes_max };
    var output: [232]u8 = undefined;
    try std.testing.expectError(error.PathTooLong, encode_torrent(torrent, &output));
    fixture.paths[0].end -= 1;
    _ = try encode_torrent(torrent, &output);
    const scratch = try std.testing.allocator.create(CapacityFixture);
    defer std.testing.allocator.destroy(scratch);
    @memset(&scratch.paths, .{ .start = 0, .end = 1000 });
    torrent.path_components = scratch.paths[0..paths_max];
    try std.testing.expectError(error.PathTooLong, encode_torrent(torrent, &scratch.output));
}

test "metadata v2 ABI: bounded structured hostile catalogue fuzz" {
    try std.testing.fuzz({}, fuzz_catalogue, .{});
    var random = std.Random.Xoshiro256.init(0x0052_0007_5a54_3032);
    var input: [128]u8 = undefined;
    for (0..1000) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_catalogue({}, &smith);
    }
}

fn fuzz_catalogue(_: void, smith: *std.testing.Smith) !void {
    var fixture: Fixture = .{};
    var torrent = fixture.init();
    switch (smith.index(12)) {
        0 => {},
        1 => torrent.piece_length_bytes = smith.value(u64),
        2 => torrent.length_bytes = smith.value(u64),
        3 => torrent.aligned_length_bytes = smith.value(u64),
        4 => torrent.name.end = smith.value(u32),
        5 => torrent.announce.start = smith.value(u32),
        6 => fixture.files[0].piece_start = smith.value(u32),
        7 => fixture.files[0].piece_count = smith.value(u32),
        8 => fixture.files[0].path_components_start = smith.value(u32),
        9 => fixture.files[0].length_bytes = smith.value(u64),
        10 => fixture.files[1].pieces_root = .{
            .start = smith.value(u32),
            .end = smith.value(u32),
        },
        11 => fixture.paths[0] = .{ .start = smith.value(u32), .end = smith.value(u32) },
        else => return error.TestUnexpectedResult,
    }
    var output: [232]u8 = undefined;
    const encoded = encode_torrent(torrent, &output) catch return;
    try std.testing.expectEqual(output.len, encoded.len);
    try std.testing.expectEqualSlices(u8, &torrent.info_hash, encoded[40..72]);
    try std.testing.expect(torrent.length_bytes <=
        @as(u64, metainfo.pieces_max) * torrent.piece_length_bytes);
}

test "metadata v2 ABI: hybrid extended header retains both hashes and payload layout" {
    var fixture: Fixture = .{};
    var torrent = fixture.init();
    var source: [115]u8 = @splat(0);
    @memcpy(source[0..75], &fixture.source);
    torrent.source = &source;
    torrent.hybrid = .{
        .info_hash = @splat(42),
        .pieces = .{ .start = 75, .end = 115 },
        .length_bytes = 16386,
    };
    var output: [260]u8 = undefined;
    const encoded = try encode_torrent(torrent, &output);
    try std.testing.expectEqual(@as(usize, 260), encoded.len);
    try std.testing.expectEqualStrings("ZT03", encoded[0..4]);
    try std.testing.expectEqualSlices(u8, &torrent.info_hash, encoded[40..72]);
    try std.testing.expectEqualSlices(u8, &torrent.hybrid.?.info_hash, encoded[80..100]);
    try std.testing.expectEqual(@as(u64, 16386), std.mem.readInt(u64, encoded[100..108], .little));
    try std.testing.expectEqual(@as(u64, 3), std.mem.readInt(u64, encoded[108..116], .little));
    const saved = output;
    for (0..output.len) |length|
        try std.testing.expectError(
            error.BufferTooSmall,
            encode_torrent(torrent, output[0..length]),
        );
    try std.testing.expectEqualSlices(u8, &saved, &output);
    torrent.hybrid.?.length_bytes = 16385;
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
    torrent.hybrid.?.length_bytes = 32769;
    try std.testing.expectError(error.InvalidMetadata, encode_torrent(torrent, &output));
}
