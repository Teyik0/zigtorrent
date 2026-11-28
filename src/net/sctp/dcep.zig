const std = @import("std");
const packet = @import("packet.zig");

pub const ppid: u32 = 50;
pub const label_bytes_max = 1024;
pub const protocol_bytes_max = 256;
pub const message_bytes_max = 12 + label_bytes_max + protocol_bytes_max;
pub const ChannelType = enum(u8) {
    reliable = 0,
    reliable_unordered = 0x80,
    retransmit = 1,
    retransmit_unordered = 0x81,
    timed = 2,
    timed_unordered = 0x82,
};
pub const Open = struct {
    channel_type: ChannelType,
    priority: u16,
    reliability_parameter: u32,
    label: []const u8,
    protocol: []const u8,
};
pub const Message = union(enum) { open: Open, ack };

pub fn decode(bytes: []const u8) !Message {
    if (bytes.len == 0) return error.DcepTruncated;
    if (bytes[0] == 2) {
        if (bytes.len != 1) return error.DcepInvalidLength;
        return .ack;
    }
    if (bytes[0] != 3) return error.DcepUnsupportedMessage;
    if (bytes.len < 12) return error.DcepTruncated;
    if (bytes.len > message_bytes_max) return error.DcepMessageTooLarge;
    const channel_type = std.enums.fromInt(ChannelType, bytes[1]) orelse
        return error.DcepUnsupportedChannel;
    const label_len = std.mem.readInt(u16, bytes[8..10], .big);
    const protocol_len = std.mem.readInt(u16, bytes[10..12], .big);
    if (label_len > label_bytes_max or protocol_len > protocol_bytes_max)
        return error.DcepMessageTooLarge;
    const protocol_start = 12 + @as(usize, label_len);
    if (bytes.len != protocol_start + protocol_len) return error.DcepInvalidLength;
    const label = bytes[12..protocol_start];
    const protocol = bytes[protocol_start..];
    try check_text(label, protocol);
    const reliability_parameter = std.mem.readInt(u32, bytes[4..8], .big);
    return .{ .open = .{
        .channel_type = channel_type,
        .priority = std.mem.readInt(u16, bytes[2..4], .big),
        .reliability_parameter = if (reliable(channel_type)) 0 else reliability_parameter,
        .label = label,
        .protocol = protocol,
    } };
}

pub fn encode_open(value: Open, output: []u8) ![]const u8 {
    if (value.label.len > label_bytes_max or value.protocol.len > protocol_bytes_max)
        return error.DcepMessageTooLarge;
    if (reliable(value.channel_type) and value.reliability_parameter != 0)
        return error.DcepInvalidReliability;
    try check_text(value.label, value.protocol);
    const length = 12 + value.label.len + value.protocol.len;
    if (output.len < length) return error.BufferTooSmall;
    if (packet.overlap(output[0..length], value.label) or
        packet.overlap(output[0..length], value.protocol)) return error.DcepAliasedBuffer;
    output[0] = 3;
    output[1] = @backingInt(value.channel_type);
    std.mem.writeInt(u16, output[2..4], value.priority, .big);
    std.mem.writeInt(u32, output[4..8], value.reliability_parameter, .big);
    std.mem.writeInt(u16, output[8..10], @intCast(value.label.len), .big);
    std.mem.writeInt(u16, output[10..12], @intCast(value.protocol.len), .big);
    @memcpy(output[12..][0..value.label.len], value.label);
    @memcpy(output[12 + value.label.len .. length], value.protocol);
    return output[0..length];
}

pub fn encode_ack(output: []u8) ![]const u8 {
    if (output.len < 1) return error.BufferTooSmall;
    output[0] = 2;
    return output[0..1];
}

fn reliable(channel_type: ChannelType) bool {
    return channel_type == .reliable or channel_type == .reliable_unordered;
}

fn check_text(label: []const u8, protocol: []const u8) !void {
    if (!std.unicode.utf8ValidateSlice(label) or !std.unicode.utf8ValidateSlice(protocol))
        return error.DcepInvalidUtf8;
}

test "DCEP: independent ordered reliable OPEN and ACK have exact bytes and borrowed UTF8" {
    const bytes = @embedFile("testing/dcep-open.bin");
    const value = (try decode(bytes)).open;
    try std.testing.expectEqual(ChannelType.reliable, value.channel_type);
    try std.testing.expectEqual(@as(u16, 256), value.priority);
    try std.testing.expectEqual(@as(u32, 0), value.reliability_parameter);
    try std.testing.expectEqualStrings("webtorrent", value.label);
    try std.testing.expectEqual(bytes.ptr + 12, value.label.ptr);
    var output: [64]u8 = undefined;
    try std.testing.expectEqualSlices(u8, bytes, try encode_open(value, &output));
    try std.testing.expectEqualSlices(u8, "\x02", try encode_ack(&output));
    try std.testing.expectEqual(std.meta.Tag(Message).ack, std.meta.activeTag(try decode("\x02")));
    const unicode = try encode_open(.{
        .channel_type = .reliable,
        .priority = 0,
        .reliability_parameter = 0,
        .label = "caf\xc3\xa9",
        .protocol = "\xe6\xbc\xa2",
    }, &output);
    try std.testing.expectEqualStrings("caf\xc3\xa9", (try decode(unicode)).open.label);
}

test "DCEP: all channel kinds decode reliability correctly without promising transport support" {
    var output: [64]u8 = undefined;
    const kinds = [_]ChannelType{
        .reliable,
        .reliable_unordered,
        .retransmit,
        .retransmit_unordered,
        .timed,
        .timed_unordered,
    };
    for (kinds) |kind| {
        const bytes = try encode_open(.{
            .channel_type = kind,
            .priority = 65535,
            .reliability_parameter = if (reliable(kind)) 0 else 0xffffffff,
            .label = "",
            .protocol = "",
        }, &output);
        std.mem.writeInt(u32, output[4..8], 99, .big);
        const decoded = (try decode(bytes)).open;
        try std.testing.expectEqual(kind, decoded.channel_type);
        try std.testing.expectEqual(
            @as(u32, if (reliable(kind)) 0 else 99),
            decoded.reliability_parameter,
        );
    }
}

test "DCEP: truncation trailing bytes unsupported values and invalid UTF8 reject" {
    const bytes = @embedFile("testing/dcep-open.bin");
    for (0..bytes.len) |length| {
        if (decode(bytes[0..length])) |_| return error.TestUnexpectedResult else |_| {}
    }
    var changed: [64]u8 = undefined;
    @memcpy(changed[0..bytes.len], bytes);
    changed[1] = 0xff;
    try std.testing.expectError(error.DcepUnsupportedChannel, decode(changed[0..bytes.len]));
    changed[1] = 0;
    changed[12] = 0xff;
    try std.testing.expectError(error.DcepInvalidUtf8, decode(changed[0..bytes.len]));
    try std.testing.expectError(error.DcepInvalidLength, decode("\x02\x00"));
    try std.testing.expectError(error.DcepUnsupportedMessage, decode("\x01"));
    try std.testing.expectError(error.DcepInvalidLength, decode(changed[0 .. bytes.len + 1]));
    std.mem.writeInt(u16, changed[8..10], label_bytes_max + 1, .big);
    try std.testing.expectError(error.DcepMessageTooLarge, decode(changed[0..bytes.len]));
}

test "DCEP: resource exhaustion output capacity and aliased text fail without mutation" {
    var output: [message_bytes_max + 1]u8 = @splat(0xaa);
    var value: Open = .{
        .channel_type = .reliable,
        .priority = 256,
        .reliability_parameter = 1,
        .label = "",
        .protocol = "",
    };
    try std.testing.expectError(error.DcepInvalidReliability, encode_open(value, &output));
    value.reliability_parameter = 0;
    value.label = output[0..1];
    output[0] = 'a';
    try std.testing.expectError(error.DcepAliasedBuffer, encode_open(value, &output));
    try std.testing.expectEqual(@as(u8, 'a'), output[0]);
    value.label = "label";
    try std.testing.expectError(error.BufferTooSmall, encode_open(value, output[0..12]));
    try std.testing.expectError(error.BufferTooSmall, encode_ack(output[0..0]));
    value.label = output[0 .. label_bytes_max + 1];
    try std.testing.expectError(error.DcepMessageTooLarge, encode_open(value, &output));
}

test "DCEP: bounded hostile messages and UTF8 fuzz" {
    try std.testing.fuzz({}, fuzz_message, .{});
}

fn fuzz_message(_: void, smith: *std.testing.Smith) !void {
    var bytes: [message_bytes_max + 1]u8 = undefined;
    var source = bytes[0..smith.index(bytes.len + 1)];
    for (source) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        const fixture = @embedFile("testing/dcep-open.bin");
        source = bytes[0..fixture.len];
        @memcpy(source, fixture);
        source[smith.index(source.len)] ^= smith.value(u8);
    }
    const message = decode(source) catch return;
    if (message == .open) {
        const opened = message.open;
        try std.testing.expect(opened.label.len <= label_bytes_max);
        try std.testing.expect(opened.protocol.len <= protocol_bytes_max);
        var output: [message_bytes_max]u8 = undefined;
        const encoded = try encode_open(opened, &output);
        const again = (try decode(encoded)).open;
        try std.testing.expectEqualStrings(opened.label, again.label);
        try std.testing.expectEqualStrings(opened.protocol, again.protocol);
    }
}
