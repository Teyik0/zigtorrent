const std = @import("std");

pub const handshake_bytes_len = 68;
pub const prefix_bytes_len = 48;
const protocol_name = "BitTorrent protocol";

pub fn supports_extensions(reserved: [8]u8) bool {
    return reserved[5] & 0x10 != 0;
}

pub fn supports_fast(reserved: [8]u8) bool {
    return reserved[7] & 0x04 != 0;
}

pub fn negotiates_fast(local: [8]u8, remote: [8]u8) bool {
    return supports_fast(local) and supports_fast(remote);
}

pub const Handshake = struct {
    reserved: [8]u8 = @splat(0),
    info_hash: [20]u8,
    peer_id: [20]u8,
};

pub const DecodeError = error{
    UnexpectedEof,
    InvalidProtocol,
    InfoHashMismatch,
    PeerIdMismatch,
};

pub const Expected = struct {
    info_hash: [20]u8,
    peer_id: ?[20]u8 = null,
};

pub const Decoded = struct {
    handshake: Handshake,
    consumed_bytes: usize,
};

pub const Prefix = struct {
    reserved: [8]u8,
    info_hash: [20]u8,
};

pub fn decode_prefix(source: []const u8) error{ UnexpectedEof, InvalidProtocol }!Prefix {
    if (source.len == 0) return error.UnexpectedEof;
    if (source[0] != protocol_name.len) return error.InvalidProtocol;
    const protocol_end = @min(source.len, 20);
    if (!std.mem.eql(u8, source[1..protocol_end], protocol_name[0 .. protocol_end - 1]))
        return error.InvalidProtocol;
    if (source.len < prefix_bytes_len) return error.UnexpectedEof;
    return .{ .reserved = source[20..28].*, .info_hash = source[28..48].* };
}

pub fn encode_handshake(value: Handshake, output: []u8) error{BufferTooSmall}![]const u8 {
    if (output.len < handshake_bytes_len) return error.BufferTooSmall;
    output[0] = protocol_name.len;
    @memcpy(output[1..20], protocol_name);
    @memcpy(output[20..28], &value.reserved);
    @memcpy(output[28..48], &value.info_hash);
    @memcpy(output[48..68], &value.peer_id);
    return output[0..handshake_bytes_len];
}

pub fn decode_handshake(source: []const u8, expected: Expected) DecodeError!Decoded {
    const prefix = try decode_prefix(source);
    if (source.len < handshake_bytes_len) return error.UnexpectedEof;
    if (!std.mem.eql(u8, source[28..48], &expected.info_hash)) {
        return error.InfoHashMismatch;
    }
    if (expected.peer_id) |peer_id| {
        if (!std.mem.eql(u8, source[48..68], &peer_id)) return error.PeerIdMismatch;
    }
    return .{
        .handshake = .{
            .reserved = prefix.reserved,
            .info_hash = prefix.info_hash,
            .peer_id = source[48..68].*,
        },
        .consumed_bytes = handshake_bytes_len,
    };
}

pub fn decode_handshake_either(
    source: []const u8,
    expected: Expected,
    alternate_info_hash: ?[20]u8,
) DecodeError!Decoded {
    return decode_handshake(source, expected) catch |err| {
        if (err != error.InfoHashMismatch) return err;
        const alternate = alternate_info_hash orelse return err;
        return decode_handshake(source, .{
            .info_hash = alternate,
            .peer_id = expected.peer_id,
        });
    };
}

const test_handshake = Handshake{
    .reserved = .{ 0, 0, 0, 0, 0, 0x10, 0, 1 },
    .info_hash = @splat(0x42),
    .peer_id = "-ZT0001-abcdefghijkl".*,
};

test "peer wire prefix: routing identity is available before remote peer id" {
    var source: [handshake_bytes_len]u8 = undefined;
    _ = try encode_handshake(test_handshake, &source);
    const prefix = try decode_prefix(source[0..prefix_bytes_len]);
    try std.testing.expectEqualDeep(test_handshake.reserved, prefix.reserved);
    try std.testing.expectEqualDeep(test_handshake.info_hash, prefix.info_hash);
    try std.testing.expectError(error.UnexpectedEof, decode_handshake(
        source[0..prefix_bytes_len],
        .{ .info_hash = test_handshake.info_hash },
    ));
    @memset(source[48..], 0xff);
    try std.testing.expectEqualDeep(prefix, try decode_prefix(&source));
}

test "peer wire prefix: every truncation and malformed protocol retains explicit errors" {
    var source: [handshake_bytes_len]u8 = undefined;
    _ = try encode_handshake(test_handshake, &source);
    for (0..prefix_bytes_len) |length|
        try std.testing.expectError(error.UnexpectedEof, decode_prefix(source[0..length]));
    for (0..20) |index| {
        const saved = source[index];
        source[index] ^= 0xff;
        try std.testing.expectError(error.InvalidProtocol, decode_prefix(&source));
        try std.testing.expectError(error.InvalidProtocol, decode_prefix(source[0 .. index + 1]));
        source[index] = saved;
    }
}

test "peer wire: handshake exact bytes and trailing frame" {
    var output: [handshake_bytes_len + 4]u8 = @splat(0);
    const encoded = try encode_handshake(test_handshake, &output);
    try std.testing.expectEqual(@as(usize, 68), encoded.len);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", encoded[0..20]);
    try std.testing.expectEqualSlices(u8, &test_handshake.reserved, encoded[20..28]);
    try std.testing.expectEqualSlices(u8, &test_handshake.info_hash, encoded[28..48]);
    try std.testing.expectEqualStrings("-ZT0001-abcdefghijkl", encoded[48..68]);
    const decoded = try decode_handshake(&output, .{
        .info_hash = test_handshake.info_hash,
        .peer_id = test_handshake.peer_id,
    });
    try std.testing.expectEqualDeep(test_handshake, decoded.handshake);
    try std.testing.expectEqual(@as(usize, 68), decoded.consumed_bytes);
}

test "peer wire: all truncated handshakes and output capacities" {
    var output: [handshake_bytes_len]u8 = undefined;
    _ = try encode_handshake(test_handshake, &output);
    for (0..handshake_bytes_len) |length| {
        try std.testing.expectError(error.UnexpectedEof, decode_handshake(output[0..length], .{
            .info_hash = test_handshake.info_hash,
        }));
        var short_output: [handshake_bytes_len]u8 = @splat(0xa5);
        try std.testing.expectError(
            error.BufferTooSmall,
            encode_handshake(test_handshake, short_output[0..length]),
        );
        try std.testing.expectEqual(@as(u8, 0xa5), short_output[0]);
    }
}

test "peer wire: reject protocol and identity mismatches" {
    var output: [handshake_bytes_len]u8 = undefined;
    _ = try encode_handshake(test_handshake, &output);
    const expected = Expected{ .info_hash = test_handshake.info_hash };
    output[0] = 20;
    try std.testing.expectError(error.InvalidProtocol, decode_handshake(&output, expected));
    output[0] = 19;
    output[1] = 'x';
    try std.testing.expectError(error.InvalidProtocol, decode_handshake(output[0..2], expected));
    output[1] = 'B';
    output[28] ^= 1;
    try std.testing.expectError(error.InfoHashMismatch, decode_handshake(&output, expected));
    output[28] ^= 1;
    try std.testing.expectError(error.PeerIdMismatch, decode_handshake(&output, .{
        .info_hash = test_handshake.info_hash,
        .peer_id = @splat(0),
    }));
}

test "peer wire: fuzz bounded handshake inputs" {
    try std.testing.fuzz({}, fuzz_handshake, .{});
}

fn fuzz_handshake(_: void, smith: *std.testing.Smith) !void {
    var source_buffer: [96]u8 = undefined;
    const alternate: [20]u8 = @splat(0x5a);
    const alternate_allowed = smith.value(bool);
    const source = source_buffer[0..smith.index(source_buffer.len + 1)];
    for (source) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        var hello = test_handshake;
        if (smith.value(bool)) hello.info_hash = alternate;
        _ = try encode_handshake(hello, &source_buffer);
        if (source.len != 0 and smith.value(bool)) {
            source[smith.index(source.len)] = smith.value(u8);
        }
    }
    const decoded = decode_handshake_either(source, .{
        .info_hash = test_handshake.info_hash,
    }, if (alternate_allowed) alternate else null) catch return;
    try std.testing.expect(source.len >= handshake_bytes_len);
    const selected_hash = decoded.handshake.info_hash;
    try std.testing.expect(std.mem.eql(u8, &test_handshake.info_hash, &selected_hash) or
        (alternate_allowed and std.mem.eql(u8, &alternate, &selected_hash)));
    var output: [handshake_bytes_len]u8 = undefined;
    const encoded = try encode_handshake(decoded.handshake, &output);
    try std.testing.expectEqualSlices(u8, source[0..decoded.consumed_bytes], encoded);
}

test "peer wire: extension flag is independent from other reserved bits" {
    var reserved: [8]u8 = @splat(0xff);
    try std.testing.expect(supports_extensions(reserved));
    reserved[5] &= ~@as(u8, 0x10);
    try std.testing.expect(!supports_extensions(reserved));
}

test "peer wire: fast requires both peers and the precise reserved bit" {
    var enabled: [8]u8 = @splat(0);
    enabled[7] = 0x04;
    var disabled: [8]u8 = @splat(0xff);
    disabled[7] &= ~@as(u8, 0x04);
    try std.testing.expect(negotiates_fast(enabled, enabled));
    try std.testing.expect(!negotiates_fast(enabled, disabled));
    try std.testing.expect(!negotiates_fast(disabled, enabled));
    try std.testing.expect(!negotiates_fast(disabled, disabled));
    try std.testing.expect(!supports_extensions(enabled));
}

test "peer wire: explicit alternate handshake keeps protocol peer and primary checks strict" {
    var output: [handshake_bytes_len]u8 = undefined;
    const primary: [20]u8 = @splat(1);
    const alternate: [20]u8 = @splat(2);
    const identity: [20]u8 = @splat(3);
    _ = try encode_handshake(.{ .info_hash = alternate, .peer_id = identity }, &output);
    const expected: Expected = .{ .info_hash = primary, .peer_id = identity };
    try std.testing.expectError(error.InfoHashMismatch, decode_handshake(&output, expected));
    try std.testing.expectError(
        error.InfoHashMismatch,
        decode_handshake_either(&output, expected, null),
    );
    const accepted = try decode_handshake_either(&output, expected, alternate);
    try std.testing.expectEqualSlices(u8, &alternate, &accepted.handshake.info_hash);
    try std.testing.expectError(error.PeerIdMismatch, decode_handshake_either(&output, .{
        .info_hash = primary,
        .peer_id = @splat(4),
    }, alternate));
    output[0] = 1;
    try std.testing.expectError(
        error.InvalidProtocol,
        decode_handshake_either(&output, expected, alternate),
    );
    output[0] = 19;
    for (0..output.len) |length| {
        try std.testing.expectError(
            error.UnexpectedEof,
            decode_handshake_either(output[0..length], expected, alternate),
        );
    }
    output[28] ^= 1;
    try std.testing.expectError(
        error.InfoHashMismatch,
        decode_handshake_either(&output, expected, alternate),
    );
}
