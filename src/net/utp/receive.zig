const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../../io/testing.zig").io();
const socket_mtu = @import("socket_mtu.zig");
const Io = std.Io;
const linux = std.os.linux;

pub const batch_max = 8;
pub const port_batch_max = if (builtin.os.tag == .linux) batch_max else 1;
const poll_resolution_ns = std.time.ns_per_ms;
pub const Result = struct { ?Io.net.Socket.ReceiveTimeoutError, usize };

pub fn many(
    io: Io,
    socket: *const Io.net.Socket,
    messages: []Io.net.IncomingMessage,
    buffer: []u8,
    timeout: Io.Timeout,
) Result {
    std.debug.assert(messages.len != 0 and messages.len <= batch_max);
    if (builtin.os.tag != .linux or !socket_mtu.native_io(io))
        return socket.receiveManyTimeout(io, messages, buffer, .{}, timeout);
    const count = queued(socket.handle, messages, buffer);
    if (count != 0) return .{ null, count };
    const remaining_ns = remaining(io, timeout);
    if (remaining_ns >= poll_resolution_ns)
        return socket.receiveManyTimeout(io, messages[0..1], buffer, .{}, timeout);
    if (remaining_ns > 0) io.sleep(.fromNanoseconds(remaining_ns), .awake) catch |err|
        return .{ err, 0 };
    const late_count = queued(socket.handle, messages, buffer);
    return .{ if (late_count == 0) error.Timeout else null, late_count };
}

fn remaining(io: Io, timeout: Io.Timeout) i96 {
    const until = timeout.toDurationFromNow(io) orelse return poll_resolution_ns;
    return until.raw.nanoseconds;
}

fn queued(
    handle: Io.net.Socket.Handle,
    messages: []Io.net.IncomingMessage,
    buffer: []u8,
) usize {
    var addresses: [batch_max]Io.Threaded.PosixAddress = undefined;
    var vectors: [batch_max]std.posix.iovec = undefined;
    var headers: [batch_max]linux.mmsghdr = undefined;
    const slot_bytes = buffer.len / messages.len;
    for (0..messages.len) |index| {
        vectors[index] = .{ .base = buffer[index * slot_bytes ..].ptr, .len = slot_bytes };
        headers[index] = .{ .len = 0, .hdr = .{
            .name = &addresses[index].any,
            .namelen = @sizeOf(Io.Threaded.PosixAddress),
            .iov = vectors[index..][0..1],
            .iovlen = 1,
            .control = null,
            .controllen = 0,
            .flags = 0,
        } };
    }
    const received = linux.recvmmsg(
        handle,
        &headers,
        @intCast(messages.len),
        linux.MSG.DONTWAIT,
        null,
    );
    if (linux.errno(received) != .SUCCESS) return 0;
    for (messages[0..received], 0..) |*message, index| message.* = .{
        .from = Io.Threaded.addressFromPosix(&addresses[index]),
        .data = buffer[index * slot_bytes ..][0..headers[index].len],
        .control = &.{},
        .flags = .{
            .eor = false,
            .trunc = headers[index].hdr.flags & linux.MSG.TRUNC != 0,
            .ctrunc = false,
            .oob = false,
            .errqueue = false,
        },
    };
    return received;
}

test "uTP receive: queued datagrams keep their order, source, length and truncation" {
    const io = testing_io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const receiver = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer receiver.close(io);
    const senders = [2]Io.net.Socket{
        try local.bind(io, .{ .mode = .dgram, .protocol = .udp }),
        try local.bind(io, .{ .mode = .dgram, .protocol = .udp }),
    };
    defer for (senders) |sender| sender.close(io);
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };
    const payload = "0123456789abcdef";
    const sent_count = batch_max + 3;
    for (0..sent_count) |index| try senders[index % 2].sendTimeout(
        io,
        &receiver.address,
        payload[0 .. index + 1],
        timeout,
    );
    var buffer: [batch_max * 10]u8 = undefined;
    var total: usize = 0;
    while (total < sent_count) {
        var messages: [batch_max]Io.net.IncomingMessage = @splat(.init);
        const failure, const count = many(io, &receiver, &messages, &buffer, timeout);
        if (failure) |err| return err;
        for (messages[0..count]) |message| {
            try std.testing.expect(message.from.eql(&senders[total % 2].address));
            if (builtin.os.tag == .linux) {
                const kept = @min(total + 1, 10);
                try std.testing.expectEqualStrings(payload[0..kept], message.data);
                try std.testing.expectEqual(total + 1 > kept, message.flags.trunc);
            }
            total += 1;
        }
    }
    const expired: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1) } };
    var messages: [batch_max]Io.net.IncomingMessage = @splat(.init);
    const failure, _ = many(io, &receiver, &messages, &buffer, expired);
    try std.testing.expectEqual(error.Timeout, failure.?);
}
