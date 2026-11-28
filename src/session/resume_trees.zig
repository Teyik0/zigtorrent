const std = @import("std");
const resume_data = @import("../storage/resume_data.zig");
const v2_metainfo = @import("../torrent/metainfo_v2.zig");
const merkle = @import("../torrent/merkle.zig");

pub const entries_max = 1024;
pub const bytes_max = 192 * 1024;
const hash_bytes = 32;
const MerkleTree = resume_data.MerkleTree;

pub const Workspace = struct {
    entries: [entries_max]MerkleTree = undefined,
    bytes: [bytes_max]u8 = undefined,
};

const Arena = struct {
    bytes: []u8,
    used: usize = 0,

    fn take(self: *Arena, length: usize) ![]u8 {
        if (length > self.bytes.len - self.used) return error.TooManyResumeEntries;
        const result = self.bytes[self.used..][0..length];
        self.used += length;
        return result;
    }
};

pub fn generate(torrent: v2_metainfo.Torrent, workspace: *Workspace) ?[]const MerkleTree {
    return generate_checked(torrent, workspace) catch null;
}

fn generate_checked(torrent: v2_metainfo.Torrent, workspace: *Workspace) ![]const MerkleTree {
    const count = try entries_count(torrent);
    if (count == 0 or count > entries_max) return error.TooManyResumeEntries;
    const entries = workspace.entries[0..count];
    for (entries) |*entry| entry.* = .{ .hashes = "" };
    var arena: Arena = .{ .bytes = &workspace.bytes };
    var cursor: usize = 0;
    for (torrent.files) |file| {
        const index = if (torrent.hybrid != null)
            file.v1_index orelse return error.InvalidMetadata
        else
            cursor;
        if (index >= count) return error.InvalidMetadata;
        entries[index] = try file_tree(torrent, file, &arena);
        cursor += pad_slots(torrent, file);
    }
    return entries;
}

fn entries_count(torrent: v2_metainfo.Torrent) !usize {
    if (torrent.hybrid) |hybrid| return hybrid.files_count;
    var count: usize = 0;
    for (torrent.files) |file| count += pad_slots(torrent, file);
    return count;
}

fn pad_slots(torrent: v2_metainfo.Torrent, file: v2_metainfo.File) usize {
    return if (padded(torrent, file)) 2 else 1;
}

fn padded(torrent: v2_metainfo.Torrent, file: v2_metainfo.File) bool {
    return file.length_bytes % torrent.piece_length_bytes != 0;
}

fn file_tree(torrent: v2_metainfo.Torrent, file: v2_metainfo.File, arena: *Arena) !MerkleTree {
    if (file.length_bytes == 0 or file.attributes.padding) return .{ .hashes = "" };
    const blocks = std.math.divCeil(u64, file.length_bytes, merkle.block_bytes) catch
        return error.InvalidMetadata;
    if (blocks == 1) return .{ .hashes = "", .mask = "0", .verified = "1" };
    const root = try span_of(torrent, file.pieces_root orelse return error.InvalidMetadata);
    if (root.len != hash_bytes) return error.InvalidMetadata;
    const leaves = try std.math.ceilPowerOfTwo(u64, blocks);
    const nodes = leaves * 2 - 1;
    const layer = try layer_of(torrent, file);
    const layer_leaves = if (layer.len == 0)
        1
    else
        try std.math.ceilPowerOfTwo(u64, layer.len / hash_bytes);
    const interior = layer_leaves * 2 - 1;
    if (interior > nodes) return error.InvalidMetadata;
    const hashes = try arena.take(@intCast(interior * hash_bytes));
    if (layer.len == 0) {
        @memcpy(hashes[0..hash_bytes], root);
    } else try fill_layer(torrent, layer, hashes, layer_leaves);
    if (!std.mem.eql(u8, hashes[0..hash_bytes], root)) return error.MerkleRootMismatch;
    const mask = try arena.take(@intCast(nodes));
    @memset(mask, '0');
    @memset(mask[0..@intCast(interior)], '1');
    const verified = try arena.take(@intCast(blocks));
    @memset(verified, '0');
    return .{ .hashes = hashes, .mask = mask, .verified = verified };
}

fn layer_of(torrent: v2_metainfo.Torrent, file: v2_metainfo.File) ![]const u8 {
    if (file.length_bytes <= torrent.piece_length_bytes) return "";
    if (file.piece_layer.start == 0 and file.piece_layer.end == 0) return "";
    const layer = try span_of(torrent, file.piece_layer);
    if (layer.len == 0 or layer.len % hash_bytes != 0) return error.InvalidPieceLayers;
    return layer;
}

fn fill_layer(
    torrent: v2_metainfo.Torrent,
    layer: []const u8,
    hashes: []u8,
    layer_leaves: u64,
) !void {
    const first: usize = @intCast((layer_leaves - 1) * hash_bytes);
    @memcpy(hashes[first..][0..layer.len], layer);
    const padding = merkle.zero_hash(try merkle.piece_height(torrent.piece_length_bytes));
    var offset = first + layer.len;
    while (offset < hashes.len) : (offset += hash_bytes) hashes[offset..][0..hash_bytes].* = padding;
    var node: usize = @intCast(layer_leaves - 1);
    while (node > 0) {
        node -= 1;
        const left = hashes[(2 * node + 1) * hash_bytes ..][0..hash_bytes].*;
        const right = hashes[(2 * node + 2) * hash_bytes ..][0..hash_bytes].*;
        hashes[node * hash_bytes ..][0..hash_bytes].* = merkle.parent(left, right);
    }
}

fn span_of(torrent: v2_metainfo.Torrent, span: @import("../bencode.zig").Span) ![]const u8 {
    if (span.start > span.end or span.end > torrent.source.len) return error.InvalidMetadata;
    return torrent.source[span.start..span.end];
}

const TestTorrent = struct {
    source: [hash_bytes * 6]u8 = undefined,
    files: [3]v2_metainfo.File = undefined,

    fn build(self: *TestTorrent, data: []const u8, piece_length: usize) !v2_metainfo.Torrent {
        const root = try merkle.root(data);
        @memcpy(self.source[0..hash_bytes], &root);
        const pieces = try std.math.divCeil(usize, data.len, piece_length);
        for (0..pieces) |piece| {
            const start = piece * piece_length;
            const end = @min(data.len, start + piece_length);
            const hash = try merkle.piece_root(.{
                .bytes = data[start..end],
                .file_length_bytes = data.len,
                .piece_length_bytes = piece_length,
                .piece_index = piece,
            });
            @memcpy(self.source[hash_bytes * (piece + 1) ..][0..hash_bytes], &hash);
        }
        const layer_end: u32 = @intCast(hash_bytes * (pieces + 1));
        const base: v2_metainfo.File = .{
            .length_bytes = data.len,
            .piece_start = 0,
            .piece_count = @intCast(pieces),
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = hash_bytes },
            .piece_layer = .{ .start = hash_bytes, .end = layer_end },
        };
        self.files[0] = base;
        self.files[1] = base;
        self.files[1].length_bytes = 0;
        self.files[1].pieces_root = null;
        self.files[2] = base;
        self.files[2].length_bytes = 100;
        self.files[2].piece_layer = .{};
        return .{
            .source = &self.source,
            .info = .{},
            .name = .{},
            .announce = .{},
            .files = &self.files,
            .path_components = &.{},
            .info_hash = @splat(0),
            .piece_length_bytes = piece_length,
            .length_bytes = data.len + 100,
            .aligned_length_bytes = 0,
            .piece_count = @intCast(pieces + 1),
            .private_torrent = false,
        };
    }
};

test "resume trees: piece layers become libtorrent sparse trees in padded file order" {
    var data: [70000]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @truncate(index *% 7 +% 3);
    var fixture: TestTorrent = .{};
    const torrent = try fixture.build(&data, 32768);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const trees = generate(torrent, workspace).?;
    try std.testing.expectEqual(@as(usize, 5), trees.len);
    try std.testing.expectEqual(@as(usize, 7 * hash_bytes), trees[0].hashes.len);
    try std.testing.expectEqualSlices(u8, fixture.source[0..hash_bytes], trees[0].hashes[0..32]);
    try std.testing.expectEqualStrings("111111100000000", trees[0].mask);
    try std.testing.expectEqualStrings("00000", trees[0].verified);
    try std.testing.expectEqualStrings("", trees[1].hashes);
    try std.testing.expectEqualStrings("", trees[2].mask);
    try std.testing.expectEqualStrings("0", trees[3].mask);
    try std.testing.expectEqualStrings("1", trees[3].verified);
    try std.testing.expectEqualStrings("", trees[4].hashes);
    fixture.source[hash_bytes + 1] ^= 1;
    try std.testing.expect(generate(torrent, workspace) == null);
}
