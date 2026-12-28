const std = @import("std");
const testing = @import("../io/testing.zig");
const Io = std.Io;

pub fn refused(err: anyerror) bool {
    return err == error.SystemResources;
}

pub fn send(
    io: Io,
    socket: *const Io.net.Socket,
    destination: *const Io.net.IpAddress,
    bytes: []const u8,
    timeout: Io.Timeout,
) Io.net.Socket.SendTimeoutError!void {
    socket.sendTimeout(io, destination, bytes, timeout) catch |err| {
        if (!refused(err)) return err;
    };
}

test "UDP send: a send refused for lack of system buffers is a lost datagram" {
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const base = testing.io();
    const socket = try local.bind(base, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(base);
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(1) } };
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(base, .{ .period = 2 });
    defer refusal.uninstall();
    try std.testing.expectError(
        error.SystemResources,
        socket.sendTimeout(io, &socket.address, "first", timeout),
    );
    try send(io, &socket, &socket.address, "second", timeout);
    try send(io, &socket, &socket.address, "third", timeout);
    try send(io, &socket, &socket.address, "fourth", timeout);
    var bytes: [16]u8 = undefined;
    for ([_][]const u8{ "second", "fourth" }) |expected| {
        const received = try socket.receiveTimeout(base, &bytes, timeout);
        try std.testing.expectEqualStrings(expected, received.data);
    }
    try std.testing.expectEqual(@as(u32, 2), refusal.refused_count());
}
