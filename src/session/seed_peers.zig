const std = @import("std");
const utp = @import("../net/utp/stream.zig");
const seed_monitor = @import("seed_monitor.zig");
const lazy_memory = @import("../io/lazy_memory.zig");

pub const peers_inline_max = seed_monitor.active_connections_max;
pub const peers_capacity_max = seed_monitor.peers_capacity_max;
pub const peers_default = 8;
pub const arena_alignment = 64;

pub const Arena = struct {
    bytes: []align(arena_alignment) u8 = &.{},
    peers_count: u8 = 0,

    pub fn init(allocator: std.mem.Allocator, peers_max: u8) !Arena {
        if (peers_max == 0 or peers_max > peers_capacity_max) return error.InvalidPeerLimit;
        const bytes = try lazy_memory.reserve_aligned(
            allocator,
            u8,
            .fromByteUnits(arena_alignment),
            bytes_required(peers_max),
        );
        return .{ .bytes = bytes, .peers_count = peers_max };
    }

    pub fn deinit(self: *Arena, allocator: std.mem.Allocator) void {
        lazy_memory.free(allocator, self.bytes);
        self.* = .{};
    }

    pub fn bytes_required(peers_max: u8) usize {
        const v1 = @import("seed.zig").PeerWorkspace;
        const v2 = @import("v2_seed.zig").PeerWorkspace;
        return @max(layout_bytes(v1, peers_max), layout_bytes(v2, peers_max));
    }
};

fn transports_offset(comptime Peer: type, count: usize) usize {
    return std.mem.alignForward(usize, count * @sizeOf(Peer), @alignOf(utp.Workspace));
}

fn layout_bytes(comptime Peer: type, count: usize) usize {
    comptime std.debug.assert(@alignOf(Peer) <= arena_alignment);
    comptime std.debug.assert(@alignOf(utp.Workspace) <= arena_alignment);
    return transports_offset(Peer, count) + count * @sizeOf(utp.Workspace);
}

pub fn peers(comptime Peer: type, arena: Arena) []Peer {
    std.debug.assert(arena.bytes.len >= layout_bytes(Peer, arena.peers_count));
    const base: [*]Peer = @ptrCast(@alignCast(arena.bytes.ptr));
    return base[0..arena.peers_count];
}

pub fn transports(comptime Peer: type, arena: Arena) []utp.Workspace {
    const offset = transports_offset(Peer, arena.peers_count);
    const base: [*]utp.Workspace = @ptrCast(@alignCast(arena.bytes.ptr + offset));
    return base[0..arena.peers_count];
}

pub const LimitOptions = struct {
    peers_max: u8,
    arena: ?Arena,
    monitor_limit: ?u32,
};

pub fn active_limit(options: LimitOptions) !u8 {
    const capacity: u8 = if (options.arena) |arena| arena.peers_count else peers_inline_max;
    if (capacity == 0 or capacity > peers_capacity_max) return error.InvalidPeerLimit;
    if (options.peers_max > capacity) return error.InvalidPeerLimit;
    const requested = if (options.peers_max != 0)
        options.peers_max
    else if (options.arena != null)
        @min(peers_default, capacity)
    else
        capacity;
    const monitor = options.monitor_limit orelse return requested;
    if (monitor == 0) return error.InvalidPeerLimit;
    return @intCast(@min(requested, monitor));
}

test "seed peers: limits honor arena capacity defaults and monitor bounds" {
    try std.testing.expectEqual(@as(u8, 2), try active_limit(.{
        .peers_max = 0,
        .arena = null,
        .monitor_limit = null,
    }));
    try std.testing.expectError(error.InvalidPeerLimit, active_limit(.{
        .peers_max = 3,
        .arena = null,
        .monitor_limit = null,
    }));
    const arena: Arena = .{ .peers_count = 32 };
    try std.testing.expectEqual(@as(u8, 8), try active_limit(.{
        .peers_max = 0,
        .arena = arena,
        .monitor_limit = null,
    }));
    try std.testing.expectEqual(@as(u8, 4), try active_limit(.{
        .peers_max = 32,
        .arena = arena,
        .monitor_limit = 4,
    }));
}
