const std = @import("std");

pub fn Buffers(comptime buffers_max: u16) type {
    return struct {
        const Self = @This();
        pub const Index = std.math.IntFittingRange(0, buffers_max - 1);

        links: [buffers_max]Index,
        free_head: Index,
        free_len: u16,
        fresh: u16,

        pub fn reset(self: *Self) void {
            self.free_len = 0;
            self.fresh = 0;
        }

        pub fn take(self: *Self) Index {
            if (self.free_len == 0) {
                std.debug.assert(self.fresh < buffers_max);
                self.fresh += 1;
                return @intCast(self.fresh - 1);
            }
            const index = self.free_head;
            self.free_head = self.links[index];
            self.free_len -= 1;
            return index;
        }

        pub fn release(self: *Self, index: Index) void {
            std.debug.assert(index < self.fresh and self.free_len < self.fresh);
            self.links[index] = if (self.free_len == 0) index else self.free_head;
            self.free_head = index;
            self.free_len += 1;
        }
    };
}

test "uTP packet buffers: released buffers are reused before untouched ones" {
    var buffers: Buffers(128) = undefined;
    buffers.reset();
    for (0..100) |_| {
        var taken: [3]Buffers(128).Index = undefined;
        for (&taken) |*index| index.* = buffers.take();
        try std.testing.expect(taken[0] != taken[1] and taken[1] != taken[2]);
        try std.testing.expect(taken[0] != taken[2]);
        for (taken) |index| buffers.release(index);
    }
    try std.testing.expectEqual(@as(u16, 3), buffers.fresh);
    for (0..128) |_| _ = buffers.take();
    try std.testing.expectEqual(@as(u16, 128), buffers.fresh);
    try std.testing.expectEqual(@as(u16, 0), buffers.free_len);
}
