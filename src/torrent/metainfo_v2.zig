const std = @import("std");
const bencode = @import("../bencode.zig");
const merkle = @import("merkle.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;
const hybrid_module = @import("hybrid.zig");
const file_attributes = @import("file_attributes.zig");
pub const Attributes = file_attributes.Attributes;
pub const LocalDataHints = file_attributes.LocalDataHints;
pub const StringIterator = file_attributes.StringIterator;
pub const Hybrid = hybrid_module.Hybrid;

pub const source_bytes_max = 1024 * 1024;
pub const source_bytes_scaled_max = 32 * 1024 * 1024;
pub const files_max = 4096;
pub const files_scaled_max = 65536;
pub const path_components_max = 16384;
pub const pieces_max = 65536;
pub const depth_max = 64;

pub const File = struct {
    length_bytes: u64,
    piece_start: u32,
    piece_count: u32,
    path_components_start: u32,
    path_components_count: u32,
    pieces_root: ?bencode.Span,
    piece_layer: bencode.Span = .{},
    v1_index: ?u32 = null,
    attributes: Attributes = .{},
    sha1: bencode.Span = .{},
    symlink_path: bencode.Span = .{},
};

pub const Buffers = struct {
    nodes: []bencode.Node,
    files: []File,
    path_components: []bencode.Span,
    root_order: []u16 = &.{},

    pub fn files_limit(self: Buffers) usize {
        if (self.root_order.len <= files_max) return files_max;
        return @min(self.root_order.len, files_scaled_max);
    }

    pub fn source_limit(self: Buffers) usize {
        if (self.root_order.len <= files_max) return source_bytes_max;
        return source_bytes_scaled_max;
    }

    pub fn parse_options(self: Buffers) bencode.ParseOptions {
        if (self.root_order.len <= files_max) return .{};
        return .{ .dict_keys_max = @intCast(self.files_limit()) };
    }
};

pub const Torrent = struct {
    source: []const u8,
    info: bencode.Span,
    name: bencode.Span,
    announce: bencode.Span,
    files: []const File,
    path_components: []const bencode.Span,
    info_hash: [32]u8,
    piece_length_bytes: u64,
    length_bytes: u64,
    aligned_length_bytes: u64,
    piece_count: u32,
    private_torrent: bool,
    hybrid: ?Hybrid = null,
    piece_layers: bencode.Span = .{},
    hints: LocalDataHints = .{},

    pub fn symlink_target(self: Torrent, file: File) !StringIterator {
        return StringIterator.init(self.source, file.symlink_path);
    }

    pub fn piece_layers_bytes(self: Torrent) ![]const u8 {
        const span = self.piece_layers;
        if (span.start == 0 and span.end == 0) return error.MissingPieceLayers;
        if (span.start < self.info.end or span.start >= span.end or span.end >= self.source.len)
            return error.InvalidPieceLayers;
        const bytes = self.source[span.start..span.end];
        if (bytes.len < 2 or bytes[0] != 'd' or bytes[bytes.len - 1] != 'e')
            return error.InvalidPieceLayers;
        return bytes;
    }
};

const Frame = struct { next: bencode.NodeIndex };
const Layout = struct {
    tree: bencode.Tree,
    buffers: Buffers,
    piece_length_bytes: u64,
    files_count: usize = 0,
    paths_count: usize = 0,
    piece_count: u32 = 0,
    length_bytes: u64 = 0,
    aligned_length_bytes: u64 = 0,
    path: [depth_max]bencode.Span = undefined,
    stack: [depth_max]Frame = undefined,
    depth: usize = 0,

    fn read(self: *Layout, index: bencode.NodeIndex) !void {
        const node = self.tree.get_node(index) orelse return error.InvalidFileTree;
        if (node.data != .dict or self.tree.get(index, "") != null) {
            return error.InvalidFileTree;
        }
        self.stack[0] = .{ .next = node.first_child };
        self.depth = 1;
        while (self.depth != 0) {
            const frame = &self.stack[self.depth - 1];
            if (frame.next == .null) {
                self.depth -= 1;
                continue;
            }
            const child_index = frame.next;
            const child = self.tree.get_node(child_index) orelse return error.InvalidFileTree;
            frame.next = child.next_sibling;
            try validate_path(self.tree, child.key);
            if (child.data != .dict) return error.InvalidFileTree;
            self.path[self.depth - 1] = child.key;
            if (self.tree.get(child_index, "")) |properties| {
                if (child.child_count != 1) return error.InvalidFileTree;
                try self.add_file(properties);
                continue;
            }
            if (self.depth == depth_max) return error.NestingTooDeep;
            self.stack[self.depth] = .{ .next = child.first_child };
            self.depth += 1;
        }
        if (self.files_count == 0) return error.InvalidFileTree;
    }

    fn add_file(self: *Layout, index: bencode.NodeIndex) !void {
        const properties = self.tree.get_node(index) orelse return error.InvalidFileTree;
        if (properties.data != .dict) return error.InvalidFileTree;
        const extras = try file_attributes.read_extras(self.tree, index);
        if (extras.attributes.padding) return error.UnsupportedFileAttributes;
        const bytes = try property_length(self.tree, index, extras);
        const count = bytes / self.piece_length_bytes +
            @intFromBool(bytes % self.piece_length_bytes != 0);
        if (count > pieces_max - self.piece_count) return error.TooManyPieces;
        if (self.files_count == @min(self.buffers.files_limit(), self.buffers.files.len) or
            self.depth > @min(path_components_max, self.buffers.path_components.len) -
                self.paths_count) return error.BufferTooSmall;
        const root_index = self.tree.get(index, "pieces root");
        const root: ?bencode.Span = if (root_index != null)
            try string(self.tree, index, "pieces root")
        else
            null;
        if ((bytes == 0 and root != null) or (bytes != 0 and root == null)) {
            return error.InvalidPiecesRoot;
        }
        if (root) |span| {
            if (span.end - span.start != 32) return error.InvalidPiecesRoot;
            if (std.mem.allEqual(u8, self.tree.source[span.start..span.end], 0)) {
                return error.InvalidPiecesRoot;
            }
        }
        self.buffers.files[self.files_count] = .{
            .length_bytes = bytes,
            .piece_start = self.piece_count,
            .piece_count = @intCast(count),
            .path_components_start = @intCast(self.paths_count),
            .path_components_count = @intCast(self.depth),
            .pieces_root = root,
            .attributes = extras.attributes,
            .sha1 = extras.sha1,
            .symlink_path = extras.symlink_path,
        };
        const output = self.buffers.path_components[self.paths_count..][0..self.depth];
        @memcpy(output, self.path[0..self.depth]);
        self.paths_count += self.depth;
        self.files_count += 1;
        self.piece_count += @intCast(count);
        self.length_bytes = std.math.add(u64, self.length_bytes, bytes) catch
            return error.Overflow;
        const aligned = std.math.mul(u64, count, self.piece_length_bytes) catch
            return error.Overflow;
        self.aligned_length_bytes = std.math.add(u64, self.aligned_length_bytes, aligned) catch
            return error.Overflow;
    }
};

fn property_length(
    tree: bencode.Tree,
    index: bencode.NodeIndex,
    extras: file_attributes.Extras,
) !u64 {
    if (extras.attributes.symlink and tree.get(index, "length") == null) return 0;
    const length = try integer(tree, index, "length");
    if (length < 0) return error.InvalidLength;
    if (extras.attributes.symlink and length != 0) return error.InvalidSymlink;
    return @intCast(length);
}

pub fn parse(source: []const u8, buffers: Buffers) !Torrent {
    if (source.len > buffers.source_limit()) return error.SourceTooLarge;
    const tree = try bencode.parse_with_buffer(source, buffers.nodes, buffers.parse_options());
    const root = tree.root() orelse return error.InvalidFieldType;
    if (root.data != .dict) return error.InvalidFieldType;
    const info_index = tree.get(tree.root_index, "info") orelse return error.MissingField;
    return parse_tree(tree, info_index, buffers, true);
}

pub fn parse_info(source: []const u8, buffers: Buffers) !Torrent {
    if (source.len > buffers.source_limit()) return error.SourceTooLarge;
    const tree = try bencode.parse_with_buffer(source, buffers.nodes, buffers.parse_options());
    return parse_tree(tree, tree.root_index, buffers, false);
}

fn parse_tree(
    tree: bencode.Tree,
    info_index: bencode.NodeIndex,
    buffers: Buffers,
    complete_metainfo: bool,
) !Torrent {
    const source = tree.source;
    const info = tree.get_node(info_index) orelse return error.InvalidFieldType;
    if (info.data != .dict) return error.InvalidFieldType;
    if (try integer(tree, info_index, "meta version") != 2) return error.UnsupportedMetaVersion;
    const piece_length = try integer(tree, info_index, "piece length");
    if (piece_length < merkle.block_bytes or
        !std.math.isPowerOfTwo(@as(u64, @intCast(piece_length)))) return error.InvalidPieceLength;
    const name = try string(tree, info_index, "name");
    try validate_path(tree, name);
    const file_tree = tree.get(info_index, "file tree") orelse return error.MissingField;
    var layout: Layout = .{
        .tree = tree,
        .buffers = buffers,
        .piece_length_bytes = @intCast(piece_length),
    };
    try layout.read(file_tree);
    const files = buffers.files[0..layout.files_count];
    if (complete_metainfo) try read_layers(tree, files, @intCast(piece_length), buffers.root_order);
    var announce: bencode.Span = .{};
    if (complete_metainfo and tree.get(tree.root_index, "announce") != null) {
        announce = try string(tree, tree.root_index, "announce");
        try validate_text(tree, announce);
    }
    var private_torrent = false;
    if (tree.get(info_index, "private") != null) {
        const value = try integer(tree, info_index, "private");
        if (value != 0 and value != 1) return error.InvalidFieldType;
        private_torrent = value == 1;
    }
    var hash: [32]u8 = undefined;
    Sha256.hash(source[info.raw.start..info.raw.end], &hash, .{});
    var result: Torrent = .{
        .source = source,
        .info = info.raw,
        .name = name,
        .announce = announce,
        .files = files,
        .path_components = buffers.path_components[0..layout.paths_count],
        .info_hash = hash,
        .piece_length_bytes = @intCast(piece_length),
        .length_bytes = layout.length_bytes,
        .aligned_length_bytes = layout.aligned_length_bytes,
        .piece_count = layout.piece_count,
        .private_torrent = private_torrent,
        .piece_layers = if (complete_metainfo)
            (try required(tree, tree.root_index, "piece layers")).raw
        else
            .{},
        .hints = try file_attributes.read_hints(
            tree,
            if (complete_metainfo) tree.root_index else .null,
            info_index,
        ),
    };
    result.hybrid = try hybrid_module.parse(tree, info_index, result);
    if (result.hybrid != null) try hybrid_module.assign_file_indices(tree, info_index, files);
    return result;
}

fn read_layers(
    tree: bencode.Tree,
    files: []File,
    piece_length_bytes: u64,
    root_order: []u16,
) !void {
    const index = tree.get(tree.root_index, "piece layers") orelse return error.MissingPieceLayers;
    const dictionary = tree.get_node(index) orelse return error.InvalidPieceLayers;
    if (dictionary.data != .dict) return error.InvalidPieceLayers;
    var order_buffer: [files_max]u16 = undefined;
    const buffer = if (root_order.len >= files.len) root_order else &order_buffer;
    const order = try RootOrder.init(tree.source, files, buffer);
    var current = dictionary.first_child;
    while (current != .null) {
        const node = tree.get_node(current) orelse return error.InvalidPieceLayers;
        const hashes = switch (node.data) {
            .string => |span| span,
            else => return error.InvalidPieceLayers,
        };
        if (node.key.end - node.key.start != 32) return error.InvalidPieceLayers;
        const key = tree.source[node.key.start..node.key.end];
        var position = order.lower_bound(key);
        var matched_length: ?u64 = null;
        while (position < order.indices.len) : (position += 1) {
            const file = &files[order.indices[position]];
            if (!std.mem.eql(u8, order.root(order.indices[position]), key)) break;
            if (file.length_bytes <= piece_length_bytes) return error.InvalidPieceLayers;
            if (matched_length) |previous| {
                if (previous != file.length_bytes) return error.InvalidPieceLayers;
            } else {
                matched_length = file.length_bytes;
                try merkle.validate_layer(.{
                    .file_length_bytes = file.length_bytes,
                    .piece_length_bytes = piece_length_bytes,
                    .hashes = tree.source[hashes.start..hashes.end],
                    .expected_root = key[0..32].*,
                });
            }
            file.piece_layer = hashes;
        }
        if (matched_length == null) return error.OrphanPieceLayer;
        current = node.next_sibling;
    }
    for (files) |file| {
        if (file.length_bytes > piece_length_bytes and file.piece_layer.start == 0) {
            return error.MissingPieceLayer;
        }
    }
}

const RootOrder = struct {
    source: []const u8,
    files: []const File,
    indices: []u16,

    fn init(source: []const u8, files: []const File, buffer: []u16) !RootOrder {
        if (files.len > buffer.len or files.len > std.math.maxInt(u16) + 1)
            return error.TooManyFiles;
        var count: usize = 0;
        for (files, 0..) |file, index| {
            const span = file.pieces_root orelse continue;
            if (span.start > span.end or span.end - span.start != 32 or span.end > source.len)
                return error.InvalidPiecesRoot;
            buffer[count] = @intCast(index);
            count += 1;
        }
        const order: RootOrder = .{
            .source = source,
            .files = files,
            .indices = buffer[0..count],
        };
        std.sort.heap(u16, order.indices, order, less_than);
        return order;
    }

    fn root(self: RootOrder, index: u16) []const u8 {
        const span = self.files[index].pieces_root.?;
        return self.source[span.start..span.end];
    }

    fn less_than(self: RootOrder, left: u16, right: u16) bool {
        return std.mem.order(u8, self.root(left), self.root(right)) == .lt;
    }

    fn lower_bound(self: RootOrder, key: []const u8) usize {
        var low: usize = 0;
        var high: usize = self.indices.len;
        while (low < high) {
            const middle = low + (high - low) / 2;
            if (std.mem.order(u8, self.root(self.indices[middle]), key) == .lt) {
                low = middle + 1;
            } else {
                high = middle;
            }
        }
        return low;
    }
};

fn required(tree: bencode.Tree, dictionary: bencode.NodeIndex, key: []const u8) !bencode.Node {
    const index = tree.get(dictionary, key) orelse return error.MissingField;
    return tree.get_node(index) orelse return error.InvalidFieldType;
}

fn string(tree: bencode.Tree, dictionary: bencode.NodeIndex, key: []const u8) !bencode.Span {
    return switch ((try required(tree, dictionary, key)).data) {
        .string => |span| span,
        else => error.InvalidFieldType,
    };
}

fn integer(tree: bencode.Tree, dictionary: bencode.NodeIndex, key: []const u8) !i64 {
    return switch ((try required(tree, dictionary, key)).data) {
        .integer => |value| value,
        else => error.InvalidFieldType,
    };
}

fn validate_text(tree: bencode.Tree, span: bencode.Span) !void {
    const bytes = tree.source[span.start..span.end];
    if (bytes.len == 0 or !std.unicode.utf8ValidateSlice(bytes)) return error.InvalidText;
}

fn validate_path(tree: bencode.Tree, span: bencode.Span) !void {
    try validate_text(tree, span);
    const bytes = tree.source[span.start..span.end];
    if (std.mem.eql(u8, bytes, ".") or std.mem.eql(u8, bytes, "..")) return error.InvalidPath;
    for (bytes) |byte| switch (byte) {
        0, '/', '\\', ':' => return error.InvalidPath,
        else => {},
    };
}

const TestBuffers = struct {
    nodes: [256]bencode.Node = undefined,
    files: [8]File = undefined,
    paths: [32]bencode.Span = undefined,

    fn buffers(self: *TestBuffers) Buffers {
        return .{ .nodes = &self.nodes, .files = &self.files, .path_components = &self.paths };
    }
};

const Fixture = struct {
    length_bytes: u64 = 3,
    piece_length_bytes: u64 = 16384,
    file_name: []const u8 = "a",
    second_empty: bool = false,
    second_length_bytes: ?u64 = null,
    layers_present: bool = true,
    private_torrent: bool = false,
    layer_bytes: []const u8 = "",
    root: [32]u8 = .{
        0xba, 0x78, 0x16, 0xbf, 0x8f, 0x01, 0xcf, 0xea,
        0x41, 0x41, 0x40, 0xde, 0x5d, 0xae, 0x22, 0x23,
        0xb0, 0x03, 0x61, 0xa3, 0x96, 0x17, 0x7a, 0x9c,
        0xb4, 0x10, 0xff, 0x61, 0xf2, 0x00, 0x15, 0xad,
    },

    fn encode(self: Fixture, output: []u8) ![]u8 {
        var writer: std.Io.Writer = .fixed(output);
        try writer.writeAll("d4:infod9:file treed");
        try fixture_file(&writer, self.file_name, self.length_bytes, self.root);
        if (self.second_empty or self.second_length_bytes != null) {
            try writer.writeAll("3:dird");
            try fixture_file(&writer, "b", self.second_length_bytes orelse 0, self.root);
            try writer.writeByte('e');
        }
        try writer.writeAll("e12:meta versioni2e4:name1:t12:piece lengthi");
        try writer.print("{d}e", .{self.piece_length_bytes});
        if (self.private_torrent) try writer.writeAll("7:privatei1e");
        try writer.writeByte('e');
        if (self.layers_present) {
            try writer.writeAll("12:piece layersd");
            if (self.layer_bytes.len != 0) {
                try writer.writeAll("32:");
                try writer.writeAll(&self.root);
                try writer.print("{d}:", .{self.layer_bytes.len});
                try writer.writeAll(self.layer_bytes);
            }
            try writer.writeByte('e');
        }
        try writer.writeByte('e');
        return output[0..writer.end];
    }
};

fn fixture_file(writer: *std.Io.Writer, name: []const u8, length: u64, root: [32]u8) !void {
    try writer.print("{d}:{s}d0:d6:lengthi{d}e", .{ name.len, name, length });
    if (length != 0) {
        try writer.writeAll("11:pieces root32:");
        try writer.writeAll(&root);
    }
    try writer.writeAll("ee");
}

test "v2 metainfo: small and empty files borrow paths and hash exact info bytes" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const source = try (Fixture{ .second_empty = true }).encode(&bytes);
    const torrent = try parse(source, scratch.buffers());
    try std.testing.expectEqual(@as(usize, 2), torrent.files.len);
    try std.testing.expectEqual(@as(u64, 3), torrent.length_bytes);
    try std.testing.expectEqual(@as(u64, 16384), torrent.aligned_length_bytes);
    try std.testing.expectEqual(@as(u32, 1), torrent.piece_count);
    try std.testing.expectEqual(@as(u32, 0), torrent.files[0].piece_start);
    try std.testing.expectEqual(@as(u32, 1), torrent.files[1].piece_start);
    try std.testing.expect(torrent.files[1].pieces_root == null);
    try std.testing.expectEqual(@as(usize, 3), torrent.path_components.len);
    const path = torrent.path_components[1];
    try std.testing.expectEqualStrings("dir", source[path.start..path.end]);
    var expected: [32]u8 = undefined;
    Sha256.hash(source[torrent.info.start..torrent.info.end], &expected, .{});
    try std.testing.expectEqualSlices(u8, &expected, &torrent.info_hash);
    _ = try bencode.parse_with_buffer("i42e", &scratch.nodes, .{});
    try std.testing.expectEqualStrings("a", source[torrent.path_components[0].start..][0..1]);
    try std.testing.expectEqual(@intFromPtr(source.ptr), @intFromPtr(torrent.source.ptr));
}

test "v2 metainfo: file aligned pieces and authenticated layer survive caller scratch reuse" {
    const data: [32769]u8 = @splat(0);
    const root_hash = try merkle.root(&data);
    var hashes: [96]u8 = undefined;
    for (0..3) |index| {
        const start = index * 16384;
        Sha256.hash(data[start..@min(start + 16384, data.len)], hashes[index * 32 ..][0..32], .{});
    }
    var bytes: [1024]u8 = undefined;
    var scratch: TestBuffers = .{};
    const source = try (Fixture{
        .length_bytes = data.len,
        .root = root_hash,
        .layer_bytes = &hashes,
        .second_empty = true,
    }).encode(&bytes);
    const torrent = try parse(source, scratch.buffers());
    try std.testing.expectEqual(@as(u32, 3), torrent.piece_count);
    try std.testing.expectEqual(@as(u64, 49152), torrent.aligned_length_bytes);
    const span = torrent.files[0].piece_layer;
    try std.testing.expectEqualSlices(u8, &hashes, source[span.start..span.end]);
    source[span.start] ^= 1;
    try std.testing.expectError(error.MerkleRootMismatch, parse(source, scratch.buffers()));
}

test "v2 metainfo: version precedes other validation and malformed hybrids fail" {
    var scratch: TestBuffers = .{};
    try std.testing.expectError(error.UnsupportedMetaVersion, parse(
        "d4:infod12:meta versioni3eee",
        scratch.buffers(),
    ));
    try std.testing.expectError(error.MissingField, parse(
        "d4:infod12:meta versioni2e6:pieces0:ee",
        scratch.buffers(),
    ));
    try std.testing.expectError(error.InvalidFieldType, parse(
        "d4:infod12:meta version1:2ee",
        scratch.buffers(),
    ));
}

test "v2 metainfo: caller capacities and missing layers reject before returning metadata" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const source = try (Fixture{}).encode(&bytes);
    var buffers = scratch.buffers();
    buffers.files = &.{};
    try std.testing.expectError(error.BufferTooSmall, parse(source, buffers));
    buffers = scratch.buffers();
    buffers.path_components = &.{};
    try std.testing.expectError(error.BufferTooSmall, parse(source, buffers));
    buffers = scratch.buffers();
    buffers.nodes = scratch.nodes[0..2];
    try std.testing.expectError(error.BufferTooSmall, parse(source, buffers));
    const missing = try (Fixture{ .layers_present = false }).encode(&bytes);
    try std.testing.expectError(error.MissingPieceLayers, parse(missing, scratch.buffers()));
    const large = try (Fixture{ .length_bytes = 16385 }).encode(&bytes);
    try std.testing.expectError(error.MissingPieceLayer, parse(large, scratch.buffers()));
}

test "v2 metainfo: path policy rejects traversal separators NUL and invalid UTF8" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    for ([_][]const u8{ ".", "..", "a/b", "a\\b", "c:d", "\x00", "\xff" }) |name| {
        const source = try (Fixture{ .file_name = name }).encode(&bytes);
        if (parse(source, scratch.buffers())) |_| return error.UnsafePathAccepted else |err| {
            try std.testing.expect(err == error.InvalidPath or err == error.InvalidText);
        }
    }
}

test "v2 metainfo: invalid piece sizes and piece count exhaustion are explicit" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    for ([_]u64{ 0, 1, 16383, 16385, 32767 }) |piece_length| {
        const source = try (Fixture{ .piece_length_bytes = piece_length }).encode(&bytes);
        try std.testing.expectError(error.InvalidPieceLength, parse(source, scratch.buffers()));
    }
    const source = try (Fixture{ .length_bytes = 16384 * (pieces_max + 1) }).encode(&bytes);
    try std.testing.expectError(error.TooManyPieces, parse(source, scratch.buffers()));
}

test "v2 metainfo: every truncated prefix and trailing suffix is rejected" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const source = try (Fixture{}).encode(&bytes);
    for (0..source.len) |length| {
        if (parse(source[0..length], scratch.buffers())) |_| {
            return error.TruncationAccepted;
        } else |_| {}
    }
    bytes[source.len] = 'e';
    const trailing = bytes[0 .. source.len + 1];
    try std.testing.expectError(error.InvalidFormat, parse(trailing, scratch.buffers()));
}

test "v2 metainfo: bounded hostile parsing never returns unchecked spans or piece totals" {
    try std.testing.fuzz({}, fuzz_metainfo, .{});
}

fn fuzz_metainfo(_: void, smith: *std.testing.Smith) !void {
    var bytes: [1024]u8 = undefined;
    var scratch: TestBuffers = .{};
    var source: []u8 = undefined;
    if (smith.value(bool)) {
        source = try (Fixture{ .second_empty = smith.value(bool) }).encode(&bytes);
        source[smith.index(source.len)] = smith.value(u8);
    } else {
        source = bytes[0..smith.index(bytes.len)];
        for (source) |*byte| byte.* = smith.value(u8);
    }
    const torrent = parse(source, scratch.buffers()) catch return;
    try std.testing.expect(torrent.piece_count <= pieces_max);
    var total: u64 = 0;
    var pieces: u32 = 0;
    for (torrent.files) |file| {
        try std.testing.expectEqual(pieces, file.piece_start);
        pieces += file.piece_count;
        total += file.length_bytes;
        const paths = torrent.path_components[file.path_components_start..];
        const tree: bencode.Tree = .{ .source = source, .nodes = &.{}, .root_index = .null };
        for (paths[0..file.path_components_count]) |span| try validate_path(tree, span);
    }
    try std.testing.expectEqual(total, torrent.length_bytes);
    try std.testing.expectEqual(pieces, torrent.piece_count);
}

test "v2 metainfo: exact infohash matches an independent Node SHA256 fixture" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const torrent = try parse(try (Fixture{}).encode(&bytes), scratch.buffers());
    var expected: [32]u8 = undefined;
    const expected_hex = "308af58b8aabc54f60521d338d75bea0e15f2c8e5329804ad655205fd7b8ee7c";
    _ = try std.fmt.hexToBytes(&expected, expected_hex);
    try std.testing.expectEqualSlices(u8, &expected, &torrent.info_hash);
}

fn invalid_tree(contents: []const u8, output: []u8) ![]u8 {
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("d4:infod9:file treed");
    try writer.writeAll(contents);
    try writer.writeAll("e12:meta versioni2e4:name1:t12:piece lengthi16384ee12:piece layersdee");
    return output[0..writer.end];
}

test "v2 metainfo: malformed file trees roots and unsupported file attributes fail closed" {
    const Case = struct { contents: []const u8, expected: anyerror };
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    for ([_]Case{
        .{ .contents = "0:d6:lengthi0ee", .expected = error.InvalidFileTree },
        .{ .contents = "1:ai1e", .expected = error.InvalidFileTree },
        .{ .contents = "1:ad0:d6:lengthi1eee", .expected = error.InvalidPiecesRoot },
        .{
            .contents = "1:ad0:d4:attr1:p6:lengthi0eee",
            .expected = error.UnsupportedFileAttributes,
        },
        .{
            .contents = "1:ad0:d6:lengthi0e12:symlink pathl1:beee",
            .expected = error.InvalidSymlink,
        },
        .{
            .contents = "1:ad0:d4:attr1:l6:lengthi1e12:symlink pathl1:beee",
            .expected = error.InvalidSymlink,
        },
        .{
            .contents = "1:ad0:d4:attr1:l12:symlink pathl2:..eee",
            .expected = error.InvalidSymlink,
        },
        .{ .contents = "1:ad0:d6:lengthi0ee1:bdee", .expected = error.InvalidFileTree },
    }) |case| {
        const source = try invalid_tree(case.contents, &bytes);
        try std.testing.expectError(case.expected, parse(source, scratch.buffers()));
    }
}

test "v2 metainfo: aligned byte-space overflow is rejected without integer wrapping" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const source = try (Fixture{
        .length_bytes = std.math.maxInt(i64),
        .second_length_bytes = std.math.maxInt(i64),
        .piece_length_bytes = @as(u64, 1) << 62,
    }).encode(&bytes);
    try std.testing.expectError(error.Overflow, parse(source, scratch.buffers()));
}

test "v2 metainfo: shared roots share one authenticated layer only for equal lengths" {
    const data: [32769]u8 = @splat(0);
    const root_hash = try merkle.root(&data);
    var hashes: [96]u8 = undefined;
    for (0..3) |index| {
        const start = index * 16384;
        Sha256.hash(data[start..@min(start + 16384, data.len)], hashes[index * 32 ..][0..32], .{});
    }
    var bytes: [1024]u8 = undefined;
    var scratch: TestBuffers = .{};
    var fixture: Fixture = .{
        .length_bytes = data.len,
        .second_length_bytes = data.len,
        .root = root_hash,
        .layer_bytes = &hashes,
    };
    const torrent = try parse(try fixture.encode(&bytes), scratch.buffers());
    try std.testing.expectEqual(@as(u32, 6), torrent.piece_count);
    try std.testing.expectEqualDeep(torrent.files[0].piece_layer, torrent.files[1].piece_layer);
    fixture.second_length_bytes = data.len + 1;
    const wrong_length = try fixture.encode(&bytes);
    try std.testing.expectError(error.InvalidPieceLayers, parse(wrong_length, scratch.buffers()));
    fixture.length_bytes = 1;
    fixture.second_length_bytes = null;
    const extra_layer = try fixture.encode(&bytes);
    try std.testing.expectError(error.InvalidPieceLayers, parse(extra_layer, scratch.buffers()));
}

fn deep_fixture(depth: usize, output: []u8) ![]u8 {
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("d4:infod9:file treed");
    for (0..depth) |_| try writer.writeAll("1:ad");
    try writer.writeAll("0:d6:lengthi0ee");
    for (0..depth + 1) |_| try writer.writeByte('e');
    try writer.writeAll("12:meta versioni2e4:name1:t12:piece lengthi16384ee12:piece layersdee");
    return output[0..writer.end];
}

test "v2 metainfo: nested paths use a bounded iterative stack" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const valid = try deep_fixture(4, &bytes);
    const torrent = try parse(valid, scratch.buffers());
    try std.testing.expectEqual(@as(usize, 4), torrent.path_components.len);
    const too_deep = try deep_fixture(64, &bytes);
    try std.testing.expectError(error.NestingTooDeep, parse(too_deep, scratch.buffers()));
}

test "v2 metainfo: empty-only torrents have no synthetic roots or pieces" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const torrent = try parse(try (Fixture{ .length_bytes = 0 }).encode(&bytes), scratch.buffers());
    try std.testing.expectEqual(@as(u64, 0), torrent.length_bytes);
    try std.testing.expectEqual(@as(u64, 0), torrent.aligned_length_bytes);
    try std.testing.expectEqual(@as(u32, 0), torrent.piece_count);
    try std.testing.expect(torrent.files[0].pieces_root == null);
}

test "v2 metainfo: orphan layers malformed layer lengths and source exhaustion are rejected" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const orphan = try (Fixture{ .length_bytes = 0, .layer_bytes = "bad" }).encode(&bytes);
    try std.testing.expectError(error.OrphanPieceLayer, parse(orphan, scratch.buffers()));
    const malformed = try (Fixture{ .length_bytes = 16385, .layer_bytes = "bad" }).encode(&bytes);
    try std.testing.expectError(error.InvalidMerkleLayer, parse(malformed, scratch.buffers()));
    const oversized = try std.testing.allocator.alloc(u8, source_bytes_max + 1);
    defer std.testing.allocator.free(oversized);
    try std.testing.expectError(error.SourceTooLarge, parse(oversized, scratch.buffers()));
}

test "v2 metainfo: deterministic hostile corpus covers ten thousand bounded mutations" {
    var prng = std.Random.Xoshiro256.init(0x0052_1638_4096_0064);
    var input: [1024]u8 = undefined;
    for (0..10000) |_| {
        prng.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_metainfo({}, &smith);
    }
}

test "v2 metainfo: info dictionary borrows local spans and preserves full hash and empty files" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const source = try (Fixture{ .second_empty = true, .private_torrent = true }).encode(&bytes);
    const complete = try parse(source, scratch.buffers());
    const info = source[complete.info.start..complete.info.end];
    const expected = complete.info_hash;
    const torrent = try parse_info(info, scratch.buffers());
    try std.testing.expectEqual(@intFromPtr(info.ptr), @intFromPtr(torrent.source.ptr));
    try std.testing.expectEqualSlices(u8, &expected, &torrent.info_hash);
    try std.testing.expectEqual(@as(u32, 0), torrent.info.start);
    try std.testing.expectEqual(@as(u32, @intCast(info.len)), torrent.info.end);
    try std.testing.expectEqual(@as(u32, 0), torrent.announce.start);
    try std.testing.expectEqual(@as(u32, 0), torrent.announce.end);
    try std.testing.expectEqual(@as(usize, 2), torrent.files.len);
    try std.testing.expect(torrent.private_torrent);
    try std.testing.expect(torrent.files[1].pieces_root == null);
    const path = torrent.path_components[0];
    try std.testing.expectEqualStrings("a", info[path.start..path.end]);
    for (0..info.len) |length| {
        if (parse_info(info[0..length], scratch.buffers())) |_| {
            return error.TruncatedInfoAccepted;
        } else |_| {}
    }
}

test "v2 metainfo: raw info cannot authorize large piece transfer without external layers" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const source = try (Fixture{
        .length_bytes = 32769,
        .layers_present = false,
    }).encode(&bytes);
    try std.testing.expectError(error.MissingPieceLayers, parse(source, scratch.buffers()));
    const tree = try bencode.parse_with_buffer(source, &scratch.nodes, .{});
    const info_index = tree.get(tree.root_index, "info") orelse return error.TestUnexpectedResult;
    const span = tree.get_node(info_index).?.raw;
    const torrent = try parse_info(source[span.start..span.end], scratch.buffers());
    try std.testing.expectEqual(@as(u32, 3), torrent.piece_count);
    try std.testing.expectEqual(@as(u32, 0), torrent.files[0].piece_layer.start);
    try std.testing.expectEqual(@as(u32, 0), torrent.files[0].piece_layer.end);
    try std.testing.expectError(
        error.InvalidMerkleLayer,
        @import("v2_layout.zig").validate(torrent),
    );
}

test "v2 metainfo: info dictionary retains strict schema and capacity rejection" {
    var scratch: TestBuffers = .{};
    try std.testing.expectError(error.InvalidFieldType, parse_info("le", scratch.buffers()));
    try std.testing.expectError(
        error.UnsupportedMetaVersion,
        parse_info("d12:meta versioni3ee", scratch.buffers()),
    );
    try std.testing.expectError(
        error.MissingField,
        parse_info("d12:meta versioni2e6:pieces0:e", scratch.buffers()),
    );
    var bytes: [1024]u8 = undefined;
    const source = try (Fixture{}).encode(&bytes);
    const tree = try bencode.parse_with_buffer(source, &scratch.nodes, .{});
    const info_index = tree.get(tree.root_index, "info") orelse return error.TestUnexpectedResult;
    const span = tree.get_node(info_index).?.raw;
    var buffers = scratch.buffers();
    buffers.files = &.{};
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_info(source[span.start..span.end], buffers),
    );
    buffers = scratch.buffers();
    buffers.path_components = &.{};
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_info(source[span.start..span.end], buffers),
    );
}

test "v2 metainfo: nonempty files reject the upstream all-zero root fixture" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const source = try (Fixture{
        .length_bytes = 32768,
        .piece_length_bytes = 65536,
        .root = @splat(0),
    }).encode(&bytes);
    try std.testing.expectError(error.InvalidPiecesRoot, parse(source, scratch.buffers()));
}

test "v2 metainfo: raw piece layer dictionary span is borrowed and rejects malformed bounds" {
    var scratch: TestBuffers = .{};
    var source: [1024]u8 = undefined;
    const bytes = try (Fixture{}).encode(&source);
    const torrent = try parse(bytes, scratch.buffers());
    const layers = try torrent.piece_layers_bytes();
    try std.testing.expectEqualStrings("de", layers);
    const expected_address = @intFromPtr(bytes.ptr) + torrent.piece_layers.start;
    try std.testing.expectEqual(expected_address, @intFromPtr(layers.ptr));
    var hostile = torrent;
    hostile.piece_layers = .{};
    try std.testing.expectError(error.MissingPieceLayers, hostile.piece_layers_bytes());
    hostile.piece_layers = torrent.info;
    try std.testing.expectError(error.InvalidPieceLayers, hostile.piece_layers_bytes());
    hostile.piece_layers = .{ .start = torrent.piece_layers.start, .end = @intCast(bytes.len) };
    try std.testing.expectError(error.InvalidPieceLayers, hostile.piece_layers_bytes());
    hostile.piece_layers = .{
        .start = torrent.piece_layers.end,
        .end = torrent.piece_layers.start,
    };
    try std.testing.expectError(error.InvalidPieceLayers, hostile.piece_layers_bytes());
    hostile.piece_layers = .{ .start = std.math.maxInt(u32), .end = std.math.maxInt(u32) };
    try std.testing.expectError(error.InvalidPieceLayers, hostile.piece_layers_bytes());
    const raw_info = bytes[torrent.info.start..torrent.info.end];
    const unresolved = try parse_info(raw_info, scratch.buffers());
    try std.testing.expectError(error.MissingPieceLayers, unresolved.piece_layers_bytes());
}

test "v2 metainfo: file tree attributes expose executable hidden and symlink targets" {
    var scratch: TestBuffers = .{};
    var bytes: [1024]u8 = undefined;
    const contents = "1:ad0:d4:attr2:xh6:lengthi0eee" ++
        "4:linkd0:d4:attr1:l12:symlink pathl1:aeee";
    const source = try invalid_tree(contents, &bytes);
    const torrent = try parse(source, scratch.buffers());
    try std.testing.expectEqual(@as(usize, 2), torrent.files.len);
    try std.testing.expect(torrent.files[0].attributes.executable);
    try std.testing.expect(torrent.files[0].attributes.hidden);
    const link = torrent.files[1];
    try std.testing.expect(link.attributes.symlink);
    try std.testing.expectEqual(@as(u64, 0), link.length_bytes);
    try std.testing.expect(link.pieces_root == null);
    var target = try torrent.symlink_target(link);
    try std.testing.expectEqualStrings("a", (try target.next()).?);
    try std.testing.expect((try target.next()) == null);
}

test "v2 metainfo: local data hints are read from root and info dictionaries" {
    var scratch: TestBuffers = .{};
    const source = "d11:collectionsl1:ce4:infod9:file treed1:ad0:d6:lengthi0eeee" ++
        "12:meta versioni2e4:name1:t12:piece lengthi16384e" ++
        "7:similarl20:aaaaaaaaaaaaaaaaaaaaee12:piece layersdee";
    const torrent = try parse(source, scratch.buffers());
    var similar = try torrent.hints.similar(torrent.source);
    try std.testing.expectEqualStrings("aaaaaaaaaaaaaaaaaaaa", (try similar.next()).?);
    var collections = try torrent.hints.collections(torrent.source);
    try std.testing.expectEqualStrings("c", (try collections.next()).?);
    try std.testing.expect((try collections.next()) == null);
}

const LayerCorpus = struct {
    const count = files_max;
    layers: [count][64]u8 = undefined,
    roots: [count]merkle.Hash = undefined,
    order: [count]u16 = undefined,

    fn init(self: *LayerCorpus) void {
        var prng = std.Random.DefaultPrng.init(0x4c41_5945_5253);
        for (0..count) |index| {
            prng.random().bytes(&self.layers[index]);
            self.roots[index] = merkle.parent(
                self.layers[index][0..32].*,
                self.layers[index][32..64].*,
            );
            self.order[index] = @intCast(index);
        }
        std.sort.heap(u16, &self.order, self, less_than);
    }

    fn less_than(self: *const LayerCorpus, left: u16, right: u16) bool {
        return std.mem.order(u8, &self.roots[left], &self.roots[right]) == .lt;
    }

    fn encode(self: *const LayerCorpus, output: []u8) ![]const u8 {
        var writer: std.Io.Writer = .fixed(output);
        try writer.writeAll("d4:infod9:file treed");
        for (0..count) |index| {
            try writer.print("5:f{d:0>4}d0:d6:lengthi32768e11:pieces root32:", .{index});
            try writer.writeAll(&self.roots[index]);
            try writer.writeAll("ee");
        }
        try writer.writeAll("e12:meta versioni2e4:name1:t12:piece lengthi16384ee");
        try writer.writeAll("12:piece layersd");
        for (self.order) |index| {
            try writer.writeAll("32:");
            try writer.writeAll(&self.roots[index]);
            try writer.writeAll("64:");
            try writer.writeAll(&self.layers[index]);
        }
        try writer.writeAll("ee");
        return writer.buffered();
    }
};

test "v2 metainfo: maximum file count matches piece layers through a sorted root index" {
    const allocator = std.testing.allocator;
    const corpus = try allocator.create(LayerCorpus);
    defer allocator.destroy(corpus);
    corpus.init();
    const output = try allocator.alloc(u8, source_bytes_max);
    defer allocator.free(output);
    const source = try corpus.encode(output);
    const nodes = try allocator.alloc(bencode.Node, 8 * files_max + 64);
    defer allocator.free(nodes);
    const files = try allocator.alloc(File, files_max);
    defer allocator.free(files);
    const paths = try allocator.alloc(bencode.Span, files_max);
    defer allocator.free(paths);
    const buffers: Buffers = .{ .nodes = nodes, .files = files, .path_components = paths };
    const torrent = try parse(source, buffers);
    try std.testing.expectEqual(@as(usize, files_max), torrent.files.len);
    for (torrent.files, 0..) |file, index| {
        const layer = source[file.piece_layer.start..file.piece_layer.end];
        try std.testing.expectEqualSlices(u8, &corpus.layers[index], layer);
    }
    const key = std.mem.indexOf(u8, source, "12:piece layersd").? + 16 + 3 + 31;
    output[key] ^= 1;
    try std.testing.expectError(error.OrphanPieceLayer, parse(source, buffers));
}

test "v2 metainfo: a caller root order buffer scales past the default file capacity" {
    const allocator = std.testing.allocator;
    const count = files_max + 904;
    const output = try allocator.alloc(u8, count * 96 + 256);
    defer allocator.free(output);
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("d4:infod9:file treed");
    for (0..count) |index| {
        if (index % 100 == 0) try writer.print("3:d{d:0>2}d", .{index / 100});
        var root: [32]u8 = @splat(0xaa);
        std.mem.writeInt(u32, root[0..4], @intCast(index + 1), .big);
        try writer.print("5:f{d:0>4}d0:d6:lengthi1e11:pieces root32:", .{index});
        try writer.writeAll(&root);
        try writer.writeAll("ee");
        if (index % 100 == 99 or index + 1 == count) try writer.writeAll("e");
    }
    try writer.writeAll("e12:meta versioni2e4:name1:t12:piece lengthi16384ee");
    try writer.writeAll("12:piece layersdee");
    const source = writer.buffered();
    const nodes = try allocator.alloc(bencode.Node, 8 * count + 64);
    defer allocator.free(nodes);
    const files = try allocator.alloc(File, count);
    defer allocator.free(files);
    const paths = try allocator.alloc(bencode.Span, count * 2);
    defer allocator.free(paths);
    const order = try allocator.alloc(u16, count);
    defer allocator.free(order);
    const limited: Buffers = .{ .nodes = nodes, .files = files, .path_components = paths };
    try std.testing.expectError(error.BufferTooSmall, parse(source, limited));
    var scaled = limited;
    scaled.root_order = order;
    const torrent = try parse(source, scaled);
    try std.testing.expectEqual(@as(usize, count), torrent.files.len);
    try @import("v2_layout.zig").validate(torrent);
}
