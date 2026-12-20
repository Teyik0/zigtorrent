const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const native_os = @import("builtin").os.tag;
const Io = std.Io;
const posix = std.posix;

pub fn write(io: Io, stream: Io.net.Stream, bytes: []const u8, timeout: Io.Timeout) !void {
    const deadline = timeout.toTimestamp(io) orelse return error.InvalidTimeout;
    if (deadline.clock != .awake) return error.InvalidDeadline;
    if (native_os == .macos or native_os == .linux) return write_posix(io, stream, bytes, deadline);
    return write_operations(io, stream, bytes, deadline);
}

fn write_operations(
    io: Io,
    stream: Io.net.Stream,
    bytes: []const u8,
    deadline: Io.Clock.Timestamp,
) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        try checkpoint(io, deadline);
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[offset..]},
        } }, .{ .deadline = deadline });
        const written = try result.net_write;
        if (written == 0) return error.WebSocketConnectionTruncated;
        offset += written;
    }
    try checkpoint(io, deadline);
}

fn write_posix(
    io: Io,
    stream: Io.net.Stream,
    bytes: []const u8,
    deadline: Io.Clock.Timestamp,
) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        try checkpoint(io, deadline);
        var vectors: [1]posix.iovec_const = .{.{
            .base = bytes[offset..].ptr,
            .len = bytes.len - offset,
        }};
        const message: posix.msghdr_const = .{
            .name = null,
            .namelen = 0,
            .iov = &vectors,
            .iovlen = 1,
            .control = null,
            .controllen = 0,
            .flags = 0,
        };
        const result = posix.system.sendmsg(
            stream.socket.handle,
            &message,
            posix.MSG.DONTWAIT | posix.MSG.NOSIGNAL,
        );
        switch (posix.errno(result)) {
            .SUCCESS => {
                if (result == 0) return error.WebSocketConnectionTruncated;
                offset += @intCast(result);
            },
            .INTR => continue,
            .AGAIN => try wait_writable(io, stream.socket.handle, deadline),
            .CONNRESET => return error.ConnectionResetByPeer,
            .PIPE, .NOTCONN => return error.SocketUnconnected,
            .NOBUFS, .NOMEM => return error.SystemResources,
            .NETDOWN => return error.NetworkDown,
            .NETUNREACH => return error.NetworkUnreachable,
            .HOSTUNREACH => return error.HostUnreachable,
            .TIMEDOUT => return error.Timeout,
            else => return error.Unexpected,
        }
    }
    try checkpoint(io, deadline);
}

fn checkpoint(io: Io, deadline: Io.Clock.Timestamp) !void {
    try io.checkCancel();
    if (Io.Clock.awake.now(io).nanoseconds >= deadline.raw.nanoseconds) return error.Timeout;
}

fn wait_writable(io: Io, handle: posix.fd_t, deadline: Io.Clock.Timestamp) !void {
    while (true) {
        try checkpoint(io, deadline);
        const remaining = deadline.raw.nanoseconds - Io.Clock.awake.now(io).nanoseconds;
        if (remaining <= 0) return error.Timeout;
        const duration_ms: i32 = @intCast(@max(1, @min(25, @divTrunc(remaining, 1000000))));
        var descriptors: [1]posix.pollfd = .{.{
            .fd = handle,
            .events = posix.POLL.OUT,
            .revents = 0,
        }};
        const result = posix.system.poll(&descriptors, 1, duration_ms);
        switch (posix.errno(result)) {
            .SUCCESS => {},
            .INTR => continue,
            else => return error.Unexpected,
        }
        if (result == 0) continue;
        try checkpoint(io, deadline);
        if (descriptors[0].revents & posix.POLL.NVAL != 0) return error.SocketUnconnected;
        return;
    }
}

test "WebSocket: POSIX writer requires a live monotonic deadline before any syscall" {
    if (native_os != .macos and native_os != .linux) return error.SkipZigTest;
    const stream: Io.net.Stream = .{ .socket = .{
        .handle = -1,
        .address = .{ .ip4 = .loopback(1) },
    } };
    try std.testing.expectError(error.InvalidTimeout, write(testing_io, stream, "x", .none));
    try std.testing.expectError(error.InvalidDeadline, write(testing_io, stream, "x", .{
        .deadline = .{ .clock = .real, .raw = .fromNanoseconds(0) },
    }));
    try std.testing.expectError(error.Timeout, write(testing_io, stream, "x", .{
        .deadline = .{ .clock = .awake, .raw = .fromNanoseconds(0) },
    }));
}

test "WebSocket: operation writer delivers every byte to a reading peer" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const client = try server.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    defer client.close(io);
    const accepted = try server.accept(io);
    defer accepted.close(io);
    var sent: [65536]u8 = undefined;
    for (&sent, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% 7);
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
    var writer = try io.concurrent(write_operations, .{
        io,
        client,
        @as([]const u8, &sent),
        timeout.toTimestamp(io).?,
    });
    defer writer.cancel(io) catch {};
    var received: [65536]u8 = undefined;
    var offset: usize = 0;
    while (offset < received.len) {
        var slices = [_][]u8{received[offset..]};
        const result = try io.operate(.{ .net_read = .{
            .socket_handle = accepted.socket.handle,
            .data = &slices,
        } });
        const count = (try result.net_read).data_len;
        try std.testing.expect(count != 0);
        offset += count;
    }
    try writer.await(io);
    try std.testing.expectEqualSlices(u8, &sent, &received);
}

test "WebSocket: operation writer refuses an expired deadline before writing" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const client = try server.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    defer client.close(io);
    const expired: Io.Clock.Timestamp = .{ .clock = .awake, .raw = .fromNanoseconds(0) };
    try std.testing.expectError(error.Timeout, write_operations(io, client, "x", expired));
}
