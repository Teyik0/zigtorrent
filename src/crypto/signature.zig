const std = @import("std");
const der = @import("der.zig");
const Ed25519 = std.crypto.sign.Ed25519;
const rsa = std.crypto.Certificate.rsa;

pub const message_bytes_max = 16384;
pub const Algorithm = enum {
    ed25519,
    ecdsa_p256_sha256,
    ecdsa_p384_sha384,
    ecdsa_p256_sha384,
    ecdsa_p384_sha256,
    rsa_pkcs1_sha256,
    rsa_pkcs1_sha384,
    rsa_pkcs1_sha512,
    rsa_pss_rsae_sha256,
    rsa_pss_rsae_sha384,
    rsa_pss_rsae_sha512,
};
pub const RsaKey = struct { modulus: []const u8, exponent: []const u8 };
pub const Key = union(enum) {
    ed25519: []const u8,
    ecdsa_p256: []const u8,
    ecdsa_p384: []const u8,
    rsa: RsaKey,
};
pub const Options = struct {
    algorithm: Algorithm,
    key: Key,
    message: []const u8,
    signature: []const u8,
};
pub const Error = error{
    MessageTooLarge,
    AlgorithmKeyMismatch,
    InvalidPublicKey,
    UnsupportedRsaModulus,
    InvalidRsaExponent,
    InvalidSignatureEncoding,
    SignatureMismatch,
};

pub fn verify(options: Options) Error!void {
    if (options.message.len > message_bytes_max) return error.MessageTooLarge;
    switch (options.algorithm) {
        .ed25519 => {
            if (options.key != .ed25519) return error.AlgorithmKeyMismatch;
            return verify_ed25519(options.key.ed25519, options.message, options.signature);
        },
        .ecdsa_p256_sha256 => {
            if (options.key != .ecdsa_p256) return error.AlgorithmKeyMismatch;
            return verify_ecdsa(std.crypto.sign.ecdsa.EcdsaP256Sha256, options);
        },
        .ecdsa_p384_sha384 => {
            if (options.key != .ecdsa_p384) return error.AlgorithmKeyMismatch;
            return verify_ecdsa(std.crypto.sign.ecdsa.EcdsaP384Sha384, options);
        },
        .ecdsa_p256_sha384 => {
            if (options.key != .ecdsa_p256) return error.AlgorithmKeyMismatch;
            return verify_ecdsa(std.crypto.sign.ecdsa.Ecdsa(
                std.crypto.ecc.P256,
                std.crypto.hash.sha2.Sha384,
            ), options);
        },
        .ecdsa_p384_sha256 => {
            if (options.key != .ecdsa_p384) return error.AlgorithmKeyMismatch;
            return verify_ecdsa(std.crypto.sign.ecdsa.Ecdsa(
                std.crypto.ecc.P384,
                std.crypto.hash.sha2.Sha256,
            ), options);
        },
        else => {
            if (options.key != .rsa) return error.AlgorithmKeyMismatch;
            return verify_rsa(options);
        },
    }
}

pub fn validate_key(key: Key) Error!void {
    switch (key) {
        .ed25519 => |bytes| _ = try ed25519_key(bytes),
        .ecdsa_p256 => |bytes| _ = try ecdsa_key(std.crypto.sign.ecdsa.EcdsaP256Sha256, bytes),
        .ecdsa_p384 => |bytes| _ = try ecdsa_key(std.crypto.sign.ecdsa.EcdsaP384Sha384, bytes),
        .rsa => |value| _ = try validate_rsa(value),
    }
}

fn ed25519_key(key: []const u8) Error!Ed25519.PublicKey {
    if (key.len != 32) return error.InvalidPublicKey;
    const Curve = std.crypto.ecc.Edwards25519;
    Curve.rejectNonCanonical(key[0..32].*) catch return error.InvalidPublicKey;
    const point = Curve.fromBytes(key[0..32].*) catch return error.InvalidPublicKey;
    point.rejectUnexpectedSubgroup() catch return error.InvalidPublicKey;
    return Ed25519.PublicKey.fromBytes(key[0..32].*) catch error.InvalidPublicKey;
}

fn verify_ed25519(key: []const u8, message: []const u8, signature: []const u8) Error!void {
    const public_key = try ed25519_key(key);
    if (signature.len != 64) return error.InvalidSignatureEncoding;
    const parsed = Ed25519.Signature.fromBytes(signature[0..64].*);
    parsed.verifyStrict(message, public_key) catch return error.SignatureMismatch;
}

fn ecdsa_key(comptime Scheme: type, bytes: []const u8) Error!Scheme.PublicKey {
    const width = Scheme.Curve.scalar.encoded_length;
    if (bytes.len != 1 + 2 * width or bytes[0] != 4) return error.InvalidPublicKey;
    const key = Scheme.PublicKey.fromSec1(bytes) catch return error.InvalidPublicKey;
    key.p.rejectIdentity() catch return error.InvalidPublicKey;
    return key;
}

fn verify_ecdsa(comptime Scheme: type, options: Options) Error!void {
    const bytes = switch (options.key) {
        .ecdsa_p256 => |key| key,
        .ecdsa_p384 => |key| key,
        else => return error.AlgorithmKeyMismatch,
    };
    const key = try ecdsa_key(Scheme, bytes);
    const raw = try decode_ecdsa(Scheme.Curve, options.signature);
    Scheme.Signature.fromBytes(raw).verify(options.message, key) catch
        return error.SignatureMismatch;
}

fn decode_ecdsa(comptime Curve: type, signature: []const u8) Error![
    2 * Curve.scalar.encoded_length
]u8 {
    const width = Curve.scalar.encoded_length;
    if (signature.len > 2 * width + 8) return error.InvalidSignatureEncoding;
    der.validate(signature) catch return error.InvalidSignatureEncoding;
    const sequence = der.read(signature, 0) catch return error.InvalidSignatureEncoding;
    if (sequence.tag != 0x30) return error.InvalidSignatureEncoding;
    const r = der.read(signature, sequence.content_start) catch
        return error.InvalidSignatureEncoding;
    const s = der.read(signature, r.end) catch return error.InvalidSignatureEncoding;
    if (r.tag != 2 or s.tag != 2 or s.end != sequence.end)
        return error.InvalidSignatureEncoding;
    var result: [2 * width]u8 = @splat(0);
    try decode_integer(r.content(signature), result[0..width]);
    try decode_integer(s.content(signature), result[width..]);
    const first = Curve.scalar.Scalar.fromBytes(result[0..width].*, .big) catch
        return error.InvalidSignatureEncoding;
    const second = Curve.scalar.Scalar.fromBytes(result[width..].*, .big) catch
        return error.InvalidSignatureEncoding;
    if (first.isZero() or second.isZero()) return error.InvalidSignatureEncoding;
    return result;
}

fn decode_integer(encoded: []const u8, output: []u8) Error!void {
    if (encoded.len == 0 or encoded[0] & 0x80 != 0) return error.InvalidSignatureEncoding;
    const bytes = if (encoded[0] == 0) encoded[1..] else encoded;
    if (bytes.len == 0 or bytes.len > output.len) return error.InvalidSignatureEncoding;
    @memcpy(output[output.len - bytes.len ..], bytes);
}

fn validate_rsa(key: RsaKey) Error!rsa.PublicKey {
    switch (key.modulus.len) {
        256, 384, 512 => {},
        else => return error.UnsupportedRsaModulus,
    }
    if (key.modulus[0] & 0x80 == 0) return error.UnsupportedRsaModulus;
    if (key.modulus[key.modulus.len - 1] & 1 == 0) return error.InvalidPublicKey;
    if (key.exponent.len == 0 or key.exponent.len > 4 or key.exponent[0] == 0)
        return error.InvalidRsaExponent;
    var exponent: u32 = 0;
    for (key.exponent) |byte| exponent = (exponent << 8) | byte;
    if (exponent < 3 or exponent & 1 == 0) return error.InvalidRsaExponent;
    return rsa.PublicKey.fromBytes(key.exponent, key.modulus) catch error.InvalidPublicKey;
}

fn verify_rsa(options: Options) Error!void {
    const key = try validate_rsa(options.key.rsa);
    if (options.signature.len != options.key.rsa.modulus.len)
        return error.InvalidSignatureEncoding;
    switch (options.key.rsa.modulus.len) {
        inline 256, 384, 512 => |length| {
            const signature: *const [length]u8 = options.signature[0..length];
            switch (options.algorithm) {
                .rsa_pkcs1_sha256, .rsa_pss_rsae_sha256 => try verify_rsa_hash(
                    length,
                    std.crypto.hash.sha2.Sha256,
                    options,
                    key,
                    signature,
                ),
                .rsa_pkcs1_sha384, .rsa_pss_rsae_sha384 => try verify_rsa_hash(
                    length,
                    std.crypto.hash.sha2.Sha384,
                    options,
                    key,
                    signature,
                ),
                .rsa_pkcs1_sha512, .rsa_pss_rsae_sha512 => try verify_rsa_hash(
                    length,
                    std.crypto.hash.sha2.Sha512,
                    options,
                    key,
                    signature,
                ),
                else => return error.AlgorithmKeyMismatch,
            }
        },
        else => return error.UnsupportedRsaModulus,
    }
}

fn verify_rsa_hash(
    comptime length: usize,
    comptime Hash: type,
    options: Options,
    key: rsa.PublicKey,
    signature: *const [length]u8,
) Error!void {
    switch (options.algorithm) {
        .rsa_pss_rsae_sha256, .rsa_pss_rsae_sha384, .rsa_pss_rsae_sha512 => rsa.PSSSignature.verify(
            length,
            signature,
            options.message,
            key,
            Hash,
        ) catch
            return error.SignatureMismatch,
        else => rsa.PKCS1v1_5Signature.verify(length, signature, options.message, key, Hash) catch
            return error.SignatureMismatch,
    }
}

const vectors = "testing/signature_vectors/";
const fixture_message = @embedFile(vectors ++ "message.bin");
const rsa_algorithms = [_]Algorithm{
    .rsa_pkcs1_sha256,    .rsa_pkcs1_sha384,    .rsa_pkcs1_sha512,
    .rsa_pss_rsae_sha256, .rsa_pss_rsae_sha384, .rsa_pss_rsae_sha512,
};

fn ed_vector() Options {
    return .{
        .algorithm = .ed25519,
        .key = .{ .ed25519 = @embedFile(vectors ++ "ed25519.key") },
        .message = fixture_message,
        .signature = @embedFile(vectors ++ "ed25519.sig"),
    };
}

fn ec_vector(comptime p384: bool) Options {
    return .{
        .algorithm = if (p384) .ecdsa_p384_sha384 else .ecdsa_p256_sha256,
        .key = if (p384)
            .{ .ecdsa_p384 = @embedFile(vectors ++ "p384.key") }
        else
            .{ .ecdsa_p256 = @embedFile(vectors ++ "p256.key") },
        .message = fixture_message,
        .signature = @embedFile(vectors ++ (if (p384) "p384.sig" else "p256.sig")),
    };
}

fn rsa_vector(comptime bits: usize, comptime algorithm: Algorithm) Options {
    const prefix = vectors ++ std.fmt.comptimePrint("rsa{d}", .{bits});
    const suffix = switch (algorithm) {
        .rsa_pkcs1_sha256 => ".pkcs1.sha256.sig",
        .rsa_pkcs1_sha384 => ".pkcs1.sha384.sig",
        .rsa_pkcs1_sha512 => ".pkcs1.sha512.sig",
        .rsa_pss_rsae_sha256 => ".pss.sha256.sig",
        .rsa_pss_rsae_sha384 => ".pss.sha384.sig",
        .rsa_pss_rsae_sha512 => ".pss.sha512.sig",
        else => @compileError("RSA fixture requires an RSA algorithm"),
    };
    return .{
        .algorithm = algorithm,
        .key = .{ .rsa = .{
            .modulus = @embedFile(prefix ++ ".modulus"),
            .exponent = @embedFile(prefix ++ ".exponent"),
        } },
        .message = fixture_message,
        .signature = @embedFile(prefix ++ suffix),
    };
}

fn check_vector(options: Options) !void {
    try verify(options);
    var altered = options;
    var changed_message: [128]u8 = undefined;
    @memcpy(changed_message[0..options.message.len], options.message);
    changed_message[0] ^= 1;
    altered.message = changed_message[0..options.message.len];
    try std.testing.expectError(error.SignatureMismatch, verify(altered));
    var changed_signature: [512]u8 = undefined;
    @memcpy(changed_signature[0..options.signature.len], options.signature);
    changed_signature[options.signature.len - 1] ^= 1;
    altered = options;
    altered.signature = changed_signature[0..options.signature.len];
    if (verify(altered)) |_| return error.TestUnexpectedResult else |err| {
        try std.testing.expect(err == error.SignatureMismatch or
            err == error.InvalidSignatureEncoding);
    }
}

test "signature: independent Node fixtures verify all nine algorithms and three RSA sizes" {
    try check_vector(ed_vector());
    try check_vector(ec_vector(false));
    try check_vector(ec_vector(true));
    inline for ([_]usize{ 2048, 3072, 4096 }) |bits| {
        inline for (rsa_algorithms) |algorithm| try check_vector(rsa_vector(bits, algorithm));
    }
}

test "signature: key algorithm mismatch message and signature capacities reject explicitly" {
    var options = ed_vector();
    options.algorithm = .rsa_pss_rsae_sha256;
    try std.testing.expectError(error.AlgorithmKeyMismatch, verify(options));
    options = ec_vector(false);
    options.key = ec_vector(true).key;
    try std.testing.expectError(error.AlgorithmKeyMismatch, verify(options));
    options = ed_vector();
    var large: [message_bytes_max + 1]u8 = @splat(0);
    options.message = &large;
    try std.testing.expectError(error.MessageTooLarge, verify(options));
    options = ed_vector();
    options.signature = options.signature[0..63];
    try std.testing.expectError(error.InvalidSignatureEncoding, verify(options));
    options = rsa_vector(2048, .rsa_pss_rsae_sha256);
    options.signature = options.signature[0..255];
    try std.testing.expectError(error.InvalidSignatureEncoding, verify(options));
}

test "signature: hostile Ed25519 and EC public points reject before signature verification" {
    var options = ed_vector();
    const zero: [97]u8 = @splat(0);
    options.key = .{ .ed25519 = zero[0..32] };
    try std.testing.expectError(error.InvalidPublicKey, verify(options));
    const noncanonical: [32]u8 = @splat(0xff);
    options.key = .{ .ed25519 = &noncanonical };
    try std.testing.expectError(error.InvalidPublicKey, verify(options));
    inline for ([_]bool{ false, true }) |p384| {
        options = ec_vector(p384);
        options.key = if (p384) .{ .ecdsa_p384 = &zero } else .{ .ecdsa_p256 = zero[0..65] };
        try std.testing.expectError(error.InvalidPublicKey, verify(options));
        var invalid = zero;
        invalid[0] = 4;
        options.key = if (p384)
            .{ .ecdsa_p384 = &invalid }
        else
            .{ .ecdsa_p256 = invalid[0..65] };
        try std.testing.expectError(error.InvalidPublicKey, verify(options));
        options.key = if (p384)
            .{ .ecdsa_p384 = invalid[0..49] }
        else
            .{ .ecdsa_p256 = invalid[0..33] };
        try std.testing.expectError(error.InvalidPublicKey, verify(options));
    }
}

test "signature: ECDSA DER positivity minimal integers and curve order are mandatory" {
    const malformed = [_][]const u8{
        "",
        "\x30\x00",
        "\x30\x06\x02\x01\x00\x02\x01\x01",
        "\x30\x06\x02\x01\x80\x02\x01\x01",
        "\x30\x07\x02\x02\x00\x01\x02\x01\x01",
        "\x30\x06\x02\x01\x01\x02\x01\x01\x00",
        "\x30\x81\x06\x02\x01\x01\x02\x01\x01",
        "\x30\x80\x02\x01\x01\x02\x01\x01\x00\x00",
    };
    inline for ([_]bool{ false, true }) |p384| {
        var options = ec_vector(p384);
        for (malformed) |encoded| {
            options.signature = encoded;
            try std.testing.expectError(error.InvalidSignatureEncoding, verify(options));
        }
        const Curve = if (p384) std.crypto.ecc.P384 else std.crypto.ecc.P256;
        const width = Curve.scalar.encoded_length;
        var encoded: [2 * width + 8]u8 = @splat(0xff);
        encoded[0..5].* = .{ 0x30, width + 6, 2, width + 1, 0 };
        std.mem.writeInt(
            @Int(.unsigned, width * 8),
            encoded[5..][0..width],
            Curve.scalar.field_order,
            .big,
        );
        encoded[5 + width ..][0..3].* = .{ 2, 1, 1 };
        options.signature = encoded[0 .. width + 8];
        try std.testing.expectError(error.InvalidSignatureEncoding, verify(options));
    }
}

test "signature: RSA exact bit sizes odd modulus and canonical bounded exponent are mandatory" {
    var options = rsa_vector(2048, .rsa_pss_rsae_sha256);
    var modulus: [513]u8 = @splat(0xff);
    for ([_]usize{ 0, 128, 255, 257, 383, 385, 511, 513 }) |length| {
        options.key.rsa.modulus = modulus[0..length];
        try std.testing.expectError(error.UnsupportedRsaModulus, verify(options));
    }
    modulus[0] = 0x7f;
    options.key.rsa.modulus = modulus[0..256];
    try std.testing.expectError(error.UnsupportedRsaModulus, verify(options));
    modulus[0] = 0x80;
    modulus[255] = 0;
    try std.testing.expectError(error.InvalidPublicKey, verify(options));
    options = rsa_vector(2048, .rsa_pss_rsae_sha256);
    const bad_exponents = [_][]const u8{
        &.{},             &.{0},               &.{1}, &.{2}, &.{4},
        &.{ 0, 1, 0, 1 }, &.{ 1, 0, 0, 0, 1 },
    };
    for (bad_exponents) |exponent| {
        options.key.rsa.exponent = exponent;
        try std.testing.expectError(error.InvalidRsaExponent, verify(options));
    }
    options.key.rsa.exponent = &.{ 0xff, 0xff, 0xff, 0xff };
    try std.testing.expectError(error.SignatureMismatch, verify(options));
}

const StackCheck = struct {
    failure: ?anyerror = null,

    fn run(self: *StackCheck) void {
        self.check() catch |err| {
            self.failure = err;
        };
    }

    fn check(_: *StackCheck) !void {
        try verify(ed_vector());
        try verify(ec_vector(false));
        try verify(ec_vector(true));
        inline for (rsa_algorithms) |algorithm| try verify(rsa_vector(4096, algorithm));
    }
};

test "signature: fixed verification fits a 256 KiB worker stack" {
    var task: StackCheck = .{};
    const thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, StackCheck.run, .{&task});
    thread.join();
    if (task.failure) |err| return err;
}

fn fuzz_signature(_: void, smith: *std.testing.Smith) !void {
    var options = switch (smith.index(5)) {
        0 => ed_vector(),
        1 => ec_vector(false),
        2 => ec_vector(true),
        3 => rsa_vector(2048, .rsa_pkcs1_sha256),
        else => rsa_vector(2048, .rsa_pss_rsae_sha512),
    };
    var signature: [513]u8 = @splat(0);
    @memcpy(signature[0..options.signature.len], options.signature);
    var key: [513]u8 = @splat(0);
    const original = switch (options.key) {
        .ed25519, .ecdsa_p256, .ecdsa_p384 => |bytes| bytes,
        .rsa => |value| value.modulus,
    };
    @memcpy(key[0..original.len], original);
    switch (smith.index(5)) {
        0 => {
            signature[smith.index(signature.len)] ^= smith.value(u8);
            options.signature = signature[0..smith.index(signature.len + 1)];
        },
        1 => {
            key[smith.index(key.len)] ^= smith.value(u8);
            const bytes = key[0..smith.index(key.len + 1)];
            switch (options.key) {
                .ed25519 => options.key = .{ .ed25519 = bytes },
                .ecdsa_p256 => options.key = .{ .ecdsa_p256 = bytes },
                .ecdsa_p384 => options.key = .{ .ecdsa_p384 = bytes },
                .rsa => options.key.rsa.modulus = bytes,
            }
        },
        2 => {
            if (options.key == .rsa) {
                key[0..4].* = smith.value([4]u8);
                options.key.rsa.exponent = key[0..smith.index(6)];
            }
        },
        3 => options.algorithm = smith.value(Algorithm),
        else => {},
    }
    verify(options) catch return;
    try std.testing.expect(options.signature.len <= 512);
}

test "signature: bounded hostile key and signature fuzz" {
    try std.testing.fuzz({}, fuzz_signature, .{});
}

test "signature: independent key admission does not require a signature" {
    try validate_key(ed_vector().key);
    try validate_key(ec_vector(false).key);
    try validate_key(ec_vector(true).key);
    inline for ([_]usize{ 2048, 3072, 4096 }) |bits| {
        try validate_key(rsa_vector(bits, .rsa_pkcs1_sha256).key);
    }
    try std.testing.expectError(error.InvalidPublicKey, validate_key(.{ .ed25519 = &.{} }));
    try std.testing.expectError(error.InvalidPublicKey, validate_key(.{ .ecdsa_p256 = &.{} }));
    try std.testing.expectError(error.InvalidPublicKey, validate_key(.{ .ecdsa_p384 = &.{} }));
    var key = rsa_vector(2048, .rsa_pkcs1_sha256).key;
    key.rsa.exponent = &.{1};
    try std.testing.expectError(error.InvalidRsaExponent, validate_key(key));
    key.rsa = .{ .modulus = &.{}, .exponent = &.{3} };
    try std.testing.expectError(error.UnsupportedRsaModulus, validate_key(key));
}
