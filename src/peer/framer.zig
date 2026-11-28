const std = @import("std");
const wire = @import("message.zig");

pub const frame_bytes_max = wire.extension_bytes_max + 6;

pub const Framer = struct {
    buffer: []u8,
    buffered_bytes: usize = 0,
    ready: bool = false,
    failed: bool = false,

    pub const Feed = struct { consumed_bytes: usize, frame: ?[]const u8 };

    pub fn init(buffer: []u8) !Framer {
        if (buffer.len < frame_bytes_max) return error.BufferTooSmall;
        return .{ .buffer = buffer };
    }

    pub fn feed(self: *Framer, source: []const u8) !Feed {
        if (self.failed) return error.ReceiverFailed;
        if (self.ready) return error.MessagePending;
        return self.feed_inner(source) catch |err| {
            self.failed = true;
            return err;
        };
    }

    fn feed_inner(self: *Framer, source: []const u8) !Feed {
        var consumed: usize = 0;
        if (self.buffered_bytes < 4) {
            const count = @min(source.len, 4 - self.buffered_bytes);
            @memcpy(self.buffer[self.buffered_bytes..][0..count], source[0..count]);
            self.buffered_bytes += count;
            consumed = count;
            if (self.buffered_bytes < 4) return .{ .consumed_bytes = consumed, .frame = null };
        }
        const length = std.mem.readInt(u32, self.buffer[0..4], .big);
        if (length > frame_bytes_max - 4) return error.MessageTooLarge;
        const total = @as(usize, length) + 4;
        const count = @min(source.len - consumed, total - self.buffered_bytes);
        @memcpy(self.buffer[self.buffered_bytes..][0..count], source[consumed..][0..count]);
        self.buffered_bytes += count;
        consumed += count;
        self.ready = self.buffered_bytes == total;
        return .{
            .consumed_bytes = consumed,
            .frame = if (self.ready) self.buffer[0..total] else null,
        };
    }

    pub fn release(self: *Framer) void {
        self.ready = false;
        self.buffered_bytes = 0;
    }
};

test "browser download: raw framer preserves concatenated frames and borrowed bytes" {
    var bytes: [frame_bytes_max]u8 = undefined;
    var receiver = try Framer.init(&bytes);
    const source = "\x00\x00\x00\x01\x01\x00\x00\x00\x00";
    for (source[0..4]) |byte| {
        const result = try receiver.feed(&.{byte});
        try std.testing.expectEqual(@as(usize, 1), result.consumed_bytes);
        try std.testing.expect(result.frame == null);
    }
    const first = try receiver.feed(source[4..]);
    try std.testing.expectEqual(@as(usize, 1), first.consumed_bytes);
    try std.testing.expectEqualSlices(u8, source[0..5], first.frame.?);
    try std.testing.expectError(error.MessagePending, receiver.feed(source[5..]));
    receiver.release();
    const second = try receiver.feed(source[5..]);
    try std.testing.expectEqual(@as(usize, 4), second.consumed_bytes);
    try std.testing.expectEqualSlices(u8, source[5..], second.frame.?);
    receiver.release();
    try std.testing.expectError(error.MessageTooLarge, receiver.feed("\xff\xff\xff\xff"));
    try std.testing.expectError(error.ReceiverFailed, receiver.feed(""));
}
