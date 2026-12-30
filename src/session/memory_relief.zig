const std = @import("std");
const block_picker = @import("../torrent/block_picker.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const piece_blocks = @import("piece_blocks.zig");

const full_wait_ms = 1000;
const unfinished_wait_ms = 30_000;

pub fn room(shared: anytype, current_ms: i64) u32 {
    const blocks = &shared.workspace.blocks;
    if (shared.staged or !blocks.limited) return std.math.maxInt(u32);
    const picker = &shared.workspace.picker;
    blocks.probe(shared.block_memory(), current_ms);
    if (!blocks.limited) return std.math.maxInt(u32);
    const requested = picker.requested_count();
    if (stalled(shared, requested, current_ms)) relieve(shared);
    return blocks.room(requested);
}

pub fn pieces_max(shared: anytype) u32 {
    return if (shared.staged) std.math.maxInt(u32) else shared.workspace.blocks.pieces_max();
}

pub fn piece_fits(shared: anytype) bool {
    return shared.workspace.picker.downloading_count() < pieces_max(shared);
}

fn stalled(shared: anytype, requested: u32, current_ms: i64) bool {
    const blocks = &shared.workspace.blocks;
    if (requested != 0 or piece_fits(shared) or !all_droppable(shared)) {
        blocks.stalled_ms = null;
        return false;
    }
    const since_ms = blocks.stalled_ms orelse {
        blocks.stalled_ms = current_ms;
        return false;
    };
    const wait_ms: i64 = if (blocks.room(0) == 0) full_wait_ms else unfinished_wait_ms;
    if (current_ms - since_ms < wait_ms) return false;
    blocks.stalled_ms = null;
    return true;
}

fn all_droppable(shared: anytype) bool {
    for (0..shared.slots_active) |slot| {
        const index = shared.workspace.picker.slot_piece(slot) orelse continue;
        if (!shared.droppable(@intCast(slot), index)) return false;
    }
    return true;
}

fn relieve(shared: anytype) void {
    const blocks = &shared.workspace.blocks;
    const picker = &shared.workspace.picker;
    while (smallest(shared)) |slot| {
        shared.drop_unfinished(slot, picker.slot_piece(slot).?);
        if (picker.downloading_count() <= blocks.pieces_max()) break;
    }
    if (picker.downloading_count() == 0 and blocks.pieces_max() == 0)
        blocks.give_back(shared.block_memory());
}

fn smallest(shared: anytype) ?u8 {
    var chosen: ?u8 = null;
    var chosen_blocks: u32 = std.math.maxInt(u32);
    const picker = &shared.workspace.picker;
    for (0..shared.slots_active) |slot| {
        const index = picker.slot_piece(slot) orelse continue;
        const finished_blocks = picker.progress(index).?.finished;
        if (finished_blocks >= chosen_blocks) continue;
        chosen = @intCast(slot);
        chosen_blocks = finished_blocks;
    }
    return chosen;
}

const test_piece_blocks = 4;
const test_slots = 4;
const TestPicker = block_picker.Picker(.{
    .downloading_max = test_slots,
    .blocks_max = test_piece_blocks,
});

const TestDownload = struct {
    staged: bool = false,
    slots_active: u32 = test_slots,
    workspace: struct { picker: TestPicker, blocks: piece_blocks.Blocks },
    bytes: []u8,
    committed_blocks: u32 = 0,

    fn init(self: *TestDownload, committed_blocks: u32) !void {
        const piece_bytes = test_piece_blocks * piece_blocks.block_bytes_len;
        const bytes_len = test_slots * piece_bytes;
        self.* = .{
            .bytes = try lazy_memory.reserve(std.heap.page_allocator, u8, bytes_len),
            .workspace = .{
                .picker = try TestPicker.init(.{
                    .piece_count = 8,
                    .piece_length_bytes = piece_bytes,
                    .last_piece_length_bytes = piece_bytes,
                }),
                .blocks = undefined,
            },
        };
        const blocks = &self.workspace.blocks;
        blocks.reset(self.block_memory(), .{
            .piece_length_bytes = piece_bytes,
            .slots_len = test_slots,
        });
        blocks.probe(self.block_memory(), 0);
        blocks.limited = true;
        blocks.committed_blocks = committed_blocks;
        blocks.probe_ms = std.math.maxInt(i64);
    }

    fn deinit(self: *TestDownload) void {
        lazy_memory.free(std.heap.page_allocator, self.bytes);
    }

    fn receive(self: *TestDownload, slot: u8, blocks_len: u32) !void {
        const picker = &self.workspace.picker;
        try picker.begin_piece(slot, slot);
        var output: [test_piece_blocks]block_picker.Block = undefined;
        var available: [1]u8 = @splat(0);
        available[0] = @as(u8, 0x80) >> @intCast(slot);
        for (try picker.pick(.{
            .peer = 0,
            .available = &available,
            .have = &.{0},
            .output = output[0..blocks_len],
        })) |block| {
            _ = try picker.mark_writing(0, block);
            _ = self.workspace.blocks.claim(slot, block.block_index);
            _ = try picker.mark_finished(block);
        }
    }

    pub fn block_memory(self: *TestDownload) piece_blocks.Memory {
        return .{ .bytes = self.bytes, .reserved = .{
            .region = .{ .bytes = self.bytes, .base_len = 0 },
            .committed_blocks = &self.committed_blocks,
        } };
    }

    pub fn droppable(self: *const TestDownload, _: u8, index: u32) bool {
        return self.workspace.picker.idle(index);
    }

    pub fn drop_unfinished(self: *TestDownload, slot: u8, index: u32) void {
        self.workspace.picker.drop(index);
        self.workspace.blocks.release(slot);
    }

    fn started(self: *const TestDownload) u32 {
        return self.workspace.picker.downloading_count();
    }
};

test "memory relief: full unfinished pieces give way, smallest first, until the rest fits" {
    var download: TestDownload = undefined;
    try download.init(2 * test_piece_blocks);
    defer download.deinit();
    try download.receive(0, 3);
    try download.receive(1, 3);
    try download.receive(2, 2);
    try std.testing.expectEqual(@as(u32, 0), room(&download, 0));
    try std.testing.expectEqual(@as(u32, 0), room(&download, full_wait_ms - 1));
    try std.testing.expectEqual(@as(u32, 3), download.started());
    try std.testing.expectEqual(@as(u32, 2), room(&download, full_wait_ms));
    try std.testing.expectEqual(@as(u32, 2), download.started());
    try std.testing.expect(download.workspace.picker.slot_piece(2) == null);
    try std.testing.expect(!piece_fits(&download));
}

test "memory relief: nothing is dropped while a block is requested or written" {
    var download: TestDownload = undefined;
    try download.init(test_piece_blocks);
    defer download.deinit();
    try download.receive(0, 3);
    var output: [1]block_picker.Block = undefined;
    const picked = try download.workspace.picker.pick(.{
        .peer = 1,
        .available = &.{0x80},
        .have = &.{0},
        .output = &output,
    });
    try std.testing.expectEqual(@as(usize, 1), picked.len);
    for (0..3) |step| {
        const current_ms = @as(i64, @intCast(step)) * unfinished_wait_ms;
        try std.testing.expectEqual(@as(u32, 0), room(&download, current_ms));
    }
    _ = try download.workspace.picker.mark_writing(1, picked[0]);
    for (3..6) |step| {
        const current_ms = @as(i64, @intCast(step)) * unfinished_wait_ms;
        try std.testing.expectEqual(@as(u32, 1), room(&download, current_ms));
    }
    try std.testing.expectEqual(@as(u32, 1), download.started());
}

test "memory relief: a piece with room left is only dropped after a long silence" {
    var download: TestDownload = undefined;
    try download.init(test_piece_blocks);
    defer download.deinit();
    try download.receive(0, 3);
    try std.testing.expectEqual(@as(u32, 1), room(&download, 0));
    try std.testing.expectEqual(@as(u32, 1), room(&download, unfinished_wait_ms - 1));
    try std.testing.expectEqual(@as(u32, 1), download.started());
    try std.testing.expectEqual(@as(u32, 4), room(&download, unfinished_wait_ms));
    try std.testing.expectEqual(@as(u32, 0), download.started());
}

test "memory relief: blocks already on disk count, so the least complete piece is dropped" {
    var download: TestDownload = undefined;
    try download.init(test_piece_blocks);
    defer download.deinit();
    try download.receive(0, 3);
    download.workspace.blocks.release_range(0, 0, 3);
    try download.receive(1, 1);
    try std.testing.expectEqual(@as(u32, 3), room(&download, 0));
    try std.testing.expectEqual(@as(u32, 4), room(&download, unfinished_wait_ms));
    try std.testing.expectEqual(@as(?u32, 0), download.workspace.picker.slot_piece(0));
    try std.testing.expect(download.workspace.picker.slot_piece(1) == null);
}

test "memory relief: memory too small for a piece goes back and normal service returns" {
    var download: TestDownload = undefined;
    try download.init(test_piece_blocks - 1);
    defer download.deinit();
    try download.receive(0, 3);
    try std.testing.expectEqual(@as(u32, 0), room(&download, 0));
    try std.testing.expectEqual(@as(u32, 0), room(&download, full_wait_ms));
    try std.testing.expectEqual(@as(u32, 0), download.started());
    try std.testing.expectEqual(@as(u32, 0), download.workspace.blocks.committed_blocks);
    try std.testing.expect(!piece_fits(&download));
    download.workspace.blocks.probe_ms = 2 * full_wait_ms;
    try std.testing.expectEqual(@as(u32, 0), room(&download, 2 * full_wait_ms - 1));
    try std.testing.expectEqual(std.math.maxInt(u32), room(&download, 2 * full_wait_ms));
    try std.testing.expect(piece_fits(&download));
    try std.testing.expectEqual(std.math.maxInt(u32), pieces_max(&download));
}
