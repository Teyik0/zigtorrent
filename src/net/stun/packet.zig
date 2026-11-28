const std = @import("std");
const Hmac = std.crypto.auth.hmac.HmacSha1;
const Crc = std.hash.crc.@"CRC-32/ISO-HDLC";

pub const datagram_bytes_max = 2048;
pub const attributes_max = 32;
pub const key_bytes_max = 256;
pub const header_bytes = 20;
pub const cookie: u32 = 0x2112a442;
pub const integrity_kind: u16 = 0x0008;
pub const integrity_sha256_kind: u16 = 0x001c;
pub const fingerprint_kind: u16 = 0x8028;
pub const xor_address_kind: u16 = 0x0020;
pub const Method = enum(u12) {
    binding = 1,
    allocate = 3,
    refresh = 4,
    send = 6,
    data = 7,
    create_permission = 8,
    channel_bind = 9,
};
pub const Class = enum(u2) { request, indication, success, failure };
pub const Header = struct { class: Class, transaction: [12]u8 };
pub const Attribute = struct { kind: u16, start: u32, end: u32 };
pub const Input = struct { kind: u16, value: []const u8 };
pub const Authentication = struct {
    key: ?[]const u8 = null,
    integrity_required: bool = true,
    fingerprint_required: bool = true,
};
pub const Encoding = struct {
    header: Header,
    attributes: []const Input,
    key: ?[]const u8 = null,
    fingerprint: bool = true,
};

pub const Message = struct {
    bytes: []const u8,
    header: Header,
    attributes: []const Attribute,

    pub fn value(self: Message, attribute: Attribute) []const u8 {
        return self.bytes[attribute.start..attribute.end];
    }

    pub fn verify(self: Message, options: Authentication) !Checked {
        if (options.key) |key| if (key.len > key_bytes_max) return error.StunKeyTooLong;
        var integrity: ?usize = null;
        var fingerprint: ?usize = null;
        for (self.attributes, 0..) |attribute, index| {
            if (attribute.kind == integrity_sha256_kind) return error.StunUnsupportedIntegrity;
            if (attribute.kind == integrity_kind) {
                if (integrity != null) return error.StunDuplicateIntegrity;
                if (attribute.end - attribute.start != 20) return error.StunInvalidIntegrity;
                integrity = index;
            }
            if (attribute.kind == fingerprint_kind) {
                if (fingerprint != null or index + 1 != self.attributes.len)
                    return error.StunInvalidFingerprint;
                if (attribute.end - attribute.start != 4) return error.StunInvalidFingerprint;
                const expected = fingerprint_tag(self.bytes[0 .. attribute.start - 4]);
                if (std.mem.readInt(u32, self.value(attribute)[0..4], .big) != expected)
                    return error.StunInvalidFingerprint;
                fingerprint = index;
            }
        }
        if (options.fingerprint_required and fingerprint == null)
            return error.StunMissingFingerprint;
        if (options.integrity_required and integrity == null) return error.StunMissingIntegrity;
        if (integrity) |index| {
            const key = options.key orelse return error.StunMissingKey;
            const attribute = self.attributes[index];
            const tag = integrity_tag(self.bytes, attribute.start - 4, key);
            if (!std.crypto.timing_safe.eql([20]u8, tag, self.value(attribute)[0..20].*))
                return error.StunInvalidIntegrity;
        }
        return .{
            .message = self,
            .attributes = self.attributes[0 .. integrity orelse fingerprint orelse
                self.attributes.len],
            .integrity_verified = integrity != null,
        };
    }
};

pub const Checked = struct {
    message: Message,
    attributes: []const Attribute,
    integrity_verified: bool,

    pub fn find(self: Checked, kind: u16) ?[]const u8 {
        for (self.attributes) |attribute| {
            if (attribute.kind == kind) return self.message.value(attribute);
        }
        return null;
    }
};

pub fn parse(bytes: []const u8, attributes: []Attribute) !Message {
    return parse_method(bytes, attributes, .binding);
}

pub fn parse_method(bytes: []const u8, attributes: []Attribute, expected: Method) !Message {
    if (bytes.len > datagram_bytes_max) return error.StunDatagramTooLarge;
    if (bytes.len < header_bytes) return error.StunTruncated;
    const message_type = std.mem.readInt(u16, bytes[0..2], .big);
    if (message_type & 0xc000 != 0) return error.StunInvalidType;
    if (message_type & ~@as(u16, 0x0110) != method_bits(expected))
        return error.StunUnsupportedMethod;
    if (std.mem.readInt(u32, bytes[4..8], .big) != cookie) return error.StunInvalidCookie;
    const length = std.mem.readInt(u16, bytes[2..4], .big);
    if (length % 4 != 0) return error.StunInvalidLength;
    if (@as(usize, length) + header_bytes != bytes.len) return error.StunInvalidLength;
    var offset: usize = header_bytes;
    var count: usize = 0;
    while (offset < bytes.len) {
        if (count == attributes_max or count == attributes.len) return error.StunAttributesFull;
        if (bytes.len - offset < 4) return error.StunTruncated;
        const size = std.mem.readInt(u16, bytes[offset + 2 ..][0..2], .big);
        const padded_size = (@as(usize, size) + 3) & ~@as(usize, 3);
        if (padded_size > bytes.len - offset - 4) return error.StunTruncated;
        attributes[count] = .{
            .kind = std.mem.readInt(u16, bytes[offset..][0..2], .big),
            .start = @intCast(offset + 4),
            .end = @intCast(offset + 4 + size),
        };
        offset += 4 + padded_size;
        count += 1;
    }
    const class: u2 = @intCast(((message_type & 0x10) >> 4) | ((message_type & 0x100) >> 7));
    return .{
        .bytes = bytes,
        .header = .{ .class = @fromBackingInt(@intCast(class)), .transaction = bytes[8..20].* },
        .attributes = attributes[0..count],
    };
}

pub fn encode(options: Encoding, output: []u8) ![]const u8 {
    return encode_method(options, .binding, output);
}

pub fn encode_method(options: Encoding, method: Method, output: []u8) ![]const u8 {
    const length = try encoded_length(options);
    if (output.len < length) return error.BufferTooSmall;
    for (options.attributes) |attribute|
        if (overlap(output[0..length], attribute.value)) return error.StunAliasedInput;
    if (options.key) |key|
        if (overlap(output[0..length], key)) return error.StunAliasedInput;
    const bytes = output[0..length];
    @memset(bytes, 0);
    const class: u16 = @backingInt(options.header.class);
    const message_type = method_bits(method) | ((class & 1) << 4) | ((class & 2) << 7);
    std.mem.writeInt(u16, bytes[0..2], message_type, .big);
    std.mem.writeInt(u16, bytes[2..4], @intCast(length - header_bytes), .big);
    std.mem.writeInt(u32, bytes[4..8], cookie, .big);
    @memcpy(bytes[8..20], &options.header.transaction);
    var offset: usize = header_bytes;
    for (options.attributes) |attribute| {
        const target = attribute_output(bytes, offset, attribute.kind, attribute.value.len);
        @memcpy(target, attribute.value);
        offset += 4 + ((attribute.value.len + 3) & ~@as(usize, 3));
    }
    if (options.key) |key| {
        const target = attribute_output(bytes, offset, integrity_kind, 20);
        @memcpy(target, &integrity_tag(bytes, offset, key));
        offset += 24;
    }
    if (options.fingerprint) {
        const tag = fingerprint_tag(bytes[0..offset]);
        const target = attribute_output(bytes, offset, fingerprint_kind, 4);
        std.mem.writeInt(u32, target[0..4], tag, .big);
    }
    return bytes;
}

pub fn message_method(bytes: []const u8) !Method {
    if (bytes.len < header_bytes) return error.StunTruncated;
    if (bytes.len > datagram_bytes_max) return error.StunDatagramTooLarge;
    const value = std.mem.readInt(u16, bytes[0..2], .big);
    if (value & 0xc000 != 0) return error.StunInvalidType;
    if (std.mem.readInt(u32, bytes[4..8], .big) != cookie) return error.StunInvalidCookie;
    const method = (value & 0xf) | ((value >> 1) & 0x70) | ((value >> 2) & 0xf80);
    return switch (method) {
        1 => .binding,
        3 => .allocate,
        4 => .refresh,
        6 => .send,
        7 => .data,
        8 => .create_permission,
        9 => .channel_bind,
        else => error.StunUnsupportedMethod,
    };
}

fn method_bits(method: Method) u16 {
    const value: u16 = @backingInt(method);
    return (value & 0xf) | ((value & 0x70) << 1) | ((value & 0xf80) << 2);
}

fn encoded_length(options: Encoding) !usize {
    const auth_count: usize = @as(usize, @intFromBool(options.key != null)) +
        @intFromBool(options.fingerprint);
    if (options.attributes.len > attributes_max - auth_count) return error.StunAttributesFull;
    if (options.key) |key| if (key.len > key_bytes_max) return error.StunKeyTooLong;
    var length: usize = header_bytes;
    for (options.attributes) |attribute| {
        if (attribute.kind == integrity_kind or attribute.kind == fingerprint_kind or
            attribute.kind == integrity_sha256_kind) return error.StunReservedAttribute;
        if (attribute.value.len > datagram_bytes_max) return error.StunDatagramTooLarge;
        length += 4 + ((attribute.value.len + 3) & ~@as(usize, 3));
        if (length > datagram_bytes_max) return error.StunDatagramTooLarge;
    }
    length += (if (options.key != null) @as(usize, 24) else 0) +
        (if (options.fingerprint) @as(usize, 8) else 0);
    if (length > datagram_bytes_max) return error.StunDatagramTooLarge;
    return length;
}

fn attribute_output(bytes: []u8, offset: usize, kind: u16, length: usize) []u8 {
    std.mem.writeInt(u16, bytes[offset..][0..2], kind, .big);
    std.mem.writeInt(u16, bytes[offset + 2 ..][0..2], @intCast(length), .big);
    return bytes[offset + 4 ..][0..length];
}

fn integrity_tag(bytes: []const u8, offset: usize, key: []const u8) [20]u8 {
    var header = bytes[0..header_bytes].*;
    std.mem.writeInt(u16, header[2..4], @intCast(offset + 24 - header_bytes), .big);
    var hmac = Hmac.init(key);
    hmac.update(&header);
    hmac.update(bytes[header_bytes..offset]);
    var tag: [20]u8 = undefined;
    hmac.final(&tag);
    return tag;
}

fn fingerprint_tag(bytes: []const u8) u32 {
    return Crc.hash(bytes) ^ 0x5354554e;
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

pub fn decode_xor_address(value: []const u8, transaction: [12]u8) !std.Io.net.IpAddress {
    if (value.len < 4) return error.StunInvalidAddress;
    const port = std.mem.readInt(u16, value[2..4], .big) ^ 0x2112;
    const length: usize = switch (value[1]) {
        1 => 4,
        2 => 16,
        else => return error.StunInvalidAddress,
    };
    if (value.len != 4 + length) return error.StunInvalidAddress;
    var mask: [16]u8 = undefined;
    std.mem.writeInt(u32, mask[0..4], cookie, .big);
    @memcpy(mask[4..16], &transaction);
    var address: [16]u8 = @splat(0);
    for (value[4..], 0..) |byte, index| address[index] = byte ^ mask[index];
    return if (length == 4)
        .{ .ip4 = .{ .bytes = address[0..4].*, .port = port } }
    else
        .{ .ip6 = .{ .bytes = address, .port = port } };
}

pub fn encode_xor_address(
    address: std.Io.net.IpAddress,
    transaction: [12]u8,
    output: []u8,
) ![]const u8 {
    const length: usize = if (address == .ip4) 8 else 20;
    if (address == .ip6 and address.ip6.interface.index != 0) return error.StunScopedAddress;
    if (output.len < length) return error.BufferTooSmall;
    const bytes = output[0..length];
    bytes[0] = 0;
    bytes[1] = if (address == .ip4) 1 else 2;
    std.mem.writeInt(u16, bytes[2..4], address.getPort() ^ 0x2112, .big);
    var mask: [16]u8 = undefined;
    std.mem.writeInt(u32, mask[0..4], cookie, .big);
    @memcpy(mask[4..16], &transaction);
    const source: []const u8 = switch (address) {
        .ip4 => |*value| &value.bytes,
        .ip6 => |*value| &value.bytes,
    };
    for (source, 0..) |byte, index| bytes[index + 4] = byte ^ mask[index];
    return bytes;
}

fn fixture(comptime hex: []const u8) [hex.len / 2]u8 {
    return comptime block: {
        var bytes: [hex.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&bytes, hex) catch @compileError("InvalidHexFixture");
        break :block bytes;
    };
}

const vector_password = "VOkJxbRl1RmTxUk/WvJxBt";
const request_vector = fixture(
    "000100582112a442b7e7a701bc34d686fa87dfae" ++
        "802200105354554e207465737420636c69656e74" ++
        "002400046e0001ff80290008932ff9b151263b36" ++
        "000600096576746a3a68367659202020" ++
        "000800149aeaa70cbfd8cb56781ef2b5b2d3f249c1b571a2" ++
        "80280004e57a3bcf",
);
const ipv4_vector = fixture(
    "0101003c2112a442b7e7a701bc34d686fa87dfae" ++
        "8022000b7465737420766563746f7220" ++
        "002000080001a147e112a643" ++
        "000800142b91f599fd9e90c38c7489f92af9ba53f06be7d7" ++
        "80280004c07d4c96",
);
const ipv6_vector = fixture(
    "010100482112a442b7e7a701bc34d686fa87dfae" ++
        "8022000b7465737420766563746f7220" ++
        "002000140002a1470113a9faa5d3f179bc25f4b5bed2b9d9" ++
        "00080014a382954e4be67bf11784c97c8292c275bfe3ed41" ++
        "80280004c8fb0b4c",
);

test "STUN packet: RFC5769 request authenticates arbitrary padding and borrowed attributes" {
    var attributes: [attributes_max]Attribute = undefined;
    const message = try parse(&request_vector, &attributes);
    const checked = try message.verify(.{ .key = vector_password });
    try std.testing.expect(checked.integrity_verified);
    try std.testing.expectEqual(Class.request, message.header.class);
    try std.testing.expectEqualStrings("evtj:h6vY", checked.find(0x0006).?);
    try std.testing.expectEqual(
        @intFromPtr(&request_vector) + 64,
        @intFromPtr(checked.find(0x0006).?.ptr),
    );
    try std.testing.expectEqual(@as(usize, 4), checked.attributes.len);
    try std.testing.expectEqual(
        @as(u32, 0x6e0001ff),
        std.mem.readInt(u32, checked.find(0x0024).?[0..4], .big),
    );
}

test "STUN packet: RFC5769 IPv4 and IPv6 responses authenticate and unmask addresses" {
    for ([_][]const u8{ &ipv4_vector, &ipv6_vector }, [_][]const u8{
        "192.0.2.1:32853", "[2001:db8:1234:5678:11:2233:4455:6677]:32853",
    }) |bytes, text| {
        var attributes: [attributes_max]Attribute = undefined;
        const message = try parse(bytes, &attributes);
        const checked = try message.verify(.{ .key = vector_password });
        const encoded = checked.find(xor_address_kind).?;
        const decoded = try decode_xor_address(encoded, message.header.transaction);
        const expected = try std.Io.net.IpAddress.parseLiteral(text);
        try std.testing.expect(decoded.eql(&expected));
        try std.testing.expectEqual(Class.success, message.header.class);
        var output: [20]u8 = undefined;
        try std.testing.expectEqualSlices(
            u8,
            encoded,
            try encode_xor_address(decoded, message.header.transaction, &output),
        );
    }
}

test "STUN packet: canonical request encoding matches independent Python HMAC and CRC" {
    const expected = fixture(
        "000100582112a442b7e7a701bc34d686fa87dfae" ++
            "802200105354554e207465737420636c69656e74" ++
            "002400046e0001ff80290008932ff9b151263b36" ++
            "000600096576746a3a68367659000000" ++
            "000800147907c2d2edbfea480e4c76d82962d5c3742af9e3" ++
            "80280004e352928d",
    );
    var bytes: [2048]u8 = undefined;
    const encoded = try encode(.{
        .header = .{ .class = .request, .transaction = request_vector[8..20].* },
        .attributes = &.{
            .{ .kind = 0x8022, .value = "STUN test client" },
            .{ .kind = 0x0024, .value = &fixture("6e0001ff") },
            .{ .kind = 0x8029, .value = &fixture("932ff9b151263b36") },
            .{ .kind = 0x0006, .value = "evtj:h6vY" },
        },
        .key = vector_password,
    }, &bytes);
    try std.testing.expectEqualSlices(u8, &expected, encoded);
}

test "STUN packet: every truncated prefix and insufficient output preserves bounds" {
    var attributes: [attributes_max]Attribute = undefined;
    for (0..request_vector.len) |length| {
        try std.testing.expectError(
            if (length < header_bytes) error.StunTruncated else error.StunInvalidLength,
            parse(request_vector[0..length], &attributes),
        );
    }
    const options: Encoding = .{
        .header = .{ .class = .request, .transaction = @splat(7) },
        .attributes = &.{.{ .kind = 0x0006, .value = "remote:local" }},
        .key = vector_password,
    };
    var output: [128]u8 = undefined;
    const length = (try encode(options, &output)).len;
    for (0..length) |capacity| {
        @memset(&output, 0xa5);
        try std.testing.expectError(error.BufferTooSmall, encode(options, output[0..capacity]));
        try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
    }
    const bytes = try encode(options, &output);
    const checked = try (try parse(bytes, &attributes)).verify(.{ .key = vector_password });
    try std.testing.expectEqualStrings("remote:local", checked.find(0x0006).?);
}

fn update_fingerprint(bytes: []u8) void {
    std.mem.writeInt(
        u32,
        bytes[bytes.len - 4 ..][0..4],
        fingerprint_tag(bytes[0 .. bytes.len - 8]),
        .big,
    );
}

test "STUN packet: corruption wrong keys missing checks and malformed authentication fail" {
    var attributes: [attributes_max]Attribute = undefined;
    var bytes = request_vector;
    const message = try parse(&bytes, &attributes);
    try std.testing.expectError(error.StunMissingKey, message.verify(.{}));
    try std.testing.expectError(error.StunInvalidIntegrity, message.verify(.{ .key = "wrong" }));
    bytes[90] ^= 1;
    try std.testing.expectError(
        error.StunInvalidFingerprint,
        message.verify(.{ .key = vector_password }),
    );
    update_fingerprint(&bytes);
    try std.testing.expectError(
        error.StunInvalidIntegrity,
        message.verify(.{ .key = vector_password }),
    );
    bytes = request_vector;
    bytes[0] |= 0x80;
    try std.testing.expectError(error.StunInvalidType, parse(&bytes, &attributes));
    bytes = request_vector;
    bytes[4] ^= 1;
    try std.testing.expectError(error.StunInvalidCookie, parse(&bytes, &attributes));
    bytes = request_vector;
    bytes[3] |= 1;
    try std.testing.expectError(error.StunInvalidLength, parse(&bytes, &attributes));
    bytes = request_vector;
    bytes[22] = 0xff;
    try std.testing.expectError(error.StunTruncated, parse(&bytes, &attributes));
    const unsigned = fixture("000100002112a442000000000000000000000000");
    const no_auth = try parse(&unsigned, &attributes);
    try std.testing.expectError(error.StunMissingFingerprint, no_auth.verify(.{}));
    try std.testing.expectError(
        error.StunMissingIntegrity,
        no_auth.verify(.{ .fingerprint_required = false }),
    );
    const checked = try no_auth.verify(.{
        .integrity_required = false,
        .fingerprint_required = false,
    });
    try std.testing.expect(!checked.integrity_verified);
}

test "STUN packet: unauthenticated trailing attributes cannot override protected values" {
    var bytes: [request_vector.len + 8]u8 = undefined;
    @memcpy(bytes[0 .. request_vector.len - 8], request_vector[0 .. request_vector.len - 8]);
    const end = request_vector.len - 8;
    @memcpy(bytes[end..][0..8], &fixture("00240004ffffffff"));
    @memcpy(bytes[end + 8 ..], request_vector[end..]);
    std.mem.writeInt(u16, bytes[2..4], bytes.len - header_bytes, .big);
    update_fingerprint(&bytes);
    var attributes: [attributes_max]Attribute = undefined;
    const checked = try (try parse(&bytes, &attributes)).verify(.{ .key = vector_password });
    try std.testing.expectEqual(
        @as(u32, 0x6e0001ff),
        std.mem.readInt(u32, checked.find(0x0024).?[0..4], .big),
    );
    try std.testing.expectEqual(@as(usize, 4), checked.attributes.len);
}

test "STUN packet: datagram attribute key and alias exhaustion reject before output writes" {
    var bytes: [datagram_bytes_max + 1]u8 = @splat(0);
    var attributes: [attributes_max]Attribute = undefined;
    try std.testing.expectError(error.StunDatagramTooLarge, parse(&bytes, &attributes));
    try std.testing.expectError(error.StunAttributesFull, parse(&request_vector, attributes[0..0]));
    var inputs: [attributes_max + 1]Input = @splat(.{ .kind = 0x8022, .value = "" });
    var options: Encoding = .{
        .header = .{ .class = .request, .transaction = @splat(0) },
        .attributes = &inputs,
        .fingerprint = false,
    };
    try std.testing.expectError(error.StunAttributesFull, encode(options, &bytes));
    options.attributes = &.{.{ .kind = 0x8022, .value = &bytes }};
    try std.testing.expectError(error.StunDatagramTooLarge, encode(options, &bytes));
    options.attributes = &.{.{ .kind = 0x8022, .value = bytes[20..24] }};
    try std.testing.expectError(error.StunAliasedInput, encode(options, &bytes));
    options.attributes = &.{};
    options.key = bytes[0 .. key_bytes_max + 1];
    try std.testing.expectError(error.StunKeyTooLong, encode(options, &bytes));
    options.key = null;
    options.attributes = &.{.{ .kind = integrity_kind, .value = "" }};
    try std.testing.expectError(error.StunReservedAttribute, encode(options, &bytes));
}

test "STUN packet: duplicate integrity fingerprint ordering and unsupported integrity fail" {
    var bytes: [request_vector.len + 24]u8 = undefined;
    const offset = request_vector.len - 8;
    @memcpy(bytes[0..offset], request_vector[0..offset]);
    @memcpy(bytes[offset..][0..24], request_vector[offset - 24 .. offset]);
    @memcpy(bytes[offset + 24 ..], request_vector[offset..]);
    std.mem.writeInt(u16, bytes[2..4], bytes.len - header_bytes, .big);
    update_fingerprint(&bytes);
    var attributes: [attributes_max]Attribute = undefined;
    try std.testing.expectError(
        error.StunDuplicateIntegrity,
        (try parse(&bytes, &attributes)).verify(.{ .key = vector_password }),
    );
    std.mem.writeInt(u16, bytes[offset..][0..2], integrity_sha256_kind, .big);
    try std.testing.expectError(
        error.StunUnsupportedIntegrity,
        (try parse(&bytes, &attributes)).verify(.{ .key = vector_password }),
    );
    std.mem.writeInt(u16, bytes[offset..][0..2], fingerprint_kind, .big);
    try std.testing.expectError(
        error.StunInvalidFingerprint,
        (try parse(&bytes, &attributes)).verify(.{ .key = vector_password }),
    );
    const invalid = fixture(
        "0001000c2112a442000000000000000000000000000800008028000400000000",
    );
    try std.testing.expectError(
        error.StunInvalidIntegrity,
        (try parse(&invalid, &attributes)).verify(.{ .key = vector_password }),
    );
}

test "STUN packet: attribute saturation and all Binding classes preserve wire bits" {
    var bytes: [2048]u8 = undefined;
    var inputs: [attributes_max]Input = @splat(.{ .kind = 0x8022, .value = "" });
    var attributes: [attributes_max]Attribute = undefined;
    for ([_]Class{ .request, .indication, .success, .failure }) |class| {
        const packet = try encode(.{
            .header = .{ .class = class, .transaction = @splat(0xff) },
            .attributes = inputs[0 .. attributes_max - 2],
            .key = "key",
        }, &bytes);
        const checked = try (try parse(packet, &attributes)).verify(.{ .key = "key" });
        try std.testing.expectEqual(class, checked.message.header.class);
        try std.testing.expectEqual(@as(usize, attributes_max - 2), checked.attributes.len);
    }
    const packet = try encode(.{
        .header = .{ .class = .request, .transaction = @splat(0) },
        .attributes = &inputs,
        .fingerprint = false,
    }, &bytes);
    @memset(bytes[packet.len..][0..4], 0);
    std.mem.writeInt(u16, bytes[2..4], @intCast(packet.len + 4 - header_bytes), .big);
    try std.testing.expectError(
        error.StunAttributesFull,
        parse(bytes[0 .. packet.len + 4], &attributes),
    );
}

test "STUN packet: XOR addresses reject malformed extents and scoped encoding" {
    const transaction: [12]u8 = @splat(0x55);
    var attributes: [attributes_max]Attribute = undefined;
    const checked = try (try parse(&ipv6_vector, &attributes)).verify(.{ .key = vector_password });
    const value = checked.find(xor_address_kind).?;
    for (0..value.len) |length| {
        try std.testing.expectError(
            error.StunInvalidAddress,
            decode_xor_address(value[0..length], transaction),
        );
    }
    var malformed = value[0..20].*;
    malformed[1] = 3;
    try std.testing.expectError(
        error.StunInvalidAddress,
        decode_xor_address(&malformed, transaction),
    );
    var output: [20]u8 = @splat(0xa5);
    var scoped: std.Io.net.IpAddress = .{ .ip6 = .loopback(1) };
    scoped.ip6.interface.index = 1;
    try std.testing.expectError(
        error.StunScopedAddress,
        encode_xor_address(scoped, transaction, &output),
    );
    try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
    try std.testing.expectError(
        error.BufferTooSmall,
        encode_xor_address(.{ .ip6 = .loopback(1) }, transaction, output[0..19]),
    );
    try std.testing.expect(std.mem.allEqual(u8, &output, 0xa5));
}

test "STUN packet: fuzz hostile and authenticated datagrams with bounded borrowed spans" {
    try std.testing.fuzz({}, fuzz_packet, .{});
}

fn fuzz_packet(_: void, smith: *std.testing.Smith) !void {
    var bytes: [datagram_bytes_max + 1]u8 = undefined;
    var source = bytes[0..smith.index(bytes.len + 1)];
    for (source) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        const vectors = [_][]const u8{ &request_vector, &ipv4_vector, &ipv6_vector };
        const chosen = vectors[smith.index(vectors.len)];
        source = bytes[0..chosen.len];
        @memcpy(source, chosen);
        if (smith.value(bool)) source[smith.index(source.len)] ^= smith.value(u8);
    }
    var attributes: [attributes_max]Attribute = undefined;
    const parsed = parse(source, &attributes) catch return;
    try std.testing.expect(parsed.attributes.len <= attributes_max);
    for (parsed.attributes) |attribute| {
        try std.testing.expect(attribute.start <= attribute.end);
        try std.testing.expect(attribute.end <= source.len);
    }
    const checked = parsed.verify(.{ .key = vector_password }) catch return;
    try std.testing.expect(checked.integrity_verified);
    for (checked.attributes) |attribute| {
        try std.testing.expect(attribute.kind != integrity_kind);
        try std.testing.expect(attribute.kind != fingerprint_kind);
    }
}

test "STUN methods: TURN classes preserve integrity and Binding facade rejects cross protocol" {
    const methods = [_]Method{
        .binding, .allocate, .refresh, .send, .data, .create_permission, .channel_bind,
    };
    const classes = [_]Class{ .request, .indication, .success, .failure };
    var bytes: [datagram_bytes_max]u8 = undefined;
    var attributes: [attributes_max]Attribute = undefined;
    for (methods) |method| {
        for (classes) |class| {
            const encoded = try encode_method(.{
                .header = .{ .class = class, .transaction = @splat(0x83) },
                .attributes = &.{},
                .key = "method-bound-key",
            }, method, &bytes);
            try std.testing.expectEqual(method, try message_method(encoded));
            const message = try parse_method(encoded, &attributes, method);
            const checked = try message.verify(.{ .key = "method-bound-key" });
            try std.testing.expect(checked.integrity_verified);
            try std.testing.expectEqual(class, message.header.class);
            if (method != .binding) {
                try std.testing.expectError(
                    error.StunUnsupportedMethod,
                    parse(encoded, &attributes),
                );
            }
            if (method != .allocate)
                try std.testing.expectError(error.StunUnsupportedMethod, parse_method(
                    encoded,
                    &attributes,
                    .allocate,
                ));
        }
    }
}

test "STUN methods: wire codes match assigned TURN method and class values" {
    const cases = .{
        .{ Method.allocate, Class.request, @as(u16, 0x0003) },
        .{ Method.allocate, Class.success, @as(u16, 0x0103) },
        .{ Method.allocate, Class.failure, @as(u16, 0x0113) },
        .{ Method.create_permission, Class.request, @as(u16, 0x0008) },
        .{ Method.send, Class.indication, @as(u16, 0x0016) },
        .{ Method.data, Class.indication, @as(u16, 0x0017) },
        .{ Method.channel_bind, Class.request, @as(u16, 0x0009) },
    };
    var output: [28]u8 = undefined;
    inline for (cases) |case| {
        const bytes = try encode_method(.{
            .header = .{ .class = case[1], .transaction = @splat(0) },
            .attributes = &.{},
        }, case[0], &output);
        try std.testing.expectEqual(case[2], std.mem.readInt(u16, bytes[0..2], .big));
    }
    output[0] = 0;
    output[1] = 2;
    try std.testing.expectError(error.StunUnsupportedMethod, message_method(&output));
}
