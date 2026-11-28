const std = @import("std");
const metainfo = @import("metainfo_v2.zig");
const selection = @import("v2_selection.zig");
const layout = @import("v2_layout.zig");
const table = @import("file_policy.zig");

pub const files_max = table.files_max;
pub const pieces_max = table.pieces_max;
pub const bitmap_bytes_max = table.bitmap_bytes_max;
pub const Buffers = table.Buffers;
pub const Plan = table.Plan;
pub const Counters = table.Counters;

pub fn build(
    torrent: metainfo.Torrent,
    priorities: []const u8,
    first_last: bool,
    buffers: Buffers,
) !Plan {
    const selected = try validate(torrent, priorities);
    const count = torrent.piece_count;
    const length = bitmap_length(count);
    if (buffers.priorities.len < count or buffers.wanted.len < length)
        return error.BufferTooSmall;
    const output: Buffers = .{
        .priorities = buffers.priorities[0..count],
        .wanted = buffers.wanted[0..length],
    };
    try validate_outputs(torrent, priorities, output);
    @memset(output.priorities, 0);
    @memset(output.wanted, 0);
    var target_bytes: u64 = 0;
    var target_pieces: u32 = 0;
    for (torrent.files, priorities) |file, priority| {
        if (priority == 0) continue;
        target_bytes += file.length_bytes;
        target_pieces += file.piece_count;
        const first: usize = file.piece_start;
        const end = first + file.piece_count;
        for (first..end) |index| {
            output.priorities[index] = priority;
            mark(output.wanted, index);
        }
        if (first_last and first < end) {
            output.priorities[first] = 7;
            output.priorities[end - 1] = 7;
        }
    }
    return .{
        .priorities = output.priorities,
        .wanted = output.wanted,
        .selected_files = selected,
        .target_bytes = target_bytes,
        .target_pieces = target_pieces,
    };
}

pub fn counters(
    torrent: metainfo.Torrent,
    priorities: []const u8,
    verified: []const u8,
) !Counters {
    _ = try validate(torrent, priorities);
    try validate_verified(torrent.piece_count, verified);
    var result: Counters = .{};
    for (torrent.files, priorities) |file, priority| {
        if (priority == 0) continue;
        result.target_bytes += file.length_bytes;
        result.target_pieces += file.piece_count;
        for (0..file.piece_count) |local| {
            if (!has(verified, file.piece_start + local)) continue;
            result.verified_pieces += 1;
            const offset = @as(u64, @intCast(local)) * torrent.piece_length_bytes;
            result.verified_bytes += @min(torrent.piece_length_bytes, file.length_bytes - offset);
        }
    }
    return result;
}

pub fn selected_bytes_in_piece(
    torrent: metainfo.Torrent,
    priorities: []const u8,
    piece_index: u32,
) !u64 {
    _ = try validate(torrent, priorities);
    const info = try layout.info_native(torrent, piece_index);
    return if (priorities[info.file_index] == 0) 0 else info.length_bytes;
}

fn validate(torrent: metainfo.Torrent, priorities: []const u8) !u64 {
    if (torrent.files.len > metainfo.files_scaled_max) return error.TooManyFiles;
    _ = try selection.Plan.init_native(torrent, .{});
    if (torrent.path_components.len > metainfo.path_components_max) return error.InvalidMetadata;
    if (priorities.len != torrent.files.len) return error.FilePriorityCountMismatch;
    var selected: u64 = 0;
    for (priorities, 0..) |priority, index| {
        if (priority > 7) return error.InvalidFilePriority;
        if (priority != 0 and index < 64) selected |= @as(u64, 1) << @as(u6, @intCast(index));
    }
    return selected;
}

fn validate_outputs(torrent: metainfo.Torrent, priorities: []const u8, output: Buffers) !void {
    for ([_][]const u8{
        torrent.source,
        std.mem.sliceAsBytes(torrent.files),
        std.mem.sliceAsBytes(torrent.path_components),
        priorities,
    }) |input| {
        if (overlap(input, output.priorities) or overlap(input, output.wanted))
            return error.BufferOverlap;
    }
    if (overlap(output.priorities, output.wanted)) return error.BufferOverlap;
}

fn validate_verified(count: u32, verified: []const u8) !void {
    const length = bitmap_length(count);
    if (verified.len < length) return error.BufferTooSmall;
    if (count % 8 != 0) {
        const unused: u3 = @intCast(8 - count % 8);
        if (verified[length - 1] & ((@as(u8, 1) << unused) - 1) != 0)
            return error.InvalidBitfield;
    }
}

fn bitmap_length(count: u32) usize {
    return count / 8 + @intFromBool(count % 8 != 0);
}

fn mark(bits: []u8, index: usize) void {
    bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
}

fn has(bits: []const u8, index: usize) bool {
    return bits[index / 8] & (@as(u8, 0x80) >> @as(u3, @intCast(index % 8))) != 0;
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

fn test_file(length: u64) metainfo.File {
    return .{
        .length_bytes = length,
        .piece_start = 0,
        .piece_count = 0,
        .path_components_start = 0,
        .path_components_count = 0,
        .pieces_root = null,
    };
}

fn test_torrent(source: []const u8, files: []metainfo.File, piece_bytes: u64) metainfo.Torrent {
    var count: u32 = 0;
    var length: u64 = 0;
    for (files) |*file| {
        file.piece_start = count;
        file.piece_count = @intCast(file.length_bytes / piece_bytes +
            @intFromBool(file.length_bytes % piece_bytes != 0));
        file.pieces_root = if (file.length_bytes == 0) null else .{ .start = 0, .end = 32 };
        count += file.piece_count;
        length += file.length_bytes;
    }
    return .{
        .source = source,
        .files = files,
        .path_components = &.{},
        .info = .{},
        .name = .{},
        .announce = .{},
        .info_hash = @splat(0),
        .piece_length_bytes = piece_bytes,
        .length_bytes = length,
        .aligned_length_bytes = @as(u64, count) * piece_bytes,
        .piece_count = count,
        .private_torrent = false,
    };
}

test "v2 file policy: native file indices and real byte counters exclude every padding byte" {
    const source: [32]u8 = @splat(0);
    var files = [_]metainfo.File{ test_file(65537), test_file(0), test_file(3) };
    files[0].v1_index = 63;
    files[2].v1_index = 0;
    const torrent = test_torrent(&source, &files, 32768);
    var priorities: [4]u8 = undefined;
    var wanted: [1]u8 = undefined;
    const vector = [_]u8{ 2, 7, 4 };
    const plan = try build(torrent, &vector, true, .{
        .priorities = &priorities,
        .wanted = &wanted,
    });
    try std.testing.expectEqualSlices(u8, &.{ 7, 2, 7, 7 }, plan.priorities);
    try std.testing.expectEqual(@as(u8, 0xf0), wanted[0]);
    try std.testing.expectEqual(@as(u64, 7), plan.selected_files);
    try std.testing.expectEqual(@as(u64, 65540), plan.target_bytes);
    try std.testing.expectEqual(@as(u32, 4), plan.target_pieces);
    try std.testing.expectEqual(Counters{
        .target_bytes = 65540,
        .verified_bytes = 32769,
        .target_pieces = 4,
        .verified_pieces = 2,
    }, try counters(torrent, &vector, &.{0xa0}));
    try std.testing.expectEqual(@as(u64, 1), try selected_bytes_in_piece(torrent, &vector, 2));
    const selected = try build(torrent, &.{ 0, 7, 4 }, false, .{
        .priorities = &priorities,
        .wanted = &wanted,
    });
    try std.testing.expectEqual(@as(u64, 6), selected.selected_files);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 4 }, selected.priorities);
    var verified: [1]u8 = .{0xf0};
    try std.testing.expectEqual(Counters{
        .target_bytes = 3,
        .verified_bytes = 3,
        .target_pieces = 1,
        .verified_pieces = 1,
    }, try counters(torrent, &.{ 0, 7, 4 }, &verified));
    try std.testing.expectEqual(@as(u8, 0xf0), verified[0]);
    try std.testing.expectEqual(
        @as(u64, 0),
        try selected_bytes_in_piece(torrent, &.{ 0, 7, 4 }, 2),
    );
}

test "v2 file policy: duplicate roots remain separate files and empty selections request nothing" {
    const source: [32]u8 = @splat(0);
    var files = [_]metainfo.File{ test_file(3), test_file(3), test_file(0) };
    var torrent = test_torrent(&source, &files, 16384);
    var priorities: [2]u8 = @splat(0xa5);
    var wanted: [1]u8 = .{0xa5};
    const plan = try build(torrent, &.{ 0, 5, 7 }, false, .{
        .priorities = &priorities,
        .wanted = &wanted,
    });
    try std.testing.expectEqualSlices(u8, &.{ 0, 5 }, plan.priorities);
    try std.testing.expectEqual(@as(u64, 6), plan.selected_files);
    try std.testing.expectEqual(@as(u64, 3), plan.target_bytes);
    try std.testing.expectEqual(@as(u32, 1), plan.target_pieces);
    const empty = try build(torrent, &.{ 0, 0, 0 }, true, .{
        .priorities = &priorities,
        .wanted = &wanted,
    });
    try std.testing.expectEqual(@as(u64, 0), empty.selected_files);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0 }, empty.priorities);
    try std.testing.expectEqual(Counters{}, try counters(torrent, &.{ 0, 0, 0 }, &.{0xc0}));
    torrent.files = files[2..3];
    files[2].piece_start = 0;
    torrent.length_bytes = 0;
    torrent.aligned_length_bytes = 0;
    torrent.piece_count = 0;
    const zero = try build(torrent, &.{7}, true, .{ .priorities = &.{}, .wanted = &.{} });
    try std.testing.expectEqual(@as(u64, 1), zero.selected_files);
    try std.testing.expectEqual(@as(usize, 0), zero.priorities.len);
    try std.testing.expectEqual(Counters{}, try counters(torrent, &.{7}, &.{}));
}

test "v2 file policy: hostile geometry priorities and bitfields reject before output mutation" {
    const source: [32]u8 = @splat(0);
    var files = [_]metainfo.File{test_file(3)};
    const torrent = test_torrent(&source, &files, 16384);
    var priorities: [1]u8 = .{0xa5};
    var wanted: [1]u8 = .{0xa5};
    const buffers: Buffers = .{ .priorities = &priorities, .wanted = &wanted };
    try std.testing.expectError(
        error.FilePriorityCountMismatch,
        build(torrent, &.{}, false, buffers),
    );
    try std.testing.expectError(error.InvalidFilePriority, build(torrent, &.{8}, false, buffers));
    try std.testing.expectError(error.BufferTooSmall, build(torrent, &.{4}, false, .{
        .priorities = &.{},
        .wanted = &wanted,
    }));
    try std.testing.expectError(error.BufferTooSmall, counters(torrent, &.{4}, &.{}));
    try std.testing.expectError(error.InvalidBitfield, counters(torrent, &.{4}, &.{0x81}));
    try std.testing.expectError(
        error.InvalidPieceIndex,
        selected_bytes_in_piece(torrent, &.{4}, 1),
    );
    var malformed = torrent;
    malformed.files = &.{};
    try std.testing.expectError(error.TooManyFiles, build(malformed, &.{}, false, buffers));
    var many: [65]metainfo.File = @splat(test_file(0));
    malformed.files = &many;
    try std.testing.expectError(error.InvalidMetadata, build(malformed, &.{4}, false, buffers));
    malformed = torrent;
    malformed.length_bytes += 1;
    try std.testing.expectError(error.InvalidMetadata, build(malformed, &.{4}, false, buffers));
    malformed = torrent;
    malformed.aligned_length_bytes = std.math.maxInt(u64);
    try std.testing.expectError(error.InvalidMetadata, build(malformed, &.{4}, false, buffers));
    malformed = torrent;
    malformed.piece_length_bytes = @as(u64, 1) << 63;
    try std.testing.expectError(error.PieceTooLarge, build(malformed, &.{4}, false, buffers));
    files[0].pieces_root = .{ .start = 0, .end = 33 };
    try std.testing.expectError(error.InvalidPiecesRoot, build(torrent, &.{4}, false, buffers));
    files[0].pieces_root = .{ .start = 0, .end = 32 };
    files[0].piece_start = 1;
    try std.testing.expectError(error.InvalidMetadata, build(torrent, &.{4}, false, buffers));
    files[0].piece_start = 0;
    files[0].length_bytes = std.math.maxInt(u64);
    try std.testing.expectError(error.TooManyPieces, build(torrent, &.{4}, false, buffers));
    try std.testing.expectEqual(@as(u8, 0xa5), priorities[0]);
    try std.testing.expectEqual(@as(u8, 0xa5), wanted[0]);
}

test "v2 file policy: aliases cannot overwrite roots vectors file geometry or path spans" {
    var source: [32]u8 = @splat(0);
    var files = [_]metainfo.File{ test_file(3), test_file(3) };
    var torrent = test_torrent(&source, &files, 16384);
    var vector: [2]u8 = .{ 4, 4 };
    var priorities: [2]u8 = @splat(0xa5);
    var wanted: [1]u8 = .{0xa5};
    try std.testing.expectError(error.BufferOverlap, build(torrent, &vector, false, .{
        .priorities = &vector,
        .wanted = &wanted,
    }));
    try std.testing.expectError(error.BufferOverlap, build(torrent, &vector, false, .{
        .priorities = source[0..2],
        .wanted = &wanted,
    }));
    try std.testing.expectError(error.BufferOverlap, build(torrent, &vector, false, .{
        .priorities = std.mem.sliceAsBytes(&files)[0..2],
        .wanted = &wanted,
    }));
    try std.testing.expectError(error.BufferOverlap, build(torrent, &vector, false, .{
        .priorities = &priorities,
        .wanted = priorities[1..2],
    }));
    var paths: [1]@import("../bencode.zig").Span = .{.{}};
    torrent.path_components = &paths;
    try std.testing.expectError(error.BufferOverlap, build(torrent, &vector, false, .{
        .priorities = std.mem.sliceAsBytes(&paths)[0..2],
        .wanted = &wanted,
    }));
    try std.testing.expectEqualSlices(u8, &.{ 4, 4 }, &vector);
    try std.testing.expectEqualSlices(u8, &.{ 0xa5, 0xa5 }, &priorities);
    try std.testing.expectEqual(@as(u8, 0xa5), wanted[0]);
    try std.testing.expect(std.mem.allEqual(u8, &source, 0));
    try std.testing.expectEqual(@as(u64, 3), files[0].length_bytes);
}

const Capacity = struct {
    priorities: [pieces_max]u8,
    wanted: [bitmap_bytes_max]u8,
    verified: [bitmap_bytes_max]u8,
};

test "v2 file policy: every piece and bit63 remain bounded at native capacity" {
    const workspace = try std.testing.allocator.create(Capacity);
    defer std.testing.allocator.destroy(workspace);
    const source: [32]u8 = @splat(0);
    var files: [64]metainfo.File = @splat(test_file(0));
    files[63] = test_file(@as(u64, pieces_max) * 16384);
    var torrent = test_torrent(&source, &files, 16384);
    var vector: [64]u8 = @splat(0);
    vector[63] = 4;
    const plan = try build(torrent, &vector, true, .{
        .priorities = &workspace.priorities,
        .wanted = &workspace.wanted,
    });
    try std.testing.expectEqual(@as(u64, 1) << 63, plan.selected_files);
    try std.testing.expectEqual(@as(u32, pieces_max), plan.target_pieces);
    try std.testing.expectEqual(@as(u8, 7), plan.priorities[0]);
    try std.testing.expectEqual(@as(u8, 7), plan.priorities[pieces_max - 1]);
    try std.testing.expect(std.mem.allEqual(u8, plan.priorities[1 .. pieces_max - 1], 4));
    try std.testing.expect(std.mem.allEqual(u8, plan.wanted, 0xff));
    @memset(&workspace.verified, 0xff);
    const counts = try counters(torrent, &vector, &workspace.verified);
    try std.testing.expectEqual(@as(u64, pieces_max) * 16384, counts.verified_bytes);
    try std.testing.expectEqual(@as(u32, pieces_max), counts.verified_pieces);
    try std.testing.expectEqual(
        @as(u64, 16384),
        try selected_bytes_in_piece(torrent, &vector, pieces_max - 1),
    );
    files[63].length_bytes += 1;
    files[63].piece_count += 1;
    torrent.piece_count += 1;
    torrent.length_bytes += 1;
    torrent.aligned_length_bytes += 16384;
    try std.testing.expectError(error.TooManyPieces, build(torrent, &vector, false, .{
        .priorities = &workspace.priorities,
        .wanted = &workspace.wanted,
    }));
}

test "v2 file policy: bounded byte model agrees for 256 seeded file policies and fuzz inputs" {
    try std.testing.fuzz({}, fuzz_model, .{});
    var random = std.Random.Xoshiro256.init(0x52f1_1e50_113a_cafe);
    var input: [1024]u8 = undefined;
    for (0..256) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_model({}, &smith);
    }
}

fn fuzz_model(_: void, smith: *std.testing.Smith) !void {
    const count = 1 + smith.index(8);
    const source: [32]u8 = @splat(0);
    var files: [8]metainfo.File = undefined;
    var vector: [8]u8 = undefined;
    for (files[0..count], vector[0..count]) |*file, *priority| {
        file.* = test_file(smith.index(32769));
        priority.* = @intCast(smith.index(8));
    }
    const torrent = test_torrent(&source, files[0..count], 16384);
    var actual: [32]u8 = undefined;
    var expected: [32]u8 = @splat(0);
    var wanted: [4]u8 = undefined;
    var verified: [4]u8 = @splat(0);
    for (0..torrent.piece_count) |index| if (smith.value(bool)) {
        mark(&verified, index);
    };
    const first_last = smith.value(bool);
    const plan = try build(torrent, vector[0..count], first_last, .{
        .priorities = &actual,
        .wanted = &wanted,
    });
    var model: Counters = .{};
    var base: usize = 0;
    for (files[0..count], vector[0..count]) |file, priority| {
        if (priority != 0 and file.length_bytes != 0) {
            for (0..@intCast(file.length_bytes)) |byte| {
                const index = base + byte / 16384;
                expected[index] = priority;
                model.target_bytes += 1;
                model.verified_bytes += @intFromBool(has(&verified, index));
            }
            if (first_last) {
                expected[base] = 7;
                expected[base + (file.length_bytes - 1) / 16384] = 7;
            }
        }
        base += @intCast(file.length_bytes / 16384 + @intFromBool(file.length_bytes % 16384 != 0));
    }
    for (0..torrent.piece_count) |index| {
        if (expected[index] == 0) continue;
        model.target_pieces += 1;
        model.verified_pieces += @intFromBool(has(&verified, index));
        try std.testing.expect(has(plan.wanted, index));
    }
    const before = verified;
    try std.testing.expectEqualSlices(u8, expected[0..torrent.piece_count], plan.priorities);
    try std.testing.expectEqual(model, try counters(torrent, vector[0..count], &verified));
    try std.testing.expectEqualSlices(u8, &before, &verified);
}

test "v2 file policy: hostile scalar geometry is fuzzed before output publication" {
    try std.testing.fuzz({}, fuzz_hostile, .{});
}

fn fuzz_hostile(_: void, smith: *std.testing.Smith) !void {
    const source: [32]u8 = @splat(0);
    var files = [_]metainfo.File{ test_file(3), test_file(16385) };
    var torrent = test_torrent(&source, &files, 16384);
    var vector: [2]u8 = .{ 4, 7 };
    switch (smith.index(8)) {
        0 => torrent.piece_count = smith.value(u32),
        1 => torrent.length_bytes = smith.value(u64),
        2 => torrent.aligned_length_bytes = smith.value(u64),
        3 => torrent.piece_length_bytes = smith.value(u64),
        4 => files[0].length_bytes = smith.value(u64),
        5 => files[1].piece_start = smith.value(u32),
        6 => files[0].pieces_root = .{ .start = smith.value(u32), .end = smith.value(u32) },
        7 => vector[smith.index(vector.len)] = smith.value(u8),
        else => return error.InvalidFuzzInput,
    }
    var priorities: [3]u8 = @splat(0xa5);
    var wanted: [1]u8 = .{0xa5};
    const result = build(torrent, &vector, smith.value(bool), .{
        .priorities = &priorities,
        .wanted = &wanted,
    }) catch {
        try std.testing.expect(std.mem.allEqual(u8, &priorities, 0xa5));
        try std.testing.expectEqual(@as(u8, 0xa5), wanted[0]);
        return;
    };
    try std.testing.expect(result.target_bytes <= torrent.length_bytes);
    try std.testing.expect(result.target_pieces <= torrent.piece_count);
}

test "v2 file policy: source and path table capacities reject without touching caller output" {
    const oversized_source = try std.testing.allocator.alloc(
        u8,
        metainfo.source_bytes_scaled_max + 1,
    );
    defer std.testing.allocator.free(oversized_source);
    const Oversized = struct {
        var paths: [metainfo.path_components_max + 1]@import("../bencode.zig").Span = undefined;
    };
    const source: [32]u8 = @splat(0);
    var files = [_]metainfo.File{test_file(3)};
    var torrent = test_torrent(&source, &files, 16384);
    var priorities: [1]u8 = .{0xa5};
    var wanted: [1]u8 = .{0xa5};
    const output: Buffers = .{ .priorities = &priorities, .wanted = &wanted };
    torrent.source = oversized_source;
    try std.testing.expectError(error.SourceTooLarge, build(torrent, &.{4}, false, output));
    torrent.source = &source;
    torrent.path_components = &Oversized.paths;
    try std.testing.expectError(error.InvalidMetadata, build(torrent, &.{4}, false, output));
    torrent.path_components = &.{};
    files[0].length_bytes = 0;
    files[0].piece_count = 0;
    try std.testing.expectError(error.InvalidPiecesRoot, build(torrent, &.{4}, false, output));
    try std.testing.expectEqual(@as(u8, 0xa5), priorities[0]);
    try std.testing.expectEqual(@as(u8, 0xa5), wanted[0]);
}
