const std = @import("std");
const xml = @import("xml.zig");
const magnet = @import("../torrent/magnet.zig");

pub const items_max = 4096;
pub const bittorrent_type = "application/x-bittorrent";

pub const LinkSource = enum { enclosure, media_content, magnet_uri, link, guid };

pub const Item = struct {
    title: []const u8 = "",
    guid: []const u8 = "",
    link: []const u8 = "",
    enclosure_url: []const u8 = "",
    enclosure_length_bytes: ?u64 = null,
    media_url: []const u8 = "",
    media_size_bytes: ?u64 = null,
    magnet_uri: []const u8 = "",
    file_name: []const u8 = "",
    content_length_bytes: ?u64 = null,
    info_hash: ?[20]u8 = null,
    torrent_link: []const u8 = "",
    torrent_link_source: LinkSource = .enclosure,
};

pub const Channel = struct {
    title: []const u8,
    ttl_sec: ?u32,
    items: []const Item,
    items_skipped: u32,
};

pub const Buffers = struct {
    items: []Item,
    text: []u8,
};

const Role = enum {
    other,
    rss,
    channel,
    channel_title,
    channel_ttl,
    item,
    item_title,
    item_guid,
    item_link,
    media_hash,
    torrent,
    torrent_info_hash,
    torrent_magnet_uri,
    torrent_content_length,
    torrent_file_name,
};

const Capture = struct {
    start: usize = 0,
    borrowed: ?[]const u8 = null,
    chunks: u32 = 0,
};

const Hashes = struct {
    torrent: ?[20]u8 = null,
    media: ?[20]u8 = null,
};

const Parser = struct {
    reader: xml.Reader,
    buffers: Buffers,
    roles: [xml.depth_max]Role = undefined,
    depth: usize = 0,
    text_used: usize = 0,
    capture: Capture = .{},
    media_sha1: bool = false,
    item: Item = .{},
    hashes: Hashes = .{},
    items_len: usize = 0,
    items_skipped: u32 = 0,
    title: []const u8 = "",
    ttl_sec: ?u32 = null,
    channel_seen: bool = false,

    fn run(self: *Parser) !void {
        while (try self.reader.next()) |event| switch (event) {
            .open => |element| try self.open(element),
            .close => try self.close(),
            .text => |raw| try self.chunk(raw, false),
            .cdata => |raw| try self.chunk(raw, true),
        };
    }

    fn parent(self: *const Parser) ?Role {
        return if (self.depth == 0) null else self.roles[self.depth - 1];
    }

    fn open(self: *Parser, element: xml.Element) !void {
        const role = try self.classify(element);
        const inside_item = self.parent() == .item;
        self.roles[self.depth] = role;
        self.depth += 1;
        if (captured(role)) self.capture = .{ .start = self.text_used };
        switch (role) {
            .channel => self.channel_seen = true,
            .item => {
                self.item = .{};
                self.hashes = .{};
            },
            .media_hash => {
                const algorithm = try xml.attribute(element.attributes, "algo") orelse "";
                self.media_sha1 = std.ascii.eqlIgnoreCase(algorithm, "sha1");
            },
            .other => if (inside_item) try self.item_attributes(element),
            else => {},
        }
    }

    fn classify(self: *const Parser, element: xml.Element) !Role {
        const name = element.name;
        const parent_role = self.parent() orelse {
            if (!std.mem.eql(u8, xml.local_name(name), "rss")) return error.NotRssFeed;
            return .rss;
        };
        return switch (parent_role) {
            .rss => if (eql(name, "channel") and !self.channel_seen) .channel else .other,
            .channel => if (eql(name, "title"))
                .channel_title
            else if (eql(name, "ttl"))
                .channel_ttl
            else if (eql(name, "item"))
                .item
            else
                .other,
            .item => item_role(name),
            .torrent => torrent_role(xml.local_name(name)),
            else => .other,
        };
    }

    fn item_attributes(self: *Parser, element: xml.Element) !void {
        if (eql(element.name, "enclosure")) {
            const kind = try xml.attribute(element.attributes, "type") orelse "";
            if (!std.mem.eql(u8, std.mem.trim(u8, kind, " "), bittorrent_type)) return;
            if (self.item.enclosure_url.len != 0) return;
            const url = try xml.attribute(element.attributes, "url") orelse
                return error.MissingEnclosureUrl;
            self.item.enclosure_url = try self.attribute_text(url);
            const length = try xml.attribute(element.attributes, "length");
            self.item.enclosure_length_bytes = try parse_size(length orelse "");
        } else if (eql(element.name, "media:content")) {
            if (self.item.media_url.len != 0) return;
            const url = try xml.attribute(element.attributes, "url") orelse return;
            self.item.media_url = try self.attribute_text(url);
            const size = try xml.attribute_ignore_case(element.attributes, "fileSize");
            self.item.media_size_bytes = try parse_size(size orelse "");
        }
    }

    fn attribute_text(self: *Parser, raw: []const u8) ![]const u8 {
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        if (!xml.needs_decoding(trimmed)) return trimmed;
        const decoded = try xml.decode(trimmed, self.buffers.text[self.text_used..]);
        self.text_used += decoded.len;
        return decoded;
    }

    fn chunk(self: *Parser, raw: []const u8, cdata: bool) !void {
        const role = self.parent() orelse return;
        if (!captured(role)) return;
        const capture = &self.capture;
        capture.chunks += 1;
        if (capture.chunks == 1 and (cdata or !xml.needs_decoding(raw))) {
            capture.borrowed = raw;
            return;
        }
        if (capture.borrowed) |previous| {
            try self.append_raw(previous);
            capture.borrowed = null;
        }
        if (cdata) return self.append_raw(raw);
        const decoded = try xml.decode(raw, self.buffers.text[self.text_used..]);
        self.text_used += decoded.len;
    }

    fn append_raw(self: *Parser, raw: []const u8) !void {
        const free = self.buffers.text[self.text_used..];
        if (free.len < raw.len) return error.BufferTooSmall;
        @memcpy(free[0..raw.len], raw);
        self.text_used += raw.len;
    }

    fn captured_text(self: *const Parser) []const u8 {
        const value = self.capture.borrowed orelse
            self.buffers.text[self.capture.start..self.text_used];
        return std.mem.trim(u8, value, " \t\r\n");
    }

    fn close(self: *Parser) !void {
        const role = self.parent().?;
        self.depth -= 1;
        if (captured(role)) try self.store(role, self.captured_text());
        if (role == .item) try self.finish_item();
    }

    fn store(self: *Parser, role: Role, value: []const u8) !void {
        const item = &self.item;
        switch (role) {
            .channel_title => self.title = value,
            .channel_ttl => self.ttl_sec = std.fmt.parseUnsigned(u32, value, 10) catch
                return error.InvalidTtl,
            .item_title => item.title = value,
            .item_guid => item.guid = value,
            .item_link => item.link = value,
            .media_hash => if (self.media_sha1) {
                self.hashes.media = hex_hash(value);
            },
            .torrent_info_hash => self.hashes.torrent = hex_hash(value),
            .torrent_magnet_uri => item.magnet_uri = value,
            .torrent_content_length => item.content_length_bytes = try parse_size(value),
            .torrent_file_name => item.file_name = value,
            .other, .rss, .channel, .item, .torrent => {},
        }
    }

    fn finish_item(self: *Parser) !void {
        const item = &self.item;
        const link = torrent_link(item) orelse {
            self.items_skipped +|= 1;
            return;
        };
        item.torrent_link = link.url;
        item.torrent_link_source = link.source;
        item.info_hash = self.hashes.torrent orelse self.hashes.media orelse
            magnet_hash(item.magnet_uri) orelse magnet_hash(link.url) orelse
            hex_hash(item.guid);
        if (self.items_len == items_max) return error.TooManyItems;
        if (self.items_len == self.buffers.items.len) return error.BufferTooSmall;
        self.buffers.items[self.items_len] = item.*;
        self.items_len += 1;
    }
};

fn eql(name: []const u8, expected: []const u8) bool {
    return std.mem.eql(u8, name, expected);
}

fn item_role(name: []const u8) Role {
    if (eql(name, "title")) return .item_title;
    if (eql(name, "guid")) return .item_guid;
    if (eql(name, "link")) return .item_link;
    if (eql(name, "media:hash")) return .media_hash;
    if (eql(xml.local_name(name), "torrent")) return .torrent;
    return .other;
}

fn torrent_role(name: []const u8) Role {
    if (eql(name, "infohash")) return .torrent_info_hash;
    if (eql(name, "magneturi")) return .torrent_magnet_uri;
    if (eql(name, "contentlength")) return .torrent_content_length;
    if (eql(name, "filename")) return .torrent_file_name;
    return .other;
}

fn captured(role: Role) bool {
    return switch (role) {
        .other, .rss, .channel, .item, .torrent => false,
        else => true,
    };
}

fn parse_size(text: []const u8) !?u64 {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    if (trimmed.len == 0) return null;
    return std.fmt.parseUnsigned(u64, trimmed, 10) catch error.InvalidLength;
}

fn hex_hash(text: []const u8) ?[20]u8 {
    if (text.len != 40) return null;
    var hash: [20]u8 = undefined;
    _ = std.fmt.hexToBytes(&hash, text) catch return null;
    return hash;
}

fn magnet_hash(text: []const u8) ?[20]u8 {
    if (!std.ascii.startsWithIgnoreCase(text, "magnet:?")) return null;
    var parameters: [64]magnet.Parameter = undefined;
    var decoded: [4096]u8 = undefined;
    const parsed = magnet.parse(text, .{ .parameters = &parameters, .decoded = &decoded }) catch
        return null;
    return parsed.info_hash_v1;
}

pub fn is_torrent_link(text: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(text, "magnet:?") or
        std.ascii.startsWithIgnoreCase(text, "http://") or
        std.ascii.startsWithIgnoreCase(text, "https://");
}

const Link = struct { url: []const u8, source: LinkSource };

fn torrent_link(item: *const Item) ?Link {
    const candidates = [_]Link{
        .{ .url = item.enclosure_url, .source = .enclosure },
        .{ .url = item.media_url, .source = .media_content },
        .{ .url = item.magnet_uri, .source = .magnet_uri },
        .{ .url = item.link, .source = .link },
        .{ .url = item.guid, .source = .guid },
    };
    for (candidates) |candidate| {
        if (is_torrent_link(candidate.url)) return candidate;
    }
    return null;
}

pub fn parse(source: []const u8, buffers: Buffers) !Channel {
    var parser: Parser = .{ .reader = try .init(source), .buffers = buffers };
    try parser.run();
    if (!parser.channel_seen) return error.MissingChannel;
    return .{
        .title = parser.title,
        .ttl_sec = parser.ttl_sec,
        .items = buffers.items[0..parser.items_len],
        .items_skipped = parser.items_skipped,
    };
}

const spec_url = "http://featuredcontent.utorrent.com/torrents/WillisEarlBeal-BitTorrent.torrent";
const spec_magnet = "magnet:?xt=urn:btih:e380a6c5ae0fb15f296d29964a56250780b05ad7" ++
    "&dn=WillisEarlBean";

const spec_feed =
    \\<?xml version="1.0" encoding="utf-8"?>
    \\<rss version="2.0">
    \\        <channel>
    \\                <title> Featured content </title>
    \\                <link> http://featuredcontent.utorrent.com/ </link>
    \\                <item>
    \\                        <title> WillisEarlBeal-BitTorrent </title>
    \\                        <description>
    \\                                The Principles of a Protagonist Bundle
    \\                        </description>
    \\                        <guid> e380a6c5ae0fb15f296d29964a56250780b05ad7 </guid>
    \\                        <enclosure
    \\                                url="
++ spec_url ++ "\"\n" ++
    \\                                type="application/x-bittorrent" />
    \\                </item>
    \\        </channel>
    \\</rss>
;

const spec_hash = "e380a6c5ae0fb15f296d29964a56250780b05ad7";

fn hash_of(comptime text: []const u8) [20]u8 {
    return comptime hex_hash(text).?;
}

test "BEP36 RSS: specification feed yields the enclosure torrent link and guid hash" {
    var items: [4]Item = undefined;
    var text: [256]u8 = undefined;
    const channel = try parse(spec_feed, .{ .items = &items, .text = &text });
    try std.testing.expectEqualStrings("Featured content", channel.title);
    try std.testing.expectEqual(@as(usize, 1), channel.items.len);
    const item = channel.items[0];
    try std.testing.expectEqualStrings("WillisEarlBeal-BitTorrent", item.title);
    try std.testing.expectEqual(LinkSource.enclosure, item.torrent_link_source);
    try std.testing.expectEqualStrings(
        spec_url,
        item.torrent_link,
    );
    try std.testing.expect(item.enclosure_length_bytes == null);
    try std.testing.expectEqualSlices(u8, &hash_of(spec_hash), &item.info_hash.?);
    try std.testing.expect(@intFromPtr(item.title.ptr) >= @intFromPtr(spec_feed.ptr));
}

const extended_feed =
    \\<rss version="2.0"><channel><title>T</title><ttl>1800</ttl>
    \\<item><title>Extended</title><link>http://site.test/details/1</link>
    \\<torrent xmlns="http://xmlns.ezrss.it/0.1/">
    \\  <filename> WillisEarlBeal-BitTorrent </filename>
    \\  <contentlength> 28571661 </contentlength>
    \\  <magneturi>
++ " " ++ spec_magnet ++ " " ++
    \\</magneturi>
    \\  <trackers><group order="ordered"><tracker seeds="359" peers="3961">
    \\    udp://tracker.openbittorrent.com:80/announce</tracker></group></trackers>
    \\</torrent></item>
    \\<item><title><![CDATA[Media & <hash>]]></title>
    \\<media:content url="http://a.test/x.torrent?a=1&amp;b=2" fileSize="12216320"/>
    \\<media:hash algo="sha1">8c056e06fbc16d2a2be79cefbf3e4ddc15396abe</media:hash></item>
    \\<item><title>A &amp; B</title>
    \\<guid>magnet:?xt=urn:btih:8c056e06fbc16d2a2be79cefbf3e4ddc15396abe</guid></item>
    \\<item><title>No link</title><guid>opaque-id</guid>
    \\<enclosure url="http://a.test/x.mp3" type="audio/mpeg" length="5"/></item>
    \\</channel></rss>
;

test "BEP36 RSS: eztv torrent tags media tags guid magnets and ttl are recognized" {
    var items: [8]Item = undefined;
    var text: [512]u8 = undefined;
    const channel = try parse(extended_feed, .{ .items = &items, .text = &text });
    try std.testing.expectEqual(@as(?u32, 1800), channel.ttl_sec);
    try std.testing.expectEqual(@as(usize, 3), channel.items.len);
    try std.testing.expectEqual(@as(u32, 1), channel.items_skipped);
    const eztv = channel.items[0];
    try std.testing.expectEqual(LinkSource.magnet_uri, eztv.torrent_link_source);
    try std.testing.expectEqualStrings("WillisEarlBeal-BitTorrent", eztv.file_name);
    try std.testing.expectEqual(@as(?u64, 28571661), eztv.content_length_bytes);
    try std.testing.expectEqualSlices(u8, &hash_of(spec_hash), &eztv.info_hash.?);
    const media = channel.items[1];
    try std.testing.expectEqualStrings("Media & <hash>", media.title);
    try std.testing.expectEqual(LinkSource.media_content, media.torrent_link_source);
    try std.testing.expectEqualStrings("http://a.test/x.torrent?a=1&b=2", media.torrent_link);
    try std.testing.expectEqual(@as(?u64, 12216320), media.media_size_bytes);
    const media_hash = hash_of("8c056e06fbc16d2a2be79cefbf3e4ddc15396abe");
    try std.testing.expectEqualSlices(u8, &media_hash, &media.info_hash.?);
    const guid = channel.items[2];
    try std.testing.expectEqualStrings("A & B", guid.title);
    try std.testing.expectEqual(LinkSource.guid, guid.torrent_link_source);
    try std.testing.expectEqualSlices(u8, &media_hash, &guid.info_hash.?);
}

test "BEP36 RSS: bittorrent enclosure takes priority and keeps its length" {
    const source =
        \\<rss><channel><item><link>http://a.test/page</link>
        \\<media:content url="http://a.test/m.torrent"/>
        \\<enclosure type="audio/mpeg" url="http://a.test/a.mp3"/>
        \\<enclosure type="application/x-bittorrent" length="12216" url="http://a.test/e.torrent"/>
        \\</item></channel></rss>
    ;
    var items: [2]Item = undefined;
    var text: [64]u8 = undefined;
    const channel = try parse(source, .{ .items = &items, .text = &text });
    const item = channel.items[0];
    try std.testing.expectEqual(LinkSource.enclosure, item.torrent_link_source);
    try std.testing.expectEqualStrings("http://a.test/e.torrent", item.torrent_link);
    try std.testing.expectEqual(@as(?u64, 12216), item.enclosure_length_bytes);
    try std.testing.expect(item.info_hash == null);
}

test "BEP36 RSS: hostile feeds and exhausted caller storage fail explicitly" {
    var items: [2]Item = undefined;
    var text: [16]u8 = undefined;
    const buffers: Buffers = .{ .items = &items, .text = &text };
    const enclosure = "<enclosure type=\"application/x-bittorrent\" url=\"http://a/b\"/>";
    const cases = .{
        .{ "<feed><entry/></feed>", error.NotRssFeed },
        .{ "<rss version=\"2.0\"></rss>", error.MissingChannel },
        .{ "<rss><channel><ttl>soon</ttl></channel></rss>", error.InvalidTtl },
        .{
            "<rss><channel><item><enclosure type=\"application/x-bittorrent\"/></item>" ++
                "</channel></rss>",
            error.MissingEnclosureUrl,
        },
        .{
            "<rss><channel><item><enclosure type=\"application/x-bittorrent\" " ++
                "url=\"http://a/b\" length=\"-1\"/></item></channel></rss>",
            error.InvalidLength,
        },
        .{
            "<rss><channel><item>" ++ enclosure ++ "</item><item>" ++ enclosure ++
                "</item><item>" ++ enclosure ++ "</item></channel></rss>",
            error.BufferTooSmall,
        },
        .{
            "<rss><channel><item><title>&amp;&amp;&amp;&amp;&amp;&amp;&amp;&amp;&amp;" ++
                "&amp;&amp;&amp;&amp;&amp;&amp;&amp;&amp;</title></item></channel></rss>",
            error.BufferTooSmall,
        },
        .{
            "<rss><channel><item><title>&bogus;</title></item></channel></rss>",
            error.UnknownEntity,
        },
        .{ "<!DOCTYPE rss><rss/>", error.XmlDoctypeForbidden },
    };
    inline for (cases) |case| try std.testing.expectError(case[1], parse(case[0], buffers));
}

test "RSS: fuzz arbitrary feeds stay within caller storage" {
    try std.testing.fuzz({}, fuzz_feeds, .{});
}

fn fuzz_feeds(_: void, smith: *std.testing.Smith) !void {
    var source: [768]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source);
    if (smith.value(bool)) try writer.writeAll("<rss><channel><item>");
    const length = smith.index(513);
    for (0..length) |_| try writer.writeByte(smith.value(u8));
    var items: [4]Item = undefined;
    var text: [128]u8 = undefined;
    const channel = parse(writer.buffered(), .{ .items = &items, .text = &text }) catch return;
    try std.testing.expect(channel.items.len <= items.len);
    for (channel.items) |item| try std.testing.expect(is_torrent_link(item.torrent_link));
}
