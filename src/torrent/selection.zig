const std = @import("std");
const magnet_module = @import("magnet.zig");
const torrent_module = @import("metainfo.zig");

pub const files_max = 64;
pub const files_scaled_max = 65536;
pub const pieces_max = 65536;
pub const Files = struct { bits: u64 = 0, explicit: bool = false, v1_indices: bool = false };

pub fn from_magnet(magnet: magnet_module.Magnet) !Files {
    var result: Files = .{ .v1_indices = magnet.info_hash_v1 != null };
    for (magnet.parameters) |parameter| {
        if (!std.mem.eql(u8, magnet.text(parameter.key), "so")) continue;
        const source = magnet.text(parameter.value);
        if (source.len == 0) return error.InvalidParameter;
        var segments = std.mem.splitScalar(u8, source, ',');
        while (segments.next()) |segment| result.bits |= try parse_segment(segment);
        result.explicit = true;
    }
    return result;
}

pub const all_selected: u64 = std.math.maxInt(u64);

pub const FileSet = struct {
    words: []const u64 = &.{},
    explicit: bool = false,
    v1_indices: bool = false,
};

pub fn from_magnet_words(magnet: magnet_module.Magnet, output: []u64) !FileSet {
    @memset(output, 0);
    var result: FileSet = .{ .v1_indices = magnet.info_hash_v1 != null };
    var words_len: usize = 0;
    for (magnet.parameters) |parameter| {
        if (!std.mem.eql(u8, magnet.text(parameter.key), "so")) continue;
        const source = magnet.text(parameter.value);
        if (source.len == 0) return error.InvalidParameter;
        var segments = std.mem.splitScalar(u8, source, ',');
        while (segments.next()) |segment| {
            const range = try parse_range(segment, output.len * 64);
            set_range(output, range);
            words_len = @max(words_len, range.last / 64 + 1);
        }
        result.explicit = true;
    }
    result.words = output[0..words_len];
    return result;
}

pub fn validate_words(file_count: usize, words: []const u64) !void {
    if (file_count == 0 or file_count > files_scaled_max) return error.TooManyFiles;
    if (words.len != word_count(file_count)) return error.InvalidFileIndex;
    const remainder = file_count % 64;
    if (remainder == 0) return;
    const valid = (@as(u64, 1) << @intCast(remainder)) - 1;
    if (words[words.len - 1] & ~valid != 0) return error.InvalidFileIndex;
}

pub fn expand_words(file_count: usize, selected: FileSet, output: []u64) ![]const u64 {
    const count = word_count(file_count);
    if (file_count == 0 or file_count > files_scaled_max) return error.TooManyFiles;
    if (output.len < count) return error.BufferTooSmall;
    if (selected.words.len > count) return error.InvalidFileIndex;
    const words = output[0..count];
    @memset(words, 0);
    @memcpy(words[0..selected.words.len], selected.words);
    try validate_words(file_count, words);
    return words;
}

const Range = struct { first: u32, last: u32 };

fn parse_range(source: []const u8, indices_max: usize) !Range {
    var endpoints = std.mem.splitScalar(u8, source, '-');
    const first = try parse_index_bounded(endpoints.next() orelse return error.InvalidParameter);
    const last = if (endpoints.next()) |end| try parse_index_bounded(end) else first;
    if (endpoints.next() != null or first > last) return error.InvalidParameter;
    if (last >= indices_max) return error.InvalidFileIndex;
    return .{ .first = first, .last = last };
}

fn set_range(words: []u64, range: Range) void {
    var index: usize = range.first;
    while (index <= range.last) {
        const offset: u6 = @intCast(index % 64);
        const span = @min(64 - @as(usize, offset), @as(usize, range.last) - index + 1);
        const bits: u64 = if (span == 64) all_selected else (@as(u64, 1) << @intCast(span)) - 1;
        words[index / 64] |= bits << offset;
        index += span;
    }
}

fn parse_index_bounded(source: []const u8) !u32 {
    if (source.len == 0) return error.InvalidParameter;
    for (source) |byte| if (byte < '0' or byte > '9') return error.InvalidParameter;
    return std.fmt.parseInt(u32, source, 10) catch return error.InvalidParameter;
}

pub fn mask_selects(mask: u64, index: usize) bool {
    if (index >= files_max) return mask == all_selected;
    return mask & (@as(u64, 1) << @as(u6, @intCast(index))) != 0;
}

pub fn file_bits(torrent: torrent_module.Torrent, files: Files) !u64 {
    if (torrent.files.len > files_max) {
        try validate_scaled(torrent);
        if (files.explicit and files.bits != all_selected) return error.TooManyFiles;
        return all_selected;
    }
    try validate_torrent(torrent);
    const all = if (torrent.files.len == files_max)
        all_selected
    else
        (@as(u64, 1) << @as(u6, @intCast(torrent.files.len))) - 1;
    if (!files.explicit) return all;
    if (files.bits & ~all != 0) return error.InvalidFileIndex;
    return files.bits;
}

pub fn piece_mask(torrent: torrent_module.Torrent, files: Files, output: []u8) ![]const u8 {
    const selected = try file_bits(torrent, files);
    const count = torrent.piece_count();
    const length = count / 8 + @intFromBool(count % 8 != 0);
    if (output.len < length) return error.BufferTooSmall;
    @memset(output[0..length], 0);
    var offset_bytes: u64 = 0;
    for (torrent.files, 0..) |file, file_index| {
        const end_bytes = offset_bytes + file.length_bytes;
        if (mask_selects(selected, file_index) and file.length_bytes != 0) {
            const first = offset_bytes / torrent.piece_length_bytes;
            const end = (end_bytes - 1) / torrent.piece_length_bytes + 1;
            for (@intCast(first)..@intCast(end)) |index| {
                output[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
            }
        }
        offset_bytes = end_bytes;
    }
    return output[0..length];
}

fn parse_segment(source: []const u8) !u64 {
    var endpoints = std.mem.splitScalar(u8, source, '-');
    const first = try parse_index(endpoints.next() orelse return error.InvalidParameter);
    const last = if (endpoints.next()) |end| try parse_index(end) else first;
    if (endpoints.next() != null or first > last) return error.InvalidParameter;
    var bits: u64 = 0;
    for (first..last + 1) |index| bits |= @as(u64, 1) << @as(u6, @intCast(index));
    return bits;
}

fn parse_index(source: []const u8) !u32 {
    if (source.len == 0) return error.InvalidParameter;
    for (source) |byte| if (byte < '0' or byte > '9') return error.InvalidParameter;
    const index = std.fmt.parseInt(u32, source, 10) catch return error.InvalidParameter;
    if (index >= files_max) return error.InvalidFileIndex;
    return index;
}

fn validate_torrent(torrent: torrent_module.Torrent) !void {
    return validate_torrent_limit(torrent, files_max);
}

pub fn validate_scaled(torrent: torrent_module.Torrent) !void {
    return validate_torrent_limit(torrent, files_scaled_max);
}

pub fn word_count(file_count: usize) usize {
    return (file_count + 63) / 64;
}

pub fn file_words(torrent: torrent_module.Torrent, files: Files, output: []u64) ![]const u64 {
    try validate_scaled(torrent);
    const count = word_count(torrent.files.len);
    if (output.len < count) return error.BufferTooSmall;
    const words = output[0..count];
    @memset(words, std.math.maxInt(u64));
    const remainder = torrent.files.len % 64;
    if (remainder != 0) words[count - 1] = (@as(u64, 1) << @intCast(remainder)) - 1;
    if (!files.explicit) return words;
    const first_valid = words[0];
    if (files.bits & ~first_valid != 0) return error.InvalidFileIndex;
    @memset(words, 0);
    words[0] = files.bits;
    return words;
}

pub fn piece_mask_words(
    torrent: torrent_module.Torrent,
    words: []const u64,
    output: []u8,
) ![]const u8 {
    try validate_scaled(torrent);
    if (words.len < word_count(torrent.files.len)) return error.BufferTooSmall;
    const count = torrent.piece_count();
    const length = count / 8 + @intFromBool(count % 8 != 0);
    if (output.len < length) return error.BufferTooSmall;
    @memset(output[0..length], 0);
    var offset_bytes: u64 = 0;
    for (torrent.files, 0..) |file, file_index| {
        const end_bytes = offset_bytes + file.length_bytes;
        const bit = @as(u64, 1) << @as(u6, @intCast(file_index % 64));
        if (words[file_index / 64] & bit != 0 and file.length_bytes != 0) {
            const first = offset_bytes / torrent.piece_length_bytes;
            const end = (end_bytes - 1) / torrent.piece_length_bytes + 1;
            for (@intCast(first)..@intCast(end)) |index| {
                output[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
            }
        }
        offset_bytes = end_bytes;
    }
    return output[0..length];
}

pub fn has_piece(bits: []const u8, index: usize) bool {
    return bits[index / 8] & (@as(u8, 0x80) >> @intCast(index % 8)) != 0;
}

pub fn clear_piece(bits: []u8, index: usize) void {
    bits[index / 8] &= ~(@as(u8, 0x80) >> @intCast(index % 8));
}

pub fn every_piece(piece_count: u32, output: []u8) ![]u8 {
    const length = piece_count / 8 + @intFromBool(piece_count % 8 != 0);
    if (output.len < length) return error.BufferTooSmall;
    const bits = output[0..length];
    @memset(bits, 0xff);
    const spare: u3 = @intCast((8 - piece_count % 8) % 8);
    if (length != 0) bits[length - 1] &= @as(u8, 0xff) << spare;
    return bits;
}

pub fn whole_pieces(torrent: torrent_module.Torrent, words: []const u64, output: []u8) ![]u8 {
    if (words.len < word_count(torrent.files.len)) return error.BufferTooSmall;
    if (torrent.piece_length_bytes == 0) return error.InvalidMetadata;
    const piece_count = torrent.piece_count();
    const bits = try every_piece(piece_count, output);
    var end_bytes: u64 = 0;
    for (torrent.files, 0..) |file, file_index| {
        const start_bytes = end_bytes;
        end_bytes = std.math.add(u64, start_bytes, file.length_bytes) catch return error.Overflow;
        if (file.length_bytes == 0 or file.attributes.padding) continue;
        if (word_selects(words, file_index)) continue;
        const last = (end_bytes - 1) / torrent.piece_length_bytes;
        if (last >= piece_count) return error.InvalidMetadata;
        const first: usize = @intCast(start_bytes / torrent.piece_length_bytes);
        for (first..@as(usize, @intCast(last)) + 1) |index| clear_piece(bits, index);
    }
    return bits;
}

fn validate_torrent_limit(torrent: torrent_module.Torrent, limit: usize) !void {
    if (torrent.files.len == 0 or torrent.files.len > limit) return error.TooManyFiles;
    if (!torrent.multi_file and torrent.files.len != 1) return error.InvalidMetadata;
    if (torrent.piece_length_bytes == 0 or torrent.pieces.start > torrent.pieces.end or
        torrent.pieces.end > torrent.source.len or
        (torrent.pieces.end - torrent.pieces.start) % torrent_module.hash_bytes_len != 0)
    {
        return error.InvalidMetadata;
    }
    const count = torrent.piece_count();
    if (count > pieces_max) return error.TooManyPieces;
    const expected = torrent.length_bytes / torrent.piece_length_bytes +
        @intFromBool(torrent.length_bytes % torrent.piece_length_bytes != 0);
    if (count != expected) return error.InvalidMetadata;
    var total_bytes: u64 = 0;
    for (torrent.files) |file| {
        total_bytes = std.math.add(u64, total_bytes, file.length_bytes) catch return error.Overflow;
    }
    if (total_bytes != torrent.length_bytes) return error.InvalidMetadata;
}

fn parse_files(query: []const u8) !Files {
    var source: [512]u8 = undefined;
    const uri = try std.fmt.bufPrint(
        &source,
        "magnet:?xt=urn:btih:0000000000000000000000000000000000000000{s}",
        .{query},
    );
    var parameters: [16]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    return from_magnet(try magnet_module.parse(uri, .{
        .parameters = &parameters,
        .decoded = &decoded,
    }));
}

fn test_torrent(files: []const torrent_module.File, total_bytes: u64) torrent_module.Torrent {
    const source: *const [160]u8 = &@splat(0);
    const count = total_bytes / 4 + @intFromBool(total_bytes % 4 != 0);
    return .{
        .source = source,
        .files = files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = @intCast(count * 20) },
        .length_bytes = total_bytes,
        .piece_length_bytes = 4,
        .info_hash = @splat(0),
        .multi_file = true,
    };
}

fn test_file(length_bytes: u64) torrent_module.File {
    return .{
        .length_bytes = length_bytes,
        .path_components_start = 0,
        .path_components_count = 0,
    };
}

test "selection: whole pieces leave out every piece an unselected file touches" {
    var files = [_]torrent_module.File{
        test_file(6), test_file(0), test_file(1), test_file(1), test_file(8),
    };
    const torrent = test_torrent(&files, 16);
    var output: [1]u8 = undefined;
    const all = try whole_pieces(torrent, &.{0b11111}, &output);
    try std.testing.expectEqualSlices(u8, &.{0xf0}, all);
    const last = try whole_pieces(torrent, &.{0b10000}, &output);
    try std.testing.expectEqualSlices(u8, &.{0x30}, last);
    const first = try whole_pieces(torrent, &.{0b00001}, &output);
    try std.testing.expectEqualSlices(u8, &.{0x80}, first);
    const empty_unselected = try whole_pieces(torrent, &.{0b11101}, &output);
    try std.testing.expectEqualSlices(u8, &.{0xf0}, empty_unselected);
    files[3].attributes.padding = true;
    const padded = try whole_pieces(torrent, &.{0b10111}, &output);
    try std.testing.expectEqualSlices(u8, &.{0xf0}, padded);
    try std.testing.expectError(error.BufferTooSmall, whole_pieces(torrent, &.{0}, output[0..0]));
    try std.testing.expectError(error.BufferTooSmall, whole_pieces(torrent, &.{}, &output));
}

test "selection: magnet indices ranges repeats escapes and absence have bounded meaning" {
    try std.testing.expectEqualDeep(Files{ .v1_indices = true }, try parse_files(""));
    try std.testing.expectEqualDeep(
        Files{ .bits = 1 | 4 | 16 | 32 | 64 | 128 | 256, .explicit = true, .v1_indices = true },
        try parse_files("&so=0,2,4,6-8&so=5,6-6,0"),
    );
    try std.testing.expectEqualDeep(
        Files{ .bits = 7, .explicit = true, .v1_indices = true },
        try parse_files("&so=0%2C1-2"),
    );
    try std.testing.expectEqual(std.math.maxInt(u64), (try parse_files("&so=0-63")).bits);
    for ([_][]const u8{
        "&so=",
        "&so=,1",
        "&so=1,",
        "&so=1,,2",
        "&so=-1",
        "&so=+1",
        "&so=1-",
        "&so=2-1",
        "&so=1-2-3",
        "&so=1.5",
        "&so= 1",
        "&so=18446744073709551616",
        "&so=0-99999999999999999999",
    }) |query| try std.testing.expectError(error.InvalidParameter, parse_files(query));
    for ([_][]const u8{ "&so=64", "&so=0-64", "&so=4294967295" }) |query| {
        try std.testing.expectError(error.InvalidFileIndex, parse_files(query));
    }
}

fn parse_words(query: []const u8, output: []u64) !FileSet {
    var source: [512]u8 = undefined;
    const uri = try std.fmt.bufPrint(
        &source,
        "magnet:?xt=urn:btih:0000000000000000000000000000000000000000{s}",
        .{query},
    );
    var parameters: [16]magnet_module.Parameter = undefined;
    var decoded: [512]u8 = undefined;
    return from_magnet_words(try magnet_module.parse(uri, .{
        .parameters = &parameters,
        .decoded = &decoded,
    }), output);
}

pub fn word_selects(words: []const u64, index: usize) bool {
    if (index / 64 >= words.len) return false;
    return words[index / 64] & (@as(u64, 1) << @intCast(index % 64)) != 0;
}

test "selection: select-only word sets accept indices past sixty four and wide ranges" {
    var output: [80]u64 = @splat(0xa5);
    const selected = try parse_words("&so=0,2,4-6,70&so=100-230,4095,5000-5119", &output);
    try std.testing.expect(selected.explicit and selected.v1_indices);
    try std.testing.expectEqual(@as(usize, 80), selected.words.len);
    var population: usize = 0;
    for (selected.words) |word| population += @popCount(word);
    try std.testing.expectEqual(@as(usize, 1 + 1 + 3 + 1 + 131 + 1 + 120), population);
    for ([_]usize{ 0, 2, 4, 5, 6, 70, 100, 127, 128, 230, 4095, 5000, 5119 }) |index| {
        try std.testing.expect(word_selects(selected.words, index));
    }
    for ([_]usize{ 1, 3, 7, 69, 71, 99, 231, 4094, 4999 }) |index| {
        try std.testing.expect(!word_selects(selected.words, index));
    }
    const small = try parse_words("&so=65", output[0..4]);
    try std.testing.expectEqual(@as(usize, 2), small.words.len);
    try std.testing.expectEqual(@as(u64, 2), small.words[1]);
    try std.testing.expectError(error.InvalidFileIndex, parse_words("&so=256", output[0..4]));
    try std.testing.expectError(error.InvalidFileIndex, parse_words("&so=0-256", output[0..4]));
    try std.testing.expectError(error.InvalidParameter, parse_words("&so=9-8", output[0..4]));
    try std.testing.expectError(error.InvalidParameter, parse_words("&so=1,,2", output[0..4]));
    const absent = try parse_words("", output[0..4]);
    try std.testing.expect(!absent.explicit);
    try std.testing.expectEqual(@as(usize, 0), absent.words.len);
}

test "selection: word sets expand to file capacity and reject indices past the file count" {
    var parsed: [4]u64 = undefined;
    const selected = try parse_words("&so=1,129", &parsed);
    var output: [8]u64 = @splat(0xff);
    const words = try expand_words(200, selected, &output);
    try std.testing.expectEqualSlices(u64, &.{ 2, 0, 2, 0 }, words);
    try std.testing.expectError(error.InvalidFileIndex, expand_words(129, selected, &output));
    try std.testing.expectError(error.InvalidFileIndex, expand_words(64, selected, &output));
    try std.testing.expectError(error.BufferTooSmall, expand_words(200, selected, output[0..3]));
    try validate_words(130, words[0..3]);
    try std.testing.expectError(error.InvalidFileIndex, validate_words(129, words[0..3]));
    try std.testing.expectError(error.InvalidFileIndex, validate_words(200, words[0..3]));
}

test "selection: selected files include entire crossing pieces without selecting empty files" {
    const files = [_]torrent_module.File{ test_file(3), test_file(0), test_file(6), test_file(3) };
    const torrent = test_torrent(&files, 12);
    var output: [3]u8 = @splat(0xff);
    try std.testing.expectEqualSlices(u8, &.{0xe0}, try piece_mask(torrent, .{}, &output));
    try std.testing.expectEqualSlices(u8, &.{0}, try piece_mask(torrent, .{
        .bits = 2,
        .explicit = true,
    }, &output));
    try std.testing.expectEqualSlices(u8, &.{0x80}, try piece_mask(torrent, .{
        .bits = 1,
        .explicit = true,
    }, &output));
    try std.testing.expectEqualSlices(u8, &.{0xe0}, try piece_mask(torrent, .{
        .bits = 4,
        .explicit = true,
    }, &output));
    try std.testing.expectEqualSlices(u8, &.{0x20}, try piece_mask(torrent, .{
        .bits = 8,
        .explicit = true,
    }, &output));
    try std.testing.expectEqual(@as(u8, 0xff), output[1]);
    try std.testing.expectEqualSlices(u8, &.{0}, try piece_mask(torrent, .{
        .bits = 0,
        .explicit = true,
    }, &output));
}

test "selection: invalid metadata indices and output capacities fail before mutation" {
    const files = [_]torrent_module.File{test_file(8)};
    const valid = test_torrent(&files, 8);
    var output: [2]u8 = .{ 0x5a, 0xa5 };
    try std.testing.expectError(error.InvalidFileIndex, piece_mask(valid, .{
        .bits = 2,
        .explicit = true,
    }, &output));
    try std.testing.expectError(error.BufferTooSmall, piece_mask(valid, .{}, output[0..0]));
    var invalid = valid;
    invalid.piece_length_bytes = 0;
    try std.testing.expectError(error.InvalidMetadata, piece_mask(invalid, .{}, &output));
    invalid = valid;
    invalid.length_bytes = 7;
    try std.testing.expectError(error.InvalidMetadata, piece_mask(invalid, .{}, &output));
    invalid = valid;
    invalid.pieces.end = 200;
    try std.testing.expectError(error.InvalidMetadata, piece_mask(invalid, .{}, &output));
    invalid = valid;
    invalid.pieces.end = 39;
    try std.testing.expectError(error.InvalidMetadata, piece_mask(invalid, .{}, &output));
    invalid = valid;
    invalid.files = &.{test_file(4)};
    try std.testing.expectError(error.InvalidMetadata, piece_mask(invalid, .{}, &output));
    invalid = valid;
    invalid.files = &.{ test_file(std.math.maxInt(u64)), test_file(1) };
    try std.testing.expectError(error.Overflow, piece_mask(invalid, .{}, &output));
    invalid = valid;
    invalid.files = &.{};
    try std.testing.expectError(error.TooManyFiles, piece_mask(invalid, .{}, &output));
    try std.testing.expectEqualSlices(u8, &.{ 0x5a, 0xa5 }, &output);
}

test "selection: sixty four file boundary and zero length torrents remain valid" {
    const files: [files_max]torrent_module.File = @splat(test_file(0));
    const torrent = test_torrent(&files, 0);
    try std.testing.expectEqual(std.math.maxInt(u64), try file_bits(torrent, .{}));
    try std.testing.expectEqual(
        @as(u64, 1) << 63,
        try file_bits(torrent, .{ .bits = @as(u64, 1) << 63, .explicit = true }),
    );
    var output: [1]u8 = .{0xff};
    try std.testing.expectEqual(@as(usize, 0), (try piece_mask(torrent, .{}, &output)).len);
    try std.testing.expectEqual(@as(u8, 0xff), output[0]);
    const excessive: [files_max + 1]torrent_module.File = @splat(test_file(0));
    var large = torrent;
    large.files = &excessive;
    try std.testing.expectEqual(all_selected, try file_bits(large, .{}));
    try std.testing.expectError(
        error.TooManyFiles,
        file_bits(large, .{ .bits = 1, .explicit = true }),
    );
    try std.testing.expect(mask_selects(all_selected, files_max));
    try std.testing.expect(!mask_selects(all_selected - 1, files_max));
}

test "selection: maximum piece mask and final partial byte respect fixed capacity" {
    const source = try std.testing.allocator.alloc(u8, pieces_max * 20);
    defer std.testing.allocator.free(source);
    var torrent = test_torrent(&.{test_file(pieces_max)}, pieces_max);
    torrent.source = source;
    torrent.piece_length_bytes = 1;
    torrent.pieces.end = pieces_max * 20;
    var output: [pieces_max / 8]u8 = undefined;
    const selected = try piece_mask(torrent, .{}, &output);
    for (selected) |byte| try std.testing.expectEqual(@as(u8, 0xff), byte);
    torrent.length_bytes = pieces_max + 1;
    torrent.files = &.{test_file(pieces_max + 1)};
    const excessive = try std.testing.allocator.alloc(u8, (pieces_max + 1) * 20);
    defer std.testing.allocator.free(excessive);
    torrent.source = excessive;
    torrent.pieces.end = @intCast(excessive.len);
    try std.testing.expectError(error.TooManyPieces, piece_mask(torrent, .{}, &output));
}

test "selection: bounded file overlap fuzz matches an independent byte interval model" {
    try std.testing.fuzz({}, fuzz_piece_mask, .{});
}

fn fuzz_piece_mask(_: void, smith: *std.testing.Smith) !void {
    var files: [8]torrent_module.File = undefined;
    const count = 1 + smith.index(files.len);
    var total_bytes: u64 = 0;
    for (files[0..count]) |*entry| {
        entry.* = test_file(smith.index(4));
        total_bytes += entry.length_bytes;
    }
    const torrent = test_torrent(files[0..count], total_bytes);
    const selection = Files{ .bits = smith.value(u8) &
        (@as(u64, 0xff) >> @as(u6, @intCast(8 - count))), .explicit = true };
    var output: [1]u8 = undefined;
    const actual = try piece_mask(torrent, selection, &output);
    for (0..torrent.piece_count()) |piece| {
        const first = piece * 4;
        const end = @min(first + 4, total_bytes);
        var offset: u64 = 0;
        var wanted = false;
        for (files[0..count], 0..) |entry, index| {
            const next = offset + entry.length_bytes;
            if (selection.bits & (@as(u64, 1) << @as(u6, @intCast(index))) != 0 and
                entry.length_bytes != 0 and offset < end and next > first) wanted = true;
            offset = next;
        }
        const present = actual[piece / 8] &
            (@as(u8, 0x80) >> @as(u3, @intCast(piece % 8))) != 0;
        try std.testing.expectEqual(wanted, present);
    }
}

test "selection: hostile select-only URI fuzz preserves explicit nonempty bounded sets" {
    try std.testing.fuzz({}, fuzz_select_only, .{});
}

fn fuzz_select_only(_: void, smith: *std.testing.Smith) !void {
    var query: [128]u8 = undefined;
    @memcpy(query[0..4], "&so=");
    const length = smith.index(query.len - 3);
    const alphabet = "0123456789,-+ .%x";
    for (query[4..][0..length]) |*byte| byte.* = alphabet[smith.index(alphabet.len)];
    const selected = parse_files(query[0 .. length + 4]) catch return;
    try std.testing.expect(selected.explicit and selected.bits != 0);
    const files: [files_max]torrent_module.File = @splat(test_file(0));
    const torrent = test_torrent(&files, 0);
    try std.testing.expectEqual(selected.bits, try file_bits(torrent, selected));
    var output: [1]u8 = .{0xa5};
    try std.testing.expectEqual(@as(usize, 0), (try piece_mask(torrent, selected, &output)).len);
    try std.testing.expectEqual(@as(u8, 0xa5), output[0]);
}

test "selection: magnet origin chooses v1 indices while direct SDK values stay real" {
    const btih = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567";
    const btmh = "magnet:?xt=urn:btmh:1220" ++
        "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    const cases = .{
        .{ btih ++ "&so=1", true },
        .{ btmh ++ "&so=1", false },
        .{ btmh ++ "&xt=urn:btih:0123456789abcdef0123456789abcdef01234567&so=1", true },
    };
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    inline for (cases) |case| {
        const magnet = try magnet_module.parse(case[0], .{
            .parameters = &parameters,
            .decoded = &decoded,
        });
        const files = try from_magnet(magnet);
        try std.testing.expectEqual(case[1], files.v1_indices);
        try std.testing.expect(files.explicit);
        try std.testing.expectEqual(@as(u64, 2), files.bits);
    }
    try std.testing.expect(!(Files{}).v1_indices);
    try std.testing.expectEqual(@as(usize, 16), @sizeOf(Files));
}
