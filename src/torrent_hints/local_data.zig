const std = @import("std");
const metainfo = @import("../torrent/metainfo.zig");
const file_attributes = @import("../torrent/file_attributes.zig");

pub const hints_max = 64;
pub const collection_bytes_max = 256;

pub const Known = struct {
    info_hash: [20]u8,
    source: []const u8,
    hints: file_attributes.LocalDataHints,
};

pub const Reason = enum(u8) { similar, collection, both };

pub const Match = struct { index: u32, reason: Reason };

pub fn of(torrent: metainfo.Torrent) Known {
    return .{ .info_hash = torrent.info_hash, .source = torrent.source, .hints = torrent.hints };
}

pub fn matches(added: Known, known: []const Known, output: []Match) ![]const Match {
    if (known.len > std.math.maxInt(u32)) return error.TooManyTorrents;
    try validate(added);
    var count: usize = 0;
    for (known, 0..) |candidate, index| {
        if (std.mem.eql(u8, &candidate.info_hash, &added.info_hash)) continue;
        const similar = try lists_hash(added, candidate.info_hash) or
            try lists_hash(candidate, added.info_hash);
        const shared = try shares_collection(added, candidate);
        if (!similar and !shared) continue;
        if (count == output.len) return error.BufferTooSmall;
        output[count] = .{
            .index = @intCast(index),
            .reason = if (similar and shared) .both else if (similar) .similar else .collection,
        };
        count += 1;
    }
    return output[0..count];
}

fn validate(value: Known) !void {
    var similar = try value.hints.similar(value.source);
    var similar_count: usize = 0;
    while (try similar.next()) |hash| {
        if (hash.len != 20) return error.InvalidLocalDataHints;
        similar_count += 1;
        if (similar_count > hints_max) return error.TooManyLocalDataHints;
    }
    var collections = try value.hints.collections(value.source);
    var collection_count: usize = 0;
    while (try collections.next()) |name| {
        if (name.len == 0 or name.len > collection_bytes_max) return error.InvalidLocalDataHints;
        collection_count += 1;
        if (collection_count > hints_max) return error.TooManyLocalDataHints;
    }
}

fn lists_hash(value: Known, info_hash: [20]u8) !bool {
    var similar = try value.hints.similar(value.source);
    var visited: usize = 0;
    while (try similar.next()) |hash| : (visited += 1) {
        if (visited == hints_max) return error.TooManyLocalDataHints;
        if (std.mem.eql(u8, hash, &info_hash)) return true;
    }
    return false;
}

fn shares_collection(first: Known, second: Known) !bool {
    var outer = try first.hints.collections(first.source);
    var visited: usize = 0;
    while (try outer.next()) |name| : (visited += 1) {
        if (visited == hints_max) return error.TooManyLocalDataHints;
        var inner = try second.hints.collections(second.source);
        var inner_visited: usize = 0;
        while (try inner.next()) |other| : (inner_visited += 1) {
            if (inner_visited == hints_max) return error.TooManyLocalDataHints;
            if (std.mem.eql(u8, name, other)) return true;
        }
    }
    return false;
}

fn parse_test(source: []const u8, nodes: []@import("../bencode.zig").Node) !Known {
    var files: [4]metainfo.File = undefined;
    var components: [8]@import("../bencode.zig").Span = undefined;
    const torrent = try metainfo.parse(source, .{
        .nodes = nodes,
        .files = &files,
        .path_components = &components,
    });
    return of(torrent);
}

test "BEP 38 local data: similar hashes and shared collections select reuse candidates" {
    const Node = @import("../bencode.zig").Node;
    var nodes_added: [64]Node = undefined;
    var nodes_first: [64]Node = undefined;
    var nodes_second: [64]Node = undefined;
    var nodes_other: [64]Node = undefined;
    const info_x = "d6:lengthi1e4:name1:x12:piece lengthi16384e6:pieces20:" ++
        "aaaaaaaaaaaaaaaaaaaae";
    const info_y = "d6:lengthi1e4:name1:y12:piece lengthi16384e6:pieces20:" ++
        "bbbbbbbbbbbbbbbbbbbbe";
    const info_z = "d6:lengthi1e4:name1:z12:piece lengthi16384e6:pieces20:" ++
        "cccccccccccccccccccce";
    const info_w = "d6:lengthi1e4:name1:w12:piece lengthi16384e6:pieces20:" ++
        "dddddddddddddddddddde";
    const first = try parse_test("d11:collectionsl4:demoe4:info" ++ info_y ++ "e", &nodes_first);
    const second = try parse_test("d4:info" ++ info_z ++ "e", &nodes_second);
    const other = try parse_test("d11:collectionsl5:othere4:info" ++ info_w ++ "e", &nodes_other);
    var added_source: [256]u8 = undefined;
    const added_text = try std.fmt.bufPrint(
        &added_source,
        "d11:collectionsl4:demoe4:info{s}7:similarl20:{s}ee",
        .{ info_x, &second.info_hash },
    );
    const added = try parse_test(added_text, &nodes_added);
    var output: [4]Match = undefined;
    const found = try matches(added, &.{ first, second, other, added }, &output);
    try std.testing.expectEqual(@as(usize, 2), found.len);
    try std.testing.expectEqual(Match{ .index = 0, .reason = .collection }, found[0]);
    try std.testing.expectEqual(Match{ .index = 1, .reason = .similar }, found[1]);
    try std.testing.expectError(
        error.BufferTooSmall,
        matches(added, &.{ first, second }, output[0..1]),
    );
}
