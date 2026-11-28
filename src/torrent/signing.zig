const std = @import("std");
const bencode = @import("../bencode.zig");
const signature = @import("../crypto/signature.zig");
const certificate = @import("../crypto/certificate.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const rsa = std.crypto.Certificate.rsa;
const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;
const EcdsaP384 = std.crypto.sign.ecdsa.EcdsaP384Sha384;

pub const signatures_max = 32;
pub const signer_bytes_max = 255;
pub const signature_bytes_max = 512;
pub const certificate_bytes_max = certificate.bytes_max;

pub const Algorithm = enum {
    ed25519,
    ecdsa_p256_sha256,
    ecdsa_p384_sha384,
    rsa_pkcs1_sha1,
    rsa_pkcs1_sha256,
};

pub const Entry = struct {
    signer: bencode.Span,
    signature: bencode.Span,
    certificate: bencode.Span = .{},
    info: bencode.Span = .{},
};

pub const Signatures = struct {
    source: []const u8,
    info: bencode.Span,
    entries: []const Entry,

    pub fn find(self: Signatures, signer: []const u8) ?Entry {
        for (self.entries) |entry| {
            if (std.mem.eql(u8, self.bytes(entry.signer), signer)) return entry;
        }
        return null;
    }

    pub fn signed_parts(self: Signatures, entry: Entry) [2][]const u8 {
        return .{ self.bytes(self.info), self.bytes(entry.info) };
    }

    pub fn bytes(self: Signatures, span: bencode.Span) []const u8 {
        if (span.start > span.end or span.end > self.source.len) return &.{};
        return self.source[span.start..span.end];
    }
};

pub const KeyTrust = struct { algorithm: Algorithm, key: signature.Key };
pub const AnchorTrust = struct {
    algorithm: Algorithm,
    anchor_der: []const u8,
    now_sec: u64,
};
pub const Trust = union(enum) {
    key: KeyTrust,
    anchor: AnchorTrust,
};

pub const Verified = struct {
    signer: []const u8,
    trusted_by: enum { key, anchor, anchor_itself },
    public_key: signature.Key,
};

pub fn parse(source: []const u8, nodes: []bencode.Node, entries: []Entry) !Signatures {
    const tree = try bencode.parse_with_buffer(source, nodes, .{
        .dict_keys_max = bencode.dict_keys_limit,
    });
    const root = tree.root() orelse return error.InvalidMetainfo;
    if (root.data != .dict) return error.InvalidMetainfo;
    const info_index = tree.get(tree.root_index, "info") orelse return error.MissingField;
    const info = tree.get_node(info_index) orelse return error.InvalidMetainfo;
    if (info.data != .dict) return error.InvalidMetainfo;
    const result: Signatures = .{ .source = source, .info = info.raw, .entries = entries[0..0] };
    const index = tree.get(tree.root_index, "signatures") orelse return result;
    const dictionary = tree.get_node(index) orelse return error.InvalidSignatures;
    if (dictionary.data != .dict) return error.InvalidSignatures;
    if (dictionary.child_count > signatures_max) return error.TooManySignatures;
    if (dictionary.child_count > entries.len) return error.BufferTooSmall;
    var current = dictionary.first_child;
    for (0..dictionary.child_count) |position| {
        const node = tree.get_node(current) orelse return error.InvalidSignatures;
        entries[position] = try parse_entry(tree, current, node);
        current = node.next_sibling;
    }
    return .{ .source = source, .info = info.raw, .entries = entries[0..dictionary.child_count] };
}

fn parse_entry(tree: bencode.Tree, index: bencode.NodeIndex, node: bencode.Node) !Entry {
    const signer = tree.bytes(node.key) orelse return error.InvalidSigner;
    if (signer.len == 0 or signer.len > signer_bytes_max or
        !std.unicode.utf8ValidateSlice(signer)) return error.InvalidSigner;
    for (signer) |byte| if (byte < 32 or byte == 127) return error.InvalidSigner;
    if (node.data != .dict) return error.InvalidSignatures;
    var entry: Entry = .{
        .signer = node.key,
        .signature = try string(tree, index, "signature", signature_bytes_max),
    };
    if (entry.signature.start == entry.signature.end) return error.InvalidSignatureEncoding;
    if (tree.get(index, "certificate") != null) {
        entry.certificate = try string(tree, index, "certificate", certificate_bytes_max);
        if (entry.certificate.start == entry.certificate.end) return error.InvalidCertificate;
    }
    if (tree.get(index, "info")) |info_index| {
        const info = tree.get_node(info_index) orelse return error.InvalidSignatures;
        if (info.data != .dict) return error.InvalidSignatures;
        entry.info = info.raw;
    }
    return entry;
}

fn string(
    tree: bencode.Tree,
    dictionary: bencode.NodeIndex,
    key: []const u8,
    bytes_max: usize,
) !bencode.Span {
    const index = tree.get(dictionary, key) orelse return error.MissingField;
    const node = tree.get_node(index) orelse return error.InvalidSignatures;
    if (node.data != .string) return error.InvalidFieldType;
    const span = node.data.string;
    if (span.end - span.start > bytes_max) return error.InputTooLarge;
    return span;
}

pub fn verify(signatures: Signatures, signer: []const u8, trust: Trust) !Verified {
    const entry = signatures.find(signer) orelse return error.SignerNotFound;
    return verify_entry(signatures, entry, trust);
}

pub fn verify_entry(signatures: Signatures, entry: Entry, trust: Trust) !Verified {
    const parts = signatures.signed_parts(entry);
    const signer = signatures.bytes(entry.signer);
    const raw_signature = signatures.bytes(entry.signature);
    switch (trust) {
        .key => |value| {
            try verify_message(value.algorithm, value.key, &parts, raw_signature);
            return .{ .signer = signer, .trusted_by = .key, .public_key = value.key };
        },
        .anchor => |value| {
            const resolved = try anchored_key(signatures.bytes(entry.certificate), value);
            try verify_message(value.algorithm, resolved.key, &parts, raw_signature);
            return .{
                .signer = signer,
                .trusted_by = if (resolved.itself) .anchor_itself else .anchor,
                .public_key = resolved.key,
            };
        },
    }
}

const ResolvedKey = struct { key: signature.Key, itself: bool };

fn anchored_key(certificate_der: []const u8, trust: AnchorTrust) !ResolvedKey {
    const anchor = try certificate.parse_anchor(trust.anchor_der);
    try signature.validate_key(anchor.public_key);
    try valid_time(anchor.not_before_sec, anchor.not_after_sec, trust.now_sec);
    if (certificate_der.len == 0) return error.MissingCertificate;
    if (std.mem.eql(u8, certificate_der, trust.anchor_der))
        return .{ .key = anchor.public_key, .itself = true };
    if (!anchor.basic_constraints_present or !anchor.is_ca)
        return error.CertificateAuthorityRequired;
    if (anchor.key_usage) |usage| {
        if (usage & certificate.key_cert_sign == 0) return error.CertificateKeyUsageInvalid;
    }
    const leaf = try certificate.parse(certificate_der);
    try signature.validate_key(leaf.public_key);
    try valid_time(leaf.not_before_sec, leaf.not_after_sec, trust.now_sec);
    if (leaf.key_usage) |usage| {
        if (usage & certificate.digital_signature == 0) return error.CertificateKeyUsageInvalid;
    }
    if (!std.mem.eql(u8, leaf.issuer, anchor.subject)) return error.CertificateIssuerMismatch;
    const algorithm = try certificate.verification_algorithm(
        leaf.signature_algorithm,
        anchor.public_key,
    );
    signature.verify(.{
        .algorithm = algorithm,
        .key = anchor.public_key,
        .message = leaf.tbs,
        .signature = leaf.signature,
    }) catch return error.CertificateSignatureInvalid;
    return .{ .key = leaf.public_key, .itself = false };
}

fn valid_time(not_before_sec: u64, not_after_sec: u64, now_sec: u64) !void {
    if (now_sec < not_before_sec) return error.CertificateNotYetValid;
    if (now_sec > not_after_sec) return error.CertificateExpired;
}

pub fn verify_message(
    algorithm: Algorithm,
    key: signature.Key,
    parts: []const []const u8,
    raw_signature: []const u8,
) !void {
    signature.validate_key(key) catch return error.InvalidPublicKey;
    switch (algorithm) {
        .ed25519 => {
            if (key != .ed25519) return error.AlgorithmKeyMismatch;
            try verify_ed25519(key.ed25519, parts, raw_signature);
        },
        .ecdsa_p256_sha256 => {
            if (key != .ecdsa_p256) return error.AlgorithmKeyMismatch;
            try verify_ecdsa(EcdsaP256, key.ecdsa_p256, parts, raw_signature);
        },
        .ecdsa_p384_sha384 => {
            if (key != .ecdsa_p384) return error.AlgorithmKeyMismatch;
            try verify_ecdsa(EcdsaP384, key.ecdsa_p384, parts, raw_signature);
        },
        .rsa_pkcs1_sha1 => {
            if (key != .rsa) return error.AlgorithmKeyMismatch;
            try verify_rsa(std.crypto.hash.Sha1, key.rsa, parts, raw_signature);
        },
        .rsa_pkcs1_sha256 => {
            if (key != .rsa) return error.AlgorithmKeyMismatch;
            try verify_rsa(std.crypto.hash.sha2.Sha256, key.rsa, parts, raw_signature);
        },
    }
}

fn verify_ed25519(key: []const u8, parts: []const []const u8, raw: []const u8) !void {
    if (raw.len != Ed25519.Signature.encoded_length) return error.InvalidSignatureEncoding;
    const public_key = Ed25519.PublicKey.fromBytes(key[0..32].*) catch
        return error.InvalidPublicKey;
    const parsed = Ed25519.Signature.fromBytes(raw[0..Ed25519.Signature.encoded_length].*);
    var verifier = parsed.verifier(public_key) catch return error.SignatureMismatch;
    for (parts) |part| verifier.update(part);
    verifier.verifyStrict() catch return error.SignatureMismatch;
}

fn verify_ecdsa(
    comptime Scheme: type,
    key: []const u8,
    parts: []const []const u8,
    raw: []const u8,
) !void {
    if (raw.len > Scheme.Signature.der_encoded_length_max) return error.InvalidSignatureEncoding;
    const public_key = Scheme.PublicKey.fromSec1(key) catch return error.InvalidPublicKey;
    const parsed = Scheme.Signature.fromDer(raw) catch return error.InvalidSignatureEncoding;
    var verifier = parsed.verifier(public_key) catch return error.SignatureMismatch;
    for (parts) |part| verifier.update(part);
    verifier.verify() catch return error.SignatureMismatch;
}

fn verify_rsa(
    comptime Hash: type,
    key: signature.RsaKey,
    parts: []const []const u8,
    raw: []const u8,
) !void {
    if (raw.len != key.modulus.len) return error.InvalidSignatureEncoding;
    const public_key = rsa.PublicKey.fromBytes(key.exponent, key.modulus) catch
        return error.InvalidPublicKey;
    switch (key.modulus.len) {
        inline 256, 384, 512 => |length| {
            rsa.PKCS1v1_5Signature.concatVerify(
                length,
                raw[0..length],
                parts,
                public_key,
                Hash,
            ) catch return error.SignatureMismatch;
        },
        else => return error.UnsupportedRsaModulus,
    }
}

const test_info = "d6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaae";

fn signed_torrent(
    output: []u8,
    signer: []const u8,
    certificate_der: []const u8,
    extra: []const u8,
    raw_signature: []const u8,
) ![]u8 {
    var writer: std.Io.Writer = .fixed(output);
    try writer.writeAll("d4:info" ++ test_info ++ "10:signaturesd");
    try writer.print("{d}:{s}d", .{ signer.len, signer });
    if (certificate_der.len != 0) {
        try writer.print("11:certificate{d}:", .{certificate_der.len});
        try writer.writeAll(certificate_der);
    }
    if (extra.len != 0) try writer.print("4:info{s}", .{extra});
    try writer.print("9:signature{d}:", .{raw_signature.len});
    try writer.writeAll(raw_signature);
    try writer.writeAll("eee");
    return writer.buffered();
}

fn ed25519_signature(seed: u8, extra: []const u8) ![64]u8 {
    const pair = try Ed25519.KeyPair.generateDeterministic(@splat(seed));
    var message: [256]u8 = undefined;
    @memcpy(message[0..test_info.len], test_info);
    @memcpy(message[test_info.len..][0..extra.len], extra);
    return (try pair.sign(message[0 .. test_info.len + extra.len], null)).toBytes();
}

test "signing: Ed25519 signature covers info and signature info and rejects tampering" {
    const extra = "d7:commenti1ee";
    const raw = try ed25519_signature(7, extra);
    var bytes: [1024]u8 = undefined;
    const source = try signed_torrent(&bytes, "com.example", "", extra, &raw);
    var nodes: [64]bencode.Node = undefined;
    var entries: [4]Entry = undefined;
    const signatures = try parse(source, &nodes, &entries);
    try std.testing.expectEqual(@as(usize, 1), signatures.entries.len);
    const pair = try Ed25519.KeyPair.generateDeterministic(@splat(7));
    const public_key = pair.public_key.toBytes();
    const trust: Trust = .{ .key = .{ .algorithm = .ed25519, .key = .{ .ed25519 = &public_key } } };
    const verified = try verify(signatures, "com.example", trust);
    try std.testing.expectEqualStrings("com.example", verified.signer);
    try std.testing.expectError(error.SignerNotFound, verify(signatures, "org.other", trust));
    const info_offset = std.mem.indexOf(u8, source, "aaaa").?;
    source[info_offset] ^= 1;
    try std.testing.expectError(error.SignatureMismatch, verify(signatures, "com.example", trust));
    source[info_offset] ^= 1;
    const extra_offset = std.mem.indexOf(u8, source, "commenti1").? + 8;
    source[extra_offset] = '2';
    try std.testing.expectError(error.SignatureMismatch, verify(signatures, "com.example", trust));
    source[extra_offset] = '1';
    const other = try Ed25519.KeyPair.generateDeterministic(@splat(8));
    const other_key = other.public_key.toBytes();
    const wrong: Trust = .{ .key = .{ .algorithm = .ed25519, .key = .{ .ed25519 = &other_key } } };
    try std.testing.expectError(error.SignatureMismatch, verify(signatures, "com.example", wrong));
    const mismatch: Trust = .{ .key = .{
        .algorithm = .ecdsa_p256_sha256,
        .key = .{ .ed25519 = &public_key },
    } };
    try std.testing.expectError(
        error.AlgorithmKeyMismatch,
        verify(signatures, "com.example", mismatch),
    );
}

test "signing: ECDSA P-256 DER signatures stream across both signed parts" {
    const pair = try EcdsaP256.KeyPair.generateDeterministic(@splat(3));
    var signer = try pair.signer(null);
    signer.update(test_info);
    const raw = try signer.finalize();
    var der: [EcdsaP256.Signature.der_encoded_length_max]u8 = undefined;
    var bytes: [1024]u8 = undefined;
    const source = try signed_torrent(&bytes, "org.example", "", "", raw.toDer(&der));
    var nodes: [64]bencode.Node = undefined;
    var entries: [4]Entry = undefined;
    const signatures = try parse(source, &nodes, &entries);
    const key = pair.public_key.toUncompressedSec1();
    const trust: Trust = .{ .key = .{
        .algorithm = .ecdsa_p256_sha256,
        .key = .{ .ecdsa_p256 = &key },
    } };
    _ = try verify(signatures, "org.example", trust);
    source[std.mem.indexOf(u8, source, "lengthi3").? + 7] = '4';
    try std.testing.expectError(error.SignatureMismatch, verify(signatures, "org.example", trust));
}

test "signing: certificate issued by a trusted anchor authorizes the torrent signature" {
    const factory = @import("../crypto/testing/certificates.zig");
    var anchor_bytes: [factory.bytes_max]u8 = undefined;
    const anchor = try factory.create(.{
        .subject = "Example Root",
        .issuer = "Example Root",
        .subject_seed = @splat(1),
        .issuer_seed = @splat(1),
        .is_ca = true,
        .key_usage = certificate.key_cert_sign,
    }, &anchor_bytes);
    var leaf_bytes: [factory.bytes_max]u8 = undefined;
    const leaf = try factory.create(.{
        .subject = "Example Publisher",
        .issuer = "Example Root",
        .subject_seed = @splat(9),
        .issuer_seed = @splat(1),
        .key_usage = certificate.digital_signature,
    }, &leaf_bytes);
    const raw = try ed25519_signature(9, "");
    var bytes: [4096]u8 = undefined;
    const source = try signed_torrent(&bytes, "com.example", leaf, "", &raw);
    var nodes: [64]bencode.Node = undefined;
    var entries: [4]Entry = undefined;
    const signatures = try parse(source, &nodes, &entries);
    var trust: Trust = .{ .anchor = .{
        .algorithm = .ed25519,
        .anchor_der = anchor,
        .now_sec = 1800000000,
    } };
    const verified = try verify(signatures, "com.example", trust);
    try std.testing.expectEqual(.anchor, verified.trusted_by);
    trust.anchor.now_sec = 2000000000;
    try std.testing.expectError(error.CertificateExpired, verify(signatures, "com.example", trust));
    trust.anchor.now_sec = 1800000000;
    trust.anchor.anchor_der = leaf;
    if (verify(signatures, "com.example", trust)) |result| {
        try std.testing.expectEqual(.anchor_itself, result.trusted_by);
    } else |err| return err;
    var forged: [factory.bytes_max]u8 = undefined;
    const imposter = try factory.create(.{
        .subject = "Example Publisher",
        .issuer = "Example Root",
        .subject_seed = @splat(9),
        .issuer_seed = @splat(2),
    }, &forged);
    const forged_source = try signed_torrent(&bytes, "com.example", imposter, "", &raw);
    const forged_signatures = try parse(forged_source, &nodes, &entries);
    trust.anchor.anchor_der = anchor;
    try std.testing.expectError(
        error.CertificateSignatureInvalid,
        verify(forged_signatures, "com.example", trust),
    );
}

test "signing: RSA PKCS1 SHA256 vector verifies when split across message parts" {
    const vectors = "../crypto/testing/signature_vectors/";
    const message = @embedFile(vectors ++ "message.bin");
    const key: signature.Key = .{ .rsa = .{
        .modulus = @embedFile(vectors ++ "rsa2048.modulus"),
        .exponent = @embedFile(vectors ++ "rsa2048.exponent"),
    } };
    const raw = @embedFile(vectors ++ "rsa2048.pkcs1.sha256.sig");
    const split = message.len / 2;
    const parts = [_][]const u8{ message[0..split], message[split..] };
    try verify_message(.rsa_pkcs1_sha256, key, &parts, raw);
    try std.testing.expectError(
        error.SignatureMismatch,
        verify_message(.rsa_pkcs1_sha1, key, &parts, raw),
    );
    try std.testing.expectError(
        error.InvalidSignatureEncoding,
        verify_message(.rsa_pkcs1_sha256, key, &parts, raw[1..]),
    );
}

test "signing: hostile signature dictionaries fail explicitly" {
    var nodes: [64]bencode.Node = undefined;
    var entries: [2]Entry = undefined;
    const prefix = "d4:info" ++ test_info ++ "10:signatures";
    const Case = struct { source: []const u8, expected: anyerror };
    for ([_]Case{
        .{ .source = prefix ++ "i1ee", .expected = error.InvalidSignatures },
        .{ .source = prefix ++ "d1:ai1eee", .expected = error.InvalidSignatures },
        .{ .source = prefix ++ "d1:adeee", .expected = error.MissingField },
        .{
            .source = prefix ++ "d1:ad9:signature0:eee",
            .expected = error.InvalidSignatureEncoding,
        },
        .{ .source = prefix ++ "d1:ad9:signaturei1eeee", .expected = error.InvalidFieldType },
        .{ .source = prefix ++ "d0:d9:signature1:xeee", .expected = error.InvalidSigner },
        .{
            .source = prefix ++ "d1:ad4:infoi1e9:signature1:xeee",
            .expected = error.InvalidSignatures,
        },
        .{
            .source = prefix ++ "d1:ad11:certificate0:9:signature1:xeee",
            .expected = error.InvalidCertificate,
        },
        .{ .source = "d10:signaturesdee", .expected = error.MissingField },
        .{
            .source = prefix ++ "d1:ad9:signature1:xe1:bd9:signature1:xe1:cd9:signature1:xeee",
            .expected = error.BufferTooSmall,
        },
    }) |case| {
        try std.testing.expectError(case.expected, parse(case.source, &nodes, &entries));
    }
    const unsigned = try parse("d4:info" ++ test_info ++ "e", &nodes, &entries);
    try std.testing.expectEqual(@as(usize, 0), unsigned.entries.len);
}
