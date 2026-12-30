const std = @import("std");
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const BlockState = @import("../torrent/block_picker.zig").BlockState;

pub const slots_max = 255;
pub const chunk_blocks_max = 16;
pub const batch_blocks_max = 4 * chunk_blocks_max;
const slow_write_us = 300;
const slow_block_us = 10;
const slow_writes_min = 8;
const slow_writes_max = 2 * slow_writes_min;
const SlotSet = std.StaticBitSet(slots_max);

pub const Chunk = struct { first: u32, count: u32, last: bool };

pub const Streams = struct {
    hashers: [slots_max]Sha1,
    next_blocks: [slots_max]u32,
    busy: SlotSet,
    doomed: SlotSet,
    runs_min: [slots_max]u8,
    slow_writes: u8,

    pub fn reset(self: *Streams) void {
        self.slow_writes = 0;
        self.busy = .empty;
        self.doomed = .empty;
        @memset(&self.next_blocks, 0);
    }

    pub fn begin(self: *Streams, slot: u8) void {
        self.hashers[slot] = Sha1.init(.{});
        self.next_blocks[slot] = 0;
    }

    pub const Ready = struct { states: []const BlockState, finished: u32, hashed: u32 = 0 };
    pub const Pace = enum(u8) {
        immediate = 1,
        eager = 4,
        full_chunks = chunk_blocks_max,
        full_batches = batch_blocks_max,
    };

    pub fn record_write(self: *Streams, blocks: u32, elapsed_us: u64) void {
        const slow = elapsed_us > slow_write_us + @as(u64, blocks) * slow_block_us;
        const count = self.slow_writes;
        const next = if (slow) @min(count + 1, slow_writes_max) else count -| 1;
        @atomicStore(u8, &self.slow_writes, next, .monotonic);
    }

    pub fn writes_slowly(self: *const Streams) bool {
        return @atomicLoad(u8, &self.slow_writes, .monotonic) >= slow_writes_min;
    }

    pub fn start(self: *Streams, slot: u8, ready: Ready, pace: Pace) bool {
        if (self.busy.isSet(slot)) return false;
        self.runs_min[slot] = @backingInt(pace);
        if (self.chunk(slot, ready) == null) return false;
        self.busy.set(slot);
        return true;
    }

    pub fn chunk(self: *const Streams, slot: u8, ready: Ready) ?Chunk {
        const states = ready.states;
        const first = self.next_blocks[slot] + ready.hashed;
        const complete = ready.finished == states.len;
        const run_min: u32 = self.runs_min[slot];
        const next_min = if (ready.hashed == 0) run_min else @min(run_min, chunk_blocks_max);
        const blocks_min = if (complete) 1 else next_min;
        if (ready.finished -| first < blocks_min) return null;
        const limit = @min(states.len - first, @max(blocks_min, chunk_blocks_max));
        var count: u32 = 0;
        while (count < limit and states[first + count] == .finished) count += 1;
        if (count < blocks_min) return null;
        count = @min(count, chunk_blocks_max);
        return .{ .first = first, .count = count, .last = first + count == states.len };
    }

    pub fn advance(self: *Streams, slot: u8, done: Chunk, hasher: Sha1) void {
        std.debug.assert(self.busy.isSet(slot));
        std.debug.assert(self.next_blocks[slot] == done.first);
        self.hashers[slot] = hasher;
        self.next_blocks[slot] = done.first + done.count;
    }

    pub fn doom(self: *Streams, slot: u8) bool {
        if (!self.busy.isSet(slot)) return false;
        self.doomed.set(slot);
        return true;
    }

    pub fn stop(self: *Streams, slot: u8) bool {
        const doomed = self.doomed.isSet(slot);
        self.busy.unset(slot);
        self.doomed.unset(slot);
        return doomed;
    }
};

pub const Finished = struct { slot: u8, piece_index: u32, chunk: Chunk };

pub const Handover = struct {
    items: [slots_max]Finished = undefined,
    head: usize = 0,
    len: usize = 0,

    pub fn push(self: *Handover, item: Finished) void {
        std.debug.assert(self.len < slots_max);
        self.items[(self.head + self.len) % slots_max] = item;
        self.len += 1;
    }

    pub fn pop(self: *Handover) ?Finished {
        if (self.len == 0) return null;
        const item = self.items[self.head];
        self.head = (self.head + 1) % slots_max;
        self.len -= 1;
        return item;
    }
};

test "piece stream: finished pieces are handed over in order across the ring end" {
    var handover: Handover = .{ .head = slots_max - 1 };
    const chunk: Chunk = .{ .first = 0, .count = 1, .last = true };
    for (0..3) |slot| handover.push(.{ .slot = @intCast(slot), .piece_index = 9, .chunk = chunk });
    for (0..3) |slot| try std.testing.expectEqual(@as(u8, @intCast(slot)), handover.pop().?.slot);
    try std.testing.expect(handover.pop() == null);
}

fn test_streams() !*Streams {
    const streams = try std.testing.allocator.create(Streams);
    streams.reset();
    streams.begin(3);
    return streams;
}

test "piece stream: a chunk needs a full run, except at the end of a piece" {
    const streams = try test_streams();
    defer std.testing.allocator.destroy(streams);
    var states: [chunk_blocks_max + 3]BlockState = @splat(.none);
    @memset(states[1 .. chunk_blocks_max + 1], .finished);
    const blocked: Streams.Ready = .{ .states = &states, .finished = chunk_blocks_max };
    try std.testing.expect(!streams.start(3, blocked, .full_chunks));
    states[0] = .finished;
    const partial: Streams.Ready = .{ .states = &states, .finished = chunk_blocks_max + 1 };
    try std.testing.expect(streams.start(3, partial, .full_chunks));
    try std.testing.expect(!streams.start(3, partial, .full_chunks));
    const first = streams.chunk(3, partial).?;
    try std.testing.expectEqual(
        Chunk{ .first = 0, .count = chunk_blocks_max, .last = false },
        first,
    );
    streams.advance(3, first, Sha1.init(.{}));
    try std.testing.expect(streams.chunk(3, partial) == null);
    @memset(&states, .finished);
    const last = streams.chunk(3, .{ .states = &states, .finished = states.len }).?;
    try std.testing.expectEqual(Chunk{ .first = chunk_blocks_max, .count = 3, .last = true }, last);
    const hashed: Streams.Ready = .{ .states = &states, .finished = states.len, .hashed = 3 };
    try std.testing.expect(streams.chunk(3, hashed) == null);
}

test "piece stream: an eager stream takes short runs until it stops" {
    const streams = try test_streams();
    defer std.testing.allocator.destroy(streams);
    const eager_run = @backingInt(Streams.Pace.eager);
    var states: [chunk_blocks_max]BlockState = @splat(.none);
    @memset(states[0..eager_run], .finished);
    const ready: Streams.Ready = .{ .states = &states, .finished = eager_run };
    try std.testing.expect(!streams.start(3, ready, .full_chunks));
    try std.testing.expect(streams.start(3, ready, .eager));
    const chunk = streams.chunk(3, ready).?;
    try std.testing.expectEqual(Chunk{ .first = 0, .count = eager_run, .last = false }, chunk);
    _ = streams.stop(3);
    try std.testing.expect(!streams.start(3, ready, .full_chunks));
}

test "piece stream: repeated slow writes are grouped until writes are fast again" {
    const streams = try test_streams();
    defer std.testing.allocator.destroy(streams);
    for (0..slow_writes_min - 1) |_| streams.record_write(4, 2000);
    try std.testing.expect(!streams.writes_slowly());
    streams.record_write(4, 2000);
    try std.testing.expect(streams.writes_slowly());
    for (0..2 * slow_writes_max) |_| streams.record_write(batch_blocks_max, 2000);
    try std.testing.expect(streams.writes_slowly());
    for (0..slow_writes_min + 1) |_| streams.record_write(batch_blocks_max, 500);
    try std.testing.expect(!streams.writes_slowly());
}

test "piece stream: a full batch starts only on a whole run and is hashed in chunks" {
    const streams = try test_streams();
    defer std.testing.allocator.destroy(streams);
    var states: [batch_blocks_max + 1]BlockState = @splat(.none);
    @memset(states[0 .. batch_blocks_max - 1], .finished);
    var ready: Streams.Ready = .{ .states = &states, .finished = batch_blocks_max - 1 };
    try std.testing.expect(!streams.start(3, ready, .full_batches));
    states[batch_blocks_max - 1] = .finished;
    ready.finished = batch_blocks_max;
    try std.testing.expect(streams.start(3, ready, .full_batches));
    while (ready.hashed < batch_blocks_max) : (ready.hashed += chunk_blocks_max) {
        const chunk = streams.chunk(3, ready).?;
        try std.testing.expectEqual(ready.hashed, chunk.first);
        try std.testing.expectEqual(chunk_blocks_max, chunk.count);
        try std.testing.expect(!chunk.last);
    }
    try std.testing.expect(streams.chunk(3, ready) == null);
}

test "piece stream: a slot dropped while busy stays reserved until its owner stops" {
    const streams = try test_streams();
    defer std.testing.allocator.destroy(streams);
    const states: [2]BlockState = @splat(.finished);
    try std.testing.expect(!streams.doom(3));
    try std.testing.expect(streams.start(3, .{ .states = &states, .finished = 2 }, .full_chunks));
    try std.testing.expect(streams.doom(3));
    try std.testing.expect(streams.busy.isSet(3));
    try std.testing.expect(streams.stop(3));
    try std.testing.expect(!streams.busy.isSet(3));
    try std.testing.expect(!streams.stop(3));
}
