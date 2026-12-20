const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const windows = std.os.windows;

pub fn abort(io: Io, stream: Io.net.Stream) Io.net.ShutdownError!void {
    if (builtin.os.tag != .windows) return stream.shutdown(io, .both);
    var info: windows.AFD.PARTIAL_DISCONNECT_INFO = .{
        .DisconnectMode = .{ .SEND = true, .RECEIVE = true, .ABORTIVE = true },
        .Timeout = -1,
    };
    const result = try io.operate(.{ .device_io_control = .{
        .file = .{ .handle = stream.socket.handle, .flags = .{ .nonblocking = false } },
        .code = windows.IOCTL.AFD.PARTIAL_DISCONNECT,
        .in = std.mem.asBytes(&info),
    } });
    return switch (result.device_io_control.u.Status) {
        .SUCCESS => {},
        .INSUFFICIENT_RESOURCES => error.SystemResources,
        else => error.Unexpected,
    };
}

const PendingRead = struct {
    stream: Io.net.Stream,
    finished: std.atomic.Value(bool) = .init(false),

    fn run(self: *PendingRead, io: Io) void {
        defer self.finished.store(true, .release);
        var bytes: [8]u8 = undefined;
        var slices = [_][]u8{&bytes};
        const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(10) } };
        _ = io.operateTimeout(.{ .net_read = .{
            .socket_handle = self.stream.socket.handle,
            .data = &slices,
        } }, timeout) catch {};
    }
};

test "stream abort: a pending read ends promptly" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    const client = try server.socket.address.connect(io, .{ .mode = .stream });
    defer client.close(io);
    const accepted = try server.accept(io);
    defer accepted.close(io);
    var pending: PendingRead = .{ .stream = client };
    var future = try io.concurrent(PendingRead.run, .{ &pending, io });
    defer future.cancel(io);
    try io.sleep(.fromMilliseconds(20), .awake);
    try abort(io, client);
    for (0..200) |_| {
        if (pending.finished.load(.acquire)) return;
        try io.sleep(.fromMilliseconds(5), .awake);
    }
    return error.Timeout;
}
