const std = @import("std");
const der = @import("der.zig");
const rsa_private = @import("rsa_private.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

pub const pem_bytes_max = 16384;
pub const der_bytes_max = 4096;

pub const Key = union(enum) {
    ed25519: Ed25519.KeyPair,
    ecdsa_p256: EcdsaP256.KeyPair,
    rsa: rsa_private.PrivateKey,
};

pub const Error = error{
    InputTooLarge,
    InvalidPem,
    TruncatedPem,
    InvalidBase64Character,
    InvalidBase64Padding,
    PrivateKeyMissing,
    EncryptedPrivateKeyUnsupported,
    UnsupportedPrivateKey,
    InvalidPrivateKey,
    PrivateKeyPublicMismatch,
} || rsa_private.Error;

pub const Format = enum { pkcs8, sec1, pkcs1 };
const begin_prefix = "-----BEGIN ";
const end_prefix = "-----END ";
const dashes = "-----";
const oid_ed25519 = "\x2b\x65\x70";
const oid_ec_public_key = "\x2a\x86\x48\xce\x3d\x02\x01";
const oid_prime256v1 = "\x2a\x86\x48\xce\x3d\x03\x01\x07";
const oid_rsa_encryption = "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01";

pub fn parse_pem(source: []const u8) Error!Key {
    if (source.len > pem_bytes_max) return error.InputTooLarge;
    var offset: usize = 0;
    while (std.mem.indexOfPos(u8, source, offset, begin_prefix)) |begin| {
        const label_start = begin + begin_prefix.len;
        const label_end = std.mem.indexOfPos(u8, source, label_start, dashes) orelse
            return error.InvalidPem;
        const label = source[label_start..label_end];
        const body_start = label_end + dashes.len;
        const end = std.mem.indexOfPos(u8, source, body_start, end_prefix) orelse
            return error.TruncatedPem;
        const close = end + end_prefix.len;
        if (!std.mem.startsWith(u8, source[close..], label)) return error.InvalidPem;
        if (!std.mem.startsWith(u8, source[close + label.len ..], dashes)) {
            return error.InvalidPem;
        }
        offset = close + label.len + dashes.len;
        if (std.mem.eql(u8, label, "ENCRYPTED PRIVATE KEY")) {
            return error.EncryptedPrivateKeyUnsupported;
        }
        const format = format_of(label) orelse continue;
        return parse_block(source[body_start..end], format);
    }
    return error.PrivateKeyMissing;
}

fn format_of(label: []const u8) ?Format {
    if (std.mem.eql(u8, label, "PRIVATE KEY")) return .pkcs8;
    if (std.mem.eql(u8, label, "EC PRIVATE KEY")) return .sec1;
    if (std.mem.eql(u8, label, "RSA PRIVATE KEY")) return .pkcs1;
    return null;
}

fn parse_block(body: []const u8, format: Format) Error!Key {
    if (std.mem.indexOfScalar(u8, body, ':') != null) {
        if (std.mem.indexOf(u8, body, "ENCRYPTED") != null) {
            return error.EncryptedPrivateKeyUnsupported;
        }
        return error.InvalidPem;
    }
    var compact: [pem_bytes_max]u8 = undefined;
    defer std.crypto.secureZero(u8, &compact);
    var compact_len: usize = 0;
    for (body) |byte| {
        if (std.ascii.isWhitespace(byte)) continue;
        compact[compact_len] = byte;
        compact_len += 1;
    }
    const decoder = std.base64.standard.Decoder;
    const length = decoder.calcSizeForSlice(compact[0..compact_len]) catch
        return error.InvalidBase64Padding;
    if (length > der_bytes_max) return error.InputTooLarge;
    var decoded: [der_bytes_max]u8 = undefined;
    defer std.crypto.secureZero(u8, &decoded);
    decoder.decode(decoded[0..length], compact[0..compact_len]) catch
        return error.InvalidBase64Character;
    return parse_der(decoded[0..length], format);
}

pub fn parse_der(bytes: []const u8, format: Format) Error!Key {
    return switch (format) {
        .pkcs8 => parse_pkcs8(bytes),
        .sec1 => parse_sec1(bytes, true),
        .pkcs1 => .{ .rsa = try rsa_private.PrivateKey.from_pkcs1_der(bytes) },
    };
}

const Cursor = struct {
    source: []const u8,
    offset: u32,
    end: u32,

    fn open(source: []const u8) Error!Cursor {
        const sequence = read(source, 0) catch return error.InvalidPrivateKey;
        if (sequence.tag != 0x30 or sequence.end != source.len) return error.InvalidPrivateKey;
        return .{ .source = source, .offset = sequence.content_start, .end = sequence.end };
    }

    fn done(self: *const Cursor) bool {
        return self.offset == self.end;
    }

    fn peek_tag(self: *const Cursor) ?u8 {
        if (self.done()) return null;
        return self.source[self.offset];
    }

    fn next(self: *Cursor, tag: u8) Error!der.Element {
        if (self.done()) return error.InvalidPrivateKey;
        const element = read(self.source, self.offset) catch return error.InvalidPrivateKey;
        if (element.tag != tag or element.end > self.end) return error.InvalidPrivateKey;
        self.offset = element.end;
        return element;
    }

    fn content(self: *Cursor, tag: u8) Error![]const u8 {
        return (try self.next(tag)).content(self.source);
    }

    fn inner(self: *const Cursor, element: der.Element) Cursor {
        return .{ .source = self.source, .offset = element.content_start, .end = element.end };
    }
};

fn read(source: []const u8, offset: u32) der.Error!der.Element {
    return der.read(source, offset);
}

fn small_integer(value: []const u8) Error!u8 {
    if (value.len != 1 or value[0] > 1) return error.UnsupportedPrivateKey;
    return value[0];
}

fn parse_pkcs8(bytes: []const u8) Error!Key {
    var cursor = try Cursor.open(bytes);
    _ = try small_integer(try cursor.content(2));
    const algorithm = try cursor.next(0x30);
    var identifier = cursor.inner(algorithm);
    const oid = try identifier.content(6);
    const private_key = try cursor.content(4);
    if (std.mem.eql(u8, oid, oid_ed25519)) {
        if (!identifier.done()) return error.InvalidPrivateKey;
        return parse_ed25519(private_key);
    }
    if (std.mem.eql(u8, oid, oid_rsa_encryption)) {
        if (identifier.peek_tag() == 5) _ = try identifier.content(5);
        if (!identifier.done()) return error.InvalidPrivateKey;
        return .{ .rsa = try rsa_private.PrivateKey.from_pkcs1_der(private_key) };
    }
    if (!std.mem.eql(u8, oid, oid_ec_public_key)) return error.UnsupportedPrivateKey;
    const curve = try identifier.content(6);
    if (!std.mem.eql(u8, curve, oid_prime256v1)) return error.UnsupportedPrivateKey;
    if (!identifier.done()) return error.InvalidPrivateKey;
    return parse_sec1(private_key, false);
}

fn parse_ed25519(octets: []const u8) Error!Key {
    const element = read(octets, 0) catch return error.InvalidPrivateKey;
    if (element.tag != 4 or element.end != octets.len) return error.InvalidPrivateKey;
    const seed = element.content(octets);
    if (seed.len != Ed25519.KeyPair.seed_length) return error.InvalidPrivateKey;
    const pair = Ed25519.KeyPair.generateDeterministic(seed[0..32].*) catch
        return error.InvalidPrivateKey;
    return .{ .ed25519 = pair };
}

fn parse_sec1(bytes: []const u8, curve_required: bool) Error!Key {
    var cursor = try Cursor.open(bytes);
    if (try small_integer(try cursor.content(2)) != 1) return error.UnsupportedPrivateKey;
    const secret = try cursor.content(4);
    if (secret.len == 0 or secret.len > 32) return error.InvalidPrivateKey;
    var curve_seen = false;
    if (cursor.peek_tag() == 0xa0) {
        var parameters = cursor.inner(try cursor.next(0xa0));
        if (!std.mem.eql(u8, try parameters.content(6), oid_prime256v1)) {
            return error.UnsupportedPrivateKey;
        }
        if (!parameters.done()) return error.InvalidPrivateKey;
        curve_seen = true;
    }
    if (curve_required and !curve_seen) return error.UnsupportedPrivateKey;
    var public: ?[]const u8 = null;
    if (cursor.peek_tag() == 0xa1) {
        var wrapper = cursor.inner(try cursor.next(0xa1));
        const bits = try wrapper.content(3);
        if (!wrapper.done() or bits.len < 1 or bits[0] != 0) return error.InvalidPrivateKey;
        public = bits[1..];
    }
    if (!cursor.done()) return error.InvalidPrivateKey;
    var scalar: [32]u8 = @splat(0);
    defer std.crypto.secureZero(u8, &scalar);
    @memcpy(scalar[32 - secret.len ..], secret);
    const secret_key = EcdsaP256.SecretKey.fromBytes(scalar) catch return error.InvalidPrivateKey;
    const pair = EcdsaP256.KeyPair.fromSecretKey(secret_key) catch return error.InvalidPrivateKey;
    if (public) |expected| {
        const derived = pair.public_key.toUncompressedSec1();
        if (!std.mem.eql(u8, expected, &derived)) return error.PrivateKeyPublicMismatch;
    }
    return .{ .ecdsa_p256 = pair };
}

pub fn clear(key: *Key) void {
    switch (key.*) {
        .rsa => |*value| value.clear(),
        else => std.crypto.secureZero(u8, std.mem.asBytes(key)),
    }
}

const fixtures = "testing/ssl_fixtures/";
const certificate_parser = @import("certificate.zig");
const pem = @import("pem.zig");
const chain = @import("chain.zig");

fn leaf_public_key(comptime name: []const u8, output: []u8) !certificate_parser.Parsed {
    var spans: [1]chain.Span = undefined;
    const decoded = try pem.decode(.{
        .source = @embedFile(fixtures ++ name),
        .output = output,
        .spans = &spans,
    });
    return certificate_parser.parse(decoded.bytes);
}

test "private key PEM: PKCS8 PKCS1 and SEC1 keys match their certificates" {
    var certificate_bytes: [4096]u8 = undefined;
    const rsa_leaf = try leaf_public_key("leaf_rsa.pem", &certificate_bytes);
    inline for (.{ "leaf_rsa.key", "leaf_rsa.pkcs1.key" }) |name| {
        var key = try parse_pem(@embedFile(fixtures ++ name));
        defer clear(&key);
        try std.testing.expectEqualSlices(
            u8,
            rsa_leaf.public_key.rsa.modulus,
            key.rsa.public_key().modulus,
        );
    }
    var p256_bytes: [4096]u8 = undefined;
    const p256_leaf = try leaf_public_key("leaf_p256.pem", &p256_bytes);
    inline for (.{ "leaf_p256.key", "leaf_p256.pkcs8.key" }) |name| {
        var key = try parse_pem(@embedFile(fixtures ++ name));
        defer clear(&key);
        const derived = key.ecdsa_p256.public_key.toUncompressedSec1();
        try std.testing.expectEqualSlices(u8, p256_leaf.public_key.ecdsa_p256, &derived);
    }
    const ed25519 = try parse_pem(@embedFile(fixtures ++ "ed25519.key"));
    try std.testing.expect(ed25519 == .ed25519);
    var large = try parse_pem(@embedFile(fixtures ++ "leaf_rsa3072.key"));
    defer clear(&large);
    try std.testing.expectEqual(@as(usize, 384), large.rsa.modulus_len());
}

test "private key PEM: encrypted unsupported mismatched and truncated keys reject" {
    const encrypted = parse_pem(@embedFile(fixtures ++ "encrypted.key"));
    try std.testing.expectError(error.EncryptedPrivateKeyUnsupported, encrypted);
    const p384 = parse_pem(@embedFile(fixtures ++ "secp384r1.key"));
    try std.testing.expectError(error.UnsupportedPrivateKey, p384);
    try std.testing.expectError(error.PrivateKeyMissing, parse_pem("nothing"));
    const certificate_only = parse_pem(@embedFile(fixtures ++ "leaf_rsa.pem"));
    try std.testing.expectError(error.PrivateKeyMissing, certificate_only);
    const text = @embedFile(fixtures ++ "leaf_p256.key");
    for ([_]usize{ 20, 80, text.len - 30 }) |length| {
        if (parse_pem(text[0..length])) |_| return error.TestUnexpectedResult else |_| {}
    }
    const legacy = "-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\n" ++
        "AAAA\n-----END RSA PRIVATE KEY-----\n";
    try std.testing.expectError(error.EncryptedPrivateKeyUnsupported, parse_pem(legacy));
    var der_bytes: [512]u8 = undefined;
    const sec1 = try decode_fixture_block(text, &der_bytes);
    const public_offset = std.mem.lastIndexOf(u8, sec1, "\x03\x42\x00\x04").?;
    der_bytes[public_offset + 10] ^= 1;
    try std.testing.expectError(error.PrivateKeyPublicMismatch, parse_der(sec1, .sec1));
}

fn decode_fixture_block(text: []const u8, output: []u8) ![]const u8 {
    const begin = "-----BEGIN EC PRIVATE KEY-----";
    const start = std.mem.indexOf(u8, text, begin).? + begin.len;
    const end = std.mem.indexOfPos(u8, text, start, "-----END").?;
    var compact: [1024]u8 = undefined;
    var length: usize = 0;
    for (text[start..end]) |byte| {
        if (std.ascii.isWhitespace(byte)) continue;
        compact[length] = byte;
        length += 1;
    }
    const decoder = std.base64.standard.Decoder;
    const size = try decoder.calcSizeForSlice(compact[0..length]);
    try decoder.decode(output[0..size], compact[0..length]);
    return output[0..size];
}

test {
    _ = rsa_private;
}
