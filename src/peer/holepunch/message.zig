const std = @import("std");
const bencode = @import("../../bencode.zig");
const address_policy = @import("../../net/utp/address.zig");

pub const Endpoint = std.Io.net.IpAddress;
pub const extension_name = "ut_holepunch";
pub const extended_message_id: u8 = 20;
pub const pex_flag_utp: u8 = 0x04;
pub const pex_flag_holepunch: u8 = 0x08;
pub const payload_bytes_max: usize = 24;
pub const frame_bytes_max: usize = payload_bytes_max + 6;
pub const handshake_bytes_max: usize = 4096;

pub const Kind = enum(u8) { rendezvous = 0, connect = 1, failed = 2 };
pub const ErrorCode = enum(u32) {
    no_such_peer = 1,
    not_connected = 2,
    no_support = 3,
    no_self = 4,
};

pub const Message = struct {
    kind: Kind,
    endpoint: Endpoint,
    code: u32 = 0,

    pub fn error_code(self: Message) ?ErrorCode {
        if (self.kind != .failed) return null;
        return switch (self.code) {
            1 => .no_such_peer,
            2 => .not_connected,
            3 => .no_support,
            4 => .no_self,
            else => null,
        };
    }
};

pub fn decode(bytes: []const u8) !Message {
    if (bytes.len < 2) return error.TruncatedMessage;
    if (bytes[0] > 2) return error.UnknownMessageType;
    if (bytes[1] > 1) return error.UnknownAddressType;
    const address_len: usize = if (bytes[1] == 0) 4 else 16;
    const base = 2 + address_len + 2;
    const kind: Kind = @fromBackingInt(bytes[0]);
    if (bytes.len != base and bytes.len != base + 4) return error.InvalidLength;
    if (kind == .failed and bytes.len != base + 4) return error.InvalidLength;
    const code = if (bytes.len == base + 4)
        std.mem.readInt(u32, bytes[base..][0..4], .big)
    else
        0;
    if (kind == .failed and (code == 0 or code > 4)) return error.InvalidCode;
    if (kind != .failed and code != 0) return error.InvalidCode;
    const port = std.mem.readInt(u16, bytes[2 + address_len ..][0..2], .big);
    const endpoint: Endpoint = if (address_len == 4)
        .{ .ip4 = .{ .bytes = bytes[2..6].*, .port = port } }
    else
        .{ .ip6 = .{ .bytes = bytes[2..18].*, .port = port } };
    try address_policy.validate_peer(endpoint);
    return .{ .kind = kind, .endpoint = endpoint, .code = code };
}

pub fn encode(message: Message, output: []u8) ![]const u8 {
    try address_policy.validate_peer(message.endpoint);
    if (message.kind == .failed and (message.code == 0 or message.code > 4))
        return error.InvalidCode;
    if (message.kind != .failed and message.code != 0) return error.InvalidCode;
    const address_len: usize = if (message.endpoint == .ip4) 4 else 16;
    const len = address_len + 8;
    if (output.len < len) return error.BufferTooSmall;
    output[0] = @backingInt(message.kind);
    output[1] = if (address_len == 4) 0 else 1;
    switch (message.endpoint) {
        .ip4 => |address| @memcpy(output[2..6], &address.bytes),
        .ip6 => |address| @memcpy(output[2..18], &address.bytes),
    }
    const port = message.endpoint.getPort();
    std.mem.writeInt(u16, output[2 + address_len ..][0..2], port, .big);
    std.mem.writeInt(u32, output[4 + address_len ..][0..4], message.code, .big);
    return output[0..len];
}

pub const Frame = struct { extension_id: u8, message: Message };

pub fn decode_frame(bytes: []const u8, local_id: u8) !Frame {
    if (local_id == 0) return error.DisabledExtension;
    if (bytes.len < 6) return error.TruncatedFrame;
    if (std.mem.readInt(u32, bytes[0..4], .big) != bytes.len - 4)
        return error.InvalidFrameLength;
    if (bytes[4] != extended_message_id or bytes[5] != local_id)
        return error.InvalidExtensionId;
    return .{ .extension_id = bytes[5], .message = try decode(bytes[6..]) };
}

pub fn encode_frame(frame: Frame, output: []u8) ![]const u8 {
    if (frame.extension_id == 0) return error.DisabledExtension;
    if (output.len < 6) return error.BufferTooSmall;
    const payload = try encode(frame.message, output[6..]);
    std.mem.writeInt(u32, output[0..4], @intCast(payload.len + 2), .big);
    output[4] = extended_message_id;
    output[5] = frame.extension_id;
    return output[0 .. payload.len + 6];
}

pub fn parse_handshake_id(source: []const u8, nodes: []bencode.Node) !?u8 {
    if (source.len > handshake_bytes_max) return error.HandshakeTooLarge;
    const tree = try bencode.parse_with_buffer(source, nodes, bencode.peer_message_options);
    const root = tree.root() orelse return error.InvalidFieldType;
    if (root.data != .dict) return error.InvalidFieldType;
    const mapping_index = tree.get(tree.root_index, "m") orelse return null;
    const mapping = tree.get_node(mapping_index) orelse return error.InvalidFieldType;
    if (mapping.data != .dict) return error.InvalidFieldType;
    const index = tree.get(mapping_index, extension_name) orelse return null;
    const node = tree.get_node(index) orelse return error.InvalidFieldType;
    if (node.data != .integer) return error.InvalidFieldType;
    const value = node.data.integer;
    if (value < 0 or value > 255) return error.InvalidExtensionId;
    return @intCast(value);
}

pub fn is_local(endpoint: Endpoint) bool {
    return switch (endpoint) {
        .ip4 => |value| value.bytes[0] == 10 or value.bytes[0] == 127 or
            (value.bytes[0] == 172 and value.bytes[1] & 0xf0 == 16) or
            (value.bytes[0] == 192 and value.bytes[1] == 168) or
            (value.bytes[0] == 169 and value.bytes[1] == 254),
        .ip6 => |value| is_local_ip6(value.bytes),
    };
}

fn is_local_ip6(bytes: [16]u8) bool {
    const loopback = std.mem.allEqual(u8, bytes[0..15], 0) and bytes[15] == 1;
    const link_local = bytes[0] == 0xfe and bytes[1] & 0xc0 == 0x80;
    const site_local = bytes[0] == 0xfe and bytes[1] & 0xc0 == 0xc0;
    const unique_local = bytes[0] & 0xfe == 0xfc;
    return loopback or link_local or site_local or unique_local;
}

const testing = std.testing;

test "BEP55 vectors: IPv4 rendezvous connect and error byte layouts" {
    const target = try Endpoint.parseLiteral("192.0.2.2:6882");
    var output: [payload_bytes_max]u8 = undefined;
    const rendezvous = try encode(.{ .kind = .rendezvous, .endpoint = target }, &output);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 192, 0, 2, 2, 0x1a, 0xe2, 0, 0, 0, 0 }, rendezvous);
    var connect_output: [payload_bytes_max]u8 = undefined;
    const connect = try encode(.{ .kind = .connect, .endpoint = target }, &connect_output);
    try testing.expectEqualSlices(u8, &.{ 1, 0, 192, 0, 2, 2, 0x1a, 0xe2, 0, 0, 0, 0 }, connect);
    const failure = try encode(.{ .kind = .failed, .endpoint = target, .code = 2 }, &output);
    try testing.expectEqualSlices(u8, &.{ 2, 0, 192, 0, 2, 2, 0x1a, 0xe2, 0, 0, 0, 2 }, failure);
    const decoded = try decode(failure);
    try testing.expectEqual(ErrorCode.not_connected, decoded.error_code().?);
    try testing.expectEqual(@as(?ErrorCode, null), (try decode(connect)).error_code());
}

test "BEP55 vectors: IPv6 layouts carry sixteen address bytes and every error code" {
    const target = try Endpoint.parseLiteral("[2001:db8::7]:51413");
    var output: [payload_bytes_max]u8 = undefined;
    const expected_address = [_]u8{ 0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7 };
    for ([_]ErrorCode{ .no_such_peer, .not_connected, .no_support, .no_self }) |code| {
        const message: Message = .{
            .kind = .failed,
            .endpoint = target,
            .code = @backingInt(code),
        };
        const bytes = try encode(message, &output);
        try testing.expectEqual(@as(usize, 24), bytes.len);
        try testing.expectEqualSlices(u8, &.{ 2, 1 }, bytes[0..2]);
        try testing.expectEqualSlices(u8, &expected_address, bytes[2..18]);
        try testing.expectEqualSlices(u8, &.{ 0xc8, 0xd5 }, bytes[18..20]);
        try testing.expectEqual(@backingInt(code), std.mem.readInt(u32, bytes[20..24], .big));
        try testing.expectEqual(code, (try decode(bytes)).error_code().?);
    }
    const rendezvous = try encode(.{ .kind = .rendezvous, .endpoint = target }, &output);
    const expected: Message = .{ .kind = .rendezvous, .endpoint = target };
    try testing.expectEqualDeep(expected, try decode(rendezvous));
}

test "BEP55 decode accepts libtorrent short form and rejects hostile payloads" {
    const short = [_]u8{ 1, 0, 192, 0, 2, 1, 0x1a, 0xe1 };
    try testing.expectEqual(Kind.connect, (try decode(&short)).kind);
    var failed_short = short;
    failed_short[0] = 2;
    try testing.expectError(error.InvalidLength, decode(&failed_short));
    try testing.expectError(error.TruncatedMessage, decode(&.{1}));
    try testing.expectError(error.UnknownMessageType, decode(&.{ 3, 0, 1, 2, 3, 4, 0, 1 }));
    try testing.expectError(error.UnknownAddressType, decode(&.{ 0, 2, 1, 2, 3, 4, 0, 1 }));
    try testing.expectError(error.InvalidPort, decode(&.{ 0, 0, 192, 0, 2, 1, 0, 0 }));
    try testing.expectError(error.UnsupportedPeerAddress, decode(&.{ 0, 0, 0, 0, 0, 0, 0, 1 }));
    try testing.expectError(error.InvalidCode, decode(&.{ 2, 0, 192, 0, 2, 1, 0, 1, 0, 0, 0, 5 }));
    try testing.expectError(error.InvalidCode, decode(&.{ 2, 0, 192, 0, 2, 1, 0, 1, 0, 0, 0, 0 }));
    try testing.expectError(error.InvalidCode, decode(&.{ 0, 0, 192, 0, 2, 1, 0, 1, 0, 0, 0, 1 }));
    try testing.expectError(error.InvalidLength, decode(&.{ 0, 0, 192, 0, 2, 1, 0, 1, 0 }));
    try testing.expectError(error.InvalidLength, decode(&.{ 0, 1, 192, 0, 2, 1, 0, 1 }));
    const endpoint = try Endpoint.parseLiteral("192.0.2.1:1");
    var output: [payload_bytes_max]u8 = undefined;
    const bad: Message = .{ .kind = .failed, .endpoint = endpoint, .code = 9 };
    try testing.expectError(error.InvalidCode, encode(bad, &output));
    try testing.expectError(error.BufferTooSmall, encode(.{
        .kind = .connect,
        .endpoint = endpoint,
    }, output[0..11]));
}

test "extended framing rejects wrong direction zero ID and every truncation" {
    var bytes: [frame_bytes_max + 1]u8 = undefined;
    const frame: Frame = .{
        .extension_id = 9,
        .message = .{
            .kind = .rendezvous,
            .endpoint = try Endpoint.parseLiteral("192.0.2.2:6882"),
        },
    };
    const encoded = try encode_frame(frame, &bytes);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 14, 20, 9 }, encoded[0..6]);
    try testing.expectEqualDeep(frame, try decode_frame(encoded, 9));
    try testing.expectError(error.InvalidExtensionId, decode_frame(encoded, 4));
    try testing.expectError(error.DisabledExtension, decode_frame(encoded, 0));
    try testing.expectError(error.InvalidFrameLength, decode_frame(bytes[0 .. encoded.len + 1], 9));
    for (0..encoded.len) |len| {
        if (decode_frame(encoded[0..len], 9)) |_| return error.AcceptedTruncation else |_| {}
    }
}

test "extension handshake exposes ut_holepunch identifier and rejects invalid values" {
    var nodes: [32]bencode.Node = undefined;
    const handshake = "d1:md12:ut_holepunchi4e11:ut_metadatai2e6:ut_pexi1eee";
    try testing.expectEqual(@as(?u8, 4), try parse_handshake_id(handshake, &nodes));
    const disabled = "d1:md12:ut_holepunchi0eee";
    try testing.expectEqual(@as(?u8, 0), try parse_handshake_id(disabled, &nodes));
    try testing.expectEqual(@as(?u8, null), try parse_handshake_id("d1:md6:ut_pexi1eee", &nodes));
    try testing.expectEqual(@as(?u8, null), try parse_handshake_id("d1:pi1ee", &nodes));
    try testing.expectError(
        error.InvalidExtensionId,
        parse_handshake_id("d1:md12:ut_holepunchi256eee", &nodes),
    );
    try testing.expectError(
        error.InvalidFieldType,
        parse_handshake_id("d1:md12:ut_holepunch1:xee", &nodes),
    );
    try testing.expectError(error.InvalidFieldType, parse_handshake_id("d1:mi1ee", &nodes));
    try testing.expectError(error.InvalidFieldType, parse_handshake_id("le", &nodes));
}

test "extension handshake with unsorted keys still exposes ut_holepunch" {
    var nodes: [32]bencode.Node = undefined;
    const handshake = "d1:pi6881e1:md6:ut_pexi1e12:ut_holepunchi4eee";
    try testing.expectEqual(@as(?u8, 4), try parse_handshake_id(handshake, &nodes));
}

test "local address classification matches libtorrent bridging rule" {
    for ([_][]const u8{
        "10.1.2.3:1",    "127.0.0.1:1", "172.16.0.1:1", "172.31.9.9:1", "192.168.1.1:1",
        "169.254.1.1:1", "[::1]:1",     "[fd00::1]:1",  "[fe80::1]:1",
    }) |text| try testing.expect(is_local(try Endpoint.parseLiteral(text)));
    for ([_][]const u8{
        "8.8.8.8:1", "172.32.0.1:1", "192.0.2.1:1", "[2001:db8::1]:1",
    }) |text| try testing.expect(!is_local(try Endpoint.parseLiteral(text)));
}
