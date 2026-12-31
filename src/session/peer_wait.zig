const std = @import("std");
const download = @import("download.zig");
const swarm = @import("swarm.zig");
const peer_failure = @import("../net/peer_failure.zig");

pub const retry_ms_min = 1000;
pub const retry_ms_max = 60_000;

pub const ProofVerdict = error{
    MerkleRootMismatch,
    MismatchedHashResponse,
    HashRequestRejected,
};

pub fn awaiting(err: anyerror) bool {
    return switch (err) {
        error.NoPeers, error.PeerDiscoveryUnsupported => true,
        error.Timeout, error.Canceled, error.HashMismatch => false,
        else => download.scope(err) == .peer,
    };
}

pub fn proof_verdict(err: anyerror) ?ProofVerdict {
    if (!peer_failure.in_set(ProofVerdict, err)) return null;
    return @errorCast(err);
}

pub fn retry_delay_ms(retries: u8) i64 {
    const shift: u6 = @intCast(@min(retries, 6));
    return @min(@as(i64, retry_ms_min) << shift, retry_ms_max);
}

test "peer wait: missing peers are waiting conditions while deadlines and data stay fatal" {
    try std.testing.expect(awaiting(error.NoPeers));
    try std.testing.expect(awaiting(error.PeerDiscoveryUnsupported));
    try std.testing.expect(awaiting(error.ConnectionRefused));
    try std.testing.expect(awaiting(error.ConnectionResetByPeer));
    try std.testing.expect(!awaiting(error.Timeout));
    try std.testing.expect(!awaiting(error.Canceled));
    try std.testing.expect(!awaiting(error.HashMismatch));
    try std.testing.expect(!awaiting(error.FileNotFound));
    try std.testing.expect(!awaiting(error.NoSpaceLeft));
    try std.testing.expect(awaiting(error.InvalidRequestQueue));
    try std.testing.expect(awaiting(error.TooManyPexPeers));
    try std.testing.expect(!awaiting(error.InvalidPieceLease));
    try std.testing.expect(!awaiting(error.AddressInUse));
}

test "peer wait: a remote proof verdict drops that peer while the transfer keeps waiting" {
    const verdicts = @typeInfo(ProofVerdict).error_set.error_names.?;
    inline for (verdicts) |name| {
        const err = @field(anyerror, name);
        try std.testing.expect(awaiting(err));
        try std.testing.expectEqual(peer_failure.Scope.peer, download.scope(err));
        try std.testing.expectEqual(@as(?ProofVerdict, err), proof_verdict(err));
    }
    try std.testing.expectEqual(@as(?ProofVerdict, null), proof_verdict(error.HashMismatch));
    try std.testing.expectEqual(@as(?ProofVerdict, null), proof_verdict(error.Timeout));
    try std.testing.expectEqual(@as(?ProofVerdict, null), proof_verdict(error.NoPeers));
}

test "peer wait: local failures classified at their origin never turn into waiting" {
    try std.testing.expect(awaiting(error.InvalidPieceIndex));
    try std.testing.expect(!awaiting(swarm.local_failure(error.InvalidPieceIndex)));
    try std.testing.expect(!awaiting(swarm.local_failure(error.TooManyPeers)));
    try std.testing.expectEqual(error.NoSpaceLeft, swarm.local_failure(error.NoSpaceLeft));
    try std.testing.expectEqual(error.Timeout, swarm.local_failure(error.Timeout));
    try std.testing.expectEqual(error.Canceled, swarm.local_failure(error.Canceled));
    const invalid_bitfield = swarm.local_failure(error.InvalidResumeBitfield);
    try std.testing.expectEqual(error.InvalidResumeBitfield, invalid_bitfield);
}

test "peer wait: a storage that cannot open is never read as missing peers" {
    const files = @import("../storage/files.zig");
    const names = @typeInfo(peer_failure.ErrorSetOf(files.open)).error_set.error_names.?;
    inline for (names) |name|
        try std.testing.expect(!awaiting(swarm.local_failure(@field(anyerror, name))));
    const layouts = @typeInfo(peer_failure.StorageLayout).error_set.error_names.?;
    inline for (layouts) |name| {
        const err = @field(anyerror, name);
        try std.testing.expectEqual(err, swarm.local_failure(err));
    }
}

test "peer wait: retries back off exponentially up to the maximum" {
    try std.testing.expectEqual(@as(i64, 1000), retry_delay_ms(0));
    try std.testing.expectEqual(@as(i64, 2000), retry_delay_ms(1));
    try std.testing.expectEqual(@as(i64, 60_000), retry_delay_ms(6));
    try std.testing.expectEqual(@as(i64, 60_000), retry_delay_ms(255));
}
