const std = @import("std");
const lazy_memory = @import("lazy_memory.zig");
const in_place = @import("in_place.zig");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

pub const slots_max = 128;
pub const slots_capacity_max = 4096;
pub const slot_bytes = 4096;
pub const alignment_bytes = 64;
const word_bits = 64;
const words_len = slots_max / word_bits;

comptime {
    std.debug.assert(slots_max % word_bits == 0);
}

pub const Snapshot = struct {
    calls: usize,
    releases: usize,
    denied: usize,
    used: u32,
    used_max: u32,
    requested_bytes_max: usize,
};

pub const Block = [slot_bytes]u8;
pub const Storage = struct {
    blocks: []align(alignment_bytes) Block,
    occupied: []std.atomic.Value(u64),

    pub fn init(allocator: Allocator, slots: u32) !Storage {
        if (slots == 0 or slots % word_bits != 0 or slots > slots_capacity_max)
            return error.InvalidPoolCapacity;
        const blocks = try lazy_memory.alloc_aligned(
            allocator,
            Block,
            .fromByteUnits(alignment_bytes),
            slots,
        );
        errdefer lazy_memory.free(allocator, blocks);
        const occupied = try lazy_memory.alloc(allocator, std.atomic.Value(u64), slots / word_bits);
        for (occupied) |*word| word.* = .init(0);
        return .{ .blocks = blocks, .occupied = occupied };
    }

    pub fn deinit(self: *Storage, allocator: Allocator) void {
        lazy_memory.free(allocator, self.blocks);
        lazy_memory.free(allocator, self.occupied);
        self.* = undefined;
    }
};

pub const Pool = struct {
    blocks_inline: [slots_max]Block align(alignment_bytes) = undefined,
    occupied_inline: [words_len]std.atomic.Value(u64) = @splat(.init(0)),
    attached: ?Storage = null,
    used: std.atomic.Value(u32) = .init(0),
    calls: std.atomic.Value(usize) = .init(0),
    releases: std.atomic.Value(usize) = .init(0),
    denied: std.atomic.Value(usize) = .init(0),
    used_max: std.atomic.Value(u32) = .init(0),
    requested_bytes_max: std.atomic.Value(usize) = .init(0),

    pub fn attach(self: *Pool, storage: Storage) void {
        std.debug.assert(self.used.load(.acquire) == 0);
        for (storage.occupied) |*word| word.store(0, .release);
        self.attached = storage;
    }

    fn blocks(self: *Pool) []align(alignment_bytes) Block {
        if (self.attached) |storage| return storage.blocks;
        return &self.blocks_inline;
    }

    fn occupied(self: *Pool) []std.atomic.Value(u64) {
        if (self.attached) |storage| return storage.occupied;
        return &self.occupied_inline;
    }

    pub fn allocator(self: *Pool) Allocator {
        return .{ .ptr = self, .vtable = &.{
            .alloc = acquire,
            .resize = Allocator.noResize,
            .remap = Allocator.noRemap,
            .free = release,
        } };
    }

    pub fn snapshot(self: *const Pool) Snapshot {
        return .{
            .calls = self.calls.load(.monotonic),
            .releases = self.releases.load(.monotonic),
            .denied = self.denied.load(.monotonic),
            .used = self.used.load(.acquire),
            .used_max = self.used_max.load(.monotonic),
            .requested_bytes_max = self.requested_bytes_max.load(.monotonic),
        };
    }

    fn acquire(context: *anyopaque, length: usize, alignment: Alignment, _: usize) ?[*]u8 {
        const self: *Pool = @ptrCast(@alignCast(context));
        _ = self.calls.fetchAdd(1, .monotonic);
        _ = self.requested_bytes_max.fetchMax(length, .monotonic);
        if (length <= slot_bytes and alignment.toByteUnits() <= alignment_bytes) {
            for (self.occupied(), 0..) |*word, word_index| {
                if (self.claim(word)) |bit| {
                    const used = self.used.fetchAdd(1, .acq_rel) + 1;
                    _ = self.used_max.fetchMax(used, .monotonic);
                    return &self.blocks()[word_index * word_bits + bit];
                }
            }
        }
        _ = self.denied.fetchAdd(1, .monotonic);
        return null;
    }

    fn claim(_: *Pool, word: *std.atomic.Value(u64)) ?usize {
        for (0..word_bits) |_| {
            const taken = word.load(.acquire);
            const free = ~taken;
            if (free == 0) return null;
            const bit: u6 = @intCast(@ctz(free));
            const desired = taken | (@as(u64, 1) << bit);
            if (word.cmpxchgStrong(taken, desired, .acq_rel, .acquire) == null) return bit;
        }
        return null;
    }

    fn release(context: *anyopaque, memory: []u8, _: Alignment, _: usize) void {
        const self: *Pool = @ptrCast(@alignCast(context));
        const all = self.blocks();
        const base = @intFromPtr(all.ptr);
        const address = @intFromPtr(memory.ptr);
        std.debug.assert(address >= base);
        const offset = address - base;
        std.debug.assert(offset % slot_bytes == 0 and offset / slot_bytes < all.len);
        std.debug.assert(memory.len <= slot_bytes);
        const index = offset / slot_bytes;
        const mask = @as(u64, 1) << @as(u6, @intCast(index % word_bits));
        const previous = self.occupied()[index / word_bits].fetchAnd(~mask, .acq_rel);
        std.debug.assert(previous & mask != 0);
        _ = self.used.fetchSub(1, .acq_rel);
        _ = self.releases.fetchAdd(1, .monotonic);
    }
};

test "I/O pool: capacity, alignment, reuse and rejected growth" {
    const pool = try std.testing.allocator.create(Pool);
    defer std.testing.allocator.destroy(pool);
    in_place.assign_defaults(@TypeOf(pool.*), pool);
    const allocator = pool.allocator();
    var blocks: [slots_max][]align(alignment_bytes) u8 = undefined;
    for (&blocks) |*block| block.* = try allocator.alignedAlloc(u8, .@"64", slot_bytes);
    try std.testing.expectError(error.OutOfMemory, allocator.alloc(u8, 1));
    try std.testing.expect(!allocator.resize(blocks[0], slot_bytes + 1));
    const address = blocks[0].ptr;
    allocator.free(blocks[0]);
    blocks[0] = try allocator.alignedAlloc(u8, .@"64", slot_bytes);
    try std.testing.expectEqual(@intFromPtr(address), @intFromPtr(blocks[0].ptr));
    for (blocks) |block| allocator.free(block);
    try std.testing.expectError(error.OutOfMemory, allocator.alloc(u8, slot_bytes + 1));
    try std.testing.expectError(
        error.OutOfMemory,
        allocator.alignedAlloc(u8, .fromByteUnits(128), 1),
    );
    const snapshot = pool.snapshot();
    try std.testing.expectEqual(@as(u32, 0), snapshot.used);
    try std.testing.expectEqual(@as(u32, slots_max), snapshot.used_max);
    try std.testing.expectEqual(@as(usize, 3), snapshot.denied);
    try std.testing.expectEqual(@as(usize, slots_max + 1), snapshot.releases);
}
