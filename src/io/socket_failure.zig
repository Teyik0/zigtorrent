const std = @import("std");
const Io = std.Io;

pub fn contain(result: Io.Operation.Result) Io.Operation.Result {
    return switch (result) {
        .net_read => |read| .{
            .net_read = if (read) |value| value else |err| reset(err),
        },
        .net_write => |written| .{
            .net_write = if (written) |value| value else |err| reset(err),
        },
        else => result,
    };
}

pub fn reset(err: anytype) @TypeOf(err) {
    return replace_unexpected(err, error.ConnectionResetByPeer);
}

pub fn replace_unexpected(err: anytype, replacement: @TypeOf(err)) @TypeOf(err) {
    return if (err == error.Unexpected) replacement else err;
}

test "socket failure: an unexpected stream status only resets that connection" {
    const read_failed: Io.Operation.Result = .{ .net_read = error.Unexpected };
    try std.testing.expectError(error.ConnectionResetByPeer, contain(read_failed).net_read);
    const write_failed: Io.Operation.Result = .{ .net_write = error.Unexpected };
    try std.testing.expectError(error.ConnectionResetByPeer, contain(write_failed).net_write);
    const timed_out: Io.Operation.Result = .{ .net_write = error.ConnectionTimedOut };
    try std.testing.expectError(error.ConnectionTimedOut, contain(timed_out).net_write);
    const written: Io.Operation.Result = .{ .net_write = 7 };
    try std.testing.expectEqual(@as(usize, 7), try contain(written).net_write);
}

test "socket failure: datagram results and other operations are unchanged" {
    const received: Io.Operation.Result = .{ .net_receive = .{ error.Unexpected, 0 } };
    try std.testing.expectEqual(error.Unexpected, contain(received).net_receive[0].?);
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
