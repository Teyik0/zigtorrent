const std = @import("std");
const bencode = @import("bencode.zig");

pub const hash_bytes_len: u32 = 20;

pub const ParseError = bencode.ParseError || error{
    MissingField,
    InvalidFieldType,
    InvalidLength,
    InvalidPieceLength,
    InvalidPieces,
    InvalidText,
    InvalidFileMode,
    UnsupportedFormat,
};

pub const Torrent = struct {
    source: []const u8,
    announce: bencode.Span,
    name: bencode.Span,
    pieces: bencode.Span,
    length_bytes: u64,
    piece_length_bytes: u64,
    info_hash: [hash_bytes_len]u8,

    pub fn piece_count(self: Torrent) u32 {
        return (self.pieces.end - self.pieces.start) / hash_bytes_len;
    }
};

pub fn parse(
    source: []const u8,
    node_buffer: []bencode.Node,
) ParseError!Torrent {
    const tree = try bencode.parse_with_buffer(source, node_buffer, .{});
    const root = tree.root() orelse return error.InvalidFieldType;
    if (root.data != .dict) return error.InvalidFieldType;

    const announce = try string_field(tree, tree.root_index, "announce");
    try validate_text(tree, announce);

    const info_index = tree.get(tree.root_index, "info") orelse
        return error.MissingField;
    const info = tree.get_node(info_index) orelse return error.InvalidFieldType;
    if (info.data != .dict) return error.InvalidFieldType;
    if (tree.get(info_index, "meta version") != null) {
        return error.UnsupportedFormat;
    }

    const has_length = tree.get(info_index, "length") != null;
    const has_files = tree.get(info_index, "files") != null;
    if (has_length == has_files) return error.InvalidFileMode;
    if (has_files) return error.UnsupportedFormat;

    const name = try string_field(tree, info_index, "name");
    try validate_text(tree, name);

    const length = try integer_field(tree, info_index, "length");
    if (length < 0) return error.InvalidLength;
    const length_bytes: u64 = @intCast(length);

    const piece_length = try integer_field(tree, info_index, "piece length");
    if (piece_length <= 0) return error.InvalidPieceLength;
    const piece_length_bytes: u64 = @intCast(piece_length);

    const pieces = try string_field(tree, info_index, "pieces");
    const pieces_bytes = tree.bytes(pieces) orelse return error.InvalidPieces;
    if (pieces_bytes.len % hash_bytes_len != 0) return error.InvalidPieces;

    const piece_count_expected = length_bytes / piece_length_bytes +
        @intFromBool(length_bytes % piece_length_bytes != 0);
    if (pieces_bytes.len / hash_bytes_len != piece_count_expected) {
        return error.InvalidPieces;
    }

    const info_bytes = tree.bytes(info.raw) orelse return error.InvalidFormat;
    var info_hash: [hash_bytes_len]u8 = undefined;
    std.crypto.hash.Sha1.hash(info_bytes, &info_hash, .{});

    return .{
        .source = source,
        .announce = announce,
        .name = name,
        .pieces = pieces,
        .length_bytes = length_bytes,
        .piece_length_bytes = piece_length_bytes,
        .info_hash = info_hash,
    };
}

fn required_node(
    tree: bencode.Tree,
    dict_index: bencode.NodeIndex,
    key: []const u8,
) ParseError!bencode.Node {
    const index = tree.get(dict_index, key) orelse return error.MissingField;
    return tree.get_node(index) orelse return error.InvalidFieldType;
}

fn string_field(
    tree: bencode.Tree,
    dict_index: bencode.NodeIndex,
    key: []const u8,
) ParseError!bencode.Span {
    const node = try required_node(tree, dict_index, key);
    return switch (node.data) {
        .string => |span| span,
        else => error.InvalidFieldType,
    };
}

fn integer_field(
    tree: bencode.Tree,
    dict_index: bencode.NodeIndex,
    key: []const u8,
) ParseError!i64 {
    const node = try required_node(tree, dict_index, key);
    return switch (node.data) {
        .integer => |value| value,
        else => error.InvalidFieldType,
    };
}

fn validate_text(tree: bencode.Tree, span: bencode.Span) ParseError!void {
    const bytes = tree.bytes(span) orelse return error.InvalidText;
    if (bytes.len == 0 or !std.unicode.utf8ValidateSlice(bytes)) {
        return error.InvalidText;
    }
}

test "torrent: metadata borrows source and outlives node scratch" {
    const info = "d6:lengthi5e4:name5:a.txt12:piece lengthi4e6:pieces40:" ++
        "0123456789012345678901234567890123456789e";
    const source = "d8:announce14:http://tracker4:info" ++ info ++ "e";
    var nodes: [32]bencode.Node = undefined;
    const torrent = try parse(source, &nodes);
    _ = try bencode.parse_with_buffer("i42e", &nodes, .{});

    try std.testing.expectEqual(@as(u64, 5), torrent.length_bytes);
    try std.testing.expectEqual(@as(u64, 4), torrent.piece_length_bytes);
    try std.testing.expectEqual(@as(u32, 2), torrent.piece_count());
    try std.testing.expectEqualStrings(
        "a.txt",
        torrent.source[torrent.name.start..torrent.name.end],
    );
    try std.testing.expectEqualStrings(
        "http://tracker",
        torrent.source[torrent.announce.start..torrent.announce.end],
    );
    try std.testing.expectEqual(@intFromPtr(source.ptr), @intFromPtr(torrent.source.ptr));
    var expected_hash: [hash_bytes_len]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &expected_hash, .{});
    try std.testing.expectEqualSlices(u8, &expected_hash, &torrent.info_hash);
}

test "torrent: empty file and maximum supported integer" {
    var nodes: [32]bencode.Node = undefined;
    const empty = try parse(
        "d8:announce1:x4:infod6:lengthi0e4:name1:x12:piece lengthi4e6:pieces0:ee",
        &nodes,
    );
    try std.testing.expectEqual(@as(u32, 0), empty.piece_count());
    const large = try parse(
        "d8:announce1:x4:infod6:lengthi9223372036854775807e4:name1:x" ++
            "12:piece lengthi9223372036854775807e6:pieces20:01234567890123456789ee",
        &nodes,
    );
    try std.testing.expectEqual(@as(u32, 1), large.piece_count());
}

test "torrent: rejects invalid schema" {
    const cases = .{
        .{ "le", error.InvalidFieldType },
        .{ "de", error.MissingField },
        .{ "d8:announcei1ee", error.InvalidFieldType },
        .{ "d8:announce0:e", error.InvalidText },
        .{ "d8:announce1:\xffe", error.InvalidText },
        .{ "d8:announce1:x4:infoi1ee", error.InvalidFieldType },
        .{ "d8:announce1:x4:infodee", error.InvalidFileMode },
        .{ "d8:announce1:x4:infod5:filesle6:lengthi0eee", error.InvalidFileMode },
        .{ "d8:announce1:x4:infod5:filesleee", error.UnsupportedFormat },
        .{ "d8:announce1:x4:infod12:meta versioni2eee", error.UnsupportedFormat },
        .{ "d8:announce1:x4:infod6:lengthi0eee", error.MissingField },
        .{ "d8:announce1:x4:infod6:lengthi0e4:namei1eee", error.InvalidFieldType },
        .{ "d8:announce1:x4:infod6:lengthi-1e4:name1:xee", error.InvalidLength },
        .{ "d8:announce1:x4:infod6:length1:x4:name1:xee", error.InvalidFieldType },
        .{
            "d8:announce1:x4:infod6:lengthi1e4:name1:x12:piece lengthi0eee",
            error.InvalidPieceLength,
        },
        .{
            "d8:announce1:x4:infod6:lengthi1e4:name1:x12:piece lengthi-1eee",
            error.InvalidPieceLength,
        },
        .{
            "d8:announce1:x4:infod6:lengthi1e4:name1:x12:piece lengthi4e6:pieces1:xee",
            error.InvalidPieces,
        },
        .{
            "d8:announce1:x4:infod6:lengthi1e4:name1:x12:piece lengthi4e6:pieces0:ee",
            error.InvalidPieces,
        },
    };
    var nodes: [32]bencode.Node = undefined;
    inline for (cases) |case| {
        try std.testing.expectError(case[1], parse(case[0], &nodes));
    }
}

test "torrent: propagates bencode errors and resource exhaustion" {
    var nodes: [32]bencode.Node = undefined;
    try std.testing.expectError(error.UnexpectedEof, parse("d", &nodes));
    try std.testing.expectError(error.Overflow, parse("i9223372036854775808e", &nodes));
    var small_nodes: [2]bencode.Node = undefined;
    try std.testing.expectError(error.BufferTooSmall, parse("d1:ai1ee", &small_nodes));
    var nested: [(bencode.depth_max + 1) * 2]u8 = undefined;
    @memset(nested[0 .. bencode.depth_max + 1], 'l');
    @memset(nested[bencode.depth_max + 1 ..], 'e');
    var depth_nodes: [bencode.depth_max + 2]bencode.Node = undefined;
    try std.testing.expectError(error.NestingTooDeep, parse(&nested, &depth_nodes));
}
