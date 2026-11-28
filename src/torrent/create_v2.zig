const std = @import("std");
const bencode = @import("../bencode.zig");
const metainfo = @import("metainfo.zig");
const metainfo_v2 = @import("metainfo_v2.zig");
const create = @import("create.zig");
const merkle = @import("merkle.zig");
const tracker_tiers = @import("../tracker/tiers.zig");
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const Options = struct {
    name: []const u8,
    files: []const metainfo.File,
    path_bytes: []const u8 = "",
    path_components: []const bencode.Span = &.{},
    piece_length_bytes: u32,
    multi_file: bool = false,
    announce: []const u8 = "",
    catalog: tracker_tiers.Catalog = .{},
    comment: []const u8 = "",
    created_by: []const u8 = "",
    private_torrent: bool = false,
    hybrid: bool = false,
    order_scratch: []u32 = &.{},
};

pub const FileDigest = struct {
    root: merkle.Hash = @splat(0),
    layer_start: u32 = 0,
    layer_count: u32 = 0,
};

pub const Buffers = struct {
    read: []u8,
    layers: []u8,
    hashes: []u8 = &.{},
    output: []u8,
    digests: []FileDigest,
    order: []u32,
};

pub const Result = struct {
    bytes: []const u8,
    info_hash: [32]u8,
    info_hash_v1: ?[20]u8,
};

const Digests = struct {
    files: []FileDigest,
    order: []u32,
    layers_count: u32 = 0,
    pieces: []const u8 = &.{},
};

const Hashing = struct {
    options: Options,
    buffers: Buffers,
    digests: *Digests,
    legacy: ?*create.PieceHasher,
};

pub fn legacy_options(options: Options) create.Options {
    return .{
        .name = options.name,
        .files = options.files,
        .path_bytes = options.path_bytes,
        .path_components = options.path_components,
        .piece_length_bytes = options.piece_length_bytes,
        .multi_file = options.multi_file,
        .announce = options.announce,
        .catalog = options.catalog,
        .comment = options.comment,
        .created_by = options.created_by,
        .private_torrent = options.private_torrent,
        .align_files = options.hybrid,
        .order_scratch = options.order_scratch,
    };
}

pub fn validate(options: Options) !void {
    _ = try create.validate(legacy_options(options));
    _ = try merkle.piece_height(options.piece_length_bytes);
    if (options.multi_file) {
        for (1..options.files.len) |index| {
            const order = compare_paths(options, options.files[index - 1], options.files[index]);
            if (order != .lt) return error.UnsortedFiles;
        }
    }
    var pieces: u64 = 0;
    for (options.files) |file| pieces += piece_count(file.length_bytes, options.piece_length_bytes);
    if (pieces > metainfo_v2.pieces_max) return error.TooManyPieces;
}

pub fn layer_bytes(options: Options) !u64 {
    try validate(options);
    var total_bytes: u64 = 0;
    for (options.files) |file| {
        if (file.length_bytes <= options.piece_length_bytes) continue;
        total_bytes += piece_count(file.length_bytes, options.piece_length_bytes) * 32;
    }
    return total_bytes;
}

pub fn sort_files(
    path_bytes: []const u8,
    path_components: []const bencode.Span,
    files: []metainfo.File,
) !void {
    const context: Options = .{
        .name = "",
        .files = files,
        .path_bytes = path_bytes,
        .path_components = path_components,
        .piece_length_bytes = 0,
    };
    for (files) |file| {
        const start: usize = file.path_components_start;
        if (start > path_components.len or
            file.path_components_count > path_components.len - start) return error.InvalidPath;
        for (components(context, file)) |span| {
            if (span.start > span.end or span.end > path_bytes.len) return error.InvalidPath;
        }
    }
    std.sort.heap(metainfo.File, files, context, file_less_than);
}

fn file_less_than(context: Options, left: metainfo.File, right: metainfo.File) bool {
    return compare_paths(context, left, right) == .lt;
}

fn compare_paths(options: Options, left: metainfo.File, right: metainfo.File) std.math.Order {
    const first = components(options, left);
    const second = components(options, right);
    const shared = @min(first.len, second.len);
    for (first[0..shared], second[0..shared]) |a, b| {
        const order = std.mem.order(
            u8,
            options.path_bytes[a.start..a.end],
            options.path_bytes[b.start..b.end],
        );
        if (order != .eq) return order;
    }
    return std.math.order(first.len, second.len);
}

fn components(options: Options, file: metainfo.File) []const bencode.Span {
    const start: usize = file.path_components_start;
    return options.path_components[start..][0..file.path_components_count];
}

fn piece_count(length_bytes: u64, piece_length_bytes: u64) u64 {
    return length_bytes / piece_length_bytes + @intFromBool(length_bytes % piece_length_bytes != 0);
}

fn validate_buffers(options: Options, buffers: Buffers) !void {
    const legacy = legacy_options(options);
    const all = [_][]u8{ buffers.read, buffers.layers, buffers.hashes, buffers.output };
    for (all, 0..) |first, index| {
        for (all[index + 1 ..]) |second| try create.validate_output(legacy, first, second);
    }
    if (buffers.read.len == 0 or buffers.digests.len < options.files.len or
        buffers.order.len < options.files.len) return error.BufferTooSmall;
    if (try layer_bytes(options) > buffers.layers.len) return error.BufferTooSmall;
}

pub fn create_torrent(options: Options, reader: anytype, buffers: Buffers) !Result {
    try validate(options);
    try validate_buffers(options, buffers);
    const legacy = legacy_options(options);
    var digests: Digests = .{
        .files = buffers.digests[0..options.files.len],
        .order = buffers.order[0..options.files.len],
    };
    @memset(digests.files, .{});
    var hasher: ?create.PieceHasher = if (options.hybrid) try create.PieceHasher.init(
        try create.content_length(legacy),
        options.piece_length_bytes,
        buffers.hashes,
    ) else null;
    const hashing: Hashing = .{
        .options = options,
        .buffers = buffers,
        .digests = &digests,
        .legacy = if (hasher) |*value| value else null,
    };
    var offset_bytes: u64 = 0;
    for (options.files, 0..) |file, index| {
        try hash_file(hashing, reader, index);
        offset_bytes += file.length_bytes;
        const padding_bytes = create.padding_after(legacy, index, offset_bytes);
        if (hashing.legacy) |legacy_hasher|
            try hash_zeros(buffers.read, legacy_hasher, padding_bytes);
        offset_bytes += padding_bytes;
    }
    if (hasher) |*value| digests.pieces = try value.finish();
    return encode(options, &digests, buffers.layers, buffers.output);
}

pub fn preview(options: Options, buffers: Buffers) !Result {
    try validate(options);
    try validate_buffers(options, buffers);
    var digests: Digests = .{
        .files = buffers.digests[0..options.files.len],
        .order = buffers.order[0..options.files.len],
    };
    for (options.files, digests.files, 0..) |file, *digest, index| {
        var root: merkle.Hash = @splat(0);
        std.mem.writeInt(u32, root[0..4], @intCast(index), .big);
        const layered = file.length_bytes > options.piece_length_bytes;
        const count = if (layered) piece_count(file.length_bytes, options.piece_length_bytes) else 0;
        digest.* = .{
            .root = root,
            .layer_start = digests.layers_count,
            .layer_count = @intCast(count),
        };
        digests.layers_count += @intCast(count);
    }
    @memset(buffers.layers[0 .. @as(usize, digests.layers_count) * 32], 0);
    if (options.hybrid) {
        const total = try create.content_length(legacy_options(options));
        const pieces = piece_count(total, options.piece_length_bytes) * 20;
        if (pieces > buffers.hashes.len) return error.BufferTooSmall;
        digests.pieces = buffers.hashes[0..@intCast(pieces)];
        @memset(buffers.hashes[0..@intCast(pieces)], 0);
    }
    return encode(options, &digests, buffers.layers, buffers.output);
}

fn hash_zeros(read: []u8, hasher: *create.PieceHasher, length_bytes: u64) !void {
    var remaining_bytes = length_bytes;
    while (remaining_bytes != 0) {
        const count: usize = @intCast(@min(read.len, remaining_bytes));
        @memset(read[0..count], 0);
        try hasher.update(read[0..count]);
        remaining_bytes -= count;
    }
}

fn hash_file(hashing: Hashing, reader: anytype, index: usize) !void {
    const length_bytes = hashing.options.files[index].length_bytes;
    if (length_bytes == 0) return;
    const piece_bytes: u64 = hashing.options.piece_length_bytes;
    const height = try merkle.piece_height(piece_bytes);
    const layered = length_bytes > piece_bytes;
    const digests = hashing.digests;
    digests.files[index].layer_start = digests.layers_count;
    var builder = try merkle.Builder.init(if (layered) piece_bytes else length_bytes);
    var remaining_bytes = length_bytes;
    var piece_remaining_bytes = @min(piece_bytes, length_bytes);
    const read = hashing.buffers.read;
    while (remaining_bytes != 0) {
        const count_max: usize = @intCast(@min(read.len, piece_remaining_bytes));
        const count = try reader.read(read[0..count_max]);
        if (count == 0) return error.TruncatedInput;
        if (count > count_max) return error.InvalidReadLength;
        try builder.update(read[0..count]);
        if (hashing.legacy) |legacy_hasher| try legacy_hasher.update(read[0..count]);
        remaining_bytes -= count;
        piece_remaining_bytes -= count;
        if (!layered or piece_remaining_bytes != 0) continue;
        try append_layer(hashing, index, try builder.finish_at_height(height));
        if (remaining_bytes == 0) break;
        piece_remaining_bytes = @min(piece_bytes, remaining_bytes);
        builder = try merkle.Builder.init(piece_remaining_bytes);
    }
    digests.files[index].root = if (layered)
        try merkle.layer_root(.{
            .piece_length_bytes = piece_bytes,
            .hashes = layer_slice(digests, hashing.buffers.layers, index),
        })
    else
        try builder.finish();
}

fn append_layer(hashing: Hashing, index: usize, hash: merkle.Hash) !void {
    const digests = hashing.digests;
    const start = @as(usize, digests.layers_count) * 32;
    if (start + 32 > hashing.buffers.layers.len) return error.BufferTooSmall;
    hashing.buffers.layers[start..][0..32].* = hash;
    digests.layers_count += 1;
    digests.files[index].layer_count += 1;
}

fn layer_slice(digests: *const Digests, layers: []const u8, index: usize) []const u8 {
    const file = digests.files[index];
    const start = @as(usize, file.layer_start) * 32;
    return layers[start..][0 .. @as(usize, file.layer_count) * 32];
}

fn encode(options: Options, digests: *const Digests, layers: []const u8, output: []u8) !Result {
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("d");
    if (options.announce.len != 0) {
        try writer.writeAll("8:announce");
        try create.write_string(&writer, options.announce);
    }
    try options.catalog.write_fields(&writer);
    if (options.comment.len != 0) {
        try writer.writeAll("7:comment");
        try create.write_string(&writer, options.comment);
    }
    if (options.created_by.len != 0) {
        try writer.writeAll("10:created by");
        try create.write_string(&writer, options.created_by);
    }
    try writer.writeAll("4:info");
    const info_start = writer.buffered().len;
    try write_info(&writer, options, digests);
    const info_end = writer.buffered().len;
    try write_layers(&writer, options, digests, layers);
    try writer.writeAll("e");
    const info = output[info_start..info_end];
    var result: Result = .{
        .bytes = writer.buffered(),
        .info_hash = undefined,
        .info_hash_v1 = null,
    };
    Sha256.hash(info, &result.info_hash, .{});
    if (options.hybrid) {
        var legacy_hash: [20]u8 = undefined;
        Sha1.hash(info, &legacy_hash, .{});
        result.info_hash_v1 = legacy_hash;
    }
    return result;
}

fn write_info(writer: *std.Io.Writer, options: Options, digests: *const Digests) !void {
    try writer.writeAll("d");
    if (options.hybrid and !options.multi_file)
        try create.write_attributes(writer, options.files[0].attributes);
    try writer.writeAll("9:file tree");
    try write_tree(writer, options, digests);
    if (options.hybrid) {
        if (options.multi_file) {
            try write_legacy_files(writer, options);
        } else {
            try writer.print("6:lengthi{d}e", .{options.files[0].length_bytes});
        }
    }
    try writer.writeAll("12:meta versioni2e4:name");
    try create.write_string(writer, options.name);
    try writer.print("12:piece lengthi{d}e", .{options.piece_length_bytes});
    if (options.hybrid) {
        try writer.writeAll("6:pieces");
        try create.write_string(writer, digests.pieces);
    }
    if (options.private_torrent) try writer.writeAll("7:privatei1e");
    try writer.writeAll("e");
}

fn write_tree(writer: *std.Io.Writer, options: Options, digests: *const Digests) !void {
    try writer.writeAll("d");
    if (!options.multi_file) {
        try create.write_string(writer, options.name);
        try writer.writeAll("d");
        try write_leaf(writer, options, digests, 0);
        return writer.writeAll("ee");
    }
    var open_count: usize = 0;
    for (options.files, 0..) |file, index| {
        const names = components(options, file);
        const shared = if (index == 0)
            0
        else
            shared_directories(options, options.files[index - 1], file);
        while (open_count > shared) : (open_count -= 1) try writer.writeAll("e");
        while (open_count + 1 < names.len) : (open_count += 1) {
            try write_component(writer, options, names[open_count]);
            try writer.writeAll("d");
        }
        try write_component(writer, options, names[names.len - 1]);
        try writer.writeAll("d");
        try write_leaf(writer, options, digests, index);
        try writer.writeAll("e");
    }
    while (open_count != 0) : (open_count -= 1) try writer.writeAll("e");
    try writer.writeAll("e");
}

fn shared_directories(options: Options, previous: metainfo.File, current: metainfo.File) usize {
    const first = components(options, previous);
    const second = components(options, current);
    var count: usize = 0;
    while (count + 1 < first.len and count + 1 < second.len) : (count += 1) {
        const a = first[count];
        const b = second[count];
        const left = options.path_bytes[a.start..a.end];
        if (!std.mem.eql(u8, left, options.path_bytes[b.start..b.end])) break;
    }
    return count;
}

fn write_component(writer: *std.Io.Writer, options: Options, span: bencode.Span) !void {
    try create.write_string(writer, options.path_bytes[span.start..span.end]);
}

fn write_leaf(
    writer: *std.Io.Writer,
    options: Options,
    digests: *const Digests,
    index: usize,
) !void {
    const file = options.files[index];
    try writer.writeAll("0:d");
    try create.write_attributes(writer, file.attributes);
    try writer.print("6:lengthi{d}e", .{file.length_bytes});
    if (file.length_bytes != 0) {
        try writer.writeAll("11:pieces root32:");
        try writer.writeAll(&digests.files[index].root);
    }
    try writer.writeAll("e");
}

fn write_legacy_files(writer: *std.Io.Writer, options: Options) !void {
    const legacy = legacy_options(options);
    try writer.writeAll("5:filesl");
    var offset_bytes: u64 = 0;
    for (options.files, 0..) |file, index| {
        try writer.writeAll("d");
        try create.write_attributes(writer, file.attributes);
        try writer.print("6:lengthi{d}e4:pathl", .{file.length_bytes});
        for (components(options, file)) |span| try write_component(writer, options, span);
        try writer.writeAll("ee");
        offset_bytes += file.length_bytes;
        const padding_bytes = create.padding_after(legacy, index, offset_bytes);
        if (padding_bytes != 0) try create.write_padding(writer, padding_bytes);
        offset_bytes += padding_bytes;
    }
    try writer.writeAll("e");
}

const LayerOrder = struct {
    digests: *const Digests,

    fn less_than(self: LayerOrder, left: u32, right: u32) bool {
        const files = self.digests.files;
        return std.mem.order(u8, &files[left].root, &files[right].root) == .lt;
    }
};

fn write_layers(
    writer: *std.Io.Writer,
    options: Options,
    digests: *const Digests,
    layers: []const u8,
) !void {
    var count: usize = 0;
    for (options.files, 0..) |file, index| {
        if (file.length_bytes <= options.piece_length_bytes) continue;
        digests.order[count] = @intCast(index);
        count += 1;
    }
    const order = digests.order[0..count];
    std.sort.heap(u32, order, LayerOrder{ .digests = digests }, LayerOrder.less_than);
    try writer.writeAll("12:piece layersd");
    for (order, 0..) |index, position| {
        const root = &digests.files[index].root;
        if (position != 0 and std.mem.eql(u8, root, &digests.files[order[position - 1]].root))
            continue;
        try create.write_string(writer, root);
        try create.write_string(writer, layer_slice(digests, layers, index));
    }
    try writer.writeAll("e");
}

const TestReader = struct {
    bytes: []const u8,
    offset: usize = 0,

    fn read(self: *TestReader, output: []u8) !usize {
        const count = @min(@min(output.len, 7000), self.bytes.len - self.offset);
        @memcpy(output[0..count], self.bytes[self.offset..][0..count]);
        self.offset += count;
        return count;
    }
};

const TestParse = struct {
    nodes: [256]bencode.Node = undefined,
    files: [8]metainfo_v2.File = undefined,
    paths: [16]bencode.Span = undefined,

    fn buffers(self: *TestParse) metainfo_v2.Buffers {
        return .{ .nodes = &self.nodes, .files = &self.files, .path_components = &self.paths };
    }
};

const TestCorpus = struct {
    content: [57000]u8 = undefined,
    read: [9000]u8 = undefined,
    layers: [256]u8 = undefined,
    hashes: [400]u8 = undefined,
    output: [4096]u8 = undefined,
    digests: [8]FileDigest = undefined,
    order: [8]u32 = undefined,

    const path_bytes = "aedbc";
    const paths = [_]bencode.Span{
        .{ .start = 0, .end = 1 }, .{ .start = 2, .end = 3 }, .{ .start = 3, .end = 4 },
        .{ .start = 2, .end = 3 }, .{ .start = 4, .end = 5 }, .{ .start = 1, .end = 2 },
    };
    const files = [_]metainfo.File{
        .{ .length_bytes = 3, .path_components_start = 0, .path_components_count = 1 },
        .{
            .length_bytes = 40000,
            .path_components_start = 1,
            .path_components_count = 2,
            .attributes = .{ .executable = true },
        },
        .{ .length_bytes = 0, .path_components_start = 3, .path_components_count = 2 },
        .{ .length_bytes = 16997, .path_components_start = 5, .path_components_count = 1 },
    };

    fn options(hybrid: bool) Options {
        return .{
            .name = "root",
            .files = &files,
            .path_bytes = path_bytes,
            .path_components = &paths,
            .piece_length_bytes = 16384,
            .multi_file = true,
            .announce = "http://tracker.example/announce",
            .hybrid = hybrid,
        };
    }

    fn create_with(self: *TestCorpus, value: Options) !Result {
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index *% 131 +% 7);
        var reader: TestReader = .{ .bytes = &self.content };
        return create_torrent(value, &reader, .{
            .read = &self.read,
            .layers = &self.layers,
            .hashes = &self.hashes,
            .output = &self.output,
            .digests = &self.digests,
            .order = &self.order,
        });
    }

    fn file_bytes(self: *const TestCorpus, index: usize) []const u8 {
        var start: usize = 0;
        for (files[0..index]) |file| start += @intCast(file.length_bytes);
        return self.content[start..][0..@intCast(files[index].length_bytes)];
    }
};

test "create v2: file tree piece layers and pieces roots round trip through the v2 parser" {
    var corpus: TestCorpus = .{};
    const result = try corpus.create_with(TestCorpus.options(false));
    try std.testing.expect(result.info_hash_v1 == null);
    var scratch: TestParse = .{};
    const torrent = try metainfo_v2.parse(result.bytes, scratch.buffers());
    try std.testing.expectEqualSlices(u8, &result.info_hash, &torrent.info_hash);
    try std.testing.expect(torrent.hybrid == null);
    try std.testing.expectEqual(@as(usize, 4), torrent.files.len);
    try std.testing.expectEqual(@as(u32, 1 + 3 + 0 + 2), torrent.piece_count);
    try @import("v2_layout.zig").validate(torrent);
    for (torrent.files, 0..) |file, index| {
        try std.testing.expectEqual(TestCorpus.files[index].length_bytes, file.length_bytes);
        const span = file.pieces_root orelse {
            try std.testing.expectEqual(@as(u64, 0), file.length_bytes);
            continue;
        };
        const expected = try merkle.root(corpus.file_bytes(index));
        try std.testing.expectEqualSlices(u8, &expected, torrent.source[span.start..span.end]);
    }
    try std.testing.expect(torrent.files[1].attributes.executable);
    try std.testing.expect(torrent.files[1].piece_layer.end != 0);
    try std.testing.expect(torrent.files[3].piece_layer.end != 0);
}

test "create v2: hybrid aligns legacy files with padding and authenticates both hashes" {
    var corpus: TestCorpus = .{};
    const result = try corpus.create_with(TestCorpus.options(true));
    var scratch: TestParse = .{};
    const torrent = try metainfo_v2.parse(result.bytes, scratch.buffers());
    const hybrid = torrent.hybrid orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualSlices(u8, &result.info_hash_v1.?, &hybrid.info_hash);
    try std.testing.expectEqual(@as(u64, 4 * 16384 + 16997), hybrid.length_bytes);
    try std.testing.expectEqual(@as(u32, 6), hybrid.files_count);
    const layout = @import("v2_layout.zig");
    try layout.validate(torrent);
    var piece_bytes: [16384]u8 = undefined;
    for (0..torrent.piece_count) |index| {
        const piece = try layout.info(torrent, @intCast(index));
        const file = corpus.file_bytes(piece.file_index);
        const start: usize = @intCast(piece.file_piece_index * 16384);
        @memcpy(piece_bytes[0..piece.length_bytes], file[start..][0..piece.length_bytes]);
        try layout.verify(torrent, piece, piece_bytes[0..piece.length_bytes]);
    }
    var corrupt = corpus.file_bytes(0)[0..3].*;
    corrupt[0] ^= 1;
    const first = try layout.info(torrent, 0);
    try std.testing.expectError(error.HashMismatch, layout.verify(torrent, first, &corrupt));
}

test "create v2: single file hybrid keeps name attributes and exact legacy length" {
    var corpus: TestCorpus = .{};
    const single = [_]metainfo.File{.{
        .length_bytes = 20000,
        .path_components_start = 0,
        .path_components_count = 0,
        .attributes = .{ .executable = true, .hidden = true },
    }};
    const result = try corpus.create_with(.{
        .name = "single.bin",
        .files = &single,
        .piece_length_bytes = 16384,
        .hybrid = true,
        .private_torrent = true,
    });
    var scratch: TestParse = .{};
    const torrent = try metainfo_v2.parse(result.bytes, scratch.buffers());
    try std.testing.expect(torrent.private_torrent);
    try std.testing.expectEqual(@as(u64, 20000), torrent.hybrid.?.length_bytes);
    try std.testing.expect(torrent.files[0].attributes.executable);
    try std.testing.expect(torrent.files[0].attributes.hidden);
    const root = try merkle.root(corpus.content[0..20000]);
    const span = torrent.files[0].pieces_root.?;
    try std.testing.expectEqualSlices(u8, &root, torrent.source[span.start..span.end]);
}

test "create v2: unsorted paths invalid geometry short buffers and truncated input fail" {
    var corpus: TestCorpus = .{};
    var unsorted = TestCorpus.files;
    std.mem.swap(metainfo.File, &unsorted[0], &unsorted[3]);
    var options = TestCorpus.options(true);
    options.files = &unsorted;
    try std.testing.expectError(error.UnsortedFiles, corpus.create_with(options));
    try sort_files(TestCorpus.path_bytes, &TestCorpus.paths, &unsorted);
    try std.testing.expectEqualDeep(TestCorpus.files, unsorted);
    options = TestCorpus.options(false);
    options.piece_length_bytes = 16384 * 3;
    try std.testing.expectError(error.InvalidPieceLength, corpus.create_with(options));
    options.piece_length_bytes = 8192;
    try std.testing.expectError(error.InvalidPieceLength, corpus.create_with(options));
    var reader: TestReader = .{ .bytes = corpus.content[0..100] };
    var buffers: Buffers = .{
        .read = &corpus.read,
        .layers = &corpus.layers,
        .output = &corpus.output,
        .digests = &corpus.digests,
        .order = &corpus.order,
    };
    options = TestCorpus.options(false);
    try std.testing.expectError(error.TruncatedInput, create_torrent(options, &reader, buffers));
    reader = .{ .bytes = &corpus.content };
    buffers.layers = corpus.layers[0..32];
    try std.testing.expectError(error.BufferTooSmall, create_torrent(options, &reader, buffers));
}

const ManyFiles = struct {
    const count = 200;
    names: [count * 4]u8 = undefined,
    paths: [count]bencode.Span = undefined,
    files: [count]metainfo.File = undefined,
    content: [count * 20000]u8 = undefined,
    read: [9000]u8 = undefined,
    layers: [count * 64]u8 = undefined,
    hashes: [count * 2 * 20]u8 = undefined,
    output: [96 * 1024]u8 = undefined,
    digests: [count]FileDigest = undefined,
    order: [count]u32 = undefined,
    nodes: [count * 32]bencode.Node = undefined,
    parsed_files: [count * 2]metainfo_v2.File = undefined,
    parsed_paths: [count * 4]bencode.Span = undefined,

    fn init(self: *ManyFiles) !void {
        for (0..count) |index| {
            const name = self.names[index * 4 ..][0..4];
            _ = try std.fmt.bufPrint(name, "{d:0>4}", .{index});
            self.paths[index] = .{ .start = @intCast(index * 4), .end = @intCast(index * 4 + 4) };
            self.files[index] = .{
                .length_bytes = 1 + (index * 97) % 20000,
                .path_components_start = @intCast(index),
                .path_components_count = 1,
            };
        }
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% 3);
    }

    fn options(self: *ManyFiles, hybrid: bool) Options {
        return .{
            .name = "many",
            .files = &self.files,
            .path_bytes = &self.names,
            .path_components = &self.paths,
            .piece_length_bytes = 16384,
            .multi_file = true,
            .hybrid = hybrid,
            .order_scratch = &self.order,
        };
    }

    fn buffers(self: *ManyFiles) Buffers {
        return .{
            .read = &self.read,
            .layers = &self.layers,
            .hashes = &self.hashes,
            .output = &self.output,
            .digests = &self.digests,
            .order = &self.order,
        };
    }
};

test "create v2: catalogues beyond the former 64 file cap round trip for v2 and hybrid" {
    const many = try std.testing.allocator.create(ManyFiles);
    defer std.testing.allocator.destroy(many);
    try many.init();
    for ([_]bool{ false, true }) |hybrid| {
        const preview_bytes = (try preview(many.options(hybrid), many.buffers())).bytes.len;
        var reader: TestReader = .{ .bytes = &many.content };
        const result = try create_torrent(many.options(hybrid), &reader, many.buffers());
        try std.testing.expectEqual(preview_bytes, result.bytes.len);
        const torrent = try metainfo_v2.parse(result.bytes, .{
            .nodes = &many.nodes,
            .files = &many.parsed_files,
            .path_components = &many.parsed_paths,
        });
        try std.testing.expectEqual(@as(usize, ManyFiles.count), torrent.files.len);
        try std.testing.expectEqual(hybrid, torrent.hybrid != null);
    }
    var short = many.buffers();
    short.digests = many.digests[0 .. ManyFiles.count - 1];
    try std.testing.expectError(error.BufferTooSmall, preview(many.options(false), short));
}
