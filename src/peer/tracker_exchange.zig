const std = @import("std");
const bencode = @import("../bencode.zig");

pub const extension_name = "lt_tex";
pub const message_bytes_max = 8192;
pub const url_bytes_max = 256;
pub const urls_per_message_max = 32;
pub const trackers_max = 64;
pub const send_interval_ms_min = 60_000;

pub const DecodeError = bencode.ParseError || error{
    MessageTooLarge,
    InvalidFieldType,
    TooManyTrackers,
};

pub const EncodeError = error{ BufferTooSmall, TooManyTrackers, InvalidTrackerUrl };

pub fn decode(
    payload: []const u8,
    nodes: []bencode.Node,
    output: [][]const u8,
) DecodeError![]const []const u8 {
    if (payload.len > message_bytes_max) return error.MessageTooLarge;
    const tree = try bencode.parse_with_buffer(payload, nodes, .{});
    const root = tree.root() orelse return error.InvalidFieldType;
    if (root.data != .dict) return error.InvalidFieldType;
    const index = tree.get(tree.root_index, "added") orelse return output[0..0];
    const list = tree.get_node(index) orelse return error.InvalidFieldType;
    if (list.data != .list) return error.InvalidFieldType;
    if (list.child_count > urls_per_message_max or list.child_count > output.len)
        return error.TooManyTrackers;
    var current = list.first_child;
    for (0..list.child_count) |position| {
        const node = tree.get_node(current) orelse return error.InvalidFieldType;
        if (node.data != .string) return error.InvalidFieldType;
        output[position] = tree.bytes(node.data.string) orelse return error.InvalidFieldType;
        current = node.next_sibling;
    }
    return output[0..list.child_count];
}

pub fn encode(urls: []const []const u8, output: []u8) EncodeError![]const u8 {
    if (urls.len > urls_per_message_max) return error.TooManyTrackers;
    for (urls) |url| if (!is_valid_url(url)) return error.InvalidTrackerUrl;
    var writer: std.Io.Writer = .fixed(output);
    writer.writeAll("d5:addedl") catch return error.BufferTooSmall;
    for (urls) |url| {
        writer.print("{d}:{s}", .{ url.len, url }) catch return error.BufferTooSmall;
    }
    writer.writeAll("ee") catch return error.BufferTooSmall;
    return writer.buffered();
}

const Scheme = struct { prefix: []const u8, port_required: bool };
const schemes = [_]Scheme{
    .{ .prefix = "http://", .port_required = false },
    .{ .prefix = "https://", .port_required = false },
    .{ .prefix = "udp://", .port_required = true },
};

fn scheme_of(url: []const u8) ?Scheme {
    for (schemes) |scheme| {
        if (std.ascii.startsWithIgnoreCase(url, scheme.prefix)) return scheme;
    }
    return null;
}

fn authority_end(url: []const u8, start: usize) usize {
    return std.mem.indexOfAnyPos(u8, url, start, "/?#") orelse url.len;
}

pub fn is_valid_url(url: []const u8) bool {
    if (url.len == 0 or url.len > url_bytes_max) return false;
    for (url) |byte| if (byte < 0x21 or byte > 0x7e) return false;
    const scheme = scheme_of(url) orelse return false;
    const start = scheme.prefix.len;
    const authority = url[start..authority_end(url, start)];
    if (std.mem.indexOfScalar(u8, authority, '@') != null) return false;
    const colon = std.mem.lastIndexOfScalar(u8, authority, ':');
    const host = if (colon) |position| authority[0..position] else authority;
    if (host.len == 0) return false;
    if (colon) |position| {
        const port = std.fmt.parseInt(u16, authority[position + 1 ..], 10) catch return false;
        if (port == 0) return false;
    } else if (scheme.port_required) return false;
    return true;
}

pub fn urls_equal(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    const scheme = scheme_of(a) orelse return std.mem.eql(u8, a, b);
    const end = authority_end(a, scheme.prefix.len);
    if (authority_end(b, scheme.prefix.len) != end) return false;
    return std.ascii.eqlIgnoreCase(a[0..end], b[0..end]) and std.mem.eql(u8, a[end..], b[end..]);
}

pub const Source = enum(u8) { metainfo, exchanged };

pub const MergeOptions = struct { private_torrent: bool };

pub const MergeResult = struct {
    added: u32 = 0,
    duplicate: u32 = 0,
    rejected: u32 = 0,
    dropped_full: u32 = 0,
};

pub const ListError = error{ PrivateTorrent, TooManyTrackers, InvalidTrackerUrl, UnknownTracker };

pub const SentSet = std.StaticBitSet(trackers_max);

pub const List = struct {
    url_bytes: [trackers_max][url_bytes_max]u8 = undefined,
    url_lens: [trackers_max]u16 = @splat(0),
    sources: [trackers_max]Source = @splat(.metainfo),
    contacted: SentSet = .empty,
    len: u32 = 0,

    pub fn url(self: *const List, index: usize) []const u8 {
        std.debug.assert(index < self.len);
        return self.url_bytes[index][0..self.url_lens[index]];
    }

    pub fn find(self: *const List, candidate: []const u8) ?usize {
        for (0..self.len) |index| if (urls_equal(self.url(index), candidate)) return index;
        return null;
    }

    pub fn add_local(self: *List, candidate: []const u8) ListError!usize {
        if (!is_valid_url(candidate)) return error.InvalidTrackerUrl;
        if (self.find(candidate)) |index| return index;
        if (self.len == trackers_max) return error.TooManyTrackers;
        return self.append(candidate, .metainfo);
    }

    pub fn merge(
        self: *List,
        options: MergeOptions,
        urls: []const []const u8,
    ) ListError!MergeResult {
        if (options.private_torrent) return error.PrivateTorrent;
        if (urls.len > urls_per_message_max) return error.TooManyTrackers;
        var result: MergeResult = .{};
        for (urls) |candidate| {
            if (!is_valid_url(candidate)) {
                result.rejected += 1;
            } else if (self.find(candidate) != null) {
                result.duplicate += 1;
            } else if (self.len == trackers_max) {
                result.dropped_full += 1;
            } else {
                _ = self.append(candidate, .exchanged);
                result.added += 1;
            }
        }
        return result;
    }

    pub fn mark_contacted(self: *List, candidate: []const u8) ListError!void {
        const index = self.find(candidate) orelse return error.UnknownTracker;
        self.contacted.set(index);
    }

    pub fn collect_sendable(
        self: *const List,
        sent: *SentSet,
        output: [][]const u8,
    ) []const []const u8 {
        var count: usize = 0;
        const limit = @min(output.len, urls_per_message_max);
        for (0..self.len) |index| {
            if (count == limit) break;
            if (!self.contacted.isSet(index) or sent.isSet(index)) continue;
            output[count] = self.url(index);
            sent.set(index);
            count += 1;
        }
        return output[0..count];
    }

    fn append(self: *List, candidate: []const u8, source: Source) usize {
        std.debug.assert(self.len < trackers_max and candidate.len <= url_bytes_max);
        const index = self.len;
        @memcpy(self.url_bytes[index][0..candidate.len], candidate);
        self.url_lens[index] = @intCast(candidate.len);
        self.sources[index] = source;
        self.len += 1;
        return index;
    }
};

pub const SendTiming = struct { now_ms: u64, last_sent_ms: ?u64 };

pub fn send_due(options: SendTiming) bool {
    const last = options.last_sent_ms orelse return true;
    if (options.now_ms < last) return false;
    return options.now_ms - last >= send_interval_ms_min;
}

test "tracker exchange: encode decode round trip borrows payload" {
    var output: [256]u8 = undefined;
    const urls = [_][]const u8{ "udp://tracker.example:6969/announce", "https://t.example/a" };
    const payload = try encode(&urls, &output);
    try std.testing.expectEqualStrings(
        "d5:addedl35:udp://tracker.example:6969/announce19:https://t.example/aee",
        payload,
    );
    var nodes: [16]bencode.Node = undefined;
    var decoded: [urls_per_message_max][]const u8 = undefined;
    const list = try decode(payload, &nodes, &decoded);
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings(urls[0], list[0]);
    try std.testing.expect(list[1].ptr == payload[payload.len - 21 ..].ptr);
    try std.testing.expectEqual(@as(usize, 0), (try decode("de", &nodes, &decoded)).len);
    try std.testing.expectError(error.BufferTooSmall, encode(&urls, output[0..20]));
}

test "tracker exchange: hostile payloads are rejected explicitly" {
    var nodes: [64]bencode.Node = undefined;
    var decoded: [urls_per_message_max][]const u8 = undefined;
    const sources = [_][]const u8{ "le", "d5:addedi1ee", "d5:addedli1eee", "d5:addedl", "d5:a" };
    for (sources) |source| {
        if (decode(source, &nodes, &decoded)) |_| return error.TestUnexpectedResult else |_| {}
    }
    var oversized: [message_bytes_max + 1]u8 = @splat('x');
    try std.testing.expectError(error.MessageTooLarge, decode(&oversized, &nodes, &decoded));
    try std.testing.expectError(
        error.TooManyTrackers,
        decode("d5:addedl1:a1:b1:cee", &nodes, decoded[0..2]),
    );
    const source = "d5:addedl1:aee";
    for (0..source.len) |length| {
        if (decode(source[0..length], &nodes, &decoded)) |_| {
            return error.TestUnexpectedResult;
        } else |_| {}
    }
}

test "tracker exchange: url validation" {
    for ([_][]const u8{
        "http://a.example/announce", "https://a.example:443/x", "udp://a.example:80",
        "HTTP://A.example/announce",
    }) |valid| try std.testing.expect(is_valid_url(valid));
    for ([_][]const u8{
        "",                      "ftp://a/x",              "udp://a.example",
        "http:///announce",      "http://a b/x",           "http://a:0/x",
        "http://a:99999/x",      "http://user@a.example/", "wss://a.example/",
        "http://a.example/\x00",
    }) |invalid| try std.testing.expect(!is_valid_url(invalid));
    const long: [url_bytes_max + 1]u8 = @splat('a');
    try std.testing.expect(!is_valid_url(&long));
    try std.testing.expect(urls_equal("HTTP://A.EXAMPLE/announce", "http://a.example/announce"));
    try std.testing.expect(!urls_equal("http://a.example/Announce", "http://a.example/announce"));
}

test "tracker exchange: merge is bounded deduped and refused for private torrents" {
    var list: List = .{};
    _ = try list.add_local("udp://a.example:6969");
    const urls = [_][]const u8{
        "UDP://A.EXAMPLE:6969", "http://b.example/announce", "bogus", "http://b.example/announce",
    };
    const result = try list.merge(.{ .private_torrent = false }, &urls);
    try std.testing.expectEqualDeep(
        MergeResult{ .added = 1, .duplicate = 2, .rejected = 1 },
        result,
    );
    try std.testing.expectEqual(@as(u32, 2), list.len);
    try std.testing.expectEqual(Source.exchanged, list.sources[1]);
    try std.testing.expectError(
        error.PrivateTorrent,
        list.merge(.{ .private_torrent = true }, &urls),
    );
    var name_buffer: [64]u8 = undefined;
    while (list.len < trackers_max) {
        const name = try std.fmt.bufPrint(&name_buffer, "http://t{d}.example/a", .{list.len});
        _ = try list.add_local(name);
    }
    const overflow = try list.merge(.{ .private_torrent = false }, &.{"http://z.example/a"});
    try std.testing.expectEqual(@as(u32, 1), overflow.dropped_full);
    try std.testing.expectError(error.TooManyTrackers, list.add_local("http://y.example/a"));
}

test "tracker exchange: sender only offers contacted trackers once per peer" {
    var list: List = .{};
    _ = try list.add_local("http://a.example/announce");
    _ = try list.add_local("http://b.example/announce");
    _ = try list.merge(.{ .private_torrent = false }, &.{"http://c.example/announce"});
    var sent: SentSet = .empty;
    var output: [urls_per_message_max][]const u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), list.collect_sendable(&sent, &output).len);
    try list.mark_contacted("http://b.example/announce");
    try list.mark_contacted("http://c.example/announce");
    try std.testing.expectError(error.UnknownTracker, list.mark_contacted("http://x.example/a"));
    const first = list.collect_sendable(&sent, &output);
    try std.testing.expectEqual(@as(usize, 2), first.len);
    try std.testing.expectEqualStrings("http://b.example/announce", first[0]);
    try std.testing.expectEqual(@as(usize, 0), list.collect_sendable(&sent, &output).len);
    var other: SentSet = .empty;
    try std.testing.expectEqual(@as(usize, 1), list.collect_sendable(&other, output[0..1]).len);
    try std.testing.expect(send_due(.{ .now_ms = 5, .last_sent_ms = null }));
    try std.testing.expect(!send_due(.{ .now_ms = 59_999, .last_sent_ms = 0 }));
    try std.testing.expect(send_due(.{ .now_ms = 60_000, .last_sent_ms = 0 }));
    try std.testing.expect(!send_due(.{ .now_ms = 0, .last_sent_ms = 10 }));
}

test "tracker exchange: fuzz decode and merge stay bounded" {
    try std.testing.fuzz({}, fuzz_decode_merge, .{});
}

fn fuzz_decode_merge(_: void, smith: *std.testing.Smith) !void {
    var source: [512]u8 = undefined;
    const length = smith.index(source.len + 1);
    for (source[0..length]) |*byte| byte.* = smith.value(u8);
    var nodes: [64]bencode.Node = undefined;
    var decoded: [urls_per_message_max][]const u8 = undefined;
    const urls = decode(source[0..length], &nodes, &decoded) catch return;
    var list: List = .{};
    const result = try list.merge(.{ .private_torrent = false }, urls);
    try std.testing.expect(list.len <= trackers_max);
    try std.testing.expectEqual(urls.len, result.added + result.duplicate + result.rejected +
        result.dropped_full);
    for (0..list.len) |index| try std.testing.expect(is_valid_url(list.url(index)));
}
