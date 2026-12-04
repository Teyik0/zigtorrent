const std = @import("std");
const bencode = @import("../bencode.zig");
const udp = @import("udp.zig");

const schedule_module = @import("schedule.zig");

pub const message_bytes_max = 1024;
pub const tracker_id_bytes_max = 256;

pub const Parsed = struct {
    response: udp.AnnounceResponse,
    retry: schedule_module.RetryHint = .unspecified,
};

pub fn parse(
    source: []const u8,
    nodes: []bencode.Node,
    peers: []udp.Peer,
) !udp.AnnounceResponse {
    return (try parse_detailed(source, nodes, peers)).response;
}

pub fn parse_detailed(
    source: []const u8,
    nodes: []bencode.Node,
    peers: []udp.Peer,
) !Parsed {
    const tree = bencode.parse_with_buffer(source, nodes, .{}) catch |err| {
        if (err == error.BufferTooSmall) return error.HttpResponseTooLarge;
        return error.HttpInvalidResponse;
    };
    const root = tree.root() orelse return error.HttpInvalidResponse;
    if (root.data != .dict) return error.HttpInvalidResponse;
    if (field(tree, tree.root_index, "failure reason")) |failure| {
        if (failure.data != .string) return error.HttpInvalidResponse;
        return .{
            .response = .{ .failure = tree.bytes(failure.data.string) orelse
                return error.HttpInvalidResponse },
            .retry = try retry_hint(tree),
        };
    }
    return .{ .response = .{ .success = try parse_success(tree, peers) } };
}

fn parse_success(tree: bencode.Tree, peers: []udp.Peer) !udp.Announce {
    const interval = field(tree, tree.root_index, "interval") orelse
        return error.HttpInvalidResponse;
    if (interval.data != .integer or interval.data.integer <= 0 or
        interval.data.integer > std.math.maxInt(u32)) return error.HttpInvalidResponse;
    var count: usize = 0;
    const ipv4 = field(tree, tree.root_index, "peers");
    const ipv6 = field(tree, tree.root_index, "peers6");
    if (ipv4 == null and ipv6 == null) return error.HttpInvalidResponse;
    if (ipv4) |value| switch (value.data) {
        .string => |span| try compact(tree.bytes(span) orelse
            return error.HttpInvalidResponse, .ipv4, peers, &count),
        .list => try dictionary(tree, value, peers, &count),
        else => return error.HttpInvalidResponse,
    };
    if (ipv6) |value| {
        if (value.data != .string) return error.HttpInvalidResponse;
        try compact(tree.bytes(value.data.string) orelse
            return error.HttpInvalidResponse, .ipv6, peers, &count);
    }
    return .{
        .interval_seconds = @intCast(interval.data.integer),
        .min_interval_seconds = try optional_count(tree, "min interval"),
        .leechers = try optional_count(tree, "incomplete"),
        .seeders = try optional_count(tree, "complete"),
        .peers = peers[0..count],
        .external_ip = try external_ip(tree),
        .warning_message = try bounded_text(tree, "warning message", message_bytes_max),
        .tracker_id = try bounded_text(tree, "tracker id", tracker_id_bytes_max),
    };
}

fn bounded_text(tree: bencode.Tree, name: []const u8, bytes_max: usize) ![]const u8 {
    const value = field(tree, tree.root_index, name) orelse return &.{};
    if (value.data != .string) return error.HttpInvalidResponse;
    const bytes = tree.bytes(value.data.string) orelse return error.HttpInvalidResponse;
    if (bytes.len > bytes_max) return error.HttpInvalidResponse;
    return bytes;
}

fn retry_hint(tree: bencode.Tree) !schedule_module.RetryHint {
    const value = field(tree, tree.root_index, "retry in") orelse return .unspecified;
    switch (value.data) {
        .integer => |minutes| {
            if (minutes < 0) return error.HttpInvalidResponse;
            return .{ .minutes = std.math.cast(u32, minutes) orelse std.math.maxInt(u32) };
        },
        .string => |span| {
            const text = tree.bytes(span) orelse return error.HttpInvalidResponse;
            if (!std.mem.eql(u8, text, "never")) return error.HttpInvalidResponse;
            return .never;
        },
        else => return error.HttpInvalidResponse,
    }
}

fn external_ip(tree: bencode.Tree) !?udp.ExternalIp {
    const value = field(tree, tree.root_index, "external ip") orelse return null;
    if (value.data != .string) return error.HttpInvalidResponse;
    const bytes = tree.bytes(value.data.string) orelse return error.HttpInvalidResponse;
    return switch (bytes.len) {
        4 => .{ .ipv4 = bytes[0..4].* },
        16 => .{ .ipv6 = bytes[0..16].* },
        else => error.HttpInvalidResponse,
    };
}

fn field(tree: bencode.Tree, parent: bencode.NodeIndex, name: []const u8) ?bencode.Node {
    return tree.get_node(tree.get(parent, name) orelse return null);
}

fn optional_count(tree: bencode.Tree, name: []const u8) !u32 {
    const value = field(tree, tree.root_index, name) orelse return 0;
    if (value.data != .integer or value.data.integer < 0 or
        value.data.integer > std.math.maxInt(u32)) return error.HttpInvalidResponse;
    return @intCast(value.data.integer);
}

fn compact(bytes: []const u8, family: udp.Family, peers: []udp.Peer, count: *usize) !void {
    const size: usize = if (family == .ipv4) 6 else 18;
    if (bytes.len % size != 0) return error.HttpInvalidResponse;
    if (bytes.len / size > peers.len - count.*) return error.HttpResponseTooLarge;
    var offset: usize = 0;
    while (offset < bytes.len) : (offset += size) {
        const port = std.mem.readInt(u16, bytes[offset + size - 2 ..][0..2], .big);
        if (port == 0) continue;
        peers[count.*] = if (family == .ipv4)
            .{ .ipv4 = .{ .address = bytes[offset..][0..4].*, .port = port } }
        else
            .{ .ipv6 = .{ .address = bytes[offset..][0..16].*, .port = port } };
        count.* += 1;
    }
}

fn dictionary(tree: bencode.Tree, list: bencode.Node, peers: []udp.Peer, count: *usize) !void {
    if (list.child_count > peers.len - count.*) return error.HttpResponseTooLarge;
    var current = list.first_child;
    for (0..list.child_count) |_| {
        const node = tree.get_node(current) orelse return error.HttpInvalidResponse;
        if (node.data != .dict) return error.HttpInvalidResponse;
        const ip = field(tree, current, "ip") orelse return error.HttpInvalidResponse;
        const port = field(tree, current, "port") orelse return error.HttpInvalidResponse;
        if (ip.data != .string or port.data != .integer or port.data.integer < 0 or
            port.data.integer > 65535) return error.HttpInvalidResponse;
        current = node.next_sibling;
        if (port.data.integer == 0) continue;
        const host = tree.bytes(ip.data.string) orelse return error.HttpInvalidResponse;
        const address = std.Io.net.IpAddress.parseIp4(host, @intCast(port.data.integer)) catch
            std.Io.net.IpAddress.parseIp6(host, @intCast(port.data.integer)) catch
            return error.HttpInvalidResponse;
        peers[count.*] = switch (address) {
            .ip4 => |value| .{ .ipv4 = .{ .address = value.bytes, .port = value.port } },
            .ip6 => |value| .{ .ipv6 = .{ .address = value.bytes, .port = value.port } },
        };
        count.* += 1;
    }
}

test "HTTP response: peers with port zero are skipped and the others are kept" {
    var nodes: [32]bencode.Node = undefined;
    var peers: [4]udp.Peer = undefined;
    const compacted = try parse("d8:intervali60e5:peers12:\x0a\x00\x00\x09\x00\x00" ++
        "\x7f\x00\x00\x01\x1a\xe1e", &nodes, &peers);
    try std.testing.expectEqual(@as(usize, 1), compacted.success.peers.len);
    try std.testing.expectEqual(@as(u16, 6881), compacted.success.peers[0].ipv4.port);
    const listed = try parse("d8:intervali1e5:peersl" ++
        "d2:ip8:10.0.0.94:porti0ee" ++
        "d2:ip9:127.0.0.14:porti80ee" ++
        "ee", &nodes, &peers);
    try std.testing.expectEqual(@as(usize, 1), listed.success.peers.len);
    try std.testing.expectEqual(@as(u16, 80), listed.success.peers[0].ipv4.port);
}

test "HTTP response: compact IPv4 IPv6 dictionary and borrowed failure" {
    var nodes: [32]bencode.Node = undefined;
    var peers: [4]udp.Peer = undefined;
    const response = try parse("d8:intervali60e5:peers6:\x7f\x00\x00\x01\x1a\xe1" ++
        "6:peers618:\x00\x00\x00\x00\x00\x00\x00\x00" ++
        "\x00\x00\x00\x00\x00\x00\x00\x01\x1a\xe1e", &nodes, &peers);
    try std.testing.expectEqual(@as(usize, 2), response.success.peers.len);
    try std.testing.expect(response.success.peers[1] == .ipv6);
    const listed = try parse("d8:intervali1e5:peersld2:ip9:127.0.0.14:porti80eeee", &nodes, &peers);
    try std.testing.expectEqual(@as(usize, 1), listed.success.peers.len);
    const failure = "d14:failure reason3:bade";
    try std.testing.expectEqualStrings("bad", (try parse(failure, &nodes, &peers)).failure);
}

test "HTTP response: invalid fields peers capacities and truncation reject" {
    var nodes: [32]bencode.Node = undefined;
    var peers: [1]udp.Peer = undefined;
    for ([_][]const u8{
        "de",
        "le",
        "d8:intervali0e5:peers0:e",
        "d8:intervali4294967296e5:peers0:e",
        "d8:intervali1e5:peers1:xe",
        "d8:intervali1e6:peers61:xe",
        "d14:failure reasoni1ee",
    }) |source| {
        if (parse(source, &nodes, &peers)) |_| return error.TestUnexpectedResult else |_| {}
    }
    try std.testing.expectError(error.HttpResponseTooLarge, parse(
        "d8:intervali1e5:peers6:\x7f\x00\x00\x01\x00\x50e",
        &nodes,
        peers[0..0],
    ));
}

test "HTTP response: warning message and tracker id are borrowed and bounded" {
    var nodes: [32]bencode.Node = undefined;
    var peers: [2]udp.Peer = undefined;
    const response = try parse("d8:intervali60e5:peers0:10:tracker id3:abc" ++
        "15:warning message4:slowe", &nodes, &peers);
    try std.testing.expectEqualStrings("slow", response.success.warning_message);
    try std.testing.expectEqualStrings("abc", response.success.tracker_id);
    const plain = try parse("d8:intervali60e5:peers0:e", &nodes, &peers);
    try std.testing.expectEqual(@as(usize, 0), plain.success.warning_message.len);
    try std.testing.expectEqual(@as(usize, 0), plain.success.tracker_id.len);
    try std.testing.expectError(
        error.HttpInvalidResponse,
        parse("d8:intervali60e5:peers0:10:tracker idi1ee", &nodes, &peers),
    );
    var long: [tracker_id_bytes_max + 64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&long);
    try writer.print("d8:intervali60e5:peers0:10:tracker id{d}:", .{tracker_id_bytes_max + 1});
    try writer.splatByteAll('x', tracker_id_bytes_max + 1);
    try writer.writeByte('e');
    try std.testing.expectError(
        error.HttpInvalidResponse,
        parse(writer.buffered(), &nodes, &peers),
    );
}

test "HTTP response: BEP 31 retry in hints accept minutes or never and reject others" {
    var nodes: [16]bencode.Node = undefined;
    var peers: [1]udp.Peer = undefined;
    const minutes = try parse_detailed("d14:failure reason3:bad8:retry ini30ee", &nodes, &peers);
    try std.testing.expectEqualStrings("bad", minutes.response.failure);
    try std.testing.expectEqual(@as(u32, 30), minutes.retry.minutes);
    const never = try parse_detailed("d14:failure reason3:bad8:retry in5:nevere", &nodes, &peers);
    try std.testing.expect(never.retry == .never);
    const plain = try parse_detailed("d14:failure reason3:bade", &nodes, &peers);
    try std.testing.expect(plain.retry == .unspecified);
    const huge = try parse_detailed(
        "d14:failure reason3:bad8:retry ini9223372036854775807ee",
        &nodes,
        &peers,
    );
    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), huge.retry.minutes);
    for ([_][]const u8{
        "d14:failure reason3:bad8:retry ini-1ee",
        "d14:failure reason3:bad8:retry in4:soone",
        "d14:failure reason3:bad8:retry inleee",
    }) |source| {
        try std.testing.expectError(error.HttpInvalidResponse, parse_detailed(
            source,
            &nodes,
            &peers,
        ));
    }
}

test "HTTP response: BEP 24 external ip exposes IPv4 and IPv6 and rejects other lengths" {
    var nodes: [16]bencode.Node = undefined;
    var peers: [1]udp.Peer = undefined;
    const ipv4_source = "d11:external ip4:\xc0\x00\x02\x018:intervali60e5:peers0:e";
    const ipv4 = try parse(ipv4_source, &nodes, &peers);
    try std.testing.expectEqualDeep(
        udp.ExternalIp{ .ipv4 = .{ 192, 0, 2, 1 } },
        ipv4.success.external_ip.?,
    );
    const ipv6_bytes = "\x20\x01\x0d\xb8\x00\x00\x00\x00" ++
        "\x00\x00\x00\x00\x00\x00\x00\x01";
    const ipv6_source = "d11:external ip16:" ++ ipv6_bytes ++ "8:intervali60e5:peers0:e";
    const ipv6 = try parse(ipv6_source, &nodes, &peers);
    try std.testing.expectEqualSlices(u8, ipv6_bytes, &ipv6.success.external_ip.?.ipv6);
    const absent = try parse("d8:intervali60e5:peers0:e", &nodes, &peers);
    try std.testing.expect(absent.success.external_ip == null);
    for ([_][]const u8{
        "d11:external ip3:abc8:intervali60e5:peers0:e",
        "d11:external ip0:8:intervali60e5:peers0:e",
        "d11:external ipi1e8:intervali60e5:peers0:e",
    }) |source| {
        try std.testing.expectError(error.HttpInvalidResponse, parse(source, &nodes, &peers));
    }
}

test "HTTP response: invalid minimum intervals are rejected" {
    var nodes: [16]bencode.Node = undefined;
    var peers: [1]udp.Peer = undefined;
    for ([_][]const u8{ "i-1e", "i4294967296e", "1:x", "le" }) |hint| {
        var bytes: [128]u8 = undefined;
        const template = "d8:intervali1e12:min interval{s}5:peers0:e";
        const source = try std.fmt.bufPrint(&bytes, template, .{hint});
        try std.testing.expectError(error.HttpInvalidResponse, parse(source, &nodes, &peers));
    }
}

test "HTTP response: minimum hints preserve raw intervals and bound regular scheduling" {
    var nodes: [16]bencode.Node = undefined;
    var peers: [1]udp.Peer = undefined;
    for ([_]u32{ 0, 1, 120, std.math.maxInt(u32) }) |minimum| {
        var bytes: [128]u8 = undefined;
        const template = "d8:intervali60e12:min intervali{d}e5:peers0:e";
        const source = try std.fmt.bufPrint(&bytes, template, .{minimum});
        const value = (try parse(source, &nodes, &peers)).success;
        try std.testing.expectEqual(@as(u32, 60), value.interval_seconds);
        try std.testing.expectEqual(minimum, value.min_interval_seconds);
        var schedule: @import("schedule.zig").Schedule = .{};
        try schedule.succeeded(100, value.regular_interval_seconds());
        try std.testing.expectEqual(100 + @as(i64, @max(60, minimum)) * 1000, schedule.next_ms);
        schedule.request(101);
        try std.testing.expectEqual(@as(i64, 1100), schedule.next_ms);
    }
}

test "HTTP response: bounded hostile bencode fuzz exposes only bounded peers" {
    try std.testing.fuzz({}, fuzz_response, .{});
}

fn fuzz_response(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    var length = smith.index(bytes.len + 1);
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        var encoded: std.Io.Writer = .fixed(&bytes);
        const payload_bytes = smith.index(128);
        try encoded.print("d8:intervali{d}e5:peers{d}:", .{
            smith.value(u32), payload_bytes,
        });
        for (0..payload_bytes) |_| try encoded.writeByte(smith.value(u8));
        try encoded.writeByte('e');
        length = encoded.end;
    }
    var nodes: [64]bencode.Node = undefined;
    var peers: [8]udp.Peer = undefined;
    const parsed = parse(bytes[0..length], &nodes, &peers) catch return;
    if (parsed == .success) {
        try std.testing.expect(parsed.success.peers.len <= peers.len);
        try std.testing.expect(parsed.success.interval_seconds > 0);
        for (parsed.success.peers) |peer| switch (peer) {
            inline else => |value| try std.testing.expect(value.port > 0),
        };
    }
}
