const std = @import("std");
const bencode = @import("../bencode.zig");
const metainfo = @import("metainfo_v2.zig");
const file_attributes = @import("file_attributes.zig");

pub const Hybrid = struct {
    info_hash: [20]u8,
    pieces: bencode.Span,
    length_bytes: u64,
    files_count: u32 = 0,
};

pub fn parse(
    tree: bencode.Tree,
    info_index: bencode.NodeIndex,
    torrent: metainfo.Torrent,
) !?Hybrid {
    const pieces_index = tree.get(info_index, "pieces");
    const files_index = tree.get(info_index, "files");
    const length_index = tree.get(info_index, "length");
    if (pieces_index == null and files_index == null and length_index == null) return null;
    if (pieces_index == null or (files_index == null) == (length_index == null))
        return error.InvalidHybrid;
    try reject_attributes(tree, info_index);
    const pieces = try string(tree, pieces_index.?);
    if (pieces.end - pieces.start != @as(u64, torrent.piece_count) * 20)
        return error.HybridMismatch;
    const length = if (files_index) |index|
        try multiple_files(tree, index, torrent)
    else
        try single_file(tree, info_index, torrent);
    const partial = @intFromBool(length % torrent.piece_length_bytes != 0);
    const count = length / torrent.piece_length_bytes + partial;
    if (length > torrent.aligned_length_bytes or count != torrent.piece_count)
        return error.HybridMismatch;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(tree.source[torrent.info.start..torrent.info.end], &hash, .{});
    const files_count = if (files_index) |index|
        (tree.get_node(index) orelse return error.InvalidHybrid).child_count
    else
        1;
    return .{
        .info_hash = hash,
        .pieces = pieces,
        .length_bytes = length,
        .files_count = files_count,
    };
}

pub fn legacy_entries_max(files_count: usize) usize {
    return 2 * files_count;
}

pub fn assign_file_indices(
    tree: bencode.Tree,
    info: bencode.NodeIndex,
    files: []metainfo.File,
) !void {
    const index = tree.get(info, "files") orelse {
        if (files.len != 1) return error.HybridMismatch;
        files[0].v1_index = 0;
        return;
    };
    const list = tree.get_node(index) orelse return error.InvalidHybrid;
    if (list.data != .list or list.child_count > legacy_entries_max(files.len))
        return error.InvalidHybrid;
    var current = list.first_child;
    var real: usize = 0;
    for (0..list.child_count) |file_index| {
        const file = tree.get_node(current) orelse return error.InvalidHybrid;
        if (file.data != .dict) return error.InvalidHybrid;
        if (!try padding(tree, current)) {
            if (real == files.len) return error.HybridMismatch;
            files[real].v1_index = @intCast(file_index);
            real += 1;
        }
        current = file.next_sibling;
    }
    if (real != files.len) return error.HybridMismatch;
}

fn single_file(tree: bencode.Tree, info: bencode.NodeIndex, torrent: metainfo.Torrent) !u64 {
    if (torrent.files.len != 1) return error.HybridMismatch;
    const file = torrent.files[0];
    if (file.path_components_count != 1) return error.HybridMismatch;
    const path = torrent.path_components[file.path_components_start];
    if (!equal_text(tree.source, path, torrent.name)) return error.HybridMismatch;
    const extras = try file_attributes.read_extras(tree, info);
    if (extras.attributes.padding or extras.attributes.symlink)
        return error.UnsupportedFileAttributes;
    try match_extras(tree.source, extras, file);
    const index = tree.get(info, "length") orelse return error.InvalidHybrid;
    const length = try integer(tree, index);
    if (length != file.length_bytes) return error.HybridMismatch;
    return length;
}

const Cursor = struct { next_file: usize = 0, offset_bytes: u64 = 0 };

fn multiple_files(tree: bencode.Tree, index: bencode.NodeIndex, torrent: metainfo.Torrent) !u64 {
    const list = tree.get_node(index) orelse return error.InvalidHybrid;
    if (list.data != .list or list.child_count == 0) return error.InvalidHybrid;
    if (list.child_count > legacy_entries_max(torrent.files.len)) return error.TooManyFiles;
    var cursor: Cursor = .{};
    var current = list.first_child;
    for (0..list.child_count) |_| {
        const file = tree.get_node(current) orelse return error.InvalidHybrid;
        if (file.data != .dict) return error.InvalidHybrid;
        try reject_attributes(tree, current);
        const extras = try file_attributes.read_extras(tree, current);
        const length = try entry_length(tree, current, extras);
        if (extras.attributes.padding) {
            const remainder = cursor.offset_bytes % torrent.piece_length_bytes;
            if (remainder == 0 or length != torrent.piece_length_bytes - remainder)
                return error.HybridMismatch;
            try padding_path(tree, current, torrent);
        } else {
            if (cursor.next_file >= torrent.files.len) return error.HybridMismatch;
            const expected = torrent.files[cursor.next_file];
            if (length != expected.length_bytes) return error.HybridMismatch;
            if (length != 0 and cursor.offset_bytes !=
                @as(u64, expected.piece_start) * torrent.piece_length_bytes)
                return error.HybridMismatch;
            const path_index = tree.get(current, "path") orelse return error.InvalidHybrid;
            try match_path(tree, path_index, torrent, expected);
            try match_extras(tree.source, extras, expected);
            cursor.next_file += 1;
        }
        cursor.offset_bytes = std.math.add(u64, cursor.offset_bytes, length) catch
            return error.Overflow;
        if (cursor.offset_bytes > torrent.aligned_length_bytes) return error.HybridMismatch;
        current = file.next_sibling;
    }
    if (cursor.next_file != torrent.files.len) return error.HybridMismatch;
    return cursor.offset_bytes;
}

fn reject_attributes(tree: bencode.Tree, index: bencode.NodeIndex) !void {
    if (tree.get(index, "path.utf-8") != null) return error.UnsupportedFileAttributes;
}

fn padding(tree: bencode.Tree, index: bencode.NodeIndex) !bool {
    return (try file_attributes.read_extras(tree, index)).attributes.padding;
}

fn entry_length(
    tree: bencode.Tree,
    index: bencode.NodeIndex,
    extras: file_attributes.Extras,
) !u64 {
    const length_index = tree.get(index, "length") orelse {
        if (extras.attributes.symlink) return 0;
        return error.InvalidHybrid;
    };
    const length = try integer(tree, length_index);
    if (extras.attributes.symlink and length != 0) return error.InvalidSymlink;
    return length;
}

fn match_extras(source: []const u8, extras: file_attributes.Extras, file: metainfo.File) !void {
    if (!extras.attributes.eql_content(file.attributes)) return error.HybridMismatch;
    const legacy = extras.symlink_path;
    const native = file.symlink_path;
    if (!std.mem.eql(u8, source[legacy.start..legacy.end], source[native.start..native.end]))
        return error.HybridMismatch;
}

fn padding_path(
    tree: bencode.Tree,
    dictionary: bencode.NodeIndex,
    torrent: metainfo.Torrent,
) !void {
    const index = tree.get(dictionary, "path") orelse return;
    const list = tree.get_node(index) orelse return error.InvalidHybrid;
    if (list.data != .list or list.child_count == 0 or list.child_count > metainfo.depth_max)
        return error.InvalidPath;
    var current = list.first_child;
    for (0..list.child_count) |_| {
        const node = tree.get_node(current) orelse return error.InvalidHybrid;
        try validate_component(tree, try string(tree, current));
        current = node.next_sibling;
    }
    for (torrent.files) |file| {
        if (try path_conflicts(tree, index, torrent, file)) return error.HybridMismatch;
    }
}

fn path_conflicts(
    tree: bencode.Tree,
    index: bencode.NodeIndex,
    torrent: metainfo.Torrent,
    file: metainfo.File,
) !bool {
    const list = tree.get_node(index) orelse return error.InvalidHybrid;
    var current = list.first_child;
    const length = @min(list.child_count, file.path_components_count);
    const paths = torrent.path_components[file.path_components_start..][0..length];
    for (paths) |expected| {
        const node = tree.get_node(current) orelse return error.InvalidHybrid;
        if (!equal_text(tree.source, try string(tree, current), expected)) return false;
        current = node.next_sibling;
    }
    return true;
}

fn match_path(
    tree: bencode.Tree,
    index: bencode.NodeIndex,
    torrent: metainfo.Torrent,
    file: metainfo.File,
) !void {
    const list = tree.get_node(index) orelse return error.InvalidHybrid;
    if (list.data != .list or list.child_count != file.path_components_count)
        return error.HybridMismatch;
    var current = list.first_child;
    const start = file.path_components_start;
    for (torrent.path_components[start..][0..file.path_components_count]) |expected| {
        const node = tree.get_node(current) orelse return error.InvalidHybrid;
        const actual = try string(tree, current);
        if (!equal_text(tree.source, actual, expected)) return error.HybridMismatch;
        current = node.next_sibling;
    }
}

fn validate_component(tree: bencode.Tree, span: bencode.Span) !void {
    const bytes = tree.source[span.start..span.end];
    if (bytes.len == 0 or !std.unicode.utf8ValidateSlice(bytes)) return error.InvalidPath;
    if (std.mem.eql(u8, bytes, ".") or std.mem.eql(u8, bytes, "..")) return error.InvalidPath;
    for (bytes) |byte| switch (byte) {
        0, '/', '\\', ':' => return error.InvalidPath,
        else => {},
    };
}

fn string(tree: bencode.Tree, index: bencode.NodeIndex) !bencode.Span {
    const node = tree.get_node(index) orelse return error.InvalidHybrid;
    return switch (node.data) {
        .string => |span| span,
        else => error.InvalidFieldType,
    };
}

fn integer(tree: bencode.Tree, index: bencode.NodeIndex) !u64 {
    const node = tree.get_node(index) orelse return error.InvalidHybrid;
    if (node.data != .integer) return error.InvalidFieldType;
    if (node.data.integer < 0) return error.InvalidLength;
    return @intCast(node.data.integer);
}

fn equal_text(source: []const u8, first: bencode.Span, second: bencode.Span) bool {
    return std.mem.eql(u8, source[first.start..first.end], source[second.start..second.end]);
}

const Fixture = struct {
    single: bool = false,
    empty: bool = true,
    first_length: u64 = 3,
    second_length: u64 = 2,
    legacy_first_length: ?u64 = null,
    legacy_first_name: []const u8 = "a",
    padding_length: ?u64 = 16381,
    padding_attribute: []const u8 = "p",
    padding_path: ?[]const u8 = ".pad",
    padding_path_tail: ?[]const u8 = "p",
    trailing_padding: bool = false,
    hashes_length: ?usize = null,
    pieces_present: bool = true,
    layout_present: bool = true,
    conflicting_length: bool = false,

    fn encode(self: Fixture, output: []u8) ![]const u8 {
        var writer: std.Io.Writer = .fixed(output);
        try writer.writeAll("d4:infod9:file treed");
        try test_v2_file(&writer, "a", self.first_length, "abc");
        if (!self.single) {
            try writer.writeAll("3:dird");
            try test_v2_file(&writer, "b", self.second_length, "de");
            try writer.writeByte('e');
            if (self.empty) try test_v2_file(&writer, "empty", 0, "");
        }
        try writer.writeByte('e');
        if (self.layout_present and !self.single) try self.write_files(&writer);
        if ((self.layout_present and self.single) or self.conflicting_length) {
            try writer.print("6:lengthi{d}e", .{self.legacy_first_length orelse self.first_length});
        }
        try writer.writeAll("12:meta versioni2e4:name1:a12:piece lengthi16384e");
        if (self.pieces_present) {
            const count: usize = @as(usize, @intFromBool(self.first_length != 0)) +
                @as(usize, @intFromBool(!self.single and self.second_length != 0));
            const length = self.hashes_length orelse count * 20;
            try writer.print("6:pieces{d}:", .{length});
            try writer.splatByteAll(0, length);
        }
        try writer.writeAll("e12:piece layersdee");
        return writer.buffered();
    }

    fn write_files(self: Fixture, writer: *std.Io.Writer) !void {
        try writer.writeAll("5:filesl");
        try writer.print("d6:lengthi{d}e4:pathl{d}:{s}ee", .{
            self.legacy_first_length orelse self.first_length,
            self.legacy_first_name.len,
            self.legacy_first_name,
        });
        if (self.padding_length) |length| try self.write_padding(writer, length);
        try writer.print("d6:lengthi{d}e4:pathl3:dir1:bee", .{self.second_length});
        if (self.empty) try writer.writeAll("d6:lengthi0e4:pathl5:emptyee");
        if (self.trailing_padding) try self.write_padding(writer, 16382);
        try writer.writeByte('e');
    }

    fn write_padding(self: Fixture, writer: *std.Io.Writer, length: u64) !void {
        try writer.print("d4:attr{d}:{s}6:lengthi{d}e", .{
            self.padding_attribute.len, self.padding_attribute, length,
        });
        if (self.padding_path) |path| {
            try writer.print("4:pathl{d}:{s}", .{ path.len, path });
            if (self.padding_path_tail) |tail| {
                try writer.print("{d}:{s}", .{ tail.len, tail });
            }
            try writer.writeAll("ee");
        } else try writer.writeByte('e');
    }
};

fn test_v2_file(writer: *std.Io.Writer, name: []const u8, length: u64, data: []const u8) !void {
    try writer.print("{d}:{s}d0:d6:lengthi{d}e", .{ name.len, name, length });
    if (length != 0) {
        const root = try @import("merkle.zig").root(data);
        try writer.writeAll("11:pieces root32:");
        try writer.writeAll(&root);
    }
    try writer.writeAll("ee");
}

const Scratch = struct {
    nodes: [128]bencode.Node = undefined,
    files: [3]metainfo.File = undefined,
    paths: [4]bencode.Span = undefined,

    fn buffers(self: *Scratch) metainfo.Buffers {
        return .{ .nodes = &self.nodes, .files = &self.files, .path_components = &self.paths };
    }
};

test "hybrid: identical ordered files borrow hashes and authenticate exact raw info" {
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    const source = try (Fixture{}).encode(&bytes);
    const torrent = try metainfo.parse(source, scratch.buffers());
    const legacy = torrent.hybrid orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 4), legacy.files_count);
    try std.testing.expectEqual(@as(?u32, 0), torrent.files[0].v1_index);
    try std.testing.expectEqual(@as(?u32, 2), torrent.files[1].v1_index);
    try std.testing.expectEqual(@as(u64, 5), torrent.length_bytes);
    try std.testing.expectEqual(@as(u64, 16386), legacy.length_bytes);
    try std.testing.expectEqual(@as(u32, 2), torrent.piece_count);
    try std.testing.expectEqual(@as(u32, 40), legacy.pieces.end - legacy.pieces.start);
    var expected: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source[torrent.info.start..torrent.info.end], &expected, .{});
    try std.testing.expectEqualSlices(u8, &expected, &legacy.info_hash);
    const span = torrent.info;
    const info = try metainfo.parse_info(source[span.start..span.end], scratch.buffers());
    try std.testing.expectEqualSlices(u8, &expected, &info.hybrid.?.info_hash);
    try std.testing.expectEqual(@as(u64, 16386), info.hybrid.?.length_bytes);
    const borrowed = info.source[info.hybrid.?.pieces.start..info.hybrid.?.pieces.end];
    try std.testing.expect(@intFromPtr(borrowed.ptr) >= @intFromPtr(source.ptr));
}

test "hybrid: final padding optional empty files and omitted virtual padding path" {
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    const padded = try metainfo.parse(try (Fixture{
        .trailing_padding = true,
        .padding_path = null,
    }).encode(&bytes), scratch.buffers());
    try std.testing.expectEqual(@as(u64, 32768), padded.hybrid.?.length_bytes);
    try std.testing.expectEqual(@as(usize, 3), padded.files.len);
    try std.testing.expectEqual(@as(u64, 0), padded.files[2].length_bytes);
    const aligned = try metainfo.parse(try (Fixture{
        .first_length = 16384,
        .padding_length = null,
    }).encode(&bytes), scratch.buffers());
    try std.testing.expectEqual(@as(u64, 16386), aligned.hybrid.?.length_bytes);
}

test "hybrid: single file and empty single file match advisory name and exact lengths" {
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    const single = try metainfo.parse(
        try (Fixture{ .single = true }).encode(&bytes),
        scratch.buffers(),
    );
    try std.testing.expectEqual(@as(u64, 3), single.hybrid.?.length_bytes);
    const empty = try metainfo.parse(try (Fixture{
        .single = true,
        .first_length = 0,
    }).encode(&bytes), scratch.buffers());
    try std.testing.expectEqual(@as(u64, 0), empty.hybrid.?.length_bytes);
    try std.testing.expectEqual(empty.hybrid.?.pieces.start, empty.hybrid.?.pieces.end);
    try std.testing.expectError(error.HybridMismatch, metainfo.parse(try (Fixture{
        .single = true,
        .legacy_first_length = 4,
    }).encode(&bytes), scratch.buffers()));
}

test "hybrid: empty files retain order without manufacturing padding or pieces" {
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    const empty = try metainfo.parse(try (Fixture{
        .first_length = 0,
        .second_length = 0,
        .padding_length = null,
    }).encode(&bytes), scratch.buffers());
    try std.testing.expectEqual(@as(u32, 0), empty.piece_count);
    try std.testing.expectEqual(@as(u64, 0), empty.hybrid.?.length_bytes);
    const leading_empty = try metainfo.parse(try (Fixture{
        .first_length = 0,
        .padding_length = null,
    }).encode(&bytes), scratch.buffers());
    try std.testing.expectEqual(@as(u32, 1), leading_empty.piece_count);
    try std.testing.expectEqual(@as(u64, 2), leading_empty.hybrid.?.length_bytes);
}

test "hybrid: mismatched paths lengths gaps hash counts and unsupported attrs fail closed" {
    const Case = struct { fixture: Fixture, expected: anyerror };
    const cases = [_]Case{
        .{ .fixture = .{ .legacy_first_name = "b" }, .expected = error.HybridMismatch },
        .{ .fixture = .{ .legacy_first_length = 4 }, .expected = error.HybridMismatch },
        .{ .fixture = .{ .padding_length = null }, .expected = error.HybridMismatch },
        .{ .fixture = .{ .padding_length = 1 }, .expected = error.HybridMismatch },
        .{ .fixture = .{ .padding_length = 16382 }, .expected = error.HybridMismatch },
        .{ .fixture = .{ .hashes_length = 39 }, .expected = error.HybridMismatch },
        .{ .fixture = .{ .hashes_length = 60 }, .expected = error.HybridMismatch },
        .{ .fixture = .{ .padding_attribute = "pl" }, .expected = error.InvalidAttributes },
        .{ .fixture = .{ .padding_attribute = "l" }, .expected = error.InvalidSymlink },
        .{ .fixture = .{ .padding_attribute = "x" }, .expected = error.HybridMismatch },
        .{ .fixture = .{ .padding_path = ".." }, .expected = error.InvalidPath },
        .{ .fixture = .{ .padding_path = "a" }, .expected = error.HybridMismatch },
        .{
            .fixture = .{ .padding_path = "dir", .padding_path_tail = "b" },
            .expected = error.HybridMismatch,
        },
        .{
            .fixture = .{ .padding_path = "dir", .padding_path_tail = null },
            .expected = error.HybridMismatch,
        },
        .{ .fixture = .{ .pieces_present = false }, .expected = error.InvalidHybrid },
        .{ .fixture = .{ .layout_present = false }, .expected = error.InvalidHybrid },
        .{ .fixture = .{ .conflicting_length = true }, .expected = error.InvalidHybrid },
        .{
            .fixture = .{ .first_length = 16384, .padding_length = 16384 },
            .expected = error.HybridMismatch,
        },
    };
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    for (cases) |case| {
        try std.testing.expectError(case.expected, metainfo.parse(
            try case.fixture.encode(&bytes),
            scratch.buffers(),
        ));
    }
}

test "hybrid: caller capacities and every truncated source reject without partial success" {
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    const source = try (Fixture{}).encode(&bytes);
    var buffers = scratch.buffers();
    buffers.files = &.{};
    try std.testing.expectError(error.BufferTooSmall, metainfo.parse(source, buffers));
    buffers = scratch.buffers();
    buffers.nodes = scratch.nodes[0..2];
    try std.testing.expectError(error.BufferTooSmall, metainfo.parse(source, buffers));
    buffers = scratch.buffers();
    buffers.path_components = &.{};
    try std.testing.expectError(error.BufferTooSmall, metainfo.parse(source, buffers));
    for (0..source.len) |length| {
        if (metainfo.parse(source[0..length], scratch.buffers())) |_| {
            return error.TruncatedHybridAccepted;
        } else |_| {}
    }
}

test "hybrid: bounded valid corpus mutation preserves totals and exact dual hashes" {
    try std.testing.fuzz({}, fuzz_hybrid, .{});
}

fn fuzz_hybrid(_: void, smith: *std.testing.Smith) !void {
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    const first_length: u64 = if (smith.value(bool)) 0 else 3;
    const source = try (Fixture{
        .single = smith.value(bool),
        .first_length = first_length,
        .padding_length = if (first_length == 0) null else 16381,
        .trailing_padding = smith.value(bool),
    }).encode(&bytes);
    if (smith.value(bool)) bytes[smith.index(source.len)] = smith.value(u8);
    const torrent = metainfo.parse(source, scratch.buffers()) catch return;
    const legacy = torrent.hybrid orelse return error.HybridLost;
    try std.testing.expect(legacy.length_bytes <= torrent.aligned_length_bytes);
    try std.testing.expectEqual(torrent.piece_count * 20, legacy.pieces.end - legacy.pieces.start);
    var sha1: [20]u8 = undefined;
    var sha256: [32]u8 = undefined;
    const info = source[torrent.info.start..torrent.info.end];
    std.crypto.hash.Sha1.hash(info, &sha1, .{});
    std.crypto.hash.sha2.Sha256.hash(info, &sha256, .{});
    try std.testing.expectEqualSlices(u8, &sha1, &legacy.info_hash);
    try std.testing.expectEqualSlices(u8, &sha256, &torrent.info_hash);
}

test "hybrid: deterministic hostile corpus covers ten thousand bounded mutations" {
    var generator = std.Random.Xoshiro256.init(0x0052_0047_2026_4096);
    var input: [1024]u8 = undefined;
    for (0..10000) |_| {
        generator.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_hybrid({}, &smith);
    }
}

test "hybrid: declared legacy entries cannot exceed twice the parsed file count" {
    const bytes = try std.testing.allocator.alloc(u8, 256 * 1024);
    defer std.testing.allocator.free(bytes);
    const nodes = try std.testing.allocator.alloc(bencode.Node, 32768);
    defer std.testing.allocator.free(nodes);
    var writer: std.Io.Writer = .fixed(bytes);
    try writer.writeAll("d4:infod9:file treed");
    try test_v2_file(&writer, "a", 3, "abc");
    try writer.writeAll("e5:filesl");
    for (0..legacy_entries_max(1) + 1) |_| try writer.writeAll("d4:attr1:p6:lengthi1ee");
    try writer.writeAll("e12:meta versioni2e4:name1:a12:piece lengthi16384e6:pieces20:");
    try writer.splatByteAll(0, 20);
    try writer.writeAll("e12:piece layersdee");
    var scratch: Scratch = .{};
    var buffers = scratch.buffers();
    buffers.nodes = nodes;
    try std.testing.expectError(error.TooManyFiles, metainfo.parse(writer.buffered(), buffers));
}

test "hybrid: scaled caller buffers parse more than four thousand legacy files" {
    const allocator = std.testing.allocator;
    const count = metainfo.files_max + 8;
    const bytes = try allocator.alloc(u8, count * 64 + 1024);
    defer allocator.free(bytes);
    var writer: std.Io.Writer = .fixed(bytes);
    try writer.writeAll("d4:infod9:file treed");
    try test_v2_file(&writer, "a", 3, "abc");
    for (0..count) |index| try writer.print("5:f{d:0>4}d0:d6:lengthi0eee", .{index});
    try writer.writeAll("e5:filesld6:lengthi3e4:pathl1:aeed4:attr1:p6:lengthi16381ee");
    for (0..count) |index| try writer.print("d6:lengthi0e4:pathl5:f{d:0>4}ee", .{index});
    try writer.writeAll("e12:meta versioni2e4:name1:t12:piece lengthi16384e6:pieces20:");
    try writer.splatByteAll(0, 20);
    try writer.writeAll("e12:piece layersdee");
    const nodes = try allocator.alloc(bencode.Node, 8 * count + 64);
    defer allocator.free(nodes);
    const files = try allocator.alloc(metainfo.File, count + 1);
    defer allocator.free(files);
    const paths = try allocator.alloc(bencode.Span, count + 1);
    defer allocator.free(paths);
    const order = try allocator.alloc(u16, count + 1);
    defer allocator.free(order);
    const limited: metainfo.Buffers = .{ .nodes = nodes, .files = files, .path_components = paths };
    try std.testing.expectError(error.TooManyKeys, metainfo.parse(writer.buffered(), limited));
    var scaled = limited;
    scaled.root_order = order;
    const torrent = try metainfo.parse(writer.buffered(), scaled);
    try std.testing.expectEqual(@as(usize, count + 1), torrent.files.len);
    const legacy = torrent.hybrid orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, count + 2), legacy.files_count);
    try std.testing.expectEqual(@as(u64, 16384), legacy.length_bytes);
    try std.testing.expectEqual(@as(?u32, 0), torrent.files[0].v1_index);
    try std.testing.expectEqual(@as(?u32, 2), torrent.files[1].v1_index);
    try std.testing.expectEqual(@as(?u32, count + 1), torrent.files[count].v1_index);
}

test "hybrid: legacy indices retain empty and trailing padding entries without exposing padding" {
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    const source = try (Fixture{ .empty = true, .trailing_padding = true }).encode(&bytes);
    const torrent = try metainfo.parse(source, scratch.buffers());
    try std.testing.expectEqual(@as(u32, 5), torrent.hybrid.?.files_count);
    try std.testing.expectEqual(@as(usize, 3), torrent.files.len);
    for ([_]u32{ 0, 2, 3 }, torrent.files) |index, file| {
        try std.testing.expectEqual(@as(?u32, index), file.v1_index);
    }
    const info = try metainfo.parse_info(
        source[torrent.info.start..torrent.info.end],
        scratch.buffers(),
    );
    try std.testing.expectEqual(@as(u32, 5), info.hybrid.?.files_count);
    try std.testing.expectEqual(@as(?u32, 3), info.files[2].v1_index);
}

fn attribute_fixture(legacy: []const u8, native: []const u8, output: []u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("d4:infod");
    if (legacy.len != 0) try writer.print("4:attr{d}:{s}", .{ legacy.len, legacy });
    try writer.writeAll("9:file treed1:ad0:d");
    if (native.len != 0) try writer.print("4:attr{d}:{s}", .{ native.len, native });
    try writer.writeAll("6:lengthi3e11:pieces root32:");
    try writer.writeAll(&try @import("merkle.zig").root("abc"));
    try writer.writeAll("eee6:lengthi3e12:meta versioni2e4:name1:a12:piece lengthi16384e");
    try writer.writeAll("6:pieces20:");
    try writer.splatByteAll(0, 20);
    try writer.writeAll("e12:piece layersdee");
    return writer.buffered();
}

test "hybrid: BEP 47 file attributes must agree between v1 and v2 descriptions" {
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    const matched = try metainfo.parse(try attribute_fixture("x", "x", &bytes), scratch.buffers());
    try std.testing.expect(matched.files[0].attributes.executable);
    try std.testing.expect(matched.hybrid != null);
    const reordered = try metainfo.parse(
        try attribute_fixture("hx", "xh", &bytes),
        scratch.buffers(),
    );
    try std.testing.expect(reordered.files[0].attributes.hidden);
    try std.testing.expectError(
        error.HybridMismatch,
        metainfo.parse(try attribute_fixture("", "x", &bytes), scratch.buffers()),
    );
    try std.testing.expectError(
        error.HybridMismatch,
        metainfo.parse(try attribute_fixture("h", "x", &bytes), scratch.buffers()),
    );
    try std.testing.expectError(
        error.UnsupportedFileAttributes,
        metainfo.parse(try attribute_fixture("p", "", &bytes), scratch.buffers()),
    );
}

test "hybrid: padding attribute order is free and padding with executable stays padding" {
    var scratch: Scratch = .{};
    var bytes: [2048]u8 = undefined;
    const torrent = try metainfo.parse(
        try (Fixture{ .padding_attribute = "xp" }).encode(&bytes),
        scratch.buffers(),
    );
    try std.testing.expectEqual(@as(u64, 16386), torrent.hybrid.?.length_bytes);
}
