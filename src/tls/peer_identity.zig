const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const chain = @import("../crypto/chain.zig");
const certificate = @import("../crypto/certificate.zig");
const der = @import("../crypto/der.zig");
const mutual_wire = @import("mutual_wire.zig");
const private_key = @import("../crypto/private_key.zig");
const rsa_private = @import("../crypto/rsa_private.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

pub const chain_len_max = 4;
pub const chain_bytes_max = chain_len_max * 4096;
pub const signature_bytes_max = rsa_private.modulus_bytes_max;
pub const noise_bytes = rsa_private.salt_bytes;
pub const scheme_rsa_pss_rsae_sha256: u16 = 0x0804;

pub const Key = private_key.Key;
pub const parse_private_key_pem = private_key.parse_pem;

pub const Identity = struct {
    key: Key,
    chain_bytes: [chain_bytes_max]u8 = undefined,
    chain_ends: [chain_len_max]u16 = undefined,
    chain_len: u8 = 0,

    pub fn init(key: Key, chain_der: []const []const u8) !Identity {
        if (chain_der.len == 0) return error.CertificateChainEmpty;
        if (chain_der.len > chain_len_max) return error.TooManyCertificates;
        var result: Identity = .{ .key = key };
        var used: usize = 0;
        for (chain_der, 0..) |bytes, index| {
            if (bytes.len == 0) return error.CertificateChainEmpty;
            if (bytes.len > chain_bytes_max - used) return error.CertificateInputTooLarge;
            @memcpy(result.chain_bytes[used..][0..bytes.len], bytes);
            used += bytes.len;
            result.chain_ends[index] = @intCast(used);
        }
        result.chain_len = @intCast(chain_der.len);
        const leaf = try certificate.parse(result.certificate_at(0));
        try result.require_leaf_key(leaf);
        return result;
    }

    fn require_leaf_key(self: *const Identity, leaf: certificate.Parsed) !void {
        switch (self.key) {
            .ed25519 => |pair| {
                if (leaf.public_key != .ed25519) return error.TlsIdentityKeyMismatch;
                const expected = pair.public_key.toBytes();
                if (!std.mem.eql(u8, leaf.public_key.ed25519, &expected)) {
                    return error.TlsIdentityKeyMismatch;
                }
            },
            .ecdsa_p256 => |pair| {
                if (leaf.public_key != .ecdsa_p256) return error.TlsIdentityKeyMismatch;
                const expected = pair.public_key.toUncompressedSec1();
                if (!std.mem.eql(u8, leaf.public_key.ecdsa_p256, &expected)) {
                    return error.TlsIdentityKeyMismatch;
                }
            },
            .rsa => |*value| {
                if (leaf.public_key != .rsa) return error.TlsIdentityKeyMismatch;
                const expected = value.public_key();
                const actual = leaf.public_key.rsa;
                if (!std.mem.eql(u8, actual.modulus, expected.modulus) or
                    !std.mem.eql(u8, actual.exponent, expected.exponent))
                {
                    return error.TlsIdentityKeyMismatch;
                }
            },
        }
    }

    pub fn certificate_at(self: *const Identity, index: usize) []const u8 {
        std.debug.assert(index < self.chain_len);
        const start: usize = if (index == 0) 0 else self.chain_ends[index - 1];
        return self.chain_bytes[start..self.chain_ends[index]];
    }

    pub fn certificates(
        self: *const Identity,
        output: *[chain_len_max][]const u8,
    ) []const []const u8 {
        for (0..self.chain_len) |index| output[index] = self.certificate_at(index);
        return output[0..self.chain_len];
    }

    pub fn scheme(self: *const Identity) u16 {
        return switch (self.key) {
            .ed25519 => mutual_wire.scheme_ed25519,
            .ecdsa_p256 => mutual_wire.scheme_ecdsa_p256_sha256,
            .rsa => scheme_rsa_pss_rsae_sha256,
        };
    }

    pub fn sign(
        self: *const Identity,
        message: []const u8,
        noise: [noise_bytes]u8,
        output: []u8,
    ) ![]const u8 {
        if (output.len < signature_bytes_max) return error.BufferTooSmall;
        switch (self.key) {
            .rsa => |*value| return value.sign_pss_sha256(message, noise, output),
            .ed25519 => |pair| {
                const signature = try pair.sign(message, null);
                output[0..64].* = signature.toBytes();
                return output[0..64];
            },
            .ecdsa_p256 => |pair| {
                const signature = try pair.sign(message, noise);
                var encoded: [EcdsaP256.Signature.der_encoded_length_max]u8 = undefined;
                const bytes = signature.toDer(&encoded);
                @memcpy(output[0..bytes.len], bytes);
                return output[0..bytes.len];
            },
        }
    }

    pub fn clear(self: *Identity) void {
        private_key.clear(&self.key);
        self.chain_len = 0;
    }
};

const pkcs8_ed25519_prefix = "\x30\x2e\x02\x01\x00\x30\x05\x06\x03\x2b\x65\x70\x04\x22\x04\x20";
const private_begin = "-----BEGIN PRIVATE KEY-----";
const private_end = "-----END PRIVATE KEY-----";
const private_text_bytes_max = 4096;

pub fn parse_pkcs8_ed25519_pem(source: []const u8) !Key {
    if (source.len > private_text_bytes_max) return error.InputTooLarge;
    const begin = std.mem.indexOf(u8, source, private_begin) orelse return error.InvalidPem;
    const body_start = begin + private_begin.len;
    const end = std.mem.indexOfPos(u8, source, body_start, private_end) orelse
        return error.TruncatedPem;
    var compact: [private_text_bytes_max]u8 = undefined;
    var compact_len: usize = 0;
    for (source[body_start..end]) |byte| {
        if (std.ascii.isWhitespace(byte)) continue;
        compact[compact_len] = byte;
        compact_len += 1;
    }
    var decoded: [64]u8 = undefined;
    const decoder = std.base64.standard.Decoder;
    const length = decoder.calcSizeForSlice(compact[0..compact_len]) catch
        return error.InvalidBase64Padding;
    if (length != pkcs8_ed25519_prefix.len + 32) return error.UnsupportedPrivateKey;
    decoder.decode(decoded[0..length], compact[0..compact_len]) catch
        return error.InvalidBase64Character;
    defer std.crypto.secureZero(u8, &decoded);
    if (!std.mem.eql(u8, decoded[0..pkcs8_ed25519_prefix.len], pkcs8_ed25519_prefix)) {
        return error.UnsupportedPrivateKey;
    }
    const seed = decoded[pkcs8_ed25519_prefix.len..][0..32].*;
    return .{ .ed25519 = try Ed25519.KeyPair.generateDeterministic(seed) };
}

pub const wildcard_name = "*";

pub fn match_torrent_name(leaf: *const certificate.Parsed, expected: []const u8) !void {
    if (try san_matches(leaf.san, expected)) return;
    const common_name = try last_common_name(leaf.subject);
    if (common_name) |name| {
        if (name_matches(name, expected)) return;
    }
    return error.CertificateTorrentNameMismatch;
}

fn name_matches(presented: []const u8, expected: []const u8) bool {
    if (presented.len == 0) return false;
    return std.mem.eql(u8, presented, wildcard_name) or std.mem.eql(u8, presented, expected);
}

fn san_matches(san: []const u8, expected: []const u8) !bool {
    if (san.len == 0) return false;
    const sequence = try der.read(san, 0);
    if (sequence.tag != 0x30 or sequence.end != san.len) return error.InvalidCertificateName;
    var offset = sequence.content_start;
    var count: usize = 0;
    while (offset < sequence.end) {
        if (count == certificate.names_max) return error.TooManyCertificateNames;
        const name = try der.read(san, offset);
        if (name.end > sequence.end) return error.InvalidCertificateName;
        if (name.tag == 0x82 and name_matches(name.content(san), expected)) return true;
        offset = name.end;
        count += 1;
    }
    return false;
}

fn last_common_name(subject: []const u8) !?[]const u8 {
    if (subject.len == 0) return null;
    const sequence = try der.read(subject, 0);
    if (sequence.tag != 0x30 or sequence.end != subject.len) return error.InvalidCertificateName;
    var found: ?[]const u8 = null;
    var offset = sequence.content_start;
    var count: usize = 0;
    while (offset < sequence.end) {
        if (count == certificate.names_max) return error.TooManyCertificateNames;
        const set = try der.read(subject, offset);
        if (set.tag != 0x31 or set.end > sequence.end) return error.InvalidCertificateName;
        var inner = set.content_start;
        while (inner < set.end) {
            const attribute = try der.read(subject, inner);
            if (attribute.tag != 0x30 or attribute.end > set.end) {
                return error.InvalidCertificateName;
            }
            const oid = try der.read(subject, attribute.content_start);
            if (oid.tag != 6 or oid.end > attribute.end) return error.InvalidCertificateName;
            const value = try der.read(subject, oid.end);
            if (value.end != attribute.end) return error.InvalidCertificateName;
            const common_name_oid = "\x55\x04\x03";
            if (std.mem.eql(u8, oid.content(subject), common_name_oid)) {
                found = value.content(subject);
            }
            inner = attribute.end;
            count += 1;
        }
        offset = set.end;
    }
    return found;
}

const factory = @import("../crypto/testing/certificates.zig");

test "TLS peer identity: Ed25519 identity signs and rejects mismatched leaf keys" {
    var bytes: [factory.bytes_max]u8 = undefined;
    const leaf = try factory.create(.{
        .subject = "peer",
        .issuer = "root",
        .subject_seed = @splat(7),
        .issuer_seed = @splat(1),
        .key_usage = 1,
        .dns_name = "torrent",
    }, &bytes);
    const pair = try Ed25519.KeyPair.generateDeterministic(@splat(7));
    var identity = try Identity.init(.{ .ed25519 = pair }, &.{leaf});
    defer identity.clear();
    try std.testing.expectEqual(mutual_wire.scheme_ed25519, identity.scheme());
    var signature: [signature_bytes_max]u8 = undefined;
    const signed = try identity.sign("message", @splat(3), &signature);
    try Ed25519.Signature.fromBytes(signed[0..64].*).verify("message", pair.public_key);
    const other = try Ed25519.KeyPair.generateDeterministic(@splat(8));
    try std.testing.expectError(
        error.TlsIdentityKeyMismatch,
        Identity.init(.{ .ed25519 = other }, &.{leaf}),
    );
    const p256 = EcdsaP256.KeyPair.generate(testing_io);
    try std.testing.expectError(
        error.TlsIdentityKeyMismatch,
        Identity.init(.{ .ecdsa_p256 = p256 }, &.{leaf}),
    );
    const empty = Identity.init(.{ .ed25519 = pair }, &.{});
    try std.testing.expectError(error.CertificateChainEmpty, empty);
}

test "TLS peer identity: libtorrent torrent name matching uses SAN then last CN" {
    var bytes: [factory.bytes_max]u8 = undefined;
    const cases = [_]struct { ?[]const u8, []const u8, []const u8, bool }{
        .{ "my-torrent", "other", "my-torrent", true },
        .{ "*", "other", "anything", true },
        .{ null, "my torrent", "my torrent", true },
        .{ null, "*", "anything", true },
        .{ "other", "my torrent", "my torrent", true },
        .{ "other", "nope", "my torrent", false },
        .{ "My-Torrent", "nope", "my-torrent", false },
    };
    for (cases) |case| {
        const encoded = try factory.create(.{
            .subject = case[1],
            .issuer = "root",
            .subject_seed = @splat(7),
            .issuer_seed = @splat(1),
            .dns_name = case[0],
        }, &bytes);
        const parsed = try certificate.parse(encoded);
        if (case[3]) {
            try match_torrent_name(&parsed, case[2]);
        } else {
            try std.testing.expectError(
                error.CertificateTorrentNameMismatch,
                match_torrent_name(&parsed, case[2]),
            );
        }
    }
}

test "TLS peer identity: PKCS8 Ed25519 private key PEM parses and rejects others" {
    const seed: [32]u8 = @splat(0x42);
    var der_bytes: [48]u8 = undefined;
    @memcpy(der_bytes[0..16], pkcs8_ed25519_prefix);
    der_bytes[16..48].* = seed;
    var text: [64]u8 = undefined;
    const encoded = std.base64.standard.Encoder.encode(&text, &der_bytes);
    var pem: [256]u8 = undefined;
    const source = try std.fmt.bufPrint(&pem, "{s}\n{s}\n{s}\n", .{
        private_begin,
        encoded,
        private_end,
    });
    const key = try parse_pkcs8_ed25519_pem(source);
    const expected = try Ed25519.KeyPair.generateDeterministic(seed);
    try std.testing.expectEqualSlices(
        u8,
        &expected.public_key.toBytes(),
        &key.ed25519.public_key.toBytes(),
    );
    try std.testing.expectError(error.InvalidPem, parse_pkcs8_ed25519_pem("nothing"));
    try std.testing.expectError(error.TruncatedPem, parse_pkcs8_ed25519_pem(private_begin));
    der_bytes[9] = 0x71;
    const changed = std.base64.standard.Encoder.encode(&text, &der_bytes);
    const other = try std.fmt.bufPrint(&pem, "{s}\n{s}\n{s}\n", .{
        private_begin,
        changed,
        private_end,
    });
    try std.testing.expectError(error.UnsupportedPrivateKey, parse_pkcs8_ed25519_pem(other));
}
