const std = @import("std");
const handshake = @import("handshake.zig");
const identity = @import("identity.zig");
const keys = @import("keys.zig");
const Scheme = std.crypto.sign.ecdsa.EcdsaP256Sha256;
const Reader = handshake.Reader;

pub const Hello = struct {
    random: [32]u8,
    parameters_hash: [32]u8,
    cookie: []const u8,
    group: handshake.Group,
    alpn: bool,
    point_formats: bool,
    renegotiation: bool,
};
const Capabilities = struct {
    ems: bool = false,
    signature: bool = false,
    group: ?handshake.Group = null,
    alpn: bool = false,
    point_formats: bool = false,
    renegotiation: bool = false,
};

pub fn client_hello(body: []const u8) !Hello {
    if (body.len > 4096) return error.DtlsHandshakeTooLarge;
    var reader: Reader = .{ .bytes = body };
    if (try reader.number(u16) != 0xfefd) return error.DtlsUnsupportedVersion;
    const random = (try reader.take(32))[0..32].*;
    if ((try reader.vector(u8)).len > 32) return error.DtlsInvalidHandshake;
    const prefix_end = reader.offset;
    const cookie = try reader.vector(u8);
    const suffix_start = reader.offset;
    const suites = try reader.vector(u16);
    if (!try contains_word(suites, handshake.suite)) return error.DtlsUnsupportedNegotiation;
    const compression = try reader.vector(u8);
    if (compression.len == 0 or compression.len > 32 or
        std.mem.indexOfScalar(u8, compression, 0) == null)
        return error.DtlsUnsupportedNegotiation;
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(body[0..prefix_end]);
    hash.update(body[suffix_start..reader.offset]);
    var capabilities: Capabilities = .{};
    if (reader.offset < body.len) {
        const extensions = try reader.vector(u16);
        try parse_extensions(extensions, &capabilities);
    }
    try reader.finish();
    if (!capabilities.ems) return error.DtlsExtendedMasterSecretRequired;
    if (!capabilities.signature) return error.DtlsUnsupportedSignature;
    const group = capabilities.group orelse return error.DtlsUnsupportedGroup;
    if (try contains_word(suites, 0x00ff)) capabilities.renegotiation = true;
    return .{
        .random = random,
        .parameters_hash = hash.finalResult(),
        .cookie = cookie,
        .group = group,
        .alpn = capabilities.alpn,
        .point_formats = capabilities.point_formats,
        .renegotiation = capabilities.renegotiation,
    };
}

fn parse_extensions(bytes: []const u8, capabilities: *Capabilities) !void {
    var reader: Reader = .{ .bytes = bytes };
    var seen: [32]u16 = undefined;
    var count: usize = 0;
    while (reader.offset < bytes.len) {
        if (count == seen.len) return error.DtlsExtensionLimit;
        const kind = try reader.number(u16);
        for (seen[0..count]) |previous| {
            if (previous == kind) return error.DtlsDuplicateExtension;
        }
        seen[count] = kind;
        count += 1;
        const value = try reader.vector(u16);
        try accept_extension(kind, value, capabilities);
    }
}

fn accept_extension(kind: u16, value: []const u8, capabilities: *Capabilities) !void {
    var reader: Reader = .{ .bytes = value };
    switch (kind) {
        10 => {
            const groups = try reader.vector(u16);
            try reader.finish();
            if (try contains_word(groups, 29)) {
                capabilities.group = .x25519;
            } else if (try contains_word(groups, 23)) capabilities.group = .p256;
        },
        11 => {
            const formats = try reader.vector(u8);
            try reader.finish();
            if (formats.len == 0 or formats.len > 32 or
                std.mem.indexOfScalar(u8, formats, 0) == null)
                return error.DtlsUnsupportedNegotiation;
            capabilities.point_formats = true;
        },
        13 => {
            const algorithms = try reader.vector(u16);
            try reader.finish();
            capabilities.signature = try contains_word(algorithms, handshake.signature_scheme);
        },
        16 => {
            const protocols = try reader.vector(u16);
            try reader.finish();
            try check_alpn(protocols);
            capabilities.alpn = true;
        },
        23 => {
            if (value.len != 0) return error.DtlsUnsupportedNegotiation;
            capabilities.ems = true;
        },
        43 => {
            const versions = try reader.vector(u8);
            try reader.finish();
            if (!try contains_word(versions, 0xfefd)) return error.DtlsUnsupportedVersion;
        },
        0xff01 => {
            if (!std.mem.eql(u8, value, "\x00")) return error.DtlsRenegotiationUnsupported;
            capabilities.renegotiation = true;
        },
        else => {},
    }
}

fn contains_word(bytes: []const u8, expected: u16) !bool {
    if (bytes.len == 0 or bytes.len > 512 or bytes.len % 2 != 0)
        return error.DtlsInvalidHandshake;
    var reader: Reader = .{ .bytes = bytes };
    var found = false;
    while (reader.offset < bytes.len) {
        if (try reader.number(u16) == expected) found = true;
    }
    return found;
}

fn check_alpn(bytes: []const u8) !void {
    if (bytes.len == 0 or bytes.len > 512) return error.DtlsUnsupportedAlpn;
    var reader: Reader = .{ .bytes = bytes };
    var count: usize = 0;
    var found = false;
    while (reader.offset < bytes.len) {
        if (count == 32) return error.DtlsExtensionLimit;
        const protocol = try reader.vector(u8);
        if (protocol.len == 0) return error.DtlsUnsupportedAlpn;
        if (std.mem.eql(u8, protocol, "webrtc")) found = true;
        count += 1;
    }
    if (!found) return error.DtlsUnsupportedAlpn;
}

pub fn hello_verify(cookie: [32]u8, output: []u8) ![]const u8 {
    if (output.len < 35) return error.BufferTooSmall;
    @memcpy(output[0..3], "\xfe\xfd\x20");
    @memcpy(output[3..35], &cookie);
    return output[0..35];
}

pub fn server_hello(options: struct { random: [32]u8, hello: Hello }, output: []u8) ![]const u8 {
    const length: usize = 44 +
        (if (options.hello.renegotiation) @as(usize, 5) else 0) +
        (if (options.hello.point_formats) @as(usize, 6) else 0) +
        (if (options.hello.alpn) @as(usize, 13) else 0);
    if (output.len < length) return error.BufferTooSmall;
    var writer: std.Io.Writer = .fixed(output[0..length]);
    try writer.writeAll("\xfe\xfd");
    try writer.writeAll(&options.random);
    try writer.writeAll("\x00\xc0\x2b\x00");
    try handshake.write_number(&writer, u16, @intCast(length - 40));
    try writer.writeAll("\x00\x17\x00\x00");
    if (options.hello.renegotiation) try writer.writeAll("\xff\x01\x00\x01\x00");
    if (options.hello.point_formats) try writer.writeAll("\x00\x0b\x00\x02\x01\x00");
    if (options.hello.alpn) try writer.writeAll("\x00\x10\x00\x09\x00\x07\x06webrtc");
    return output[0..writer.end];
}

pub fn server_key_exchange(options: struct {
    client_random: [32]u8,
    server_random: [32]u8,
    group: handshake.Group,
    public_key: []const u8,
    signer: *const identity.Identity,
}, output: []u8) ![]const u8 {
    const key_length: usize = if (options.group == .x25519) 32 else 65;
    if (options.public_key.len != key_length) return error.DtlsInvalidKeyShare;
    if (output.len < 8 + key_length + 72) return error.BufferTooSmall;
    if (keys.overlap(output, options.public_key) or
        keys.overlap(output, std.mem.asBytes(options.signer))) return error.DtlsAliasedBuffer;
    var signed: [133]u8 = undefined;
    @memcpy(signed[0..32], &options.client_random);
    @memcpy(signed[32..64], &options.server_random);
    signed[64] = 3;
    std.mem.writeInt(u16, signed[65..67], @backingInt(options.group), .big);
    signed[67] = @intCast(key_length);
    @memcpy(signed[68..][0..key_length], options.public_key);
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(signed[0 .. 68 + key_length], &hash, .{});
    @memcpy(output[0 .. 4 + key_length], signed[64 .. 68 + key_length]);
    std.mem.writeInt(u16, output[4 + key_length ..][0..2], handshake.signature_scheme, .big);
    const signature = try options.signer.sign_hash(hash, output[8 + key_length ..]);
    std.mem.writeInt(u16, output[6 + key_length ..][0..2], @intCast(signature.len), .big);
    return output[0 .. 8 + key_length + signature.len];
}

pub fn certificate_verify(body: []const u8, options: struct {
    hash: [32]u8,
    public_key: [65]u8,
}) !void {
    var reader: Reader = .{ .bytes = body };
    if (try reader.number(u16) != handshake.signature_scheme)
        return error.DtlsUnsupportedSignature;
    const bytes = try reader.vector(u16);
    if (bytes.len < 8 or bytes.len > 72) return error.DtlsInvalidSignature;
    try reader.finish();
    const signature = Scheme.Signature.fromDer(bytes) catch return error.DtlsInvalidSignature;
    const public = Scheme.PublicKey.fromSec1(&options.public_key) catch
        return error.DtlsInvalidSignature;
    signature.verifyPrehashed(options.hash, public) catch return error.DtlsInvalidSignature;
}

test "DTLS server handshake: ClientHello negotiation and generated server messages agree" {
    var bytes: [512]u8 = undefined;
    const body = try handshake.client_hello(.{ .random = @splat(3), .cookie = "cookie" }, &bytes);
    const hello = try client_hello(body);
    try std.testing.expectEqualStrings("cookie", hello.cookie);
    try std.testing.expectEqual(handshake.Group.x25519, hello.group);
    var output: [512]u8 = undefined;
    const encoded = try server_hello(.{ .random = @splat(7), .hello = hello }, &output);
    const random = try handshake.server_hello(encoded);
    try std.testing.expect(std.mem.allEqual(u8, &random, 7));
    const verify = try hello_verify(@splat(9), &output);
    try std.testing.expect(std.mem.allEqual(u8, try handshake.hello_verify(verify), 9));
    for (0..body.len) |length| {
        if (client_hello(body[0..length])) |_| return error.TestExpectedError else |_| {}
    }
}

test "DTLS server handshake: key exchange signatures and CertificateVerify bind transcript" {
    const exchange = @import("exchange.zig");
    var signer = try identity.Identity.init(.{ .private_seed = @splat(1), .now_sec = 1793741712 });
    defer signer.clear();
    var ephemeral = try exchange.Ephemeral.init(@splat(4));
    defer ephemeral.clear();
    var bytes: [512]u8 = undefined;
    for ([_]handshake.Group{ .x25519, .p256 }) |group| {
        const body = try server_key_exchange(.{
            .client_random = @splat(2),
            .server_random = @splat(3),
            .group = group,
            .public_key = try ephemeral.public(group),
            .signer = &signer,
        }, &bytes);
        const public = signer.key_pair.public_key.toUncompressedSec1();
        const checked = try handshake.server_key_exchange(body, .{
            .client_random = @splat(2),
            .server_random = @splat(3),
            .signing_key = public,
        });
        try std.testing.expectEqual(group, checked.group);
        bytes[body.len - 1] ^= 1;
        if (handshake.server_key_exchange(body, .{
            .client_random = @splat(2),
            .server_random = @splat(3),
            .signing_key = public,
        })) |_| return error.TestExpectedError else |_| {}
    }
    const hash: [32]u8 = @splat(8);
    std.mem.writeInt(u16, bytes[0..2], handshake.signature_scheme, .big);
    const signature = try signer.sign_hash(hash, bytes[4..]);
    std.mem.writeInt(u16, bytes[2..4], @intCast(signature.len), .big);
    const body = bytes[0 .. 4 + signature.len];
    try certificate_verify(body, .{
        .hash = hash,
        .public_key = signer.key_pair.public_key.toUncompressedSec1(),
    });
    try std.testing.expectError(error.DtlsInvalidSignature, certificate_verify(body, .{
        .hash = @splat(9),
        .public_key = signer.key_pair.public_key.toUncompressedSec1(),
    }));
}

test "DTLS server handshake: EMS signatures group vectors ALPN and duplicate bounds reject" {
    var capabilities: Capabilities = .{};
    try std.testing.expectError(
        error.DtlsInvalidHandshake,
        accept_extension(10, "\x00\x01\x17", &capabilities),
    );
    try std.testing.expectError(
        error.DtlsUnsupportedAlpn,
        accept_extension(16, "\x00\x03\x02h2", &capabilities),
    );
    try std.testing.expectError(
        error.DtlsUnsupportedVersion,
        accept_extension(43, "\x02\xfe\xfc", &capabilities),
    );
    try std.testing.expectError(
        error.DtlsDuplicateExtension,
        parse_extensions("\x00\x17\x00\x00\x00\x17\x00\x00", &capabilities),
    );
    var extensions: [132]u8 = @splat(0);
    for (0..33) |index| {
        std.mem.writeInt(u16, extensions[index * 4 ..][0..2], @intCast(100 + index), .big);
    }
    try std.testing.expectError(
        error.DtlsExtensionLimit,
        parse_extensions(&extensions, &capabilities),
    );
    var input: [512]u8 = undefined;
    const body = try handshake.client_hello(.{ .random = @splat(1), .cookie = "" }, &input);
    const hello = try client_hello(body);
    var output: [512]u8 = undefined;
    const with_cookie = try handshake.client_hello(.{
        .random = @splat(1),
        .cookie = "cookie",
    }, &output);
    const next = try client_hello(with_cookie);
    try std.testing.expectEqualSlices(u8, &hello.parameters_hash, &next.parameters_hash);
    input[2] ^= 1;
    const changed = try client_hello(body);
    try std.testing.expect(!std.mem.eql(u8, &hello.parameters_hash, &changed.parameters_hash));
    var no_ems: [512]u8 = undefined;
    const prefix = body[0 .. body.len - 4 - 13];
    @memcpy(no_ems[0..prefix.len], prefix);
    std.mem.writeInt(u16, no_ems[42..44], @intCast(prefix.len - 44), .big);
    try std.testing.expectError(
        error.DtlsExtendedMasterSecretRequired,
        client_hello(no_ems[0..prefix.len]),
    );
}

test "DTLS server handshake: hostile ClientHello and server output stay bounded fuzz" {
    try std.testing.fuzz({}, fuzz_hello, .{});
}

fn fuzz_hello(_: void, smith: *std.testing.Smith) !void {
    var bytes: [512]u8 = undefined;
    var output: [512]u8 = undefined;
    for (&bytes) |*byte| byte.* = smith.value(u8);
    var length = smith.index(bytes.len + 1);
    if (smith.value(bool)) {
        const encoded = try handshake.client_hello(.{
            .random = @splat(3),
            .cookie = if (smith.value(bool)) "cookie" else "",
        }, &bytes);
        length = encoded.len;
        if (smith.value(bool)) bytes[smith.index(length)] ^= smith.value(u8);
    }
    if (client_hello(bytes[0..length])) |hello| {
        try std.testing.expect(hello.cookie.len <= 255);
        try std.testing.expect(@intFromPtr(hello.cookie.ptr) >= @intFromPtr(&bytes));
        try std.testing.expect(@intFromPtr(hello.cookie.ptr) + hello.cookie.len <=
            @intFromPtr(&bytes) + length);
        const encoded = try server_hello(.{ .random = @splat(9), .hello = hello }, &output);
        const checked = try handshake.server_hello(encoded);
        try std.testing.expect(std.mem.allEqual(u8, &checked, 9));
    } else |_| {}
}
