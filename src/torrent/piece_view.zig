const std = @import("std");

pub const block_bytes_len = 16 * 1024;

pub const Run = struct { offset_bytes: u32, bytes: []const u8 };

pub const View = struct {
    memory: []const u8,
    blocks: ?[]const u16 = null,
    length_bytes: usize,

    pub fn contiguous(bytes: []const u8) View {
        return .{ .memory = bytes, .length_bytes = bytes.len };
    }

    pub fn blocks_len(self: View) usize {
        return (self.length_bytes + block_bytes_len - 1) / block_bytes_len;
    }

    pub fn block(self: View, index: usize) []const u8 {
        const begin = index * block_bytes_len;
        std.debug.assert(begin < self.length_bytes);
        const length = @min(self.length_bytes - begin, block_bytes_len);
        const stored = if (self.blocks) |blocks| blocks[index] else index;
        return self.memory[stored * block_bytes_len ..][0..length];
    }

    pub fn section(self: View, first: usize, count: usize) View {
        const begin = first * block_bytes_len;
        std.debug.assert(begin <= self.length_bytes);
        const length = @min(self.length_bytes - begin, count * block_bytes_len);
        const blocks = self.blocks orelse
            return .{ .memory = self.memory[begin..], .length_bytes = length };
        return .{ .memory = self.memory, .blocks = blocks[first..], .length_bytes = length };
    }

    pub fn runs(self: View) Runs {
        return .{ .view = self };
    }
};

pub const Runs = struct {
    view: View,
    next_block: usize = 0,

    pub fn next(self: *Runs) ?Run {
        const count = self.view.blocks_len();
        const first = self.next_block;
        if (first == count) return null;
        const blocks = self.view.blocks orelse {
            self.next_block = count;
            return .{ .offset_bytes = 0, .bytes = self.view.memory[0..self.view.length_bytes] };
        };
        var end = first + 1;
        while (end < count and blocks[end] == blocks[end - 1] + 1) end += 1;
        self.next_block = end;
        const offset = first * block_bytes_len;
        const length = @min(end * block_bytes_len, self.view.length_bytes) - offset;
        const start = @as(usize, blocks[first]) * block_bytes_len;
        return .{
            .offset_bytes = @intCast(offset),
            .bytes = self.view.memory[start..][0..length],
        };
    }
};

test "piece view: scattered blocks merge into the longest contiguous runs" {
    const memory = try std.testing.allocator.alloc(u8, 5 * block_bytes_len);
    defer std.testing.allocator.free(memory);
    for (0..5) |index| {
        @memset(memory[index * block_bytes_len ..][0..block_bytes_len], @intCast(index));
    }
    const view: View = .{
        .memory = memory,
        .blocks = &.{ 3, 4, 0, 2 },
        .length_bytes = 3 * block_bytes_len + 7,
    };
    try std.testing.expectEqual(@as(usize, 4), view.blocks_len());
    try std.testing.expectEqual(@as(usize, 7), view.block(3).len);
    try std.testing.expectEqual(@as(u8, 2), view.block(3)[6]);
    const expected = [_]struct { u32, usize, u8 }{
        .{ 0, 2 * block_bytes_len, 3 },
        .{ 2 * block_bytes_len, block_bytes_len, 0 },
        .{ 3 * block_bytes_len, 7, 2 },
    };
    var iterator = view.runs();
    for (expected) |entry| {
        const run = iterator.next().?;
        try std.testing.expectEqual(entry[0], run.offset_bytes);
        try std.testing.expectEqual(entry[1], run.bytes.len);
        try std.testing.expectEqual(entry[2], run.bytes[0]);
    }
    try std.testing.expect(iterator.next() == null);
}

test "piece view: contiguous bytes stay one run and keep their short last block" {
    var bytes: [block_bytes_len + 3]u8 = @splat(9);
    const view = View.contiguous(&bytes);
    var iterator = view.runs();
    try std.testing.expectEqualSlices(u8, &bytes, iterator.next().?.bytes);
    try std.testing.expect(iterator.next() == null);
    try std.testing.expectEqual(@as(usize, 3), view.block(1).len);
}

test "piece view: a section covers its own blocks and ends with the piece" {
    const memory: [3 * block_bytes_len]u8 = @splat(7);
    const length = 2 * block_bytes_len + 9;
    const scattered: View = .{ .memory = &memory, .blocks = &.{ 2, 0, 1 }, .length_bytes = length };
    const tail = scattered.section(1, 16);
    try std.testing.expectEqual(@as(usize, block_bytes_len + 9), tail.length_bytes);
    try std.testing.expectEqual(memory[0..].ptr, tail.block(0).ptr);
    const plain = View.contiguous(memory[0..length]).section(1, 1);
    try std.testing.expectEqual(memory[block_bytes_len..].ptr, plain.block(0).ptr);
    try std.testing.expectEqual(@as(usize, block_bytes_len), plain.length_bytes);
}
