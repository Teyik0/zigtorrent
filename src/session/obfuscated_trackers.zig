const std = @import("std");
const bencode = @import("../bencode.zig");
const obfuscation = @import("../tracker/obfuscation.zig");
const tracker_tiers = @import("../tracker/tiers.zig");

pub const bytes_max = tracker_tiers.urls_bytes_max;

pub const Table = struct {
    bytes: *[bytes_max]u8 = undefined,
    urls: [obfuscation.trackers_max][]const u8 = undefined,
    len: u8 = 0,

    pub fn load(self: *Table, torrent: []const u8, nodes: []bencode.Node) !void {
        self.len = 0;
        var parsed_urls: [obfuscation.trackers_max][]const u8 = undefined;
        var tiers: [obfuscation.trackers_max]u8 = undefined;
        const trackers = try obfuscation.parse_trackers(torrent, nodes, &parsed_urls, &tiers);
        var used: usize = 0;
        for (trackers.urls) |url| {
            if (used + url.len > bytes_max) break;
            @memcpy(self.bytes[used..][0..url.len], url);
            self.urls[self.len] = self.bytes[used..][0..url.len];
            used += url.len;
            self.len += 1;
        }
    }

    pub fn slice(self: *const Table) []const []const u8 {
        return self.urls[0..self.len];
    }
};

test "obfuscated trackers: a list past the capacity keeps its first entries" {
    var nodes: [1024]bencode.Node = undefined;
    var source: [3 * bytes_max]u8 = undefined;
    var bytes: [bytes_max]u8 = undefined;
    var table: Table = .{ .bytes = &bytes };
    for ([_]struct { padding: usize, len: usize }{
        .{ .padding = 1, .len = obfuscation.trackers_max },
        .{ .padding = 130, .len = obfuscation.trackers_max },
        .{ .padding = 1004, .len = bytes_max / 1024 },
    }) |case| {
        var writer: std.Io.Writer = .fixed(&source);
        try writer.writeAll("d23:obfuscate-announce-listl");
        for (0..obfuscation.trackers_max + 6) |index| {
            try writer.print("l{d}:http://t.test:80/{d:0>3}", .{ 20 + case.padding, index });
            try writer.splatByteAll('x', case.padding);
            try writer.writeByte('e');
        }
        try writer.writeAll("ee");
        try table.load(writer.buffered(), &nodes);
        try std.testing.expectEqual(case.len, table.slice().len);
        try std.testing.expect(std.mem.startsWith(u8, table.slice()[21], "http://t.test:80/021"));
    }
}

test "obfuscated trackers: root list is copied into owned storage" {
    var nodes: [64]bencode.Node = undefined;
    var source = "d4:infod1:ai1ee23:obfuscate-announce-listll22:http://t.test/announceeee".*;
    var bytes: [bytes_max]u8 = undefined;
    var table: Table = .{ .bytes = &bytes };
    try table.load(&source, &nodes);
    @memset(&source, 'x');
    try std.testing.expectEqual(@as(usize, 1), table.slice().len);
    try std.testing.expectEqualStrings("http://t.test/announce", table.slice()[0]);
    try table.load("d4:infod1:ai1eee", &nodes);
    try std.testing.expectEqual(@as(usize, 0), table.slice().len);
    try std.testing.expectError(error.InvalidAnnounceList, table.load(
        "d23:obfuscate-announce-listi1ee",
        &nodes,
    ));
}
