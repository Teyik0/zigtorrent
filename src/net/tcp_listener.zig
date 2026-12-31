const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const Io = std.Io;
const posix = std.posix;
const Threaded = Io.Threaded;
const windows_listener = @import("tcp_listener_windows.zig");

pub const Options = struct { address: Io.net.IpAddress, kernel_backlog: u31 = 16 };

pub fn listen(io: Io, options: Options) !Io.net.Server {
    try @import("utp/address.zig").validate_listen(options.address);
    const native = io.vtable.netListenIp == Threaded.global_single_threaded.io().vtable.netListenIp;
    if (native and comptime supported())
        return if (options.address.getPort() == 0)
            listen_native_shared_port(io, options)
        else
            listen_native(io, options);
    if (native and builtin.os.tag == .windows) return listen_windows(io, options);
    return options.address.listen(io, .{ .kernel_backlog = options.kernel_backlog });
}

fn listen_windows(io: Io, options: Options) !Io.net.Server {
    const backlog = options.kernel_backlog;
    if (options.address.getPort() != 0)
        return windows_listener.listen(io, options.address, backlog);
    return windows_listener.listen_shared_port(io, options.address, backlog);
}

fn listen_native_shared_port(io: Io, options: Options) !Io.net.Server {
    for (0..windows_listener.shared_port_attempts_max) |_|
        return try listen_if_datagram_free(io, options) orelse continue;
    return listen_native(io, options);
}

fn listen_if_datagram_free(io: Io, options: Options) !?Io.net.Server {
    var server = try listen_native(io, options);
    errdefer server.deinit(io);
    if (try windows_listener.datagram_port_free(io, server.socket.address)) return server;
    server.deinit(io);
    return null;
}

fn listen_native(io: Io, options: Options) !Io.net.Server {
    try io.checkCancel();
    const flags = posix.SOCK.STREAM | if (builtin.os.tag == .linux) posix.SOCK.CLOEXEC else 0;
    const result = posix.system.socket(
        Threaded.posixAddressFamily(&options.address),
        flags,
        posix.IPPROTO.TCP,
    );
    try require_success(posix.errno(result));
    const fd: posix.fd_t = @intCast(result);
    errdefer Threaded.closeFd(fd);
    if (builtin.os.tag == .macos) {
        try require_success(posix.errno(posix.system.fcntl(
            fd,
            posix.F.SETFD,
            @as(usize, posix.FD_CLOEXEC),
        )));
        try set_option(fd, posix.SOL.SOCKET, posix.SO.NOSIGPIPE, 1);
    }
    try set_option(fd, posix.SOL.SOCKET, posix.SO.REUSEADDR, 1);
    try set_option(fd, posix.IPPROTO.TCP, posix.TCP.NODELAY, 1);
    if (options.address == .ip6)
        try set_option(fd, posix.IPPROTO.IPV6, posix.IPV6.V6ONLY, 1);
    var native: Threaded.PosixAddress = undefined;
    var length = Threaded.addressToPosix(&options.address, &native);
    try require_success(posix.errno(posix.system.bind(fd, &native.any, length)));
    try require_success(posix.errno(posix.system.listen(fd, options.kernel_backlog)));
    length = @sizeOf(Threaded.PosixAddress);
    try require_success(posix.errno(posix.system.getsockname(fd, &native.any, &length)));
    if (native.any.family != posix.AF.INET and native.any.family != posix.AF.INET6)
        return error.AddressFamilyUnsupported;
    try io.checkCancel();
    return .{
        .socket = .{ .handle = fd, .address = Threaded.addressFromPosix(&native) },
        .options = if (Io.net.Server.AcceptOptions != void)
            .{ .mode = .stream, .protocol = .tcp }
        else {},
    };
}

fn set_option(fd: posix.fd_t, level: i32, name: u32, value: c_int) !void {
    try require_success(posix.errno(posix.system.setsockopt(
        fd,
        level,
        name,
        @ptrCast(&value),
        @sizeOf(c_int),
    )));
}

fn require_success(status: posix.E) !void {
    return switch (status) {
        .SUCCESS => {},
        .ADDRINUSE => error.AddressInUse,
        .ADDRNOTAVAIL => error.AddressUnavailable,
        .AFNOSUPPORT, .PROTONOSUPPORT => error.AddressFamilyUnsupported,
        .ACCES, .PERM => error.AccessDenied,
        .MFILE => error.ProcessFdQuotaExceeded,
        .NFILE => error.SystemFdQuotaExceeded,
        .NOBUFS, .NOMEM => error.SystemResources,
        .INTR => error.Interrupted,
        else => error.Unexpected,
    };
}

fn option(fd: posix.fd_t, name: u32) !c_int {
    return option_at(fd, posix.SOL.SOCKET, name);
}

fn option_at(fd: posix.fd_t, level: i32, name: u32) !c_int {
    var value: c_int = 0;
    var length: posix.socklen_t = @sizeOf(c_int);
    try require_success(posix.errno(posix.system.getsockopt(
        fd,
        level,
        name,
        @ptrCast(&value),
        &length,
    )));
    if (length != @sizeOf(c_int)) return error.InvalidSocket;
    return value;
}

fn supported() bool {
    return builtin.os.tag == .macos or builtin.os.tag == .linux;
}

test "TCP listener: accepted and dialed peer sockets send small messages without coalescing" {
    if (comptime !supported()) return error.SkipZigTest;
    const io = testing_io;
    var server = try listen(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer server.deinit(io);
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };
    const dialed = try @import("tcp_deadline.zig").connect(io, server.socket.address, timeout);
    defer dialed.close(io);
    const accepted = try server.accept(io);
    defer accepted.close(io);
    for ([_]posix.fd_t{ dialed.socket.handle, accepted.socket.handle }) |handle| {
        try std.testing.expect(try option_at(handle, posix.IPPROTO.TCP, posix.TCP.NODELAY) != 0);
    }
}

test "TCP listener: address reuse keeps exclusive ownership without reuseport" {
    if (comptime !supported()) return error.SkipZigTest;
    const io = testing_io;
    var first = try listen(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer first.deinit(io);
    try std.testing.expect(try option(first.socket.handle, posix.SO.REUSEADDR) != 0);
    const reuse_port = try option(first.socket.handle, posix.SO.REUSEPORT);
    try std.testing.expectEqual(@as(c_int, 0), reuse_port);
    try std.testing.expectError(error.AddressInUse, listen(io, .{
        .address = first.socket.address,
    }));
}

test "TCP listener: connections queued before accept are all admitted" {
    const io = testing_io;
    var server = try listen(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer server.deinit(io);
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(2) } };
    var dialed: [8]Io.net.Stream = undefined;
    var dialed_len: usize = 0;
    defer for (dialed[0..dialed_len]) |stream| stream.close(io);
    while (dialed_len < dialed.len) : (dialed_len += 1) {
        dialed[dialed_len] = try @import("tcp_deadline.zig").connect(
            io,
            server.socket.address,
            timeout,
        );
    }
    for (0..dialed.len) |_| {
        const accepted = try server.accept(io);
        accepted.close(io);
    }
}

fn close_first(io: Io, address: Io.net.IpAddress, server: *Io.net.Server) !void {
    const tcp = @import("tcp.zig");
    const timeout: Io.Timeout = .{ .duration = .{
        .clock = .awake,
        .raw = .fromSeconds(2),
    } };
    const peer = try @import("tcp_deadline.zig").connect(io, address, timeout);
    defer peer.close(io);
    const accepted = try server.accept(io);
    defer accepted.close(io);
    var byte: [1]u8 = undefined;
    const layout: @import("../peer/message.zig").Layout = .{
        .piece_count = 0,
        .piece_length_bytes = 1,
        .last_piece_length_bytes = 0,
    };
    const remote: tcp.Channel = .{
        .network = .{ .io = io, .stream = peer, .timeout = timeout },
        .frame = &byte,
        .layout = layout,
    };
    const local: tcp.Channel = .{
        .network = .{ .io = io, .stream = accepted, .timeout = timeout },
        .frame = &byte,
        .layout = layout,
    };
    try accepted.shutdown(io, .send);
    try std.testing.expectError(error.EndOfStream, remote.read_all(&byte));
    try peer.shutdown(io, .send);
    try std.testing.expectError(error.EndOfStream, local.read_all(&byte));
}

test "TCP listener: server initiated FIN permits immediate exclusive restart on its real port" {
    if (comptime !supported()) return error.SkipZigTest;
    const io = testing_io;
    var first = try listen(io, .{ .address = .{ .ip4 = .loopback(0) } });
    var closed = false;
    defer if (!closed) first.deinit(io);
    const address = first.socket.address;
    try close_first(io, address, &first);
    first.deinit(io);
    closed = true;
    var second = try listen(io, .{ .address = address });
    defer second.deinit(io);
    try std.testing.expect(second.socket.address.eql(&address));
    try std.testing.expectError(error.AddressInUse, listen(io, .{ .address = address }));
}

test "TCP listener: a second listener on a bound address is refused on every platform" {
    const io = testing_io;
    var first = try listen(io, .{ .address = .{ .ip4 = .loopback(0) } });
    defer first.deinit(io);
    try std.testing.expectError(error.AddressInUse, listen(io, .{
        .address = first.socket.address,
    }));
    const client = try first.socket.address.connect(io, .{ .mode = .stream });
    defer client.close(io);
    const accepted = try first.accept(io);
    accepted.close(io);
}

test "TCP listener: a system port taken in UDP is given up and a chosen port is kept" {
    if (comptime !supported()) return error.SkipZigTest;
    const io = testing_io;
    const any: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const datagram: Io.net.IpAddress.BindOptions = .{ .mode = .dgram, .protocol = .udp };
    const holder = try any.bind(io, datagram);
    const taken = holder.address;
    try std.testing.expectEqual(null, try listen_if_datagram_free(io, .{ .address = taken }));
    var chosen = try listen(io, .{ .address = taken });
    try std.testing.expectEqual(taken.getPort(), chosen.socket.address.getPort());
    chosen.deinit(io);
    holder.close(io);
    var shared = (try listen_if_datagram_free(io, .{ .address = taken })).?;
    defer shared.deinit(io);
    const companion = try shared.socket.address.bind(io, datagram);
    companion.close(io);
}
