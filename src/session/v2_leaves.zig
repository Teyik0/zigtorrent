const std = @import("std");
const merkle = @import("../torrent/merkle.zig");
const wire = @import("../peer/message.zig");
const piece_view = @import("../torrent/piece_view.zig");
const sha256_pair = @import("../crypto/sha256_pair.zig");
const BlockState = @import("../torrent/block_picker.zig").BlockState;

pub const chunk_blocks_max = 16;

pub const Chunk = struct { first_block: u32, blocks_len: u32 };

pub fn Streams(comptime slots_max: usize, comptime cells_max: usize) type {
    const chunks_max = cells_max / chunk_blocks_max + slots_max;
    return struct {
        const Self = @This();

        const Slot = struct {
            blocks_len: u32 = 0,
            hashed_blocks: u32 = 0,
            hashing: u32 = 0,
            early_blocks: u32 = 0,
        };

        slots: [slots_max]Slot,
        finished: [chunks_max]u8,
        stored: [chunks_max]bool,
        hashes: [cells_max]merkle.Hash,
        row_blocks: u32,

        pub fn configure(self: *Self, row_blocks: u32) void {
            self.row_blocks = row_blocks;
        }

        pub fn open(self: *Self, slot: usize, blocks_len: u32) void {
            const fits = blocks_len <= self.row_blocks;
            self.slots[slot] = .{ .blocks_len = if (fits and self.mapped(slot)) blocks_len else 0 };
            if (!self.mapped(slot)) return;
            @memset(self.chunks(slot), 0);
            @memset(self.stored_chunks(slot), false);
        }

        fn mapped(self: *const Self, slot: usize) bool {
            return (slot + 1) * self.row_blocks <= cells_max;
        }

        fn stored_chunks(self: *Self, slot: usize) []bool {
            const row_chunks = chunks_of(self.row_blocks);
            return self.stored[slot * row_chunks ..][0..row_chunks];
        }

        fn chunks(self: *Self, slot: usize) []u8 {
            const row_chunks = chunks_of(self.row_blocks);
            return self.finished[slot * row_chunks ..][0..row_chunks];
        }

        fn chunks_of(blocks_len: u32) usize {
            return (blocks_len + chunk_blocks_max - 1) / chunk_blocks_max;
        }

        fn row(self: *Self, slot: usize) []merkle.Hash {
            const first = slot * self.row_blocks;
            return self.hashes[first..][0..self.slots[slot].blocks_len];
        }

        pub fn close(self: *Self, slot: usize) void {
            self.slots[slot] = .{};
        }

        pub fn streamed(self: *const Self, slot: usize) bool {
            return self.slots[slot].blocks_len != 0;
        }

        pub fn hashing(self: *const Self, slot: usize) bool {
            return self.slots[slot].hashing != 0;
        }

        pub fn block_finished(self: *Self, slot: usize, block_index: u32) ?Chunk {
            const state = &self.slots[slot];
            if (block_index >= state.blocks_len) return null;
            const chunk_index = block_index / chunk_blocks_max;
            const first_block = chunk_index * chunk_blocks_max;
            const blocks_len = @min(state.blocks_len - first_block, chunk_blocks_max);
            const finished = &self.chunks(slot)[chunk_index];
            finished.* += 1;
            if (finished.* != blocks_len) return null;
            state.hashing += 1;
            return .{ .first_block = first_block, .blocks_len = blocks_len };
        }

        pub fn hash(self: *Self, slot: usize, chunk: Chunk, view: piece_view.View) void {
            const hashes = self.row(slot)[chunk.first_block..][0..chunk.blocks_len];
            var next: usize = 0;
            while (next + 2 <= hashes.len) : (next += 2) {
                const index = chunk.first_block + next;
                sha256_pair.hash(view.block(index), view.block(index + 1), hashes[next..][0..2]);
            }
            if (next == hashes.len) return;
            const last = view.block(chunk.first_block + next);
            std.crypto.hash.sha2.Sha256.hash(last, &hashes[next], .{});
        }

        pub fn chunk_hashed(self: *Self, slot: usize, chunk: Chunk) bool {
            const state = &self.slots[slot];
            state.hashing -= 1;
            state.hashed_blocks += chunk.blocks_len;
            return state.hashed_blocks == state.blocks_len;
        }

        pub fn reserve_early(self: *Self, slot: usize, chunk: Chunk) bool {
            const state = &self.slots[slot];
            const early_blocks = state.early_blocks + chunk.blocks_len;
            if (early_blocks == state.blocks_len) return false;
            state.early_blocks = early_blocks;
            return true;
        }

        pub fn chunk_stored(self: *Self, slot: usize, chunk: Chunk) void {
            self.stored_chunks(slot)[chunk.first_block / chunk_blocks_max] = true;
        }

        pub fn block_stored(self: *const Self, slot: usize, block_index: usize) bool {
            if (!self.mapped(slot) or block_index >= self.row_blocks) return false;
            const first = slot * chunks_of(self.row_blocks);
            return self.stored[first + block_index / chunk_blocks_max];
        }

        pub fn mark_restored(self: *Self, slot: usize, states: []const BlockState) void {
            if (!self.mapped(slot) or states.len > self.row_blocks) return;
            const restored = self.stored_chunks(slot)[0..chunks_of(@intCast(states.len))];
            for (restored, 0..) |*stored, index| {
                const first = index * chunk_blocks_max;
                const chunk = states[first..@min(first + chunk_blocks_max, states.len)];
                stored.* = std.mem.allEqual(BlockState, chunk, .finished);
            }
        }

        pub fn next_unstored(self: *Self, slot: usize, first_block: u32) ?Chunk {
            const blocks_len = self.slots[slot].blocks_len;
            const stored = self.stored_chunks(slot)[0..chunks_of(blocks_len)];
            var first = chunks_of(first_block);
            while (first < stored.len and stored[first]) first += 1;
            if (first >= stored.len) return null;
            var end = first + 1;
            while (end < stored.len and !stored[end]) end += 1;
            const begin: u32 = @intCast(first * chunk_blocks_max);
            const limit: u32 = @intCast(@min(end * chunk_blocks_max, blocks_len));
            return .{
                .first_block = begin,
                .blocks_len = limit - begin,
            };
        }

        pub fn leaves(self: *Self, slot: usize) []const merkle.Hash {
            return self.row(slot);
        }
    };
}

test "v2 leaves: chunks hash out of order and give the same root as the whole piece" {
    const blocks_len = chunk_blocks_max + 3;
    const Leaves = Streams(2, 4 * chunk_blocks_max);
    const streams = try std.testing.allocator.create(Leaves);
    defer std.testing.allocator.destroy(streams);
    const bytes = try std.testing.allocator.alloc(u8, blocks_len * wire.block_bytes_max - 5);
    defer std.testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, index| byte.* = @truncate(index / 7);
    streams.configure(2 * chunk_blocks_max);
    streams.open(1, blocks_len);
    try std.testing.expect(streams.streamed(1));
    var completed: bool = false;
    var chunks_len: usize = 0;
    var index: u32 = blocks_len;
    while (index != 0) {
        index -= 1;
        const chunk = streams.block_finished(1, index) orelse continue;
        try std.testing.expect(!completed and streams.hashing(1));
        streams.hash(1, chunk, .contiguous(bytes));
        completed = streams.chunk_hashed(1, chunk);
        chunks_len += 1;
    }
    try std.testing.expect(completed and !streams.hashing(1));
    try std.testing.expectEqual(@as(usize, 2), chunks_len);
    const piece: merkle.PieceLeaves = .{
        .leaves = streams.leaves(1),
        .file_length_bytes = bytes.len,
        .piece_length_bytes = 2 * chunk_blocks_max * wire.block_bytes_max,
        .piece_index = 0,
    };
    try std.testing.expectEqual(try merkle.root(bytes), try merkle.piece_root_from_leaves(piece));
}

test "v2 leaves: a closed or oversized slot is never streamed" {
    var streams: Streams(1, chunk_blocks_max) = undefined;
    streams.configure(chunk_blocks_max);
    streams.open(0, chunk_blocks_max + 1);
    try std.testing.expect(!streams.streamed(0));
    try std.testing.expectEqual(@as(?Chunk, null), streams.block_finished(0, 0));
    streams.open(0, 1);
    try std.testing.expect(streams.streamed(0));
    streams.close(0);
    try std.testing.expect(!streams.streamed(0));
    streams.configure(2 * chunk_blocks_max);
    streams.open(0, 1);
    try std.testing.expect(!streams.streamed(0));
    try std.testing.expectEqual(@as(?Chunk, null), streams.block_finished(0, 0));
}

test "v2 leaves: chunks stored early leave only the others to write" {
    const Leaves = Streams(2, 8 * chunk_blocks_max);
    const streams = try std.testing.allocator.create(Leaves);
    defer std.testing.allocator.destroy(streams);
    const blocks_len = 3 * chunk_blocks_max + 2;
    streams.configure(4 * chunk_blocks_max);
    streams.open(1, blocks_len);
    const whole: Chunk = .{ .first_block = 0, .blocks_len = blocks_len };
    try std.testing.expectEqual(whole, streams.next_unstored(1, 0).?);
    const second: Chunk = .{ .first_block = chunk_blocks_max, .blocks_len = chunk_blocks_max };
    try std.testing.expect(streams.reserve_early(1, second));
    streams.chunk_stored(1, second);
    const first = streams.next_unstored(1, 0).?;
    try std.testing.expectEqual(Chunk{ .first_block = 0, .blocks_len = chunk_blocks_max }, first);
    const tail = streams.next_unstored(1, first.first_block + first.blocks_len).?;
    try std.testing.expectEqual(@as(u32, 2 * chunk_blocks_max), tail.first_block);
    try std.testing.expectEqual(@as(u32, chunk_blocks_max + 2), tail.blocks_len);
    try std.testing.expect(streams.next_unstored(1, blocks_len) == null);
    streams.open(1, blocks_len);
    try std.testing.expectEqual(whole, streams.next_unstored(1, 0).?);
}

test "v2 leaves: one chunk always waits for the whole piece before it is written" {
    var streams: Streams(1, 2 * chunk_blocks_max) = undefined;
    streams.configure(2 * chunk_blocks_max);
    streams.open(0, chunk_blocks_max + 1);
    const first: Chunk = .{ .first_block = 0, .blocks_len = chunk_blocks_max };
    const last: Chunk = .{ .first_block = chunk_blocks_max, .blocks_len = 1 };
    try std.testing.expect(streams.reserve_early(0, last));
    try std.testing.expect(!streams.reserve_early(0, first));
    streams.open(0, chunk_blocks_max + 1);
    try std.testing.expect(streams.reserve_early(0, first));
    try std.testing.expect(!streams.reserve_early(0, last));
    streams.open(0, 1);
    try std.testing.expect(!streams.reserve_early(0, .{ .first_block = 0, .blocks_len = 1 }));
}
