const std = @import("std");
const metainfo = @import("metainfo_v2.zig");
const merkle = @import("merkle.zig");
const piece_view = @import("piece_view.zig");
const wire = @import("../peer/message.zig");
const Sha1 = @import("../crypto/sha1.zig").Sha1;

pub const piece_bytes_max = 1024 * 1024;
pub const native_piece_bytes_max = 64 * 1024 * 1024;
pub const Piece = struct {
    index: u32,
    file_index: u32,
    file_piece_index: u64,
    length_bytes: u32,
    storage_offset_bytes: u64,
};

pub fn validate(torrent: metainfo.Torrent) !void {
    return validate_with_limit(torrent, piece_bytes_max);
}

pub fn validate_native(torrent: metainfo.Torrent) !void {
    return validate_with_limit(torrent, native_piece_bytes_max);
}

fn validate_with_limit(torrent: metainfo.Torrent, limit: u32) !void {
    if (torrent.source.len > metainfo.source_bytes_scaled_max) return error.SourceTooLarge;
    _ = try merkle.piece_height(torrent.piece_length_bytes);
    if (torrent.piece_length_bytes > limit) return error.PieceTooLarge;
    if (torrent.files.len == 0 or torrent.files.len > metainfo.files_scaled_max) {
        return error.TooManyFiles;
    }
    var count: u64 = 0;
    var bytes: u64 = 0;
    for (torrent.files) |file| {
        const expected = file.length_bytes / torrent.piece_length_bytes +
            @intFromBool(file.length_bytes % torrent.piece_length_bytes != 0);
        if (file.piece_start != count or file.piece_count != expected) {
            return error.InvalidMetadata;
        }
        count = std.math.add(u64, count, expected) catch return error.Overflow;
        bytes = std.math.add(u64, bytes, file.length_bytes) catch return error.Overflow;
        if (count > metainfo.pieces_max) return error.TooManyPieces;
        if (file.length_bytes == 0) {
            if (file.pieces_root != null) return error.InvalidPiecesRoot;
        } else {
            const root = try root_hash(torrent, file);
            if (file.length_bytes > torrent.piece_length_bytes) {
                try merkle.validate_layer(.{
                    .file_length_bytes = file.length_bytes,
                    .piece_length_bytes = torrent.piece_length_bytes,
                    .hashes = try span_bytes(torrent, file.piece_layer),
                    .expected_root = root,
                });
            }
        }
    }
    if (count != torrent.piece_count or bytes != torrent.length_bytes) {
        return error.InvalidMetadata;
    }
    const aligned = std.math.mul(u64, count, torrent.piece_length_bytes) catch
        return error.Overflow;
    if (aligned != torrent.aligned_length_bytes) return error.InvalidMetadata;
    try validate_hybrid(torrent, limit);
}

pub fn layout_for(torrent: metainfo.Torrent) !wire.Layout {
    return layout_with_limit(torrent, piece_bytes_max);
}

pub fn layout_for_native(torrent: metainfo.Torrent) !wire.Layout {
    return layout_with_limit(torrent, native_piece_bytes_max);
}

fn layout_with_limit(torrent: metainfo.Torrent, limit: u32) !wire.Layout {
    try validate_with_limit(torrent, limit);
    var last: ?Piece = null;
    if (torrent.piece_count != 0)
        last = try info_with_limit(torrent, torrent.piece_count - 1, limit);
    return .{
        .piece_count = torrent.piece_count,
        .piece_length_bytes = @intCast(torrent.piece_length_bytes),
        .last_piece_length_bytes = if (last) |value| value.length_bytes else 0,
    };
}

pub fn info(torrent: metainfo.Torrent, index: u32) !Piece {
    return info_with_limit(torrent, index, piece_bytes_max);
}

pub fn info_native(torrent: metainfo.Torrent, index: u32) !Piece {
    return info_with_limit(torrent, index, native_piece_bytes_max);
}

fn info_with_limit(torrent: metainfo.Torrent, index: u32, limit: u32) !Piece {
    if (torrent.piece_count > metainfo.pieces_max) return error.TooManyPieces;
    if (index >= torrent.piece_count) return error.InvalidPieceIndex;
    if (torrent.files.len > metainfo.files_scaled_max) return error.TooManyFiles;
    _ = try merkle.piece_height(torrent.piece_length_bytes);
    if (torrent.piece_length_bytes > limit) return error.PieceTooLarge;
    var storage_offset: u64 = 0;
    for (torrent.files, 0..) |file, file_index| {
        if (index >= file.piece_start and index - file.piece_start < file.piece_count) {
            const local: u64 = index - file.piece_start;
            const offset = std.math.mul(u64, local, torrent.piece_length_bytes) catch
                return error.Overflow;
            if (offset >= file.length_bytes) return error.InvalidMetadata;
            return .{
                .index = index,
                .file_index = @intCast(file_index),
                .file_piece_index = local,
                .length_bytes = @intCast(@min(
                    torrent.piece_length_bytes,
                    file.length_bytes - offset,
                )),
                .storage_offset_bytes = std.math.add(u64, storage_offset, offset) catch
                    return error.Overflow,
            };
        }
        storage_offset = std.math.add(u64, storage_offset, file.length_bytes) catch
            return error.Overflow;
    }
    return error.InvalidMetadata;
}

pub fn file_of_piece(torrent: metainfo.Torrent, index: u32) !u32 {
    if (index >= torrent.piece_count) return error.InvalidPieceIndex;
    var low: usize = 0;
    var high = torrent.files.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const file = torrent.files[middle];
        const end: u64 = @as(u64, file.piece_start) + file.piece_count;
        if (end <= index) low = middle + 1 else high = middle;
    }
    if (low == torrent.files.len) return error.InvalidMetadata;
    const file = torrent.files[low];
    if (index < file.piece_start or index - file.piece_start >= file.piece_count)
        return error.InvalidMetadata;
    return @intCast(low);
}

pub fn piece_length_native(torrent: metainfo.Torrent, index: u32) !u32 {
    _ = try merkle.piece_height(torrent.piece_length_bytes);
    if (torrent.piece_length_bytes > native_piece_bytes_max) return error.PieceTooLarge;
    const file = torrent.files[try file_of_piece(torrent, index)];
    const local: u64 = index - file.piece_start;
    const offset = std.math.mul(u64, local, torrent.piece_length_bytes) catch
        return error.Overflow;
    if (offset >= file.length_bytes) return error.InvalidMetadata;
    return @intCast(@min(torrent.piece_length_bytes, file.length_bytes - offset));
}

pub fn verify(torrent: metainfo.Torrent, piece: Piece, bytes: []const u8) !void {
    return verify_with_limit(torrent, piece, .contiguous(bytes), piece_bytes_max);
}

pub fn verify_native(torrent: metainfo.Torrent, piece: Piece, view: piece_view.View) !void {
    return verify_with_limit(torrent, piece, view, native_piece_bytes_max);
}

fn verify_with_limit(
    torrent: metainfo.Torrent,
    piece: Piece,
    view: piece_view.View,
    limit: u32,
) !void {
    if (view.length_bytes != piece.length_bytes) return error.InvalidLength;
    const expected = try expected_root_with_limit(torrent, piece, limit);
    const actual = try merkle.piece_root_view(.{
        .view = view,
        .file_length_bytes = torrent.files[piece.file_index].length_bytes,
        .piece_length_bytes = torrent.piece_length_bytes,
        .piece_index = piece.file_piece_index,
    });
    if (!std.mem.eql(u8, &expected, &actual)) return error.HashMismatch;
    try verify_hybrid_piece(torrent, piece, view, limit);
}

pub fn verify_leaves(
    torrent: metainfo.Torrent,
    piece: Piece,
    leaves: []const merkle.Hash,
    view: piece_view.View,
) !void {
    if (view.length_bytes != piece.length_bytes) return error.InvalidLength;
    const expected = try expected_piece_root_native(torrent, piece);
    const actual = try merkle.piece_root_from_leaves(.{
        .leaves = leaves,
        .file_length_bytes = torrent.files[piece.file_index].length_bytes,
        .piece_length_bytes = torrent.piece_length_bytes,
        .piece_index = piece.file_piece_index,
    });
    if (!std.mem.eql(u8, &expected, &actual)) return error.HashMismatch;
    try verify_hybrid_piece(torrent, piece, view, native_piece_bytes_max);
}

pub fn expected_piece_root(torrent: metainfo.Torrent, piece: Piece) !merkle.Hash {
    return expected_root_with_limit(torrent, piece, piece_bytes_max);
}

pub fn expected_piece_root_native(torrent: metainfo.Torrent, piece: Piece) !merkle.Hash {
    return expected_root_with_limit(torrent, piece, native_piece_bytes_max);
}

fn expected_root_with_limit(torrent: metainfo.Torrent, piece: Piece, limit: u32) !merkle.Hash {
    const checked = try info_with_limit(torrent, piece.index, limit);
    if (!std.meta.eql(checked, piece)) return error.InvalidMetadata;
    const file = torrent.files[piece.file_index];
    const root = try root_hash(torrent, file);
    var expected = root;
    if (file.length_bytes > torrent.piece_length_bytes) {
        const hashes = try span_bytes(torrent, file.piece_layer);
        const start = std.math.mul(u64, piece.file_piece_index, 32) catch return error.Overflow;
        if (start > hashes.len or hashes.len - start < 32) return error.InvalidMerkleLayer;
        expected = hashes[@intCast(start)..][0..32].*;
    }
    return expected;
}

pub fn upload_length(torrent: metainfo.Torrent, piece: Piece) !u32 {
    return upload_length_with_limit(torrent, piece, piece_bytes_max);
}

pub fn upload_length_native(torrent: metainfo.Torrent, piece: Piece) !u32 {
    return upload_length_with_limit(torrent, piece, native_piece_bytes_max);
}

fn upload_length_with_limit(torrent: metainfo.Torrent, piece: Piece, limit: u32) !u32 {
    const checked = try info_with_limit(torrent, piece.index, limit);
    if (!std.meta.eql(checked, piece)) return error.InvalidMetadata;
    try validate_hybrid(torrent, limit);
    const hybrid = torrent.hybrid orelse return piece.length_bytes;
    const offset = @as(u64, piece.index) * torrent.piece_length_bytes;
    if (offset >= hybrid.length_bytes) return error.InvalidMetadata;
    const length = @min(torrent.piece_length_bytes, hybrid.length_bytes - offset);
    if (length < piece.length_bytes or length > limit) return error.InvalidMetadata;
    return @intCast(length);
}

fn validate_hybrid(torrent: metainfo.Torrent, limit: u32) !void {
    const hybrid = torrent.hybrid orelse return;
    const span = hybrid.pieces;
    if (span.start > span.end or span.end > torrent.source.len or
        span.end - span.start != @as(u64, torrent.piece_count) * 20)
        return error.InvalidMetadata;
    if (torrent.piece_count == 0) {
        if (hybrid.length_bytes != 0) return error.InvalidMetadata;
        return;
    }
    const last = try info_with_limit(torrent, torrent.piece_count - 1, limit);
    const first = @as(u64, last.index) * torrent.piece_length_bytes;
    if (hybrid.length_bytes < first + last.length_bytes or
        hybrid.length_bytes > torrent.aligned_length_bytes) return error.InvalidMetadata;
}

fn verify_hybrid_piece(
    torrent: metainfo.Torrent,
    piece: Piece,
    view: piece_view.View,
    limit: u32,
) !void {
    const hybrid = torrent.hybrid orelse return;
    try validate_hybrid(torrent, limit);
    const offset = @as(u64, piece.index) * torrent.piece_length_bytes;
    if (offset >= hybrid.length_bytes) return error.InvalidMetadata;
    const v1_length = @min(torrent.piece_length_bytes, hybrid.length_bytes - offset);
    if (view.length_bytes > v1_length) return error.InvalidMetadata;
    var digest = Sha1.init(.{});
    var runs = view.runs();
    while (runs.next()) |run| digest.update(run.bytes);
    const zeros: [4096]u8 = @splat(0);
    var padding = v1_length - view.length_bytes;
    while (padding != 0) {
        const count: usize = @intCast(@min(padding, zeros.len));
        digest.update(zeros[0..count]);
        padding -= count;
    }
    const first = hybrid.pieces.start + @as(usize, piece.index) * 20;
    var actual: [20]u8 = undefined;
    digest.final(&actual);
    if (!std.mem.eql(u8, &actual, torrent.source[first..][0..20])) return error.HybridInconsistent;
}

fn root_hash(torrent: metainfo.Torrent, file: metainfo.File) !merkle.Hash {
    const span = file.pieces_root orelse return error.InvalidPiecesRoot;
    const bytes = try span_bytes(torrent, span);
    if (bytes.len != 32) return error.InvalidPiecesRoot;
    return bytes[0..32].*;
}

fn span_bytes(torrent: metainfo.Torrent, span: @import("../bencode.zig").Span) ![]const u8 {
    if (span.start > span.end or span.end > torrent.source.len) return error.InvalidMetadataSpan;
    return torrent.source[span.start..span.end];
}

const TestFixture = struct {
    source: [96]u8 = undefined,
    files: [3]metainfo.File = undefined,

    fn init(self: *TestFixture) !metainfo.Torrent {
        self.source[0..32].* = try merkle.root("abc");
        self.source[32..64].* = try merkle.root("de");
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
                .path_components_start = 0,
                .path_components_count = 1,
                .pieces_root = null,
            },
            .{
                .length_bytes = 2,
                .piece_start = 1,
                .piece_count = 1,
                .path_components_start = 0,
                .path_components_count = 1,
                .pieces_root = .{ .start = 32, .end = 64 },
            },
        };
        return .{
            .source = &self.source,
            .files = &self.files,
            .path_components = &.{},
            .info = .{},
            .name = .{},
            .announce = .{},
            .info_hash = @splat(0),
            .piece_length_bytes = 16384,
            .length_bytes = 5,
            .aligned_length_bytes = 32768,
            .piece_count = 2,
            .private_torrent = false,
        };
    }
};

test "v2 layout: file gaps do not become disk offsets or padded payload bytes" {
    var fixture: TestFixture = .{};
    const torrent = try fixture.init();
    const layout = try layout_for(torrent);
    try std.testing.expectEqual(@as(u32, 2), layout.piece_count);
    try std.testing.expectEqual(@as(u32, 2), layout.last_piece_length_bytes);
    const first = try info(torrent, 0);
    const last = try info(torrent, 1);
    try std.testing.expectEqual(@as(u32, 2), last.file_index);
    try std.testing.expectEqual(@as(u64, 3), last.storage_offset_bytes);
    try std.testing.expectEqual(@as(u32, 3), first.length_bytes);
    try verify(torrent, first, "abc");
    try verify(torrent, last, "de");
    try std.testing.expectError(error.HashMismatch, verify(torrent, first, "bad"));
    try std.testing.expectError(error.InvalidLength, verify(torrent, last, "def"));
    try std.testing.expectError(error.InvalidPieceIndex, info(torrent, 2));
    var forged = last;
    forged.storage_offset_bytes = 16384;
    try std.testing.expectError(error.InvalidMetadata, verify(torrent, forged, "de"));
}

test "v2 layout: malformed spans ranges totals and capacities fail before I/O" {
    var fixture: TestFixture = .{};
    var torrent = try fixture.init();
    fixture.files[0].pieces_root = .{ .start = 32, .end = 100 };
    try std.testing.expectError(error.InvalidMetadataSpan, validate(torrent));
    _ = try fixture.init();
    fixture.files[2].piece_start = 0;
    try std.testing.expectError(error.InvalidMetadata, validate(torrent));
    _ = try fixture.init();
    torrent.length_bytes = 6;
    try std.testing.expectError(error.InvalidMetadata, validate(torrent));
    torrent = try fixture.init();
    torrent.piece_length_bytes = 2 * piece_bytes_max;
    try std.testing.expectError(error.PieceTooLarge, validate(torrent));
}

test "v2 layout: authenticated large-file layers validate the short final piece" {
    var fixture: TestFixture = .{};
    var torrent = try fixture.init();
    const bytes: [16385]u8 = @splat(7);
    fixture.source[0..32].* = try merkle.root(&bytes);
    fixture.source[32..64].* = try merkle.root(bytes[0..16384]);
    fixture.source[64..96].* = try merkle.root(bytes[16384..]);
    fixture.files[0].length_bytes = bytes.len;
    fixture.files[0].piece_count = 2;
    fixture.files[0].piece_layer = .{ .start = 32, .end = 96 };
    torrent.files = fixture.files[0..1];
    torrent.length_bytes = bytes.len;
    try validate(torrent);
    try verify(torrent, try info(torrent, 0), bytes[0..16384]);
    try verify(torrent, try info(torrent, 1), bytes[16384..]);
    fixture.source[32] ^= 1;
    try std.testing.expectError(error.MerkleRootMismatch, validate(torrent));
}

test "v2 layout: hostile tables never expose unchecked piece spans" {
    try std.testing.fuzz({}, fuzz_layout, .{});
}

fn fuzz_layout(_: void, smith: *std.testing.Smith) !void {
    var fixture: TestFixture = .{};
    var torrent = try fixture.init();
    const index = smith.index(fixture.files.len);
    if (smith.value(bool)) fixture.files[index].piece_start = smith.value(u32);
    if (smith.value(bool)) fixture.files[index].piece_count = smith.value(u32);
    if (smith.value(bool)) fixture.files[index].length_bytes = smith.value(u64);
    if (smith.value(bool)) fixture.files[index].pieces_root = .{
        .start = smith.value(u32),
        .end = smith.value(u32),
    };
    if (smith.value(bool)) torrent.piece_count = smith.value(u32);
    if (smith.value(bool)) torrent.aligned_length_bytes = smith.value(u64);
    validate(torrent) catch return;
    const layout = try layout_for(torrent);
    try layout.validate();
    for (0..torrent.piece_count) |piece_index| {
        const piece = try info(torrent, @intCast(piece_index));
        try std.testing.expect(piece.file_index < torrent.files.len);
        try std.testing.expect(piece.length_bytes <= torrent.piece_length_bytes);
        try std.testing.expect(piece.storage_offset_bytes <= torrent.length_bytes);
        const remaining = torrent.length_bytes - piece.storage_offset_bytes;
        try std.testing.expect(piece.length_bytes <= remaining);
    }
}

test "v2 layout: hybrid integrity checks SHA1 zero padding and SHA256 independently" {
    var fixture: TestFixture = .{};
    var torrent = try fixture.init();
    var source: [104]u8 = undefined;
    @memcpy(source[0..64], fixture.source[0..64]);
    _ = try std.fmt.hexToBytes(
        source[64..104],
        "8f68185cd5294a2579316f22dd911acb4a7c18dc600ccd1b71569232d01d110bc63e906beab04d8c",
    );
    torrent.source = &source;
    torrent.hybrid = .{
        .info_hash = @splat(0),
        .pieces = .{ .start = 64, .end = 104 },
        .length_bytes = 16386,
    };
    try validate(torrent);
    try verify(torrent, try info(torrent, 0), "abc");
    try verify(torrent, try info(torrent, 1), "de");
    source[64] ^= 1;
    const first = try info(torrent, 0);
    try std.testing.expectError(error.HybridInconsistent, verify(torrent, first, "abc"));
    try std.testing.expectError(error.HashMismatch, verify(torrent, first, "abd"));
    source[64] ^= 1;
    torrent.hybrid.?.length_bytes = 32768;
    const last = try info(torrent, 1);
    try std.testing.expectError(error.HybridInconsistent, verify(torrent, last, "de"));
    _ = try std.fmt.hexToBytes(source[84..104], "6f26623a8698bbb40df488c2f08c4e06fe661446");
    try validate(torrent);
    try verify(torrent, try info(torrent, 1), "de");
    torrent.hybrid.?.pieces.end = 105;
    try std.testing.expectError(error.InvalidMetadata, validate(torrent));
    torrent.hybrid.?.pieces.end = 104;
    torrent.hybrid.?.length_bytes = 16385;
    try std.testing.expectError(error.InvalidMetadata, validate(torrent));
}

test "v2 layout: binary file lookup matches the linear piece table across empty files" {
    var fixture: TestFixture = .{};
    var torrent = try fixture.init();
    for (0..torrent.piece_count) |position| {
        const index: u32 = @intCast(position);
        const linear = try info_native(torrent, index);
        try std.testing.expectEqual(linear.file_index, try file_of_piece(torrent, index));
        try std.testing.expectEqual(linear.length_bytes, try piece_length_native(torrent, index));
    }
    try std.testing.expectError(error.InvalidPieceIndex, file_of_piece(torrent, 2));
    try std.testing.expectError(error.InvalidPieceIndex, piece_length_native(torrent, 2));
    torrent.piece_count = 3;
    try std.testing.expectError(error.InvalidMetadata, file_of_piece(torrent, 2));
}

test "v2 layout: explicit native geometry keeps portable admission at one MiB" {
    var fixture: TestFixture = .{};
    var torrent = try fixture.init();
    torrent.piece_length_bytes = native_piece_bytes_max;
    torrent.aligned_length_bytes = @as(u64, torrent.piece_count) * native_piece_bytes_max;
    try validate_native(torrent);
    const piece = try info_native(torrent, 0);
    const native_layout = try layout_for_native(torrent);
    try std.testing.expectEqual(@as(u32, native_piece_bytes_max), native_layout.piece_length_bytes);
    try std.testing.expectEqual(@as(u32, 3), piece.length_bytes);
    const root = try expected_piece_root_native(torrent, piece);
    try std.testing.expectEqualSlices(u8, fixture.source[0..32], &root);
    try std.testing.expectEqual(@as(u32, 3), try upload_length_native(torrent, piece));
    try std.testing.expectError(error.PieceTooLarge, validate(torrent));
    try std.testing.expectError(error.PieceTooLarge, layout_for(torrent));
    try std.testing.expectError(error.PieceTooLarge, info(torrent, 0));
    try std.testing.expectError(error.PieceTooLarge, expected_piece_root(torrent, piece));
    try std.testing.expectError(error.PieceTooLarge, upload_length(torrent, piece));
    torrent.piece_length_bytes *= 2;
    try std.testing.expectError(error.PieceTooLarge, validate_native(torrent));
}

test "v2 layout: pieces beyond four GiB keep u64 file and storage offsets" {
    const large_bytes: u64 = (5 << 30) + 3;
    const piece_bytes: u64 = 1 << 20;
    const large_pieces: u32 = @intCast(large_bytes / piece_bytes + 1);
    const files = [_]metainfo.File{
        .{
            .length_bytes = large_bytes,
            .piece_start = 0,
            .piece_count = large_pieces,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = null,
        },
        .{
            .length_bytes = 10,
            .piece_start = large_pieces,
            .piece_count = 1,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = null,
        },
    };
    const torrent: metainfo.Torrent = .{
        .source = "",
        .files = &files,
        .path_components = &.{},
        .info = .{},
        .name = .{},
        .announce = .{},
        .info_hash = @splat(0),
        .piece_length_bytes = piece_bytes,
        .length_bytes = large_bytes + 10,
        .aligned_length_bytes = (large_pieces + 1) * piece_bytes,
        .piece_count = large_pieces + 1,
        .private_torrent = false,
    };
    const tail = try info(torrent, large_pieces - 1);
    try std.testing.expectEqual(@as(u64, large_pieces - 1), tail.file_piece_index);
    try std.testing.expectEqual(@as(u64, 5 << 30), tail.storage_offset_bytes);
    try std.testing.expectEqual(@as(u32, 3), tail.length_bytes);
    const beyond = try info(torrent, 4097);
    try std.testing.expectEqual(@as(u64, 4097) << 20, beyond.storage_offset_bytes);
    const next = try info(torrent, large_pieces);
    try std.testing.expectEqual(@as(u32, 1), next.file_index);
    try std.testing.expectEqual(large_bytes, next.storage_offset_bytes);
    try std.testing.expectEqual(@as(u32, 10), next.length_bytes);
}
