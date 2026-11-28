const std = @import("std");
const Field = std.crypto.ff.Modulus(768);
pub const public_bytes_len = 96;
pub const secret_bytes_len = 20;
const prime: u768 =
    (@as(u768, 0xFFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74) << 512) |
    (@as(u768, 0x020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437) << 256) |
    0x4FE1356D6D51C245E485B576625E7EC6F44C42E9A63A36210000000000090563;

pub const KeyExchange = struct {
    secret: [secret_bytes_len]u8,
    public: [public_bytes_len]u8,

    pub fn init(entropy: [secret_bytes_len]u8) !KeyExchange {
        if (std.mem.allEqual(u8, &entropy, 0)) return error.InvalidSecret;
        const field = try Field.fromPrimitive(u768, prime);
        const generator = try Field.Fe.fromPrimitive(u8, field, 2);
        const value = try field.powWithEncodedExponent(generator, &entropy, .big);
        var result = KeyExchange{ .secret = entropy, .public = undefined };
        try value.toBytes(&result.public, .big);
        return result;
    }

    pub fn shared(self: *const KeyExchange, remote: [public_bytes_len]u8) ![96]u8 {
        const integer = std.mem.readInt(u768, &remote, .big);
        if (integer < 2 or integer >= prime - 1) return error.InvalidPublicKey;
        const field = try Field.fromPrimitive(u768, prime);
        const base = try Field.Fe.fromBytes(field, &remote, .big);
        const value = try field.powWithEncodedExponent(base, &self.secret, .big);
        var result: [96]u8 = undefined;
        try value.toBytes(&result, .big);
        return result;
    }

    pub fn clear(self: *KeyExchange) void {
        std.crypto.secureZero(u8, &self.secret);
    }
};

test "DH rejects degenerate secrets and public values" {
    try std.testing.expectError(error.InvalidSecret, KeyExchange.init(@splat(0)));
    var a = try KeyExchange.init(@splat(1));
    defer a.clear();
    var b = try KeyExchange.init(@splat(2));
    defer b.clear();
    try std.testing.expectEqualSlices(u8, &try a.shared(b.public), &try b.shared(a.public));
    try std.testing.expectError(error.InvalidPublicKey, a.shared(@splat(0)));
    var invalid: [96]u8 = undefined;
    std.mem.writeInt(u768, &invalid, prime - 1, .big);
    try std.testing.expectError(error.InvalidPublicKey, a.shared(invalid));
}

test "DH small exponent independent arithmetic vector" {
    var first_entropy: [20]u8 = @splat(0);
    first_entropy[19] = 2;
    var second_entropy: [20]u8 = @splat(0);
    second_entropy[19] = 3;
    var first = try KeyExchange.init(first_entropy);
    defer first.clear();
    var second = try KeyExchange.init(second_entropy);
    defer second.clear();
    var expected: [96]u8 = @splat(0);
    expected[95] = 4;
    try std.testing.expectEqualSlices(u8, &expected, &first.public);
    expected[95] = 8;
    try std.testing.expectEqualSlices(u8, &expected, &second.public);
    expected[95] = 64;
    try std.testing.expectEqualSlices(u8, &expected, &try first.shared(second.public));
}
