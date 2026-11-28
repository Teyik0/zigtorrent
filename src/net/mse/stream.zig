const std = @import("std");
const handshake = @import("handshake.zig");
const Io = std.Io;

pub const Stream = struct {
    session: handshake.Session,
    source: *Io.Reader,
    destination: *Io.Writer,
    reader: Io.Reader = .{
        .vtable = &.{ .stream = reader_stream },
        .buffer = &.{},
        .seek = 0,
        .end = 0,
    },
    writer: Io.Writer = .{ .vtable = &.{ .drain = writer_drain }, .buffer = &.{} },
    initial_offset: usize = 0,
    failure: ?anyerror = null,
    closed: bool = false,

    pub fn cancel(self: *Stream) void {
        self.closed = true;
        self.failure = error.Canceled;
        self.session.clear();
    }

    pub fn read_some(self: *Stream, output: []u8) !usize {
        if (self.failure) |failure| return failure;
        if (self.closed) return error.Closed;
        if (output.len == 0) return 0;
        if (self.initial_offset < self.session.initial_len) {
            const count = @min(output.len, self.session.initial_len - self.initial_offset);
            @memcpy(output[0..count], self.session.initial[self.initial_offset..][0..count]);
            self.initial_offset += count;
            return count;
        }
        output[0] = self.source.takeByte() catch |err| {
            if (err == error.EndOfStream) return 0;
            self.failure = err;
            return err;
        };
        const buffered = self.source.buffered();
        const extra = @min(output.len - 1, buffered.len);
        @memcpy(output[1..][0..extra], buffered[0..extra]);
        self.source.toss(extra);
        const count = extra + 1;
        if (self.session.mode == .rc4) self.session.ciphers.receive.apply(output[0..count]);
        return count;
    }

    pub fn write_all(self: *Stream, bytes: []const u8) !void {
        if (self.failure) |failure| return failure;
        if (self.closed) return error.Closed;
        var buffer: [4096]u8 = undefined;
        var offset: usize = 0;
        while (offset < bytes.len) {
            const count = @min(buffer.len, bytes.len - offset);
            @memcpy(buffer[0..count], bytes[offset..][0..count]);
            if (self.session.mode == .rc4) self.session.ciphers.send.apply(buffer[0..count]);
            self.destination.writeAll(buffer[0..count]) catch |err| {
                self.failure = err;
                return err;
            };
            offset += count;
        }
        self.destination.flush() catch |err| {
            self.failure = err;
            return err;
        };
    }

    fn reader_stream(
        reader: *Io.Reader,
        writer: *Io.Writer,
        limit: Io.Limit,
    ) Io.Reader.StreamError!usize {
        const self: *Stream = @alignCast(@fieldParentPtr("reader", reader));
        if (limit == .nothing) return 0;
        var buffer: [4096]u8 = undefined;
        const count = self.read_some(limit.slice(&buffer)) catch |err| {
            self.failure = err;
            return error.ReadFailed;
        };
        if (count == 0) return error.EndOfStream;
        writer.writeAll(buffer[0..count]) catch |err| {
            self.failure = err;
            return err;
        };
        return count;
    }

    fn writer_drain(
        writer: *Io.Writer,
        data: []const []const u8,
        splat: usize,
    ) Io.Writer.Error!usize {
        const self: *Stream = @alignCast(@fieldParentPtr("writer", writer));
        var count: usize = 0;
        for (data, 0..) |bytes, index| {
            const repeats = if (index == data.len - 1) splat else 1;
            for (0..repeats) |_| {
                self.write_all(bytes) catch |err| {
                    self.failure = err;
                    return error.WriteFailed;
                };
                count += bytes.len;
            }
        }
        return count;
    }
};

test "stream drains initial and encrypted payload and cancels without borrowed bytes" {
    const crypto = @import("cipher.zig");
    var remote = crypto.Pair.init(@splat(1), @splat(2), true);
    defer remote.clear();
    var payload = "wire".*;
    remote.send.apply(&payload);
    var source = Io.Reader.fixed(&payload);
    var sink_bytes: [128]u8 = undefined;
    var sink = Io.Writer.fixed(&sink_bytes);
    var stream: Stream = .{
        .session = .{
            .ciphers = crypto.Pair.init(@splat(1), @splat(2), false),
            .mode = .rc4,
            .infohash = @splat(2),
            .initial_len = 2,
        },
        .source = &source,
        .destination = &sink,
    };
    @memcpy(stream.session.initial[0..2], "IA");
    var output: [32]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 2), try stream.read_some(&output));
    try std.testing.expectEqualStrings("IA", output[0..2]);
    try stream.reader.readSliceAll(output[0..4]);
    try std.testing.expectEqualStrings("wire", output[0..4]);
    try std.testing.expectEqual(@as(usize, 0), try stream.read_some(&output));
    try stream.writer.writeAll("reply");
    try stream.writer.flush();
    remote.receive.apply(sink.buffered());
    try std.testing.expectEqualStrings("reply", sink.buffered());
    stream.cancel();
    try std.testing.expectError(error.Canceled, stream.read_some(&output));
    try std.testing.expectError(error.Canceled, stream.write_all("x"));
    try std.testing.expect(std.mem.allEqual(u8, &stream.session.initial, 0));
}

test "failed encrypted write poisons stream and forbids retry" {
    const crypto = @import("cipher.zig");
    var source = Io.Reader.fixed(&.{});
    var storage: [1]u8 = undefined;
    var destination = Io.Writer.fixed(&storage);
    var stream: Stream = .{
        .session = .{
            .ciphers = crypto.Pair.init(@splat(1), @splat(2), false),
            .mode = .rc4,
            .infohash = @splat(2),
        },
        .source = &source,
        .destination = &destination,
    };
    defer stream.cancel();
    try std.testing.expectError(error.WriteFailed, stream.write_all("too long"));
    try std.testing.expectError(error.WriteFailed, stream.write_all("x"));
    var output: [1]u8 = undefined;
    try std.testing.expectError(error.WriteFailed, stream.read_some(&output));
}
