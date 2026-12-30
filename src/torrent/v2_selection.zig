const std = @import("std");
const metainfo = @import("metainfo_v2.zig");
const selection = @import("selection.zig");
const layout = @import("v2_layout.zig");
const merkle = @import("merkle.zig");

pub const Plan = struct {
    files: u64,
    length_bytes: u64,
    piece_count: u32,

    pub fn init(torrent: metainfo.Torrent, files: selection.Files) !Plan {
        return init_with_limit(torrent, files, layout.piece_bytes_max);
    }

    pub fn init_native(torrent: metainfo.Torrent, files: selection.Files) !Plan {
        return init_with_limit(torrent, files, layout.native_piece_bytes_max);
    }

    fn init_with_limit(torrent: metainfo.Torrent, files: selection.Files, limit: u32) !Plan {
        try validate(torrent, limit);
        const bits = try selected_bits(torrent, files);
        try validate_mask(torrent.files.len, bits);
        var result: Plan = .{ .files = bits, .length_bytes = 0, .piece_count = 0 };
        for (torrent.files, 0..) |file, index| {
            if (!selection.mask_selects(bits, index)) continue;
            result.length_bytes = std.math.add(u64, result.length_bytes, file.length_bytes) catch
                return error.Overflow;
            result.piece_count = std.math.add(u32, result.piece_count, file.piece_count) catch
                return error.Overflow;
        }
        return result;
    }
};

fn selected_bits(torrent: metainfo.Torrent, files: selection.Files) !u64 {
    if (!files.explicit) return all_files(torrent.files.len);
    if (torrent.files.len > selection.files_max) {
        if (files.bits != selection.all_selected) return error.TooManyFiles;
        return selection.all_selected;
    }
    if (files.v1_indices) if (torrent.hybrid) |hybrid|
        return map_v1_indices(torrent, hybrid.files_count, files.bits);
    return files.bits;
}

fn map_v1_indices(torrent: metainfo.Torrent, count: u32, bits: u64) !u64 {
    if (count == 0 or count < torrent.files.len) return error.InvalidMetadata;
    if (count > @import("hybrid.zig").legacy_entries_max(torrent.files.len))
        return error.TooManyFiles;
    if (count < selection.files_max and bits & ~all_files(count) != 0)
        return error.InvalidFileIndex;
    var selected: u64 = 0;
    var previous: ?u32 = null;
    for (torrent.files, 0..) |file, index| {
        const original = file.v1_index orelse return error.InvalidMetadata;
        if (original >= count) return error.InvalidMetadata;
        if (previous) |before| {
            if (original <= before) return error.InvalidMetadata;
        } else if (original != 0) return error.InvalidMetadata;
        previous = original;
        if (original < selection.files_max and
            bits & (@as(u64, 1) << @as(u6, @intCast(original))) != 0)
            selected |= @as(u64, 1) << @as(u6, @intCast(index));
    }
    return selected;
}

pub fn real_words(torrent: metainfo.Torrent, files: selection.FileSet, output: []u64) ![]const u64 {
    const count = selection.word_count(torrent.files.len);
    if (torrent.files.len == 0 or torrent.files.len > metainfo.files_scaled_max)
        return error.TooManyFiles;
    if (output.len < count) return error.BufferTooSmall;
    const words = output[0..count];
    if (!files.explicit) return all_words(torrent.files.len, words);
    const hybrid = torrent.hybrid orelse return selection.expand_words(torrent.files.len, .{
        .words = files.words,
        .explicit = true,
    }, words);
    if (!files.v1_indices) return selection.expand_words(torrent.files.len, files, words);
    return map_v1_words(torrent, hybrid.files_count, files.words, words);
}

fn all_words(file_count: usize, words: []u64) []const u64 {
    @memset(words, selection.all_selected);
    const remainder = file_count % 64;
    if (remainder != 0) words[words.len - 1] = (@as(u64, 1) << @intCast(remainder)) - 1;
    return words;
}

fn map_v1_words(
    torrent: metainfo.Torrent,
    count: u32,
    legacy: []const u64,
    words: []u64,
) ![]const u64 {
    if (count == 0 or count < torrent.files.len) return error.InvalidMetadata;
    if (count > @import("hybrid.zig").legacy_entries_max(torrent.files.len))
        return error.TooManyFiles;
    if (legacy.len > selection.word_count(count)) return error.InvalidFileIndex;
    if (legacy.len == selection.word_count(count) and count % 64 != 0 and
        legacy[legacy.len - 1] >> @intCast(count % 64) != 0) return error.InvalidFileIndex;
    @memset(words, 0);
    var previous: ?u32 = null;
    for (torrent.files, 0..) |file, index| {
        const original = file.v1_index orelse return error.InvalidMetadata;
        if (original >= count) return error.InvalidMetadata;
        if (previous) |before| {
            if (original <= before) return error.InvalidMetadata;
        } else if (original != 0) return error.InvalidMetadata;
        previous = original;
        if (original / 64 >= legacy.len) continue;
        if (legacy[original / 64] & (@as(u64, 1) << @intCast(original % 64)) == 0) continue;
        words[index / 64] |= @as(u64, 1) << @intCast(index % 64);
    }
    return words;
}

pub fn whole_pieces(torrent: metainfo.Torrent, words: []const u64, output: []u8) ![]u8 {
    if (words.len < selection.word_count(torrent.files.len)) return error.BufferTooSmall;
    const bits = try selection.every_piece(torrent.piece_count, output);
    for (torrent.files, 0..) |file, file_index| {
        if (selection.word_selects(words, file_index)) continue;
        const end = std.math.add(u32, file.piece_start, file.piece_count) catch
            return error.InvalidMetadata;
        if (end > torrent.piece_count) return error.InvalidMetadata;
        for (file.piece_start..end) |index| selection.clear_piece(bits, index);
    }
    return bits;
}

pub fn piece_wanted(torrent: metainfo.Torrent, index: u32, files: u64) !bool {
    return piece_wanted_with_limit(torrent, index, files, layout.piece_bytes_max);
}

pub fn piece_wanted_native(torrent: metainfo.Torrent, index: u32, files: u64) !bool {
    return piece_wanted_with_limit(torrent, index, files, layout.native_piece_bytes_max);
}

pub fn validate_native(torrent: metainfo.Torrent, files: u64) !void {
    try validate(torrent, layout.native_piece_bytes_max);
    try validate_mask(torrent.files.len, files);
}

pub fn piece_wanted_validated(torrent: metainfo.Torrent, index: u32, files: u64) !bool {
    try validate_mask(torrent.files.len, files);
    if (index >= torrent.piece_count) return error.InvalidPieceIndex;
    var low: usize = 0;
    var high = torrent.files.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const file = torrent.files[middle];
        if (file.piece_start + file.piece_count <= index) low = middle + 1 else high = middle;
    }
    return selection.mask_selects(files, low);
}

fn piece_wanted_with_limit(torrent: metainfo.Torrent, index: u32, files: u64, limit: u32) !bool {
    try validate(torrent, limit);
    return piece_wanted_validated(torrent, index, files);
}

fn validate(torrent: metainfo.Torrent, limit: u32) !void {
    if (torrent.files.len == 0 or torrent.files.len > metainfo.files_scaled_max)
        return error.TooManyFiles;
    if (torrent.source.len > metainfo.source_bytes_scaled_max) return error.SourceTooLarge;
    _ = try merkle.piece_height(torrent.piece_length_bytes);
    if (torrent.piece_length_bytes > limit) return error.PieceTooLarge;
    var count: u64 = 0;
    var total: u64 = 0;
    for (torrent.files) |file| {
        const expected = file.length_bytes / torrent.piece_length_bytes +
            @intFromBool(file.length_bytes % torrent.piece_length_bytes != 0);
        if (expected > metainfo.pieces_max - count) return error.TooManyPieces;
        if (file.piece_start != count or file.piece_count != expected)
            return error.InvalidMetadata;
        if (file.length_bytes == 0) {
            if (file.pieces_root != null) return error.InvalidPiecesRoot;
        } else {
            const span = file.pieces_root orelse return error.InvalidPiecesRoot;
            if (span.start > span.end or span.end > torrent.source.len)
                return error.InvalidPiecesRoot;
            if (span.end - span.start != 32) return error.InvalidPiecesRoot;
        }
        count += expected;
        total = std.math.add(u64, total, file.length_bytes) catch return error.Overflow;
    }
    const aligned = try std.math.mul(u64, count, torrent.piece_length_bytes);
    if (torrent.piece_count != count or torrent.length_bytes != total or
        torrent.aligned_length_bytes != aligned) return error.InvalidMetadata;
}

fn all_files(count: usize) u64 {
    if (count >= selection.files_max) return selection.all_selected;
    return (@as(u64, 1) << @as(u6, @intCast(count))) - 1;
}

fn validate_mask(count: usize, files: u64) !void {
    if (count > selection.files_max and files != selection.all_selected)
        return error.TooManyFiles;
    if (files & ~all_files(count) != 0) return error.InvalidFileIndex;
}

fn test_torrent(files: []const metainfo.File, length: u64, count: u32) metainfo.Torrent {
    const source: *const [64]u8 = &@splat(0);
    return .{
        .source = source,
        .files = files,
        .path_components = &.{},
        .info = .{},
        .name = .{},
        .announce = .{},
        .info_hash = @splat(0),
        .piece_length_bytes = 32768,
        .length_bytes = length,
        .aligned_length_bytes = @as(u64, count) * 32768,
        .piece_count = count,
        .private_torrent = false,
    };
}

fn test_files() [3]metainfo.File {
    return .{
        .{
            .length_bytes = 32769,
            .piece_start = 0,
            .piece_count = 2,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
        },
        .{
            .length_bytes = 0,
            .piece_start = 2,
            .piece_count = 0,
            .path_components_start = 1,
            .path_components_count = 1,
            .pieces_root = null,
        },
        .{
            .length_bytes = 1,
            .piece_start = 2,
            .piece_count = 1,
            .path_components_start = 2,
            .path_components_count = 1,
            .pieces_root = .{ .start = 32, .end = 64 },
        },
    };
}

test "v2 selection: native geometry preserves masks without opening portable admission" {
    var files = test_files();
    files[0].length_bytes = 4 * 1024 * 1024 + 1;
    var torrent = test_torrent(&files, files[0].length_bytes + 1, 3);
    torrent.piece_length_bytes = 4 * 1024 * 1024;
    torrent.aligned_length_bytes = 3 * torrent.piece_length_bytes;
    try std.testing.expectError(error.PieceTooLarge, Plan.init(torrent, .{}));
    const plan = try Plan.init_native(torrent, .{ .bits = 4, .explicit = true });
    try std.testing.expectEqualDeep(Plan{
        .files = 4,
        .length_bytes = 1,
        .piece_count = 1,
    }, plan);
    try std.testing.expect(!try piece_wanted_native(torrent, 0, plan.files));
    try std.testing.expect(!try piece_wanted_native(torrent, 1, plan.files));
    try std.testing.expect(try piece_wanted_native(torrent, 2, plan.files));
    try std.testing.expectError(
        error.InvalidPieceIndex,
        piece_wanted_native(torrent, 3, plan.files),
    );
    try std.testing.expectError(
        error.InvalidFileIndex,
        Plan.init_native(torrent, .{ .bits = 8, .explicit = true }),
    );
    torrent.piece_length_bytes = 128 * 1024 * 1024;
    try std.testing.expectError(error.PieceTooLarge, Plan.init_native(torrent, .{}));
}

test "v2 selection: raw info geometry permits absent layers and real file order for hybrids" {
    const files = test_files();
    var torrent = test_torrent(&files, 32770, 3);
    torrent.hybrid = .{ .info_hash = @splat(0), .pieces = .{}, .length_bytes = 65537 };
    try std.testing.expectEqualDeep(
        Plan{ .files = 7, .length_bytes = 32770, .piece_count = 3 },
        try Plan.init(torrent, .{}),
    );
    try std.testing.expectEqualDeep(
        Plan{ .files = 4, .length_bytes = 1, .piece_count = 1 },
        try Plan.init(torrent, .{ .bits = 4, .explicit = true }),
    );
    try std.testing.expect(!try piece_wanted(torrent, 0, 4));
    try std.testing.expect(!try piece_wanted(torrent, 1, 4));
    try std.testing.expect(try piece_wanted(torrent, 2, 4));
    try std.testing.expectEqualDeep(
        Plan{ .files = 2, .length_bytes = 0, .piece_count = 0 },
        try Plan.init(torrent, .{ .bits = 2, .explicit = true }),
    );
    try std.testing.expectEqualDeep(
        Plan{ .files = 0, .length_bytes = 0, .piece_count = 0 },
        try Plan.init(torrent, .{ .explicit = true }),
    );
    try std.testing.expectEqual(@as(u64, 7), (try Plan.init(torrent, .{ .bits = 8 })).files);
    try std.testing.expectError(
        error.InvalidFileIndex,
        Plan.init(torrent, .{ .bits = 8, .explicit = true }),
    );
    try std.testing.expectError(error.InvalidFileIndex, piece_wanted(torrent, 0, 8));
    try std.testing.expectError(error.InvalidPieceIndex, piece_wanted(torrent, 3, 7));
}

test "v2 selection: sixty four empty files allow exact high bit and bounded zero selection" {
    var file = test_files()[1];
    file.piece_start = 0;
    var files: [65]metainfo.File = @splat(file);
    var torrent = test_torrent(files[0..64], 0, 0);
    try std.testing.expectEqual(std.math.maxInt(u64), (try Plan.init(torrent, .{})).files);
    const high: u64 = @as(u64, 1) << 63;
    try std.testing.expectEqual(high, (try Plan.init(torrent, .{
        .bits = high,
        .explicit = true,
    })).files);
    torrent.files = &files;
    try std.testing.expectEqual(selection.all_selected, (try Plan.init(torrent, .{})).files);
    try std.testing.expectError(
        error.TooManyFiles,
        Plan.init(torrent, .{ .bits = 1, .explicit = true }),
    );
    try std.testing.expectError(error.TooManyFiles, piece_wanted(torrent, 0, 0));
}

test "v2 selection: malformed starts totals roots sizes and exhaustion fail without overflow" {
    var files = test_files();
    var torrent = test_torrent(&files, 32770, 3);
    files[2].piece_start = 1;
    try std.testing.expectError(error.InvalidMetadata, Plan.init(torrent, .{}));
    files = test_files();
    files[0].length_bytes = std.math.maxInt(u64);
    try std.testing.expectError(error.TooManyPieces, Plan.init(torrent, .{}));
    files = test_files();
    torrent.aligned_length_bytes += 1;
    try std.testing.expectError(error.InvalidMetadata, Plan.init(torrent, .{}));
    torrent = test_torrent(&files, 32770, 3);
    torrent.length_bytes += 1;
    try std.testing.expectError(error.InvalidMetadata, Plan.init(torrent, .{}));
    torrent = test_torrent(&files, 32770, 3);
    files[0].pieces_root = .{ .start = 64, .end = 96 };
    try std.testing.expectError(error.InvalidPiecesRoot, Plan.init(torrent, .{}));
    files = test_files();
    torrent.piece_length_bytes = 0;
    try std.testing.expectError(error.InvalidPieceLength, Plan.init(torrent, .{}));
    torrent.piece_length_bytes = 2 * 1024 * 1024;
    try std.testing.expectError(error.PieceTooLarge, Plan.init(torrent, .{}));
}

test "v2 selection: fuzz bounded geometry and masks never invent verified or selected pieces" {
    try std.testing.fuzz({}, fuzz_plan, .{});
}

fn fuzz_plan(_: void, smith: *std.testing.Smith) !void {
    var files = test_files();
    var torrent = test_torrent(&files, 32770, 3);
    if (smith.value(bool)) files[smith.index(files.len)].piece_start = smith.value(u32);
    if (smith.value(bool)) torrent.length_bytes = smith.value(u64);
    if (smith.value(bool)) {
        files[0].v1_index = 0;
        files[1].v1_index = 2;
        files[2].v1_index = 3;
        torrent.hybrid = .{
            .info_hash = @splat(0),
            .pieces = .{},
            .length_bytes = 65537,
            .files_count = smith.value(u8),
        };
        if (smith.value(bool)) files[smith.index(files.len)].v1_index = smith.value(u32);
    }
    const requested: selection.Files = .{
        .bits = smith.value(u64),
        .explicit = smith.value(bool),
        .v1_indices = smith.value(bool),
    };
    const plan = Plan.init(torrent, requested) catch return;
    var length: u64 = 0;
    var count: u32 = 0;
    for (files, 0..) |file, index| {
        if (plan.files & (@as(u64, 1) << @intCast(index)) == 0) continue;
        length += file.length_bytes;
        count += file.piece_count;
    }
    try std.testing.expectEqual(length, plan.length_bytes);
    try std.testing.expectEqual(count, plan.piece_count);
    var wanted: u32 = 0;
    for (0..torrent.piece_count) |index| {
        wanted += @intFromBool(try piece_wanted(torrent, @intCast(index), plan.files));
    }
    try std.testing.expectEqual(count, wanted);
}

test "v2 selection: BTIH indices include padding and map real and empty hybrid files" {
    var files = test_files();
    std.mem.swap(metainfo.File, &files[1], &files[2]);
    files[1].piece_start = 2;
    files[2].piece_start = 3;
    files[0].v1_index = 0;
    files[1].v1_index = 2;
    files[2].v1_index = 3;
    var torrent = test_torrent(&files, 32770, 3);
    torrent.hybrid = .{
        .info_hash = @splat(0),
        .pieces = .{},
        .length_bytes = 65537,
        .files_count = 4,
    };
    const cases = [_]struct { original: u64, real: u64, bytes: u64, pieces: u32 }{
        .{ .original = 1, .real = 1, .bytes = 32769, .pieces = 2 },
        .{ .original = 2, .real = 0, .bytes = 0, .pieces = 0 },
        .{ .original = 4, .real = 2, .bytes = 1, .pieces = 1 },
        .{ .original = 8, .real = 4, .bytes = 0, .pieces = 0 },
        .{ .original = 15, .real = 7, .bytes = 32770, .pieces = 3 },
    };
    for (cases) |case| try std.testing.expectEqualDeep(Plan{
        .files = case.real,
        .length_bytes = case.bytes,
        .piece_count = case.pieces,
    }, try Plan.init(torrent, .{
        .bits = case.original,
        .explicit = true,
        .v1_indices = true,
    }));
    try std.testing.expectError(error.InvalidFileIndex, Plan.init(torrent, .{
        .bits = 16,
        .explicit = true,
        .v1_indices = true,
    }));
    const direct = try Plan.init(torrent, .{ .bits = 2, .explicit = true });
    try std.testing.expectEqualDeep(
        Plan{ .files = 2, .length_bytes = 1, .piece_count = 1 },
        direct,
    );
}

test "v2 selection: hybrid descriptors need v1 mapping only when explicit v1 indices are used" {
    var files = test_files();
    var torrent = test_torrent(&files, 32770, 3);
    torrent.hybrid = .{ .info_hash = @splat(0), .pieces = .{}, .length_bytes = 65537 };
    const request: selection.Files = .{ .bits = 1, .explicit = true, .v1_indices = true };
    try std.testing.expectError(error.InvalidMetadata, Plan.init(torrent, request));
    try std.testing.expectEqual(@as(u64, 7), (try Plan.init(torrent, .{})).files);
    try std.testing.expectEqual(@as(u64, 1), (try Plan.init(torrent, .{
        .bits = 1,
        .explicit = true,
    })).files);
    torrent.hybrid.?.files_count = 4;
    try std.testing.expectError(error.InvalidMetadata, Plan.init(torrent, request));
    files[0].v1_index = 0;
    files[1].v1_index = 2;
    files[2].v1_index = 3;
    _ = try Plan.init(torrent, request);
    files[2].v1_index = 2;
    try std.testing.expectError(error.InvalidMetadata, Plan.init(torrent, request));
    files[2].v1_index = 4;
    try std.testing.expectError(error.InvalidMetadata, Plan.init(torrent, request));
}

test "v2 selection: hybrid word sets map v1 indices past sixty four to real files" {
    const allocator = std.testing.allocator;
    const count = 100;
    const files = try allocator.alloc(metainfo.File, count);
    defer allocator.free(files);
    for (files, 0..) |*file, index| file.* = .{
        .length_bytes = 1,
        .piece_start = @intCast(index),
        .piece_count = 1,
        .path_components_start = 0,
        .path_components_count = 1,
        .pieces_root = .{ .start = 0, .end = 32 },
        .v1_index = @intCast(index * 2),
    };
    var torrent = test_torrent(files, count, count);
    torrent.hybrid = .{
        .info_hash = @splat(0),
        .pieces = .{},
        .length_bytes = count * 32768,
        .files_count = 2 * count,
    };
    var legacy: [4]u64 = @splat(0);
    legacy[2] = 1 << 2;
    legacy[3] = 1 << 4;
    legacy[0] = 1 | 2;
    var output: [2]u64 = undefined;
    const real = try real_words(torrent, .{
        .words = &legacy,
        .explicit = true,
        .v1_indices = true,
    }, &output);
    try std.testing.expectEqualSlices(u64, &.{ 1, (1 << 1) | (1 << 34) }, real);
    const direct_set: selection.FileSet = .{ .words = &.{ 0, 1 << 35 }, .explicit = true };
    const direct = try real_words(torrent, direct_set, &output);
    try std.testing.expectEqualSlices(u64, &.{ 0, 1 << 35 }, direct);
    const all = try real_words(torrent, .{}, &output);
    try std.testing.expectEqualSlices(u64, &.{ std.math.maxInt(u64), (1 << 36) - 1 }, all);
    var excessive: [4]u64 = @splat(0);
    excessive[3] = 1 << 8;
    try std.testing.expectError(error.InvalidFileIndex, real_words(torrent, .{
        .words = &excessive,
        .explicit = true,
        .v1_indices = true,
    }, &output));
    try std.testing.expectError(error.BufferTooSmall, real_words(torrent, .{}, output[0..1]));
}

test "v2 selection: v1 catalogues above sixty four entries safely accept all supported bits" {
    var files: [64]metainfo.File = undefined;
    for (&files, 0..) |*file, index| file.* = .{
        .length_bytes = 1,
        .piece_start = @intCast(index),
        .piece_count = 1,
        .path_components_start = 0,
        .path_components_count = 1,
        .pieces_root = .{ .start = 0, .end = 32 },
        .v1_index = @intCast(index * 2),
    };
    var torrent = test_torrent(&files, 64, 64);
    torrent.hybrid = .{
        .info_hash = @splat(0),
        .pieces = .{},
        .length_bytes = 64 * 32768,
        .files_count = 128,
    };
    const plan = try Plan.init(torrent, .{
        .bits = std.math.maxInt(u64),
        .explicit = true,
        .v1_indices = true,
    });
    try std.testing.expectEqualDeep(Plan{
        .files = 0xffffffff,
        .length_bytes = 32,
        .piece_count = 32,
    }, plan);
}
