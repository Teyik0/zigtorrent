const std = @import("std");
const bencode = @import("../bencode.zig");
const http_url = @import("http_url.zig");

pub const hashes_max = 64;
pub const files_max = 256;

pub const File = struct {
    info_hash: [20]u8,
    seeders: u32,
    completed: u32,
    leechers: u32,
    name: ?[]const u8 = null,
};

pub const Scrape = struct {
    files: []const File,
    min_request_interval_seconds: u32 = 0,
};

pub const Response = union(enum) { success: Scrape, failure: []const u8 };

pub const Error = error{
    ScrapeUnsupported,
    InvalidScrapeCount,
    BufferTooSmall,
    HttpInvalidResponse,
    HttpResponseTooLarge,
};

pub fn derive_target(announce_target: []const u8, output: []u8) Error![]const u8 {
    const query = std.mem.indexOfScalar(u8, announce_target, '?') orelse announce_target.len;
    const path = announce_target[0..query];
    const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return error.ScrapeUnsupported;
    const segment = path[slash + 1 ..];
    if (!std.mem.startsWith(u8, segment, "announce")) return error.ScrapeUnsupported;
    const prefix = announce_target[0 .. slash + 1];
    const suffix = announce_target[slash + 1 + "announce".len ..];
    const length = prefix.len + "scrape".len + suffix.len;
    if (output.len < length) return error.BufferTooSmall;
    @memcpy(output[0..prefix.len], prefix);
    @memcpy(output[prefix.len..][0.."scrape".len], "scrape");
    @memcpy(output[prefix.len + "scrape".len ..][0..suffix.len], suffix);
    return output[0..length];
}

pub fn derive_url(announce_url: []const u8, output: []u8) ![]const u8 {
    const parsed = try http_url.parse(announce_url);
    const scheme_len: usize = if (parsed.secure) "https://".len else "http://".len;
    const target_start = std.mem.indexOfAnyPos(u8, announce_url, scheme_len, "/?") orelse
        return error.ScrapeUnsupported;
    const prefix = announce_url[0..target_start];
    if (output.len < prefix.len) return error.BufferTooSmall;
    @memcpy(output[0..prefix.len], prefix);
    const target = try derive_target(announce_url[target_start..], output[prefix.len..]);
    return output[0 .. prefix.len + target.len];
}

pub fn write_query(writer: *std.Io.Writer, target: []const u8, hashes: []const [20]u8) !void {
    if (hashes.len == 0 or hashes.len > hashes_max) return error.InvalidScrapeCount;
    if (target.len == 0 or target[0] != '/') try writer.writeByte('/');
    try writer.writeAll(target);
    if (std.mem.indexOfScalar(u8, target, '?') == null) {
        try writer.writeByte('?');
    } else if (!std.mem.endsWith(u8, target, "?") and !std.mem.endsWith(u8, target, "&")) {
        try writer.writeByte('&');
    }
    for (hashes, 0..) |hash, index| {
        if (index != 0) try writer.writeByte('&');
        try writer.writeAll("info_hash=");
        for (hash) |byte| try writer.print("%{X:0>2}", .{byte});
    }
}

pub fn parse(source: []const u8, nodes: []bencode.Node, files: []File) Error!Response {
    const options: bencode.ParseOptions = .{ .key_order = .unordered };
    const tree = bencode.parse_with_buffer(source, nodes, options) catch |err| {
        if (err == error.BufferTooSmall) return error.HttpResponseTooLarge;
        return error.HttpInvalidResponse;
    };
    const root = tree.root() orelse return error.HttpInvalidResponse;
    if (root.data != .dict) return error.HttpInvalidResponse;
    if (field(tree, tree.root_index, "failure reason")) |failure| {
        if (failure.data != .string) return error.HttpInvalidResponse;
        return .{ .failure = tree.bytes(failure.data.string) orelse
            return error.HttpInvalidResponse };
    }
    const files_index = tree.get(tree.root_index, "files") orelse
        return error.HttpInvalidResponse;
    const files_node = tree.get_node(files_index) orelse return error.HttpInvalidResponse;
    if (files_node.data != .dict) return error.HttpInvalidResponse;
    if (files_node.child_count > files_max or files_node.child_count > files.len) {
        return error.HttpResponseTooLarge;
    }
    var current = files_node.first_child;
    for (files[0..files_node.child_count]) |*file| {
        const node = tree.get_node(current) orelse return error.HttpInvalidResponse;
        file.* = try parse_file(tree, current, node);
        current = node.next_sibling;
    }
    return .{ .success = .{
        .files = files[0..files_node.child_count],
        .min_request_interval_seconds = try min_request_interval(tree),
    } };
}

fn parse_file(tree: bencode.Tree, index: bencode.NodeIndex, node: bencode.Node) Error!File {
    const key = tree.bytes(node.key) orelse return error.HttpInvalidResponse;
    if (key.len != 20 or node.data != .dict) return error.HttpInvalidResponse;
    var name: ?[]const u8 = null;
    if (field(tree, index, "name")) |value| {
        if (value.data != .string) return error.HttpInvalidResponse;
        name = tree.bytes(value.data.string) orelse return error.HttpInvalidResponse;
    }
    return .{
        .info_hash = key[0..20].*,
        .seeders = try required_count(tree, index, "complete"),
        .leechers = try required_count(tree, index, "incomplete"),
        .completed = try optional_count(tree, index, "downloaded"),
        .name = name,
    };
}

fn min_request_interval(tree: bencode.Tree) Error!u32 {
    const flags_index = tree.get(tree.root_index, "flags") orelse return 0;
    const flags = tree.get_node(flags_index) orelse return error.HttpInvalidResponse;
    if (flags.data != .dict) return error.HttpInvalidResponse;
    return optional_count(tree, flags_index, "min_request_interval");
}

fn field(tree: bencode.Tree, parent: bencode.NodeIndex, name: []const u8) ?bencode.Node {
    return tree.get_node(tree.get(parent, name) orelse return null);
}

fn required_count(tree: bencode.Tree, parent: bencode.NodeIndex, name: []const u8) Error!u32 {
    const value = field(tree, parent, name) orelse return error.HttpInvalidResponse;
    return count_value(value);
}

fn optional_count(tree: bencode.Tree, parent: bencode.NodeIndex, name: []const u8) Error!u32 {
    const value = field(tree, parent, name) orelse return 0;
    return count_value(value);
}

fn count_value(value: bencode.Node) Error!u32 {
    if (value.data != .integer) return error.HttpInvalidResponse;
    return std.math.cast(u32, value.data.integer) orelse error.HttpInvalidResponse;
}

test "HTTP scrape: BEP 48 target derivation replaces only a final announce segment" {
    var output: [128]u8 = undefined;
    for ([_][2][]const u8{
        .{ "/announce", "/scrape" },
        .{ "/x/announce", "/x/scrape" },
        .{ "/announce.php", "/scrape.php" },
        .{ "/announce?x2%0644", "/scrape?x2%0644" },
        .{ "/x%064announce", "/x%064announce" },
    }) |case| {
        if (std.mem.eql(u8, case[0], case[1])) {
            try std.testing.expectError(error.ScrapeUnsupported, derive_target(case[0], &output));
        } else {
            try std.testing.expectEqualStrings(case[1], try derive_target(case[0], &output));
        }
    }
    for ([_][]const u8{ "/a", "/announce/", "/a/annonce", "/?announce", "" }) |target| {
        try std.testing.expectError(error.ScrapeUnsupported, derive_target(target, &output));
    }
    try std.testing.expectError(error.BufferTooSmall, derive_target("/announce", output[0..6]));
}

test "HTTP scrape: full URLs keep authority and passkey query" {
    var output: [256]u8 = undefined;
    try std.testing.expectEqualStrings(
        "http://example.com/x/scrape?pass=1",
        try derive_url("http://example.com/x/announce?pass=1", &output),
    );
    try std.testing.expectEqualStrings(
        "https://[::1]:8443/scrape",
        try derive_url("https://[::1]:8443/announce", &output),
    );
    try std.testing.expectError(error.ScrapeUnsupported, derive_url("http://e.com/a", &output));
    try std.testing.expectError(error.ScrapeUnsupported, derive_url("http://e.com", &output));
}

test "HTTP scrape: query repeats binary info hashes and enforces the hash bound" {
    var bytes: [8192]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&bytes);
    const hashes = [_][20]u8{ @splat(0), @splat(0xff) };
    try write_query(&writer, "/scrape?pass=1", &hashes);
    var expected_bytes: [256]u8 = undefined;
    var expected: std.Io.Writer = .fixed(&expected_bytes);
    try expected.writeAll("/scrape?pass=1&info_hash=");
    for (0..20) |_| try expected.writeAll("%00");
    try expected.writeAll("&info_hash=");
    for (0..20) |_| try expected.writeAll("%FF");
    try std.testing.expectEqualStrings(expected.buffered(), writer.buffered());
    var many: [hashes_max + 1][20]u8 = @splat(@splat(0));
    try std.testing.expectError(error.InvalidScrapeCount, write_query(&writer, "/s", &many));
    try std.testing.expectError(error.InvalidScrapeCount, write_query(&writer, "/s", many[0..0]));
}

test "HTTP scrape: files dictionary decodes counts names flags and failures" {
    const hash_a = "aaaaaaaaaaaaaaaaaaaa";
    const hash_b = "bbbbbbbbbbbbbbbbbbbb";
    const source = "d5:filesd20:" ++ hash_a ++ "d8:completei5e10:downloadedi50e10:incompletei10e" ++
        "4:name3:fooe20:" ++ hash_b ++ "d8:completei0e10:incompletei1eee" ++
        "5:flagsd20:min_request_intervali900eee";
    var nodes: [32]bencode.Node = undefined;
    var files: [2]File = undefined;
    const response = try parse(source, &nodes, &files);
    const value = response.success;
    try std.testing.expectEqual(@as(usize, 2), value.files.len);
    try std.testing.expectEqual(@as(u32, 900), value.min_request_interval_seconds);
    try std.testing.expectEqualSlices(u8, hash_a, &value.files[0].info_hash);
    try std.testing.expectEqual(@as(u32, 5), value.files[0].seeders);
    try std.testing.expectEqual(@as(u32, 50), value.files[0].completed);
    try std.testing.expectEqual(@as(u32, 10), value.files[0].leechers);
    try std.testing.expectEqualStrings("foo", value.files[0].name.?);
    try std.testing.expect(value.files[1].name == null);
    try std.testing.expectEqual(@as(u32, 0), value.files[1].completed);
    try std.testing.expectError(error.HttpResponseTooLarge, parse(source, &nodes, files[0..1]));
    try std.testing.expectError(error.HttpResponseTooLarge, parse(source, nodes[0..4], &files));
    const failure = try parse("d14:failure reason6:deniede", &nodes, &files);
    try std.testing.expectEqualStrings("denied", failure.failure);
    const empty = try parse("d5:filesdee", &nodes, &files);
    try std.testing.expectEqual(@as(usize, 0), empty.success.files.len);
}

test "HTTP scrape: malformed and truncated responses reject explicitly" {
    const hash = "aaaaaaaaaaaaaaaaaaaa";
    var nodes: [32]bencode.Node = undefined;
    var files: [4]File = undefined;
    for ([_][]const u8{
        "de",
        "le",
        "d5:filesi1ee",
        "d5:filesd3:abcd8:completei1e10:incompletei1eeee",
        "d5:filesd20:" ++ hash ++ "i1eee",
        "d5:filesd20:" ++ hash ++ "d8:completei1eeee",
        "d5:filesd20:" ++ hash ++ "d8:completei-1e10:incompletei1eeee",
        "d5:filesd20:" ++ hash ++ "d8:completei4294967296e10:incompletei1eeee",
        "d5:filesd20:" ++ hash ++ "d8:completei1e10:incompletei1e4:namei1eeee",
        "d5:filesde5:flagsi1ee",
        "d14:failure reasoni1ee",
    }) |source| {
        try std.testing.expectError(error.HttpInvalidResponse, parse(source, &nodes, &files));
    }
    const valid = "d5:filesd20:" ++ hash ++ "d8:completei1e10:incompletei2eeee";
    for (0..valid.len) |length| {
        try std.testing.expectError(
            error.HttpInvalidResponse,
            parse(valid[0..length], &nodes, &files),
        );
    }
}

test "HTTP scrape: fuzz hostile scrape bodies remain bounded" {
    try std.testing.fuzz({}, fuzz_parse, .{});
}

fn fuzz_parse(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    const length = smith.index(bytes.len + 1);
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    var nodes: [64]bencode.Node = undefined;
    var files: [8]File = undefined;
    const response = parse(bytes[0..length], &nodes, &files) catch return;
    if (response == .success) try std.testing.expect(response.success.files.len <= files.len);
}
