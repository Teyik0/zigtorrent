const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const mutual_wire = @import("mutual_wire.zig");
const X25519 = std.crypto.dh.X25519;
const P256 = std.crypto.ecc.P256;
const EcdsaP256 = std.crypto.sign.ecdsa.EcdsaP256Sha256;

pub const shared_bytes = 32;

pub const Exchange = struct {
    group: mutual_wire.Group,
    secret: [32]u8,
    share: mutual_wire.KeyShare,

    pub fn generate(io: Io, group: mutual_wire.Group) !Exchange {
        switch (group) {
            .x25519 => {
                var secret: [32]u8 = undefined;
                io.random(&secret);
                const public = X25519.recoverPublicKey(secret);
                return .{
                    .group = group,
                    .secret = secret,
                    .share = try .init(group, &public),
                };
            },
            .secp256r1 => {
                const pair = EcdsaP256.KeyPair.generate(io);
                const public = pair.public_key.toUncompressedSec1();
                return .{
                    .group = group,
                    .secret = pair.secret_key.toBytes(),
                    .share = try .init(group, &public),
                };
            },
        }
    }

    pub fn shared(self: *const Exchange, peer: []const u8) ![shared_bytes]u8 {
        if (peer.len != self.group.share_bytes()) return error.TlsInvalidKeyShare;
        const result: [shared_bytes]u8 = switch (self.group) {
            .x25519 => X25519.scalarmult(self.secret, peer[0..32].*) catch
                return error.TlsInvalidKeyShare,
            .secp256r1 => try shared_p256(self.secret, peer),
        };
        if (std.mem.allEqual(u8, &result, 0)) return error.TlsInvalidKeyShare;
        return result;
    }

    pub fn clear(self: *Exchange) void {
        std.crypto.secureZero(u8, &self.secret);
    }
};

fn shared_p256(secret: [32]u8, peer: []const u8) ![shared_bytes]u8 {
    if (peer[0] != 4) return error.TlsInvalidKeyShare;
    const point = P256.fromSec1(peer) catch return error.TlsInvalidKeyShare;
    point.rejectIdentity() catch return error.TlsInvalidKeyShare;
    const product = point.mul(secret, .big) catch return error.TlsInvalidKeyShare;
    return product.affineCoordinates().x.toBytes(.big);
}

test "TLS key exchange: x25519 and secp256r1 agree and reject hostile shares" {
    const io = testing_io;
    inline for (.{ mutual_wire.Group.x25519, mutual_wire.Group.secp256r1 }) |group| {
        var left = try Exchange.generate(io, group);
        defer left.clear();
        var right = try Exchange.generate(io, group);
        defer right.clear();
        const one = try left.shared(right.share.key());
        const two = try right.shared(left.share.key());
        try std.testing.expectEqualSlices(u8, &one, &two);
        try std.testing.expectError(error.TlsInvalidKeyShare, left.shared("short"));
        var zero: [mutual_wire.key_share_bytes_max]u8 = @splat(0);
        zero[0] = if (group == .secp256r1) 4 else 0;
        const hostile = left.shared(zero[0..group.share_bytes()]);
        try std.testing.expectError(error.TlsInvalidKeyShare, hostile);
    }
}
