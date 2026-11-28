const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const message = @import("message.zig");
const Sha1 = std.crypto.hash.Sha1;

pub const bloom_bytes = 256;
pub const bloom_bits: u32 = bloom_bytes * 8;
pub const hash_count = 2;

pub const Bloom = struct {
    bits: [bloom_bytes]u8 = @splat(0),

    pub fn insert_address(self: *Bloom, address: Io.net.IpAddress) void {
        switch (address) {
            .ip4 => |value| self.insert_ip_bytes(&value.bytes),
            .ip6 => |value| self.insert_ip_bytes(&value.bytes),
        }
    }

    pub fn insert_ip_bytes(self: *Bloom, ip_bytes: []const u8) void {
        std.debug.assert(ip_bytes.len == 4 or ip_bytes.len == 16);
        for (indexes(ip_bytes)) |index| self.bits[index / 8] |= @as(u8, 1) << @intCast(index % 8);
    }

    pub fn contains_ip_bytes(self: *const Bloom, ip_bytes: []const u8) bool {
        std.debug.assert(ip_bytes.len == 4 or ip_bytes.len == 16);
        for (indexes(ip_bytes)) |index| {
            if (self.bits[index / 8] & (@as(u8, 1) << @intCast(index % 8)) == 0) return false;
        }
        return true;
    }

    pub fn merge(self: *Bloom, other: *const Bloom) void {
        for (&self.bits, other.bits) |*byte, other_byte| byte.* |= other_byte;
    }

    pub fn estimate(self: *const Bloom) f64 {
        var zero_bits: u32 = 0;
        for (self.bits) |byte| zero_bits += 8 - @popCount(byte);
        const clamped: f64 = @floatFromInt(@max(1, @min(bloom_bits - 1, zero_bits)));
        const total: f64 = @floatFromInt(bloom_bits);
        return @log(clamped / total) / (hash_count * std.math.log1p(-1.0 / total));
    }
};

fn indexes(ip_bytes: []const u8) [hash_count]u32 {
    var digest: [Sha1.digest_length]u8 = undefined;
    Sha1.hash(ip_bytes, &digest, .{});
    const first = @as(u32, digest[0]) | (@as(u32, digest[1]) << 8);
    const second = @as(u32, digest[2]) | (@as(u32, digest[3]) << 8);
    return .{ first % bloom_bits, second % bloom_bits };
}

pub const Scrape = struct { seeds: Bloom, peers: Bloom };

pub fn write_fields(writer: *Io.Writer, scrape: *const Scrape) Io.Writer.Error!void {
    try writer.writeAll("4:BFpe256:");
    try writer.writeAll(&scrape.peers.bits);
    try writer.writeAll("4:BFsd256:");
    try writer.writeAll(&scrape.seeds.bits);
}

pub fn decode_fields(tree: bencode.Tree, response: bencode.NodeIndex) !?Scrape {
    const seeds = tree.get(response, "BFsd");
    const peers = tree.get(response, "BFpe");
    if (seeds == null and peers == null) return null;
    if (seeds == null or peers == null) return error.InvalidDhtScrape;
    return .{
        .seeds = .{ .bits = try bloom_field(tree, seeds.?) },
        .peers = .{ .bits = try bloom_field(tree, peers.?) },
    };
}

fn bloom_field(tree: bencode.Tree, index: bencode.NodeIndex) ![bloom_bytes]u8 {
    const node = tree.get_node(index) orelse return error.InvalidDhtScrape;
    if (node.data != .string) return error.InvalidDhtScrape;
    const bytes = tree.bytes(node.data.string) orelse return error.InvalidDhtScrape;
    if (bytes.len != bloom_bytes) return error.InvalidDhtScrape;
    return bytes[0..bloom_bytes].*;
}

pub const Query = struct {
    id: [20]u8,
    info_hash: [20]u8,
    transaction: [4]u8,
    ipv6: bool,
    exclude_seeds: bool = false,
    token: []const u8 = "",
};

pub fn encode_query(options: Query, output: []u8) Io.Writer.Error![]const u8 {
    std.debug.assert(options.token.len <= message.token_bytes_max);
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&options.id);
    try writer.writeAll("9:info_hash20:");
    try writer.writeAll(&options.info_hash);
    if (options.exclude_seeds) try writer.writeAll("6:noseedi1e");
    try writer.writeAll("6:scrapei1e");
    if (options.token.len != 0) {
        try writer.print("5:token{d}:", .{options.token.len});
        try writer.writeAll(options.token);
    }
    try writer.writeAll("4:wantl2:");
    try writer.writeAll(if (options.ipv6) "n6" else "n4");
    try writer.writeAll("ee1:q9:get_peers2:roi1e1:t4:");
    try writer.writeAll(&options.transaction);
    try writer.writeAll("1:y1:qe");
    return output[0..writer.end];
}

fn ipv4_range_insert(bloom: *Bloom) void {
    for (0..256) |index| bloom.insert_ip_bytes(&.{ 192, 0, 2, @intCast(index) });
}

fn ipv6_range_insert(bloom: *Bloom) void {
    var bytes: [16]u8 = @splat(0);
    bytes[0] = 0x20;
    bytes[1] = 0x01;
    bytes[2] = 0x0d;
    bytes[3] = 0xb8;
    for (0..1000) |index| {
        std.mem.writeInt(u16, bytes[14..16], @intCast(index), .big);
        bloom.insert_ip_bytes(&bytes);
    }
}

test "BEP33 scrape bloom: specification vector estimates about 1224.93 entries" {
    var bloom: Bloom = .{};
    try std.testing.expectApproxEqAbs(@as(f64, 0), bloom.estimate(), 1);
    ipv4_range_insert(&bloom);
    ipv6_range_insert(&bloom);
    try std.testing.expectApproxEqAbs(@as(f64, 1224.93), bloom.estimate(), 0.01);
    try std.testing.expect(bloom.contains_ip_bytes(&.{ 192, 0, 2, 7 }));
}

test "BEP33 scrape bloom: saturated filters stay finite and merge is a union" {
    var full: Bloom = .{ .bits = @splat(0xff) };
    try std.testing.expect(std.math.isFinite(full.estimate()));
    var first: Bloom = .{};
    var second: Bloom = .{};
    first.insert_ip_bytes(&.{ 203, 0, 113, 1 });
    second.insert_ip_bytes(&.{ 203, 0, 113, 2 });
    first.merge(&second);
    try std.testing.expect(first.contains_ip_bytes(&.{ 203, 0, 113, 1 }));
    try std.testing.expect(first.contains_ip_bytes(&.{ 203, 0, 113, 2 }));
    full.merge(&first);
    try std.testing.expectEqual(@as(u8, 0xff), full.bits[0]);
}

test "BEP33 scrape codec: query flags and exact 256 byte filters" {
    var output: [256]u8 = undefined;
    const query = try encode_query(.{
        .id = "abcdefghijklmnopqrst".*,
        .info_hash = "01234567890123456789".*,
        .transaction = "test".*,
        .ipv6 = false,
        .exclude_seeds = true,
    }, &output);
    try std.testing.expectEqualStrings(
        "d1:ad2:id20:abcdefghijklmnopqrst9:info_hash20:01234567890123456789" ++
            "6:noseedi1e6:scrapei1e4:wantl2:n4ee1:q9:get_peers2:roi1e1:t4:test1:y1:qe",
        query,
    );
    var scrape: Scrape = .{ .seeds = .{}, .peers = .{} };
    scrape.seeds.insert_ip_bytes(&.{ 203, 0, 113, 9 });
    var encoded: [700]u8 = undefined;
    var writer: Io.Writer = .fixed(&encoded);
    try writer.writeAll("d");
    try write_fields(&writer, &scrape);
    try writer.writeAll("e");
    var nodes: [8]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer(writer.buffered(), &nodes, .{});
    const decoded = (try decode_fields(tree, tree.root_index)).?;
    try std.testing.expectEqualSlices(u8, &scrape.seeds.bits, &decoded.seeds.bits);
    try std.testing.expectEqualSlices(u8, &scrape.peers.bits, &decoded.peers.bits);
    const short = try bencode.parse_with_buffer("d4:BFpe1:x4:BFsd1:xe", &nodes, .{});
    try std.testing.expectError(error.InvalidDhtScrape, decode_fields(short, short.root_index));
    const half = try bencode.parse_with_buffer("d4:BFpe1:xe", &nodes, .{});
    try std.testing.expectError(error.InvalidDhtScrape, decode_fields(half, half.root_index));
    const none = try bencode.parse_with_buffer("de", &nodes, .{});
    try std.testing.expect(try decode_fields(none, none.root_index) == null);
}
