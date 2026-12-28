const std = @import("std");
const in_place = @import("../io/in_place.zig");
const View = @import("../torrent/piece_view.zig").View;
const Sha1 = std.crypto.hash.Sha1;

pub const block_bytes_len = @import("../torrent/piece_view.zig").block_bytes_len;
pub const digest_bytes_len = Sha1.digest_length;

pub const PeerKey = u32;

pub const Error = error{
    InvalidContributors,
    PieceTooLarge,
    EmptyPiece,
    OutputTooSmall,
};

pub const pieces_max = 16;
pub const blocks_max = 256;

pub const SmartBan = struct {
    const Self = @This();

    piece_indexes: [pieces_max]u32 = @splat(0),
    piece_used: [pieces_max]bool = @splat(false),
    piece_ages: [pieces_max]u64 = @splat(0),
    block_counts: [pieces_max]u16 = @splat(0),
    block_peers: [pieces_max][blocks_max]?PeerKey = @splat(@splat(null)),
    block_digests: [pieces_max][blocks_max][digest_bytes_len]u8 = undefined,
    age_next: u64 = 0,

    pub fn tracked_count(self: *const Self) usize {
        var count: usize = 0;
        for (self.piece_used) |used| count += @intFromBool(used);
        return count;
    }

    pub fn hash_failed(
        self: *Self,
        piece_index: u32,
        piece_bytes: View,
        contributors: []const ?PeerKey,
    ) Error!?PeerKey {
        const count = try validate(piece_bytes, contributors);
        const slot = self.find(piece_index) orelse self.claim(piece_index);
        if (self.block_counts[slot] != 0 and self.block_counts[slot] != count) {
            self.block_peers[slot] = @splat(null);
        }
        self.block_counts[slot] = count;
        for (contributors, 0..) |contributor, block| {
            const peer = contributor orelse continue;
            const digest = block_digest(piece_bytes, block);
            self.block_peers[slot][block] = peer;
            self.block_digests[slot][block] = digest;
        }
        return sole_contributor(contributors);
    }

    pub fn hash_passed(
        self: *Self,
        piece_index: u32,
        piece_bytes: View,
        output: []PeerKey,
    ) Error![]const PeerKey {
        const slot = self.find(piece_index) orelse return output[0..0];
        const count = self.block_counts[slot];
        if (piece_bytes.length_bytes == 0) return error.EmptyPiece;
        if (piece_bytes.blocks_len() != count) return error.InvalidContributors;
        var banned_len: usize = 0;
        for (0..count) |block| {
            const peer = self.block_peers[slot][block] orelse continue;
            const digest = block_digest(piece_bytes, block);
            if (std.mem.eql(u8, &digest, &self.block_digests[slot][block])) continue;
            if (std.mem.indexOfScalar(PeerKey, output[0..banned_len], peer) != null) continue;
            if (banned_len == output.len) return error.OutputTooSmall;
            output[banned_len] = peer;
            banned_len += 1;
        }
        self.release(slot);
        return output[0..banned_len];
    }

    pub fn tracks(self: *const Self, piece_index: u32) bool {
        return self.find(piece_index) != null;
    }

    pub fn forget_piece(self: *Self, piece_index: u32) void {
        if (self.find(piece_index)) |slot| self.release(slot);
    }

    pub fn forget_peer(self: *Self, key: PeerKey) void {
        for (&self.block_peers) |*peers| for (peers) |*peer| {
            if (peer.* == key) peer.* = null;
        };
    }

    fn validate(piece_bytes: View, contributors: []const ?PeerKey) Error!u16 {
        if (piece_bytes.length_bytes == 0) return error.EmptyPiece;
        if (piece_bytes.length_bytes > @as(usize, blocks_max) * block_bytes_len)
            return error.PieceTooLarge;
        const count = piece_bytes.blocks_len();
        if (contributors.len != count) return error.InvalidContributors;
        return @intCast(count);
    }

    fn find(self: *const Self, piece_index: u32) ?usize {
        for (self.piece_used, self.piece_indexes, 0..) |used, index, slot| {
            if (used and index == piece_index) return slot;
        }
        return null;
    }

    fn claim(self: *Self, piece_index: u32) usize {
        var chosen: usize = 0;
        for (self.piece_used, self.piece_ages, 0..) |used, age, slot| {
            if (!used) {
                chosen = slot;
                break;
            }
            if (age < self.piece_ages[chosen]) chosen = slot;
        }
        self.release(chosen);
        self.piece_used[chosen] = true;
        self.piece_indexes[chosen] = piece_index;
        self.piece_ages[chosen] = self.age_next;
        self.age_next += 1;
        return chosen;
    }

    fn release(self: *Self, slot: usize) void {
        self.piece_used[slot] = false;
        self.block_counts[slot] = 0;
        self.block_peers[slot] = @splat(null);
    }
};

fn block_digest(piece_bytes: View, block: usize) [digest_bytes_len]u8 {
    var digest: [digest_bytes_len]u8 = undefined;
    Sha1.hash(piece_bytes.block(block), &digest, .{});
    return digest;
}

fn sole_contributor(contributors: []const ?PeerKey) ?PeerKey {
    var sole: ?PeerKey = null;
    for (contributors) |contributor| {
        const peer = contributor orelse return null;
        if (sole) |known| if (known != peer) return null;
        sole = peer;
    }
    return sole;
}

const test_piece_len = block_bytes_len * 3 + 100;

fn test_piece(seed: u8) [test_piece_len]u8 {
    var bytes: [test_piece_len]u8 = undefined;
    for (&bytes, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% seed);
    return bytes;
}

test "smart ban: identifies the peer whose block differed from the verified piece" {
    const ban = try std.testing.allocator.create(SmartBan);
    defer std.testing.allocator.destroy(ban);
    in_place.assign_defaults(@TypeOf(ban.*), ban);
    const good = test_piece(1);
    var bad = good;
    bad[block_bytes_len * 2 + 5] ^= 0xff;
    const contributors = [_]?PeerKey{ 10, 11, 12, 10 };
    try std.testing.expectEqual(
        @as(?PeerKey, null),
        try ban.hash_failed(7, .contiguous(&bad), &contributors),
    );
    try std.testing.expectEqual(@as(usize, 1), ban.tracked_count());
    var output: [4]PeerKey = undefined;
    const banned = try ban.hash_passed(7, .contiguous(&good), &output);
    try std.testing.expectEqualSlices(PeerKey, &.{12}, banned);
    try std.testing.expectEqual(@as(usize, 0), ban.tracked_count());
    try std.testing.expectEqual(
        @as(usize, 0),
        (try ban.hash_passed(7, .contiguous(&good), &output)).len,
    );
}

test "smart ban: a forgotten recycled peer key is never blamed for older blocks" {
    const ban = try std.testing.allocator.create(SmartBan);
    defer std.testing.allocator.destroy(ban);
    in_place.assign_defaults(@TypeOf(ban.*), ban);
    const good = test_piece(2);
    var bad = good;
    bad[block_bytes_len * 2 + 1] ^= 0xff;
    const contributors = [_]?PeerKey{ 3, 4, 12, 3 };
    _ = try ban.hash_failed(5, .contiguous(&bad), &contributors);
    ban.forget_peer(12);
    var output: [4]PeerKey = undefined;
    try std.testing.expectEqual(
        @as(usize, 0),
        (try ban.hash_passed(5, .contiguous(&good), &output)).len,
    );
}

test "smart ban: short last block, deduped peers and unknown contributors" {
    const ban = try std.testing.allocator.create(SmartBan);
    defer std.testing.allocator.destroy(ban);
    in_place.assign_defaults(@TypeOf(ban.*), ban);
    const good = test_piece(3);
    var bad = good;
    bad[0] ^= 1;
    bad[test_piece_len - 1] ^= 1;
    bad[block_bytes_len] ^= 1;
    const contributors = [_]?PeerKey{ 5, null, 6, 5 };
    _ = try ban.hash_failed(1, .contiguous(&bad), &contributors);
    var output: [4]PeerKey = undefined;
    try std.testing.expectEqualSlices(
        PeerKey,
        &.{5},
        try ban.hash_passed(1, .contiguous(&good), &output),
    );
}

test "smart ban: sole contributor is reported immediately and repeat failure updates" {
    const ban = try std.testing.allocator.create(SmartBan);
    defer std.testing.allocator.destroy(ban);
    in_place.assign_defaults(@TypeOf(ban.*), ban);
    const good = test_piece(9);
    var bad = good;
    bad[3] ^= 1;
    const sole = [_]?PeerKey{ 4, 4, 4, 4 };
    try std.testing.expectEqual(@as(?PeerKey, 4), try ban.hash_failed(2, .contiguous(&bad), &sole));
    var second = good;
    second[block_bytes_len * 3] ^= 1;
    const mixed = [_]?PeerKey{ 8, 8, 8, 9 };
    _ = try ban.hash_failed(2, .contiguous(&second), &mixed);
    var output: [4]PeerKey = undefined;
    try std.testing.expectEqualSlices(
        PeerKey,
        &.{9},
        try ban.hash_passed(2, .contiguous(&good), &output),
    );
}

test "smart ban: bounded capacity evicts oldest and rejects invalid input" {
    const ban = try std.testing.allocator.create(SmartBan);
    defer std.testing.allocator.destroy(ban);
    in_place.assign_defaults(@TypeOf(ban.*), ban);
    const piece = test_piece(0);
    const contributors = [_]?PeerKey{ 1, 2, 3, 4 };
    for (0..pieces_max + 1) |index| {
        _ = try ban.hash_failed(@intCast(index), .contiguous(&piece), &contributors);
    }
    try std.testing.expectEqual(@as(usize, pieces_max), ban.tracked_count());
    var output: [1]PeerKey = undefined;
    try std.testing.expectEqual(
        @as(usize, 0),
        (try ban.hash_passed(0, .contiguous(&piece), &output)).len,
    );
    try std.testing.expectError(
        error.InvalidContributors,
        ban.hash_failed(99, .contiguous(&piece), contributors[0..3]),
    );
    try std.testing.expectError(error.EmptyPiece, ban.hash_failed(99, .contiguous(&.{}), &.{}));
    const large = try std.testing.allocator.alloc(u8, block_bytes_len * blocks_max + 1);
    defer std.testing.allocator.free(large);
    try std.testing.expectError(
        error.PieceTooLarge,
        ban.hash_failed(99, .contiguous(large), &contributors),
    );
    var different = piece;
    different[0] ^= 1;
    different[block_bytes_len] ^= 1;
    try std.testing.expectError(
        error.OutputTooSmall,
        ban.hash_passed(2, .contiguous(&different), &output),
    );
    try std.testing.expectError(
        error.InvalidContributors,
        ban.hash_passed(3, .contiguous(piece[0..10]), &output),
    );
    ban.forget_piece(3);
    try std.testing.expectEqual(@as(usize, pieces_max - 1), ban.tracked_count());
}
