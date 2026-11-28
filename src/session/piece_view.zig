const std = @import("std");
const torrent_module = @import("../torrent/metainfo.zig");
const v2_metainfo = @import("../torrent/metainfo_v2.zig");
const piece_controls = @import("piece_controls.zig");

pub const Layout = union(enum) {
    v1: torrent_module.Torrent,
    v2: v2_metainfo.Torrent,

    pub fn piece_count(self: Layout) u32 {
        return switch (self) {
            .v1 => |torrent| torrent.piece_count(),
            .v2 => |torrent| torrent.piece_count,
        };
    }

    pub fn files_count(self: Layout) usize {
        return switch (self) {
            .v1 => |torrent| torrent.files.len,
            .v2 => |torrent| torrent.files.len,
        };
    }

    pub fn validate_piece(self: Layout, piece_index: u32) !void {
        if (piece_index >= self.piece_count()) return error.InvalidPieceIndex;
    }
};

pub const Location = struct { file_index: u32, offset_bytes: u64, length_bytes: u64 };

pub fn piece_bytes(layout: Layout, piece_index: u32) !u64 {
    try layout.validate_piece(piece_index);
    switch (layout) {
        .v1 => |torrent| {
            if (torrent.piece_length_bytes == 0) return error.InvalidMetadata;
            const offset = @as(u64, piece_index) * torrent.piece_length_bytes;
            if (offset >= torrent.length_bytes) return error.InvalidMetadata;
            return @min(torrent.piece_length_bytes, torrent.length_bytes - offset);
        },
        .v2 => |torrent| return (try locate_v2(torrent, piece_index)).length_bytes,
    }
}

pub fn locate_v2(torrent: v2_metainfo.Torrent, piece_index: u32) !Location {
    if (torrent.piece_length_bytes == 0) return error.InvalidMetadata;
    for (torrent.files, 0..) |file, index| {
        if (file.length_bytes == 0 or piece_index < file.piece_start) continue;
        const local = piece_index - file.piece_start;
        if (local >= file.piece_count) continue;
        const offset = @as(u64, local) * torrent.piece_length_bytes;
        if (offset >= file.length_bytes) return error.InvalidMetadata;
        return .{
            .file_index = @intCast(index),
            .offset_bytes = offset,
            .length_bytes = @min(torrent.piece_length_bytes, file.length_bytes - offset),
        };
    }
    return error.InvalidPieceIndex;
}

pub fn have(verified: []const std.atomic.Value(u8), layout: Layout, piece_index: u32) !bool {
    try layout.validate_piece(piece_index);
    return piece_controls.has_verified(verified, piece_index);
}

pub fn file_progress(
    layout: Layout,
    verified: []const std.atomic.Value(u8),
    output: []u64,
) ![]const u64 {
    const count = layout.files_count();
    if (output.len < count) return error.BufferTooSmall;
    switch (layout) {
        .v1 => |torrent| try progress_v1(torrent, verified, output[0..count]),
        .v2 => |torrent| try progress_v2(torrent, verified, output[0..count]),
    }
    return output[0..count];
}

fn progress_v1(
    torrent: torrent_module.Torrent,
    verified: []const std.atomic.Value(u8),
    output: []u64,
) !void {
    const piece_length = torrent.piece_length_bytes;
    if (piece_length == 0) return error.InvalidMetadata;
    var start: u64 = 0;
    for (torrent.files, output) |file, *bytes| {
        bytes.* = 0;
        if (file.length_bytes == 0) continue;
        const end = std.math.add(u64, start, file.length_bytes) catch return error.Overflow;
        if (end > torrent.length_bytes) return error.InvalidMetadata;
        var piece = start / piece_length;
        while (piece * piece_length < end) : (piece += 1) {
            if (!piece_controls.has_verified(verified, @intCast(piece))) continue;
            const first = @max(start, piece * piece_length);
            const last = @min(end, (piece + 1) * piece_length);
            bytes.* += last - first;
        }
        start = end;
    }
}

fn progress_v2(
    torrent: v2_metainfo.Torrent,
    verified: []const std.atomic.Value(u8),
    output: []u64,
) !void {
    const piece_length = torrent.piece_length_bytes;
    if (piece_length == 0) return error.InvalidMetadata;
    for (torrent.files, output) |file, *bytes| {
        bytes.* = 0;
        if (file.length_bytes == 0) continue;
        for (0..file.piece_count) |local| {
            const piece = std.math.add(u64, file.piece_start, local) catch return error.Overflow;
            if (piece >= torrent.piece_count) return error.InvalidMetadata;
            if (!piece_controls.has_verified(verified, @intCast(piece))) continue;
            const offset = @as(u64, local) * piece_length;
            if (offset >= file.length_bytes) return error.InvalidMetadata;
            bytes.* += @min(piece_length, file.length_bytes - offset);
        }
    }
}

pub fn derive_priorities(
    layout: Layout,
    file_priorities: []const u8,
    output: []u8,
) ![]const u8 {
    const count = layout.piece_count();
    if (output.len < count) return error.BufferTooSmall;
    if (file_priorities.len != layout.files_count()) return error.FilePriorityCountMismatch;
    const pieces = output[0..count];
    @memset(pieces, 0);
    switch (layout) {
        .v1 => |torrent| try derive_v1(torrent, file_priorities, pieces),
        .v2 => |torrent| derive_v2(torrent, file_priorities, pieces),
    }
    return pieces;
}

fn derive_v1(torrent: torrent_module.Torrent, file_priorities: []const u8, output: []u8) !void {
    const piece_length = torrent.piece_length_bytes;
    if (piece_length == 0) return error.InvalidMetadata;
    var start: u64 = 0;
    for (torrent.files, file_priorities) |file, priority| {
        if (file.length_bytes == 0) continue;
        const end = std.math.add(u64, start, file.length_bytes) catch return error.Overflow;
        var piece = start / piece_length;
        while (piece * piece_length < end and piece < output.len) : (piece += 1) {
            output[@intCast(piece)] = @max(output[@intCast(piece)], priority);
        }
        start = end;
    }
}

fn derive_v2(torrent: v2_metainfo.Torrent, file_priorities: []const u8, output: []u8) void {
    for (torrent.files, file_priorities) |file, priority| {
        if (file.length_bytes == 0) continue;
        for (0..file.piece_count) |local| {
            const piece = @as(u64, file.piece_start) + local;
            if (piece >= output.len) break;
            output[@intCast(piece)] = @max(output[@intCast(piece)], priority);
        }
    }
}

fn test_v1(files: []torrent_module.File) torrent_module.Torrent {
    files[0] = .{ .length_bytes = 5, .path_components_start = 0, .path_components_count = 0 };
    files[1] = .{ .length_bytes = 0, .path_components_start = 0, .path_components_count = 0 };
    files[2] = .{ .length_bytes = 7, .path_components_start = 0, .path_components_count = 0 };
    return .{
        .source = "",
        .files = files[0..3],
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = 60 },
        .length_bytes = 12,
        .piece_length_bytes = 4,
        .info_hash = @splat(0),
    };
}

test "piece view: v1 file progress counts verified overlap bytes per file" {
    var files: [3]torrent_module.File = undefined;
    const layout: Layout = .{ .v1 = test_v1(&files) };
    var verified: [1]std.atomic.Value(u8) = .{.init(0b0100_0000)};
    var output: [3]u64 = undefined;
    try std.testing.expectEqualSlices(u64, &.{ 1, 0, 3 }, try file_progress(
        layout,
        &verified,
        &output,
    ));
    verified[0].store(0b1110_0000, .release);
    try std.testing.expectEqualSlices(u64, &.{ 5, 0, 7 }, try file_progress(
        layout,
        &verified,
        &output,
    ));
    try std.testing.expect(try have(&verified, layout, 2));
    try std.testing.expectError(error.InvalidPieceIndex, have(&verified, layout, 3));
    try std.testing.expectEqual(@as(u64, 4), try piece_bytes(layout, 2));
    var short: [2]u64 = undefined;
    try std.testing.expectError(error.BufferTooSmall, file_progress(layout, &verified, &short));
}

test "piece view: v1 derived piece priorities use the highest overlapping file" {
    var files: [3]torrent_module.File = undefined;
    const layout: Layout = .{ .v1 = test_v1(&files) };
    var output: [3]u8 = undefined;
    try std.testing.expectEqualSlices(u8, &.{ 1, 6, 6 }, try derive_priorities(
        layout,
        &.{ 1, 7, 6 },
        &output,
    ));
    try std.testing.expectEqualSlices(u8, &.{ 0, 2, 2 }, try derive_priorities(
        layout,
        &.{ 0, 7, 2 },
        &output,
    ));
    try std.testing.expectError(error.FilePriorityCountMismatch, derive_priorities(
        layout,
        &.{ 1, 2 },
        &output,
    ));
}
