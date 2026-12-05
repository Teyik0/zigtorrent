const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");
const availability = @import("availability.zig");
const scheduler = @import("../torrent/scheduler.zig");
const utp = @import("../net/utp/stream.zig");

pub const peers_capacity_max = scheduler.swarm_peers_max;
pub const peers_inline_max = availability.swarm_inline_max;
pub const peers_default_max = scheduler.swarm_slots_default;
pub const piece_slots_default = scheduler.swarm_slots_default;
pub const piece_bytes_per_peer = 256 * 1024;
pub const arena_alignment = 64;

pub fn piece_slots_target(arena: ?Arena) usize {
    const memory = arena orelse return piece_slots_default;
    return @max(piece_slots_default, memory.peers_count);
}

pub fn piece_region_bytes(peers_max: u8) usize {
    if (peers_max <= piece_slots_default) return 0;
    return @as(usize, peers_max) * piece_bytes_per_peer;
}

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
        const v1 = Layout(@import("swarm.zig").PeerSlot).bytes_required(peers_max);
        const v2 = Layout(@import("v2_download.zig").PeerSlot).bytes_required(peers_max);
        return @max(v1, v2);
    }
};

pub fn Layout(comptime Peer: type) type {
    comptime std.debug.assert(@alignOf(Peer) <= arena_alignment);
    comptime std.debug.assert(@alignOf(availability.Bitmap) <= arena_alignment);
    comptime std.debug.assert(@alignOf(utp.Workspace) <= arena_alignment);
    return struct {
        fn bitmaps_offset(count: usize) usize {
            return std.mem.alignForward(usize, count * @sizeOf(Peer), arena_alignment);
        }

        fn transports_offset(count: usize) usize {
            const end = bitmaps_offset(count) + count * @sizeOf(availability.Bitmap);
            return std.mem.alignForward(usize, end, arena_alignment);
        }

        fn pieces_offset(count: usize) usize {
            const end = transports_offset(count) + count * @sizeOf(utp.Workspace);
            return std.mem.alignForward(usize, end, arena_alignment);
        }

        pub fn bytes_required(count: usize) usize {
            const peers_count: u8 = @intCast(count);
            return pieces_offset(count) + piece_region_bytes(peers_count);
        }

        pub fn transports(arena: Arena) []utp.Workspace {
            std.debug.assert(arena.bytes.len >= bytes_required(arena.peers_count));
            const offset = transports_offset(arena.peers_count);
            const base: [*]utp.Workspace = @ptrCast(@alignCast(arena.bytes.ptr + offset));
            return base[0..arena.peers_count];
        }

        pub fn pieces(arena: Arena) []u8 {
            std.debug.assert(arena.bytes.len >= bytes_required(arena.peers_count));
            const offset = pieces_offset(arena.peers_count);
            return arena.bytes[offset..][0..piece_region_bytes(arena.peers_count)];
        }

        pub fn peers(arena: Arena) []Peer {
            std.debug.assert(arena.bytes.len >= bytes_required(arena.peers_count));
            const base: [*]Peer = @ptrCast(@alignCast(arena.bytes.ptr));
            return base[0..arena.peers_count];
        }

        pub fn bitmaps(arena: Arena) []availability.Bitmap {
            std.debug.assert(arena.bytes.len >= bytes_required(arena.peers_count));
            const offset = bitmaps_offset(arena.peers_count);
            const base: [*]availability.Bitmap = @ptrCast(arena.bytes.ptr + offset);
            return base[0..arena.peers_count];
        }
    };
}

pub const LimitOptions = struct { peers_max: u8, arena: ?Arena };

pub fn capacity(arena: ?Arena) u8 {
    const memory = arena orelse return peers_inline_max;
    return memory.peers_count;
}

pub fn validate_limit(options: LimitOptions) !void {
    if (options.peers_max == 0 or options.peers_max > capacity(options.arena))
        return error.InvalidPeerLimit;
}

test "download peers: arena layout keeps peers and bitmaps disjoint" {
    const allocator = std.testing.allocator;
    const Peer = struct { value: [100]u8 };
    var arena: Arena = .{
        .bytes = try lazy_memory.alloc_aligned(
            allocator,
            u8,
            .fromByteUnits(arena_alignment),
            Layout(Peer).bytes_required(40),
        ),
        .peers_count = 40,
    };
    defer arena.deinit(allocator);
    const peers = Layout(Peer).peers(arena);
    const bitmaps = Layout(Peer).bitmaps(arena);
    try std.testing.expectEqual(@as(usize, 40), peers.len);
    try std.testing.expectEqual(@as(usize, 40), bitmaps.len);
    const peers_end = @intFromPtr(peers.ptr) + peers.len * @sizeOf(Peer);
    try std.testing.expect(peers_end <= @intFromPtr(bitmaps.ptr));
    const bitmaps_end = @intFromPtr(bitmaps.ptr) + bitmaps.len * @sizeOf(availability.Bitmap);
    try std.testing.expect(bitmaps_end <= @intFromPtr(arena.bytes.ptr) + arena.bytes.len);
    peers[39].value[99] = 7;
    bitmaps[39][availability.bitmap_bytes_max - 1] = 9;
    try std.testing.expectEqual(@as(u8, 7), peers[39].value[99]);
}

test "download peers: limits follow the startup arena and the inline fallback" {
    try validate_limit(.{ .peers_max = peers_inline_max, .arena = null });
    try std.testing.expectError(error.InvalidPeerLimit, validate_limit(.{
        .peers_max = peers_inline_max + 1,
        .arena = null,
    }));
    const arena: Arena = .{ .peers_count = 200 };
    try validate_limit(.{ .peers_max = 200, .arena = arena });
    try std.testing.expectError(error.InvalidPeerLimit, validate_limit(.{
        .peers_max = 201,
        .arena = arena,
    }));
    try std.testing.expectError(error.InvalidPeerLimit, validate_limit(.{
        .peers_max = 0,
        .arena = arena,
    }));
    try std.testing.expectError(error.InvalidPeerLimit, Arena.init(std.testing.allocator, 0));
}
