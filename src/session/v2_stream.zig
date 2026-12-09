const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const metainfo = @import("../torrent/metainfo_v2.zig");
const layout = @import("../torrent/v2_layout.zig");
const stream = @import("stream.zig");
const selection = @import("../torrent/v2_selection.zig");
const v2_piece = @import("../storage/v2_piece.zig");
const transfer_deadline = @import("transfer_deadline.zig");

pub const Range = struct {
    file_index: u32,
    first_piece: u32,
    end_piece: u32,
    offset_bytes: u64,
    length_bytes: u64,
};

pub fn range(torrent: metainfo.Torrent, file_index: u32, offset: u64, length: u64) !Range {
    if (file_index >= torrent.files.len or file_index >= 64) return error.InvalidFileIndex;
    const file = torrent.files[file_index];
    if (length == 0 or offset > file.length_bytes or length > file.length_bytes - offset)
        return error.InvalidRange;
    if (torrent.piece_length_bytes == 0 or torrent.piece_count > stream.pieces_max)
        return error.InvalidMetadata;
    const first = std.math.add(u64, file.piece_start, offset / torrent.piece_length_bytes) catch
        return error.Overflow;
    const last = std.math.add(u64, file.piece_start, (offset + length - 1) /
        torrent.piece_length_bytes) catch return error.Overflow;
    if (first > last or last >= torrent.piece_count) return error.InvalidMetadata;
    return .{
        .file_index = file_index,
        .first_piece = @intCast(first),
        .end_piece = @intCast(last + 1),
        .offset_bytes = offset,
        .length_bytes = length,
    };
}

pub fn range_selected(
    torrent: metainfo.Torrent,
    live: *const stream.Live,
    file_index: u32,
    offset: u64,
    length: u64,
) !Range {
    if (file_index >= torrent.files.len or file_index >= 64) return error.InvalidFileIndex;
    if (live.selected_files.load(.acquire) & (@as(u64, 1) << @as(u6, @intCast(file_index))) == 0)
        return error.FileNotSelected;
    return range(torrent, file_index, offset, length);
}

pub fn prioritize(
    live: *stream.Live,
    torrent: metainfo.Torrent,
    file_index: u32,
    offset: u64,
    length: u64,
) !void {
    const requested = try range_selected(torrent, live, file_index, offset, length);
    const remaining = torrent.files[file_index].length_bytes - offset - length;
    const ahead = try range(torrent, file_index, offset, length +
        @min(remaining, stream.lookahead_bytes));
    live.window.store((@as(u64, requested.first_piece) << 32) | ahead.end_piece, .release);
}

pub fn range_verified(live: *const stream.Live, requested: Range) !void {
    if (!live.storage_ready.load(.acquire)) return error.StorageNotReady;
    if (requested.first_piece >= requested.end_piece or requested.end_piece > stream.pieces_max)
        return error.InvalidRange;
    for (requested.first_piece..requested.end_piece) |index| {
        const shift: u3 = @intCast(index % 8);
        if (live.verified[index / 8].load(.acquire) & (@as(u8, 0x80) >> shift) == 0)
            return error.RangeNotReady;
    }
}

pub fn read(
    io: Io,
    torrent: metainfo.Torrent,
    live: *const stream.Live,
    requested: Range,
    output: []u8,
    scratch: []u8,
) ![]const u8 {
    if (requested.length_bytes > output.len) return error.BufferTooSmall;
    const checked = try range_selected(
        torrent,
        live,
        requested.file_index,
        requested.offset_bytes,
        requested.length_bytes,
    );
    if (!std.meta.eql(checked, requested)) return error.InvalidRange;
    return read_checked(io, torrent, live, requested, output, scratch);
}

pub fn read_unselected(
    io: Io,
    torrent: metainfo.Torrent,
    live: *const stream.Live,
    requested: Range,
    output: []u8,
    scratch: []u8,
) ![]const u8 {
    if (requested.length_bytes > output.len) return error.BufferTooSmall;
    const checked = try range(
        torrent,
        requested.file_index,
        requested.offset_bytes,
        requested.length_bytes,
    );
    if (!std.meta.eql(checked, requested)) return error.InvalidRange;
    return read_checked(io, torrent, live, requested, output, scratch);
}

fn read_checked(
    io: Io,
    torrent: metainfo.Torrent,
    live: *const stream.Live,
    requested: Range,
    output: []u8,
    scratch: []u8,
) ![]const u8 {
    try range_verified(live, requested);
    const finish_ms = try transfer_deadline.finish_ms(.{
        .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
        .timeout_ms = 30000,
    });
    var copied: usize = 0;
    for (requested.first_piece..requested.end_piece) |index| {
        const info = try layout.info_native(torrent, @intCast(index));
        const begin: usize = if (copied == 0)
            @intCast(requested.offset_bytes % torrent.piece_length_bytes)
        else
            0;
        if (begin >= info.length_bytes or copied >= requested.length_bytes)
            return error.InvalidRange;
        const remaining = requested.length_bytes - copied;
        const count: usize = @intCast(@min(info.length_bytes - begin, remaining));
        if (torrent.piece_length_bytes > layout.piece_bytes_max) {
            _ = try v2_piece.capture(io, live.storage, torrent, .{
                .piece_index = @intCast(index),
                .begin_bytes = @intCast(begin),
                .length_bytes = @intCast(count),
            }, output[copied..][0..count], scratch, finish_ms);
        } else {
            if (info.length_bytes > scratch.len) return error.BufferTooSmall;
            const piece = scratch[0..info.length_bytes];
            if (try live.storage.read(io, piece, info.storage_offset_bytes) != piece.len)
                return error.FileLengthMismatch;
            try layout.verify(torrent, info, piece);
            @memcpy(output[copied..][0..count], piece[begin..][0..count]);
        }
        copied += count;
    }
    if (copied != requested.length_bytes) return error.InvalidRange;
    return output[0..copied];
}

pub fn next_piece(bits: []const u8, piece_count: u32, window: u64, cursor: *u32) !?u32 {
    if (piece_count > stream.pieces_max or bits.len < (piece_count + 7) / 8)
        return error.InvalidMetadata;
    const first: u32 = @intCast(window >> 32);
    const end: u32 = @truncate(window);
    if (first > end or end > piece_count) return error.InvalidRange;
    if (find_missing(bits, first, end)) |index| return index;
    if (cursor.* > piece_count) return error.InvalidPieceIndex;
    const index = find_missing(bits, cursor.*, piece_count) orelse return null;
    cursor.* = index + 1;
    return index;
}

pub fn next_selected_piece(
    torrent: metainfo.Torrent,
    bits: []const u8,
    window: u64,
    cursor: *u32,
    selected_files: u64,
) !?u32 {
    const count = torrent.piece_count;
    if (count > stream.pieces_max or bits.len < (count + 7) / 8) return error.InvalidMetadata;
    try selection.validate_native(torrent, selected_files);
    const first: u32 = @intCast(window >> 32);
    const end: u32 = @truncate(window);
    if (first > end or end > count) return error.InvalidRange;
    if (try find_selected(torrent, bits, first, end, selected_files)) |index| return index;
    if (cursor.* > count) return error.InvalidPieceIndex;
    const index = try find_selected(torrent, bits, cursor.*, count, selected_files) orelse {
        cursor.* = count;
        return null;
    };
    cursor.* = index + 1;
    return index;
}

fn find_selected(
    torrent: metainfo.Torrent,
    bits: []const u8,
    first: u32,
    end: u32,
    selected_files: u64,
) !?u32 {
    for (first..end) |position| {
        const index: u32 = @intCast(position);
        const shift: u3 = @intCast(index % 8);
        if (bits[index / 8] & (@as(u8, 0x80) >> shift) != 0) continue;
        if (try selection.piece_wanted_validated(torrent, index, selected_files)) return index;
    }
    return null;
}

fn find_missing(bits: []const u8, first: u32, end: u32) ?u32 {
    var index = first;
    while (index < end) {
        if (index % 8 == 0 and bits[index / 8] == 255) {
            index += @min(8, end - index);
            continue;
        }
        const shift: u3 = @intCast(index % 8);
        if (bits[index / 8] & (@as(u8, 0x80) >> shift) == 0) return index;
        index += 1;
    }
    return null;
}

const test_files = [_]metainfo.File{
    .{
        .length_bytes = 32 * 1024 * 1024,
        .piece_start = 0,
        .piece_count = 32,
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
        .pieces_root = null,
    },
};

fn test_torrent() metainfo.Torrent {
    return .{
        .source = "",
        .files = &test_files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .info_hash = @splat(0),
        .length_bytes = 64 * 1024 * 1024,
        .aligned_length_bytes = 64 * 1024 * 1024,
        .piece_length_bytes = 1024 * 1024,
        .piece_count = 64,
        .private_torrent = false,
    };
}

test "v2 stream: file ranges use aligned indices and bounded sixteen MiB anticipation" {
    const torrent = test_torrent();
    var live: stream.Live = .{};
    const requested = try range(torrent, 1, 1024 * 1024, 1);
    try std.testing.expectEqual(@as(u32, 33), requested.first_piece);
    try std.testing.expectEqual(@as(u32, 34), requested.end_piece);
    try prioritize(&live, torrent, 1, 1024 * 1024, 1);
    try std.testing.expectEqual((@as(u64, 33) << 32) | 50, live.window.load(.acquire));
    try prioritize(&live, torrent, 1, 31 * 1024 * 1024, 1);
    try std.testing.expectEqual((@as(u64, 63) << 32) | 64, live.window.load(.acquire));
    try std.testing.expectError(error.MetadataNotReady, live.metadata());
    try std.testing.expectError(error.StorageNotReady, range_verified(&live, requested));
    live.storage_ready.store(true, .release);
    try std.testing.expectError(error.RangeNotReady, range_verified(&live, requested));
    try live.mark_verified(33);
    try range_verified(&live, requested);
    try std.testing.expectError(error.InvalidFileIndex, range(torrent, 2, 0, 1));
    try std.testing.expectError(error.InvalidRange, range(torrent, 1, 0, 0));
    try std.testing.expectError(error.InvalidRange, range(torrent, 1, 1, std.math.maxInt(u64)));
    try std.testing.expectError(
        error.InvalidRange,
        range(torrent, 1, test_files[1].length_bytes, 1),
    );
}

test "v2 stream: priority switches between pieces then sequential work resumes exactly once" {
    var bits: [2]u8 = .{ 0, 0 };
    var cursor: u32 = 0;
    const window = (@as(u64, 3) << 32) | 5;
    try std.testing.expectEqual(@as(?u32, 3), try next_piece(&bits, 10, window, &cursor));
    bits[0] |= 0x10;
    try std.testing.expectEqual(@as(?u32, 4), try next_piece(&bits, 10, window, &cursor));
    bits[0] |= 0x08;
    try std.testing.expectEqual(@as(?u32, 0), try next_piece(&bits, 10, window, &cursor));
    bits[0] |= 0x80;
    try std.testing.expectEqual(
        @as(?u32, 8),
        try next_piece(&bits, 10, (@as(u64, 8) << 32) | 9, &cursor),
    );
    bits[1] |= 0x80;
    const expected = [_]u32{ 1, 2, 5, 6, 7, 9 };
    for (expected) |index| {
        try std.testing.expectEqual(@as(?u32, index), try next_piece(&bits, 10, 0, &cursor));
        bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
    }
    try std.testing.expectEqual(@as(?u32, null), try next_piece(&bits, 10, window, &cursor));
    try std.testing.expectError(error.InvalidMetadata, next_piece(&.{}, 1, 0, &cursor));
    try std.testing.expectError(error.InvalidRange, next_piece(&bits, 10, 11, &cursor));
}

test "v2 stream: bounded hostile ranges and scheduling preserve valid piece limits" {
    try std.testing.fuzz({}, fuzz_ranges, .{});
    var prng = std.Random.Xoshiro256.init(0x0052_0016_1024_65536);
    var input: [128]u8 = undefined;
    for (0..1000) |_| {
        prng.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_ranges({}, &smith);
    }
}

fn fuzz_ranges(_: void, smith: *std.testing.Smith) !void {
    const torrent = test_torrent();
    const index: u32 = if (smith.value(bool)) @intCast(smith.index(3)) else smith.value(u32);
    const offset: u64 = if (smith.value(bool)) smith.index(33554433) else smith.value(u64);
    const length: u64 = if (smith.value(bool)) smith.value(u64) else 1 + smith.index(33554432);
    const requested = range(torrent, index, offset, length) catch return;
    try std.testing.expect(index < 2 and length != 0);
    try std.testing.expect(offset + length <= test_files[index].length_bytes);
    try std.testing.expect(requested.first_piece < requested.end_piece);
    try std.testing.expect(requested.first_piece >= test_files[index].piece_start);
    try std.testing.expect(requested.end_piece <= test_files[index].piece_start + 32);
    var live: stream.Live = .{};
    try prioritize(&live, torrent, index, offset, length);
    var bits: [8]u8 = undefined;
    for (&bits) |*byte| byte.* = smith.value(u8);
    var cursor: u32 = 0;
    if (try next_piece(&bits, 64, live.window.load(.acquire), &cursor)) |piece| {
        try std.testing.expect(piece < 64);
        try std.testing.expect(bits[piece / 8] &
            (@as(u8, 0x80) >> @as(u3, @intCast(piece % 8))) == 0);
    }
}

test "v2 stream: selection skips unwanted pieces without fake verification and blocks file access" {
    const roots: [64]u8 = @splat(0x55);
    var files = test_files;
    files[0].pieces_root = .{ .start = 0, .end = 32 };
    files[1].pieces_root = .{ .start = 32, .end = 64 };
    var torrent = test_torrent();
    torrent.source = &roots;
    torrent.files = &files;
    var bits: [8]u8 = @splat(0);
    var cursor: u32 = 0;
    const excluded_priority = @as(u64, 0) << 32 | 32;
    for (32..64) |expected| {
        const next = try next_selected_piece(torrent, &bits, excluded_priority, &cursor, 2);
        const index = next orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(u32, @intCast(expected)), index);
        bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
    }
    try std.testing.expectEqual(
        @as(?u32, null),
        try next_selected_piece(torrent, &bits, 0, &cursor, 2),
    );
    try std.testing.expect(std.mem.allEqual(u8, bits[0..4], 0));
    try std.testing.expect(std.mem.allEqual(u8, bits[4..8], 255));
    var live: stream.Live = .{};
    live.publish_metadata_v2_selected(torrent, 2);
    try std.testing.expectError(error.FileNotSelected, prioritize(&live, torrent, 0, 0, 1));
    var output: [1]u8 = undefined;
    var scratch: [1]u8 = undefined;
    try std.testing.expectError(error.FileNotSelected, read(
        testing_io,
        torrent,
        &live,
        try range(torrent, 0, 0, 1),
        &output,
        &scratch,
    ));
    try prioritize(&live, torrent, 1, 0, 1);
    try std.testing.expectEqual((@as(u64, 32) << 32) | 49, live.window.load(.acquire));
}
