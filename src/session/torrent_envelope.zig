const std = @import("std");
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo.zig");
const tiers = @import("../tracker/tiers.zig");

pub const info_bytes_max = @import("../peer/metadata.zig").metadata_bytes_limit;
const url_bytes_max = @import("../tracker/url.zig").url_bytes_max;
const entry_overhead_bytes = 7;
const fields_overhead_bytes = 41;
pub const overhead_bytes = fields_overhead_bytes + url_bytes_max + tiers.urls_bytes_max +
    tiers.trackers_max * entry_overhead_bytes;
pub const layers_bytes_max = @import("../torrent/metainfo_v2.zig").pieces_max * 32 + 4096;
pub const bytes_max = info_bytes_max + overhead_bytes + layers_bytes_max;
pub const inline_bytes_max = @import("../peer/metadata.zig").metadata_bytes_max + overhead_bytes;

pub fn bytes_for(info_bytes: usize) usize {
    return info_bytes + overhead_bytes + layers_bytes_max;
}
pub const envelope_depth_max = bencode.depth_max + 1;
pub const View = struct {
    info: []const u8,
    piece_layers: ?[]const u8 = null,
    catalog: tiers.Catalog,
};

pub fn decode(source: []const u8, nodes: []bencode.Node) !View {
    if (source.len == 0 or source.len > bytes_max) return error.InputTooLarge;
    if (source[0] != 'd') return error.InvalidFieldType;
    var offset: usize = 1;
    var previous: ?[]const u8 = null;
    var fields: usize = 0;
    var info: ?[]const u8 = null;
    var piece_layers: ?[]const u8 = null;
    var announce: ?[]const u8 = null;
    var catalog: tiers.Catalog = .{};
    var has_tiers = false;
    while (offset < source.len and source[offset] != 'e') {
        if (fields == bencode.dict_keys_max) return error.TooManyKeys;
        fields += 1;
        const key_tree = try bencode.parse_prefix_with_buffer(source[offset..], nodes, .{});
        const key = try string_root(key_tree);
        if (previous) |last| switch (std.mem.order(u8, last, key)) {
            .lt => {},
            .eq => return error.DuplicateKey,
            .gt => return error.UnsortedKeys,
        };
        previous = key;
        offset += key_tree.source.len;
        const value = try bencode.parse_prefix_with_buffer(source[offset..], nodes, .{
            .dict_keys_max = bencode.dict_keys_limit,
        });
        if (std.mem.eql(u8, key, "info")) {
            if ((value.root() orelse return error.InvalidFieldType).data != .dict)
                return error.InvalidFieldType;
            if (value.source.len > info_bytes_max) return error.InputTooLarge;
            info = value.source;
        } else if (std.mem.eql(u8, key, "announce-list")) {
            try catalog.read_tiers(value, value.root_index);
            has_tiers = true;
        } else if (std.mem.eql(u8, key, "announce")) {
            announce = try string_root(value);
        } else if (std.mem.eql(u8, key, "piece layers")) {
            if ((value.root() orelse return error.InvalidFieldType).data != .dict)
                return error.InvalidFieldType;
            piece_layers = value.source;
        }
        offset += value.source.len;
    }
    if (offset >= source.len) return error.UnexpectedEof;
    if (offset + 1 != source.len) return error.InvalidFormat;
    if (!has_tiers) if (announce) |address| try catalog.append_usable(address, 0);
    return .{
        .info = info orelse return error.MissingField,
        .piece_layers = piece_layers,
        .catalog = catalog,
    };
}

fn string_root(tree: bencode.Tree) ![]const u8 {
    const root = tree.root() orelse return error.InvalidFieldType;
    if (root.data != .string) return error.InvalidFieldType;
    return tree.bytes(root.data.string) orelse return error.InvalidFieldType;
}

pub fn copy_catalog(source: tiers.Catalog, output: []u8) !tiers.Catalog {
    try source.validate();
    var length: usize = 0;
    for (source.entries[0..source.len]) |entry| length += entry.url.len;
    if (output.len < length) return error.BufferTooSmall;
    for (source.entries[0..source.len]) |entry|
        if (overlaps(output[0..length], entry.url)) return error.OverlappingBuffers;
    var result: tiers.Catalog = .{ .truncated = source.truncated };
    var offset: usize = 0;
    for (source.entries[0..source.len]) |entry| {
        @memmove(output[offset..][0..entry.url.len], entry.url);
        try result.append(output[offset..][0..entry.url.len], entry.tier);
        offset += entry.url.len;
    }
    return result;
}

pub fn encode(torrent: metainfo.Torrent, catalog: tiers.Catalog, output: []u8) ![]const u8 {
    const info = try torrent.info_bytes();
    if (info.len == 0 or info.len > info_bytes_max) return error.InputTooLarge;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &hash, .{});
    if (!std.mem.eql(u8, &hash, &torrent.info_hash)) return error.InfoHashMismatch;
    const view: View = .{ .info = info, .catalog = catalog };
    const length = try encoded_length(view);
    if (output.len < length) return error.OutputTooSmall;
    if (overlaps(output[0..length], torrent.source)) return error.OverlappingBuffers;
    return encode_view(view, output);
}

pub fn encode_view(view: View, output: []u8) ![]const u8 {
    const length = try encoded_length(view);
    if (output.len < length) return error.OutputTooSmall;
    const destination = output[0..length];
    if (overlaps(destination, view.info)) return error.OverlappingBuffers;
    if (view.piece_layers) |layers| {
        if (overlaps(destination, layers)) return error.OverlappingBuffers;
    }
    for (view.catalog.entries[0..view.catalog.len]) |entry|
        if (overlaps(output[0..length], entry.url)) return error.OverlappingBuffers;
    var writer: std.Io.Writer = .fixed(destination);
    try writer.writeByte('d');
    try view.catalog.write_fields(&writer);
    try writer.writeAll("4:info");
    try writer.writeAll(view.info);
    if (view.piece_layers) |layers| {
        try writer.writeAll("12:piece layers");
        try writer.writeAll(layers);
    }
    try writer.writeByte('e');
    return writer.buffered();
}

fn encoded_length(view: View) !usize {
    if (view.info.len == 0 or view.info.len > info_bytes_max) return error.InputTooLarge;
    try view.catalog.validate();
    var length: usize = view.info.len + 8;
    if (view.piece_layers) |layers| {
        if (layers.len > layers_bytes_max) return error.InputTooLarge;
        length += 15 + layers.len;
    }
    if (view.catalog.len != 0) {
        length += 10 + string_length(view.catalog.entries[0].url) + 17 + 1;
        for (view.catalog.entries[0..view.catalog.len], 0..) |entry, index| {
            length += string_length(entry.url);
            if (index == 0 or view.catalog.entries[index - 1].tier != entry.tier) length += 2;
        }
    }
    if (length > bytes_max) return error.InputTooLarge;
    return length;
}

fn string_length(bytes: []const u8) usize {
    var digits: usize = 1;
    var remaining = bytes.len;
    while (remaining >= 10) : (remaining /= 10) digits += 1;
    return digits + 1 + bytes.len;
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const first = @intFromPtr(left.ptr);
    const second = @intFromPtr(right.ptr);
    return if (first <= second) second - first < left.len else first - second < right.len;
}

test "torrent envelope: raw info and known tracker tiers round trip without reconstruction" {
    const info = "d6:lengthi0e4:name4:data12:piece lengthi4e6:pieces0:e";
    var nodes: [64]bencode.Node = undefined;
    var files: [1]metainfo.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try metainfo.parse_info(info, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var catalog: tiers.Catalog = .{};
    try catalog.append("udp://127.0.0.1:1", 0);
    try catalog.append("https://tracker.example/announce", 1);
    var output: [512]u8 = undefined;
    const exported = try encode(torrent, catalog, &output);
    const restored = try decode(exported, &nodes);
    try std.testing.expectEqualSlices(u8, info, restored.info);
    try std.testing.expectEqual(@as(usize, 2), restored.catalog.len);
    try std.testing.expectEqualStrings(catalog.entries[1].url, restored.catalog.entries[1].url);
    try std.testing.expectEqual(@as(u8, 1), restored.catalog.entries[1].tier);
}

fn nested_envelope(depth: usize, output: []u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("d4:infod1:x");
    try writer.splatByteAll('l', depth);
    try writer.splatByteAll('e', depth + 2);
    return writer.buffered();
}

test "torrent envelope: outer dictionary and info subtree have explicit separate depth budgets" {
    var source: [256]u8 = undefined;
    var nodes: [128]bencode.Node = undefined;
    const accepted = try nested_envelope(bencode.depth_max - 1, &source);
    _ = try decode(accepted, &nodes);
    try std.testing.expectEqual(@as(usize, 65), envelope_depth_max);
    const hostile = try nested_envelope(bencode.depth_max, &source);
    try std.testing.expectError(error.NestingTooDeep, decode(hostile, &nodes));
    try std.testing.expectError(error.DuplicateKey, decode("d4:infode4:infodee", &nodes));
    try std.testing.expectError(error.UnsortedKeys, decode("d4:infode1:ai1ee", &nodes));
    try std.testing.expectError(error.InvalidFormat, decode("d4:infodeee", &nodes));
    try std.testing.expectError(error.UnexpectedEof, decode("d4:infode", &nodes));
}

test "torrent envelope: 32 MiB info plus 16 complete tiers fits the declared envelope budget" {
    const allocator = std.testing.allocator;
    const info = try allocator.alloc(u8, info_bytes_max);
    defer allocator.free(info);
    const output = try allocator.alloc(u8, bytes_max);
    defer allocator.free(output);
    const base = "d6:lengthi0e4:name4:data12:piece lengthi4e6:pieces0:";
    const value_length = info_bytes_max - base.len - 3 - 9 - 1;
    var writer: std.Io.Writer = .fixed(info);
    try writer.writeAll(base);
    try writer.print("1:z{d}:", .{value_length});
    try writer.splatByteAll('a', value_length);
    try writer.writeByte('e');
    try std.testing.expectEqual(info_bytes_max, writer.buffered().len);
    var nodes: [64]bencode.Node = undefined;
    var files: [1]metainfo.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try metainfo.parse_info(writer.buffered(), .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const address: [2048]u8 = @splat('a');
    var catalog: tiers.Catalog = .{};
    for (0..16) |tier| try catalog.append(&address, @intCast(tier));
    const bytes = try encode(torrent, catalog, output);
    try std.testing.expectEqual(@as(usize, info_bytes_max + 34969), bytes.len);
    try std.testing.expect(bytes.len <= info_bytes_max + overhead_bytes);
    const restored = try decode(bytes, &nodes);
    try std.testing.expectEqualSlices(u8, info, restored.info);
    const layers = try allocator.alloc(u8, layers_bytes_max + 1);
    defer allocator.free(layers);
    var oversized = restored;
    oversized.piece_layers = layers;
    try std.testing.expectError(error.InputTooLarge, encode_view(oversized, output));
    var urls: [32774]u8 = undefined;
    const copied = try copy_catalog(restored.catalog, &urls);
    try std.testing.expectEqual(@as(usize, 16), copied.len);
    try std.testing.expectEqual(@as(usize, 2048), copied.entries[15].url.len);
}

fn fuzz_envelope(_: void, smith: *std.testing.Smith) !void {
    var input: [2048]u8 = undefined;
    const length = smith.slice(&input);
    var nodes: [128]bencode.Node = undefined;
    const view = decode(input[0..length], &nodes) catch return;
    try std.testing.expect(view.info.len <= info_bytes_max);
    try std.testing.expect(view.catalog.len <= tiers.trackers_max);
    const start = @intFromPtr(view.info.ptr) - @intFromPtr(&input);
    try std.testing.expect(start <= length and view.info.len <= length - start);
    if (view.piece_layers) |layers| {
        const layer_start = @intFromPtr(layers.ptr) - @intFromPtr(&input);
        try std.testing.expect(layer_start <= length and layers.len <= length - layer_start);
    }
    for (view.catalog.entries[0..view.catalog.len]) |entry| {
        try std.testing.expect(entry.url.len <= 2048);
        const url_start = @intFromPtr(entry.url.ptr) - @intFromPtr(&input);
        try std.testing.expect(url_start <= length and entry.url.len <= length - url_start);
    }
    var output: [8192]u8 = undefined;
    const rebuilt = try encode_view(view, &output);
    const decoded = try decode(rebuilt, &nodes);
    try std.testing.expectEqualSlices(u8, view.info, decoded.info);
    if (view.piece_layers) |layers| {
        try std.testing.expectEqualSlices(u8, layers, decoded.piece_layers.?);
    } else try std.testing.expect(decoded.piece_layers == null);
}

test "torrent envelope: bounded parser fuzzing keeps all borrowed spans within the input" {
    try std.testing.fuzz({}, fuzz_envelope, .{});
}

test "torrent envelope: hash mismatch aliases and short outputs cannot publish changed metadata" {
    var source = "d6:lengthi0e4:name4:data12:piece lengthi4e6:pieces0:e".*;
    var nodes: [64]bencode.Node = undefined;
    var files: [1]metainfo.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try metainfo.parse_info(&source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var output: [128]u8 = @splat(0xa5);
    try std.testing.expectError(error.OutputTooSmall, encode(torrent, .{}, output[0..8]));
    var catalog: tiers.Catalog = .{};
    try catalog.append("udp://127.0.0.1:1", 0);
    var overlapping = torrent;
    overlapping.source = &output;
    overlapping.info = .{ .start = 0, .end = source.len };
    @memcpy(output[0..source.len], &source);
    try std.testing.expectError(error.OverlappingBuffers, encode(overlapping, .{}, &output));
    @memset(&output, 0xa5);
    source[19] ^= 1;
    try std.testing.expectError(error.InfoHashMismatch, encode(torrent, catalog, &output));
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
}

test "torrent envelope: validated raw piece layers survive normalization and catalog rebuild" {
    const info = "d12:meta versioni2e1:xi1ee";
    const layers = "d32:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa32:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbe";
    const source = "d8:announce17:udp://127.0.0.1:14:info" ++ info ++
        "12:piece layers" ++ layers ++ "e";
    var nodes: [128]bencode.Node = undefined;
    const view = try decode(source, &nodes);
    try std.testing.expectEqualSlices(u8, info, view.info);
    try std.testing.expectEqualSlices(u8, layers, view.piece_layers.?);
    var normalized = view;
    normalized.catalog = .{};
    var output: [512]u8 = undefined;
    const bundle = try encode_view(normalized, &output);
    const expected = "d4:info" ++ info ++ "12:piece layers" ++ layers ++ "e";
    try std.testing.expectEqualSlices(u8, expected, bundle);
    const decoded = try decode(bundle, &nodes);
    try std.testing.expectEqualSlices(u8, layers, decoded.piece_layers.?);
    try std.testing.expectEqual(@as(usize, 0), decoded.catalog.len);
    var rebuilt: [512]u8 = undefined;
    const exported = try encode_view(view, &rebuilt);
    const restored = try decode(exported, &nodes);
    try std.testing.expectEqualSlices(u8, info, restored.info);
    try std.testing.expectEqualSlices(u8, layers, restored.piece_layers.?);
    try std.testing.expectEqual(@as(usize, 1), restored.catalog.len);
}

test "torrent envelope: piece layer dictionaries reject hostile shape ordering and truncation" {
    var nodes: [128]bencode.Node = undefined;
    const source = "d4:infode12:piece layersd1:a0:ee";
    for (0..source.len) |length| {
        if (decode(source[0..length], &nodes)) |_| {
            return error.AcceptedTruncatedEnvelope;
        } else |_| {}
    }
    const wrong_type = "d4:infode12:piece layers0:e";
    const duplicate_outer = "d4:infode12:piece layersde12:piece layersdee";
    const duplicate_inner = "d4:infode12:piece layersd1:a0:1:a0:ee";
    const unsorted = "d4:infode12:piece layersd1:b0:1:a0:ee";
    try std.testing.expectError(error.InvalidFieldType, decode(wrong_type, &nodes));
    try std.testing.expectError(error.DuplicateKey, decode(duplicate_outer, &nodes));
    try std.testing.expectError(error.DuplicateKey, decode(duplicate_inner, &nodes));
    try std.testing.expectError(error.UnsortedKeys, decode(unsorted, &nodes));
    var deep: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&deep);
    try writer.writeAll("d4:infode12:piece layersd1:x");
    try writer.splatByteAll('l', bencode.depth_max);
    try writer.splatByteAll('e', bencode.depth_max + 2);
    try std.testing.expectError(error.NestingTooDeep, decode(writer.buffered(), &nodes));
}

test "torrent envelope: borrowed info layers and trackers cannot alias encoded output" {
    const source = "d4:infod1:xi1ee12:piece layersd1:a0:ee";
    var nodes: [64]bencode.Node = undefined;
    const original = try decode(source, &nodes);
    var output: [256]u8 = @splat(0xa5);
    const pristine = output;
    try std.testing.expectError(error.OutputTooSmall, encode_view(original, output[0..8]));
    try std.testing.expectEqualSlices(u8, &pristine, &output);
    var alias = original;
    @memcpy(output[0..original.info.len], original.info);
    alias.info = output[0..original.info.len];
    const info_before = output;
    try std.testing.expectError(error.OverlappingBuffers, encode_view(alias, &output));
    try std.testing.expectEqualSlices(u8, &info_before, &output);
    alias = original;
    const layers = original.piece_layers.?;
    @memcpy(output[0..layers.len], layers);
    alias.piece_layers = output[0..layers.len];
    const layers_before = output;
    try std.testing.expectError(error.OverlappingBuffers, encode_view(alias, &output));
    try std.testing.expectEqualSlices(u8, &layers_before, &output);
    alias = original;
    const tracker = "udp://127.0.0.1:1";
    @memcpy(output[0..tracker.len], tracker);
    try alias.catalog.append(output[0..tracker.len], 0);
    const tracker_before = output;
    try std.testing.expectError(error.OverlappingBuffers, encode_view(alias, &output));
    try std.testing.expectEqualSlices(u8, &tracker_before, &output);
}

fn fuzz_layered_envelope(_: void, smith: *std.testing.Smith) !void {
    var root: [32]u8 = undefined;
    var hashes: [32]u8 = undefined;
    for (&root) |*byte| byte.* = smith.value(u8);
    for (&hashes) |*byte| byte.* = smith.value(u8);
    var source: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source);
    try writer.writeAll("d4:infod1:x32:");
    try writer.writeAll(&root);
    try writer.writeAll("e12:piece layersd32:");
    try writer.writeAll(&root);
    try writer.writeAll("32:");
    try writer.writeAll(&hashes);
    try writer.writeAll("ee");
    var nodes: [128]bencode.Node = undefined;
    var view = try decode(writer.buffered(), &nodes);
    try view.catalog.append("udp://127.0.0.1:1", 0);
    if (smith.value(bool)) try view.catalog.append("https://example.invalid/announce", 1);
    var normalized: [512]u8 = undefined;
    var bare = view;
    bare.catalog = .{};
    const bundled = try encode_view(bare, &normalized);
    const decoded = try decode(bundled, &nodes);
    try std.testing.expectEqualSlices(u8, view.info, decoded.info);
    try std.testing.expectEqualSlices(u8, view.piece_layers.?, decoded.piece_layers.?);
    try std.testing.expectEqual(@as(usize, 0), decoded.catalog.len);
    var output: [1024]u8 = undefined;
    const exported = try encode_view(view, &output);
    const restored = try decode(exported, &nodes);
    try std.testing.expectEqualSlices(u8, view.info, restored.info);
    try std.testing.expectEqualSlices(u8, view.piece_layers.?, restored.piece_layers.?);
    try std.testing.expectEqual(view.catalog.len, restored.catalog.len);
    for (view.catalog.entries[0..view.catalog.len], 0..) |expected, index| {
        const actual = restored.catalog.entries[index];
        try std.testing.expectEqualStrings(expected.url, actual.url);
        try std.testing.expectEqual(expected.tier, actual.tier);
    }
}

test "torrent envelope: bounded generated layer dictionaries preserve bytes and tracker tiers" {
    try std.testing.fuzz({}, fuzz_layered_envelope, .{});
}
