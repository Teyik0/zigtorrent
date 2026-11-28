const std = @import("std");
const metainfo = @import("metainfo.zig");
const selection = @import("selection.zig");

pub const files_max = 64;
pub const files_scaled_max = selection.files_scaled_max;
pub const pieces_max = 65536;
pub const bitmap_bytes_max = pieces_max / 8;
pub const Counters = struct {
    target_bytes: u64 = 0,
    verified_bytes: u64 = 0,
    target_pieces: u32 = 0,
    verified_pieces: u32 = 0,
};
pub const Buffers = struct { priorities: []u8, wanted: []u8 };
pub const Plan = struct {
    priorities: []const u8,
    wanted: []const u8,
    selected_files: u64,
    target_bytes: u64,
    target_pieces: u32,
};

pub fn file_mask(file_count: usize) u64 {
    if (file_count >= files_max) return std.math.maxInt(u64);
    return (@as(u64, 1) << @as(u6, @intCast(file_count))) - 1;
}

pub fn build(
    torrent: metainfo.Torrent,
    priorities: []const u8,
    first_last: bool,
    buffers: Buffers,
) !Plan {
    const selected = try validate(torrent, priorities);
    const piece_count = torrent.piece_count();
    const byte_count = bitmap_length(piece_count);
    if (buffers.priorities.len < piece_count or buffers.wanted.len < byte_count)
        return error.BufferTooSmall;
    try validate_outputs(torrent, priorities, .{
        .priorities = buffers.priorities[0..piece_count],
        .wanted = buffers.wanted[0..byte_count],
    });
    @memset(buffers.priorities[0..piece_count], 0);
    @memset(buffers.wanted[0..byte_count], 0);
    var offset_bytes: u64 = 0;
    var target_bytes: u64 = 0;
    for (torrent.files, priorities) |file, priority| {
        const end_bytes = offset_bytes + file.length_bytes;
        if (priority != 0 and file.length_bytes != 0) {
            const first = offset_bytes / torrent.piece_length_bytes;
            const end = (end_bytes - 1) / torrent.piece_length_bytes + 1;
            target_bytes += file.length_bytes;
            for (@intCast(first)..@intCast(end)) |index| {
                buffers.priorities[index] = @max(buffers.priorities[index], priority);
                mark(buffers.wanted, index);
            }
            if (first_last) {
                buffers.priorities[@intCast(first)] = 7;
                buffers.priorities[@intCast(end - 1)] = 7;
            }
        }
        offset_bytes = end_bytes;
    }
    var target_pieces: u32 = 0;
    for (buffers.wanted[0..byte_count]) |byte| target_pieces += @popCount(byte);
    return .{
        .priorities = buffers.priorities[0..piece_count],
        .wanted = buffers.wanted[0..byte_count],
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
    try validate_verified(torrent.piece_count(), verified);
    var result: Counters = .{};
    var offset_bytes: u64 = 0;
    for (torrent.files, priorities) |file, priority| {
        const end_bytes = offset_bytes + file.length_bytes;
        if (priority != 0 and file.length_bytes != 0) {
            result.target_bytes += file.length_bytes;
            const first = offset_bytes / torrent.piece_length_bytes;
            const end = (end_bytes - 1) / torrent.piece_length_bytes + 1;
            for (@intCast(first)..@intCast(end)) |index| {
                if (!has(verified, index)) continue;
                const piece_first = @as(u64, @intCast(index)) * torrent.piece_length_bytes;
                const piece_end = piece_first + @min(
                    torrent.piece_length_bytes,
                    torrent.length_bytes - piece_first,
                );
                const intersection = @min(end_bytes, piece_end) - @max(offset_bytes, piece_first);
                result.verified_bytes += intersection;
            }
        }
        offset_bytes = end_bytes;
    }
    return count_pieces(torrent, priorities, verified, result);
}

pub fn selected_bytes_in_piece(
    torrent: metainfo.Torrent,
    priorities: []const u8,
    piece_index: u32,
) !u64 {
    _ = try validate(torrent, priorities);
    if (piece_index >= torrent.piece_count()) return error.InvalidPieceIndex;
    const first = @as(u64, piece_index) * torrent.piece_length_bytes;
    const end = first + @min(torrent.piece_length_bytes, torrent.length_bytes - first);
    var offset_bytes: u64 = 0;
    var result: u64 = 0;
    for (torrent.files, priorities) |file, priority| {
        const file_end = offset_bytes + file.length_bytes;
        if (priority != 0 and offset_bytes < end and first < file_end)
            result += @min(end, file_end) - @max(first, offset_bytes);
        offset_bytes = file_end;
    }
    return result;
}

fn count_pieces(
    torrent: metainfo.Torrent,
    priorities: []const u8,
    verified: []const u8,
    initial: Counters,
) Counters {
    var result = initial;
    var file_index: usize = 0;
    var file_first: u64 = 0;
    for (0..torrent.piece_count()) |piece_index| {
        const first = @as(u64, @intCast(piece_index)) * torrent.piece_length_bytes;
        const end = first + @min(torrent.piece_length_bytes, torrent.length_bytes - first);
        while (file_index < torrent.files.len and
            file_first + torrent.files[file_index].length_bytes <= first)
        {
            file_first += torrent.files[file_index].length_bytes;
            file_index += 1;
        }
        var cursor = file_index;
        var offset = file_first;
        while (cursor < torrent.files.len and offset < end) : (cursor += 1) {
            const length = torrent.files[cursor].length_bytes;
            if (length != 0 and priorities[cursor] != 0) {
                result.target_pieces += 1;
                result.verified_pieces += @intFromBool(has(verified, piece_index));
                break;
            }
            offset += length;
        }
    }
    return result;
}

fn validate(torrent: metainfo.Torrent, priorities: []const u8) !u64 {
    try selection.validate_scaled(torrent);
    if (priorities.len != torrent.files.len) return error.FilePriorityCountMismatch;
    var selected: u64 = 0;
    for (priorities, 0..) |priority, index| {
        if (priority > 7) return error.InvalidFilePriority;
        if (priority != 0 and index < files_max)
            selected |= @as(u64, 1) << @as(u6, @intCast(index));
    }
    return selected;
}

pub fn selected_words(
    torrent: metainfo.Torrent,
    priorities: []const u8,
    output: []u64,
) ![]const u64 {
    _ = try validate(torrent, priorities);
    const count = selection.word_count(torrent.files.len);
    if (output.len < count) return error.BufferTooSmall;
    @memset(output[0..count], 0);
    for (priorities, 0..) |priority, index| {
        if (priority != 0) output[index / 64] |= @as(u64, 1) << @as(u6, @intCast(index % 64));
    }
    return output[0..count];
}

fn validate_outputs(torrent: metainfo.Torrent, priorities: []const u8, buffers: Buffers) !void {
    for ([_][]const u8{ torrent.source, std.mem.sliceAsBytes(torrent.files), priorities }) |input| {
        if (overlap(input, buffers.priorities) or overlap(input, buffers.wanted))
            return error.BufferOverlap;
    }
    if (overlap(buffers.priorities, buffers.wanted)) return error.BufferOverlap;
}

fn validate_verified(piece_count: u32, verified: []const u8) !void {
    const length = bitmap_length(piece_count);
    if (verified.len < length) return error.BufferTooSmall;
    if (piece_count % 8 != 0) {
        const unused: u3 = @intCast(8 - piece_count % 8);
        if (verified[length - 1] & ((@as(u8, 1) << unused) - 1) != 0)
            return error.InvalidBitfield;
    }
}

fn bitmap_length(count: u32) usize {
    return count / 8 + @intFromBool(count % 8 != 0);
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

fn mark(bits: []u8, index: usize) void {
    bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
}

fn has(bits: []const u8, index: usize) bool {
    return bits[index / 8] & (@as(u8, 0x80) >> @as(u3, @intCast(index % 8))) != 0;
}

fn test_file(length_bytes: u64) metainfo.File {
    return .{
        .length_bytes = length_bytes,
        .path_components_start = 0,
        .path_components_count = 0,
    };
}

fn test_torrent(
    source: []const u8,
    files: []const metainfo.File,
    piece_bytes: u64,
) metainfo.Torrent {
    var total_bytes: u64 = 0;
    for (files) |file| total_bytes += file.length_bytes;
    const count = total_bytes / piece_bytes + @intFromBool(total_bytes % piece_bytes != 0);
    return .{
        .source = source,
        .files = files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = @intCast(count * 20) },
        .length_bytes = total_bytes,
        .piece_length_bytes = piece_bytes,
        .info_hash = @splat(0),
        .multi_file = true,
    };
}

test "file policy table: shared boundaries use maximum priority and exact selected byte counters" {
    const source: [160]u8 = @splat(0);
    const files = [_]metainfo.File{ test_file(3), test_file(0), test_file(5), test_file(2) };
    const torrent = test_torrent(&source, &files, 4);
    var priorities: [3]u8 = undefined;
    var wanted: [1]u8 = undefined;
    const input = [_]u8{ 7, 7, 0, 4 };
    const plan = try build(torrent, &input, false, .{
        .priorities = &priorities,
        .wanted = &wanted,
    });
    try std.testing.expectEqualSlices(u8, &.{ 7, 0, 4 }, plan.priorities);
    try std.testing.expectEqual(@as(u8, 0xa0), wanted[0]);
    try std.testing.expectEqual(@as(u64, 11), plan.selected_files);
    try std.testing.expectEqual(@as(u64, 5), plan.target_bytes);
    try std.testing.expectEqual(@as(u32, 2), plan.target_pieces);
    const counts = try counters(torrent, &input, &.{0xe0});
    try std.testing.expectEqual(Counters{
        .target_bytes = 5,
        .verified_bytes = 5,
        .target_pieces = 2,
        .verified_pieces = 2,
    }, counts);
    try std.testing.expectEqual(@as(u64, 3), try selected_bytes_in_piece(torrent, &input, 0));
    try std.testing.expectEqual(@as(u64, 0), try selected_bytes_in_piece(torrent, &input, 1));
    try std.testing.expectEqual(@as(u64, 2), try selected_bytes_in_piece(torrent, &input, 2));
    _ = try build(torrent, &.{ 2, 7, 6, 4 }, true, .{
        .priorities = &priorities,
        .wanted = &wanted,
    });
    try std.testing.expectEqualSlices(u8, &.{ 7, 7, 7 }, &priorities);
}

test "file policy table: empty selection and empty files never request a piece" {
    const source: [20]u8 = @splat(0);
    const files = [_]metainfo.File{test_file(0)};
    const torrent = test_torrent(&source, &files, 4);
    var priorities: [1]u8 = .{0xa5};
    var wanted: [1]u8 = .{0xa5};
    for ([_]u8{ 0, 7 }) |priority| {
        const plan = try build(torrent, &.{priority}, true, .{
            .priorities = &priorities,
            .wanted = &wanted,
        });
        try std.testing.expectEqual(@as(usize, 0), plan.priorities.len);
        try std.testing.expectEqual(@as(u32, 0), plan.target_pieces);
        try std.testing.expectEqual(@as(u64, 0), plan.target_bytes);
        try std.testing.expectEqual(Counters{}, try counters(torrent, &.{priority}, &.{}));
    }
    try std.testing.expectEqual(@as(u8, 0xa5), priorities[0]);
    try std.testing.expectEqual(@as(u8, 0xa5), wanted[0]);
}

test "file policy table: hostile counts ranges aliases and overflow reject before output mutation" {
    var source: [160]u8 = @splat(0);
    var files = [_]metainfo.File{ test_file(4), test_file(4) };
    const torrent = test_torrent(&source, &files, 4);
    var priorities: [2]u8 = @splat(0xa5);
    var wanted: [1]u8 = .{0xa5};
    const buffers: Buffers = .{ .priorities = &priorities, .wanted = &wanted };
    try std.testing.expectError(
        error.InvalidFilePriority,
        build(torrent, &.{ 4, 8 }, false, buffers),
    );
    try std.testing.expectError(
        error.FilePriorityCountMismatch,
        build(torrent, &.{4}, false, buffers),
    );
    try std.testing.expectError(error.BufferTooSmall, build(torrent, &.{ 4, 4 }, false, .{
        .priorities = priorities[0..1],
        .wanted = &wanted,
    }));
    try std.testing.expectError(error.BufferOverlap, build(torrent, &.{ 4, 4 }, false, .{
        .priorities = source[0..2],
        .wanted = &wanted,
    }));
    try std.testing.expectError(error.InvalidBitfield, counters(torrent, &.{ 4, 4 }, &.{0xc1}));
    try std.testing.expectError(
        error.InvalidPieceIndex,
        selected_bytes_in_piece(torrent, &.{ 4, 4 }, 2),
    );
    var overflow = torrent;
    files[0].length_bytes = std.math.maxInt(u64);
    files[1].length_bytes = 1;
    overflow.length_bytes = std.math.maxInt(u64);
    overflow.piece_length_bytes = std.math.maxInt(u64);
    overflow.pieces.end = 20;
    try std.testing.expectError(error.Overflow, build(overflow, &.{ 4, 4 }, false, buffers));
    try std.testing.expectEqualSlices(u8, &.{ 0xa5, 0xa5 }, &priorities);
    try std.testing.expectEqual(@as(u8, 0xa5), wanted[0]);
    try std.testing.expect(std.mem.allEqual(u8, &source, 0));
}

const CapacityTest = struct {
    source: [(pieces_max + 1) * 20]u8,
    priorities: [pieces_max]u8,
    wanted: [bitmap_bytes_max]u8,
    verified: [bitmap_bytes_max]u8,
};

test "file policy table: maximum piece and file capacities retain bit63 and exact totals" {
    const workspace = try std.testing.allocator.create(CapacityTest);
    defer std.testing.allocator.destroy(workspace);
    var files: [64]metainfo.File = @splat(test_file(0));
    files[63] = test_file(pieces_max * 4);
    var torrent = test_torrent(&workspace.source, &files, 4);
    var input: [64]u8 = @splat(0);
    input[63] = 7;
    const plan = try build(torrent, &input, false, .{
        .priorities = &workspace.priorities,
        .wanted = &workspace.wanted,
    });
    try std.testing.expectEqual(@as(u64, 1) << 63, plan.selected_files);
    try std.testing.expectEqual(@as(u32, pieces_max), plan.target_pieces);
    try std.testing.expect(std.mem.allEqual(u8, &workspace.priorities, 7));
    try std.testing.expect(std.mem.allEqual(u8, &workspace.wanted, 0xff));
    @memset(&workspace.verified, 0xff);
    const counts = try counters(torrent, &input, &workspace.verified);
    try std.testing.expectEqual(@as(u64, pieces_max * 4), counts.verified_bytes);
    try std.testing.expectEqual(@as(u32, pieces_max), counts.verified_pieces);
    torrent.pieces.end += 20;
    torrent.length_bytes += 4;
    files[63].length_bytes += 4;
    try std.testing.expectError(error.TooManyPieces, build(torrent, &input, false, .{
        .priorities = &workspace.priorities,
        .wanted = &workspace.wanted,
    }));
}

test "file policy table: seeded byte model agrees on boundaries first last and verified counters" {
    try std.testing.fuzz({}, fuzz_table, .{});
    var random = std.Random.Xoshiro256.init(0xf11e_5011_cafe_4100);
    var input: [1024]u8 = undefined;
    for (0..256) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_table({}, &smith);
    }
}

fn fuzz_table(_: void, smith: *std.testing.Smith) !void {
    const file_count = 1 + smith.index(8);
    var files: [8]metainfo.File = undefined;
    var input: [8]u8 = undefined;
    var source: [5120]u8 = undefined;
    for (files[0..file_count], input[0..file_count]) |*file, *priority| {
        file.* = test_file(smith.index(32));
        priority.* = @intCast(smith.index(8));
    }
    const torrent = test_torrent(&source, files[0..file_count], 1 + smith.index(16));
    var actual: [256]u8 = undefined;
    var expected: [256]u8 = @splat(0);
    var wanted: [32]u8 = undefined;
    var verified: [32]u8 = @splat(0);
    for (0..torrent.piece_count()) |index| if (smith.value(bool)) {
        mark(&verified, index);
    };
    const first_last = smith.value(bool);
    const plan = try build(torrent, input[0..file_count], first_last, .{
        .priorities = &actual,
        .wanted = &wanted,
    });
    var model: Counters = .{};
    var offset: usize = 0;
    for (files[0..file_count], input[0..file_count]) |file, priority| {
        if (priority != 0 and file.length_bytes != 0) {
            for (offset..offset + @as(usize, @intCast(file.length_bytes))) |byte| {
                const index = byte / torrent.piece_length_bytes;
                expected[index] = @max(expected[index], priority);
                model.target_bytes += 1;
                model.verified_bytes += @intFromBool(has(&verified, index));
            }
            if (first_last) {
                expected[offset / torrent.piece_length_bytes] = 7;
                expected[(offset + file.length_bytes - 1) / torrent.piece_length_bytes] = 7;
            }
        }
        offset += @intCast(file.length_bytes);
    }
    for (0..torrent.piece_count()) |index| {
        if (expected[index] == 0) continue;
        model.target_pieces += 1;
        model.verified_pieces += @intFromBool(has(&verified, index));
        try std.testing.expect(has(plan.wanted, index));
    }
    try std.testing.expectEqualSlices(u8, expected[0..torrent.piece_count()], plan.priorities);
    try std.testing.expectEqual(model, try counters(torrent, input[0..file_count], &verified));
}

test "file policy table: thousands of file priorities build plans and selected words" {
    const allocator = std.testing.allocator;
    const count = 5000;
    const files = try allocator.alloc(metainfo.File, count);
    defer allocator.free(files);
    @memset(files, test_file(2));
    var source: [2500 * 20]u8 = @splat(0);
    const torrent = test_torrent(&source, files, 4);
    const input = try allocator.alloc(u8, count);
    defer allocator.free(input);
    for (input, 0..) |*priority, index| priority.* = if (index % 3 == 0) 0 else 4;
    var piece_priorities: [2500]u8 = undefined;
    var wanted: [313]u8 = undefined;
    const plan = try build(torrent, input, false, .{
        .priorities = &piece_priorities,
        .wanted = &wanted,
    });
    try std.testing.expectEqual(@as(u64, (count - 1667) * 2), plan.target_bytes);
    var words: [79]u64 = undefined;
    const selected = try selected_words(torrent, input, &words);
    try std.testing.expectEqual(@as(usize, 79), selected.len);
    try std.testing.expect(selected[78] & (@as(u64, 1) << 7) != 0);
    try std.testing.expect(selected[78] >> 8 == 0);
    var piece_mask: [313]u8 = undefined;
    const mask = try selection.piece_mask_words(torrent, selected, &piece_mask);
    try std.testing.expectEqualSlices(u8, plan.wanted, mask);
    try std.testing.expectError(error.BufferTooSmall, selected_words(torrent, input, words[0..78]));
}
