const std = @import("std");
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo.zig");
const metainfo_v2 = @import("../torrent/metainfo_v2.zig");
const tracker_url = @import("url.zig");
const magnet_module = @import("../torrent/magnet.zig");

pub const trackers_max = 64;
pub const tiers_max = trackers_max;
pub const urls_bytes_max = 16 * tracker_url.url_bytes_max;

pub const Entry = struct { url: []const u8, tier: u8 };

pub const Fanout = struct {
    announce_to_all_tiers: bool = false,
    announce_to_all_trackers: bool = false,
    prefer_udp: bool = true,
};

pub const UrlOf = struct {
    urls: ?[]const []const u8 = null,

    fn text(self: UrlOf, entry: Entry) []const u8 {
        const urls = self.urls orelse return entry.url;
        return urls[entry.url[0]];
    }
};

fn scheme_host(url: []const u8) ?struct { udp: bool, host: []const u8 } {
    const separator = std.mem.indexOf(u8, url, "://") orelse return null;
    const scheme = url[0..separator];
    const udp = std.ascii.eqlIgnoreCase(scheme, "udp");
    if (!udp and !std.ascii.eqlIgnoreCase(scheme, "http") and
        !std.ascii.eqlIgnoreCase(scheme, "https")) return null;
    const rest = url[separator + 3 ..];
    const end = std.mem.indexOfAny(u8, rest, ":/?#") orelse rest.len;
    return .{ .udp = udp, .host = rest[0..end] };
}

pub const Step = enum { attempt, skip, stop };

pub const Walk = struct {
    fanout: Fanout = .{},
    succeeded_tier: ?u8 = null,

    pub fn step(self: Walk, tier: u8) Step {
        const tier_succeeded = self.succeeded_tier orelse return .attempt;
        if (tier == tier_succeeded) {
            return if (self.fanout.announce_to_all_trackers) .attempt else .skip;
        }
        return if (self.fanout.announce_to_all_tiers) .attempt else .stop;
    }

    pub fn succeeded(self: *Walk, tier: u8) void {
        self.succeeded_tier = tier;
    }
};

pub const Rank = struct { group: u64, rank: u32 };

pub const Catalog = struct {
    entries: [trackers_max]Entry = undefined,
    len: usize = 0,
    truncated: bool = false,

    pub fn init(torrent: metainfo.Torrent, nodes: []bencode.Node) !Catalog {
        return init_source(torrent.source, nodes);
    }

    pub fn init_v2(torrent: metainfo_v2.Torrent, nodes: []bencode.Node) !Catalog {
        return init_source(torrent.source, nodes);
    }

    pub fn from_magnet(magnet: magnet_module.Magnet) !Catalog {
        var catalog: Catalog = .{};
        for (magnet.parameters) |parameter| {
            if (!std.mem.eql(u8, magnet.text(parameter.key), "tr")) continue;
            if (catalog.len == trackers_max) break;
            const url = magnet.text(parameter.value);
            validate_url(url) catch continue;
            if (!try catalog.append_new_fitting(url, 0)) break;
        }
        return catalog;
    }

    pub fn from_magnet_tiered(magnet: magnet_module.Magnet) !Catalog {
        var catalog = try from_magnet(magnet);
        for (catalog.entries[0..catalog.len], 0..) |*entry, index| entry.tier = @intCast(index);
        return catalog;
    }

    pub fn from_requested(requested: []const Entry) !Catalog {
        for (requested) |entry| try validate_url(entry.url);
        var catalog: Catalog = .{};
        var requested_previous: u8 = 0;
        for (0..std.math.maxInt(u8) + 1) |requested_tier| {
            for (requested) |entry| {
                if (entry.tier != requested_tier or catalog.contains(entry.url)) continue;
                const last = if (catalog.len == 0) 0 else catalog.entries[catalog.len - 1].tier;
                const opens_tier = catalog.len != 0 and entry.tier != requested_previous;
                if (!try catalog.append_fitting(entry.url, last + @intFromBool(opens_tier)))
                    return catalog;
                requested_previous = entry.tier;
            }
        }
        return catalog;
    }

    fn init_source(source: []const u8, nodes: []bencode.Node) !Catalog {
        const tree = try bencode.parse_with_buffer(source, nodes, .{
            .dict_keys_max = bencode.dict_keys_limit,
        });
        const root = tree.root() orelse return error.InvalidTrackerList;
        if (root.data != .dict) return error.InvalidTrackerList;
        var catalog: Catalog = .{};
        if (tree.get(tree.root_index, "announce-list")) |index| {
            try catalog.read_tiers(tree, index);
        } else if (tree.get(tree.root_index, "announce")) |index| {
            const node = tree.get_node(index) orelse return error.InvalidTrackerList;
            if (node.data != .string) return error.InvalidTrackerList;
            const bytes = tree.bytes(node.data.string) orelse return error.InvalidTrackerList;
            try catalog.append_usable(bytes, 0);
        }
        return catalog;
    }

    pub fn shuffle(self: *Catalog, entropy: [32]u8) void {
        std.debug.assert(self.len <= trackers_max);
        var seed: u64 = 0;
        for (0..4) |index| {
            seed ^= std.mem.readInt(u64, entropy[index * 8 ..][0..8], .little);
            seed = std.math.rotl(u64, seed, 13);
        }
        var generator = std.Random.DefaultPrng.init(seed);
        const random = generator.random();
        var start: usize = 0;
        while (start < self.len) {
            var end = start + 1;
            while (end < self.len and self.entries[end].tier == self.entries[start].tier) end += 1;
            var remaining = end - start;
            while (remaining > 1) {
                const choice = random.uintLessThanBiased(u32, @intCast(remaining));
                const selected = start + @as(usize, choice);
                remaining -= 1;
                std.mem.swap(Entry, &self.entries[start + remaining], &self.entries[selected]);
            }
            start = end;
        }
    }

    pub fn prefer_udp(self: *Catalog, url_of: UrlOf) void {
        std.debug.assert(self.len <= trackers_max);
        for (0..self.len) |index| {
            const later = scheme_host(url_of.text(self.entries[index])) orelse continue;
            if (!later.udp) continue;
            for (0..index) |earlier_index| {
                const earlier = &self.entries[earlier_index];
                if (earlier.tier != self.entries[index].tier) continue;
                const parsed = scheme_host(url_of.text(earlier.*)) orelse continue;
                if (parsed.udp or !std.ascii.eqlIgnoreCase(parsed.host, later.host)) continue;
                std.mem.swap(Entry, earlier, &self.entries[index]);
                break;
            }
        }
    }

    pub fn promote(self: *Catalog, index: usize) !void {
        if (self.len > trackers_max or index >= self.len) return error.InvalidTrackerIndex;
        const selected = self.entries[index];
        var start = index;
        while (start > 0 and self.entries[start - 1].tier == selected.tier) start -= 1;
        var cursor = index;
        while (cursor > start) : (cursor -= 1) self.entries[cursor] = self.entries[cursor - 1];
        self.entries[start] = selected;
    }

    pub fn order_groups(self: *Catalog, ranks: *[trackers_max]Rank) !void {
        if (self.len > trackers_max) return error.TooManyTrackers;
        for (0..self.len) |position| {
            var best = position;
            var candidate = position + 1;
            while (candidate < self.len and
                self.entries[candidate].tier == self.entries[position].tier) : (candidate += 1)
            {
                if (ranks[candidate].group != ranks[position].group) continue;
                if (ranks[candidate].rank < ranks[best].rank) best = candidate;
            }
            if (best == position) continue;
            std.mem.swap(Entry, &self.entries[position], &self.entries[best]);
            std.mem.swap(Rank, &ranks[position], &ranks[best]);
        }
    }

    pub fn read_tiers(self: *Catalog, tree: bencode.Tree, index: bencode.NodeIndex) !void {
        const list = tree.get_node(index) orelse return error.InvalidTrackerList;
        if (list.data != .list or list.child_count == 0) return error.InvalidTrackerList;
        var full = false;
        var current = list.first_child;
        for (0..list.child_count) |_| {
            const tier = tree.get_node(current) orelse return error.InvalidTrackerList;
            if (tier.data != .list or tier.child_count == 0) return error.InvalidTrackerList;
            const tier_next = self.next_tier();
            var member = tier.first_child;
            for (0..tier.child_count) |_| {
                const node = tree.get_node(member) orelse return error.InvalidTrackerList;
                if (node.data != .string) return error.InvalidTrackerList;
                const bytes = tree.bytes(node.data.string) orelse return error.InvalidTrackerList;
                member = node.next_sibling;
                validate_url(bytes) catch continue;
                if (!full) full = !try self.append_fitting(bytes, tier_next);
            }
            current = tier.next_sibling;
        }
    }

    fn next_tier(self: *const Catalog) u8 {
        return if (self.len == 0) 0 else self.entries[self.len - 1].tier + 1;
    }

    pub fn append_usable(self: *Catalog, bytes: []const u8, tier: u8) !void {
        validate_url(bytes) catch return;
        try self.append(bytes, tier);
    }

    pub fn append(self: *Catalog, bytes: []const u8, tier: u8) !void {
        if (!try self.append_fitting(bytes, tier)) return error.TooManyTrackers;
    }

    pub fn append_new_fitting(self: *Catalog, bytes: []const u8, tier: u8) !bool {
        if (self.contains(bytes)) return true;
        return self.append_fitting(bytes, tier);
    }

    pub fn contains(self: *const Catalog, bytes: []const u8) bool {
        for (self.entries[0..self.len]) |entry| if (std.mem.eql(u8, entry.url, bytes)) return true;
        return false;
    }

    fn append_fitting(self: *Catalog, bytes: []const u8, tier: u8) !bool {
        try validate_url(bytes);
        if (!self.fits(bytes)) {
            self.truncated = true;
            return false;
        }
        self.entries[self.len] = .{ .url = bytes, .tier = tier };
        self.len += 1;
        return true;
    }

    pub fn fits(self: *const Catalog, bytes: []const u8) bool {
        if (self.len == trackers_max) return false;
        var urls_bytes = bytes.len;
        for (self.entries[0..self.len]) |entry| urls_bytes += entry.url.len;
        return urls_bytes <= urls_bytes_max;
    }

    pub fn validate(self: Catalog) !void {
        if (self.len > trackers_max) return error.TooManyTrackers;
        var checked: Catalog = .{};
        for (self.entries[0..self.len], 0..) |entry, index| {
            const previous: u8 = if (index == 0) 0 else self.entries[index - 1].tier;
            if (entry.tier < previous or entry.tier > previous + 1 or
                (index == 0 and entry.tier != 0)) return error.InvalidTrackerList;
            try checked.append(entry.url, entry.tier);
        }
    }

    pub fn write_fields(self: Catalog, writer: *std.Io.Writer) !void {
        try self.validate();
        if (self.len == 0) return;
        try writer.writeAll("8:announce");
        try writer.print("{d}:{s}", .{ self.entries[0].url.len, self.entries[0].url });
        try writer.writeAll("13:announce-listl");
        for (self.entries[0..self.len], 0..) |entry, index| {
            if (index == 0 or self.entries[index - 1].tier != entry.tier) {
                if (index != 0) try writer.writeByte('e');
                try writer.writeByte('l');
            }
            try writer.print("{d}:{s}", .{ entry.url.len, entry.url });
        }
        try writer.writeAll("ee");
    }
};

fn validate_url(bytes: []const u8) !void {
    if (bytes.len > tracker_url.url_bytes_max) return error.TrackerUrlTooLarge;
    if (bytes.len == 0 or !std.unicode.utf8ValidateSlice(bytes) or
        std.mem.indexOfScalar(u8, bytes, 0) != null) return error.InvalidTrackerUrl;
}

fn test_torrent(source: []const u8) metainfo.Torrent {
    return .{
        .source = source,
        .files = &.{},
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{},
        .length_bytes = 0,
        .piece_length_bytes = 1,
        .info_hash = @splat(0),
    };
}

test "tracker tiers: announce-list overrides announce and borrows source URL bytes" {
    const source = "d8:announcei9e13:announce-listll1:a1:bel1:ceee";
    var nodes: [32]bencode.Node = undefined;
    const catalog = try Catalog.init(test_torrent(source), &nodes);
    try std.testing.expectEqual(@as(usize, 3), catalog.len);
    try std.testing.expectEqualStrings("a", catalog.entries[0].url);
    try std.testing.expectEqualStrings("b", catalog.entries[1].url);
    try std.testing.expectEqualStrings("c", catalog.entries[2].url);
    try std.testing.expectEqual(@as(u8, 0), catalog.entries[1].tier);
    try std.testing.expectEqual(@as(u8, 1), catalog.entries[2].tier);
    try std.testing.expectEqual(
        @intFromPtr(source.ptr) + 34,
        @intFromPtr(catalog.entries[0].url.ptr),
    );
}

test "tracker tiers: fallback accepts trackerless source and one bounded announce" {
    var nodes: [16]bencode.Node = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try Catalog.init(test_torrent("de"), &nodes)).len);
    try std.testing.expectEqual(@as(usize, 0), (try Catalog.init(
        test_torrent("d8:announce0:e"),
        &nodes,
    )).len);
    const catalog = try Catalog.init(test_torrent("d8:announce3:urle"), &nodes);
    try std.testing.expectEqual(@as(usize, 1), catalog.len);
    try std.testing.expectEqualStrings("url", catalog.entries[0].url);
    try std.testing.expectEqual(@as(u8, 0), catalog.entries[0].tier);
}

test "tracker tiers: malformed lists never fall back to announce" {
    const sources = [_][]const u8{
        "d8:announce1:x13:announce-listlee",
        "d13:announce-listi1ee",
        "d13:announce-listl1:aee",
        "d13:announce-listlleee",
        "d13:announce-listlli1eeee",
        "d8:announcei1ee",
        "le",
    };
    var nodes: [32]bencode.Node = undefined;
    for (sources) |source| {
        try std.testing.expectError(error.InvalidTrackerList, Catalog.init(
            test_torrent(source),
            &nodes,
        ));
    }
}

test "tracker tiers: unusable text leaves out its entry and closes the tiers up" {
    var nodes: [32]bencode.Node = undefined;
    const empty = try Catalog.init(test_torrent("d13:announce-listll0:eee"), &nodes);
    try std.testing.expectEqual(@as(usize, 0), empty.len);
    const catalog = try Catalog.init(
        test_torrent("d13:announce-listll0:1:ael1:\xffel1:\x001:b0:1:ceee"),
        &nodes,
    );
    try std.testing.expectEqual(@as(usize, 3), catalog.len);
    for ([_][]const u8{ "a", "b", "c" }, [_]u8{ 0, 1, 1 }, 0..) |url, tier, index| {
        try std.testing.expectEqualStrings(url, catalog.entries[index].url);
        try std.testing.expectEqual(tier, catalog.entries[index].tier);
    }
    try catalog.validate();
}

test "tracker tiers: URL text lengths and entry capacity are explicit" {
    var nodes: [64]bencode.Node = undefined;
    for ([_][]const u8{ "d8:announce1:\xffe", "d8:announce1:\x00e" }) |source| {
        const catalog = try Catalog.init(test_torrent(source), &nodes);
        try std.testing.expectEqual(@as(usize, 0), catalog.len);
    }
    var source: [tracker_url.url_bytes_max + 64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source);
    try writer.print("d8:announce{d}:", .{tracker_url.url_bytes_max});
    try writer.splatByteAll('x', tracker_url.url_bytes_max);
    try writer.writeByte('e');
    try std.testing.expectEqual(@as(usize, 1), (try Catalog.init(
        test_torrent(writer.buffered()),
        &nodes,
    )).len);
    writer.end = 0;
    try writer.print("d8:announce{d}:", .{tracker_url.url_bytes_max + 1});
    try writer.splatByteAll('x', tracker_url.url_bytes_max + 1);
    try writer.writeByte('e');
    try std.testing.expectEqual(@as(usize, 0), (try Catalog.init(
        test_torrent(writer.buffered()),
        &nodes,
    )).len);
}

const Listing = struct {
    source: [2 * urls_bytes_max]u8 = undefined,
    nodes: [1024]bencode.Node = undefined,

    const Shape = struct {
        tiers: usize,
        entries_per_tier: usize,
        padding_bytes: usize = 0,
        tail: []const u8 = "",
    };

    fn read(self: *Listing, shape: Shape) !Catalog {
        var writer: std.Io.Writer = .fixed(&self.source);
        try writer.writeAll("d13:announce-listl");
        for (0..shape.tiers) |tier| {
            try writer.writeByte('l');
            for (0..shape.entries_per_tier) |entry| {
                try writer.print("{d}:", .{6 + shape.padding_bytes});
                try writer.print("{d:0>3}{d:0>3}", .{ tier, entry });
                try writer.splatByteAll('x', shape.padding_bytes);
            }
            try writer.writeByte('e');
        }
        try writer.writeAll(shape.tail);
        try writer.writeAll("ee");
        return Catalog.init(test_torrent(writer.buffered()), &self.nodes);
    }
};

test "tracker tiers: lists past the capacity keep their first entries in tier order" {
    const listing = try std.testing.allocator.create(Listing);
    defer std.testing.allocator.destroy(listing);
    const Case = struct { tiers: usize, per_tier: usize, len: usize, last: []const u8, tier: u8 };
    const cases = [_]Case{
        .{ .tiers = 22, .per_tier = 1, .len = 22, .last = "021000", .tier = 21 },
        .{ .tiers = 1, .per_tier = 22, .len = 22, .last = "000021", .tier = 0 },
        .{ .tiers = 64, .per_tier = 1, .len = 64, .last = "063000", .tier = 63 },
        .{ .tiers = 300, .per_tier = 1, .len = 64, .last = "063000", .tier = 63 },
        .{ .tiers = 1, .per_tier = 65, .len = 64, .last = "000063", .tier = 0 },
        .{ .tiers = 9, .per_tier = 9, .len = 64, .last = "007000", .tier = 7 },
    };
    for (cases) |case| {
        const catalog = try listing.read(.{
            .tiers = case.tiers,
            .entries_per_tier = case.per_tier,
        });
        try std.testing.expectEqual(case.len, catalog.len);
        try std.testing.expectEqualStrings(case.last, catalog.entries[case.len - 1].url);
        try std.testing.expectEqual(case.tier, catalog.entries[case.len - 1].tier);
        try catalog.validate();
    }
}

test "tracker tiers: the URL byte budget holds sixteen URLs of the largest size" {
    const listing = try std.testing.allocator.create(Listing);
    defer std.testing.allocator.destroy(listing);
    const catalog = try listing.read(.{
        .tiers = 20,
        .entries_per_tier = 1,
        .padding_bytes = tracker_url.url_bytes_max - 6,
        .tail = "l1:ae",
    });
    try std.testing.expectEqual(@as(usize, 16), catalog.len);
    try std.testing.expect(!catalog.fits("a"));
    var full = catalog;
    try std.testing.expectError(error.TooManyTrackers, full.append("a", 16));
    try std.testing.expect(!try full.append_new_fitting("a", 16));
    try std.testing.expectEqual(@as(usize, 16), full.len);
}

test "tracker tiers: a requested list is ordered by tier deduplicated and truncated" {
    const catalog = try Catalog.from_requested(&.{
        .{ .url = "c", .tier = 9 },
        .{ .url = "a", .tier = 2 },
        .{ .url = "d", .tier = 9 },
        .{ .url = "a", .tier = 9 },
        .{ .url = "b", .tier = 2 },
    });
    const expected = [_]Entry{
        .{ .url = "a", .tier = 0 },
        .{ .url = "b", .tier = 0 },
        .{ .url = "c", .tier = 1 },
        .{ .url = "d", .tier = 1 },
    };
    try std.testing.expectEqual(expected.len, catalog.len);
    for (expected, catalog.entries[0..catalog.len]) |wanted, entry| {
        try std.testing.expectEqualStrings(wanted.url, entry.url);
        try std.testing.expectEqual(wanted.tier, entry.tier);
    }
    var large: [17][tracker_url.url_bytes_max]u8 = undefined;
    var requested: [18]Entry = undefined;
    for (&large, requested[0..17], 0..) |*url, *entry, index| {
        @memset(url, 'a' + @as(u8, @intCast(index)));
        entry.* = .{ .url = url, .tier = 0 };
    }
    requested[17] = .{ .url = "z", .tier = 1 };
    try std.testing.expectEqual(@as(usize, 16), (try Catalog.from_requested(&requested)).len);
    requested[17].url = "";
    try std.testing.expectError(error.InvalidTrackerUrl, Catalog.from_requested(&requested));
}

test "tracker tiers: malformed entries past the capacity still reject the list" {
    const listing = try std.testing.allocator.create(Listing);
    defer std.testing.allocator.destroy(listing);
    const cases = [_]struct { tail: []const u8, expected: anyerror }{
        .{ .tail = "le", .expected = error.InvalidTrackerList },
        .{ .tail = "1:a", .expected = error.InvalidTrackerList },
        .{ .tail = "li1ee", .expected = error.InvalidTrackerList },
    };
    for (cases) |case| {
        try std.testing.expectError(case.expected, listing.read(.{
            .tiers = trackers_max,
            .entries_per_tier = 1,
            .tail = case.tail,
        }));
    }
}

test "tracker tiers: promotion is stable inside its tier and rejects stale indices" {
    var nodes: [32]bencode.Node = undefined;
    var catalog = try Catalog.init(test_torrent(
        "d13:announce-listll1:a1:b1:cel1:d1:eeee",
    ), &nodes);
    try catalog.promote(2);
    try std.testing.expectEqualStrings("c", catalog.entries[0].url);
    try std.testing.expectEqualStrings("a", catalog.entries[1].url);
    try std.testing.expectEqualStrings("b", catalog.entries[2].url);
    try catalog.promote(4);
    try std.testing.expectEqualStrings("e", catalog.entries[3].url);
    try std.testing.expectEqualStrings("d", catalog.entries[4].url);
    try std.testing.expectError(error.InvalidTrackerIndex, catalog.promote(5));
    try std.testing.expectEqual(@as(u8, 0), catalog.entries[2].tier);
    try std.testing.expectEqual(@as(u8, 1), catalog.entries[3].tier);
}

test "tracker tiers: shuffle is reproducible and never crosses tier boundaries" {
    var nodes: [32]bencode.Node = undefined;
    const source = "d13:announce-listll1:a1:b1:cel1:d1:eeee";
    var first = try Catalog.init(test_torrent(source), &nodes);
    var second = first;
    first.shuffle(@splat(7));
    second.shuffle(@splat(7));
    for (first.entries[0..first.len], second.entries[0..second.len]) |a, b| {
        try std.testing.expectEqualStrings(a.url, b.url);
        try std.testing.expectEqual(a.tier, b.tier);
    }
    for (first.entries[0..3]) |entry| try std.testing.expectEqual(@as(u8, 0), entry.tier);
    for (first.entries[3..5]) |entry| try std.testing.expectEqual(@as(u8, 1), entry.tier);
    var unchanged: usize = 0;
    for (0..32) |iteration| {
        var candidate = try Catalog.init(test_torrent(source), &nodes);
        var entropy: [32]u8 = @splat(0);
        entropy[0] = @intCast(iteration);
        candidate.shuffle(entropy);
        if (std.mem.eql(u8, candidate.entries[0].url, "a") and
            std.mem.eql(u8, candidate.entries[1].url, "b") and
            std.mem.eql(u8, candidate.entries[2].url, "c")) unchanged += 1;
    }
    try std.testing.expect(unchanged < 32);
}

test "tracker tiers: fuzz bounded catalog traversal shuffle and promotion" {
    try std.testing.fuzz({}, fuzz_catalog, .{});
}

fn fuzz_catalog(_: void, smith: *std.testing.Smith) !void {
    var source: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source);
    try writer.writeAll("d13:announce-listl");
    const count = smith.index(tiers_max + 2);
    for (0..count) |_| {
        try writer.writeByte('l');
        for (0..smith.index(5)) |_| {
            const length = smith.index(9);
            try writer.print("{d}:", .{length});
            for (0..length) |_| try writer.writeByte('a' + @as(u8, @intCast(smith.index(26))));
        }
        try writer.writeByte('e');
    }
    try writer.writeAll("ee");
    var nodes: [512]bencode.Node = undefined;
    var catalog = Catalog.init(test_torrent(writer.buffered()), &nodes) catch return;
    var entropy: [32]u8 = undefined;
    for (&entropy) |*byte| byte.* = smith.value(u8);
    catalog.shuffle(entropy);
    try std.testing.expect(catalog.len > 0 and catalog.len <= trackers_max);
    const index = smith.index(catalog.len);
    const selected = catalog.entries[index];
    try catalog.promote(index);
    var previous_tier: u8 = 0;
    for (catalog.entries[0..catalog.len]) |entry| {
        try std.testing.expect(entry.tier >= previous_tier);
        try std.testing.expect(entry.url.len > 0 and entry.url.len <= tracker_url.url_bytes_max);
        try std.testing.expect(std.unicode.utf8ValidateSlice(entry.url));
        previous_tier = entry.tier;
    }
    var first: usize = 0;
    while (catalog.entries[first].tier < selected.tier) first += 1;
    try std.testing.expectEqualStrings(selected.url, catalog.entries[first].url);
}

test "tracker tiers: v2 preserves tier ordering and rejects malformed lists identically" {
    const V2 = @import("../torrent/metainfo_v2.zig");
    var torrent: V2.Torrent = .{
        .source = "d8:announce1:x13:announce-listll1:a1:bel1:ceee",
        .info = .{},
        .name = .{},
        .announce = .{},
        .files = &.{},
        .path_components = &.{},
        .info_hash = @splat(0),
        .piece_length_bytes = 16384,
        .length_bytes = 0,
        .aligned_length_bytes = 0,
        .piece_count = 0,
        .private_torrent = false,
    };
    var nodes: [32]bencode.Node = undefined;
    const legacy = try Catalog.init(test_torrent(torrent.source), &nodes);
    const actual = try Catalog.init_v2(torrent, &nodes);
    try std.testing.expectEqual(legacy.len, actual.len);
    for (legacy.entries[0..legacy.len], actual.entries[0..actual.len]) |expected, entry| {
        try std.testing.expectEqualStrings(expected.url, entry.url);
        try std.testing.expectEqual(expected.tier, entry.tier);
    }
    torrent.source = "d8:announce1:x13:announce-listi0ee";
    try std.testing.expectError(error.InvalidTrackerList, Catalog.init_v2(torrent, &nodes));
}

test "tracker tiers: magnet seeding owns no URL copies and deduplicates bounded trackers" {
    var parameters: [magnet_module.parameters_max]magnet_module.Parameter = undefined;
    var decoded: [magnet_module.source_bytes_max]u8 = undefined;
    const source = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000" ++
        "&tr=udp%3A%2F%2F127.0.0.1%3A80&tr=http%3A%2F%2F127.0.0.1%2Fa" ++
        "&tr=udp%3A%2F%2F127.0.0.1%3A80";
    const magnet = try magnet_module.parse(source, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const catalog = try Catalog.from_magnet(magnet);
    try std.testing.expectEqual(@as(usize, 2), catalog.len);
    try std.testing.expectEqualStrings("udp://127.0.0.1:80", catalog.entries[0].url);
    try std.testing.expectEqual(
        @intFromPtr(magnet.text(parameters[1].value).ptr),
        @intFromPtr(catalog.entries[0].url.ptr),
    );
    const tiered = try Catalog.from_magnet_tiered(magnet);
    try tiered.validate();
    try std.testing.expectEqual(@as(u8, 0), tiered.entries[0].tier);
    try std.testing.expectEqual(@as(u8, 1), tiered.entries[1].tier);
    var bytes: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&bytes);
    try writer.writeAll(source[0..60]);
    for (0..trackers_max + 1) |index| {
        try writer.print("&tr=udp://127.0.0.1:{d}", .{1000 + index});
    }
    const full = try magnet_module.parse(writer.buffered(), .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const truncated = try Catalog.from_magnet(full);
    try std.testing.expectEqual(@as(usize, trackers_max), truncated.len);
    try std.testing.expectEqualStrings(
        "udp://127.0.0.1:1063",
        truncated.entries[trackers_max - 1].url,
    );
}

test "tracker tiers: BEP 12 walks stop after first success unless fanout is enabled" {
    const tiers_list = [_]u8{ 0, 0, 1, 1 };
    const cases = [_]struct { fanout: Fanout, expected: [4]Step }{
        .{ .fanout = .{}, .expected = .{ .attempt, .skip, .stop, .stop } },
        .{
            .fanout = .{ .announce_to_all_trackers = true },
            .expected = .{ .attempt, .attempt, .stop, .stop },
        },
        .{
            .fanout = .{ .announce_to_all_tiers = true },
            .expected = .{ .attempt, .skip, .attempt, .skip },
        },
        .{
            .fanout = .{ .announce_to_all_tiers = true, .announce_to_all_trackers = true },
            .expected = .{ .attempt, .attempt, .attempt, .attempt },
        },
    };
    for (cases) |case| {
        var walk: Walk = .{ .fanout = case.fanout };
        for (tiers_list, case.expected) |tier, expected| {
            const step = walk.step(tier);
            try std.testing.expectEqual(expected, step);
            if (step == .attempt) walk.succeeded(tier);
        }
    }
    var failing: Walk = .{};
    for (tiers_list) |tier| try std.testing.expectEqual(Step.attempt, failing.step(tier));
}

test "tracker tiers: DNS preference ranks reorder only same host entries inside a tier" {
    var nodes: [32]bencode.Node = undefined;
    var catalog = try Catalog.init(test_torrent(
        "d13:announce-listll1:a1:b1:c1:del1:eeee",
    ), &nodes);
    var ranks = [_]Rank{
        .{ .group = 1, .rank = 2 },
        .{ .group = 2, .rank = 0 },
        .{ .group = 1, .rank = 1 },
        .{ .group = 1, .rank = 0 },
        .{ .group = 1, .rank = 0 },
    } ++ @as([trackers_max - 5]Rank, @splat(.{ .group = 0, .rank = 0 }));
    try catalog.order_groups(&ranks);
    const expected = [_][]const u8{ "d", "b", "c", "a", "e" };
    for (expected, catalog.entries[0..catalog.len]) |url, entry| {
        try std.testing.expectEqualStrings(url, entry.url);
    }
    try std.testing.expectEqual(@as(u32, 2), ranks[3].rank);
    try std.testing.expectEqual(@as(u8, 1), catalog.entries[4].tier);
}

test "tracker tiers: prefer_udp_trackers moves UDP ahead of HTTP for the same host and tier" {
    var catalog: Catalog = .{};
    try catalog.append("http://t.example:80/announce", 0);
    try catalog.append("http://other.example/announce", 0);
    try catalog.append("udp://t.example:6969", 0);
    try catalog.append("udp://other.example:6969", 1);
    catalog.prefer_udp(.{});
    try std.testing.expectEqualStrings("udp://t.example:6969", catalog.entries[0].url);
    try std.testing.expectEqualStrings("http://t.example:80/announce", catalog.entries[2].url);
    try std.testing.expectEqualStrings("udp://other.example:6969", catalog.entries[3].url);
    try std.testing.expectEqualStrings("http://other.example/announce", catalog.entries[1].url);
}
