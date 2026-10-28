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
    InvalidPath,
    InvalidFileMode,
    UnsupportedFormat,
};

pub const File = struct {
    length_bytes: u64,
    path_components_start: u32,
    path_components_count: u32,
};

pub const Buffers = struct {
    nodes: []bencode.Node,
    files: []File,
    path_components: []bencode.Span,
};

pub const Torrent = struct {
    source: []const u8,
    files: []const File,
    path_components: []const bencode.Span,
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
    buffers: Buffers,
) ParseError!Torrent {
    const tree = try bencode.parse_with_buffer(source, buffers.nodes, .{});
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

    const layout = try read_file_layout(tree, info_index, buffers);
    const name = try string_field(tree, info_index, "name");
    try validate_path_component(tree, name);
    const length_bytes = layout.length_bytes;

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
        .files = buffers.files[0..layout.files_count],
        .path_components = buffers.path_components[0..layout.path_components_count],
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

const FilesSummary = struct {
    files_count: u32,
    path_components_count: u32,
    length_bytes: u64,
};

fn read_file_layout(
    tree: bencode.Tree,
    info_index: bencode.NodeIndex,
    buffers: Buffers,
) ParseError!FilesSummary {
    const has_length = tree.get(info_index, "length") != null;
    const has_files = tree.get(info_index, "files") != null;
    if (has_length == has_files) return error.InvalidFileMode;

    if (has_files) return read_files(tree, info_index, buffers);

    const length = try integer_field(tree, info_index, "length");
    if (length < 0) return error.InvalidLength;

    if (buffers.files.len == 0 or buffers.path_components.len == 0) {
        return error.BufferTooSmall;
    }

    const name = try string_field(tree, info_index, "name");
    const length_bytes: u64 = @intCast(length);
    buffers.files[0] = .{
        .length_bytes = length_bytes,
        .path_components_start = 0,
        .path_components_count = 1,
    };
    buffers.path_components[0] = name;

    return .{
        .files_count = 1,
        .path_components_count = 1,
        .length_bytes = length_bytes,
    };
}

fn read_files(
    tree: bencode.Tree,
    info_index: bencode.NodeIndex,
    buffers: Buffers,
) ParseError!FilesSummary {
    const files = try required_node(tree, info_index, "files");
    if (files.data != .list) return error.InvalidFieldType;
    if (files.child_count == 0) return error.InvalidFileMode;
    if (files.child_count > buffers.files.len) return error.BufferTooSmall;

    var current = files.first_child;
    var path_components_count: u32 = 0;
    var length_bytes: u64 = 0;

    for (0..files.child_count) |index| {
        const file = tree.get_node(current) orelse
            return error.InvalidFieldType;
        if (file.data != .dict) return error.InvalidFieldType;

        const length = try integer_field(tree, current, "length");
        if (length < 0) return error.InvalidLength;
        const file_length_bytes: u64 = @intCast(length);

        const total = @addWithOverflow(length_bytes, file_length_bytes);
        if (total[1] != 0) return error.Overflow;

        const path_count = try read_path(
            tree,
            current,
            buffers.path_components[path_components_count..],
        );
        const path_total = @addWithOverflow(path_components_count, path_count);
        if (path_total[1] != 0) return error.Overflow;

        buffers.files[index] = .{
            .length_bytes = file_length_bytes,
            .path_components_start = path_components_count,
            .path_components_count = path_count,
        };

        length_bytes = total[0];
        path_components_count = path_total[0];
        current = file.next_sibling;
    }

    return .{
        .files_count = files.child_count,
        .path_components_count = path_components_count,
        .length_bytes = length_bytes,
    };
}

fn read_path(
    tree: bencode.Tree,
    file_index: bencode.NodeIndex,
    path_buffer: []bencode.Span,
) ParseError!u32 {
    const path = try required_node(tree, file_index, "path");
    if (path.data != .list) return error.InvalidFieldType;
    if (path.child_count == 0) return error.InvalidPath;
    if (path.child_count > path_buffer.len) return error.BufferTooSmall;

    var current = path.first_child;
    for (0..path.child_count) |index| {
        const component = tree.get_node(current) orelse
            return error.InvalidFieldType;
        if (component.data != .string) return error.InvalidFieldType;

        const span = component.data.string;
        try validate_path_component(tree, span);
        path_buffer[index] = span;
        current = component.next_sibling;
    }

    return path.child_count;
}

fn validate_path_component(
    tree: bencode.Tree,
    span: bencode.Span,
) ParseError!void {
    try validate_text(tree, span);
    const bytes = tree.bytes(span) orelse return error.InvalidPath;

    if (std.mem.eql(u8, bytes, ".") or std.mem.eql(u8, bytes, "..")) {
        return error.InvalidPath;
    }

    for (bytes) |byte| {
        switch (byte) {
            0, '/', '\\', ':' => return error.InvalidPath,
            else => {},
        }
    }
}

test "torrent: metadata borrows source and outlives node scratch" {
    const info = "d6:lengthi5e4:name5:a.txt12:piece lengthi4e6:pieces40:" ++
        "0123456789012345678901234567890123456789e";
    const source = "d8:announce14:http://tracker4:info" ++ info ++ "e";
    var nodes: [32]bencode.Node = undefined;
    var files: [2]File = undefined;
    var path_components: [2]bencode.Span = undefined;
    const torrent = try parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &path_components,
    });
    _ = try bencode.parse_with_buffer("i42e", &nodes, .{});

    try std.testing.expectEqual(@as(usize, 1), torrent.files.len);
    try std.testing.expectEqual(@as(usize, 1), torrent.path_components.len);
    try std.testing.expectEqual(@intFromPtr(&files[0]), @intFromPtr(torrent.files.ptr));
    try std.testing.expectEqual(
        @intFromPtr(&path_components[0]),
        @intFromPtr(torrent.path_components.ptr),
    );
    try std.testing.expectEqual(@as(u64, 5), torrent.files[0].length_bytes);
    try std.testing.expectEqual(@as(u32, 0), torrent.files[0].path_components_start);
    try std.testing.expectEqual(@as(u32, 1), torrent.files[0].path_components_count);
    try std.testing.expectEqualDeep(torrent.name, torrent.path_components[0]);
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
    var files: [2]File = undefined;
    var path_components: [2]bencode.Span = undefined;
    const empty = try parse(
        "d8:announce1:x4:infod6:lengthi0e4:name1:x12:piece lengthi4e6:pieces0:ee",
        .{ .nodes = &nodes, .files = &files, .path_components = &path_components },
    );
    try std.testing.expectEqual(@as(u32, 0), empty.piece_count());
    const large = try parse(
        "d8:announce1:x4:infod6:lengthi9223372036854775807e4:name1:x" ++
            "12:piece lengthi9223372036854775807e6:pieces20:01234567890123456789ee",
        .{ .nodes = &nodes, .files = &files, .path_components = &path_components },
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
        .{ "d8:announce1:x4:infod5:filesleee", error.InvalidFileMode },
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
    var files: [2]File = undefined;
    var path_components: [2]bencode.Span = undefined;
    inline for (cases) |case| {
        try std.testing.expectError(case[1], parse(case[0], .{
            .nodes = &nodes,
            .files = &files,
            .path_components = &path_components,
        }));
    }
}

test "torrent: propagates bencode errors and resource exhaustion" {
    var nodes: [32]bencode.Node = undefined;
    var files: [2]File = undefined;
    var path_components: [2]bencode.Span = undefined;
    try std.testing.expectError(error.UnexpectedEof, parse("d", .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &path_components,
    }));
    try std.testing.expectError(error.Overflow, parse("i9223372036854775808e", .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &path_components,
    }));
    var small_nodes: [2]bencode.Node = undefined;
    try std.testing.expectError(error.BufferTooSmall, parse("d1:ai1ee", .{
        .nodes = &small_nodes,
        .files = &files,
        .path_components = &path_components,
    }));
    var nested: [(bencode.depth_max + 1) * 2]u8 = undefined;
    @memset(nested[0 .. bencode.depth_max + 1], 'l');
    @memset(nested[bencode.depth_max + 1 ..], 'e');
    var depth_nodes: [bencode.depth_max + 2]bencode.Node = undefined;
    try std.testing.expectError(error.NestingTooDeep, parse(&nested, .{
        .nodes = &depth_nodes,
        .files = &files,
        .path_components = &path_components,
    }));
}

test "torrent: file and path buffers must hold the single file" {
    const source = "d8:announce1:x4:infod6:lengthi0e4:name1:x" ++
        "12:piece lengthi4e6:pieces0:ee";
    var nodes: [32]bencode.Node = undefined;
    var files: [1]File = undefined;
    var path_components: [1]bencode.Span = undefined;
    try std.testing.expectError(error.BufferTooSmall, parse(source, .{
        .nodes = &nodes,
        .files = files[0..0],
        .path_components = &path_components,
    }));
    try std.testing.expectError(error.BufferTooSmall, parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = path_components[0..0],
    }));
    const torrent = try parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &path_components,
    });
    try std.testing.expectEqual(@as(usize, 1), torrent.files.len);
}

test "torrent: path components borrow source without overwriting unused buffer" {
    const source = "d4:pathl5:album5:a.mp3ee";
    var nodes: [16]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer(source, &nodes, .{});
    const sentinel = bencode.Span{ .start = 123, .end = 456 };
    var components = [_]bencode.Span{ sentinel, sentinel, sentinel };
    const count = try read_path(tree, tree.root_index, &components);
    try std.testing.expectEqual(@as(u32, 2), count);
    try std.testing.expectEqualStrings("album", tree.bytes(components[0]).?);
    try std.testing.expectEqualStrings("a.mp3", tree.bytes(components[1]).?);
    try std.testing.expectEqualDeep(sentinel, components[2]);
    try std.testing.expectEqual(
        @intFromPtr(source.ptr) + components[0].start,
        @intFromPtr(tree.bytes(components[0]).?.ptr),
    );
    const exact_count = try read_path(tree, tree.root_index, components[0..2]);
    try std.testing.expectEqual(count, exact_count);
}

test "torrent: path rejects invalid shape and components" {
    const cases = .{
        .{ "de", error.MissingField },
        .{ "d4:path1:xe", error.InvalidFieldType },
        .{ "d4:pathlee", error.InvalidPath },
        .{ "d4:pathli1eee", error.InvalidFieldType },
        .{ "d4:pathl0:ee", error.InvalidText },
        .{ "d4:pathl1:\xffee", error.InvalidText },
        .{ "d4:pathl1:.ee", error.InvalidPath },
        .{ "d4:pathl2:..ee", error.InvalidPath },
        .{ "d4:pathl3:a/bee", error.InvalidPath },
        .{ "d4:pathl3:a\\bee", error.InvalidPath },
        .{ "d4:pathl3:a:bee", error.InvalidPath },
        .{ "d4:pathl3:a\x00bee", error.InvalidPath },
    };
    var nodes: [16]bencode.Node = undefined;
    var components: [2]bencode.Span = undefined;
    inline for (cases) |case| {
        const tree = try bencode.parse_with_buffer(case[0], &nodes, .{});
        try std.testing.expectError(case[1], read_path(tree, tree.root_index, &components));
    }
}

test "torrent: insufficient path capacity is rejected before writing" {
    var nodes: [16]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer("d4:pathl5:album5:a.mp3ee", &nodes, .{});
    const sentinel = bencode.Span{ .start = 123, .end = 456 };
    var components = [_]bencode.Span{sentinel};
    try std.testing.expectError(
        error.BufferTooSmall,
        read_path(tree, tree.root_index, &components),
    );
    try std.testing.expectEqualDeep(sentinel, components[0]);
    try std.testing.expectError(
        error.BufferTooSmall,
        read_path(tree, tree.root_index, components[0..0]),
    );
}

test "torrent: files preserve order and share the flat path buffer" {
    const source = "d5:filesl" ++
        "d6:lengthi100e4:pathl5:album5:a.mp3ee" ++
        "d6:lengthi0e4:pathl5:b.mp3ee" ++ "ee";
    var nodes: [32]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer(source, &nodes, .{});
    var files: [2]File = undefined;
    var components: [3]bencode.Span = undefined;
    const summary = try read_files(tree, tree.root_index, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &components,
    });
    try std.testing.expectEqualDeep(FilesSummary{
        .files_count = 2,
        .path_components_count = 3,
        .length_bytes = 100,
    }, summary);
    try std.testing.expectEqualDeep(File{
        .length_bytes = 100,
        .path_components_start = 0,
        .path_components_count = 2,
    }, files[0]);
    try std.testing.expectEqualDeep(File{
        .length_bytes = 0,
        .path_components_start = 2,
        .path_components_count = 1,
    }, files[1]);
    try std.testing.expectEqualStrings("album", tree.bytes(components[0]).?);
    try std.testing.expectEqualStrings("a.mp3", tree.bytes(components[1]).?);
    try std.testing.expectEqualStrings("b.mp3", tree.bytes(components[2]).?);
}

test "torrent: files reject invalid entries and total length overflow" {
    const cases = .{
        .{ "de", error.MissingField },
        .{ "d5:filesi1ee", error.InvalidFieldType },
        .{ "d5:fileslee", error.InvalidFileMode },
        .{ "d5:filesli1eee", error.InvalidFieldType },
        .{ "d5:filesldeee", error.MissingField },
        .{ "d5:filesld6:length1:xeee", error.InvalidFieldType },
        .{ "d5:filesld6:lengthi-1eeee", error.InvalidLength },
        .{ "d5:filesld6:lengthi1eeee", error.MissingField },
        .{ "d5:filesld6:lengthi1e4:pathl2:..eeee", error.InvalidPath },
        .{
            "d5:filesl" ++
                "d6:lengthi9223372036854775807e4:pathl1:aee" ++
                "d6:lengthi9223372036854775807e4:pathl1:bee" ++
                "d6:lengthi2e4:pathl1:cee" ++ "ee",
            error.Overflow,
        },
    };
    var nodes: [32]bencode.Node = undefined;
    var files: [3]File = undefined;
    var components: [3]bencode.Span = undefined;
    inline for (cases) |case| {
        const tree = try bencode.parse_with_buffer(case[0], &nodes, .{});
        try std.testing.expectError(case[1], read_files(tree, tree.root_index, .{
            .nodes = &nodes,
            .files = &files,
            .path_components = &components,
        }));
    }
}

test "torrent: files enforce file capacity and remaining path capacity" {
    const source = "d5:filesl" ++
        "d6:lengthi1e4:pathl1:aee" ++
        "d6:lengthi2e4:pathl1:b1:cee" ++ "ee";
    var nodes: [32]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer(source, &nodes, .{});
    var files: [2]File = undefined;
    var components: [3]bencode.Span = undefined;
    try std.testing.expectError(error.BufferTooSmall, read_files(tree, tree.root_index, .{
        .nodes = &nodes,
        .files = files[0..1],
        .path_components = &components,
    }));
    try std.testing.expectError(error.BufferTooSmall, read_files(tree, tree.root_index, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = components[0..2],
    }));
    const summary = try read_files(tree, tree.root_index, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &components,
    });
    try std.testing.expectEqual(@as(u64, 3), summary.length_bytes);
    try std.testing.expectEqual(@as(u32, 3), summary.path_components_count);
}

test "torrent: multi-file parsing validates pieces across file boundaries" {
    const source = "d8:announce1:x4:infod5:filesl" ++
        "d6:lengthi3e4:pathl5:album1:aee" ++
        "d6:lengthi2e4:pathl1:bee" ++
        "e4:name4:root12:piece lengthi4e6:pieces40:" ++
        "0123456789012345678901234567890123456789ee";
    var nodes: [32]bencode.Node = undefined;
    var files: [3]File = undefined;
    var components: [4]bencode.Span = undefined;
    const torrent = try parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &components,
    });
    _ = try bencode.parse_with_buffer("i42e", &nodes, .{});
    try std.testing.expectEqual(@as(u64, 5), torrent.length_bytes);
    try std.testing.expectEqual(@as(u32, 2), torrent.piece_count());
    try std.testing.expectEqual(@as(usize, 2), torrent.files.len);
    try std.testing.expectEqual(@as(usize, 3), torrent.path_components.len);
    try std.testing.expectEqualDeep(File{
        .length_bytes = 2,
        .path_components_start = 2,
        .path_components_count = 1,
    }, torrent.files[1]);
    const last_component = torrent.path_components[2];
    try std.testing.expectEqualStrings(
        "b",
        torrent.source[last_component.start..last_component.end],
    );
    try std.testing.expectEqualStrings(
        "70aa837b28130768400c24b777f5d082725e5be2",
        &std.fmt.bytesToHex(&torrent.info_hash, .lower),
    );
}

test "torrent: multi-file parsing rejects mismatched pieces and unsafe root names" {
    const cases = .{
        .{
            "d8:announce1:x4:infod5:filesld6:lengthi1e4:pathl1:aeee" ++
                "4:name4:root12:piece lengthi4e6:pieces0:ee",
            error.InvalidPieces,
        },
        .{
            "d8:announce1:x4:infod5:filesld6:lengthi0e4:pathl1:aeee" ++
                "4:name2:..12:piece lengthi4e6:pieces0:ee",
            error.InvalidPath,
        },
        .{
            "d8:announce1:x4:infod6:lengthi0e4:name2:.." ++
                "12:piece lengthi4e6:pieces0:ee",
            error.InvalidPath,
        },
    };
    var nodes: [32]bencode.Node = undefined;
    var files: [1]File = undefined;
    var components: [1]bencode.Span = undefined;
    inline for (cases) |case| {
        try std.testing.expectError(case[1], parse(case[0], .{
            .nodes = &nodes,
            .files = &files,
            .path_components = &components,
        }));
    }
}

const fuzz_templates = [_][]const u8{
    "d8:announce1:x4:infod6:lengthi1e4:name1:x" ++
        "12:piece lengthi4e6:pieces20:01234567890123456789ee",
    "d8:announce1:x4:infod5:filesl" ++
        "d6:lengthi3e4:pathl5:album1:aee" ++
        "d6:lengthi2e4:pathl1:bee" ++
        "e4:name4:root12:piece lengthi4e6:pieces40:" ++
        "0123456789012345678901234567890123456789ee",
};

const Mutation = enum {
    unchanged,
    truncate,
    replace,
    append,
};

test "torrent: fuzz mutations of valid metadata" {
    for (fuzz_templates) |source| {
        try check_fuzz_input(source, false);
    }

    try std.testing.fuzz({}, fuzz_mutated_torrent, .{});
}

fn fuzz_mutated_torrent(_: void, smith: *std.testing.Smith) !void {
    const template = fuzz_templates[smith.index(fuzz_templates.len)];
    const mutation = smith.value(Mutation);

    var source_buffer: [512]u8 = undefined;
    std.debug.assert(template.len < source_buffer.len);
    @memcpy(source_buffer[0..template.len], template);
    var source_len: usize = template.len;

    switch (mutation) {
        .unchanged => {},
        .truncate => {
            source_len = smith.index(template.len + 1);
        },
        .replace => {
            source_buffer[smith.index(template.len)] = smith.value(u8);
        },
        .append => {
            source_buffer[source_len] = smith.value(u8);
            source_len += 1;
        },
    }

    try check_fuzz_input(
        source_buffer[0..source_len],
        mutation != .unchanged,
    );
}

fn check_fuzz_input(source: []const u8, rejection_allowed: bool) !void {
    var nodes: [256]bencode.Node = undefined;
    var files: [32]File = undefined;
    var path_components: [128]bencode.Span = undefined;

    const torrent = parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &path_components,
    }) catch |err| {
        if (!rejection_allowed) return err;
        return;
    };

    try check_fuzz_torrent(torrent);
}

fn check_fuzz_span(source: []const u8, span: bencode.Span) !void {
    try std.testing.expect(span.start <= span.end);
    try std.testing.expect(span.end <= source.len);
}

fn check_fuzz_torrent(torrent: Torrent) !void {
    try check_fuzz_span(torrent.source, torrent.announce);
    try check_fuzz_span(torrent.source, torrent.name);
    try check_fuzz_span(torrent.source, torrent.pieces);

    try std.testing.expect(torrent.files.len > 0);
    try std.testing.expect(torrent.piece_length_bytes > 0);

    var length_bytes: u64 = 0;
    for (torrent.files) |file| {
        const total = @addWithOverflow(length_bytes, file.length_bytes);
        try std.testing.expectEqual(@as(u1, 0), total[1]);
        length_bytes = total[0];

        const path_end = @as(u64, file.path_components_start) +
            file.path_components_count;
        try std.testing.expect(file.path_components_count > 0);
        try std.testing.expect(path_end <= torrent.path_components.len);
    }

    try std.testing.expectEqual(torrent.length_bytes, length_bytes);

    for (torrent.path_components) |span| {
        try check_fuzz_span(torrent.source, span);
        try std.testing.expect(span.start < span.end);
    }

    const pieces_bytes_len = torrent.pieces.end - torrent.pieces.start;
    try std.testing.expectEqual(@as(u32, 0), pieces_bytes_len % hash_bytes_len);

    const pieces_expected = length_bytes / torrent.piece_length_bytes +
        @intFromBool(length_bytes % torrent.piece_length_bytes != 0);
    try std.testing.expectEqual(pieces_expected, @as(u64, torrent.piece_count()));
}

test "torrent: fuzz generated single-file metadata" {
    try std.testing.fuzz({}, fuzz_single_file, .{});
}

fn fuzz_single_file(_: void, smith: *std.testing.Smith) !void {
    const length_bytes = smith.valueRangeAtMost(u32, 0, 1024);
    const piece_length_bytes = smith.valueRangeAtMost(u32, 1, 256);

    const piece_count_expected = length_bytes / piece_length_bytes +
        @intFromBool(length_bytes % piece_length_bytes != 0);

    var source_buffer: [24 * 1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source_buffer);

    try writer.print(
        "d8:announce1:x4:infod6:lengthi{d}e4:name5:a.txt" ++
            "12:piece lengthi{d}e6:pieces{d}:",
        .{
            length_bytes,
            piece_length_bytes,
            piece_count_expected * hash_bytes_len,
        },
    );

    for (0..piece_count_expected) |_| {
        try writer.writeAll("01234567890123456789");
    }
    try writer.writeAll("ee");

    const source = writer.buffered();
    var nodes: [16]bencode.Node = undefined;
    var files: [1]File = undefined;
    var path_components: [1]bencode.Span = undefined;

    const torrent = try parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &path_components,
    });

    try check_fuzz_torrent(torrent);
    try std.testing.expectEqual(@as(u64, length_bytes), torrent.length_bytes);
    try std.testing.expectEqual(
        @as(u64, piece_length_bytes),
        torrent.piece_length_bytes,
    );
    try std.testing.expectEqual(piece_count_expected, torrent.piece_count());
    try std.testing.expectEqual(@as(usize, 1), torrent.files.len);
    try std.testing.expectEqual(
        @as(u64, length_bytes),
        torrent.files[0].length_bytes,
    );
    try std.testing.expectEqualStrings(
        "a.txt",
        source[torrent.name.start..torrent.name.end],
    );
}

const fuzz_path_alphabet = "abcdefghijklmnopqrstuvwxyz012345";

test "torrent: fuzz generated multi-file metadata" {
    try std.testing.fuzz({}, fuzz_multi_file, .{});
}

fn fuzz_multi_file(_: void, smith: *std.testing.Smith) !void {
    const files_count = smith.valueRangeAtMost(u32, 1, 8);
    const piece_length_bytes = smith.valueRangeAtMost(u32, 1, 256);
    var expected_files: [8]File = undefined;
    var length_bytes: u64 = 0;
    var components_count: u32 = 0;

    var source_buffer: [24 * 1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source_buffer);
    try writer.writeAll("d8:announce1:x4:infod5:filesl");

    for (expected_files[0..files_count]) |*file| {
        file.* = .{
            .length_bytes = smith.valueRangeAtMost(u32, 0, 128),
            .path_components_start = components_count,
            .path_components_count = smith.valueRangeAtMost(u32, 1, 4),
        };
        length_bytes += file.length_bytes;
        try writer.print("d6:lengthi{d}e4:pathl", .{file.length_bytes});
        for (0..file.path_components_count) |_| {
            try writer.print("1:{c}", .{fuzz_path_alphabet[components_count]});
            components_count += 1;
        }
        try writer.writeAll("ee");
    }

    var remaining_bytes = length_bytes;
    var piece_count_expected: u32 = 0;
    while (remaining_bytes > 0) {
        remaining_bytes -= @min(remaining_bytes, piece_length_bytes);
        piece_count_expected += 1;
    }
    try writer.print(
        "e4:name4:root12:piece lengthi{d}e6:pieces{d}:",
        .{ piece_length_bytes, piece_count_expected * hash_bytes_len },
    );
    for (0..piece_count_expected) |_| {
        try writer.writeAll("01234567890123456789");
    }
    try writer.writeAll("ee");

    var nodes: [128]bencode.Node = undefined;
    var files: [8]File = undefined;
    var path_components: [32]bencode.Span = undefined;
    const torrent = try parse(writer.buffered(), .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &path_components,
    });

    try check_fuzz_torrent(torrent);
    try std.testing.expectEqual(length_bytes, torrent.length_bytes);
    try std.testing.expectEqual(
        @as(u64, piece_length_bytes),
        torrent.piece_length_bytes,
    );
    try std.testing.expectEqual(piece_count_expected, torrent.piece_count());
    try check_fuzz_multi_file(torrent, expected_files[0..files_count]);
    try check_fuzz_buffer_capacities(torrent);
    try check_fuzz_piece_count_mutations(torrent);
}

fn check_fuzz_piece_count_mutations(torrent: Torrent) !void {
    const pieces_count = torrent.piece_count();

    if (pieces_count > 0) {
        try check_fuzz_invalid_piece_count(torrent, pieces_count - 1);
    }
    try check_fuzz_invalid_piece_count(torrent, pieces_count + 1);
}

fn check_fuzz_invalid_piece_count(
    torrent: Torrent,
    pieces_count: u32,
) !void {
    const source = torrent.source;
    const pieces = source[torrent.pieces.start..torrent.pieces.end];
    const pieces_bytes_len = pieces_count * hash_bytes_len;

    var length_start: usize = torrent.pieces.start - 1;
    while (length_start > 0 and std.ascii.isDigit(source[length_start - 1])) {
        length_start -= 1;
    }

    var source_buffer: [24 * 1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source_buffer);
    try writer.writeAll(source[0..length_start]);
    try writer.print("{d}:", .{pieces_bytes_len});

    if (pieces_bytes_len < pieces.len) {
        try writer.writeAll(pieces[0..pieces_bytes_len]);
    } else {
        try writer.writeAll(pieces);
        try writer.writeAll("01234567890123456789");
    }
    try writer.writeAll(source[torrent.pieces.end..]);

    var nodes: [128]bencode.Node = undefined;
    var files: [8]File = undefined;
    var path_components: [32]bencode.Span = undefined;
    try std.testing.expectError(
        error.InvalidPieces,
        parse(writer.buffered(), .{
            .nodes = &nodes,
            .files = &files,
            .path_components = &path_components,
        }),
    );
}

fn check_fuzz_multi_file(torrent: Torrent, expected_files: []const File) !void {
    try std.testing.expectEqualDeep(expected_files, torrent.files);
    try std.testing.expectEqualStrings(
        "root",
        torrent.source[torrent.name.start..torrent.name.end],
    );

    var components_count: usize = 0;
    for (expected_files) |file| {
        components_count += file.path_components_count;
    }
    try std.testing.expectEqual(components_count, torrent.path_components.len);

    for (torrent.path_components, 0..) |span, index| {
        try std.testing.expectEqualSlices(
            u8,
            fuzz_path_alphabet[index .. index + 1],
            torrent.source[span.start..span.end],
        );
    }
}

fn check_fuzz_buffer_capacities(expected: Torrent) !void {
    const files_count = expected.files.len;
    const components_count = expected.path_components.len;
    const nodes_count = 8 + 3 * files_count + components_count;

    var nodes: [128]bencode.Node = undefined;
    var files: [8]File = undefined;
    var path_components: [32]bencode.Span = undefined;
    const buffers = Buffers{
        .nodes = nodes[0..nodes_count],
        .files = files[0..files_count],
        .path_components = path_components[0..components_count],
    };

    const actual = try parse(expected.source, buffers);
    try check_fuzz_torrent(actual);
    try std.testing.expectEqualDeep(expected, actual);

    for ([_]usize{ 0, nodes_count - 1 }) |capacity| {
        var limited = buffers;
        limited.nodes = nodes[0..capacity];
        try std.testing.expectError(
            error.BufferTooSmall,
            parse(expected.source, limited),
        );
    }

    for ([_]usize{ 0, files_count - 1 }) |capacity| {
        var limited = buffers;
        limited.files = files[0..capacity];
        try std.testing.expectError(
            error.BufferTooSmall,
            parse(expected.source, limited),
        );
    }

    for ([_]usize{ 0, components_count - 1 }) |capacity| {
        var limited = buffers;
        limited.path_components = path_components[0..capacity];
        try std.testing.expectError(
            error.BufferTooSmall,
            parse(expected.source, limited),
        );
    }
}
