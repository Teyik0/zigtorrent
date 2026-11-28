const std = @import("std");
const Io = std.Io;
const Sha1 = std.crypto.hash.Sha1;
const bencode = @import("../bencode.zig");

pub const discard_bytes = 768;
pub const reserved_bytes = 8;
pub const iv_bytes_max = 256;
pub const pairs_max: u32 = 1 << 16;
pub const peers_bytes_max: usize = 1 << 20;
pub const trackers_max = 64;
pub const tiers_max = 16;

pub const Family = enum {
    ip4,
    ip6,

    pub fn stride(self: Family) usize {
        return if (self == .ip4) 6 else 18;
    }
};

pub fn sha_ih(info_hash: [20]u8) [20]u8 {
    var digest: [20]u8 = undefined;
    Sha1.hash(&info_hash, &digest, .{});
    return digest;
}

pub fn response_key(info_hash: [20]u8, iv: ?[]const u8) ![20]u8 {
    const vector = iv orelse return info_hash;
    if (vector.len > iv_bytes_max) return error.InvalidObfuscationVector;
    var hasher = Sha1.init(.{});
    hasher.update(&info_hash);
    hasher.update(vector);
    return hasher.finalResult();
}

pub const Keystream = struct {
    permutation: [256]u8,
    i: u8 = 0,
    j: u8 = 0,

    pub fn init(key: [20]u8) Keystream {
        var result: Keystream = .{ .permutation = undefined };
        for (&result.permutation, 0..) |*value, index| value.* = @intCast(index);
        var j: u8 = 0;
        for (0..256) |index| {
            j +%= result.permutation[index] +% key[index % key.len];
            std.mem.swap(u8, &result.permutation[index], &result.permutation[j]);
        }
        for (0..discard_bytes) |_| _ = result.byte();
        return result;
    }

    pub fn byte(self: *Keystream) u8 {
        self.i +%= 1;
        self.j +%= self.permutation[self.i];
        std.mem.swap(u8, &self.permutation[self.i], &self.permutation[self.j]);
        return self.permutation[self.permutation[self.i] +% self.permutation[self.j]];
    }

    pub fn word(self: *Keystream) u32 {
        var bytes: [4]u8 = undefined;
        for (&bytes) |*item| item.* = self.byte();
        return std.mem.readInt(u32, &bytes, .big);
    }

    pub fn apply(self: *Keystream, bytes: []u8) void {
        for (bytes) |*item| item.* ^= self.byte();
    }

    pub fn clear(self: *Keystream) void {
        std.crypto.secureZero(u8, &self.permutation);
        self.i = 0;
        self.j = 0;
    }
};

pub const Reserved = struct { x: u32, y: u32 };

pub fn reserved_words(stream: *Keystream) Reserved {
    const x = stream.word();
    return .{ .x = x, .y = stream.word() };
}

pub fn obscure_port(info_hash: [20]u8, port: u16) u16 {
    var stream: Keystream = .init(info_hash);
    defer stream.clear();
    _ = reserved_words(&stream);
    var bytes: [2]u8 = undefined;
    std.mem.writeInt(u16, &bytes, port, .big);
    stream.apply(&bytes);
    return std.mem.readInt(u16, &bytes, .big);
}

pub fn obscure_ip(info_hash: [20]u8, ip: []const u8, output: []u8) ![]const u8 {
    if (ip.len == 0 or ip.len > 255) return error.InvalidAnnounceIp;
    if (output.len < ip.len) return error.BufferTooSmall;
    var stream: Keystream = .init(info_hash);
    defer stream.clear();
    _ = reserved_words(&stream);
    const result = output[0..ip.len];
    @memcpy(result, ip);
    stream.apply(result);
    return result;
}

pub fn percent_encode(bytes: []const u8, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    for (bytes) |item| {
        const unreserved = std.ascii.isAlphanumeric(item) or item == '-' or item == '.' or
            item == '_' or item == '~';
        if (unreserved) {
            writer.writeByte(item) catch return error.BufferTooSmall;
        } else {
            writer.print("%{X:0>2}", .{item}) catch return error.BufferTooSmall;
        }
    }
    return writer.buffered();
}

pub const Announce = struct {
    info_hash: [20]u8,
    port: u16,
    ip: ?[]const u8 = null,
};

pub fn encode_announce_parameters(options: Announce, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    var encoded: [3 * 255]u8 = undefined;
    const digest = sha_ih(options.info_hash);
    const hash_text = try percent_encode(&digest, &encoded);
    writer.print("sha_ih={s}&port={d}", .{
        hash_text,
        obscure_port(options.info_hash, options.port),
    }) catch return error.BufferTooSmall;
    if (options.ip) |ip| {
        var obscured: [255]u8 = undefined;
        const masked = try obscure_ip(options.info_hash, ip, &obscured);
        const ip_text = try percent_encode(masked, &encoded);
        writer.print("&ip={s}", .{ip_text}) catch return error.BufferTooSmall;
    }
    return writer.buffered();
}

pub fn validate_query(query: []const u8) !void {
    var fields = std.mem.splitScalar(u8, query, '&');
    var sha_count: usize = 0;
    while (fields.next()) |field| {
        const key = field[0 .. std.mem.indexOfScalar(u8, field, '=') orelse field.len];
        if (std.mem.eql(u8, key, "info_hash")) return error.PlainInfoHashForbidden;
        if (std.mem.eql(u8, key, "sha_ih")) sha_count += 1;
    }
    if (sha_count != 1) return error.MissingObfuscatedInfoHash;
}

pub const Response = struct {
    info_hash: [20]u8,
    iv: ?[]const u8 = null,
    i: ?i64 = null,
    n: ?i64 = null,
};

pub const Window = struct {
    start_pair: u32,
    pairs: ?u32,
};

pub fn window(response: Response, stream: *Keystream) !Window {
    const reserved = reserved_words(stream);
    if ((response.i == null) != (response.n == null)) return error.InvalidObfuscationWindow;
    const masked_i = response.i orelse return .{ .start_pair = 0, .pairs = null };
    const masked_n = response.n.?;
    const i = try word_value(masked_i) ^ reserved.x;
    const n = try word_value(masked_n) ^ reserved.y;
    if (n == 0 or n > pairs_max) return error.InvalidObfuscationWindow;
    return .{ .start_pair = i, .pairs = n };
}

fn word_value(value: i64) !u32 {
    if (value < 0 or value > std.math.maxInt(u32)) return error.InvalidObfuscationWindow;
    return @intCast(value);
}

pub fn decode_peers(response: Response, family: Family, peers: []u8) !void {
    const stride = family.stride();
    if (peers.len % stride != 0 or peers.len > peers_bytes_max) return error.InvalidCompactPeers;
    var stream: Keystream = .init(try response_key(response.info_hash, response.iv));
    defer stream.clear();
    const span = try window(response, &stream);
    const pairs = span.pairs orelse {
        stream.apply(peers);
        return;
    };
    xor_window(&stream, @as(usize, pairs) * stride, span.start_pair * @as(usize, stride), peers);
}

fn xor_window(stream: anytype, period: usize, start: usize, bytes: []u8) void {
    std.debug.assert(period != 0);
    const offset = start % period;
    for (0..period) |position| {
        const key_byte = stream.byte();
        var index = (position + period - offset) % period;
        while (index < bytes.len) : (index += period) bytes[index] ^= key_byte;
    }
}

pub const Masking = struct {
    info_hash: [20]u8,
    iv: ?[]const u8 = null,
    start_pair: u32 = 0,
    pairs: u32,
};

pub const Masked = struct { i: i64, n: i64 };

pub fn encode_peers(options: Masking, family: Family, peers: []u8) !Masked {
    if (options.pairs == 0 or options.pairs > pairs_max) return error.InvalidObfuscationWindow;
    const stride = family.stride();
    if (peers.len % stride != 0 or peers.len > peers_bytes_max) return error.InvalidCompactPeers;
    var stream: Keystream = .init(try response_key(options.info_hash, options.iv));
    defer stream.clear();
    const reserved = reserved_words(&stream);
    const period = @as(usize, options.pairs) * stride;
    xor_window(&stream, period, @as(usize, options.start_pair) * stride, peers);
    return .{ .i = options.start_pair ^ reserved.x, .n = options.pairs ^ reserved.y };
}

pub const Fields = struct {
    iv: ?[]const u8 = null,
    i: ?i64 = null,
    n: ?i64 = null,
    peers: ?[]const u8 = null,
    peers6: ?[]const u8 = null,
};

pub fn parse_fields(source: []const u8, nodes: []bencode.Node) !Fields {
    const tree = try bencode.parse_with_buffer(source, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const root = tree.root() orelse return error.InvalidTrackerResponse;
    if (root.data != .dict) return error.InvalidTrackerResponse;
    return .{
        .iv = try optional_string(tree, "iv"),
        .i = try optional_integer(tree, "i"),
        .n = try optional_integer(tree, "n"),
        .peers = try optional_string(tree, "peers"),
        .peers6 = try optional_string(tree, "peers6"),
    };
}

fn optional_string(tree: bencode.Tree, key: []const u8) !?[]const u8 {
    const index = tree.get(tree.root_index, key) orelse return null;
    const node = tree.get_node(index) orelse return error.InvalidTrackerResponse;
    if (node.data != .string) return error.InvalidTrackerResponse;
    return tree.bytes(node.data.string) orelse error.InvalidTrackerResponse;
}

fn optional_integer(tree: bencode.Tree, key: []const u8) !?i64 {
    const index = tree.get(tree.root_index, key) orelse return null;
    const node = tree.get_node(index) orelse return error.InvalidTrackerResponse;
    if (node.data != .integer) return error.InvalidTrackerResponse;
    return node.data.integer;
}

pub const Trackers = struct {
    urls: []const []const u8,
    tiers: []const u8,
};

pub fn parse_trackers(
    source: []const u8,
    nodes: []bencode.Node,
    urls: [][]const u8,
    tiers: []u8,
) !Trackers {
    std.debug.assert(urls.len == tiers.len);
    const tree = try bencode.parse_with_buffer(source, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const root = tree.root() orelse return error.InvalidMetainfo;
    if (root.data != .dict) return error.InvalidMetainfo;
    const list_index = tree.get(tree.root_index, "obfuscate-announce-list") orelse
        return .{ .urls = urls[0..0], .tiers = tiers[0..0] };
    const list = tree.get_node(list_index) orelse return error.InvalidAnnounceList;
    if (list.data != .list or list.child_count > tiers_max) return error.InvalidAnnounceList;
    var count: usize = 0;
    var tier_index = list.first_child;
    for (0..list.child_count) |tier| {
        const tier_node = tree.get_node(tier_index) orelse return error.InvalidAnnounceList;
        if (tier_node.data != .list) return error.InvalidAnnounceList;
        var url_index = tier_node.first_child;
        for (0..tier_node.child_count) |_| {
            const node = tree.get_node(url_index) orelse return error.InvalidAnnounceList;
            if (node.data != .string) return error.InvalidAnnounceList;
            if (count == trackers_max) return error.TooManyTrackers;
            if (count == urls.len) return error.BufferTooSmall;
            urls[count] = try tracker_url(tree.bytes(node.data.string) orelse "");
            tiers[count] = @intCast(tier);
            count += 1;
            url_index = node.next_sibling;
        }
        tier_index = tier_node.next_sibling;
    }
    return .{ .urls = urls[0..count], .tiers = tiers[0..count] };
}

fn tracker_url(url: []const u8) ![]const u8 {
    if (url.len == 0 or url.len > 2048) return error.InvalidTrackerUrl;
    for (url) |item| if (item <= ' ' or item >= 127) return error.InvalidTrackerUrl;
    _ = endpoint(url) orelse return error.InvalidTrackerUrl;
    return url;
}

fn endpoint(url: []const u8) ?[]const u8 {
    const scheme_end = std.mem.indexOf(u8, url, "://") orelse return null;
    const rest = url[scheme_end + 3 ..];
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;
    if (end == 0) return null;
    return rest[0..end];
}

pub fn defer_legacy(obfuscated_failed_url: []const u8, legacy_url: []const u8) bool {
    const failed = endpoint(obfuscated_failed_url) orelse return false;
    const legacy = endpoint(legacy_url) orelse return false;
    return std.ascii.eqlIgnoreCase(failed, legacy);
}

fn hex(comptime length: usize, comptime text: []const u8) [length]u8 {
    return comptime decoded: {
        var bytes: [length]u8 = undefined;
        _ = std.fmt.hexToBytes(&bytes, text) catch @compileError("invalid hex vector");
        break :decoded bytes;
    };
}

const vector_info_hash = hex(20, "aaf4c61ddcc5e8a2dabede0f3b482cd9aea9434d");

test "BEP8 announce: sha_ih vector and percent encoding match the specification" {
    const digest = sha_ih(vector_info_hash);
    try std.testing.expectEqualSlices(
        u8,
        &hex(20, "6b4f89a54e2d27ecd7e8da05b4ab8fd9d1d8b119"),
        &digest,
    );
    var output: [64]u8 = undefined;
    try std.testing.expectEqualStrings(
        "kO%89%A5N-%27%EC%D7%E8%DA%05%B4%AB%8F%D9%D1%D8%B1%19",
        try percent_encode(&digest, &output),
    );
    try std.testing.expectEqualSlices(
        u8,
        &hex(20, "b7cc54a50f7f1ab96c8b54308cace49cb20dd9ea"),
        &try response_key(vector_info_hash, &hex(2, "abcd")),
    );
    const plain_key = try response_key(vector_info_hash, null);
    try std.testing.expectEqualSlices(u8, &vector_info_hash, &plain_key);
}

test "BEP8 keystream: RC4 drop768 reserved words and announce port masking" {
    var stream: Keystream = .init(vector_info_hash);
    const reserved = reserved_words(&stream);
    try std.testing.expectEqual(@as(u32, 0xb6302931), reserved.x);
    try std.testing.expectEqual(@as(u32, 0xf7fb4eb9), reserved.y);
    try std.testing.expectEqual(@as(u8, 0x5f), stream.byte());
    try std.testing.expectEqual(@as(u16, 6881 ^ 0x5f6d), obscure_port(vector_info_hash, 6881));
    var output: [512]u8 = undefined;
    const query = try encode_announce_parameters(.{
        .info_hash = vector_info_hash,
        .port = 6881,
        .ip = "1.2.3.4",
    }, &output);
    try std.testing.expect(std.mem.startsWith(u8, query, "sha_ih=kO%89%A5N-%27"));
    try std.testing.expect(std.mem.indexOf(u8, query, "&port=17804&ip=") != null);
    try validate_query(query);
    try std.testing.expectError(
        error.PlainInfoHashForbidden,
        validate_query("info_hash=a&sha_ih=b"),
    );
    try std.testing.expectError(error.MissingObfuscatedInfoHash, validate_query("port=1"));
    var obscured: [16]u8 = undefined;
    const masked = try obscure_ip(vector_info_hash, "1.2.3.4", &obscured);
    try std.testing.expectEqual(@as(u8, '1' ^ 0x5f), masked[0]);
    try std.testing.expectError(
        error.InvalidAnnounceIp,
        obscure_ip(vector_info_hash, "", &obscured),
    );
}

const FixedStream = struct {
    bytes: []const u8,
    index: usize = 0,

    fn byte(self: *FixedStream) u8 {
        const value = self.bytes[self.index % self.bytes.len];
        self.index += 1;
        return value;
    }
};

test "BEP8 window: specification wrapping example with n=2 and i=1" {
    const pseudo = hex(12, "a496e5f9b83e835013d42226");
    var peers = hex(18, "d048c1561ae1d151ad0f37f180d506081ae1");
    var full: FixedStream = .{ .bytes = &pseudo };
    xor_window(&full, 12, 0, &peers);
    try std.testing.expectEqualSlices(u8, &hex(18, "74de24afa2df5201bedb15d72443e3f1a2df"), &peers);
    var first = hex(12, "74de24afa2df5201bedb15d7");
    var first_stream: FixedStream = .{ .bytes = &pseudo };
    xor_window(&first_stream, 12, 0, &first);
    try std.testing.expectEqualSlices(u8, &hex(12, "d048c1561ae1d151ad0f37f1"), &first);
    var second = hex(12, "5201bedb15d72443e3f1a2df");
    var second_stream: FixedStream = .{ .bytes = &pseudo };
    xor_window(&second_stream, 12, 6, &second);
    try std.testing.expectEqualSlices(u8, &hex(12, "d151ad0f37f180d506081ae1"), &second);
}

test "BEP8 response: tracker masking round trips through client decoding" {
    const plain = hex(18, "d048c1561ae1d151ad0f37f180d506081ae1");
    var peers = plain;
    const masked = try encode_peers(.{
        .info_hash = vector_info_hash,
        .iv = "abcd",
        .start_pair = 1,
        .pairs = 2,
    }, .ip4, &peers);
    var source: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&source);
    try writer.print("d1:ii{d}e2:iv4:abcd1:ni{d}e5:peers18:", .{ masked.i, masked.n });
    try writer.writeAll(&peers);
    try writer.writeAll("e");
    var nodes: [16]bencode.Node = undefined;
    const fields = try parse_fields(writer.buffered(), &nodes);
    var received: [18]u8 = fields.peers.?[0..18].*;
    try decode_peers(.{
        .info_hash = vector_info_hash,
        .iv = fields.iv,
        .i = fields.i,
        .n = fields.n,
    }, .ip4, &received);
    try std.testing.expectEqualSlices(u8, &plain, &received);
    var whole = plain;
    var stream: Keystream = .init(vector_info_hash);
    _ = reserved_words(&stream);
    stream.apply(&whole);
    try decode_peers(.{ .info_hash = vector_info_hash }, .ip4, &whole);
    try std.testing.expectEqualSlices(u8, &plain, &whole);
}

test "BEP8 response: hostile windows and compact lengths fail explicitly" {
    var peers: [18]u8 = @splat(0);
    const cases = .{
        .{ Response{ .info_hash = vector_info_hash, .i = 1 }, error.InvalidObfuscationWindow },
        .{
            Response{ .info_hash = vector_info_hash, .i = -1, .n = 1 },
            error.InvalidObfuscationWindow,
        },
        .{
            Response{ .info_hash = vector_info_hash, .i = 0, .n = 0xf7fb4eb9 },
            error.InvalidObfuscationWindow,
        },
        .{
            Response{ .info_hash = vector_info_hash, .i = 0, .n = 0xffffffff },
            error.InvalidObfuscationWindow,
        },
    };
    inline for (cases) |case| {
        try std.testing.expectError(case[1], decode_peers(case[0], .ip4, &peers));
    }
    try std.testing.expectError(
        error.InvalidCompactPeers,
        decode_peers(.{ .info_hash = vector_info_hash }, .ip6, peers[0..12]),
    );
    const long: [iv_bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(
        error.InvalidObfuscationVector,
        decode_peers(.{ .info_hash = vector_info_hash, .iv = &long }, .ip4, &peers),
    );
    var nodes: [16]bencode.Node = undefined;
    try std.testing.expectError(error.InvalidTrackerResponse, parse_fields("d1:i1:xe", &nodes));
}

test "BEP8 metainfo: obfuscate-announce-list tiers and legacy deferral" {
    const source = "d23:obfuscate-announce-listll19:http://a.test:80/ane" ++
        "l15:udp://b.test:1/eee";
    var nodes: [16]bencode.Node = undefined;
    var urls: [4][]const u8 = undefined;
    var tiers: [4]u8 = undefined;
    const trackers = try parse_trackers(source, &nodes, &urls, &tiers);
    try std.testing.expectEqual(@as(usize, 2), trackers.urls.len);
    try std.testing.expectEqualStrings("udp://b.test:1/", trackers.urls[1]);
    try std.testing.expectEqual(@as(u8, 1), trackers.tiers[1]);
    try std.testing.expect(defer_legacy("http://a.test:80/an", "http://A.test:80/announce"));
    try std.testing.expect(!defer_legacy("http://a.test:80/an", "http://a.test:81/an"));
    const empty = try parse_trackers("de", &nodes, &urls, &tiers);
    try std.testing.expectEqual(@as(usize, 0), empty.urls.len);
    try std.testing.expectError(
        error.InvalidTrackerUrl,
        parse_trackers("d23:obfuscate-announce-listll3:abceee", &nodes, &urls, &tiers),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        parse_trackers(source, &nodes, urls[0..1], tiers[0..1]),
    );
}
