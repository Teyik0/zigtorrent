const std = @import("std");
const rtc = @import("connection.zig");
const Io = std.Io;

pub const Driver = struct {
    context: *anyopaque,
    progress: *const fn (*anyopaque, Io.Timeout) anyerror!void,
};

pub const Stream = struct {
    connection: *rtc.Connection,
    io: Io,
    driver: Driver,
    timeout: Io.Timeout,
    reader: Io.Reader = .{
        .vtable = &.{ .stream = reader_stream },
        .buffer = &.{},
        .seek = 0,
        .end = 0,
    },
    writer: Io.Writer = .{ .vtable = &.{ .drain = writer_drain }, .buffer = &.{} },
    loan: ?rtc.Borrow = null,
    offset: usize = 0,
    failure: ?anyerror = null,
    eof: bool = false,

    pub fn set_timeout(self: *Stream, timeout: Io.Timeout) !void {
        if (timeout != .deadline) return error.RtcDeadlineRequired;
        if (timeout.deadline.clock != .awake) return error.RtcClockUnsupported;
        self.timeout = timeout;
    }

    pub fn read_some(self: *Stream, output: []u8) !usize {
        try self.check_buffer(output);
        if (output.len == 0) return 0;
        var empty_messages: u8 = 0;
        while (true) {
            try self.check_live();
            if (self.loan == null) self.loan = try self.connection.next_message();
            if (self.loan) |loan| {
                const count = @min(output.len, loan.bytes.len - self.offset);
                @memcpy(output[0..count], loan.bytes[self.offset..][0..count]);
                self.offset += count;
                if (self.offset == loan.bytes.len) {
                    try self.connection.release(loan.token);
                    self.loan = null;
                    self.offset = 0;
                }
                if (count != 0) return count;
                empty_messages += 1;
                if (empty_messages == 64) return error.RtcStreamReadBudget;
            } else {
                if (self.eof) return 0;
                try self.progress();
            }
        }
    }

    pub fn read_all(self: *Stream, output: []u8) !void {
        var offset: usize = 0;
        while (offset < output.len) {
            const count = try self.read_some(output[offset..]);
            if (count == 0) return if (offset == 0) error.EndOfStream else error.TruncatedFrame;
            offset += count;
        }
    }

    pub fn write_all(self: *Stream, source: []const u8) !void {
        try self.check_buffer(source);
        var offset: usize = 0;
        while (offset < source.len) {
            try self.check_live();
            if (self.eof) return error.EndOfStream;
            const count = @min(source.len - offset, self.connection.options.message_bytes_max);
            self.connection.send(source[offset..][0..count], self.now_ms()) catch |err| {
                if (err != error.SctpSendQueueFull) return err;
                try self.progress();
                continue;
            };
            offset += count;
            try self.progress();
            if (self.eof) return error.EndOfStream;
        }
    }

    pub fn cancel(self: *Stream) void {
        self.failure = error.RtcCanceled;
        self.loan = null;
        self.offset = 0;
        self.connection.cancel();
    }

    fn progress(self: *Stream) !void {
        try self.check_live();
        self.driver.progress(self.driver.context, self.timeout) catch |err| {
            if (self.connection.failure) |failure| {
                self.failure = failure;
                return failure;
            }
            if (err == error.EndOfStream) {
                self.eof = true;
                return;
            }
            self.failure = err;
            self.connection.cancel();
            return err;
        };
    }

    fn check_live(self: *Stream) !void {
        if (self.failure) |err| return err;
        if (self.connection.failure) |err| return err;
        try self.io.checkCancel();
        const timeout = self.timeout;
        if (timeout != .deadline) return error.RtcDeadlineRequired;
        const end = timeout.deadline;
        if (end.clock != .awake) return error.RtcClockUnsupported;
        if (end.raw.nanoseconds <= Io.Clock.awake.now(self.io).nanoseconds)
            return error.Timeout;
    }

    fn now_ms(self: *Stream) u64 {
        return @intCast(@max(0, Io.Clock.awake.now(self.io).toMilliseconds()));
    }

    fn check_buffer(self: *Stream, bytes: []const u8) !void {
        const areas = [_][]const u8{
            std.mem.asBytes(self),
            std.mem.asBytes(self.connection),
            std.mem.asBytes(self.connection.workspace),
        };
        for (areas) |area| {
            if (overlap(bytes, area)) return error.RtcAliasedBuffer;
        }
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
        try writer.writeAll(buffer[0..count]);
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

fn overlap(a: []const u8, b: []const u8) bool {
    if (a.len == 0 or b.len == 0) return false;
    const x = @intFromPtr(a.ptr);
    const y = @intFromPtr(b.ptr);
    return if (x >= y) x - y < b.len else y - x < a.len;
}
