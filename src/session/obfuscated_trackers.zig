const std = @import("std");
const bencode = @import("../bencode.zig");
const obfuscation = @import("../tracker/obfuscation.zig");

pub const bytes_max = 8192;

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
        for (trackers.urls, 0..) |url, index| {
            if (used + url.len > bytes_max) return error.TooManyTrackers;
            @memcpy(self.bytes[used..][0..url.len], url);
            self.urls[index] = self.bytes[used..][0..url.len];
            used += url.len;
        }
        self.len = @intCast(trackers.urls.len);
    }

    pub fn slice(self: *const Table) []const []const u8 {
        return self.urls[0..self.len];
    }
};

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
