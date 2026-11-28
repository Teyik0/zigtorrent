const std = @import("std");
const Io = std.Io;
const Sha1 = std.crypto.hash.Sha1;
const Ed25519 = std.crypto.sign.Ed25519;

pub const value_bytes_max = 1000;
pub const salt_bytes_max = 64;
pub const key_bytes = Ed25519.PublicKey.encoded_length;
pub const signature_bytes = Ed25519.Signature.encoded_length;
pub const signed_bytes_max = 4 + 5 + salt_bytes_max + 6 + 20 + 4 + value_bytes_max;

pub const Signed = struct {
    salt: []const u8,
    seq: i64,
    value: []const u8,
};

pub fn immutable_target(value: []const u8) [20]u8 {
    var digest: [20]u8 = undefined;
    Sha1.hash(value, &digest, .{});
    return digest;
}

pub fn mutable_target(key: [key_bytes]u8, salt: []const u8) [20]u8 {
    std.debug.assert(salt.len <= salt_bytes_max);
    var hasher = Sha1.init(.{});
    hasher.update(&key);
    hasher.update(salt);
    return hasher.finalResult();
}

pub fn signed_message(options: Signed, output: *[signed_bytes_max]u8) ![]const u8 {
    if (options.salt.len > salt_bytes_max) return error.DhtItemSaltTooLarge;
    if (options.value.len > value_bytes_max) return error.DhtItemValueTooLarge;
    if (options.seq < 0) return error.DhtItemSequenceInvalid;
    var writer: Io.Writer = .fixed(output);
    if (options.salt.len != 0) {
        try writer.print("4:salt{d}:", .{options.salt.len});
        try writer.writeAll(options.salt);
    }
    try writer.print("3:seqi{d}e1:v", .{options.seq});
    try writer.writeAll(options.value);
    return output[0..writer.end];
}

pub const Verify = struct {
    key: [key_bytes]u8,
    signature: [signature_bytes]u8,
    signed: Signed,
};

pub fn verify(options: Verify) !void {
    var buffer: [signed_bytes_max]u8 = undefined;
    const bytes = try signed_message(options.signed, &buffer);
    const key = Ed25519.PublicKey.fromBytes(options.key) catch
        return error.DhtItemSignatureInvalid;
    const signature = Ed25519.Signature.fromBytes(options.signature);
    signature.verify(bytes, key) catch return error.DhtItemSignatureInvalid;
}

pub fn sign(key_pair: Ed25519.KeyPair, options: Signed) ![signature_bytes]u8 {
    var buffer: [signed_bytes_max]u8 = undefined;
    const bytes = try signed_message(options, &buffer);
    const signature = try key_pair.sign(bytes, null);
    return signature.toBytes();
}

fn hex(comptime length: usize, comptime text: []const u8) [length]u8 {
    return comptime decoded: {
        var bytes: [length]u8 = undefined;
        _ = std.fmt.hexToBytes(&bytes, text) catch @compileError("invalid hex vector");
        break :decoded bytes;
    };
}

const vector_key = hex(32, "77ff84905a91936367c01360803104f92432fcd904a43511876df5cdf3e7e548");
const vector_signature_plain = hex(64, "305ac8aeb6c9c151fa120f120ea2cfb923564e11552d06a5d856091e" ++
    "5e853cff1260d3f39e4999684aa92eb73ffd136e6f4f3ecbfda0ce53a1608ecd7ae21f01");
const vector_signature_salted = hex(64, "6834284b6b24c3204eb2fea824d82f88883a3d95e8b4a21b8c0ded5" ++
    "53d17d17ddf9a8a7104b1258f30bed3787e6cb896fca78c58f8e03b5f18f14951a87d9a08");

test "BEP44 vectors: mutable item without salt signs canonical buffer" {
    var buffer: [signed_bytes_max]u8 = undefined;
    const signed: Signed = .{ .salt = "", .seq = 1, .value = "12:Hello World!" };
    try std.testing.expectEqualStrings(
        "3:seqi1e1:v12:Hello World!",
        try signed_message(signed, &buffer),
    );
    try verify(.{ .key = vector_key, .signature = vector_signature_plain, .signed = signed });
    const target = mutable_target(vector_key, "");
    try std.testing.expectEqualSlices(
        u8,
        &hex(20, "4a533d47ec9c7d95b1ad75f576cffc641853b750"),
        &target,
    );
    var tampered = vector_signature_plain;
    tampered[0] ^= 1;
    try std.testing.expectError(error.DhtItemSignatureInvalid, verify(.{
        .key = vector_key,
        .signature = tampered,
        .signed = signed,
    }));
    try std.testing.expectError(error.DhtItemSignatureInvalid, verify(.{
        .key = vector_key,
        .signature = vector_signature_plain,
        .signed = .{ .salt = "", .seq = 2, .value = "12:Hello World!" },
    }));
}

test "BEP44 vectors: mutable item with salt and immutable target" {
    var buffer: [signed_bytes_max]u8 = undefined;
    const signed: Signed = .{ .salt = "foobar", .seq = 1, .value = "12:Hello World!" };
    try std.testing.expectEqualStrings(
        "4:salt6:foobar3:seqi1e1:v12:Hello World!",
        try signed_message(signed, &buffer),
    );
    try verify(.{ .key = vector_key, .signature = vector_signature_salted, .signed = signed });
    try std.testing.expectEqualSlices(
        u8,
        &hex(20, "411eba73b6f087ca51a3795d9c8c938d365e32c1"),
        &mutable_target(vector_key, "foobar"),
    );
    try std.testing.expectEqualSlices(
        u8,
        &hex(20, "e5f96f6f38320f0f33959cb4d3d656452117aadb"),
        &immutable_target("12:Hello World!"),
    );
}

test "BEP44 signing: round trip and explicit limits" {
    const key_pair = try Ed25519.KeyPair.generateDeterministic(@splat(7));
    const signed: Signed = .{ .salt = "s", .seq = 9, .value = "i42e" };
    const signature = try sign(key_pair, signed);
    try verify(.{
        .key = key_pair.public_key.toBytes(),
        .signature = signature,
        .signed = signed,
    });
    var buffer: [signed_bytes_max]u8 = undefined;
    const long_salt: [salt_bytes_max + 1]u8 = @splat('s');
    try std.testing.expectError(error.DhtItemSaltTooLarge, signed_message(.{
        .salt = &long_salt,
        .seq = 1,
        .value = "0:",
    }, &buffer));
    const long_value: [value_bytes_max + 1]u8 = @splat('x');
    try std.testing.expectError(error.DhtItemValueTooLarge, signed_message(.{
        .salt = "",
        .seq = 1,
        .value = &long_value,
    }, &buffer));
    try std.testing.expectError(error.DhtItemSequenceInvalid, signed_message(.{
        .salt = "",
        .seq = -1,
        .value = "0:",
    }, &buffer));
    const max_salt: [salt_bytes_max]u8 = @splat('s');
    const max_value: [value_bytes_max]u8 = @splat('x');
    const largest = try signed_message(.{
        .salt = &max_salt,
        .seq = std.math.maxInt(i64),
        .value = &max_value,
    }, &buffer);
    try std.testing.expect(largest.len <= signed_bytes_max);
}
