const std = @import("std");
const Io = std.Io;
const windows = std.os.windows;

pub fn listen(io: Io, address: Io.net.IpAddress, kernel_backlog: u31) !Io.net.Server {
    const socket = try address.bind(io, .{ .mode = .stream, .protocol = .tcp });
    errdefer socket.close(io);
    const backlog: windows.AFD.LISTEN_INFO = .{
        .UseSAN = .FALSE,
        .MaximumConnectionQueue = kernel_backlog,
        .UseDelayedAcceptance = .FALSE,
    };
    const result = try io.operate(.{ .device_io_control = .{
        .file = .{ .handle = socket.handle, .flags = .{ .nonblocking = true } },
        .code = windows.IOCTL.AFD.START_LISTEN,
        .in = std.mem.asBytes(&backlog),
    } });
    switch (result.device_io_control.u.Status) {
        .SUCCESS => {},
        .INSUFFICIENT_RESOURCES => return error.SystemResources,
        else => return error.Unexpected,
    }
    return .{
        .socket = socket,
        .options = if (Io.net.Server.AcceptOptions != void)
            .{ .mode = .stream, .protocol = .tcp }
        else {},
    };
}
