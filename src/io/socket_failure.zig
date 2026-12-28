const std = @import("std");
const Io = std.Io;

pub const oversized_source: Io.net.IpAddress = .{ .ip4 = .unspecified(0) };
pub const refused_receives_max: u32 = 64;

pub fn operate_contained(
    operate: *const fn (?*anyopaque, Io.Operation) Io.Cancelable!Io.Operation.Result,
    userdata: ?*anyopaque,
    operation: Io.Operation,
) Io.Cancelable!Io.Operation.Result {
    var result = try operate(userdata, operation);
    var receives: u32 = 1;
    while (receive_refused(operation, result) and receives < refused_receives_max) {
        result = try operate(userdata, operation);
        receives += 1;
    }
    return contain(operation, result);
}

pub fn receive_refused(operation: Io.Operation, result: Io.Operation.Result) bool {
    if (operation != .net_receive or result != .net_receive) return false;
    const failure = result.net_receive[0] orelse return false;
    if (result.net_receive[1] != 0) return false;
    return failure == error.PortUnreachable or failure == error.Unexpected;
}

pub fn contain(operation: Io.Operation, result: Io.Operation.Result) Io.Operation.Result {
    return switch (result) {
        .net_read => |read| .{
            .net_read = if (read) |value| value else |err| reset(err),
        },
        .net_write => |written| .{
            .net_write = if (written) |value| value else |err| reset(err),
        },
        .net_receive => |received| .{ .net_receive = contain_receive(operation, received) },
        else => result,
    };
}

fn contain_receive(
    operation: Io.Operation,
    received: @FieldType(Io.Operation.Result, "net_receive"),
) @FieldType(Io.Operation.Result, "net_receive") {
    const failure = received[0] orelse return received;
    if (failure == error.Unexpected) return .{ error.PortUnreachable, received[1] };
    if (failure != error.MessageOversize or operation != .net_receive) return received;
    const receive = operation.net_receive;
    if (receive.message_buffer.len == 0) return received;
    receive.message_buffer[0] = .{
        .from = oversized_source,
        .data = receive.data_buffer,
        .control = &.{},
        .flags = .{ .eor = false, .trunc = true, .ctrunc = false, .oob = false, .errqueue = false },
    };
    return .{ null, 1 };
}

pub fn reset(err: anytype) @TypeOf(err) {
    return replace_unexpected(err, error.ConnectionResetByPeer);
}

pub fn replace_unexpected(err: anytype, replacement: @TypeOf(err)) @TypeOf(err) {
    return if (err == error.Unexpected) replacement else err;
}

fn receive_operation(message: []Io.net.IncomingMessage, data: []u8) Io.Operation {
    return .{ .net_receive = .{
        .socket_handle = undefined,
        .message_buffer = message,
        .data_buffer = data,
        .flags = .{},
    } };
}

test "socket failure: an unexpected stream status only resets that connection" {
    var message: [1]Io.net.IncomingMessage = .{.init};
    var data: [4]u8 = undefined;
    const operation = receive_operation(&message, &data);
    const read_failed: Io.Operation.Result = .{ .net_read = error.Unexpected };
    try std.testing.expectError(
        error.ConnectionResetByPeer,
        contain(operation, read_failed).net_read,
    );
    const write_failed: Io.Operation.Result = .{ .net_write = error.Unexpected };
    try std.testing.expectError(
        error.ConnectionResetByPeer,
        contain(operation, write_failed).net_write,
    );
    const timed_out: Io.Operation.Result = .{ .net_write = error.ConnectionTimedOut };
    try std.testing.expectError(error.ConnectionTimedOut, contain(operation, timed_out).net_write);
    const written: Io.Operation.Result = .{ .net_write = 7 };
    try std.testing.expectEqual(@as(usize, 7), try contain(operation, written).net_write);
}

test "socket failure: an oversized Windows datagram becomes a truncated message" {
    var message: [1]Io.net.IncomingMessage = .{.init};
    var data: [4]u8 = "abcd".*;
    const operation = receive_operation(&message, &data);
    const oversized: Io.Operation.Result = .{ .net_receive = .{ error.MessageOversize, 0 } };
    const received = contain(operation, oversized).net_receive;
    try std.testing.expectEqual(@as(?Io.net.Socket.ReceiveError, null), received[0]);
    try std.testing.expectEqual(@as(usize, 1), received[1]);
    try std.testing.expect(message[0].flags.trunc);
    try std.testing.expect(message[0].from.eql(&oversized_source));
    try std.testing.expectEqual(data.len, message[0].data.len);
}

const RefusedSocket = struct {
    failure: Io.net.Socket.ReceiveError,
    failures_left: u32,
    receives: u32 = 0,

    fn operate(userdata: ?*anyopaque, operation: Io.Operation) Io.Cancelable!Io.Operation.Result {
        const self: *RefusedSocket = @ptrCast(@alignCast(userdata.?));
        self.receives += 1;
        if (self.failures_left > 0) {
            self.failures_left -= 1;
            return .{ .net_receive = .{ self.failure, 0 } };
        }
        operation.net_receive.message_buffer[0] = .{
            .from = oversized_source,
            .data = operation.net_receive.data_buffer[0..1],
            .control = &.{},
            .flags = .{
                .eor = false,
                .trunc = false,
                .ctrunc = false,
                .oob = false,
                .errqueue = false,
            },
        };
        return .{ .net_receive = .{ null, 1 } };
    }
};

test "socket failure: ICMP errors with or without a name do not end a datagram receive" {
    var message: [1]Io.net.IncomingMessage = .{.init};
    var data: [4]u8 = undefined;
    const operation = receive_operation(&message, &data);
    for ([_]Io.net.Socket.ReceiveError{ error.PortUnreachable, error.Unexpected }) |failure| {
        var socket: RefusedSocket = .{ .failure = failure, .failures_left = 3 };
        const received = try operate_contained(RefusedSocket.operate, &socket, operation);
        try std.testing.expect(received.net_receive[0] == null);
        try std.testing.expectEqual(@as(u32, 4), socket.receives);
        var flooded: RefusedSocket = .{
            .failure = failure,
            .failures_left = refused_receives_max,
        };
        const exhausted = try operate_contained(RefusedSocket.operate, &flooded, operation);
        try std.testing.expectEqual(error.PortUnreachable, exhausted.net_receive[0].?);
        try std.testing.expectEqual(refused_receives_max, flooded.receives);
    }
}

test "socket failure: only a datagram receive turns an unexpected status into a refusal" {
    var message: [1]Io.net.IncomingMessage = .{.init};
    var data: [4]u8 = undefined;
    const operation = receive_operation(&message, &data);
    const named: Io.Operation.Result = .{ .net_receive = .{ error.NetworkDown, 0 } };
    try std.testing.expectEqual(error.NetworkDown, contain(operation, named).net_receive[0].?);
    try std.testing.expect(!receive_refused(operation, named));
    const file_read: Io.Operation.Result = .{ .file_read_streaming = error.Unexpected };
    try std.testing.expect(!receive_refused(operation, file_read));
    try std.testing.expectError(
        error.Unexpected,
        contain(operation, file_read).file_read_streaming,
    );
    const unreachable_port: Io.Operation.Result = .{ .net_receive = .{ error.PortUnreachable, 0 } };
    try std.testing.expectEqual(
        error.PortUnreachable,
        contain(operation, unreachable_port).net_receive[0].?,
    );
    const connect_error: Io.net.IpAddress.ConnectError = error.Unexpected;
    try std.testing.expectEqual(error.ConnectionResetByPeer, reset(connect_error));
    const accept_error: Io.net.Server.AcceptError = error.Unexpected;
    try std.testing.expectEqual(
        error.ConnectionAborted,
        replace_unexpected(accept_error, error.ConnectionAborted),
    );
    const refused: Io.net.IpAddress.ConnectError = error.ConnectionRefused;
    try std.testing.expectEqual(error.ConnectionRefused, reset(refused));
}
