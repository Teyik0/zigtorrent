const std = @import("std");
const utp = @import("../net/utp/stream.zig");
const seed_monitor = @import("seed_monitor.zig");
const lazy_memory = @import("../io/lazy_memory.zig");

pub const peers_inline_max = seed_monitor.active_connections_max;
pub const peers_capacity_max = seed_monitor.peers_capacity_max;
pub const peers_default = 8;
pub const arena_alignment = 64;
const slot_alignment = 16 * 1024;

pub const Claim = struct { index: usize, utp: bool = false };

pub const Arena = struct {
    bytes: []align(arena_alignment) u8 = &.{},
    peers_count: u8 = 0,
    reserved: bool = false,

    pub fn init(allocator: std.mem.Allocator, peers_max: u8) !Arena {
        if (peers_max == 0 or peers_max > peers_capacity_max) return error.InvalidPeerLimit;
        const bytes = try lazy_memory.reserve_aligned(
            allocator,
            u8,
            .fromByteUnits(arena_alignment),
            bytes_required(peers_max),
        );
        return .{
            .bytes = bytes,
            .peers_count = peers_max,
            .reserved = lazy_memory.zeroed(allocator),
        };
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

    fn scan_bytes() usize {
        const v1 = @import("seed.zig").PeerWorkspace;
        const v2 = @import("v2_seed.zig").PeerWorkspace;
        return @max(stride(v1), stride(v2));
    }

    pub fn commit_scan(self: Arena) !void {
        if (self.reserved) try lazy_memory.commit(self.bytes[0..scan_bytes()]);
    }

    pub fn empty(self: Arena) void {
        self.give_back(self.bytes);
    }

    fn give_back(self: Arena, bytes: []u8) void {
        if (!self.reserved) return lazy_memory.discard(bytes);
        const offset = @intFromPtr(bytes.ptr) - @intFromPtr(self.bytes.ptr);
        const scan_len = @min(scan_bytes() -| offset, bytes.len);
        lazy_memory.discard(bytes[0..scan_len]);
        lazy_memory.decommit(bytes[scan_len..]);
    }
};

fn stride(comptime T: type) usize {
    comptime std.debug.assert(@alignOf(T) <= arena_alignment);
    return std.mem.alignForward(usize, @sizeOf(T), slot_alignment);
}

fn layout_bytes(comptime Peer: type, count: usize) usize {
    return count * (stride(Peer) + stride(utp.Workspace));
}

const Slot = []align(arena_alignment) u8;

fn peer_slot(comptime Peer: type, arena: Arena, index: usize) Slot {
    std.debug.assert(index < arena.peers_count);
    std.debug.assert(arena.bytes.len >= layout_bytes(Peer, arena.peers_count));
    return @alignCast(arena.bytes[index * stride(Peer) ..][0..stride(Peer)]);
}

fn transport_slot(comptime Peer: type, arena: Arena, index: usize) Slot {
    std.debug.assert(index < arena.peers_count);
    std.debug.assert(arena.bytes.len >= layout_bytes(Peer, arena.peers_count));
    const transport_bytes = stride(utp.Workspace);
    const offset = arena.peers_count * stride(Peer) + index * transport_bytes;
    return @alignCast(arena.bytes[offset..][0..transport_bytes]);
}

pub fn peer(comptime Peer: type, arena: Arena, index: usize) *Peer {
    return @ptrCast(peer_slot(Peer, arena, index).ptr);
}

pub fn transport(comptime Peer: type, arena: Arena, index: usize) *utp.Workspace {
    return @ptrCast(transport_slot(Peer, arena, index).ptr);
}

pub fn claim(comptime Peer: type, arena: Arena, options: Claim) !void {
    if (!arena.reserved) return;
    const slot = peer_slot(Peer, arena, options.index);
    try lazy_memory.commit(slot);
    errdefer arena.give_back(slot);
    if (options.utp) try lazy_memory.commit(transport_slot(Peer, arena, options.index));
}

pub fn release(comptime Peer: type, arena: Arena, options: Claim) void {
    arena.give_back(peer_slot(Peer, arena, options.index));
    if (options.utp) arena.give_back(transport_slot(Peer, arena, options.index));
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

test "seed peers: a claimed peer is zeroed and never touches its neighbours" {
    const Peer = @import("seed.zig").PeerWorkspace;
    var arena: Arena = try .init(std.heap.page_allocator, 4);
    defer arena.deinit(std.heap.page_allocator);
    try arena.commit_scan();
    try claim(Peer, arena, .{ .index = 1, .utp = true });
    try claim(Peer, arena, .{ .index = 3, .utp = true });
    for (0..3) |_| {
        try claim(Peer, arena, .{ .index = 2, .utp = true });
        const slots = [_]Slot{ peer_slot(Peer, arena, 2), transport_slot(Peer, arena, 2) };
        for (slots) |slot| {
            for (slot) |byte| if (byte != 0) return error.TestUnexpectedResult;
            @memset(slot, 0xa5);
        }
        @memset(peer_slot(Peer, arena, 1), 1);
        @memset(peer_slot(Peer, arena, 3), 3);
        release(Peer, arena, .{ .index = 2, .utp = true });
        for (peer_slot(Peer, arena, 1)) |byte| try std.testing.expectEqual(@as(u8, 1), byte);
        for (peer_slot(Peer, arena, 3)) |byte| try std.testing.expectEqual(@as(u8, 3), byte);
    }
}

test "seed peers: the scan memory stays writable after the arena is emptied" {
    const Peer = @import("v2_seed.zig").PeerWorkspace;
    var arena: Arena = try .init(std.heap.page_allocator, 3);
    defer arena.deinit(std.heap.page_allocator);
    try arena.commit_scan();
    try claim(Peer, arena, .{ .index = 0, .utp = true });
    @memset(arena.bytes[0..Arena.scan_bytes()], 7);
    release(Peer, arena, .{ .index = 0, .utp = true });
    arena.empty();
    for (arena.bytes[0..Arena.scan_bytes()]) |*byte| {
        if (byte.* != 0) return error.TestUnexpectedResult;
        byte.* = 7;
    }
}
