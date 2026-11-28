const std = @import("std");
const Io = std.Io;
const tcp_listener = @import("../../net/tcp_listener.zig");

const echo_bytes = 4096;
const test_timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };

pub const Server = struct {
    server: ?Io.net.Server = null,
    listener: Io.Group = .init,
    handlers: Io.Group = .init,
    accepted: std.atomic.Value(u32) = .init(0),

    pub fn start(self: *Server, io: Io) !void {
        self.server = try tcp_listener.listen(io, .{ .address = .{ .ip4 = .loopback(0) } });
        try self.listener.concurrent(io, serve, .{ self, io });
    }

    pub fn address(self: *const Server) Io.net.IpAddress {
        return self.server.?.socket.address;
    }

    pub fn stop(self: *Server, io: Io) void {
        self.listener.cancel(io);
        self.handlers.cancel(io);
        if (self.server) |*server| server.deinit(io);
        self.server = null;
    }

    fn serve(self: *Server, io: Io) void {
        while (true) {
            const stream = self.server.?.accept(io) catch return;
            _ = self.accepted.fetchAdd(1, .acq_rel);
            self.handlers.concurrent(io, handle, .{ io, stream }) catch {
                stream.close(io);
                return;
            };
        }
    }

    fn handle(io: Io, stream: Io.net.Stream) void {
        defer stream.close(io);
        var buffer: [echo_bytes]u8 = undefined;
        while (true) {
            const count = read_some(io, stream, &buffer) catch return;
            if (count == 0) return;
            write_all(io, stream, buffer[0..count]) catch return;
        }
    }
};

pub fn read_some(io: Io, stream: Io.net.Stream, output: []u8) !usize {
    var slices = [_][]u8{output};
    const result = try io.operateTimeout(.{ .net_read = .{
        .socket_handle = stream.socket.handle,
        .data = &slices,
    } }, test_timeout);
    return (try result.net_read).data_len;
}

pub fn write_all(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
            .header = &.{},
        } }, test_timeout);
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

pub fn round_trip(io: Io, stream: Io.net.Stream, payload: []const u8) !void {
    var writer = try io.concurrent(write_task, .{ io, stream, payload });
    defer writer.cancel(io) catch {};
    var received: [echo_bytes]u8 = undefined;
    var offset: usize = 0;
    while (offset < payload.len) {
        const count = try read_some(io, stream, &received);
        if (count == 0) return error.EndOfStream;
        if (offset + count > payload.len) return error.TestUnexpectedEcho;
        try std.testing.expectEqualSlices(u8, payload[offset..][0..count], received[0..count]);
        offset += count;
    }
    try writer.await(io);
}

fn write_task(io: Io, stream: Io.net.Stream, payload: []const u8) anyerror!void {
    try write_all(io, stream, payload);
}
