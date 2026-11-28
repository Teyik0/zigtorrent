const std = @import("std");
const stream = @import("stream.zig");
const v1 = @import("../torrent/metainfo.zig");
const piece = @import("../torrent/piece.zig");
const v2 = @import("../torrent/metainfo_v2.zig");
const layout = @import("../torrent/v2_layout.zig");

pub const pieces_max = 65536;
pub const bytes_max = pieces_max / 8;
pub const Copy = struct { piece_count: u32, available: ?[]const u8 = null };

pub fn validate(count: u32, bits: []const u8) !void {
    if (count > pieces_max) return error.TooManyPieces;
    const length = (count + 7) / 8;
    if (bits.len < length) return error.BufferTooSmall;
    if (bits.len > bytes_max) return error.InvalidBitfield;
    for (bits[length..]) |byte| if (byte != 0) return error.InvalidBitfield;
    if (count % 8 != 0) {
        const shift: u3 = @intCast(8 - count % 8);
        if (bits[length - 1] & ((@as(u8, 1) << shift) - 1) != 0)
            return error.InvalidBitfield;
    }
}

pub fn copy(options: Copy, output: []u8) ![]const u8 {
    if (options.piece_count > pieces_max) return error.TooManyPieces;
    const length = (options.piece_count + 7) / 8;
    if (output.len < length) return error.BufferTooSmall;
    if (options.available) |bits| {
        try validate(options.piece_count, bits);
        @memmove(output[0..length], bits[0..length]);
    } else {
        @memset(output[0..length], 0xff);
        if (options.piece_count % 8 != 0) {
            const shift: u3 = @intCast(options.piece_count % 8);
            output[length - 1] = ~(@as(u8, 0xff) >> shift);
        }
    }
    return output[0..length];
}

pub fn has(bits: []const u8, index: u32) bool {
    if (index / 8 >= bits.len) return false;
    return bits[index / 8] & (@as(u8, 0x80) >> @as(u3, @intCast(index % 8))) != 0;
}

pub fn capture(live: *const stream.Live, count: u32, output: []u8) ![]const u8 {
    if (count > pieces_max) return error.TooManyPieces;
    const length = (count + 7) / 8;
    if (output.len < length) return error.BufferTooSmall;
    for (output[0..length], 0..) |*byte, index|
        byte.* = live.verified[index].load(.acquire);
    try validate(count, output[0..length]);
    return output[0..length];
}

pub fn v1_left(torrent: v1.Torrent, bits: []const u8) !u64 {
    if (torrent.pieces.start > torrent.pieces.end or torrent.pieces.end > torrent.source.len or
        (torrent.pieces.end - torrent.pieces.start) % 20 != 0 or
        torrent.piece_length_bytes == 0) return error.InvalidMetadata;
    const count = torrent.piece_count();
    const expected = torrent.length_bytes / torrent.piece_length_bytes +
        @intFromBool(torrent.length_bytes % torrent.piece_length_bytes != 0);
    if (count != expected) return error.InvalidMetadata;
    try validate(count, bits);
    var verified_bytes: u64 = 0;
    for (0..count) |index| {
        if (has(bits, @intCast(index))) verified_bytes = try std.math.add(
            u64,
            verified_bytes,
            (try piece.info(torrent, @intCast(index))).length_bytes,
        );
    }
    return std.math.sub(u64, torrent.length_bytes, verified_bytes);
}

pub fn v2_left(torrent: v2.Torrent, bits: []const u8) !u64 {
    try validate(torrent.piece_count, bits);
    var verified_bytes: u64 = 0;
    for (0..torrent.piece_count) |index| {
        if (has(bits, @intCast(index))) verified_bytes = try std.math.add(
            u64,
            verified_bytes,
            (try layout.info_native(torrent, @intCast(index))).length_bytes,
        );
    }
    return std.math.sub(u64, torrent.length_bytes, verified_bytes);
}

test "seed availability: full defaults and partial bits remain canonical" {
    var output: [4]u8 = @splat(0x33);
    try std.testing.expectEqualSlices(u8, &.{ 0xff, 0x80 }, try copy(.{
        .piece_count = 9,
    }, &output));
    try std.testing.expectEqualSlices(u8, &.{ 0x80, 0 }, try copy(.{
        .piece_count = 9,
        .available = &.{ 0x80, 0, 0 },
    }, &output));
    try std.testing.expect(has(output[0..2], 0));
    try std.testing.expect(!has(output[0..2], 1));
    try std.testing.expect(!has(output[0..2], 32));
}

test "seed availability: hostile geometry fails before output mutation" {
    var output: [2]u8 = @splat(0x33);
    try std.testing.expectError(error.InvalidBitfield, copy(.{
        .piece_count = 9,
        .available = &.{ 0, 1 },
    }, &output));
    try std.testing.expectEqualSlices(u8, &.{ 0x33, 0x33 }, &output);
    try std.testing.expectError(error.InvalidBitfield, copy(.{
        .piece_count = 8,
        .available = &.{ 0, 1 },
    }, &output));
    try std.testing.expectError(error.BufferTooSmall, copy(.{
        .piece_count = 17,
    }, &output));
    try std.testing.expectError(error.TooManyPieces, copy(.{
        .piece_count = 65537,
    }, &output));
    try std.testing.expectEqualSlices(u8, &.{ 0x33, 0x33 }, &output);
}

test "seed availability: overlapping retained bitmap and empty torrents stay safe" {
    var output: [4]u8 = .{ 0x80, 0, 0, 0 };
    try std.testing.expectEqualSlices(u8, &.{0x80}, try copy(.{
        .piece_count = 8,
        .available = &output,
    }, output[1..]));
    try std.testing.expectEqualSlices(u8, &.{}, try copy(.{
        .piece_count = 0,
    }, &output));
}

test "seed availability: tracker left counts verified whole pieces including short tails" {
    const hashes: [60]u8 = @splat(0);
    var torrent: v1.Torrent = .{
        .source = &hashes,
        .files = &.{},
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = hashes.len },
        .length_bytes = 10,
        .piece_length_bytes = 4,
        .info_hash = @splat(0),
    };
    try std.testing.expectEqual(@as(u64, 6), try v1_left(torrent, &.{0x80}));
    try std.testing.expectEqual(@as(u64, 8), try v1_left(torrent, &.{0x20}));
    try std.testing.expectEqual(@as(u64, 0), try v1_left(torrent, &.{0xe0}));
    torrent.pieces.start = 61;
    try std.testing.expectError(error.InvalidMetadata, v1_left(torrent, &.{0}));
}

test "seed availability: live snapshots own their canonical bytes" {
    var live: stream.Live = .{};
    var output: [2]u8 = @splat(0);
    try live.publish_verified(&.{0x80});
    const bits = try capture(&live, 2, &output);
    try live.publish_verified(&.{0x40});
    try std.testing.expectEqualSlices(u8, &.{0x80}, bits);
    try std.testing.expectError(error.InvalidBitfield, capture(&live, 1, &output));
}

test "seed availability: v2 tracker totals omit alignment padding and include short pieces" {
    const files = [_]v2.File{
        .{
            .length_bytes = 16385,
            .piece_start = 0,
            .piece_count = 2,
            .path_components_start = 0,
            .path_components_count = 0,
            .pieces_root = null,
        },
        .{
            .length_bytes = 7,
            .piece_start = 2,
            .piece_count = 1,
            .path_components_start = 0,
            .path_components_count = 0,
            .pieces_root = null,
        },
    };
    const torrent: v2.Torrent = .{
        .source = &.{},
        .files = &files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .length_bytes = 16392,
        .aligned_length_bytes = 49152,
        .piece_length_bytes = 16384,
        .piece_count = 3,
        .info_hash = @splat(0),
        .private_torrent = false,
    };
    try std.testing.expectEqual(@as(u64, 8), try v2_left(torrent, &.{0x80}));
    try std.testing.expectEqual(@as(u64, 16391), try v2_left(torrent, &.{0x40}));
    try std.testing.expectEqual(@as(u64, 16385), try v2_left(torrent, &.{0x20}));
    try std.testing.expectEqual(@as(u64, 0), try v2_left(torrent, &.{0xe0}));
}

test "seed availability: maximum native capacity masks only the final padding bit" {
    var output: [bytes_max]u8 = undefined;
    const full = try copy(.{ .piece_count = pieces_max }, &output);
    try std.testing.expectEqual(@as(usize, bytes_max), full.len);
    try std.testing.expect(has(full, pieces_max - 1));
    try std.testing.expectError(error.InvalidBitfield, validate(pieces_max - 1, full));
    const partial = try copy(.{ .piece_count = pieces_max - 1 }, &output);
    try std.testing.expect(!has(partial, pieces_max - 1));
    try std.testing.expect(has(partial, pieces_max - 2));
}

fn fuzz_bitmap(_: void, smith: *std.testing.Smith) !void {
    const count: u32 = @intCast(smith.index(513));
    var model: [512]bool = @splat(false);
    var source: [64]u8 = @splat(0);
    var output: [64]u8 = @splat(0x33);
    for (model[0..count], 0..) |*present, index| {
        present.* = smith.value(bool);
        if (present.*) source[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
    }
    const copied = try copy(.{ .piece_count = count, .available = &source }, &output);
    for (model[0..count], 0..) |present, index|
        try std.testing.expectEqual(present, has(copied, @intCast(index)));
    const before = output;
    const byte_index = smith.index(source.len);
    const changed = smith.value(u8);
    source[byte_index] |= changed;
    for (0..8) |bit| {
        if (changed & (@as(u8, 0x80) >> @as(u3, @intCast(bit))) != 0)
            model[byte_index * 8 + bit] = true;
    }
    const invalid_padding = std.mem.indexOfScalar(bool, model[count..], true) != null;
    if (invalid_padding) {
        try std.testing.expectError(error.InvalidBitfield, validate(count, &source));
        try std.testing.expectError(error.InvalidBitfield, copy(.{
            .piece_count = count,
            .available = &source,
        }, &output));
        try std.testing.expectEqualSlices(u8, &before, &output);
    } else {
        try validate(count, &source);
        const updated = try copy(.{ .piece_count = count, .available = &source }, &output);
        for (model[0..count], 0..) |present, index|
            try std.testing.expectEqual(present, has(updated, @intCast(index)));
    }
}

test "seed availability: seeded boolean model and hostile mutations preserve bounded copies" {
    try std.testing.fuzz({}, fuzz_bitmap, .{});
    var random = std.Random.Xoshiro256.init(0x5eed_a11a_2026_1102);
    var input: [1024]u8 = undefined;
    for (0..256) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_bitmap({}, &smith);
    }
}
