const std = @import("std");
const stream = @import("stream.zig");
const available = @import("seed_availability.zig");
const v1 = @import("../torrent/metainfo.zig");
const v2 = @import("../torrent/metainfo_v2.zig");
const merkle = @import("../torrent/merkle.zig");

pub const Format = enum(u32) { v1, v2_native };
pub const Snapshot = struct {
    format: Format,
    piece_count: u32,
    total_bytes: u64,
    verified_piece_count: u32,
    verified_bytes: u64,
    piece_bits: []const u8,
    storage_ready: bool,
};

pub fn capture(live: *const stream.Live, output: []u8) !Snapshot {
    const format = try live.metadata_format();
    const count = switch (format) {
        .v1 => try validate_v1(live.torrent),
        .v2 => try validate_v2(live.torrent_v2),
    };
    const length = (count + 7) / 8;
    if (output.len < length) return error.BufferTooSmall;
    try validate_output(live, output[0..length], format);
    const bits = try available.capture(live, count, output[0..length]);
    var verified_count: u32 = 0;
    for (bits) |byte| verified_count += @popCount(byte);
    const total = switch (format) {
        .v1 => live.torrent.length_bytes,
        .v2 => live.torrent_v2.length_bytes,
    };
    const verified = switch (format) {
        .v1 => total - try available.v1_left(live.torrent, bits),
        .v2 => verified_v2(live.torrent_v2, bits),
    };
    return .{
        .format = if (format == .v1) .v1 else .v2_native,
        .piece_count = count,
        .total_bytes = total,
        .verified_piece_count = verified_count,
        .verified_bytes = verified,
        .piece_bits = bits,
        .storage_ready = live.storage_ready.load(.acquire),
    };
}

fn validate_v1(torrent: v1.Torrent) !u32 {
    const count = try stream.checked_piece_count(torrent);
    if (torrent.piece_length_bytes > std.math.maxInt(u32)) return error.UnsupportedPieceLength;
    return count;
}

fn validate_v2(torrent: v2.Torrent) !u32 {
    if (torrent.piece_count > available.pieces_max) return error.TooManyPieces;
    if (torrent.files.len == 0 or torrent.files.len > v2.files_scaled_max) return error.TooManyFiles;
    _ = try merkle.piece_height(torrent.piece_length_bytes);
    if (torrent.piece_length_bytes > @import("../torrent/v2_layout.zig").native_piece_bytes_max)
        return error.PieceTooLarge;
    var count: u64 = 0;
    var total: u64 = 0;
    for (torrent.files) |file| {
        const expected = file.length_bytes / torrent.piece_length_bytes +
            @intFromBool(file.length_bytes % torrent.piece_length_bytes != 0);
        if (file.piece_start != count or file.piece_count != expected)
            return error.InvalidMetadata;
        count = try std.math.add(u64, count, expected);
        total = try std.math.add(u64, total, file.length_bytes);
        if (count > available.pieces_max) return error.TooManyPieces;
    }
    const aligned = try std.math.mul(u64, count, torrent.piece_length_bytes);
    if (count != torrent.piece_count or total != torrent.length_bytes or
        aligned != torrent.aligned_length_bytes) return error.InvalidMetadata;
    return torrent.piece_count;
}

fn verified_v2(torrent: v2.Torrent, bits: []const u8) u64 {
    var total: u64 = 0;
    for (torrent.files) |file| {
        for (0..file.piece_count) |index| {
            const global: u32 = file.piece_start + @as(u32, @intCast(index));
            if (available.has(bits, global)) total += @min(
                torrent.piece_length_bytes,
                file.length_bytes - index * torrent.piece_length_bytes,
            );
        }
    }
    return total;
}

fn validate_output(live: *const stream.Live, output: []u8, format: stream.Format) !void {
    if (overlaps(output, std.mem.asBytes(live))) return error.OverlappingBuffers;
    switch (format) {
        .v1 => if (overlaps(output, live.torrent.source) or
            overlaps(output, std.mem.sliceAsBytes(live.torrent.files)) or
            overlaps(output, std.mem.sliceAsBytes(live.torrent.path_components)))
            return error.OverlappingBuffers,
        .v2 => if (overlaps(output, live.torrent_v2.source) or
            overlaps(output, std.mem.sliceAsBytes(live.torrent_v2.files)) or
            overlaps(output, std.mem.sliceAsBytes(live.torrent_v2.path_components)))
            return error.OverlappingBuffers,
    }
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const first = @intFromPtr(left.ptr);
    const second = @intFromPtr(right.ptr);
    return if (first <= second) second - first < left.len else first - second < right.len;
}

const Test = struct {
    fn torrent(hashes: []const u8, length: u64, piece_length: u64) v1.Torrent {
        return .{
            .source = hashes,
            .files = &.{},
            .path_components = &.{},
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = 0, .end = @intCast(hashes.len) },
            .length_bytes = length,
            .piece_length_bytes = piece_length,
            .info_hash = @splat(0),
        };
    }
};

test "local availability: copied bitmap determines counters and outlives later updates" {
    const hashes: [60]u8 = @splat(0);
    var live: stream.Live = .{};
    live.publish_metadata(Test.torrent(&hashes, 10, 4));
    try live.publish_verified(&.{0xa0});
    var output: [1]u8 = undefined;
    const snapshot = try capture(&live, &output);
    try std.testing.expectEqual(Format.v1, snapshot.format);
    try std.testing.expectEqual(@as(u32, 3), snapshot.piece_count);
    try std.testing.expectEqual(@as(u32, 2), snapshot.verified_piece_count);
    try std.testing.expectEqual(@as(u64, 10), snapshot.total_bytes);
    try std.testing.expectEqual(@as(u64, 6), snapshot.verified_bytes);
    try std.testing.expect(!snapshot.storage_ready);
    try live.publish_verified(&.{0x40});
    try std.testing.expectEqualSlices(u8, &.{0xa0}, snapshot.piece_bits);
    live.storage_ready.store(true, .release);
    var next: [1]u8 = undefined;
    const changed = try capture(&live, &next);
    try std.testing.expectEqual(@as(u64, 4), changed.verified_bytes);
    try std.testing.expect(changed.storage_ready);
}

const V2Test = struct {
    fn file(length: u64, start: u32, count: u32) v2.File {
        return .{
            .length_bytes = length,
            .piece_start = start,
            .piece_count = count,
            .path_components_start = 0,
            .path_components_count = 0,
            .pieces_root = null,
        };
    }

    fn torrent(files: []const v2.File, count: u32, total: u64) v2.Torrent {
        return .{
            .source = &.{},
            .files = files,
            .path_components = &.{},
            .announce = .{},
            .info = .{},
            .name = .{},
            .length_bytes = total,
            .aligned_length_bytes = @as(u64, count) * 16384,
            .piece_length_bytes = 16384,
            .piece_count = count,
            .info_hash = @splat(0),
            .private_torrent = false,
        };
    }
};

test "local availability: native v2 counts real file tails without virtual padding or empty files" {
    const files = [_]v2.File{
        V2Test.file(16385, 0, 2), V2Test.file(0, 2, 0), V2Test.file(7, 2, 1),
    };
    var live: stream.Live = .{};
    live.publish_metadata_v2(V2Test.torrent(&files, 3, 16392));
    try live.publish_verified(&.{0x60});
    var bits: [1]u8 = undefined;
    const partial = try capture(&live, &bits);
    try std.testing.expectEqual(Format.v2_native, partial.format);
    try std.testing.expectEqual(@as(u64, 16392), partial.total_bytes);
    try std.testing.expectEqual(@as(u32, 2), partial.verified_piece_count);
    try std.testing.expectEqual(@as(u64, 8), partial.verified_bytes);
    try live.publish_verified(&.{0xe0});
    const full = try capture(&live, &bits);
    try std.testing.expectEqual(full.total_bytes, full.verified_bytes);
    try std.testing.expectEqual(full.piece_count, full.verified_piece_count);
}

test "local availability: empty torrents and premetadata have explicit states" {
    var live: stream.Live = .{};
    var output: [1]u8 = .{0xa5};
    try std.testing.expectError(error.MetadataNotReady, capture(&live, &output));
    try std.testing.expectEqual(@as(u8, 0xa5), output[0]);
    live.publish_metadata(Test.torrent(&.{}, 0, 4));
    const first = try capture(&live, &.{});
    try std.testing.expectEqual(@as(u32, 0), first.piece_count);
    try std.testing.expectEqual(@as(u64, 0), first.verified_bytes);
    try std.testing.expectEqual(@as(usize, 0), first.piece_bits.len);
    live.reset();
    const empty = [_]v2.File{V2Test.file(0, 0, 0)};
    live.publish_metadata_v2(V2Test.torrent(&empty, 0, 0));
    const second = try capture(&live, &.{});
    try std.testing.expectEqual(Format.v2_native, second.format);
    try std.testing.expectEqual(@as(u64, 0), second.total_bytes);
    try std.testing.expectEqual(@as(u32, 0), second.verified_piece_count);
}

test "local availability: metadata bounds padding output capacity and aliases reject safely" {
    var hashes: [40]u8 = @splat(0);
    var live: stream.Live = .{};
    live.publish_metadata(Test.torrent(&hashes, 5, 4));
    var output: [1]u8 = .{0xa5};
    try std.testing.expectError(error.BufferTooSmall, capture(&live, &.{}));
    try std.testing.expectError(error.OverlappingBuffers, capture(&live, hashes[0..1]));
    try std.testing.expectError(error.OverlappingBuffers, capture(&live, std.mem.asBytes(&live)));
    try live.publish_verified(&.{0x81});
    try std.testing.expectError(error.InvalidBitfield, capture(&live, &output));
    try live.publish_verified(&.{0});
    live.torrent.piece_length_bytes = 0;
    output[0] = 0xa5;
    try std.testing.expectError(error.InvalidMetadata, capture(&live, &output));
    try std.testing.expectEqual(@as(u8, 0xa5), output[0]);
    live.torrent.piece_length_bytes = 4;
    live.torrent.length_bytes = std.math.maxInt(u64);
    try std.testing.expectError(error.InvalidMetadata, capture(&live, &output));
    try std.testing.expectEqual(@as(u8, 0xa5), output[0]);
}

test "local availability: v2 malformed native offsets counts totals and overflow reject" {
    var files = [_]v2.File{V2Test.file(1, 0, 1)};
    var live: stream.Live = .{};
    live.publish_metadata_v2(V2Test.torrent(&files, 1, 1));
    var bits: [1]u8 = .{0xa5};
    files[0].piece_start = 1;
    try std.testing.expectError(error.InvalidMetadata, capture(&live, &bits));
    files[0].piece_start = 0;
    files[0].piece_count = 0;
    try std.testing.expectError(error.InvalidMetadata, capture(&live, &bits));
    files[0].piece_count = 1;
    live.torrent_v2.aligned_length_bytes += 1;
    try std.testing.expectError(error.InvalidMetadata, capture(&live, &bits));
    live.torrent_v2.aligned_length_bytes -= 1;
    live.torrent_v2.length_bytes = 0;
    try std.testing.expectError(error.InvalidMetadata, capture(&live, &bits));
    files[0].length_bytes = std.math.maxInt(u64);
    live.torrent_v2.length_bytes = std.math.maxInt(u64);
    try std.testing.expectError(error.InvalidMetadata, capture(&live, &bits));
    live.torrent_v2.piece_count = 65537;
    try std.testing.expectError(error.TooManyPieces, capture(&live, &bits));
    try std.testing.expectEqual(@as(u8, 0xa5), bits[0]);
}

test "local availability: maximum bitmap includes all 65536 pieces and short last piece" {
    const hashes = try std.testing.allocator.alloc(u8, available.pieces_max * 20);
    defer std.testing.allocator.free(hashes);
    @memset(hashes, 0);
    var live: stream.Live = .{};
    live.publish_metadata(Test.torrent(hashes, 65536 * 4 - 1, 4));
    for (&live.verified) |*byte| byte.store(0xff, .release);
    var output: [available.bytes_max]u8 = undefined;
    const snapshot = try capture(&live, &output);
    try std.testing.expectEqual(@as(u32, 65536), snapshot.verified_piece_count);
    try std.testing.expectEqual(snapshot.total_bytes, snapshot.verified_bytes);
    try std.testing.expectEqual(@as(usize, 8192), snapshot.piece_bits.len);
}

fn fuzz_snapshot(_: void, input: []const u8) !void {
    if (input.len < 3) return;
    const count: u32 = @as(u32, input[0]) + 1;
    const piece_length: u64 = @as(u64, input[1]) + 1;
    const tail: u64 = @as(u64, input[2]) % piece_length + 1;
    const length = (count - 1) * piece_length + tail;
    const hashes: [256 * 20]u8 = @splat(0);
    var live: stream.Live = .{};
    live.publish_metadata(Test.torrent(hashes[0 .. count * 20], length, piece_length));
    var expected_count: u32 = 0;
    var expected_bytes: u64 = 0;
    for (0..count) |index| {
        if (input.len <= 3 or input[3 + index % (input.len - 3)] & 1 == 0) continue;
        try live.mark_verified(@intCast(index));
        expected_count += 1;
        expected_bytes += if (index + 1 == count) tail else piece_length;
    }
    var output: [32]u8 = undefined;
    const snapshot = try capture(&live, &output);
    try std.testing.expectEqual(expected_count, snapshot.verified_piece_count);
    try std.testing.expectEqual(expected_bytes, snapshot.verified_bytes);
    for (&live.verified) |*byte| byte.store(0, .release);
    var retained: u32 = 0;
    for (0..count) |index|
        retained += @intFromBool(available.has(snapshot.piece_bits, @intCast(index)));
    try std.testing.expectEqual(expected_count, retained);
}

test "local availability: bounded independent bitmap model and fuzz callback" {
    for (0..256) |seed| {
        const bytes = [_]u8{ @intCast(seed), @intCast(seed / 2), @intCast(seed / 3), 1, 0, 1 };
        try fuzz_snapshot({}, &bytes);
    }
    try std.testing.fuzz({}, fuzz_callback, .{});
}

fn fuzz_callback(_: void, smith: *std.testing.Smith) !void {
    var input: [259]u8 = undefined;
    const length = smith.slice(&input);
    try fuzz_snapshot({}, input[0..length]);
}
