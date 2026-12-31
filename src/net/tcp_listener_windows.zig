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

pub const shared_port_attempts_max: u32 = 64;
pub const dynamic_port_first: u16 = 49152;

pub fn listen_shared_port(io: Io, address: Io.net.IpAddress, kernel_backlog: u31) !Io.net.Server {
    std.debug.assert(address.getPort() == 0);
    var attempts: u32 = 0;
    while (attempts < shared_port_attempts_max) : (attempts += 1) {
        var candidate = address;
        candidate.setPort(random_dynamic_port(io));
        if (!try datagram_port_free(io, candidate)) continue;
        return listen(io, candidate, kernel_backlog) catch |err| {
            if (!port_unavailable(err)) return err;
            continue;
        };
    }
    return error.AddressInUse;
}

fn random_dynamic_port(io: Io) u16 {
    var bytes: [2]u8 = undefined;
    io.random(&bytes);
    const span: u16 = std.math.maxInt(u16) - dynamic_port_first + 1;
    return dynamic_port_first + std.mem.readInt(u16, &bytes, .little) % span;
}

pub fn datagram_port_free(io: Io, candidate: Io.net.IpAddress) !bool {
    const socket = candidate.bind(io, .{ .mode = .dgram, .protocol = .udp }) catch |err| {
        if (err == error.Canceled) return error.Canceled;
        return false;
    };
    socket.close(io);
    return true;
}

fn port_unavailable(err: anyerror) bool {
    return err == error.AddressInUse or err == error.AccessDenied or err == error.Unexpected;
}
