const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo.zig");
const magnet = @import("../torrent/magnet.zig");

pub const link_bytes_max = magnet.source_bytes_max;

pub const Feed = struct {
    torrent: metainfo.Torrent,
    archive: bool = false,
    bep46_source: ?[]const u8 = null,
    archive_next: ?[]const u8 = null,
    prev: ?[]const u8 = null,

    pub fn items(self: *const Feed) ItemIterator {
        return .{ .torrent = &self.torrent };
    }

    pub fn update_source(self: *const Feed, obtained_from: ?[]const u8) ?[]const u8 {
        return obtained_from orelse self.bep46_source;
    }
};

pub const Item = struct {
    file_index: u32,
    name: []const u8,
    sha1: [20]u8,
    length_bytes: u64,

    pub fn torrent_named(self: Item) bool {
        return std.ascii.endsWithIgnoreCase(self.name, ".torrent");
    }
};

pub const ItemIterator = struct {
    torrent: *const metainfo.Torrent,
    index: u32 = 0,

    pub fn next(self: *ItemIterator) !?Item {
        const torrent = self.torrent;
        while (self.index < torrent.files.len) {
            const file_index = self.index;
            const file = torrent.files[file_index];
            self.index += 1;
            if (file.attributes.padding or file.path_components_count != 1) continue;
            const digest = torrent.file_sha1(file) orelse return error.FeedItemMissingSha1;
            const span = torrent.path_components[file.path_components_start];
            return .{
                .file_index = file_index,
                .name = torrent.source[span.start..span.end],
                .sha1 = digest.*,
                .length_bytes = file.length_bytes,
            };
        }
        return null;
    }
};

pub fn parse(source: []const u8, buffers: metainfo.Buffers) !Feed {
    const torrent = try metainfo.parse(source, buffers);
    if (!torrent.multi_file) return error.FeedNotMultiFile;
    const tree = try bencode.parse_with_buffer(source, buffers.nodes, .{});
    const info = tree.get(tree.root_index, "info") orelse return error.MissingField;
    const index = tree.get(info, "bep49") orelse return error.NotFeedTorrent;
    const node = tree.get_node(index) orelse return error.NotFeedTorrent;
    if (node.data != .dict) return error.InvalidFeedDictionary;
    var feed: Feed = .{ .torrent = torrent };
    if (tree.get(index, "archive")) |archive_index| {
        const archive = tree.get_node(archive_index) orelse return error.InvalidFeedDictionary;
        if (archive.data != .integer) return error.InvalidFeedDictionary;
        if (archive.data.integer != 0 and archive.data.integer != 1) {
            return error.InvalidFeedDictionary;
        }
        feed.archive = archive.data.integer == 1;
    }
    feed.bep46_source = try link(tree, index, "bep46 source", .exact_topic_or_public_key);
    feed.archive_next = try link(tree, index, "archive next", .exact_topic);
    feed.prev = try link(tree, index, "prev", .exact_topic);
    if (feed.archive and (feed.prev != null or feed.bep46_source != null)) {
        return error.InvalidArchive;
    }
    try validate_items(&feed);
    return feed;
}

fn validate_items(feed: *const Feed) !void {
    var iterator = feed.items();
    while (try iterator.next()) |_| {}
}

fn link(
    tree: bencode.Tree,
    dictionary: bencode.NodeIndex,
    key: []const u8,
    requirement: magnet.Requirement,
) !?[]const u8 {
    const index = tree.get(dictionary, key) orelse return null;
    const node = tree.get_node(index) orelse return error.InvalidFeedLink;
    if (node.data != .string) return error.InvalidFeedLink;
    const text = tree.bytes(node.data.string) orelse return error.InvalidFeedLink;
    if (text.len > link_bytes_max) return error.InvalidFeedLink;
    var parameters: [64]magnet.Parameter = undefined;
    var decoded: [4096]u8 = undefined;
    const buffers: magnet.Buffers = .{ .parameters = &parameters, .decoded = &decoded };
    const parsed = switch (requirement) {
        .exact_topic => magnet.parse(text, buffers),
        .exact_topic_or_public_key => magnet.parse_updatable(text, buffers),
    } catch return error.InvalidFeedLink;
    if (requirement == .exact_topic_or_public_key and parsed.public_key == null) {
        return error.InvalidFeedLink;
    }
    return text;
}

pub fn contains(feed: *const Feed, sha1: [20]u8) !bool {
    var iterator = feed.items();
    while (try iterator.next()) |item| {
        if (std.mem.eql(u8, &item.sha1, &sha1)) return true;
    }
    return false;
}

pub fn appended(previous: *const Feed, current: *const Feed, output: []Item) ![]const Item {
    var count: usize = 0;
    var iterator = current.items();
    while (try iterator.next()) |item| {
        if (try contains(previous, item.sha1)) continue;
        if (count == output.len) return error.BufferTooSmall;
        output[count] = item;
        count += 1;
    }
    return output[0..count];
}

pub const Update = struct {
    items: []const Item,
    update_source: ?[]const u8,
    archive_next: ?[]const u8,
};

pub const Subscription = struct {
    seen: [][20]u8,
    seen_len: usize = 0,
    revisions: u32 = 0,
    source_bytes: [link_bytes_max]u8 = undefined,
    source_len: usize = 0,
    archive_bytes: [link_bytes_max]u8 = undefined,
    archive_len: usize = 0,

    pub fn init(seen_storage: [][20]u8) Subscription {
        return .{ .seen = seen_storage };
    }

    pub fn has_seen(self: *const Subscription, sha1: [20]u8) bool {
        for (self.seen[0..self.seen_len]) |known| {
            if (std.mem.eql(u8, &known, &sha1)) return true;
        }
        return false;
    }

    pub fn accept_head(
        self: *Subscription,
        feed: *const Feed,
        obtained_from: ?[]const u8,
        output: []Item,
    ) !Update {
        if (feed.archive) return error.FeedIsArchive;
        const items = try self.collect(feed, output);
        if (feed.update_source(obtained_from)) |source| {
            if (source.len > link_bytes_max) return error.InvalidFeedLink;
            @memcpy(self.source_bytes[0..source.len], source);
            self.source_len = source.len;
        }
        self.revisions +|= 1;
        return .{
            .items = items,
            .update_source = if (self.source_len == 0) null else self.update_source(),
            .archive_next = self.remember_archive(feed.archive_next),
        };
    }

    pub fn accept_archive(self: *Subscription, feed: *const Feed, output: []Item) !Update {
        if (!feed.archive) return error.FeedNotArchive;
        return .{
            .items = try self.collect(feed, output),
            .update_source = null,
            .archive_next = self.remember_archive(feed.archive_next),
        };
    }

    pub fn update_source(self: *const Subscription) []const u8 {
        return self.source_bytes[0..self.source_len];
    }

    fn collect(self: *Subscription, feed: *const Feed, output: []Item) ![]const Item {
        var fresh: usize = 0;
        var iterator = feed.items();
        while (try iterator.next()) |item| {
            if (!self.has_seen(item.sha1)) fresh += 1;
        }
        if (fresh > output.len) return error.BufferTooSmall;
        if (fresh > self.seen.len - self.seen_len) return error.FeedSubscriptionFull;
        var count: usize = 0;
        iterator = feed.items();
        while (try iterator.next()) |item| {
            if (self.has_seen(item.sha1)) continue;
            self.seen[self.seen_len] = item.sha1;
            self.seen_len += 1;
            output[count] = item;
            count += 1;
        }
        return output[0..count];
    }

    fn remember_archive(self: *Subscription, link_text: ?[]const u8) ?[]const u8 {
        const text = link_text orelse return null;
        std.debug.assert(text.len <= link_bytes_max);
        if (std.mem.eql(u8, self.archive_bytes[0..self.archive_len], text)) return null;
        @memcpy(self.archive_bytes[0..text.len], text);
        self.archive_len = text.len;
        return self.archive_bytes[0..self.archive_len];
    }
};

const TestFile = struct {
    path: []const []const u8,
    length: u64 = 1,
    sha1: ?u8 = null,
    padding: bool = false,
};

fn test_feed(output: []u8, bep49: []const u8, files: []const TestFile) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.print("d4:infod5:bep49{s}5:filesl", .{bep49});
    var total: u64 = 0;
    for (files) |file| {
        try writer.writeAll("d");
        if (file.padding) try writer.writeAll("4:attr1:p");
        try writer.print("6:lengthi{d}e4:pathl", .{file.length});
        for (file.path) |component| try writer.print("{d}:{s}", .{ component.len, component });
        try writer.writeAll("e");
        if (file.sha1) |byte| {
            const digest: [20]u8 = @splat(byte);
            try writer.writeAll("4:sha120:");
            try writer.writeAll(&digest);
        }
        try writer.writeAll("e");
        total += file.length;
    }
    try writer.writeAll("e4:name4:feed12:piece lengthi16384e6:pieces");
    const pieces = (total + 16383) / 16384;
    try writer.print("{d}:", .{pieces * 20});
    for (0..pieces * 20) |_| try writer.writeByte('a');
    try writer.writeAll("ee");
    return writer.buffered();
}

const TestBuffers = struct {
    nodes: [256]bencode.Node = undefined,
    files: [16]metainfo.File = undefined,
    components: [32]bencode.Span = undefined,

    fn get(self: *TestBuffers) metainfo.Buffers {
        return .{ .nodes = &self.nodes, .files = &self.files, .path_components = &self.components };
    }
};

const test_key = "8543d3e6115f0f98c944077a4493dcd543e49c739fd998550a1f614ab36ed63e";
const test_hash = "0123456789abcdef0123456789abcdef01234567";

test "BEP49 feed: root files are items and subdirectories and padding are metadata" {
    const files = [_]TestFile{
        .{ .path = &.{"a.torrent"}, .sha1 = 1 },
        .{ .path = &.{ "meta", "index" }, .length = 2 },
        .{ .path = &.{"b.torrent"}, .sha1 = 2, .length = 3 },
        .{ .path = &.{ ".pad", "16371" }, .length = 16371, .padding = true },
    };
    const bep49 = "d12:archive next60:magnet:?xt=urn:btih:" ++ test_hash ++
        "12:bep46 source84:magnet:?xs=urn:btpk:" ++ test_key ++ "e";
    var bytes: [4096]u8 = undefined;
    var buffers: TestBuffers = .{};
    const feed = try parse(try test_feed(&bytes, bep49, &files), buffers.get());
    try std.testing.expect(!feed.archive);
    try std.testing.expect(feed.archive_next != null and feed.prev == null);
    try std.testing.expectEqualStrings("magnet:?xs=urn:btpk:" ++ test_key, feed.bep46_source.?);
    try std.testing.expectEqualStrings("magnet:?other", feed.update_source("magnet:?other").?);
    var iterator = feed.items();
    const first = (try iterator.next()).?;
    try std.testing.expectEqualStrings("a.torrent", first.name);
    try std.testing.expect(first.torrent_named());
    const second = (try iterator.next()).?;
    try std.testing.expectEqual(@as(u32, 2), second.file_index);
    try std.testing.expectEqual(@as(u64, 3), second.length_bytes);
    try std.testing.expect(try iterator.next() == null);
    try std.testing.expect(try contains(&feed, @splat(2)));
    try std.testing.expect(!try contains(&feed, @splat(3)));
}

test "BEP49 feed: revisions report appended items by content hash" {
    var old_bytes: [4096]u8 = undefined;
    var new_bytes: [4096]u8 = undefined;
    var old_buffers: TestBuffers = .{};
    var new_buffers: TestBuffers = .{};
    const old = try parse(try test_feed(&old_bytes, "de", &.{
        .{ .path = &.{"a"}, .sha1 = 1 },
        .{ .path = &.{"b"}, .sha1 = 2 },
    }), old_buffers.get());
    const prev = "d4:prev60:magnet:?xt=urn:btih:" ++ test_hash ++ "e";
    const current = try parse(try test_feed(&new_bytes, prev, &.{
        .{ .path = &.{"b"}, .sha1 = 2 },
        .{ .path = &.{"c"}, .sha1 = 3 },
    }), new_buffers.get());
    try std.testing.expect(current.prev != null);
    var output: [4]Item = undefined;
    const added = try appended(&old, &current, &output);
    try std.testing.expectEqual(@as(usize, 1), added.len);
    try std.testing.expectEqualStrings("c", added[0].name);
    try std.testing.expectError(error.BufferTooSmall, appended(&old, &current, output[0..0]));
}

test "BEP49 feed: archives single files missing hashes and bad links fail explicitly" {
    var bytes: [4096]u8 = undefined;
    var buffers: TestBuffers = .{};
    const item = [_]TestFile{.{ .path = &.{"a"}, .sha1 = 1 }};
    const archive = try parse(try test_feed(&bytes, "d7:archivei1ee", &item), buffers.get());
    try std.testing.expect(archive.archive);
    const cases = .{
        .{ "d7:archivei1e4:prev60:magnet:?xt=urn:btih:" ++ test_hash ++ "e", error.InvalidArchive },
        .{ "d7:archivei2ee", error.InvalidFeedDictionary },
        .{ "i1e", error.InvalidFeedDictionary },
        .{ "d4:prev9:http://x/e", error.InvalidFeedLink },
        .{ "d12:bep46 source60:magnet:?xt=urn:btih:" ++ test_hash ++ "e", error.InvalidFeedLink },
    };
    inline for (cases) |case| {
        const source = try test_feed(&bytes, case[0], &item);
        try std.testing.expectError(case[1], parse(source, buffers.get()));
    }
    const unhashed = try test_feed(&bytes, "de", &.{.{ .path = &.{"a"} }});
    try std.testing.expectError(error.FeedItemMissingSha1, parse(unhashed, buffers.get()));
    const plain = "d4:infod6:lengthi1e4:name1:a12:piece lengthi16384e6:pieces20:" ++
        "aaaaaaaaaaaaaaaaaaaaee";
    try std.testing.expectError(error.FeedNotMultiFile, parse(plain, buffers.get()));
    var no_marker: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&no_marker);
    try writer.writeAll("d4:infod5:filesld6:lengthi1e4:pathl1:aeee4:name4:feed");
    try writer.writeAll("12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaaee");
    try std.testing.expectError(error.NotFeedTorrent, parse(writer.buffered(), buffers.get()));
}

test "BEP49 subscription: heads yield new items once and follow sources and archives" {
    var head_bytes: [4096]u8 = undefined;
    var next_bytes: [4096]u8 = undefined;
    var archive_bytes: [4096]u8 = undefined;
    var head_buffers: TestBuffers = .{};
    var next_buffers: TestBuffers = .{};
    var archive_buffers: TestBuffers = .{};
    const archive_link = "magnet:?xt=urn:btih:" ++ test_hash;
    const bep49 = "d12:archive next60:" ++ archive_link ++
        "12:bep46 source84:magnet:?xs=urn:btpk:" ++ test_key ++ "e";
    const head = try parse(try test_feed(&head_bytes, bep49, &.{
        .{ .path = &.{"b"}, .sha1 = 2 },
        .{ .path = &.{"c"}, .sha1 = 3 },
    }), head_buffers.get());
    const next = try parse(try test_feed(&next_bytes, bep49, &.{
        .{ .path = &.{"c"}, .sha1 = 3 },
        .{ .path = &.{"d"}, .sha1 = 4 },
    }), next_buffers.get());
    const archive = try parse(try test_feed(&archive_bytes, "d7:archivei1ee", &.{
        .{ .path = &.{"a"}, .sha1 = 1 },
        .{ .path = &.{"b"}, .sha1 = 2 },
    }), archive_buffers.get());
    var seen: [4][20]u8 = undefined;
    var subscription = Subscription.init(&seen);
    var output: [4]Item = undefined;
    const first = try subscription.accept_head(&head, null, &output);
    try std.testing.expectEqual(@as(usize, 2), first.items.len);
    try std.testing.expectEqualStrings(archive_link, first.archive_next.?);
    try std.testing.expectEqualStrings("magnet:?xs=urn:btpk:" ++ test_key, first.update_source.?);
    const second = try subscription.accept_head(&next, "magnet:?xs=urn:btpk:other", &output);
    try std.testing.expectEqual(@as(usize, 1), second.items.len);
    try std.testing.expectEqualStrings("d", second.items[0].name);
    try std.testing.expect(second.archive_next == null);
    try std.testing.expectEqualStrings("magnet:?xs=urn:btpk:other", second.update_source.?);
    const old = try subscription.accept_archive(&archive, &output);
    try std.testing.expectEqual(@as(usize, 1), old.items.len);
    try std.testing.expectEqualStrings("a", old.items[0].name);
    try std.testing.expectError(
        error.FeedIsArchive,
        subscription.accept_head(&archive, null, &output),
    );
    try std.testing.expectError(error.FeedNotArchive, subscription.accept_archive(&head, &output));
    var small: [1][20]u8 = undefined;
    var full = Subscription.init(&small);
    try std.testing.expectError(error.FeedSubscriptionFull, full.accept_head(&head, null, &output));
    try std.testing.expectEqual(@as(usize, 0), full.seen_len);
}
