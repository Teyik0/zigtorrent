const std = @import("std");
const handshake = @import("handshake.zig");
const P256 = std.crypto.ecc.P256;
const X25519 = std.crypto.dh.X25519;
const Scheme = std.crypto.sign.ecdsa.EcdsaP256Sha256;

pub const Ephemeral = struct {
    x_secret: [32]u8,
    p_secret: [32]u8,
    x_public: [32]u8,
    p_public: [65]u8,
    closed: bool = false,

    pub fn init(private_seed: [32]u8) !Ephemeral {
        var x: [32]u8 = undefined;
        var p: [32]u8 = undefined;
        std.crypto.auth.hmac.sha2.HmacSha256.create(&x, "DTLS1.2 X25519", &private_seed);
        std.crypto.auth.hmac.sha2.HmacSha256.create(&p, "DTLS1.2 P256", &private_seed);
        defer std.crypto.secureZero(u8, &p);
        const pair = try Scheme.KeyPair.generateDeterministic(p);
        return .{
            .x_secret = x,
            .p_secret = pair.secret_key.toBytes(),
            .x_public = X25519.recoverPublicKey(x),
            .p_public = pair.public_key.toUncompressedSec1(),
        };
    }

    pub fn public(self: *const Ephemeral, group: handshake.Group) ![]const u8 {
        if (self.closed) return error.DtlsClosed;
        return if (group == .x25519) &self.x_public else &self.p_public;
    }

    pub fn shared(self: *const Ephemeral, peer: handshake.Exchange) ![32]u8 {
        if (self.closed) return error.DtlsClosed;
        if (peer.group == .x25519) {
            if (peer.public_key.len != 32) return error.DtlsInvalidKeyShare;
            return X25519.scalarmult(self.x_secret, peer.public_key[0..32].*) catch
                error.DtlsInvalidKeyShare;
        }
        if (peer.public_key.len != 65 or peer.public_key[0] != 4)
            return error.DtlsInvalidKeyShare;
        const point = P256.fromSec1(peer.public_key) catch return error.DtlsInvalidKeyShare;
        const product = point.mul(self.p_secret, .big) catch return error.DtlsInvalidKeyShare;
        return product.affineCoordinates().x.toBytes(.big);
    }

    pub fn clear(self: *Ephemeral) void {
        std.crypto.secureZero(u8, &self.x_secret);
        std.crypto.secureZero(u8, &self.p_secret);
        self.closed = true;
    }
};

test "DTLS exchange: both groups derive the same secret and reject invalid peer points" {
    var first = try Ephemeral.init(@splat(1));
    var second = try Ephemeral.init(@splat(2));
    for ([_]handshake.Group{ .x25519, .p256 }) |group| {
        const a = try first.shared(.{ .group = group, .public_key = try second.public(group) });
        const b = try second.shared(.{ .group = group, .public_key = try first.public(group) });
        try std.testing.expectEqualSlices(u8, &a, &b);
        try std.testing.expect(!std.mem.allEqual(u8, &a, 0));
    }
    const zero: [65]u8 = @splat(0);
    try std.testing.expectError(
        error.DtlsInvalidKeyShare,
        first.shared(.{ .group = .x25519, .public_key = zero[0..32] }),
    );
    try std.testing.expectError(
        error.DtlsInvalidKeyShare,
        first.shared(.{ .group = .p256, .public_key = &zero }),
    );
    first.clear();
    try std.testing.expectError(error.DtlsClosed, first.public(.x25519));
}
