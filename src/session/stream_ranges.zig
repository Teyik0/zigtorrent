const std = @import("std");
const stream = @import("stream.zig");
const metainfo = @import("../torrent/metainfo.zig");
const metainfo_v2 = @import("../torrent/metainfo_v2.zig");
const v2_stream = @import("v2_stream.zig");

pub const Request = struct {
    file_index: u32,
    offset_bytes: u64,
    length_bytes: u64,
    lookahead_bytes: u32 = stream.lookahead_bytes,
};

pub const Geometry = struct {
    file_index: u32,
    piece_count: u32,
    offset_bytes: u64,
    length_bytes: u64,
    required_first_piece: u32,
    required_end_piece: u32,
    urgent_first_piece: u32,
    urgent_end_piece: u32,
};

pub fn prepare(live: *const stream.Live, request: Request) !Geometry {
    if (request.lookahead_bytes > stream.lookahead_bytes) return error.InvalidRange;
    return switch (try live.metadata_format()) {
        .v1 => for_v1(try live.metadata(), request),
        .v2 => for_v2(try live.metadata_v2(), request),
    };
}

fn for_v1(torrent: metainfo.Torrent, request: Request) !Geometry {
    const piece_count = try stream.checked_piece_count(torrent);
    const required = try stream.range_for_file(
        torrent,
        request.file_index,
        request.offset_bytes,
        request.length_bytes,
    );
    const file = torrent.files[request.file_index];
    const remaining = file.length_bytes - request.offset_bytes - request.length_bytes;
    const required_end = required.offset_bytes + required.length_bytes;
    const urgent_end = required_end + @min(remaining, request.lookahead_bytes);
    const first = required.offset_bytes / torrent.piece_length_bytes;
    return .{
        .file_index = request.file_index,
        .piece_count = piece_count,
        .offset_bytes = request.offset_bytes,
        .length_bytes = request.length_bytes,
        .required_first_piece = @intCast(first),
        .required_end_piece = @intCast((required_end - 1) / torrent.piece_length_bytes + 1),
        .urgent_first_piece = @intCast(first),
        .urgent_end_piece = @intCast((urgent_end - 1) / torrent.piece_length_bytes + 1),
    };
}

fn for_v2(torrent: metainfo_v2.Torrent, request: Request) !Geometry {
    const required = try v2_stream.range(
        torrent,
        request.file_index,
        request.offset_bytes,
        request.length_bytes,
    );
    const file = torrent.files[request.file_index];
    const remaining = file.length_bytes - request.offset_bytes - request.length_bytes;
    const urgent = try v2_stream.range(
        torrent,
        request.file_index,
        request.offset_bytes,
        request.length_bytes + @min(remaining, request.lookahead_bytes),
    );
    return .{
        .file_index = request.file_index,
        .piece_count = torrent.piece_count,
        .offset_bytes = request.offset_bytes,
        .length_bytes = request.length_bytes,
        .required_first_piece = required.first_piece,
        .required_end_piece = required.end_piece,
        .urgent_first_piece = urgent.first_piece,
        .urgent_end_piece = urgent.end_piece,
    };
}

const test_source: [64 * 20]u8 = @splat(0);
const test_files = [_]metainfo.File{
    .{ .length_bytes = 32 * 1024 * 1024, .path_components_start = 0, .path_components_count = 0 },
    .{ .length_bytes = 32 * 1024 * 1024, .path_components_start = 0, .path_components_count = 0 },
};

fn test_torrent() metainfo.Torrent {
    return .{
        .source = &test_source,
        .files = &test_files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = test_source.len },
        .length_bytes = 64 * 1024 * 1024,
        .piece_length_bytes = 1024 * 1024,
        .info_hash = @splat(0),
        .multi_file = true,
    };
}

test "stream ranges: skipped v1 data gains bounded file-local anticipation" {
    var live: stream.Live = .{};
    live.publish_metadata(test_torrent());
    live.selected_files.store(0, .release);
    try std.testing.expectError(error.FileNotSelected, live.range(1, 1024 * 1024, 1));
    const geometry = try prepare(&live, .{
        .file_index = 1,
        .offset_bytes = 1024 * 1024,
        .length_bytes = 1,
    });
    try std.testing.expectEqual(@as(u32, 1), geometry.file_index);
    try std.testing.expectEqual(@as(u32, 33), geometry.required_first_piece);
    try std.testing.expectEqual(@as(u32, 34), geometry.required_end_piece);
    try std.testing.expectEqual(@as(u32, 33), geometry.urgent_first_piece);
    try std.testing.expectEqual(@as(u32, 50), geometry.urgent_end_piece);
    try std.testing.expectEqual(@as(u64, 0), live.selected_files.load(.acquire));
}

test "stream ranges: anticipation can be disabled or clamped before the next v1 file" {
    var live: stream.Live = .{};
    live.publish_metadata(test_torrent());
    const tail = try prepare(&live, .{
        .file_index = 0,
        .offset_bytes = 31 * 1024 * 1024,
        .length_bytes = 1,
    });
    try std.testing.expectEqual(@as(u32, 31), tail.required_first_piece);
    try std.testing.expectEqual(@as(u32, 32), tail.urgent_end_piece);
    const exact = try prepare(&live, .{
        .file_index = 1,
        .offset_bytes = 0,
        .length_bytes = 2,
        .lookahead_bytes = 0,
    });
    try std.testing.expectEqual(exact.required_end_piece, exact.urgent_end_piece);
}

const wide_file_count = 300;
const wide_source: [wide_file_count * 20]u8 = @splat(0);
const wide_files: [wide_file_count]metainfo.File = @splat(.{
    .length_bytes = 1024 * 1024,
    .path_components_start = 0,
    .path_components_count = 0,
});

test "stream ranges: v1 file indexes above 255 keep their full value" {
    var live: stream.Live = .{};
    var torrent = test_torrent();
    torrent.source = &wide_source;
    torrent.files = &wide_files;
    torrent.pieces = .{ .start = 0, .end = wide_source.len };
    torrent.length_bytes = wide_file_count * 1024 * 1024;
    live.publish_metadata(torrent);
    const geometry = try prepare(&live, .{
        .file_index = 299,
        .offset_bytes = 0,
        .length_bytes = 1,
        .lookahead_bytes = 0,
    });
    try std.testing.expectEqual(@as(u32, 299), geometry.file_index);
    try std.testing.expectEqual(@as(u32, 299), geometry.required_first_piece);
    try std.testing.expectEqual(@as(u32, 300), geometry.required_end_piece);
}

const test_v2_source: [32]u8 = @splat(1);
const test_v2_files = [_]metainfo_v2.File{
    .{
        .length_bytes = 32 * 1024 * 1024,
        .piece_start = 0,
        .piece_count = 32,
        .path_components_start = 0,
        .path_components_count = 0,
        .pieces_root = .{ .start = 0, .end = 32 },
    },
    .{
        .length_bytes = 0,
        .piece_start = 32,
        .piece_count = 0,
        .path_components_start = 0,
        .path_components_count = 0,
        .pieces_root = null,
    },
    .{
        .length_bytes = 32 * 1024 * 1024,
        .piece_start = 32,
        .piece_count = 32,
        .path_components_start = 0,
        .path_components_count = 0,
        .pieces_root = .{ .start = 0, .end = 32 },
    },
};

fn test_v2_torrent() metainfo_v2.Torrent {
    return .{
        .source = &test_v2_source,
        .files = &test_v2_files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .length_bytes = 64 * 1024 * 1024,
        .aligned_length_bytes = 64 * 1024 * 1024,
        .piece_length_bytes = 1024 * 1024,
        .piece_count = 64,
        .info_hash = @splat(1),
        .private_torrent = false,
    };
}

test "stream ranges: v2 file indices retain empty files and never cross file boundaries" {
    var live: stream.Live = .{};
    live.publish_metadata_v2_selected(test_v2_torrent(), 0);
    const geometry = try prepare(&live, .{
        .file_index = 2,
        .offset_bytes = 1024 * 1024,
        .length_bytes = 1,
    });
    try std.testing.expectEqual(@as(u32, 2), geometry.file_index);
    try std.testing.expectEqual(@as(u32, 33), geometry.required_first_piece);
    try std.testing.expectEqual(@as(u32, 34), geometry.required_end_piece);
    try std.testing.expectEqual(@as(u32, 50), geometry.urgent_end_piece);
    const tail = try prepare(&live, .{
        .file_index = 2,
        .offset_bytes = 31 * 1024 * 1024,
        .length_bytes = 1,
    });
    try std.testing.expectEqual(@as(u32, 64), tail.urgent_end_piece);
    try std.testing.expectError(error.InvalidRange, prepare(&live, .{
        .file_index = 1,
        .offset_bytes = 0,
        .length_bytes = 1,
    }));
    try std.testing.expectEqual(@as(u64, 0), live.selected_files.load(.acquire));
}

test "stream ranges: unavailable metadata and hostile ranges reject without changing selection" {
    var live: stream.Live = .{};
    const valid: Request = .{ .file_index = 0, .offset_bytes = 0, .length_bytes = 1 };
    try std.testing.expectError(error.MetadataNotReady, prepare(&live, valid));
    live.publish_metadata(test_torrent());
    const invalid = [_]Request{
        .{ .file_index = 64, .offset_bytes = 0, .length_bytes = 1 },
        .{ .file_index = 0, .offset_bytes = std.math.maxInt(u64), .length_bytes = 1 },
        .{ .file_index = 0, .offset_bytes = 0, .length_bytes = 0 },
        .{ .file_index = 0, .offset_bytes = 0, .length_bytes = std.math.maxInt(u64) },
        .{ .file_index = 0, .offset_bytes = 0, .length_bytes = 1, .lookahead_bytes = 16777217 },
    };
    for (invalid, 0..) |request, index| {
        if (prepare(&live, request)) |_| return error.TestUnexpectedSuccess else |err| {
            const expected = if (index == 0) error.InvalidFileIndex else error.InvalidRange;
            try std.testing.expectEqual(expected, err);
        }
    }
    try std.testing.expectEqual(std.math.maxInt(u64), live.selected_files.load(.acquire));
}
