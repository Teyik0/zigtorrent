const std = @import("std");
const builtin = @import("builtin");
const lazy_memory = @import("lazy_memory.zig");
const in_place = @import("in_place.zig");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

pub const tasks_per_worker: u32 = if (builtin.os.tag == .windows) 2 else 1;
pub const slots_max = 128 * tasks_per_worker;
pub const slots_capacity_max = 4096 * tasks_per_worker;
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
    touched_len: std.atomic.Value(u32) = .init(0),
    released_since_trim: std.atomic.Value(bool) = .init(false),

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
                    const index: u32 = @intCast(word_index * word_bits + bit);
                    if (index >= self.touched_len.load(.monotonic))
                        _ = self.touched_len.fetchMax(index + 1, .monotonic);
                    return &self.blocks()[index];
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
        if (!self.released_since_trim.load(.monotonic))
            self.released_since_trim.store(true, .release);
    }

    pub fn trim(self: *Pool) void {
        if (!self.released_since_trim.swap(false, .acq_rel)) return;
        const group_len = trim_group_len();
        const touched_len = self.touched_len.load(.acquire);
        const words_touched = (touched_len + word_bits - 1) / word_bits;
        for (self.occupied()[0..words_touched], 0..) |*word, word_index| {
            var bit: usize = 0;
            while (bit < word_bits) : (bit += group_len) {
                if (word_index * word_bits + bit >= touched_len) return;
                self.trim_group(word, word_index * word_bits + bit, group_len);
            }
        }
    }

    fn trim_group(self: *Pool, word: *std.atomic.Value(u64), first: usize, group_len: usize) void {
        const shift: u6 = @intCast(first % word_bits);
        const mask = std.math.shl(u64, low_bits(group_len), shift);
        const taken = word.load(.acquire);
        if (taken & mask != 0) return;
        if (word.cmpxchgStrong(taken, taken | mask, .acq_rel, .acquire) != null) return;
        lazy_memory.discard(std.mem.sliceAsBytes(self.blocks()[first..][0..group_len]));
        _ = word.fetchAnd(~mask, .acq_rel);
    }
};

fn trim_group_len() usize {
    return std.math.clamp(std.heap.pageSize() / slot_bytes, 1, word_bits);
}

fn low_bits(count: usize) u64 {
    std.debug.assert(count >= 1 and count <= word_bits);
    if (count == word_bits) return std.math.maxInt(u64);
    return (@as(u64, 1) << @as(u6, @intCast(count))) - 1;
}

test "I/O pool: trim zeroes free blocks and keeps blocks in use" {
    const storage = try Storage.init(std.heap.page_allocator, 256);
    var owned = storage;
    defer owned.deinit(std.heap.page_allocator);
    const pool = try std.testing.allocator.create(Pool);
    defer std.testing.allocator.destroy(pool);
    in_place.assign_defaults(Pool, pool);
    pool.attach(storage);
    const allocator = pool.allocator();
    var blocks: [24][]align(alignment_bytes) u8 = undefined;
    for (&blocks) |*block| {
        block.* = try allocator.alignedAlloc(u8, .@"64", slot_bytes);
        @memset(block.*, 7);
    }
    try std.testing.expectEqual(@as(u32, 24), pool.touched_len.load(.acquire));
    pool.trim();
    for (blocks) |block| try std.testing.expectEqual(@as(u8, 7), block[slot_bytes - 1]);
    for (blocks[0..20]) |block| allocator.free(block);
    pool.trim();
    for (storage.blocks[0..20]) |*block| try std.testing.expectEqual(@as(u8, 0), block[0]);
    for (blocks[20..]) |block| try std.testing.expectEqual(@as(u8, 7), block[0]);
    try std.testing.expect(!pool.released_since_trim.load(.acquire));
    const again = try allocator.alignedAlloc(u8, .@"64", slot_bytes);
    try std.testing.expectEqual(@intFromPtr(storage.blocks[0][0..].ptr), @intFromPtr(again.ptr));
    allocator.free(again);
    for (blocks[20..]) |block| allocator.free(block);
    try std.testing.expectEqual(@as(u32, 0), pool.snapshot().used);
}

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
