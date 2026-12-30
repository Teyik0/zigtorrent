const std = @import("std");
const Io = std.Io;
const posix = std.posix;
const native_os = @import("builtin").os.tag;
const Threaded = Io.Threaded;
const peer_failure = @import("peer_failure.zig");

pub fn connect(io: Io, address: Io.net.IpAddress, timeout: Io.Timeout) !Io.net.Stream {
    const deadline = timeout.toTimestamp(io) orelse return error.InvalidTimeout;
    try checkpoint(io, deadline);
    const flags = posix.SOCK.STREAM | if (native_os == .linux) posix.SOCK.CLOEXEC else 0;
    const rc = posix.system.socket(Threaded.posixAddressFamily(&address), flags, posix.IPPROTO.TCP);
    try require_success(posix.errno(rc));
    const fd: posix.fd_t = @intCast(rc);
    errdefer Threaded.closeFd(fd);
    try configure(io, fd, deadline);
    var storage: Threaded.PosixAddress = undefined;
    var length = Threaded.addressToPosix(&address, &storage);
    if (!try start(fd, &storage, length)) try wait_connected(io, fd, deadline);
    try checkpoint(io, deadline);
    try set_flags(io, fd, .{}, deadline);
    length = @sizeOf(Threaded.PosixAddress);
    try require_success(posix.errno(posix.system.getsockname(fd, &storage.any, &length)));
    if (storage.any.family != posix.AF.INET and storage.any.family != posix.AF.INET6)
        return error.AddressFamilyUnsupported;
    return .{ .socket = .{ .handle = fd, .address = Threaded.addressFromPosix(&storage) } };
}

fn checkpoint(io: Io, deadline: Io.Clock.Timestamp) !void {
    try io.checkCancel();
    if (deadline.clock.now(io).nanoseconds >= deadline.raw.nanoseconds) return error.Timeout;
}

fn configure(io: Io, fd: posix.fd_t, deadline: Io.Clock.Timestamp) !void {
    if (native_os == .macos) {
        while (true) {
            try checkpoint(io, deadline);
            const rc = posix.system.fcntl(fd, posix.F.SETFD, @as(usize, posix.FD_CLOEXEC));
            if (posix.errno(rc) == .INTR) continue;
            try require_success(posix.errno(rc));
            break;
        }
        const enabled: c_int = 1;
        try require_success(posix.errno(posix.system.setsockopt(
            fd,
            posix.SOL.SOCKET,
            posix.SO.NOSIGPIPE,
            @ptrCast(&enabled),
            @sizeOf(c_int),
        )));
    }
    const no_delay: c_int = 1;
    try require_success(posix.errno(posix.system.setsockopt(
        fd,
        posix.IPPROTO.TCP,
        posix.TCP.NODELAY,
        @ptrCast(&no_delay),
        @sizeOf(c_int),
    )));
    try set_flags(io, fd, .{ .NONBLOCK = true }, deadline);
}

fn set_flags(io: Io, fd: posix.fd_t, flags: posix.O, deadline: Io.Clock.Timestamp) !void {
    while (true) {
        try checkpoint(io, deadline);
        const bits: u32 = @bitCast(flags);
        const rc = posix.system.fcntl(fd, posix.F.SETFL, @as(usize, bits));
        if (posix.errno(rc) == .INTR) continue;
        return require_success(posix.errno(rc));
    }
}

fn start(fd: posix.fd_t, address: *const Threaded.PosixAddress, length: posix.socklen_t) !bool {
    const status = posix.errno(posix.system.connect(fd, &address.any, length));
    const dialed_itself = native_os == .macos and status == .INVAL;
    if (dialed_itself) return error.ConnectionRefused;
    return connected(status);
}

fn wait_connected(io: Io, fd: posix.fd_t, deadline: Io.Clock.Timestamp) !void {
    while (true) {
        try checkpoint(io, deadline);
        const remaining_ns = deadline.raw.nanoseconds - deadline.clock.now(io).nanoseconds;
        const timeout_ms: i32 = @intCast(@min(25, @max(1, @divTrunc(remaining_ns, 1_000_000))));
        var pollfds = [_]posix.pollfd{.{ .fd = fd, .events = posix.POLL.OUT, .revents = 0 }};
        const rc = posix.system.poll(&pollfds, 1, timeout_ms);
        if (posix.errno(rc) == .INTR) continue;
        try require_success(posix.errno(rc));
        if (rc == 0) continue;
        if (pollfds[0].revents & posix.POLL.NVAL != 0) return error.InvalidSocket;
        var socket_error: c_int = 0;
        var length: posix.socklen_t = @sizeOf(c_int);
        const result = posix.system.getsockopt(
            fd,
            posix.SOL.SOCKET,
            posix.SO.ERROR,
            @ptrCast(&socket_error),
            &length,
        );
        if (posix.errno(result) == .INTR) continue;
        try require_success(posix.errno(result));
        if (length != @sizeOf(c_int)) return error.InvalidSocket;
        if (socket_error < 0) return error.Unexpected;
        if (try connected(@fromBackingInt(@intCast(socket_error)))) return;
    }
}

fn connected(status: posix.E) !bool {
    return switch (status) {
        .SUCCESS, .ISCONN => true,
        .INTR, .INPROGRESS, .ALREADY, .AGAIN => false,
        .CONNREFUSED => error.ConnectionRefused,
        .CONNRESET => error.ConnectionResetByPeer,
        .CONNABORTED => error.ConnectionAborted,
        .HOSTUNREACH => error.HostUnreachable,
        .NETUNREACH => error.NetworkUnreachable,
        .TIMEDOUT => error.Timeout,
        .ADDRNOTAVAIL => error.AddressUnavailable,
        .AFNOSUPPORT => error.AddressFamilyUnsupported,
        .NETDOWN, .ACCES, .PERM => error.NetworkDown,
        .MFILE => error.ProcessFdQuotaExceeded,
        .NFILE => error.SystemFdQuotaExceeded,
        .NOBUFS, .NOMEM => error.SystemResources,
        else => error.Unexpected,
    };
}

fn require_success(status: posix.E) !void {
    if (status == .SUCCESS) return;
    _ = try connected(status);
    return error.Unexpected;
}

test "TCP deadline: interrupted connect and already connected classify safely" {
    try std.testing.expect(!try connected(.INTR));
    try std.testing.expect(!try connected(.INPROGRESS));
    try std.testing.expect(!try connected(.ALREADY));
    try std.testing.expect(try connected(.ISCONN));
    try std.testing.expect(try connected(.SUCCESS));
    try std.testing.expectError(error.ConnectionRefused, connected(.CONNREFUSED));
}

test "TCP deadline: a dial that the local system denies ends the attempt, not the transfer" {
    for ([_]posix.E{ .ACCES, .PERM, .NETDOWN }) |status| {
        const failure = if (connected(status)) |_| return error.TestUnexpectedResult else |err| err;
        try std.testing.expectEqual(error.NetworkDown, failure);
        try std.testing.expectEqual(.peer, peer_failure.scope(peer_failure.Storage, failure));
    }
}

test "TCP deadline: IPv6 POSIX conversion preserves port flow and scope" {
    var ip6: Io.net.Ip6Address = .loopback(65535);
    ip6.flow = 0x12345;
    ip6.interface = .{ .index = 17 };
    const address: Io.net.IpAddress = .{ .ip6 = ip6 };
    var storage: Threaded.PosixAddress = undefined;
    const length = Threaded.addressToPosix(&address, &storage);
    try std.testing.expectEqual(@sizeOf(posix.sockaddr.in6), length);
    try std.testing.expectEqual(posix.AF.INET6, storage.any.family);
    try std.testing.expectEqualDeep(address, Threaded.addressFromPosix(&storage));
}

test "TCP connect: a source port equal to the destination port is a refused connection" {
    if (native_os != .macos) return error.SkipZigTest;
    const rc = posix.system.socket(posix.AF.INET, posix.SOCK.STREAM, posix.IPPROTO.TCP);
    try require_success(posix.errno(rc));
    const fd: posix.fd_t = @intCast(rc);
    defer Threaded.closeFd(fd);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var storage: Threaded.PosixAddress = undefined;
    var length = Threaded.addressToPosix(&address, &storage);
    try require_success(posix.errno(posix.system.bind(fd, &storage.any, length)));
    try require_success(posix.errno(posix.system.getsockname(fd, &storage.any, &length)));
    try std.testing.expectError(error.ConnectionRefused, start(fd, &storage, length));
}
