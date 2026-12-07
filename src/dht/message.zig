const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");

pub const packet_bytes_max = 4096;
pub const token_bytes_max = 256;
pub const Contact = struct { id: [20]u8, address: Io.net.IpAddress };
pub const Buffers = struct { contacts: []Contact, peers: []Io.net.IpAddress };
pub const Envelope = struct { tree: bencode.Tree, transaction: []const u8 };
pub const Success = struct {
    id: [20]u8,
    token: []const u8,
    contacts: []const Contact,
    peers: []const Io.net.IpAddress,
};
pub const Failure = struct { code: u16, message: []const u8 };
pub const Response = union(enum) { success: Success, failure: Failure };
pub const Query = struct {
    id: [20]u8,
    info_hash: [20]u8,
    transaction: [4]u8,
    ipv6: bool,
};

pub fn encode_query(options: Query, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&options.id);
    try writer.writeAll("9:info_hash20:");
    try writer.writeAll(&options.info_hash);
    try writer.writeAll("4:wantl2:");
    try writer.writeAll(if (options.ipv6) "n6" else "n4");
    try writer.writeAll("ee1:q9:get_peers2:roi1e1:t4:");
    try writer.writeAll(&options.transaction);
    try writer.writeAll("1:y1:qe");
    return output[0..writer.end];
}

pub const Announce = struct {
    id: [20]u8,
    info_hash: [20]u8,
    port: u16,
    token: []const u8,
    transaction: [4]u8,
};
pub const AnnounceResponse = union(enum) { success: [20]u8, failure: Failure };

pub fn encode_announce(options: Announce, output: []u8) ![]const u8 {
    if (options.port == 0) return error.InvalidPort;
    if (options.token.len > token_bytes_max) return error.DhtTokenTooLarge;
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&options.id);
    try writer.writeAll("9:info_hash20:");
    try writer.writeAll(&options.info_hash);
    try writer.print("4:porti{d}e5:token{d}:", .{ options.port, options.token.len });
    try writer.writeAll(options.token);
    try writer.writeAll("e1:q13:announce_peer2:roi1e1:t4:");
    try writer.writeAll(&options.transaction);
    try writer.writeAll("1:y1:qe");
    return output[0..writer.end];
}

pub fn decode_announce(parsed: Envelope) !AnnounceResponse {
    const tree = parsed.tree;
    const kind = try string(tree, tree.root_index, "y");
    if (std.mem.eql(u8, kind, "e")) return .{ .failure = try failure(tree) };
    if (!std.mem.eql(u8, kind, "r")) return error.UnexpectedDhtMessage;
    const index = tree.get(tree.root_index, "r") orelse return error.InvalidDhtResponse;
    const node = tree.get_node(index) orelse return error.InvalidDhtResponse;
    if (node.data != .dict) return error.InvalidDhtResponse;
    const id = try string(tree, index, "id");
    if (id.len != 20) return error.InvalidDhtNodeId;
    return .{ .success = id[0..20].* };
}

pub fn envelope(source: []const u8, nodes: []bencode.Node) !Envelope {
    if (source.len > packet_bytes_max) return error.DhtPacketTooLarge;
    const tree = try bencode.parse_with_buffer(source, nodes, .{ .key_order = .unordered });
    const root = tree.root() orelse return error.InvalidDhtResponse;
    if (root.data != .dict) return error.InvalidDhtResponse;
    const transaction = try string(tree, tree.root_index, "t");
    if (transaction.len == 0 or transaction.len > 8) return error.InvalidDhtTransaction;
    return .{ .tree = tree, .transaction = transaction };
}

pub fn decode(parsed: Envelope, buffers: Buffers) !Response {
    const tree = parsed.tree;
    const kind = try string(tree, tree.root_index, "y");
    if (std.mem.eql(u8, kind, "e")) return .{ .failure = try failure(tree) };
    if (!std.mem.eql(u8, kind, "r")) return error.UnexpectedDhtMessage;
    const index = tree.get(tree.root_index, "r") orelse return error.InvalidDhtResponse;
    const node = tree.get_node(index) orelse return error.InvalidDhtResponse;
    if (node.data != .dict) return error.InvalidDhtResponse;
    const id = try string(tree, index, "id");
    if (id.len != 20) return error.InvalidDhtNodeId;
    const token = try string(tree, index, "token");
    if (token.len > token_bytes_max) return error.DhtTokenTooLarge;
    var contacts_len: usize = 0;
    var has_contacts = false;
    for ([_][]const u8{ "nodes", "nodes6" }, 0..) |key, family| {
        if (tree.get(index, key) == null) continue;
        has_contacts = true;
        contacts_len += try contacts(
            try string(tree, index, key),
            family == 1,
            buffers.contacts[contacts_len..],
        );
    }
    const values = tree.get(index, "values");
    if (!has_contacts and values == null) return error.InvalidDhtResponse;
    const peers_len = if (values) |value| try peers(tree, value, buffers.peers) else 0;
    return .{ .success = .{
        .id = id[0..20].*,
        .token = token,
        .contacts = buffers.contacts[0..contacts_len],
        .peers = buffers.peers[0..peers_len],
    } };
}

fn string(tree: bencode.Tree, index: bencode.NodeIndex, key: []const u8) ![]const u8 {
    const child = tree.get(index, key) orelse return error.InvalidDhtResponse;
    const node = tree.get_node(child) orelse return error.InvalidDhtResponse;
    if (node.data != .string) return error.InvalidDhtResponse;
    return tree.bytes(node.data.string) orelse return error.InvalidDhtResponse;
}

pub fn failure(tree: bencode.Tree) !Failure {
    const index = tree.get(tree.root_index, "e") orelse return error.InvalidDhtResponse;
    const list = tree.get_node(index) orelse return error.InvalidDhtResponse;
    if (list.data != .list or list.child_count != 2) return error.InvalidDhtResponse;
    const code = tree.get_node(list.first_child) orelse return error.InvalidDhtResponse;
    if (code.data != .integer or code.data.integer < 0 or code.data.integer > 65535) {
        return error.InvalidDhtResponse;
    }
    const text = tree.get_node(code.next_sibling) orelse return error.InvalidDhtResponse;
    if (text.data != .string) return error.InvalidDhtResponse;
    return .{
        .code = @intCast(code.data.integer),
        .message = tree.bytes(text.data.string) orelse return error.InvalidDhtResponse,
    };
}

pub fn contacts(source: []const u8, ipv6: bool, output: []Contact) !usize {
    const stride: usize = if (ipv6) 38 else 26;
    if (source.len % stride != 0) return error.InvalidDhtContacts;
    const count = source.len / stride;
    if (count > output.len) return error.TooManyDhtNodes;
    for (output[0..count], 0..) |*contact, index| {
        const bytes = source[index * stride ..][0..stride];
        contact.* = .{ .id = bytes[0..20].*, .address = try compact(bytes[20..]) };
    }
    return count;
}

fn peers(tree: bencode.Tree, index: bencode.NodeIndex, output: []Io.net.IpAddress) !usize {
    const list = tree.get_node(index) orelse return error.InvalidDhtResponse;
    if (list.data != .list) return error.InvalidDhtPeers;
    const count = @min(list.child_count, output.len);
    var current = list.first_child;
    for (output[0..count]) |*address| {
        const node = tree.get_node(current) orelse return error.InvalidDhtPeers;
        if (node.data != .string) return error.InvalidDhtPeers;
        address.* = try compact(tree.bytes(node.data.string) orelse return error.InvalidDhtPeers);
        current = node.next_sibling;
    }
    return count;
}

pub fn compact(bytes: []const u8) !Io.net.IpAddress {
    const address: Io.net.IpAddress = switch (bytes.len) {
        6 => .{ .ip4 = .{
            .bytes = bytes[0..4].*,
            .port = std.mem.readInt(u16, bytes[4..6], .big),
        } },
        18 => .{ .ip6 = .{
            .bytes = bytes[0..16].*,
            .port = std.mem.readInt(u16, bytes[16..18], .big),
        } },
        else => return error.InvalidDhtAddress,
    };
    try validate_address(address);
    return address;
}

pub fn validate_address(address: Io.net.IpAddress) !void {
    if (address.getPort() == 0) return error.InvalidPort;
    switch (address) {
        .ip4 => |value| {
            if (value.bytes[0] == 0 or
                std.mem.allEqual(u8, &value.bytes, 255) or
                value.bytes[0] >= 224) return error.InvalidDhtAddress;
        },
        .ip6 => |value| {
            if (std.mem.allEqual(u8, &value.bytes, 0) or value.bytes[0] == 255 or
                value.interface.index != 0) return error.InvalidDhtAddress;
            if (std.mem.allEqual(u8, value.bytes[0..10], 0) and
                value.bytes[10] == 255 and value.bytes[11] == 255)
            {
                if (value.bytes[12] == 0 or value.bytes[12] >= 224) {
                    return error.InvalidDhtAddress;
                }
            }
        },
    }
}

const reply_vector = "d1:rd2:id20:abcdefghij01234567895:token8:aoeusnth" ++
    "6:valuesl6:axje.u6:idhtnmee1:t2:aa1:y1:re";

test "DHT codec: canonical readonly family query and official peer response" {
    var output: [256]u8 = undefined;
    const query = try encode_query(.{
        .id = "abcdefghijklmnopqrst".*,
        .info_hash = "01234567890123456789".*,
        .transaction = "test".*,
        .ipv6 = false,
    }, &output);
    try std.testing.expectEqualStrings(
        "d1:ad2:id20:abcdefghijklmnopqrst9:info_hash20:01234567890123456789" ++
            "4:wantl2:n4ee1:q9:get_peers2:roi1e1:t4:test1:y1:qe",
        query,
    );
    var nodes: [64]bencode.Node = undefined;
    var contacts_output: [8]Contact = undefined;
    var peers_output: [8]Io.net.IpAddress = undefined;
    const parsed = try envelope(reply_vector, &nodes);
    try std.testing.expectEqualStrings("aa", parsed.transaction);
    const response = try decode(parsed, .{
        .contacts = &contacts_output,
        .peers = &peers_output,
    });
    try std.testing.expectEqualStrings("abcdefghij0123456789", &response.success.id);
    try std.testing.expectEqualStrings("aoeusnth", response.success.token);
    try std.testing.expectEqual(@as(usize, 2), response.success.peers.len);
    try std.testing.expectEqual(@as(u16, 11893), response.success.peers[0].getPort());
    try std.testing.expectEqualSlices(u8, "axje", &response.success.peers[0].ip4.bytes);
    for (0..reply_vector.len) |length| {
        if (envelope(reply_vector[0..length], &nodes)) |_| {
            return error.TruncatedAccepted;
        } else |_| {}
    }
}

test "DHT codec: hybrid compact peers and IPv6 nodes preserve exact addresses" {
    var bytes: [18]u8 = @splat(0);
    bytes[15] = 1;
    std.mem.writeInt(u16, bytes[16..18], 4321, .big);
    const ipv6 = try compact(&bytes);
    try std.testing.expectEqual(@as(u16, 4321), ipv6.getPort());
    try std.testing.expectEqual(@as(u8, 1), ipv6.ip6.bytes[15]);
    var encoded: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&encoded);
    try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrst6:nodes638:");
    try writer.writeAll("01234567890123456789");
    try writer.writeAll(&bytes);
    try writer.writeAll("5:token0:6:valuesl6:\x7f\x00\x00\x01\x1a\xe118:");
    try writer.writeAll(&bytes);
    try writer.writeAll("ee1:t4:test1:y1:re");
    var nodes: [64]bencode.Node = undefined;
    var nodes_output: [1]Contact = undefined;
    var peers_output: [2]Io.net.IpAddress = undefined;
    const response = try decode(try envelope(writer.buffered(), &nodes), .{
        .contacts = &nodes_output,
        .peers = &peers_output,
    });
    try std.testing.expectEqual(@as(usize, 1), response.success.contacts.len);
    try std.testing.expect(response.success.contacts[0].address.eql(&ipv6));
    try std.testing.expectEqual(@as(u16, 6881), response.success.peers[0].getPort());
    try std.testing.expect(response.success.peers[1].eql(&ipv6));
    const truncated = try decode(try envelope(writer.buffered(), &nodes), .{
        .contacts = &nodes_output,
        .peers = peers_output[0..1],
    });
    try std.testing.expectEqual(@as(usize, 1), truncated.success.peers.len);
    try std.testing.expectEqual(@as(u16, 6881), truncated.success.peers[0].getPort());
    const empty = try decode(try envelope(writer.buffered(), &nodes), .{
        .contacts = &nodes_output,
        .peers = &.{},
    });
    try std.testing.expectEqual(@as(usize, 0), empty.success.peers.len);
}

test "DHT codec: malformed compact data and unsafe endpoints reject explicitly" {
    for ([_][]const u8{ "", "12345", "1234567" }) |source| {
        if (compact(source)) |_| return error.UnsafeAddressAccepted else |_| {}
    }
    const unsafe = [_][6]u8{
        .{ 0, 0, 0, 0, 0, 1 },
        .{ 127, 0, 0, 1, 0, 0 },
        .{ 224, 0, 0, 1, 0, 1 },
        .{ 255, 255, 255, 255, 0, 1 },
    };
    for (unsafe) |source| {
        if (compact(&source)) |_| return error.UnsafeAddressAccepted else |_| {}
    }
    var output: [1]Contact = undefined;
    try std.testing.expectError(error.InvalidDhtContacts, contacts("a", false, &output));
    var node: [26]u8 = @splat(1);
    try std.testing.expectError(error.TooManyDhtNodes, contacts(&node, false, &.{}));
    var parser: [64]bencode.Node = undefined;
    const response = try decode(try envelope(
        "d1:eli203e3:bade1:t2:aa1:y1:ee",
        &parser,
    ), .{ .contacts = &.{}, .peers = &.{} });
    try std.testing.expectEqual(@as(u16, 203), response.failure.code);
    try std.testing.expectEqualStrings("bad", response.failure.message);
}

test "DHT codec: bounded fuzz never returns unchecked peer or node addresses" {
    try std.testing.fuzz({}, fuzz_codec, .{});
}

fn fuzz_codec(_: void, smith: *std.testing.Smith) !void {
    var source: [512]u8 = undefined;
    const mode = smith.index(3);
    const length = if (mode == 0) smith.index(source.len + 1) else reply_vector.len;
    const bytes = source[0..length];
    if (mode == 0) {
        for (bytes) |*byte| byte.* = smith.value(u8);
    } else {
        @memcpy(bytes, reply_vector);
        if (mode == 1) bytes[smith.index(bytes.len)] = smith.value(u8);
    }
    var nodes: [256]bencode.Node = undefined;
    var contacts_output: [8]Contact = undefined;
    var peers_output: [8]Io.net.IpAddress = undefined;
    const parsed = envelope(bytes, &nodes) catch return;
    const response = decode(parsed, .{
        .contacts = &contacts_output,
        .peers = &peers_output,
    }) catch return;
    if (response == .success) {
        try std.testing.expect(response.success.contacts.len <= contacts_output.len);
        try std.testing.expect(response.success.peers.len <= peers_output.len);
        for (response.success.peers) |address| try validate_address(address);
        for (response.success.contacts) |node| try validate_address(node.address);
    }
}

test "DHT codec: token limits node IDs and payload types remain explicit" {
    var output: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrst5:nodes0:5:token257:");
    try writer.splatByteAll(0, 257);
    try writer.writeAll("e1:t4:test1:y1:re");
    var nodes: [64]bencode.Node = undefined;
    const buffers = Buffers{ .contacts = &.{}, .peers = &.{} };
    try std.testing.expectError(error.DhtTokenTooLarge, decode(
        try envelope(writer.buffered(), &nodes),
        buffers,
    ));
    try std.testing.expectError(error.InvalidDhtNodeId, decode(try envelope(
        "d1:rd2:id1:a5:nodes0:5:token0:e1:t4:test1:y1:re",
        &nodes,
    ), buffers));
    try std.testing.expectError(error.InvalidDhtResponse, decode(try envelope(
        "d1:rd2:id20:abcdefghijklmnopqrst5:nodes0:5:tokeni1ee1:t4:test1:y1:re",
        &nodes,
    ), buffers));
    var mapped: [18]u8 = @splat(0);
    mapped[10] = 255;
    mapped[11] = 255;
    mapped[12] = 224;
    mapped[17] = 1;
    try std.testing.expectError(error.InvalidDhtAddress, compact(&mapped));
}

test "DHT announce: explicit TCP port and opaque token have canonical wire format" {
    var output: [512]u8 = undefined;
    const encoded = try encode_announce(.{
        .id = "abcdefghijklmnopqrst".*,
        .info_hash = "01234567890123456789".*,
        .port = 6881,
        .token = "\x00key\xff",
        .transaction = "test".*,
    }, &output);
    try std.testing.expectEqualStrings(
        "d1:ad2:id20:abcdefghijklmnopqrst9:info_hash20:01234567890123456789" ++
            "4:porti6881e5:token5:\x00key\xffe1:q13:announce_peer2:roi1e1:t4:test1:y1:qe",
        encoded,
    );
    var nodes: [64]bencode.Node = undefined;
    const parsed = try envelope(encoded, &nodes);
    const arguments = parsed.tree.get(parsed.tree.root_index, "a").?;
    try std.testing.expect(parsed.tree.get(arguments, "implied_port") == null);
    const success = try decode_announce(try envelope(
        "d1:rd2:id20:abcdefghijklmnopqrste1:t4:test1:y1:re",
        &nodes,
    ));
    try std.testing.expectEqualStrings("abcdefghijklmnopqrst", &success.success);
    try std.testing.expectError(error.InvalidDhtNodeId, decode_announce(try envelope(
        "d1:rd2:id1:ae1:t4:test1:y1:re",
        &nodes,
    )));
    try std.testing.expectError(error.InvalidPort, encode_announce(.{
        .id = @splat(0),
        .info_hash = @splat(0),
        .port = 0,
        .token = "",
        .transaction = @splat(0),
    }, &output));
}
