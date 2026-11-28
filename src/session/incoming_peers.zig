const std = @import("std");

pub const Direction = enum { incoming, outgoing };

pub const Duplicate = struct {
    local_id: [20]u8,
    remote_id: [20]u8,
    candidate: Direction,
    existing: Direction,
};

pub const Room = struct {
    connecting_since_ms: []const ?i64,
    peers_max: u8,
};

pub fn keep_candidate(duplicate: Duplicate) bool {
    if (duplicate.candidate == duplicate.existing) return false;
    const remote_initiates = std.mem.order(u8, &duplicate.local_id, &duplicate.remote_id) == .lt;
    const preferred: Direction = if (remote_initiates) .incoming else .outgoing;
    return duplicate.candidate == preferred;
}

pub fn replacement(room: Room) ?u8 {
    std.debug.assert(room.connecting_since_ms.len <= std.math.maxInt(u8));
    var connecting_count: usize = 0;
    var oldest: ?u8 = null;
    var oldest_ms: i64 = std.math.maxInt(i64);
    for (room.connecting_since_ms, 0..) |entry, worker| {
        const since_ms = entry orelse continue;
        connecting_count += 1;
        if (since_ms >= oldest_ms) continue;
        oldest_ms = since_ms;
        oldest = @intCast(worker);
    }
    if (connecting_count <= room.peers_max / 10) return null;
    return oldest;
}

test "incoming peers: duplicate resolution keeps the connection opened by the greater peer id" {
    const low: [20]u8 = @splat(1);
    const high: [20]u8 = @splat(2);
    try std.testing.expect(keep_candidate(.{
        .local_id = low,
        .remote_id = high,
        .candidate = .incoming,
        .existing = .outgoing,
    }));
    try std.testing.expect(!keep_candidate(.{
        .local_id = low,
        .remote_id = high,
        .candidate = .outgoing,
        .existing = .incoming,
    }));
    try std.testing.expect(!keep_candidate(.{
        .local_id = high,
        .remote_id = low,
        .candidate = .incoming,
        .existing = .outgoing,
    }));
    try std.testing.expect(keep_candidate(.{
        .local_id = high,
        .remote_id = low,
        .candidate = .outgoing,
        .existing = .incoming,
    }));
}

test "incoming peers: same direction duplicates keep the established connection" {
    const local: [20]u8 = @splat(1);
    const remote: [20]u8 = @splat(2);
    for ([_]Direction{ .incoming, .outgoing }) |direction| {
        try std.testing.expect(!keep_candidate(.{
            .local_id = local,
            .remote_id = remote,
            .candidate = direction,
            .existing = direction,
        }));
        try std.testing.expect(!keep_candidate(.{
            .local_id = remote,
            .remote_id = local,
            .candidate = direction,
            .existing = direction,
        }));
    }
}

test "incoming peers: both ends agree on which duplicate survives" {
    const left: [20]u8 = @splat(3);
    const right: [20]u8 = @splat(7);
    const left_keeps_its_outgoing = keep_candidate(.{
        .local_id = left,
        .remote_id = right,
        .candidate = .outgoing,
        .existing = .incoming,
    });
    const right_keeps_its_incoming = keep_candidate(.{
        .local_id = right,
        .remote_id = left,
        .candidate = .incoming,
        .existing = .outgoing,
    });
    try std.testing.expectEqual(left_keeps_its_outgoing, right_keeps_its_incoming);
}

test "incoming peers: a full swarm evicts the oldest half-open attempt beyond a tenth" {
    const none: [4]?i64 = @splat(null);
    try std.testing.expectEqual(@as(?u8, null), replacement(.{
        .connecting_since_ms = &none,
        .peers_max = 4,
    }));
    const attempts = [_]?i64{ null, 50, 20, 70 };
    try std.testing.expectEqual(@as(?u8, 2), replacement(.{
        .connecting_since_ms = &attempts,
        .peers_max = 4,
    }));
    var wide: [32]?i64 = @splat(null);
    wide[5] = 10;
    wide[9] = 5;
    wide[11] = 8;
    try std.testing.expectEqual(@as(?u8, null), replacement(.{
        .connecting_since_ms = &wide,
        .peers_max = 32,
    }));
    wide[12] = 1;
    try std.testing.expectEqual(@as(?u8, 12), replacement(.{
        .connecting_since_ms = &wide,
        .peers_max = 32,
    }));
}
