const std = @import("std");

pub const pieces_max = 65536;
pub const ratio_target_default = 3;
pub const seed_share_percent_max = 50;
pub const crowded_peers_min = 20;
pub const parallel_pieces_divisor = 20;

pub const Error = error{
    BufferTooSmall,
    TooManyPieces,
    InvalidShareTarget,
    InvalidPeerCounts,
};

pub const Input = struct {
    piece_count: u32,
    piece_length_bytes: u64,
    have: []const u8,
    allowed: []const u8,
    counts: []const u8,
    peers: u32,
    seeds: u32,
    downloaders: u32,
    uploaded_bytes: u64,
    ratio_target: u32 = ratio_target_default,
    random: u64,
};

pub const Decision = struct {
    piece: ?u32 = null,
    disconnect_seed: bool = false,
};

pub fn decide(input: Input) Error!Decision {
    try validate(input);
    var decision: Decision = .{};
    if (input.peers == 0) return decision;
    decision.disconnect_seed = input.seeds * 100 / input.peers > seed_share_percent_max and
        input.peers > crowded_peers_min;
    if (input.downloaders == 0) return decision;
    const totals = count_pieces(input);
    const downloaded_pieces = totals.have + totals.downloading;
    const owed_bytes = @as(u64, downloaded_pieces) *| input.piece_length_bytes *|
        input.ratio_target;
    if (downloaded_pieces > 0 and owed_bytes > input.uploaded_bytes) return decision;
    if (totals.downloading > totals.have / parallel_pieces_divisor) return decision;
    decision.piece = rarest_profitable(input);
    return decision;
}

fn validate(input: Input) Error!void {
    if (input.piece_count > pieces_max) return error.TooManyPieces;
    const bytes_len = (input.piece_count + 7) / 8;
    if (input.have.len < bytes_len or input.allowed.len < bytes_len or
        input.counts.len < input.piece_count) return error.BufferTooSmall;
    if (input.ratio_target == 0) return error.InvalidShareTarget;
    if (input.seeds > input.peers or input.downloaders > input.peers)
        return error.InvalidPeerCounts;
}

const Totals = struct { have: u32, downloading: u32 };

fn count_pieces(input: Input) Totals {
    var totals: Totals = .{ .have = 0, .downloading = 0 };
    for (0..input.piece_count) |offset| {
        const index: u32 = @intCast(offset);
        if (has_bit(input.have, index)) {
            totals.have += 1;
        } else if (has_bit(input.allowed, index)) totals.downloading += 1;
    }
    return totals;
}

fn rarest_profitable(input: Input) ?u32 {
    var random_state = input.random;
    var best_rarity: u32 = std.math.maxInt(u32);
    var best: ?u32 = null;
    var ties: u64 = 0;
    for (0..input.piece_count) |offset| {
        const index: u32 = @intCast(offset);
        if (has_bit(input.have, index) or has_bit(input.allowed, index)) continue;
        const holders: u32 = input.counts[index];
        if (holders == 0) continue;
        const rarity = holders -| input.seeds;
        if (rarity > best_rarity) continue;
        if (rarity < best_rarity) {
            best_rarity = rarity;
            ties = 0;
        }
        ties += 1;
        if (next_random(&random_state) % ties == 0) best = index;
    }
    const piece = best orelse return null;
    const lacking = (input.peers - input.seeds) -| best_rarity;
    if (lacking < input.ratio_target) return null;
    return piece;
}

fn next_random(state: *u64) u64 {
    state.* +%= 0x9e3779b97f4a7c15;
    var value = state.*;
    value = (value ^ (value >> 30)) *% 0xbf58476d1ce4e5b9;
    value = (value ^ (value >> 27)) *% 0x94d049bb133111eb;
    return value ^ (value >> 31);
}

fn has_bit(bits: []const u8, index: u32) bool {
    return bits[index / 8] & (@as(u8, 0x80) >> @intCast(index % 8)) != 0;
}

fn test_input(counts: []const u8, have: []const u8, allowed: []const u8) Input {
    return .{
        .piece_count = @intCast(counts.len),
        .piece_length_bytes = 1000,
        .have = have,
        .allowed = allowed,
        .counts = counts,
        .peers = 8,
        .seeds = 1,
        .downloaders = 6,
        .uploaded_bytes = 0,
        .random = 7,
    };
}

test "share mode: first piece is the rarest one enough downloaders lack" {
    const counts = [_]u8{ 5, 2, 7, 3 };
    const decision = try decide(test_input(&counts, &.{0}, &.{0}));
    try std.testing.expectEqual(@as(?u32, 1), decision.piece);
    try std.testing.expect(!decision.disconnect_seed);
}

test "share mode: further downloads wait until uploads cover the ratio target" {
    const counts = [_]u8{ 5, 2, 7, 3 };
    var input = test_input(&counts, &.{0x40}, &.{0});
    try std.testing.expectEqual(@as(?u32, null), (try decide(input)).piece);
    input.uploaded_bytes = 3000;
    try std.testing.expectEqual(@as(?u32, 3), (try decide(input)).piece);
    var parallel = test_input(&counts, &.{0}, &.{0x40});
    parallel.uploaded_bytes = 1_000_000;
    try std.testing.expectEqual(@as(?u32, null), (try decide(parallel)).piece);
}

test "share mode: pieces most peers hold are not profitable and seeds can be shed" {
    const counts = [_]u8{ 7, 6 };
    const common = try decide(test_input(&counts, &.{0}, &.{0}));
    try std.testing.expectEqual(@as(?u32, null), common.piece);
    var crowded = test_input(&counts, &.{0}, &.{0});
    crowded.peers = 30;
    crowded.seeds = 20;
    crowded.downloaders = 0;
    const decision = try decide(crowded);
    try std.testing.expect(decision.disconnect_seed);
    try std.testing.expectEqual(@as(?u32, null), decision.piece);
}

test "share mode: rarity ties are chosen by the supplied seed and inputs are validated" {
    const counts = [_]u8{ 2, 2, 2, 2 };
    var seen: [4]bool = @splat(false);
    for (0..64) |seed| {
        var input = test_input(&counts, &.{0}, &.{0});
        input.random = seed;
        seen[(try decide(input)).piece.?] = true;
    }
    for (seen) |value| try std.testing.expect(value);
    var bad = test_input(&counts, &.{0}, &.{0});
    bad.ratio_target = 0;
    try std.testing.expectError(error.InvalidShareTarget, decide(bad));
    bad = test_input(&counts, &.{}, &.{0});
    try std.testing.expectError(error.BufferTooSmall, decide(bad));
    bad = test_input(&counts, &.{0}, &.{0});
    bad.seeds = 9;
    try std.testing.expectError(error.InvalidPeerCounts, decide(bad));
}
