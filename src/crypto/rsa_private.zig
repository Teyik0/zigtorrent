const std = @import("std");
const der = @import("der.zig");
const signature = @import("signature.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;
const Modulus = std.crypto.ff.Modulus(modulus_bits_max);
const Fe = Modulus.Fe;
const Uint = std.crypto.ff.Uint(modulus_bits_max);

pub const modulus_bits_max = 4096;
pub const modulus_bytes_max = modulus_bits_max / 8;
pub const prime_bytes_max = modulus_bytes_max / 2;
pub const exponent_bytes_max = 4;
pub const salt_bytes = Sha256.digest_length;

pub const Error = error{
    RsaPrivateKeyInvalid,
    UnsupportedRsaPrivateKey,
    RsaPrivateKeyInconsistent,
    RsaSignatureFault,
    BufferTooSmall,
};

const sha256_digest_info = "\x30\x31\x30\x0d\x06\x09\x60\x86\x48\x01\x65" ++
    "\x03\x04\x02\x01\x05\x00\x04\x20";
const consistency_message = "zigtorrent rsa private key consistency";

fn Bytes(comptime capacity: usize) type {
    return struct {
        bytes: [capacity]u8 = @splat(0),
        len: u16 = 0,

        const Self = @This();

        fn assign(self: *Self, value: []const u8) Error!void {
            if (value.len == 0 or value.len > capacity) return error.RsaPrivateKeyInvalid;
            @memcpy(self.bytes[0..value.len], value);
            self.len = @intCast(value.len);
        }

        fn slice(self: *const Self) []const u8 {
            return self.bytes[0..self.len];
        }
    };
}

pub const PrivateKey = struct {
    modulus: Bytes(modulus_bytes_max) = .{},
    exponent: Bytes(exponent_bytes_max) = .{},
    prime_p: Bytes(prime_bytes_max) = .{},
    prime_q: Bytes(prime_bytes_max) = .{},
    exponent_p: Bytes(prime_bytes_max) = .{},
    exponent_q: Bytes(prime_bytes_max) = .{},
    coefficient: Bytes(prime_bytes_max) = .{},

    pub fn from_pkcs1_der(source: []const u8) Error!PrivateKey {
        const sequence = der.read(source, 0) catch return error.RsaPrivateKeyInvalid;
        if (sequence.tag != 0x30 or sequence.end != source.len) return error.RsaPrivateKeyInvalid;
        var reader: IntegerReader = .{
            .source = source,
            .offset = sequence.content_start,
            .end = sequence.end,
        };
        const version = try reader.next();
        if (version.len != 0) return error.UnsupportedRsaPrivateKey;
        var result: PrivateKey = .{};
        errdefer result.clear();
        try result.modulus.assign(try reader.next());
        try result.exponent.assign(try reader.next());
        _ = try reader.next();
        try result.prime_p.assign(try reader.next());
        try result.prime_q.assign(try reader.next());
        try result.exponent_p.assign(try reader.next());
        try result.exponent_q.assign(try reader.next());
        try result.coefficient.assign(try reader.next());
        if (reader.offset != reader.end) return error.RsaPrivateKeyInvalid;
        try result.validate_public();
        try result.check_consistency();
        return result;
    }

    fn validate_public(self: *const PrivateKey) Error!void {
        signature.validate_key(.{ .rsa = self.public_key() }) catch
            return error.UnsupportedRsaPrivateKey;
        const prime_len = @as(usize, self.prime_p.len) + self.prime_q.len;
        if (prime_len > self.modulus.len or prime_len + 1 < self.modulus.len) {
            return error.RsaPrivateKeyInvalid;
        }
    }

    fn check_consistency(self: *const PrivateKey) Error!void {
        var output: [modulus_bytes_max]u8 = undefined;
        _ = self.sign_pkcs1v15_sha256(consistency_message, &output) catch |err| switch (err) {
            error.RsaSignatureFault => return error.RsaPrivateKeyInconsistent,
            else => return err,
        };
    }

    pub fn public_key(self: *const PrivateKey) signature.RsaKey {
        return .{ .modulus = self.modulus.slice(), .exponent = self.exponent.slice() };
    }

    pub fn modulus_len(self: *const PrivateKey) usize {
        return self.modulus.len;
    }

    pub fn sign_pss_sha256(
        self: *const PrivateKey,
        message: []const u8,
        salt: [salt_bytes]u8,
        output: []u8,
    ) Error![]const u8 {
        const length = self.modulus.len;
        if (output.len < length) return error.BufferTooSmall;
        var encoded: [modulus_bytes_max]u8 = undefined;
        encode_pss_sha256(message, salt, encoded[0..length]);
        try self.private_operation(encoded[0..length], output[0..length]);
        try self.require_valid(.rsa_pss_rsae_sha256, message, output[0..length]);
        return output[0..length];
    }

    pub fn sign_pkcs1v15_sha256(
        self: *const PrivateKey,
        message: []const u8,
        output: []u8,
    ) Error![]const u8 {
        const length = self.modulus.len;
        if (output.len < length) return error.BufferTooSmall;
        var encoded: [modulus_bytes_max]u8 = undefined;
        const block = encoded[0..length];
        const suffix_len = sha256_digest_info.len + Sha256.digest_length;
        block[0] = 0;
        block[1] = 1;
        @memset(block[2 .. length - suffix_len - 1], 0xff);
        block[length - suffix_len - 1] = 0;
        @memcpy(block[length - suffix_len ..][0..sha256_digest_info.len], sha256_digest_info);
        Sha256.hash(message, block[length - Sha256.digest_length ..][0..32], .{});
        try self.private_operation(block, output[0..length]);
        try self.require_valid(.rsa_pkcs1_sha256, message, output[0..length]);
        return output[0..length];
    }

    fn require_valid(
        self: *const PrivateKey,
        algorithm: signature.Algorithm,
        message: []const u8,
        signed: []const u8,
    ) Error!void {
        signature.verify(.{
            .algorithm = algorithm,
            .key = .{ .rsa = self.public_key() },
            .message = message,
            .signature = signed,
        }) catch return error.RsaSignatureFault;
    }

    fn private_operation(self: *const PrivateKey, input: []const u8, output: []u8) Error!void {
        const n = Modulus.fromBytes(self.modulus.slice(), .big) catch
            return error.RsaPrivateKeyInvalid;
        const p = Modulus.fromBytes(self.prime_p.slice(), .big) catch
            return error.RsaPrivateKeyInvalid;
        const q = Modulus.fromBytes(self.prime_q.slice(), .big) catch
            return error.RsaPrivateKeyInvalid;
        const value = Fe.fromBytes(n, input, .big) catch return error.RsaPrivateKeyInvalid;
        const wide = try widen(value.v);
        const m1 = p.powWithEncodedExponent(p.reduce(wide), self.exponent_p.slice(), .big) catch
            return error.RsaPrivateKeyInvalid;
        const m2 = q.powWithEncodedExponent(q.reduce(wide), self.exponent_q.slice(), .big) catch
            return error.RsaPrivateKeyInvalid;
        const m2_wide = try widen(m2.v);
        const coefficient = Fe.fromBytes(p, self.coefficient.slice(), .big) catch
            return error.RsaPrivateKeyInvalid;
        const h = p.mul(p.sub(m1, p.reduce(m2_wide)), coefficient);
        const product = n.mul(n.reduce(try widen(h.v)), n.reduce(try widen(q.toUint())));
        const result = n.add(product, n.reduce(m2_wide));
        result.toBytes(output, .big) catch return error.RsaPrivateKeyInvalid;
    }

    pub fn clear(self: *PrivateKey) void {
        std.crypto.secureZero(u8, std.mem.asBytes(self));
    }
};

fn widen(value: anytype) Error!Uint {
    var bytes: [modulus_bytes_max]u8 = undefined;
    defer std.crypto.secureZero(u8, &bytes);
    value.toBytes(&bytes, .big) catch return error.RsaPrivateKeyInvalid;
    return Uint.fromBytes(&bytes, .big) catch error.RsaPrivateKeyInvalid;
}

const IntegerReader = struct {
    source: []const u8,
    offset: u32,
    end: u32,

    fn next(self: *IntegerReader) Error![]const u8 {
        if (self.offset >= self.end) return error.RsaPrivateKeyInvalid;
        const element = der.read(self.source, self.offset) catch return error.RsaPrivateKeyInvalid;
        if (element.tag != 2 or element.end > self.end) return error.RsaPrivateKeyInvalid;
        self.offset = element.end;
        const content = element.content(self.source);
        if (content.len == 0 or content[0] & 0x80 != 0) return error.RsaPrivateKeyInvalid;
        var start: usize = 0;
        while (start < content.len and content[start] == 0) start += 1;
        return content[start..];
    }
};

fn encode_pss_sha256(message: []const u8, salt: [salt_bytes]u8, output: []u8) void {
    const hash_len = Sha256.digest_length;
    std.debug.assert(output.len >= hash_len + salt_bytes + 2);
    var message_hash: [hash_len]u8 = undefined;
    Sha256.hash(message, &message_hash, .{});
    var prime = Sha256.init(.{});
    prime.update(&@as([8]u8, @splat(0)));
    prime.update(&message_hash);
    prime.update(&salt);
    const digest = prime.finalResult();
    const db_len = output.len - hash_len - 1;
    const block = output[0..db_len];
    @memset(block[0 .. db_len - salt_bytes - 1], 0);
    block[db_len - salt_bytes - 1] = 1;
    @memcpy(block[db_len - salt_bytes ..], &salt);
    mask_generation(&digest, block);
    block[0] &= 0x7f;
    @memcpy(output[db_len..][0..hash_len], &digest);
    output[output.len - 1] = 0xbc;
}

fn mask_generation(seed: *const [Sha256.digest_length]u8, output: []u8) void {
    var counter: u32 = 0;
    var offset: usize = 0;
    while (offset < output.len) : (counter += 1) {
        var hasher = Sha256.init(.{});
        hasher.update(seed);
        var counter_bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &counter_bytes, counter, .big);
        hasher.update(&counter_bytes);
        const block = hasher.finalResult();
        const count = @min(block.len, output.len - offset);
        for (output[offset..][0..count], block[0..count]) |*byte, mask| byte.* ^= mask;
        offset += count;
    }
}

const fixtures = "testing/ssl_fixtures/";

fn fixture_der(comptime name: []const u8, output: []u8) ![]const u8 {
    const text = @embedFile(fixtures ++ name);
    const begin = "-----BEGIN RSA PRIVATE KEY-----";
    const start = (std.mem.indexOf(u8, text, begin) orelse return error.TestFixture) + begin.len;
    const end = std.mem.indexOfPos(u8, text, start, "-----END") orelse return error.TestFixture;
    var compact: [4096]u8 = undefined;
    var compact_len: usize = 0;
    for (text[start..end]) |byte| {
        if (std.ascii.isWhitespace(byte)) continue;
        compact[compact_len] = byte;
        compact_len += 1;
    }
    const decoder = std.base64.standard.Decoder;
    const length = try decoder.calcSizeForSlice(compact[0..compact_len]);
    try decoder.decode(output[0..length], compact[0..compact_len]);
    return output[0..length];
}

test "RSA private key: PKCS1 key signs PSS and PKCS1 v1.5 signatures that verify" {
    var der_bytes: [4096]u8 = undefined;
    const encoded = try fixture_der("leaf_rsa.pkcs1.key", &der_bytes);
    var key = try PrivateKey.from_pkcs1_der(encoded);
    defer key.clear();
    try std.testing.expectEqual(@as(usize, 256), key.modulus_len());
    var output: [modulus_bytes_max]u8 = undefined;
    const pss = try key.sign_pss_sha256("message", @splat(7), &output);
    try signature.verify(.{
        .algorithm = .rsa_pss_rsae_sha256,
        .key = .{ .rsa = key.public_key() },
        .message = "message",
        .signature = pss,
    });
    try std.testing.expectError(error.SignatureMismatch, signature.verify(.{
        .algorithm = .rsa_pss_rsae_sha256,
        .key = .{ .rsa = key.public_key() },
        .message = "massage",
        .signature = pss,
    }));
    const pkcs1 = try key.sign_pkcs1v15_sha256("message", &output);
    try signature.verify(.{
        .algorithm = .rsa_pkcs1_sha256,
        .key = .{ .rsa = key.public_key() },
        .message = "message",
        .signature = pkcs1,
    });
    try std.testing.expectError(error.BufferTooSmall, key.sign_pkcs1v15_sha256("m", output[0..8]));
}

test "RSA private key: malformed and unsupported DER is rejected explicitly" {
    var der_bytes: [4096]u8 = undefined;
    const encoded = try fixture_der("leaf_rsa.pkcs1.key", &der_bytes);
    for ([_]usize{ 0, 1, 2, 3, 10, 100, encoded.len - 1 }) |length| {
        try std.testing.expectError(
            error.RsaPrivateKeyInvalid,
            PrivateKey.from_pkcs1_der(encoded[0..length]),
        );
    }
    var small: [4096]u8 = undefined;
    const weak = try fixture_der("rsa1024.pkcs1.key", &small);
    try std.testing.expectError(error.UnsupportedRsaPrivateKey, PrivateKey.from_pkcs1_der(weak));
    var changed: [4096]u8 = undefined;
    @memcpy(changed[0..encoded.len], encoded);
    const version = std.mem.indexOf(u8, changed[0..8], "\x02\x01\x00").?;
    changed[version + 2] = 1;
    try std.testing.expectError(
        error.UnsupportedRsaPrivateKey,
        PrivateKey.from_pkcs1_der(changed[0..encoded.len]),
    );
    changed[version + 2] = 0;
    changed[encoded.len - 1] ^= 0x01;
    const tampered = PrivateKey.from_pkcs1_der(changed[0..encoded.len]);
    if (tampered) |_| return error.TestUnexpectedResult else |_| {}
}
