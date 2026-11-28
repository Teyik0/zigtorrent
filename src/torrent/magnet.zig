const std = @import("std");

pub const source_bytes_max = 65536;
pub const parameters_max = 256;
pub const public_key_bytes = 32;
pub const salt_hex_bytes_max = 128;

pub const Error = error{
    InputTooLarge,
    InvalidScheme,
    InvalidParameter,
    InvalidEscape,
    InvalidText,
    BufferTooSmall,
    TooManyParameters,
    MissingExactTopic,
    UnsupportedExactTopic,
    InvalidInfoHash,
    ConflictingInfoHash,
    InvalidPublicKey,
    ConflictingPublicKey,
    InvalidSalt,
    ConflictingSalt,
};

pub const Requirement = enum { exact_topic, exact_topic_or_public_key };

pub const Text = struct { offset: u32, length: u32, decoded: bool = false };
pub const Parameter = struct { key: Text, value: Text };
pub const Buffers = struct { parameters: []Parameter, decoded: []u8 };

pub const Magnet = struct {
    source: []const u8,
    decoded: []const u8,
    parameters: []const Parameter,
    info_hash_v1: ?[20]u8 = null,
    info_hash_v2: ?[32]u8 = null,
    display_name: ?Text = null,
    public_key: ?[public_key_bytes]u8 = null,
    salt_hex: ?Text = null,

    pub fn text(self: Magnet, value: Text) []const u8 {
        const bytes = if (value.decoded) self.decoded else self.source;
        return bytes[value.offset..][0..value.length];
    }

    pub fn count(self: Magnet, key: []const u8) usize {
        var result: usize = 0;
        for (self.parameters) |parameter| {
            result += @intFromBool(std.mem.eql(u8, self.text(parameter.key), key));
        }
        return result;
    }
};

pub fn parse(source: []const u8, buffers: Buffers) Error!Magnet {
    return parse_requiring(source, buffers, .exact_topic);
}

pub fn parse_updatable(source: []const u8, buffers: Buffers) Error!Magnet {
    return parse_requiring(source, buffers, .exact_topic_or_public_key);
}

pub fn salt(magnet: Magnet, output: []u8) Error![]const u8 {
    if (magnet.public_key == null) return output[0..0];
    const span = magnet.salt_hex orelse return output[0..0];
    const hex = magnet.text(span);
    if (output.len < hex.len / 2) return error.BufferTooSmall;
    return std.fmt.hexToBytes(output, hex) catch error.InvalidSalt;
}

fn parse_requiring(source: []const u8, buffers: Buffers, requirement: Requirement) Error!Magnet {
    if (source.len > source_bytes_max) return error.InputTooLarge;
    if (!std.ascii.startsWithIgnoreCase(source, "magnet:?")) return error.InvalidScheme;
    const query_end = std.mem.indexOfScalar(u8, source, '#') orelse source.len;
    var result = Magnet{
        .source = source,
        .decoded = buffers.decoded[0..0],
        .parameters = buffers.parameters[0..0],
    };
    var fields = std.mem.splitScalar(u8, source[8..query_end], '&');
    var used: usize = 0;
    var count: usize = 0;
    while (fields.next()) |field| {
        if (field.len == 0) continue;
        if (count == parameters_max) return error.TooManyParameters;
        if (count == buffers.parameters.len) return error.BufferTooSmall;
        const separator = std.mem.indexOfScalar(u8, field, '=') orelse
            return error.InvalidParameter;
        if (separator == 0) return error.InvalidParameter;
        const key = try decode(source, field[0..separator], buffers.decoded, &used, false);
        result.decoded = buffers.decoded[0..used];
        const is_name = std.mem.eql(u8, result.text(key), "dn");
        const value = try decode(source, field[separator + 1 ..], buffers.decoded, &used, is_name);
        result.decoded = buffers.decoded[0..used];
        const parameter = Parameter{ .key = key, .value = value };
        try apply(&result, parameter);
        buffers.parameters[count] = parameter;
        count += 1;
    }
    if (result.salt_hex != null) {
        if (result.public_key != null) try validate_salts(result, buffers.parameters[0..count]);
        if (result.public_key == null and requirement == .exact_topic_or_public_key) {
            return error.InvalidSalt;
        }
    }
    const updatable = requirement == .exact_topic_or_public_key and result.public_key != null;
    if (result.info_hash_v1 == null and result.info_hash_v2 == null and !updatable) {
        return if (count == 0) error.MissingExactTopic else missing_topic(result, buffers, count);
    }
    result.parameters = buffers.parameters[0..count];
    return result;
}

fn missing_topic(result: Magnet, buffers: Buffers, count: usize) Error {
    for (buffers.parameters[0..count]) |parameter| {
        if (std.mem.eql(u8, result.text(parameter.key), "xt")) return error.UnsupportedExactTopic;
    }
    return error.MissingExactTopic;
}

fn apply(result: *Magnet, parameter: Parameter) Error!void {
    const key = result.text(parameter.key);
    const value = result.text(parameter.value);
    if (std.mem.eql(u8, key, "dn")) result.display_name = parameter.value;
    if (std.mem.eql(u8, key, "xs")) return apply_source(result, value);
    if (std.mem.eql(u8, key, "s")) return apply_salt(result, parameter.value);
    if (!std.mem.eql(u8, key, "xt")) return;
    if (std.ascii.startsWithIgnoreCase(value, "urn:btih:")) {
        const hash = try hash_v1(value[9..]);
        if (result.info_hash_v1) |previous| {
            if (!std.mem.eql(u8, &hash, &previous)) return error.ConflictingInfoHash;
        }
        result.info_hash_v1 = hash;
    } else if (std.ascii.startsWithIgnoreCase(value, "urn:btmh:")) {
        if (value.len != 77 or !std.mem.eql(u8, value[9..13], "1220")) {
            return error.InvalidInfoHash;
        }
        var hash: [32]u8 = undefined;
        _ = std.fmt.hexToBytes(&hash, value[13..]) catch return error.InvalidInfoHash;
        if (result.info_hash_v2) |previous| {
            if (!std.mem.eql(u8, &hash, &previous)) return error.ConflictingInfoHash;
        }
        result.info_hash_v2 = hash;
    }
}

fn apply_source(result: *Magnet, value: []const u8) Error!void {
    if (!std.ascii.startsWithIgnoreCase(value, "urn:btpk:")) return;
    const hex = value[9..];
    if (hex.len != public_key_bytes * 2) return error.InvalidPublicKey;
    var key: [public_key_bytes]u8 = undefined;
    _ = std.fmt.hexToBytes(&key, hex) catch return error.InvalidPublicKey;
    if (result.public_key) |previous| {
        if (!std.mem.eql(u8, &key, &previous)) return error.ConflictingPublicKey;
    }
    result.public_key = key;
}

fn apply_salt(result: *Magnet, span: Text) Error!void {
    if (result.salt_hex == null) result.salt_hex = span;
}

fn validate_salts(result: Magnet, parameters: []const Parameter) Error!void {
    const first = result.text(result.salt_hex.?);
    try validate_salt(first);
    for (parameters) |parameter| {
        if (!std.mem.eql(u8, result.text(parameter.key), "s")) continue;
        if (!std.ascii.eqlIgnoreCase(result.text(parameter.value), first)) {
            return error.ConflictingSalt;
        }
    }
}

fn validate_salt(hex: []const u8) Error!void {
    if (hex.len == 0 or hex.len % 2 != 0 or hex.len > salt_hex_bytes_max) {
        return error.InvalidSalt;
    }
    for (hex) |byte| if (!std.ascii.isHex(byte)) return error.InvalidSalt;
}

fn hash_v1(source: []const u8) Error![20]u8 {
    var hash: [20]u8 = undefined;
    if (source.len == 40) {
        _ = std.fmt.hexToBytes(&hash, source) catch return error.InvalidInfoHash;
        return hash;
    }
    if (source.len != 32) return error.InvalidInfoHash;
    var accumulator: u16 = 0;
    var bits: u4 = 0;
    var index: usize = 0;
    for (source) |byte| {
        const value: u16 = switch (std.ascii.toUpper(byte)) {
            'A'...'Z' => |letter| letter - 'A',
            '2'...'7' => |digit| digit - '2' + 26,
            else => return error.InvalidInfoHash,
        };
        accumulator = (accumulator << 5) | value;
        bits += 5;
        if (bits >= 8) {
            bits -= 8;
            hash[index] = @intCast(accumulator >> bits);
            index += 1;
            accumulator &= (@as(u16, 1) << bits) - 1;
        }
    }
    return hash;
}

fn decode(
    source: []const u8,
    field: []const u8,
    output: []u8,
    used: *usize,
    plus_as_space: bool,
) Error!Text {
    const escaped = std.mem.indexOfScalar(u8, field, '%') != null or
        (plus_as_space and std.mem.indexOfScalar(u8, field, '+') != null);
    if (!escaped) {
        try validate_text(field);
        return .{
            .offset = @intCast(@intFromPtr(field.ptr) - @intFromPtr(source.ptr)),
            .length = @intCast(field.len),
        };
    }
    const start = used.*;
    var index: usize = 0;
    while (index < field.len) : (index += 1) {
        if (used.* == output.len) return error.BufferTooSmall;
        var byte = field[index];
        if (byte == '%') {
            if (field.len - index < 3) return error.InvalidEscape;
            const high = std.fmt.charToDigit(field[index + 1], 16) catch return error.InvalidEscape;
            const low = std.fmt.charToDigit(field[index + 2], 16) catch return error.InvalidEscape;
            byte = high * 16 + low;
            index += 2;
        } else if (byte == '+' and plus_as_space) {
            byte = ' ';
        }
        output[used.*] = byte;
        used.* += 1;
    }
    try validate_text(output[start..used.*]);
    return .{ .offset = @intCast(start), .length = @intCast(used.* - start), .decoded = true };
}

const test_hash = "0123456789abcdef0123456789abcdef01234567";

test "magnet: hex base32 and hybrid exact topics preserve their identity" {
    var parameters: [8]Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const buffers = Buffers{ .parameters = &parameters, .decoded = &decoded };
    const hex = try parse("magnet:?xt=urn:btih:" ++ test_hash, buffers);
    const base32 = try parse("MAGNET:?xt=urn:btih:AERUKZ4JVPG66AJDIVTYTK6N54ASGRLH", buffers);
    try std.testing.expectEqualSlices(u8, &hex.info_hash_v1.?, &base32.info_hash_v1.?);
    const v2_hash = "01010101010101010101010101010101" ++
        "01010101010101010101010101010101";
    const hybrid_source = "magnet:?xt=urn:btih:" ++ test_hash ++ "&xt=urn:btmh:1220" ++ v2_hash;
    const hybrid = try parse(hybrid_source, buffers);
    try std.testing.expectEqualSlices(u8, &hex.info_hash_v1.?, &hybrid.info_hash_v1.?);
    try std.testing.expectEqualSlices(u8, &@as([32]u8, @splat(1)), &hybrid.info_hash_v2.?);
    const v2_source = "magnet:?xt=urn:btmh:1220" ++
        "00000000000000000000000000000000" ++ "00000000000000000000000000000000";
    const v2 = try parse(v2_source, buffers);
    try std.testing.expect(v2.info_hash_v1 == null);
    try std.testing.expectEqualSlices(u8, &@as([32]u8, @splat(0)), &v2.info_hash_v2.?);
}

test "magnet: unescaped values borrow source and escaped values use caller storage" {
    var parameters: [8]Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const source = "magnet:?xt=urn%3Abtih%3A" ++ test_hash ++
        "&dn=hello+%E2%98%83%2B&tr=udp%3A%2F%2F127.0.0.1%3A80%2Fa%2Bb" ++
        "&x.pe=127.0.0.1:9&tr=udp://example:80&so=1,2&ws=https://example/a";
    const magnet = try parse(source, .{ .parameters = &parameters, .decoded = &decoded });
    try std.testing.expectEqualStrings("hello ☃+", magnet.text(magnet.display_name.?));
    try std.testing.expectEqual(@as(usize, 2), magnet.count("tr"));
    try std.testing.expectEqualStrings(
        "udp://127.0.0.1:80/a+b",
        magnet.text(magnet.parameters[2].value),
    );
    const peer = magnet.parameters[3].value;
    try std.testing.expect(!peer.decoded);
    try std.testing.expectEqual(
        @intFromPtr(source.ptr) + peer.offset,
        @intFromPtr(magnet.text(peer).ptr),
    );
    try std.testing.expectEqual(@as(usize, 1), magnet.count("so"));
    try std.testing.expectEqual(@as(usize, 1), magnet.count("ws"));
}

test "magnet: hostile encodings conflicting topics and capacity fail explicitly" {
    var parameters: [8]Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const buffers = Buffers{ .parameters = &parameters, .decoded = &decoded };
    const cases = .{
        .{ "http:?xt=urn:btih:" ++ test_hash, error.InvalidScheme },
        .{ "magnet:?dn=x", error.MissingExactTopic },
        .{ "magnet:?xt=urn:unknown:1", error.UnsupportedExactTopic },
        .{ "magnet:?xt=urn:btih:foo", error.InvalidInfoHash },
        .{
            "magnet:?xt=urn:btih:000000000000000000000000000000000000000g",
            error.InvalidInfoHash,
        },
        .{ "magnet:?xt=urn:btih:" ++ "00000000000000000000000000000000", error.InvalidInfoHash },
        .{ "magnet:?xt=urn:btmh:1220ffff", error.InvalidInfoHash },
        .{ "magnet:?xt=urn:btih:" ++ test_hash ++ "&bad", error.InvalidParameter },
        .{ "magnet:?xt=urn:btih:" ++ test_hash ++ "&=x", error.InvalidParameter },
        .{ "magnet:?xt=urn:btih:" ++ test_hash ++ "&dn=%", error.InvalidEscape },
        .{ "magnet:?xt=urn:btih:" ++ test_hash ++ "&dn=%+1", error.InvalidEscape },
        .{ "magnet:?xt=urn:btih:" ++ test_hash ++ "&dn=%00", error.InvalidText },
        .{ "magnet:?xt=urn:btih:" ++ test_hash ++ "&dn=%ff", error.InvalidText },
        .{
            "magnet:?xt=urn:btih:" ++ test_hash ++
                "&xt=urn:btih:0000000000000000000000000000000000000000",
            error.ConflictingInfoHash,
        },
    };
    inline for (cases) |case| try std.testing.expectError(case[1], parse(case[0], buffers));
    const escaped_name = "magnet:?xt=urn:btih:" ++ test_hash ++ "&dn=%20";
    try std.testing.expectError(error.BufferTooSmall, parse(escaped_name, .{
        .parameters = &parameters,
        .decoded = decoded[0..0],
    }));
    try std.testing.expectError(error.BufferTooSmall, parse("magnet:?xt=urn:btih:" ++ test_hash, .{
        .parameters = parameters[0..0],
        .decoded = &decoded,
    }));
    var oversized: [source_bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(error.InputTooLarge, parse(&oversized, buffers));
    var full: [parameters_max]Parameter = undefined;
    var repeated: [4096]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&repeated);
    try writer.writeAll("magnet:?");
    for (0..parameters_max + 1) |_| try writer.writeAll("x=y&");
    try std.testing.expectError(error.TooManyParameters, parse(writer.buffered(), .{
        .parameters = &full,
        .decoded = &decoded,
    }));
}

test "magnet: duplicate equivalent topics and fragments do not change the hash" {
    var parameters: [8]Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try parse("magnet:?xt=urn:btih:" ++ test_hash ++
        "&xt=urn:btih:AERUKZ4JVPG66AJDIVTYTK6N54ASGRLH&#fragment", .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    try std.testing.expectEqual(@as(usize, 2), magnet.count("xt"));
}

const test_public_key = "8543d3e6115f0f98c944077a4493dcd543e49c739fd998550a1f614ab36ed63e";

test "magnet: BEP46 public key and salt sources parse only when updatable links are allowed" {
    var parameters: [8]Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const buffers = Buffers{ .parameters = &parameters, .decoded = &decoded };
    const source = "magnet:?xs=urn:btpk:" ++ test_public_key ++ "&s=6e";
    try std.testing.expectError(error.MissingExactTopic, parse(source, buffers));
    const updatable = try parse_updatable(source, buffers);
    try std.testing.expect(updatable.info_hash_v1 == null);
    try std.testing.expectEqual(@as(u8, 0x85), updatable.public_key.?[0]);
    var salt_bytes: [64]u8 = undefined;
    try std.testing.expectEqualStrings("n", try salt(updatable, &salt_bytes));
    const unsalted = try parse_updatable("magnet:?xs=urn:btpk:" ++ test_public_key, buffers);
    try std.testing.expectEqual(@as(usize, 0), (try salt(unsalted, &salt_bytes)).len);
    const both = try parse("magnet:?xt=urn:btih:" ++ test_hash ++
        "&xs=urn:btpk:" ++ test_public_key ++ "&xs=http://example/a.torrent", buffers);
    try std.testing.expect(both.public_key != null and both.info_hash_v1 != null);
    try std.testing.expectError(error.BufferTooSmall, salt(updatable, salt_bytes[0..0]));
    const stray = try parse("magnet:?xt=urn:btih:" ++ test_hash ++ "&s=anything", buffers);
    try std.testing.expectEqual(@as(usize, 0), (try salt(stray, &salt_bytes)).len);
}

test "magnet: BEP46 hostile public keys and salts fail explicitly" {
    var parameters: [8]Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const buffers = Buffers{ .parameters = &parameters, .decoded = &decoded };
    const other_key = "0000000000000000000000000000000000000000000000000000000000000000";
    const cases = .{
        .{ "magnet:?xs=urn:btpk:abcd", error.InvalidPublicKey },
        .{ "magnet:?xs=urn:btpk:" ++ test_public_key[0..62] ++ "zz", error.InvalidPublicKey },
        .{
            "magnet:?xs=urn:btpk:" ++ test_public_key ++ "&xs=urn:btpk:" ++ other_key,
            error.ConflictingPublicKey,
        },
        .{ "magnet:?xs=urn:btpk:" ++ test_public_key ++ "&s=6", error.InvalidSalt },
        .{ "magnet:?xs=urn:btpk:" ++ test_public_key ++ "&s=zz", error.InvalidSalt },
        .{ "magnet:?xs=urn:btpk:" ++ test_public_key ++ "&s=6e&s=6f", error.ConflictingSalt },
        .{ "magnet:?xt=urn:btih:" ++ test_hash ++ "&s=6e", error.InvalidSalt },
        .{ "magnet:?xs=http://example/a.torrent", error.MissingExactTopic },
    };
    inline for (cases) |case| {
        try std.testing.expectError(case[1], parse_updatable(case[0], buffers));
    }
    var long: [salt_hex_bytes_max + 2]u8 = @splat('a');
    var writer_buffer: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&writer_buffer);
    try writer.writeAll("magnet:?xs=urn:btpk:" ++ test_public_key ++ "&s=");
    try writer.writeAll(&long);
    try std.testing.expectError(error.InvalidSalt, parse_updatable(writer.buffered(), buffers));
}

fn validate_text(source: []const u8) Error!void {
    if (std.mem.indexOfScalar(u8, source, 0) != null or !std.unicode.utf8ValidateSlice(source)) {
        return error.InvalidText;
    }
}

test "magnet: fuzz bounded URI text and escaped parameter spans" {
    try std.testing.fuzz({}, fuzz_links, .{});
}

fn fuzz_links(_: void, smith: *std.testing.Smith) !void {
    var source: [1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source);
    if (smith.value(bool)) {
        try writer.writeAll("magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=");
    }
    const length = smith.index(513);
    for (0..length) |_| try writer.writeByte(smith.value(u8));
    var parameters: [32]Parameter = undefined;
    var decoded: [1024]u8 = undefined;
    const result = parse(writer.buffered(), .{
        .parameters = &parameters,
        .decoded = &decoded,
    }) catch return;
    try std.testing.expect(result.info_hash_v1 != null or result.info_hash_v2 != null);
    try std.testing.expect(result.parameters.len <= parameters.len);
    for (result.parameters) |parameter| {
        for ([_]Text{ parameter.key, parameter.value }) |span| {
            const bytes = result.text(span);
            const storage = if (span.decoded) result.decoded else result.source;
            try std.testing.expect(span.offset <= storage.len);
            try std.testing.expect(span.length <= storage.len - span.offset);
            try std.testing.expect(std.unicode.utf8ValidateSlice(bytes));
        }
    }
}
