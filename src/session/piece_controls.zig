const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const lazy_memory = @import("../io/lazy_memory.zig");
const Io = std.Io;
const block_picker = @import("../torrent/block_picker.zig");
const scheduler = @import("../torrent/scheduler.zig");

pub const pieces_max = block_picker.pieces_max;
pub const priority_max = block_picker.priority_max;
pub const priority_default = block_picker.priority_default;
pub const deadlines_max = block_picker.deadlines_max;
pub const deadlines_default = block_picker.deadlines_default;
pub const reads_max = 64;
pub const queue_pieces_max = 64;
pub const queue_blocks_max = 1024;
pub const restore_pieces_max = 32;
pub const Deadline = block_picker.Deadline;
pub const BlockState = block_picker.BlockState;
pub const Unfinished = @import("../storage/resume_data.zig").Unfinished;

pub const QueueEntry = struct {
    piece_index: u32 = 0,
    blocks_count: u16 = 0,
    states: [queue_blocks_max]BlockState = undefined,

    pub fn blocks(self: *const QueueEntry) []const BlockState {
        return self.states[0..self.blocks_count];
    }
};

pub fn validate_deadlines_capacity(capacity: u32) !void {
    if (capacity == 0 or capacity > deadlines_max) return error.InvalidCapacity;
}

pub const Memory = struct {
    priorities: []u8 = &.{},
    availability: []u8 = &.{},
    queue: []QueueEntry = &.{},
    deadlines: []Deadline = &.{},
    deadline_alerts: []bool = &.{},
    deadline_snapshot: []Deadline = &.{},

    pub fn init(allocator: std.mem.Allocator, deadlines_capacity: u32) !Memory {
        try validate_deadlines_capacity(deadlines_capacity);
        var result: Memory = .{};
        errdefer result.deinit(allocator);
        result.priorities = try lazy_memory.alloc(allocator, u8, pieces_max);
        result.availability = try lazy_memory.alloc(allocator, u8, pieces_max);
        result.queue = try lazy_memory.alloc(allocator, QueueEntry, queue_pieces_max);
        result.deadlines = try lazy_memory.alloc(allocator, Deadline, deadlines_capacity);
        result.deadline_alerts = try lazy_memory.alloc(allocator, bool, deadlines_capacity);
        result.deadline_snapshot = try lazy_memory.alloc(allocator, Deadline, deadlines_capacity);
        return result;
    }

    pub fn deinit(self: *Memory, allocator: std.mem.Allocator) void {
        if (self.priorities.len != 0) lazy_memory.free(allocator, self.priorities);
        if (self.availability.len != 0) lazy_memory.free(allocator, self.availability);
        if (self.queue.len != 0) lazy_memory.free(allocator, self.queue);
        if (self.deadlines.len != 0) lazy_memory.free(allocator, self.deadlines);
        if (self.deadline_alerts.len != 0) lazy_memory.free(allocator, self.deadline_alerts);
        if (self.deadline_snapshot.len != 0) lazy_memory.free(allocator, self.deadline_snapshot);
        self.* = .{};
    }

    pub fn discard(self: Memory) void {
        lazy_memory.discard(self.priorities);
        lazy_memory.discard(self.availability);
        lazy_memory.discard(self.queue);
        lazy_memory.discard(self.deadlines);
        lazy_memory.discard(self.deadline_alerts);
        lazy_memory.discard(self.deadline_snapshot);
    }

    pub fn bytes_required(deadlines_capacity: u32) usize {
        const deadline_bytes = 2 * @sizeOf(Deadline) + @sizeOf(bool);
        return 2 * @as(usize, pieces_max) + queue_pieces_max * @sizeOf(QueueEntry) +
            @as(usize, deadlines_capacity) * deadline_bytes;
    }
};

pub const Ready = struct { pieces: []const u32, missing: []const u32 };

pub const Controls = struct {
    mutex: Io.Mutex = .init,
    revision: std.atomic.Value(u64) = .init(0),
    sequential: std.atomic.Value(bool) = .init(false),
    memory: Memory = .{},
    priorities_len: u32 = 0,
    deadlines_len: u32 = 0,
    reads: [reads_max]u32 = undefined,
    reads_len: u8 = 0,
    availability_len: u32 = 0,
    queue_len: u8 = 0,
    queue_published: bool = false,

    pub fn attach(self: *Controls, memory: Memory) void {
        self.memory = memory;
    }

    pub fn clear(self: *Controls) void {
        const memory = self.memory;
        self.* = .{};
        self.memory = memory;
    }

    pub fn current_revision(self: *const Controls) u64 {
        return self.revision.load(.acquire);
    }

    pub fn sequential_download(self: *const Controls) bool {
        return self.sequential.load(.acquire);
    }

    pub fn set_sequential(self: *Controls, enabled: bool) void {
        if (self.sequential.swap(enabled, .acq_rel) != enabled) self.bump();
    }

    fn bump(self: *Controls) void {
        _ = self.revision.fetchAdd(1, .acq_rel);
    }

    pub fn explicit_priorities(self: *Controls, io: Io, output: []u8) ![]const u8 {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const count = self.priorities_len;
        if (count == 0) return output[0..0];
        if (output.len < count) return error.BufferTooSmall;
        @memcpy(output[0..count], self.memory.priorities[0..count]);
        return output[0..count];
    }

    pub fn set_priorities(self: *Controls, io: Io, values: []const u8) !void {
        if (values.len > pieces_max) return error.TooManyPieces;
        for (values) |value| if (value > priority_max) return error.InvalidPiecePriority;
        if (values.len > self.memory.priorities.len) return error.PieceControlsUnavailable;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        @memcpy(self.memory.priorities[0..values.len], values);
        self.priorities_len = @intCast(values.len);
        self.bump();
    }

    pub fn reset_priorities(self: *Controls, io: Io) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.priorities_len == 0) return;
        self.priorities_len = 0;
        self.bump();
    }

    pub fn set_deadline(self: *Controls, io: Io, entry: Deadline, alert: bool) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const position = self.deadline_position(entry.piece_index) orelse position: {
            if (self.deadlines_len == self.memory.deadlines.len) return error.TooManyDeadlines;
            self.deadlines_len += 1;
            break :position self.deadlines_len - 1;
        };
        self.memory.deadlines[position] = entry;
        self.memory.deadline_alerts[position] = alert;
        self.bump();
    }

    pub fn reset_deadline(self: *Controls, io: Io, piece_index: u32) !bool {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const position = self.deadline_position(piece_index) orelse return false;
        self.remove_deadline(position);
        self.bump();
        return true;
    }

    pub fn clear_deadlines(self: *Controls, io: Io) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (self.deadlines_len == 0) return;
        self.deadlines_len = 0;
        self.bump();
    }

    pub fn copy_deadlines(self: *Controls, io: Io, output: []Deadline) ![]const Deadline {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (output.len < self.deadlines_len) return error.BufferTooSmall;
        @memcpy(output[0..self.deadlines_len], self.memory.deadlines[0..self.deadlines_len]);
        return output[0..self.deadlines_len];
    }

    pub fn snapshot_deadlines(self: *Controls, io: Io) ![]const Deadline {
        const copied = try self.copy_deadlines(io, self.memory.deadline_snapshot);
        const sorted = self.memory.deadline_snapshot[0..copied.len];
        block_picker.sort_deadlines(sorted);
        return sorted;
    }

    fn deadline_position(self: *const Controls, piece_index: u32) ?u32 {
        for (self.memory.deadlines[0..self.deadlines_len], 0..) |entry, position| {
            if (entry.piece_index == piece_index) return @intCast(position);
        }
        return null;
    }

    fn remove_deadline(self: *Controls, position: u32) void {
        std.debug.assert(position < self.deadlines_len);
        const last = self.deadlines_len - 1;
        self.memory.deadlines[position] = self.memory.deadlines[last];
        self.memory.deadline_alerts[position] = self.memory.deadline_alerts[last];
        self.deadlines_len = last;
    }

    pub fn request_read(self: *Controls, io: Io, piece_index: u32) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        for (self.reads[0..self.reads_len]) |pending| if (pending == piece_index) return;
        if (self.reads_len == reads_max) return error.TooManyPieceReads;
        self.reads[self.reads_len] = piece_index;
        self.reads_len += 1;
    }

    pub fn take_ready(
        self: *Controls,
        io: Io,
        verified: []const std.atomic.Value(u8),
        output: []u32,
    ) ![]const u32 {
        std.debug.assert(output.len >= reads_max + self.memory.deadlines.len);
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        var count: usize = 0;
        var position: u32 = 0;
        while (position < self.deadlines_len) {
            const entry = self.memory.deadlines[position];
            if (!has_verified(verified, entry.piece_index)) {
                position += 1;
                continue;
            }
            if (self.memory.deadline_alerts[position]) {
                output[count] = entry.piece_index;
                count += 1;
            }
            self.remove_deadline(position);
            self.bump();
        }
        count += self.take_reads(verified, output[count..]);
        return output[0..count];
    }

    fn take_reads(self: *Controls, verified: []const std.atomic.Value(u8), output: []u32) usize {
        var count: usize = 0;
        var kept: u8 = 0;
        for (self.reads[0..self.reads_len]) |piece_index| {
            if (has_verified(verified, piece_index)) {
                output[count] = piece_index;
                count += 1;
                continue;
            }
            self.reads[kept] = piece_index;
            kept += 1;
        }
        self.reads_len = kept;
        return count;
    }

    pub fn publish_availability(self: *Controls, io: Io, counts: []const u8) !void {
        if (counts.len > self.memory.availability.len) return error.PieceControlsUnavailable;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        @memcpy(self.memory.availability[0..counts.len], counts);
        self.availability_len = @intCast(counts.len);
    }

    pub fn copy_availability(self: *Controls, io: Io, output: []u8) !?[]const u8 {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const count = self.availability_len;
        if (count == 0) return null;
        if (output.len < count) return error.BufferTooSmall;
        @memcpy(output[0..count], self.memory.availability[0..count]);
        return output[0..count];
    }

    pub fn publish_queue(self: *Controls, io: Io, entries: []const QueueEntry) !void {
        if (entries.len > self.memory.queue.len) return error.PieceControlsUnavailable;
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        for (entries, self.memory.queue[0..entries.len]) |*source, *target| {
            if (source.blocks_count > queue_blocks_max) return error.InvalidDownloadQueue;
            target.piece_index = source.piece_index;
            target.blocks_count = source.blocks_count;
            @memcpy(target.states[0..source.blocks_count], source.blocks());
        }
        self.queue_len = @intCast(entries.len);
        self.queue_published = true;
    }

    pub fn restore_unfinished(self: *Controls, io: Io, entries: []const Unfinished) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        var count: usize = 0;
        for (entries) |entry| {
            if (count == @min(self.memory.queue.len, restore_pieces_max)) break;
            const blocks_count = entry.bitmask.len * 8;
            if (blocks_count == 0 or blocks_count > queue_blocks_max) continue;
            const target = &self.memory.queue[count];
            target.piece_index = entry.piece;
            target.blocks_count = @intCast(blocks_count);
            for (target.states[0..blocks_count], 0..) |*block, index| {
                const bit = @as(u8, 0x80) >> @intCast(index % 8);
                block.* = if (entry.bitmask[index / 8] & bit != 0) .finished else .none;
            }
            count += 1;
        }
        self.queue_len = @intCast(count);
        self.queue_published = count != 0;
    }

    pub fn copy_queue(self: *Controls, io: Io, output: []QueueEntry) !?[]const QueueEntry {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        if (!self.queue_published) return null;
        if (output.len < self.queue_len) return error.BufferTooSmall;
        for (self.memory.queue[0..self.queue_len], output[0..self.queue_len]) |*source, *target| {
            target.piece_index = source.piece_index;
            target.blocks_count = source.blocks_count;
            @memcpy(target.states[0..source.blocks_count], source.blocks());
        }
        return output[0..self.queue_len];
    }
};

pub const publish_interval_ms = 1000;

pub const Sync = struct {
    revision: ?u64 = null,
    published_ms: ?i64 = null,
    explicit: bool = false,
    deadlines: []Deadline = &.{},
    deadlines_len: u32 = 0,

    pub fn attach(self: *Sync, buffer: []Deadline) void {
        self.deadlines = buffer;
        self.deadlines_len = 0;
        self.revision = null;
    }

    pub fn deadline_entries(self: *const Sync) []const Deadline {
        return self.deadlines[0..self.deadlines_len];
    }

    pub fn load(
        self: *Sync,
        io: Io,
        controls: *Controls,
        piece_count: u32,
        explicit: []u8,
    ) !bool {
        const revision = controls.current_revision();
        if (self.revision == revision) return false;
        const entries = try controls.copy_deadlines(io, self.deadlines);
        var kept: u32 = 0;
        for (entries) |entry| {
            if (entry.piece_index >= piece_count) continue;
            self.deadlines[kept] = entry;
            kept += 1;
        }
        self.deadlines_len = kept;
        block_picker.sort_deadlines(self.deadlines[0..kept]);
        const table = try controls.explicit_priorities(io, explicit);
        self.explicit = table.len == piece_count and piece_count != 0;
        self.revision = revision;
        return true;
    }

    pub fn publish_due(self: *Sync, now_ms: i64, force: bool) bool {
        if (!force) if (self.published_ms) |last| {
            if (now_ms - last < publish_interval_ms) return false;
        };
        self.published_ms = now_ms;
        return true;
    }
};

pub fn merge_priorities(base: []const u8, explicit: []u8) void {
    std.debug.assert(explicit.len >= base.len);
    for (base, explicit[0..base.len]) |file_priority, *effective| {
        if (file_priority == 0) effective.* = 0;
    }
}

pub const RestoredBlocks = struct {
    slots: [scheduler.swarm_slots_max]std.StaticBitSet(queue_blocks_max),

    pub fn clear_slot(self: *RestoredBlocks, slot: usize) void {
        self.slots[slot] = .empty;
    }

    pub fn add(self: *RestoredBlocks, slot: usize, block_index: usize) void {
        self.slots[slot].set(block_index);
    }

    pub fn has(self: *const RestoredBlocks, slot: usize, block_index: usize) bool {
        return self.slots[slot].isSet(block_index);
    }
};

pub fn collect_queue(shared: anytype, slots_len: usize, output: []QueueEntry) []const QueueEntry {
    const picker = &shared.workspace.picker;
    const restored = &shared.workspace.restored;
    var count: usize = 0;
    for (0..slots_len) |slot| {
        if (count == output.len) break;
        const piece_index = picker.slot_piece(slot) orelse continue;
        const active = picker.entry(piece_index) orelse continue;
        const blocks_count = @min(active.block_count, queue_blocks_max);
        const target = &output[count];
        target.piece_index = piece_index;
        target.blocks_count = @intCast(blocks_count);
        for (target.states[0..blocks_count], active.states[0..blocks_count], 0..) |
            *exported,
            state,
            block,
        | {
            const stored = state != .finished or restored.has(slot, block) or
                shared.block_stored(slot, block);
            exported.* = if (stored) state else .writing;
        }
        count += 1;
    }
    return output[0..count];
}

pub fn publish_progress(
    io: Io,
    controls: *Controls,
    counts: []const u8,
    queue: []const QueueEntry,
) !void {
    if (counts.len <= controls.memory.availability.len)
        try controls.publish_availability(io, counts);
    if (queue.len <= controls.memory.queue.len) try controls.publish_queue(io, queue);
}

pub fn unfinished_bitmask(entry: *const QueueEntry, output: []u8) ![]const u8 {
    const length = (@as(usize, entry.blocks_count) + 7) / 8;
    if (output.len < length) return error.BufferTooSmall;
    @memset(output[0..length], 0);
    var finished: usize = 0;
    for (entry.blocks(), 0..) |block, index| {
        if (block != .finished) continue;
        output[index / 8] |= @as(u8, 0x80) >> @intCast(index % 8);
        finished += 1;
    }
    if (finished == 0) return output[0..0];
    return output[0..length];
}

pub fn has_verified(verified: []const std.atomic.Value(u8), piece_index: u32) bool {
    if (piece_index / 8 >= verified.len) return false;
    const mask = @as(u8, 0x80) >> @intCast(piece_index % 8);
    return verified[piece_index / 8].load(.acquire) & mask != 0;
}

pub const Span = struct { first_piece: u32, end_piece: u32 };

pub fn derive_priorities(
    spans: []const Span,
    file_priorities: []const u8,
    output: []u8,
) []const u8 {
    std.debug.assert(spans.len == file_priorities.len);
    @memset(output, 0);
    for (spans, file_priorities) |span, priority| {
        const end = @min(span.end_piece, output.len);
        var piece = span.first_piece;
        while (piece < end) : (piece += 1) output[piece] = @max(output[piece], priority);
    }
    return output;
}

const test_deadlines_capacity = 24;

const TestControls = struct {
    controls: Controls = .{},
    priorities: [16]u8 = undefined,
    availability: [16]u8 = undefined,
    queue: [2]QueueEntry = undefined,
    deadlines: [test_deadlines_capacity]Deadline = undefined,
    deadline_alerts: [test_deadlines_capacity]bool = undefined,
    deadline_snapshot: [test_deadlines_capacity]Deadline = undefined,

    fn attach(self: *TestControls) void {
        self.controls.attach(.{
            .priorities = &self.priorities,
            .availability = &self.availability,
            .queue = &self.queue,
            .deadlines = &self.deadlines,
            .deadline_alerts = &self.deadline_alerts,
            .deadline_snapshot = &self.deadline_snapshot,
        });
    }
};

test "piece controls: priorities validate, round trip and survive clear of values" {
    const io = testing_io;
    var fixture: TestControls = .{};
    fixture.attach();
    const controls = &fixture.controls;
    var output: [16]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try controls.explicit_priorities(io, &output)).len);
    try std.testing.expectError(
        error.InvalidPiecePriority,
        controls.set_priorities(io, &.{ 1, 8 }),
    );
    const before = controls.current_revision();
    try controls.set_priorities(io, &.{ 0, 7, 4 });
    try std.testing.expect(controls.current_revision() > before);
    try std.testing.expectEqualSlices(u8, &.{ 0, 7, 4 }, try controls.explicit_priorities(
        io,
        &output,
    ));
    try std.testing.expectError(error.PieceControlsUnavailable, controls.set_priorities(
        io,
        &@as([17]u8, @splat(1)),
    ));
    controls.set_sequential(true);
    try std.testing.expect(controls.sequential_download());
    controls.clear();
    try std.testing.expect(!controls.sequential_download());
    try std.testing.expectEqual(@as(usize, 0), (try controls.explicit_priorities(io, &output)).len);
    try std.testing.expectEqual(@as(usize, 16), controls.memory.priorities.len);
}

test "piece controls: deadlines replace, reset, and fire read alerts once verified" {
    const io = testing_io;
    var fixture: TestControls = .{};
    fixture.attach();
    const controls = &fixture.controls;
    try controls.set_deadline(io, .{ .piece_index = 3, .deadline_ms = 50 }, true);
    try controls.set_deadline(io, .{ .piece_index = 5, .deadline_ms = 10 }, false);
    try controls.set_deadline(io, .{ .piece_index = 3, .deadline_ms = 20 }, true);
    var copied: [test_deadlines_capacity]Deadline = undefined;
    const listed = try controls.copy_deadlines(io, &copied);
    try std.testing.expectEqual(@as(usize, 2), listed.len);
    try std.testing.expectEqual(@as(u64, 20), listed[0].deadline_ms);
    try std.testing.expect(try controls.reset_deadline(io, 5));
    try std.testing.expect(!try controls.reset_deadline(io, 5));
    try controls.request_read(io, 1);
    try controls.request_read(io, 1);
    var verified: [2]std.atomic.Value(u8) = @splat(.init(0));
    var ready: [reads_max + test_deadlines_capacity]u32 = undefined;
    const none = try controls.take_ready(io, &verified, &ready);
    try std.testing.expectEqual(@as(usize, 0), none.len);
    verified[0].store(0x50, .release);
    try std.testing.expectEqualSlices(u32, &.{ 3, 1 }, try controls.take_ready(
        io,
        &verified,
        &ready,
    ));
    try std.testing.expectEqual(@as(usize, 0), (try controls.copy_deadlines(io, &copied)).len);
    const drained = try controls.take_ready(io, &verified, &ready);
    try std.testing.expectEqual(@as(usize, 0), drained.len);
}

test "piece controls: deadline capacity is bounded and alert flags follow compaction" {
    const io = testing_io;
    var fixture: TestControls = .{};
    fixture.attach();
    const controls = &fixture.controls;
    const capacity = test_deadlines_capacity;
    for (0..capacity) |index| try controls.set_deadline(io, .{
        .piece_index = @intCast(index),
        .deadline_ms = capacity - index,
    }, index == capacity - 1);
    try std.testing.expectError(error.TooManyDeadlines, controls.set_deadline(io, .{
        .piece_index = capacity,
        .deadline_ms = 0,
    }, false));
    const sorted = try controls.snapshot_deadlines(io);
    try std.testing.expectEqual(@as(usize, capacity), sorted.len);
    try std.testing.expect(block_picker.deadlines_sorted(sorted));
    try std.testing.expectEqual(@as(u32, capacity - 1), sorted[0].piece_index);
    try std.testing.expect(try controls.reset_deadline(io, 0));
    var verified: [capacity / 8]std.atomic.Value(u8) = @splat(.init(0xff));
    var ready: [reads_max + capacity]u32 = undefined;
    const fired = try controls.take_ready(io, &verified, &ready);
    try std.testing.expectEqualSlices(u32, &.{capacity - 1}, fired);
    try controls.clear_deadlines(io);
}

test "piece controls: availability and queue are absent until published" {
    const io = testing_io;
    var fixture: TestControls = .{};
    fixture.attach();
    const controls = &fixture.controls;
    var counts: [16]u8 = undefined;
    try std.testing.expect(try controls.copy_availability(io, &counts) == null);
    try controls.publish_availability(io, &.{ 2, 0, 1 });
    try std.testing.expectEqualSlices(u8, &.{ 2, 0, 1 }, (try controls.copy_availability(
        io,
        &counts,
    )).?);
    var entries: [2]QueueEntry = undefined;
    try std.testing.expect(try controls.copy_queue(io, &entries) == null);
    var source: [1]QueueEntry = .{.{ .piece_index = 9, .blocks_count = 2 }};
    source[0].states[0] = .finished;
    source[0].states[1] = .requested;
    try controls.publish_queue(io, &source);
    const queue = (try controls.copy_queue(io, &entries)).?;
    try std.testing.expectEqual(@as(u32, 9), queue[0].piece_index);
    try std.testing.expectEqualSlices(BlockState, &.{ .finished, .requested }, queue[0].blocks());
}

test "piece controls: derived priorities take the highest overlapping file priority" {
    var output: [5]u8 = undefined;
    const derived = derive_priorities(&.{
        .{ .first_piece = 0, .end_piece = 2 },
        .{ .first_piece = 1, .end_piece = 4 },
        .{ .first_piece = 4, .end_piece = 4 },
    }, &.{ 4, 7, 1 }, &output);
    try std.testing.expectEqualSlices(u8, &.{ 4, 7, 7, 7, 0 }, derived);
}

test "piece controls: sync reloads on revision, filters deadlines and merges file priorities" {
    const io = testing_io;
    var fixture: TestControls = .{};
    fixture.attach();
    const controls = &fixture.controls;
    var sync: Sync = .{};
    var sync_buffer: [test_deadlines_capacity]Deadline = undefined;
    sync.attach(&sync_buffer);
    var explicit: [16]u8 = undefined;
    try std.testing.expect(try sync.load(io, controls, 4, &explicit));
    try std.testing.expect(!sync.explicit);
    try std.testing.expect(!try sync.load(io, controls, 4, &explicit));
    try controls.set_priorities(io, &.{ 0, 5, 6, 7 });
    try controls.set_deadline(io, .{ .piece_index = 9, .deadline_ms = 1 }, false);
    try controls.set_deadline(io, .{ .piece_index = 2, .deadline_ms = 3 }, false);
    try controls.set_deadline(io, .{ .piece_index = 1, .deadline_ms = 2 }, false);
    try std.testing.expect(try sync.load(io, controls, 4, &explicit));
    try std.testing.expect(sync.explicit);
    try std.testing.expectEqual(@as(usize, 2), sync.deadline_entries().len);
    try std.testing.expectEqual(@as(u32, 1), sync.deadline_entries()[0].piece_index);
    try std.testing.expectEqual(@as(u32, 2), sync.deadline_entries()[1].piece_index);
    merge_priorities(&.{ 4, 4, 0, 4 }, explicit[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 5, 0, 7 }, explicit[0..4]);
    try std.testing.expect(sync.publish_due(0, false));
    try std.testing.expect(!sync.publish_due(publish_interval_ms - 1, false));
    try std.testing.expect(sync.publish_due(publish_interval_ms - 1, true));
    try std.testing.expect(sync.publish_due(2 * publish_interval_ms, false));
}

test "piece controls: unfinished masks mark finished blocks most significant bit first" {
    var entry: QueueEntry = .{ .piece_index = 3, .blocks_count = 10 };
    @memset(entry.states[0..10], .requested);
    var mask: [2]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try unfinished_bitmask(&entry, &mask)).len);
    entry.states[0] = .finished;
    entry.states[9] = .finished;
    try std.testing.expectEqualSlices(u8, &.{ 0x80, 0x40 }, try unfinished_bitmask(&entry, &mask));
    try std.testing.expectError(error.BufferTooSmall, unfinished_bitmask(&entry, mask[0..1]));
}
