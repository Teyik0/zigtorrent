const std = @import("std");
const builtin = @import("builtin");
const piece_view = @import("../torrent/piece_view.zig");
const lazy_memory = @import("../io/lazy_memory.zig");

pub const block_bytes_len = piece_view.block_bytes_len;
pub const blocks_max = 8192;
const unmapped = std.math.maxInt(u16);
const words_max = blocks_max / 64;
const commit_blocks = 64;
const headroom_blocks = 1024;
const probe_interval_ms = 1000;
pub const spare_bytes_len = 16 * 1024 * 1024;
pub var refusals_tested: std.atomic.Value(u32) = .init(0);

pub const Reserved = struct { region: lazy_memory.Region, committed_blocks: *u32 };
pub const Memory = struct { bytes: []u8, reserved: ?Reserved = null };
pub const Shape = struct { piece_length_bytes: u64, slots_len: u32 };

pub const Blocks = struct {
    map: [blocks_max]u16,
    used: [words_max]u64,
    piece_blocks: u32,
    blocks_len: u32,
    peak_blocks: u32,
    held_blocks: u32,
    committed_blocks: u32,
    limited: bool,
    probe_ms: i64,
    stalled_ms: ?i64,

    pub fn reset(self: *Blocks, memory: Memory, options: Shape) void {
        const rounded = (options.piece_length_bytes + block_bytes_len - 1) / block_bytes_len;
        const total = rounded * options.slots_len;
        std.debug.assert(total <= blocks_max);
        self.piece_blocks = @intCast(rounded);
        self.blocks_len = @intCast(total);
        self.peak_blocks = 0;
        self.committed_blocks = if (memory.reserved) |reserved| reserved.committed_blocks.* else 0;
        self.limited = false;
        self.probe_ms = 0;
        self.stalled_ms = null;
        @atomicStore(u32, &self.held_blocks, 0, .monotonic);
        @memset(self.map[0..self.blocks_len], unmapped);
        @memset(&self.used, 0);
    }

    pub fn claim(self: *Blocks, slot: u8, block_index: u32) u16 {
        const row = self.slot_row(slot);
        std.debug.assert(block_index < row.len);
        if (row[block_index] != unmapped) return row[block_index];
        const stored = self.follower(row, block_index) orelse self.lowest_free();
        self.used[stored / 64] |= bit(stored);
        self.peak_blocks = @max(self.peak_blocks, @as(u32, stored) + 1);
        row[block_index] = stored;
        self.stalled_ms = null;
        @atomicStore(u32, &self.held_blocks, self.held_blocks + 1, .monotonic);
        return stored;
    }

    pub fn claim_in(
        self: *Blocks,
        memory: Memory,
        slot: u8,
        block_index: u32,
    ) error{PeerCapacity}!u16 {
        const stored = self.claim(slot, block_index);
        if (memory.reserved == null or stored < self.committed_blocks) return stored;
        if (self.commit_through(memory, stored)) return stored;
        self.limited = true;
        self.release_range(slot, block_index, 1);
        self.peak_blocks = @min(self.peak_blocks, self.committed_blocks);
        return error.PeerCapacity;
    }

    pub fn room(self: *const Blocks, requested_blocks: u32) u32 {
        return self.committed_blocks -| self.held_blocks -| requested_blocks;
    }

    pub fn pieces_max(self: *const Blocks) u32 {
        if (!self.limited) return std.math.maxInt(u32);
        return self.committed_blocks / @max(self.piece_blocks, 1);
    }

    pub fn probe(self: *Blocks, memory: Memory, current_ms: i64) void {
        if (current_ms < self.probe_ms) return;
        self.probe_ms = current_ms + probe_interval_ms;
        const least = @max(self.piece_blocks -| self.committed_blocks, commit_blocks);
        const most = @max(headroom_blocks, least);
        var step = most;
        while (!self.commit_through(memory, self.committed_blocks + step - 1)) {
            if (step == least) return;
            step = @max(step / 2, least);
        }
        self.limited = step < most and self.committed_blocks < self.blocks_len;
    }

    pub fn give_back(self: *Blocks, memory: Memory) void {
        const reserved = memory.reserved orelse return;
        if (self.held_blocks != 0 or self.committed_blocks == 0) return;
        const bytes_len = @as(usize, self.committed_blocks) * block_bytes_len;
        reserved.region.empty(memory.bytes[0..bytes_len]);
        self.set_committed(reserved, 0);
        self.peak_blocks = 0;
    }

    fn commit_through(self: *Blocks, memory: Memory, stored: u32) bool {
        const reserved = memory.reserved orelse return true;
        const fitting: u32 = @intCast(memory.bytes.len / block_bytes_len);
        const end = @min(std.mem.alignForward(u32, stored + 1, commit_blocks), fitting);
        const first_bytes = @as(usize, self.committed_blocks) * block_bytes_len;
        const last_bytes = @as(usize, end) * block_bytes_len;
        const part = memory.bytes[first_bytes..last_bytes];
        reserved.region.claim_sparing(part, spare_bytes_len) catch {
            if (comptime builtin.is_test) _ = refusals_tested.fetchAdd(1, .monotonic);
            return false;
        };
        self.set_committed(reserved, end);
        return true;
    }

    fn set_committed(self: *Blocks, reserved: Reserved, count: u32) void {
        self.committed_blocks = count;
        reserved.committed_blocks.* = count;
    }

    pub fn held(self: *const Blocks) u32 {
        return @atomicLoad(u32, &self.held_blocks, .monotonic);
    }

    pub fn release(self: *Blocks, slot: u8) void {
        self.release_range(slot, 0, self.piece_blocks);
    }

    pub fn release_range(self: *Blocks, slot: u8, first: u32, count: u32) void {
        var released: u32 = 0;
        for (self.slot_row(slot)[first..][0..count]) |*stored| {
            if (stored.* == unmapped) continue;
            self.used[stored.* / 64] &= ~bit(stored.*);
            stored.* = unmapped;
            released += 1;
        }
        @atomicStore(u32, &self.held_blocks, self.held_blocks - released, .monotonic);
    }

    pub fn view(self: *Blocks, slot: u8, memory: []const u8, length_bytes: u32) piece_view.View {
        return .{ .memory = memory, .blocks = self.slot_row(slot), .length_bytes = length_bytes };
    }

    fn follower(self: *const Blocks, row: []const u16, block_index: u32) ?u16 {
        if (block_index == 0 or row[block_index - 1] == unmapped) return null;
        const stored = row[block_index - 1] + 1;
        if (stored >= self.peak_blocks) return null;
        return if (self.used[stored / 64] & bit(stored) == 0) stored else null;
    }

    fn lowest_free(self: *const Blocks) u16 {
        for (self.used, 0..) |word, index| {
            if (word == std.math.maxInt(u64)) continue;
            const stored = index * 64 + @ctz(~word);
            std.debug.assert(stored < self.blocks_len);
            return @intCast(stored);
        }
        unreachable;
    }

    fn slot_row(self: *Blocks, slot: u8) []u16 {
        const first = @as(usize, slot) * self.piece_blocks;
        std.debug.assert(first + self.piece_blocks <= self.blocks_len);
        return self.map[first..][0..self.piece_blocks];
    }

    fn bit(stored: u16) u64 {
        return @as(u64, 1) << @intCast(stored % 64);
    }
};

test "piece blocks: only received blocks take memory and freed memory is reused first" {
    const blocks = try std.testing.allocator.create(Blocks);
    defer std.testing.allocator.destroy(blocks);
    blocks.reset(.{ .bytes = &.{} }, .{
        .piece_length_bytes = 4 * block_bytes_len,
        .slots_len = 3,
    });
    try std.testing.expectEqual(@as(u16, 0), blocks.claim(2, 1));
    try std.testing.expectEqual(@as(u16, 1), blocks.claim(0, 0));
    try std.testing.expectEqual(@as(u16, 0), blocks.claim(2, 1));
    try std.testing.expectEqual(@as(u16, 2), blocks.claim(2, 3));
    try std.testing.expectEqual(@as(u32, 3), blocks.peak_blocks);
    try std.testing.expectEqual(@as(u32, 3), blocks.held());
    blocks.release_range(2, 0, 2);
    try std.testing.expectEqual(@as(u32, 2), blocks.held());
    blocks.release(2);
    try std.testing.expectEqual(@as(u32, 1), blocks.held());
    try std.testing.expectEqual(@as(u16, 2), blocks.claim(0, 1));
    try std.testing.expectEqual(@as(u16, 0), blocks.claim(1, 2));
    try std.testing.expectEqual(@as(u32, 3), blocks.peak_blocks);
}

test "piece blocks: memory is claimed as blocks arrive and kept by a reset until it is emptied" {
    const allocator = std.heap.page_allocator;
    const bytes = try lazy_memory.reserve(allocator, u8, 3 * commit_blocks * block_bytes_len);
    defer lazy_memory.free(allocator, bytes);
    const region: lazy_memory.Region = .{ .bytes = bytes, .base_len = 0 };
    var committed_blocks: u32 = 0;
    const memory: Memory = .{
        .bytes = bytes,
        .reserved = .{ .region = region, .committed_blocks = &committed_blocks },
    };
    const shape: Shape = .{ .piece_length_bytes = commit_blocks * block_bytes_len, .slots_len = 3 };
    const blocks = try std.testing.allocator.create(Blocks);
    defer std.testing.allocator.destroy(blocks);
    for (0..2) |_| {
        blocks.reset(memory, shape);
        try std.testing.expectEqual(@as(u32, 0), blocks.committed_blocks);
        for (0..commit_blocks + 1) |index| {
            const slot: u8 = @intCast(index / commit_blocks);
            const stored = try blocks.claim_in(memory, slot, @intCast(index % commit_blocks));
            const block = bytes[@as(usize, stored) * block_bytes_len ..][0..block_bytes_len];
            for (block) |byte| if (byte != 0) return error.TestUnexpectedResult;
            @memset(block, 7);
        }
        try std.testing.expectEqual(@as(u32, 2 * commit_blocks), blocks.committed_blocks);
        blocks.reset(memory, shape);
        try std.testing.expectEqual(@as(u32, 2 * commit_blocks), blocks.committed_blocks);
        _ = try blocks.claim_in(memory, 0, 0);
        try std.testing.expectEqual(@as(u32, 2 * commit_blocks), committed_blocks);
        @memset(bytes[0 .. 2 * commit_blocks * block_bytes_len], 7);
        blocks.release(0);
        blocks.give_back(memory);
        try std.testing.expectEqual(@as(u32, 0), committed_blocks);
    }
}

test "piece blocks: every block of a full window has its own memory" {
    const blocks = try std.testing.allocator.create(Blocks);
    defer std.testing.allocator.destroy(blocks);
    blocks.reset(.{ .bytes = &.{} }, .{
        .piece_length_bytes = 2 * block_bytes_len + 1,
        .slots_len = 50,
    });
    var seen: [150]bool = @splat(false);
    for (0..50) |slot| for (0..3) |index| {
        const stored = blocks.claim(@intCast(slot), @intCast(index));
        try std.testing.expect(!seen[stored]);
        seen[stored] = true;
    };
    for (seen) |value| try std.testing.expect(value);
}
