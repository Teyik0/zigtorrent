const std = @import("std");
const Io = std.Io;

pub const Connection = struct {
    io: Io,
    stream: Io.net.Stream,
    timeout: Io.Timeout,

    pub fn read_exact(self: Connection, bytes: []u8) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            var slices = [_][]u8{bytes[offset..]};
            const result = try self.io.operateTimeout(.{ .net_read = .{
                .socket_handle = self.stream.socket.handle,
                .data = &slices,
            } }, self.timeout);
            const count = (try result.net_read).data_len;
            if (count == 0) return error.EndOfStream;
            offset += count;
        }
    }

    pub fn write_all(self: Connection, bytes: []const u8) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            const result = try self.io.operateTimeout(.{ .net_write = .{
                .socket_handle = self.stream.socket.handle,
                .data = &.{bytes[offset..]},
            } }, self.timeout);
            const count = try result.net_write;
            if (count == 0) return error.EndOfStream;
            offset += count;
        }
    }

    pub fn read_frame(self: Connection, buffer: []u8) ![]u8 {
        var size: [4]u8 = undefined;
        try self.read_exact(&size);
        const length = std.mem.readInt(u32, &size, .big);
        if (length > buffer.len) return error.FrameTooLarge;
        try self.read_exact(buffer[0..length]);
        return buffer[0..length];
    }
};

pub fn deadline(io: Io, timeout_ms: u32) Io.Timeout {
    return (Io.Timeout{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(timeout_ms),
    } }).toDeadline(io);
}

pub fn frame(payload: []const u8, buffer: []u8) ![]u8 {
    if (payload.len + 4 > buffer.len) return error.BufferTooSmall;
    std.mem.writeInt(u32, buffer[0..4], @intCast(payload.len), .big);
    @memcpy(buffer[4..][0..payload.len], payload);
    return buffer[0 .. payload.len + 4];
}

pub fn bounded(
    io: Io,
    comptime operation: anytype,
    arguments: std.meta.ArgsTuple(@TypeOf(operation)),
    timeout_ms: u32,
) !void {
    const Completion = union(enum) { operation: anyerror!void, timer: Io.Cancelable!void };
    var completions: [2]Completion = undefined;
    var select = Io.Select(Completion).init(io, &completions);
    defer while (select.cancel()) |_| {};
    try select.concurrent(.operation, operation, arguments);
    try select.concurrent(.timer, sleep, .{ io, timeout_ms });
    switch (try select.await()) {
        .operation => |result| try result,
        .timer => |result| {
            try result;
            return error.Timeout;
        },
    }
}

fn sleep(io: Io, timeout_ms: u32) Io.Cancelable!void {
    try io.sleep(.fromMilliseconds(timeout_ms), .awake);
}

pub fn connect(io: Io, address: Io.net.IpAddress, timeout_ms: u32) !Io.net.Stream {
    var result: ?Io.net.Stream = null;
    errdefer if (result) |stream| stream.close(io);
    try bounded(io, connect_result, .{ io, address, &result }, timeout_ms);
    return result orelse error.MissingConnection;
}

fn connect_result(io: Io, address: Io.net.IpAddress, result: *?Io.net.Stream) !void {
    result.* = try address.connect(io, .{ .mode = .stream });
}
