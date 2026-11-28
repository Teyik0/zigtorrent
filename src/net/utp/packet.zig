const std = @import("std");

pub const packet_bytes_max = 1500;
pub const header_bytes = 20;
pub const extensions_max = 32;
pub const sack_bytes_max = 255;
pub const Kind = enum(u4) { data = 0, fin = 1, state = 2, reset = 3, syn = 4 };
pub const PacketType = Kind;
pub const Packet = struct {
    kind: Kind,
    connection_id: u16,
    timestamp_us: u32,
    timestamp_difference_us: u32,
    window_size: u32,
    seq_nr: u16,
    ack_nr: u16,
    payload: []const u8 = &.{},
    sack: []const u8 = &.{},
};
pub const Error = error{
    PacketTooLarge,
    TruncatedPacket,
    UnsupportedVersion,
    InvalidPacketType,
    TooManyExtensions,
    InvalidSackLength,
    DuplicateSack,
    InvalidPayload,
    BufferTooSmall,
};

pub fn decode(bytes: []const u8) Error!Packet {
    if (bytes.len > packet_bytes_max) return error.PacketTooLarge;
    if (bytes.len < header_bytes) return error.TruncatedPacket;
    if (bytes[0] & 0x0f != 1) return error.UnsupportedVersion;
    const kind_value = bytes[0] >> 4;
    if (kind_value > 4) return error.InvalidPacketType;
    var packet: Packet = .{
        .kind = @fromBackingInt(@intCast(kind_value)),
        .connection_id = std.mem.readInt(u16, bytes[2..4], .big),
        .timestamp_us = std.mem.readInt(u32, bytes[4..8], .big),
        .timestamp_difference_us = std.mem.readInt(u32, bytes[8..12], .big),
        .window_size = std.mem.readInt(u32, bytes[12..16], .big),
        .seq_nr = std.mem.readInt(u16, bytes[16..18], .big),
        .ack_nr = std.mem.readInt(u16, bytes[18..20], .big),
    };
    var extension = bytes[1];
    var offset: usize = header_bytes;
    var count: usize = 0;
    while (extension != 0) {
        if (count == extensions_max) return error.TooManyExtensions;
        count += 1;
        if (bytes.len - offset < 2) return error.TruncatedPacket;
        const next = bytes[offset];
        const length: usize = bytes[offset + 1];
        offset += 2;
        if (length > bytes.len - offset) return error.TruncatedPacket;
        if (extension == 1) {
            if (packet.sack.len != 0) return error.DuplicateSack;
            try validate_sack(length);
            packet.sack = bytes[offset..][0..length];
        }
        offset += length;
        extension = next;
    }
    packet.payload = bytes[offset..];
    try validate_payload(packet);
    return packet;
}

pub fn encode(packet: Packet, output: []u8) Error![]const u8 {
    try validate_payload(packet);
    if (packet.sack.len != 0) try validate_sack(packet.sack.len);
    const extension_bytes: usize = if (packet.sack.len == 0) 0 else 2 + packet.sack.len;
    const overhead = header_bytes + extension_bytes;
    if (packet.payload.len > packet_bytes_max - overhead) return error.PacketTooLarge;
    const length = overhead + packet.payload.len;
    if (output.len < length) return error.BufferTooSmall;
    var sack_copy: [sack_bytes_max]u8 = undefined;
    @memcpy(sack_copy[0..packet.sack.len], packet.sack);
    @memmove(output[overhead..][0..packet.payload.len], packet.payload);
    output[0] = (@as(u8, @backingInt(packet.kind)) << 4) | 1;
    output[1] = @intFromBool(packet.sack.len != 0);
    std.mem.writeInt(u16, output[2..4], packet.connection_id, .big);
    std.mem.writeInt(u32, output[4..8], packet.timestamp_us, .big);
    std.mem.writeInt(u32, output[8..12], packet.timestamp_difference_us, .big);
    std.mem.writeInt(u32, output[12..16], packet.window_size, .big);
    std.mem.writeInt(u16, output[16..18], packet.seq_nr, .big);
    std.mem.writeInt(u16, output[18..20], packet.ack_nr, .big);
    if (packet.sack.len != 0) {
        output[20] = 0;
        output[21] = @intCast(packet.sack.len);
        @memcpy(output[22..][0..packet.sack.len], sack_copy[0..packet.sack.len]);
    }
    return output[0..length];
}

fn validate_sack(length: usize) Error!void {
    if (length == 0 or length > sack_bytes_max)
        return error.InvalidSackLength;
}

fn validate_payload(packet: Packet) Error!void {
    switch (packet.kind) {
        .data => if (packet.payload.len == 0) return error.InvalidPayload,
        .fin => {},
        .state, .reset, .syn => if (packet.payload.len != 0) return error.InvalidPayload,
    }
}

const test_packet: Packet = .{
    .kind = .data,
    .connection_id = 0x1234,
    .timestamp_us = 0x89abcdef,
    .timestamp_difference_us = 0x01020304,
    .window_size = 0x10203040,
    .seq_nr = 0xffff,
    .ack_nr = 0,
    .payload = "abc",
};

test "uTP packet: exact network order golden and borrowed binary payload" {
    var output: [packet_bytes_max]u8 = undefined;
    const encoded = try encode(test_packet, &output);
    const golden = "\x01\x00\x12\x34\x89\xab\xcd\xef\x01\x02\x03\x04" ++
        "\x10\x20\x30\x40\xff\xff\x00\x00abc";
    try std.testing.expectEqualSlices(u8, golden, encoded);
    const parsed = try decode(encoded);
    try std.testing.expectEqualDeep(test_packet, parsed);
    try std.testing.expectEqual(@intFromPtr(output[20..].ptr), @intFromPtr(parsed.payload.ptr));
    output[20] = 0xff;
    try std.testing.expectEqual(@as(u8, 0xff), parsed.payload[0]);
}

test "uTP packet: all packet types preserve sequence extremes and FIN payload" {
    var packet = test_packet;
    var output: [packet_bytes_max]u8 = undefined;
    inline for (std.meta.tags(Kind)) |kind| {
        packet.kind = kind;
        packet.payload = if (kind == .data or kind == .fin) "\x00\xff" else "";
        try std.testing.expectEqualDeep(packet, try decode(try encode(packet, &output)));
    }
    packet.kind = .fin;
    packet.payload = "";
    try std.testing.expectEqualDeep(packet, try decode(try encode(packet, &output)));
}

test "uTP packet: SACK bytes retain wire bit order and skip unknown extension chains" {
    var packet = test_packet;
    packet.sack = "\x01\x80\x00\xff";
    var output: [packet_bytes_max]u8 = undefined;
    const encoded = try encode(packet, &output);
    try std.testing.expectEqualSlices(u8, "\x00\x04\x01\x80\x00\xff", encoded[20..26]);
    const parsed = try decode(encoded);
    try std.testing.expectEqualDeep(packet, parsed);
    try std.testing.expectEqual(@intFromPtr(output[22..].ptr), @intFromPtr(parsed.sack.ptr));
    var chain: [64]u8 = undefined;
    @memcpy(chain[0..20], encoded[0..20]);
    chain[1] = 99;
    @memcpy(chain[20..23], "\x01\x01x");
    @memcpy(chain[23..31], "\x7f\x04\x01\x80\x00\xff\x00\x00");
    @memcpy(chain[31..34], "abc");
    try std.testing.expectEqualDeep(packet, try decode(chain[0..34]));
}

test "uTP packet: truncated malformed identities payload and SACK fail explicitly" {
    var output: [packet_bytes_max]u8 = undefined;
    const valid = try encode(test_packet, &output);
    for (0..20) |length| {
        try std.testing.expectError(error.TruncatedPacket, decode(valid[0..length]));
    }
    output[0] = 0x02;
    try std.testing.expectError(error.UnsupportedVersion, decode(valid));
    output[0] = 0x51;
    try std.testing.expectError(error.InvalidPacketType, decode(valid));
    output[0] = 0x21;
    try std.testing.expectError(error.InvalidPayload, decode(valid));
    output[0] = 0x01;
    try std.testing.expectError(error.InvalidPayload, decode(valid[0..20]));
    output[1] = 1;
    try std.testing.expectError(error.TruncatedPacket, decode(valid[0..20]));
    @memcpy(output[20..22], "\x00\x04");
    try std.testing.expectError(error.TruncatedPacket, decode(output[0..25]));
    output[21] = 0;
    try std.testing.expectError(error.InvalidSackLength, decode(output[0..22]));
    @memcpy(output[20..32], "\x01\x04aaaa\x00\x04bbbb");
    try std.testing.expectError(error.DuplicateSack, decode(output[0..32]));
}

fn fuzz_packet(_: void, smith: *std.testing.Smith) !void {
    var source: [packet_bytes_max + 1]u8 = undefined;
    const bytes = if (smith.value(bool)) source[0..smith.slice(&source)] else blk: {
        var generated = test_packet;
        generated.kind = @fromBackingInt(@intCast(smith.index(5)));
        generated.connection_id = smith.value(u16);
        generated.timestamp_us = smith.value(u32);
        generated.timestamp_difference_us = smith.value(u32);
        generated.window_size = smith.value(u32);
        generated.seq_nr = smith.value(u16);
        generated.ack_nr = smith.value(u16);
        generated.payload = if (generated.kind == .data or generated.kind == .fin) "a" else "";
        generated.sack = if (smith.value(bool)) "\x01\x80\x00\xff" else "";
        const encoded = try encode(generated, &source);
        if (smith.value(bool)) source[smith.index(encoded.len)] = smith.value(u8);
        break :blk encoded;
    };
    const packet = decode(bytes) catch return;
    var output: [packet_bytes_max]u8 = undefined;
    const encoded = try encode(packet, &output);
    try std.testing.expectEqualDeep(packet, try decode(encoded));
    try std.testing.expect(packet.payload.len <= packet_bytes_max - header_bytes);
    try std.testing.expect(packet.sack.len <= sack_bytes_max);
}

test "uTP packet: bounded hostile packets roundtrip fuzz" {
    try std.testing.fuzz({}, fuzz_packet, .{});
}

test "uTP packet: extension work maximum permits exactly thirty two headers" {
    var output: [packet_bytes_max]u8 = undefined;
    var packet = test_packet;
    packet.kind = .state;
    packet.payload = "";
    _ = try encode(packet, &output);
    output[1] = 127;
    for (0..extensions_max) |index| {
        output[20 + index * 2] = if (index + 1 == extensions_max) 0 else 127;
        output[21 + index * 2] = 0;
    }
    try std.testing.expectEqualDeep(packet, try decode(output[0 .. 20 + extensions_max * 2]));
    output[20 + (extensions_max - 1) * 2] = 127;
    @memcpy(output[20 + extensions_max * 2 ..][0..2], "\x00\x00");
    try std.testing.expectError(
        error.TooManyExtensions,
        decode(output[0 .. 20 + (extensions_max + 1) * 2]),
    );
}

test "uTP packet: capacities are checked before output mutation and maximum SACK roundtrips" {
    var packet = test_packet;
    const sack: [sack_bytes_max]u8 = @splat(0xff);
    const payload: [packet_bytes_max]u8 = @splat(0x55);
    var output: [packet_bytes_max + 1]u8 = @splat(0x5a);
    try std.testing.expectError(error.BufferTooSmall, encode(packet, output[0..20]));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0x5a));
    packet.payload = &payload;
    try std.testing.expectError(error.PacketTooLarge, encode(packet, &output));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0x5a));
    try std.testing.expectError(error.PacketTooLarge, decode(&output));
    packet.sack = &sack;
    packet.payload = payload[0 .. packet_bytes_max - header_bytes - 2 - sack_bytes_max];
    const encoded = try encode(packet, &output);
    try std.testing.expectEqual(@as(usize, packet_bytes_max), encoded.len);
    try std.testing.expectEqualDeep(packet, try decode(encoded));
}

test "uTP packet: in place normalization preserves borrowed SACK and overlapping payload" {
    var packet = test_packet;
    packet.sack = "\x01\x80\x00\xff";
    var output: [packet_bytes_max]u8 = undefined;
    const encoded = try encode(packet, &output);
    const borrowed = try decode(encoded);
    try std.testing.expectEqualDeep(packet, try decode(try encode(borrowed, &output)));
    var overlapping = packet;
    @memcpy(output[0..7], "payload");
    overlapping.payload = output[0..7];
    try std.testing.expectEqualStrings(
        "payload",
        (try decode(try encode(overlapping, &output))).payload,
    );
}

test "uTP packet: native compact SACK lengths remain bounded and zero copy" {
    const sack: [sack_bytes_max]u8 = @splat(0xa5);
    var packet = test_packet;
    packet.kind = .state;
    packet.payload = "";
    var output: [packet_bytes_max]u8 = undefined;
    for (1..sack_bytes_max + 1) |length| {
        packet.sack = sack[0..length];
        const encoded = try encode(packet, &output);
        const decoded = try decode(encoded);
        try std.testing.expectEqualDeep(packet, decoded);
        try std.testing.expectEqual(@intFromPtr(output[22..].ptr), @intFromPtr(decoded.sack.ptr));
    }
    const oversized: [sack_bytes_max + 1]u8 = @splat(0);
    packet.sack = &oversized;
    try std.testing.expectError(error.InvalidSackLength, encode(packet, &output));
}
