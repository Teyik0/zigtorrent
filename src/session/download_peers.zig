const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");
const piece_blocks = @import("piece_blocks.zig");
const availability = @import("availability.zig");
const scheduler = @import("../torrent/scheduler.zig");
const utp = @import("../net/utp/stream.zig");

pub const peers_capacity_max = scheduler.swarm_peers_max;
pub const peers_inline_max = availability.swarm_inline_max;
pub const peers_default_max = scheduler.swarm_slots_default;
pub const piece_slots_default = scheduler.swarm_slots_default;
pub const piece_bytes_per_peer = 512 * 1024;
pub const piece_region_bytes_min = 64 * 1024 * 1024;
pub const arena_alignment = 64;
const slot_alignment = 16 * 1024;

pub fn piece_slots_target(arena: ?Arena) usize {
    return if (arena == null) piece_slots_default else scheduler.swarm_slots_max;
}

pub fn piece_region_bytes(peers_max: u8) usize {
    return @max(@as(usize, peers_max) * piece_bytes_per_peer, piece_region_bytes_min);
}

pub const Arena = struct {
    bytes: []align(arena_alignment) u8 = &.{},
    peers_count: u8 = 0,
    base_len: usize = lazy_memory.Region.whole,

    pub fn init(allocator: std.mem.Allocator, peers_max: u8) !Arena {
        if (peers_max == 0 or peers_max > peers_capacity_max) return error.InvalidPeerLimit;
        const bytes = try lazy_memory.reserve_aligned(
            allocator,
            u8,
            .fromByteUnits(arena_alignment),
            bytes_required(peers_max),
        );
        if (!lazy_memory.zeroed(allocator)) @memset(bytes[0..pieces_offset(peers_max)], 0);
        return .{
            .bytes = bytes,
            .peers_count = peers_max,
            .base_len = if (lazy_memory.zeroed(allocator))
                pieces_offset(peers_max)
            else
                lazy_memory.Region.whole,
        };
    }

    pub fn region(self: Arena) lazy_memory.Region {
        return .{ .bytes = self.bytes, .base_len = self.base_len };
    }

    pub fn piece_memory(self: Arena, bytes: []u8) piece_blocks.Memory {
        const committed = self.bytes[committed_offset(self.peers_count)..][0..@sizeOf(u32)];
        return .{ .bytes = bytes, .reserved = .{
            .region = self.region(),
            .committed_blocks = @ptrCast(@alignCast(committed)),
        } };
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

fn stride(comptime T: type) usize {
    comptime std.debug.assert(@alignOf(T) <= arena_alignment);
    return std.mem.alignForward(usize, @sizeOf(T), slot_alignment);
}

fn pieces_offset(count: usize) usize {
    comptime std.debug.assert(@alignOf(availability.Bitmap) <= arena_alignment);
    return std.mem.alignForward(usize, committed_offset(count) + @sizeOf(u32), slot_alignment);
}

fn committed_offset(count: usize) usize {
    return std.mem.alignForward(usize, count * @sizeOf(availability.Bitmap), arena_alignment);
}

fn peers_offset(peers_max: u8) usize {
    comptime std.debug.assert(piece_bytes_per_peer % slot_alignment == 0);
    comptime std.debug.assert(piece_region_bytes_min % slot_alignment == 0);
    return pieces_offset(peers_max) + piece_region_bytes(peers_max);
}

pub fn Layout(comptime Peer: type) type {
    return struct {
        pub fn bytes_required(count: usize) usize {
            return peers_offset(@intCast(count)) + count * (stride(Peer) + stride(utp.Workspace));
        }

        pub fn bitmaps(arena: Arena) []availability.Bitmap {
            std.debug.assert(arena.bytes.len >= bytes_required(arena.peers_count));
            const base: [*]availability.Bitmap = @ptrCast(arena.bytes.ptr);
            return base[0..arena.peers_count];
        }

        pub fn pieces(arena: Arena) []u8 {
            std.debug.assert(arena.bytes.len >= bytes_required(arena.peers_count));
            const offset = pieces_offset(arena.peers_count);
            return arena.bytes[offset..][0..piece_region_bytes(arena.peers_count)];
        }

        pub fn peer(arena: Arena, index: usize) *Peer {
            return @ptrCast(@alignCast(peer_slot(arena, index).ptr));
        }

        pub fn claim_peer(arena: Arena, index: usize) error{PeerCapacity}!*Peer {
            arena.region().claim(peer_slot(arena, index)) catch return error.PeerCapacity;
            return peer(arena, index);
        }

        pub fn claim_field(
            arena: Arena,
            index: usize,
            comptime field: std.meta.FieldEnum(Peer),
        ) error{PeerCapacity}!*@FieldType(Peer, @tagName(field)) {
            const pointer = &@field(peer(arena, index).*, @tagName(field));
            arena.region().claim(std.mem.asBytes(pointer)) catch return error.PeerCapacity;
            return pointer;
        }

        pub fn claim_transport(
            arena: Arena,
            index: usize,
        ) error{UtpTransportCapacity}!*utp.Workspace {
            const slot = transport_slot(arena, index);
            arena.region().claim(slot) catch return error.UtpTransportCapacity;
            return @ptrCast(@alignCast(slot.ptr));
        }

        fn peer_slot(arena: Arena, index: usize) []u8 {
            std.debug.assert(index < arena.peers_count);
            std.debug.assert(arena.bytes.len >= bytes_required(arena.peers_count));
            const offset = peers_offset(arena.peers_count) + index * stride(Peer);
            return arena.bytes[offset..][0..stride(Peer)];
        }

        fn transport_slot(arena: Arena, index: usize) []u8 {
            std.debug.assert(index < arena.peers_count);
            std.debug.assert(arena.bytes.len >= bytes_required(arena.peers_count));
            const peers_end = peers_offset(arena.peers_count) + arena.peers_count * stride(Peer);
            const offset = peers_end + index * stride(utp.Workspace);
            return arena.bytes[offset..][0..stride(utp.Workspace)];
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
    const Slots = Layout(Peer);
    const bitmaps = Slots.bitmaps(arena);
    const pieces = Slots.pieces(arena);
    try std.testing.expectEqual(@as(usize, 40), bitmaps.len);
    try std.testing.expect(@intFromPtr(&bitmaps[39]) < @intFromPtr(pieces.ptr));
    const last = try Slots.claim_peer(arena, 39);
    const pieces_end = @intFromPtr(pieces.ptr) + pieces.len;
    try std.testing.expect(pieces_end <= @intFromPtr(Slots.peer(arena, 0)));
    const transport = try Slots.claim_transport(arena, 0);
    try std.testing.expect(@intFromPtr(last) + @sizeOf(Peer) <= @intFromPtr(transport));
    last.value[99] = 7;
    bitmaps[39][availability.bitmap_bytes_max - 1] = 9;
    try std.testing.expectEqual(@as(u8, 7), Slots.peer(arena, 39).value[99]);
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
