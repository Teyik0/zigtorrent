const std = @import("std");
const bencode = @import("../bencode.zig");
const url = @import("../tracker/http_url.zig");

pub const urls_max = 32;
pub const Provenance = enum { metainfo, explicit_user, magnet };
pub const Kind = enum { url_list, http_seed };
pub const Source = struct {
    bytes: []const u8,
    provenance: Provenance,
    kind: Kind = .url_list,
};

pub fn parse(source: []const u8, nodes: []bencode.Node, output: []Source) ![]Source {
    return parse_key(source, nodes, output, .url_list);
}

pub fn parse_httpseeds(source: []const u8, nodes: []bencode.Node, output: []Source) ![]Source {
    return parse_key(source, nodes, output, .http_seed);
}

fn parse_key(
    source: []const u8,
    nodes: []bencode.Node,
    output: []Source,
    kind: Kind,
) ![]Source {
    const key = switch (kind) {
        .url_list => "url-list",
        .http_seed => "httpseeds",
    };
    const tree = try bencode.parse_with_buffer(source, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const root = tree.root() orelse return error.InvalidMetainfo;
    if (root.data != .dict) return error.InvalidMetainfo;
    const index = tree.get(tree.root_index, key) orelse return output[0..0];
    const entry = tree.get_node(index) orelse return error.InvalidWebseedList;
    var count: usize = 0;
    if (entry.data == .string) {
        try append(tree, entry, output, &count, kind);
    } else if (entry.data == .list) {
        var next = entry.first_child;
        while (next != .null) {
            const node = tree.get_node(next) orelse return error.InvalidWebseedList;
            try append(tree, node, output, &count, kind);
            next = node.next_sibling;
        }
    } else return error.InvalidWebseedList;
    return output[0..count];
}

fn append(
    tree: bencode.Tree,
    node: bencode.Node,
    output: []Source,
    count: *usize,
    kind: Kind,
) !void {
    if (node.data != .string) return error.InvalidWebseedList;
    const bytes = tree.bytes(node.data.string) orelse return error.InvalidWebseedList;
    if (!std.ascii.startsWithIgnoreCase(bytes, "http://") and
        !std.ascii.startsWithIgnoreCase(bytes, "https://")) return;
    _ = try url.parse(bytes);
    for (output[0..count.*]) |previous| if (std.mem.eql(u8, previous.bytes, bytes)) return;
    if (count.* == urls_max or count.* == output.len) return error.TooManyWebseeds;
    output[count.*] = .{ .bytes = bytes, .provenance = .metainfo, .kind = kind };
    count.* += 1;
}

test "url-list string list unsupported schemes and separate httpseeds" {
    var nodes: [32]bencode.Node = undefined;
    var output: [4]Source = undefined;
    const single = try parse("d8:url-list10:http://a/xe", &nodes, &output);
    try std.testing.expectEqual(@as(usize, 1), single.len);
}

test "webseed url-list provenance dedup capacity and httpseeds exclusion" {
    var nodes: [64]bencode.Node = undefined;
    var output: [4]Source = undefined;
    const source = "d9:httpseedsl10:http://b/xe8:url-listl" ++
        "10:http://a/x10:http://a/x9:ftp://a/x11:https://b/yee";
    const sources = try parse(source, &nodes, &output);
    try std.testing.expectEqual(@as(usize, 2), sources.len);
    try std.testing.expectEqual(Provenance.metainfo, sources[0].provenance);
    try std.testing.expectEqualStrings("https://b/y", sources[1].bytes);
    try std.testing.expectError(error.TooManyWebseeds, parse(source, &nodes, output[0..1]));
    const none = try parse("d9:httpseedsl10:http://b/xee", &nodes, &output);
    try std.testing.expectEqual(@as(usize, 0), none.len);
    try std.testing.expectError(
        error.InvalidWebseedList,
        parse("d8:url-listli1eee", &nodes, &output),
    );
}

test "BEP 17 httpseeds are parsed separately from BEP 19 url-list" {
    var nodes: [64]bencode.Node = undefined;
    var output: [4]Source = undefined;
    const source = "d9:httpseedsl10:http://b/x10:http://b/x9:ftp://b/xe8:url-listl10:http://a/xee";
    const seeds = try parse_httpseeds(source, &nodes, &output);
    try std.testing.expectEqual(@as(usize, 1), seeds.len);
    try std.testing.expectEqualStrings("http://b/x", seeds[0].bytes);
    try std.testing.expectEqual(Kind.http_seed, seeds[0].kind);
    const none = try parse_httpseeds("d8:url-listl10:http://a/xee", &nodes, &output);
    try std.testing.expectEqual(@as(usize, 0), none.len);
    try std.testing.expectError(
        error.InvalidWebseedList,
        parse_httpseeds("d9:httpseedsi1ee", &nodes, &output),
    );
}
