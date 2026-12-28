const std = @import("std");
const piece_view = @import("../torrent/piece_view.zig");

pub const block_bytes_len = piece_view.block_bytes_len;
pub const blocks_max = 8192;
const unmapped = std.math.maxInt(u16);
const words_max = blocks_max / 64;

pub const Blocks = struct {
    map: [blocks_max]u16,
    used: [words_max]u64,
    piece_blocks: u32,
    blocks_len: u32,
    peak_blocks: u32,
    held_blocks: u32,

    pub fn reset(self: *Blocks, options: struct { piece_length_bytes: u64, slots_len: u32 }) void {
        const rounded = (options.piece_length_bytes + block_bytes_len - 1) / block_bytes_len;
        const total = rounded * options.slots_len;
        std.debug.assert(total <= blocks_max);
        self.piece_blocks = @intCast(rounded);
        self.blocks_len = @intCast(total);
        self.peak_blocks = 0;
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
        @atomicStore(u32, &self.held_blocks, self.held_blocks + 1, .monotonic);
        return stored;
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
    blocks.reset(.{ .piece_length_bytes = 4 * block_bytes_len, .slots_len = 3 });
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

test "piece blocks: every block of a full window has its own memory" {
    const blocks = try std.testing.allocator.create(Blocks);
    defer std.testing.allocator.destroy(blocks);
    blocks.reset(.{ .piece_length_bytes = 2 * block_bytes_len + 1, .slots_len = 50 });
    var seen: [150]bool = @splat(false);
    for (0..50) |slot| for (0..3) |index| {
        const stored = blocks.claim(@intCast(slot), @intCast(index));
        try std.testing.expect(!seen[stored]);
        seen[stored] = true;
    };
    for (seen) |value| try std.testing.expect(value);
}
