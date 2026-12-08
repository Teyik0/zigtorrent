const std = @import("std");
const metainfo = @import("metainfo_v2.zig");
const merkle = @import("merkle.zig");

pub const layers_max = metainfo.files_max;
pub const path_components_scaled_max = metainfo.files_scaled_max * 4;
pub const bytes_max = metainfo.source_bytes_scaled_max;
const prefix = "d4:info";
const layer_prefix = "12:piece layersd";

pub const Layer = struct {
    root: [32]u8,
    file_length_bytes: u64,
    piece_count: u32,
    offset_bytes: u32,
    length_bytes: u32,
};

pub const Plan = struct {
    layers: []const Layer,
    hashes_bytes_len: usize,
    metainfo_bytes_len: usize,
};

pub const Limits = struct {
    metainfo_bytes_max: usize = bytes_max,
    hashes_bytes_max: usize = bytes_max,
};

pub fn plan(torrent: metainfo.Torrent, layers: []Layer, limits: Limits) !Plan {
    const info = try validate(torrent);
    const storage = std.mem.sliceAsBytes(layers[0..@min(layers.len, layers_max)]);
    if (overlap(storage, torrent.source) or
        overlap(storage, std.mem.sliceAsBytes(torrent.files)) or
        overlap(storage, std.mem.sliceAsBytes(torrent.path_components)))
        return error.InvalidMetadata;
    var count: usize = 0;
    for (torrent.files) |file| {
        if (file.length_bytes <= torrent.piece_length_bytes) continue;
        const root = try file_root(torrent, file);
        try insert(layers, &count, .{
            .root = root,
            .file_length_bytes = file.length_bytes,
            .piece_count = file.piece_count,
            .offset_bytes = 0,
            .length_bytes = file.piece_count * 32,
        });
    }
    var hashes_bytes_len: usize = 0;
    var metainfo_bytes_len: usize = prefix.len + info.len + layer_prefix.len + 2;
    for (layers[0..count]) |*layer| {
        layer.offset_bytes = @intCast(hashes_bytes_len);
        hashes_bytes_len += layer.length_bytes;
        if (hashes_bytes_len > @min(limits.hashes_bytes_max, bytes_max))
            return error.BufferTooSmall;
        metainfo_bytes_len += 36 + decimal_digits(layer.length_bytes) + layer.length_bytes;
    }
    if (metainfo_bytes_len > @min(limits.metainfo_bytes_max, bytes_max))
        return error.MetainfoTooLarge;
    return .{
        .layers = layers[0..count],
        .hashes_bytes_len = hashes_bytes_len,
        .metainfo_bytes_len = metainfo_bytes_len,
    };
}

pub fn encode(
    torrent: metainfo.Torrent,
    layout: Plan,
    hashes: []const u8,
    output: []u8,
) ![]const u8 {
    try check_layout(torrent, layout);
    if (hashes.len < layout.hashes_bytes_len or output.len < layout.metainfo_bytes_len)
        return error.BufferTooSmall;
    const destination = output[0..layout.metainfo_bytes_len];
    const info = try validate(torrent);
    if (overlap(destination, info) or overlap(destination, hashes[0..layout.hashes_bytes_len]) or
        overlap(destination, std.mem.sliceAsBytes(layout.layers)))
        return error.InvalidMetadata;
    for (layout.layers) |layer| {
        const bytes = hashes[layer.offset_bytes..][0..layer.length_bytes];
        try merkle.validate_layer(.{
            .file_length_bytes = layer.file_length_bytes,
            .piece_length_bytes = torrent.piece_length_bytes,
            .hashes = bytes,
            .expected_root = layer.root,
        });
    }
    return write_bundle(info, layout, hashes, destination);
}

fn check_layout(torrent: metainfo.Torrent, layout: Plan) !void {
    const info = try validate(torrent);
    if (layout.layers.len > layers_max) return error.InvalidMetadata;
    var hashes_bytes_len: usize = 0;
    var metainfo_bytes_len: usize = prefix.len + info.len + layer_prefix.len + 2;
    for (layout.layers, 0..) |layer, index| {
        if (index != 0 and std.mem.order(u8, &layout.layers[index - 1].root, &layer.root) != .lt)
            return error.InvalidMetadata;
        const length_bytes = std.math.mul(u32, layer.piece_count, 32) catch
            return error.InvalidMetadata;
        if (layer.offset_bytes != hashes_bytes_len or layer.length_bytes != length_bytes)
            return error.InvalidMetadata;
        hashes_bytes_len += layer.length_bytes;
        metainfo_bytes_len += 36 + decimal_digits(layer.length_bytes) + layer.length_bytes;
    }
    if (layout.hashes_bytes_len != hashes_bytes_len or
        layout.metainfo_bytes_len != metainfo_bytes_len) return error.InvalidMetadata;
    if (hashes_bytes_len > bytes_max) return error.BufferTooSmall;
    if (metainfo_bytes_len > bytes_max) return error.MetainfoTooLarge;
    try check_layers_used(torrent, layout.layers);
}

fn check_layers_used(torrent: metainfo.Torrent, layers: []const Layer) !void {
    var used: [(layers_max + 7) / 8]u8 = @splat(0);
    for (torrent.files) |file| {
        if (file.length_bytes <= torrent.piece_length_bytes) continue;
        const root = try file_root(torrent, file);
        const index = find_layer(layers, root) orelse return error.InvalidMetadata;
        const layer = layers[index];
        if (layer.file_length_bytes != file.length_bytes or layer.piece_count != file.piece_count)
            return error.InvalidPieceLayers;
        used[index / 8] |= @as(u8, 1) << @intCast(index % 8);
    }
    for (0..layers.len) |index| {
        if (used[index / 8] & (@as(u8, 1) << @intCast(index % 8)) == 0)
            return error.InvalidMetadata;
    }
}

fn find_layer(layers: []const Layer, root: [32]u8) ?usize {
    var low: usize = 0;
    var high = layers.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        switch (std.mem.order(u8, &layers[middle].root, &root)) {
            .lt => low = middle + 1,
            .gt => high = middle,
            .eq => return middle,
        }
    }
    return null;
}

fn validate(torrent: metainfo.Torrent) ![]const u8 {
    if (torrent.source.len > bytes_max) return error.SourceTooLarge;
    if (torrent.info.start > torrent.info.end or torrent.info.end > torrent.source.len)
        return error.InvalidMetadata;
    const info = torrent.source[torrent.info.start..torrent.info.end];
    if (info.len < 2 or info[0] != 'd' or info[info.len - 1] != 'e')
        return error.InvalidMetadata;
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
    if (!std.mem.eql(u8, &hash, &torrent.info_hash)) return error.HashMismatch;
    if (torrent.files.len == 0 or torrent.files.len > metainfo.files_scaled_max)
        return error.TooManyFiles;
    if (torrent.path_components.len > path_components_scaled_max) return error.InvalidMetadata;
    if (torrent.piece_length_bytes < merkle.block_bytes or
        torrent.piece_length_bytes > 64 * 1024 * 1024 or
        !std.math.isPowerOfTwo(torrent.piece_length_bytes)) return error.InvalidPieceLength;
    var length_bytes: u64 = 0;
    var pieces: u64 = 0;
    for (torrent.files) |file| {
        const count = file.length_bytes / torrent.piece_length_bytes +
            @intFromBool(file.length_bytes % torrent.piece_length_bytes != 0);
        if (file.piece_count != count or file.piece_start != pieces)
            return error.InvalidMetadata;
        pieces = std.math.add(u64, pieces, count) catch return error.InvalidMetadata;
        length_bytes = std.math.add(u64, length_bytes, file.length_bytes) catch
            return error.InvalidMetadata;
        if (pieces > metainfo.pieces_max) return error.TooManyPieces;
        if (file.length_bytes == 0) {
            if (file.pieces_root != null) return error.InvalidPiecesRoot;
        } else _ = try file_root(torrent, file);
    }
    if (pieces != torrent.piece_count or length_bytes != torrent.length_bytes or
        pieces * torrent.piece_length_bytes != torrent.aligned_length_bytes)
        return error.InvalidMetadata;
    return info;
}

fn file_root(torrent: metainfo.Torrent, file: metainfo.File) ![32]u8 {
    const root = file.pieces_root orelse return error.InvalidPiecesRoot;
    if (root.start > root.end or root.end > torrent.source.len or root.end - root.start != 32)
        return error.InvalidPiecesRoot;
    return torrent.source[root.start..root.end][0..32].*;
}

fn insert(layers: []Layer, count: *usize, entry: Layer) !void {
    var position: usize = 0;
    while (position < count.*) : (position += 1) {
        switch (std.mem.order(u8, &entry.root, &layers[position].root)) {
            .lt => break,
            .eq => {
                if (entry.file_length_bytes != layers[position].file_length_bytes or
                    entry.piece_count != layers[position].piece_count)
                    return error.InvalidPieceLayers;
                return;
            },
            .gt => {},
        }
    }
    if (count.* >= @min(layers.len, layers_max)) return error.BufferTooSmall;
    var index = count.*;
    while (index > position) : (index -= 1) layers[index] = layers[index - 1];
    layers[position] = entry;
    count.* += 1;
}

fn decimal_digits(value: u32) usize {
    var remaining = value;
    var count: usize = 1;
    while (remaining >= 10) : (remaining /= 10) count += 1;
    return count;
}

fn write_bundle(info: []const u8, layout: Plan, hashes: []const u8, output: []u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll(prefix);
    try writer.writeAll(info);
    try writer.writeAll(layer_prefix);
    for (layout.layers) |layer| {
        try writer.writeAll("32:");
        try writer.writeAll(&layer.root);
        try writer.print("{d}:", .{layer.length_bytes});
        try writer.writeAll(hashes[layer.offset_bytes..][0..layer.length_bytes]);
    }
    try writer.writeAll("ee");
    if (writer.buffered().len != layout.metainfo_bytes_len) return error.InvalidMetadata;
    return writer.buffered();
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const left = @intFromPtr(first.ptr);
    const right = @intFromPtr(second.ptr);
    return if (left >= right) left - right < second.len else right - left < first.len;
}

const bencode = @import("../bencode.zig");
const Profile = enum { large, small, empty, conflict };
const Fixture = struct {
    source: [1024]u8 = undefined,
    nodes: [256]bencode.Node = undefined,
    files: [8]metainfo.File = undefined,
    paths: [16]bencode.Span = undefined,
    hashes: [128]u8 = undefined,

    fn buffers(self: *Fixture) metainfo.Buffers {
        return .{ .nodes = &self.nodes, .files = &self.files, .path_components = &self.paths };
    }

    fn torrent(self: *Fixture, profile: Profile) !metainfo.Torrent {
        @memset(self.hashes[0..32], 0x11);
        @memset(self.hashes[32..64], 0x22);
        @memset(self.hashes[64..96], 0x33);
        @memset(self.hashes[96..128], 0x44);
        var first: [32]u8 = undefined;
        var second: [32]u8 = undefined;
        _ = try std.fmt.hexToBytes(
            &first,
            "5189c77d29fe5d546a045ec46986852785fea5c13ac7da9c115ff5fb6edf817c",
        );
        _ = try std.fmt.hexToBytes(
            &second,
            "71cdd0136a799e7ef615ddd2aaeee3d0bae2eb8dbcac7b88ceb70ff131ecce55",
        );
        var writer: std.Io.Writer = .fixed(&self.source);
        try writer.writeAll("d9:file treed");
        switch (profile) {
            .large, .conflict => {
                try write_file(&writer, "a", 16385, second);
                try write_file(&writer, "b", 16385, first);
                try write_file(&writer, "c", if (profile == .conflict) 16386 else 16385, second);
            },
            .small => try write_file(&writer, "a", 3, try merkle.root("abc")),
            .empty => try write_file(&writer, "a", 0, null),
        }
        try writer.writeAll("e12:meta versioni2e4:name2:v212:piece lengthi16384ee");
        return metainfo.parse_info(writer.buffered(), self.buffers());
    }
};

fn write_file(writer: *std.Io.Writer, name: []const u8, length: u64, root: ?[32]u8) !void {
    try writer.print("{d}:{s}d0:d6:lengthi{d}e", .{ name.len, name, length });
    if (root) |hash| {
        try writer.writeAll("11:pieces root32:");
        try writer.writeAll(&hash);
    }
    try writer.writeAll("ee");
}

test "v2 bundle: sorted shared roots reconstruct complete borrowed metainfo without hash changes" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent(.large);
    const hash = torrent.info_hash;
    var layers: [64]Layer = undefined;
    const layout = try plan(torrent, &layers, .{});
    try std.testing.expectEqual(@as(usize, 2), layout.layers.len);
    try std.testing.expectEqual(@as(usize, 128), layout.hashes_bytes_len);
    try std.testing.expectEqual(@as(u32, 0), layers[0].offset_bytes);
    try std.testing.expectEqual(@as(u32, 64), layers[1].offset_bytes);
    try std.testing.expect(std.mem.order(u8, &layers[0].root, &layers[1].root) == .lt);
    var output: [2048]u8 = undefined;
    const bytes = try encode(torrent, layout, &fixture.hashes, &output);
    try std.testing.expectEqual(layout.metainfo_bytes_len, bytes.len);
    const complete = try metainfo.parse(bytes, fixture.buffers());
    try std.testing.expectEqualSlices(u8, &hash, &complete.info_hash);
    try std.testing.expectEqual(@as(usize, 3), complete.files.len);
    try std.testing.expectEqual(@as(u32, 6), complete.piece_count);
    try std.testing.expectEqual(@intFromPtr(output[0..].ptr), @intFromPtr(complete.source.ptr));
    const first_layer = complete.files[0].piece_layer;
    const third_layer = complete.files[2].piece_layer;
    try std.testing.expectEqualDeep(first_layer, third_layer);
    try std.testing.expectEqualSlices(
        u8,
        fixture.hashes[64..128],
        complete.source[first_layer.start..first_layer.end],
    );
    @memset(&fixture.source, 0);
    try std.testing.expectEqualSlices(u8, &hash, &complete.info_hash);
}

test "v2 bundle: empty and small files need no hash storage" {
    for ([_]Profile{ .small, .empty }) |profile| {
        var fixture: Fixture = .{};
        const torrent = try fixture.torrent(profile);
        var layers: [0]Layer = .{};
        const layout = try plan(torrent, &layers, .{ .hashes_bytes_max = 0 });
        try std.testing.expectEqual(@as(usize, 0), layout.layers.len);
        try std.testing.expectEqual(@as(usize, 0), layout.hashes_bytes_len);
        var output: [1024]u8 = undefined;
        const bytes = try encode(torrent, layout, &.{}, &output);
        const complete = try metainfo.parse(bytes, fixture.buffers());
        try std.testing.expectEqualSlices(u8, &torrent.info_hash, &complete.info_hash);
    }
}

test "v2 bundle: admission limits and inconsistent shared roots fail before encoding" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent(.large);
    var layers: [64]Layer = undefined;
    const layout = try plan(torrent, &layers, .{});
    try std.testing.expectError(error.BufferTooSmall, plan(torrent, layers[0..1], .{}));
    try std.testing.expectError(
        error.BufferTooSmall,
        plan(torrent, &layers, .{ .hashes_bytes_max = 127 }),
    );
    try std.testing.expectError(
        error.MetainfoTooLarge,
        plan(torrent, &layers, .{ .metainfo_bytes_max = layout.metainfo_bytes_len - 1 }),
    );
    const conflicting = try fixture.torrent(.conflict);
    try std.testing.expectError(error.InvalidPieceLayers, plan(conflicting, &layers, .{}));
}

test "v2 bundle: short output altered plans roots hashes and aliases are rejected" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent(.large);
    var layers: [64]Layer = undefined;
    const layout = try plan(torrent, &layers, .{});
    var output: [2048]u8 = undefined;
    for (0..layout.metainfo_bytes_len) |length| {
        try std.testing.expectError(
            error.BufferTooSmall,
            encode(torrent, layout, &fixture.hashes, output[0..length]),
        );
    }
    try std.testing.expectError(
        error.BufferTooSmall,
        encode(torrent, layout, fixture.hashes[0..127], &output),
    );
    layers[0].offset_bytes = 1;
    try std.testing.expectError(
        error.InvalidMetadata,
        encode(torrent, layout, &fixture.hashes, &output),
    );
    layers[0].offset_bytes = 0;
    fixture.hashes[0] ^= 1;
    try std.testing.expectError(
        error.MerkleRootMismatch,
        encode(torrent, layout, &fixture.hashes, &output),
    );
    fixture.hashes[0] ^= 1;
    try std.testing.expectError(
        error.InvalidMetadata,
        encode(torrent, layout, &fixture.hashes, &fixture.source),
    );
    try std.testing.expectError(
        error.InvalidMetadata,
        encode(torrent, layout, &fixture.hashes, std.mem.sliceAsBytes(&layers)),
    );
    fixture.source[0] = 'l';
    try std.testing.expectError(error.InvalidMetadata, plan(torrent, &layers, .{}));
}

test "v2 bundle: more than sixty four distinct layers plan and encode within files_max" {
    const piece_length: u64 = 16384;
    const files_count = 80;
    var source: [files_count * 32 + 2]u8 = undefined;
    source[0] = 'd';
    source[source.len - 1] = 'e';
    var files: [files_count]metainfo.File = undefined;
    for (&files, 0..) |*file, index| {
        const start = 1 + index * 32;
        @memset(source[start..][0..32], @intCast(files_count - index));
        file.* = .{
            .length_bytes = 2 * piece_length,
            .piece_start = @intCast(index * 2),
            .piece_count = 2,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = @intCast(start), .end = @intCast(start + 32) },
        };
    }
    var torrent: metainfo.Torrent = .{
        .source = &source,
        .files = &files,
        .path_components = &.{},
        .info = .{ .start = 0, .end = source.len },
        .name = .{},
        .announce = .{},
        .info_hash = undefined,
        .piece_length_bytes = piece_length,
        .length_bytes = files_count * 2 * piece_length,
        .aligned_length_bytes = files_count * 2 * piece_length,
        .piece_count = files_count * 2,
        .private_torrent = false,
    };
    std.crypto.hash.sha2.Sha256.hash(&source, &torrent.info_hash, .{});
    const layers = try std.testing.allocator.alloc(Layer, layers_max);
    defer std.testing.allocator.free(layers);
    const layout = try plan(torrent, layers, .{});
    try std.testing.expectEqual(@as(usize, files_count), layout.layers.len);
    try check_layout(torrent, layout);
    layers[3].root[0] ^= 0xff;
    try std.testing.expectError(error.InvalidMetadata, check_layout(torrent, layout));
}

test "v2 bundle: bounded hostile catalogues cannot escape caller capacities" {
    try std.testing.fuzz({}, fuzz_catalogue, .{});
    var random = std.Random.Xoshiro256.init(0x0052_0009_0022_0016);
    var input: [128]u8 = undefined;
    for (0..1000) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_catalogue({}, &smith);
    }
}

fn fuzz_catalogue(_: void, smith: *std.testing.Smith) !void {
    var fixture: Fixture = .{};
    var torrent = try fixture.torrent(.large);
    const mode = smith.index(9);
    switch (mode) {
        0 => {},
        1 => torrent.info.end = smith.value(u32),
        2 => torrent.piece_length_bytes = smith.value(u64),
        3 => torrent.length_bytes = smith.value(u64),
        4 => torrent.piece_count = smith.value(u32),
        5 => fixture.files[0].piece_count = smith.value(u32),
        6 => fixture.files[0].pieces_root = .{
            .start = smith.value(u32),
            .end = smith.value(u32),
        },
        7 => fixture.files[1].length_bytes = smith.value(u64),
        8 => torrent.aligned_length_bytes = smith.value(u64),
        else => return error.TestUnexpectedResult,
    }
    var layers: [64]Layer = undefined;
    const layout = plan(torrent, &layers, .{}) catch |err| {
        if (mode == 0) return err;
        return;
    };
    var output: [2048]u8 = undefined;
    const bytes = encode(torrent, layout, &fixture.hashes, &output) catch |err| {
        if (mode == 0) return err;
        return;
    };
    try std.testing.expect(bytes.len <= output.len and bytes.len == layout.metainfo_bytes_len);
    try std.testing.expect(layout.layers.len <= layers_max);
    try std.testing.expect(layout.hashes_bytes_len <= fixture.hashes.len);
}
