const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const Io = std.Io;
const posix = std.posix;
const wire = @import("message.zig");
pub const multicast_supported = builtin.os.tag == .macos or builtin.os.tag == .linux;

pub const Options = struct {
    interface: Io.net.IpAddress,
    hops_max: u8 = 32,
    loopback: bool = true,
};

pub const Socket = struct {
    socket: Io.net.Socket,
    destination: Io.net.IpAddress,
    closed: bool = false,

    pub fn open(io: Io, options: Options) !Socket {
        if (!multicast_supported) return error.LsdMulticastUnsupported;
        if (io.vtable.netBindIp != Io.Threaded.global_single_threaded.io().vtable.netBindIp)
            return error.LsdMulticastUnsupported;
        if (options.hops_max == 0) return error.InvalidLsdHops;
        if (options.interface == .ip6 and options.interface.ip6.interface.index == 0)
            return error.LsdInterfaceRequired;
        try io.checkCancel();
        return open_native(options);
    }

    pub fn close(self: *Socket, io: Io) void {
        if (self.closed) return;
        self.closed = true;
        self.socket.close(io);
    }

    pub fn send(self: *const Socket, io: Io, bytes: []const u8, timeout: Io.Timeout) !void {
        if (self.closed) return error.LsdSocketClosed;
        if (bytes.len > wire.bytes_max) return error.LsdPacketTooLarge;
        try self.socket.sendTimeout(io, &self.destination, bytes, timeout);
    }

    pub fn receive(
        self: *const Socket,
        io: Io,
        buffer: []u8,
        timeout: Io.Timeout,
    ) !Io.net.IncomingMessage {
        if (self.closed) return error.LsdSocketClosed;
        if (buffer.len < wire.bytes_max + 1) return error.BufferTooSmall;
        const packet = try self.socket.receiveTimeout(io, buffer[0 .. wire.bytes_max + 1], timeout);
        if (packet.flags.trunc or packet.data.len > wire.bytes_max) return error.LsdPacketTooLarge;
        return packet;
    }
};

fn open_native(options: Options) !Socket {
    const family = Io.Threaded.posixAddressFamily(&options.interface);
    const flags = posix.SOCK.DGRAM | if (builtin.os.tag == .linux) posix.SOCK.CLOEXEC else 0;
    const rc = posix.system.socket(family, flags, posix.IPPROTO.UDP);
    try require_success(posix.errno(rc));
    const fd: posix.fd_t = @intCast(rc);
    errdefer Io.Threaded.closeFd(fd);
    if (builtin.os.tag == .macos) {
        const result = posix.system.fcntl(fd, posix.F.SETFD, @as(usize, posix.FD_CLOEXEC));
        try require_success(posix.errno(result));
    }
    try set_option(fd, posix.SOL.SOCKET, posix.SO.REUSEADDR, @as(c_int, 1));
    try set_option(fd, posix.SOL.SOCKET, posix.SO.REUSEPORT, @as(c_int, 1));
    const address: Io.net.IpAddress = switch (options.interface) {
        .ip4 => .{ .ip4 = .unspecified(wire.multicast_port) },
        .ip6 => .{ .ip6 = .unspecified(wire.multicast_port) },
    };
    if (address == .ip6) try set_option(fd, posix.IPPROTO.IPV6, posix.IPV6.V6ONLY, @as(c_int, 1));
    var native: Io.Threaded.PosixAddress = undefined;
    const length = Io.Threaded.addressToPosix(&address, &native);
    try require_success(posix.errno(posix.system.bind(fd, &native.any, length)));
    const destination = try join(fd, options);
    return .{ .socket = .{ .handle = fd, .address = address }, .destination = destination };
}

fn set_option(fd: posix.fd_t, level: i32, name: u32, value: anytype) !void {
    const bytes = std.mem.asBytes(&value);
    try require_success(posix.errno(posix.system.setsockopt(
        fd,
        level,
        name,
        bytes.ptr,
        @intCast(bytes.len),
    )));
}

fn join(fd: posix.fd_t, options: Options) !Io.net.IpAddress {
    switch (options.interface) {
        .ip4 => |interface| {
            const group: [4]u8 = .{ 239, 192, 152, 143 };
            const Membership = extern struct { group: [4]u8, interface: [4]u8 };
            try set_option(fd, posix.IPPROTO.IP, posix.IP.ADD_MEMBERSHIP, Membership{
                .group = group,
                .interface = interface.bytes,
            });
            try set_option(fd, posix.IPPROTO.IP, posix.IP.MULTICAST_IF, interface.bytes);
            try set_option(fd, posix.IPPROTO.IP, posix.IP.MULTICAST_TTL, options.hops_max);
            const loopback: u8 = @intFromBool(options.loopback);
            try set_option(fd, posix.IPPROTO.IP, posix.IP.MULTICAST_LOOP, loopback);
            return .{ .ip4 = .{ .bytes = group, .port = wire.multicast_port } };
        },
        .ip6 => |interface| {
            if (interface.interface.index == 0) return error.LsdInterfaceRequired;
            const group: [16]u8 = .{
                0xff, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xef, 0xc0, 0x98, 0x8f,
            };
            const Membership = extern struct { group: [16]u8, interface_index: u32 };
            const join_option = if (builtin.os.tag == .linux)
                posix.IPV6.ADD_MEMBERSHIP
            else
                posix.IPV6.JOIN_GROUP;
            try set_option(fd, posix.IPPROTO.IPV6, join_option, Membership{
                .group = group,
                .interface_index = interface.interface.index,
            });
            try set_option(
                fd,
                posix.IPPROTO.IPV6,
                posix.IPV6.MULTICAST_IF,
                interface.interface.index,
            );
            try set_option(
                fd,
                posix.IPPROTO.IPV6,
                posix.IPV6.MULTICAST_HOPS,
                @as(c_int, options.hops_max),
            );
            const loopback: c_int = @intFromBool(options.loopback);
            try set_option(fd, posix.IPPROTO.IPV6, posix.IPV6.MULTICAST_LOOP, loopback);
            return .{ .ip6 = .{
                .bytes = group,
                .port = wire.multicast_port,
                .interface = interface.interface,
            } };
        },
    }
}

fn require_success(status: posix.E) !void {
    return switch (status) {
        .SUCCESS => {},
        .ACCES, .PERM => error.AccessDenied,
        .ADDRINUSE => error.AddressInUse,
        .ADDRNOTAVAIL => error.AddressUnavailable,
        .NODEV => error.InterfaceNotFound,
        .AFNOSUPPORT => error.AddressFamilyUnsupported,
        .NETDOWN => error.NetworkDown,
        .NETUNREACH => error.NetworkUnreachable,
        .INTR => error.Interrupted,
        .MFILE => error.ProcessFdQuotaExceeded,
        .NFILE => error.SystemFdQuotaExceeded,
        .NOBUFS, .NOMEM => error.SystemResources,
        .NOPROTOOPT => error.LsdMulticastUnsupported,
        .INVAL => error.InvalidLsdSocketOption,
        else => error.Unexpected,
    };
}

fn duration_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

test "LSD socket: native loopback multicast is received by both shared-port members" {
    if (!multicast_supported) return error.SkipZigTest;
    const io = testing_io;
    var first = try Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer first.close(io);
    var second = try Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer second.close(io);
    var payload_buffer: [64]u8 = undefined;
    const payload = try std.fmt.bufPrint(
        &payload_buffer,
        "zigtorrent-lsd-{d}",
        .{first.socket.handle},
    );
    try first.send(io, payload, duration_ms(1000));
    var buffer: [wire.bytes_max + 1]u8 = undefined;
    for ([_]*Socket{ &first, &second }) |socket| {
        const packet = try receive_matching(socket, &buffer, payload);
        try std.testing.expect(packet.from == .ip4);
        try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &packet.from.ip4.bytes);
    }
    second.close(io);
    second.close(io);
    try std.testing.expectError(error.LsdSocketClosed, second.send(io, payload, duration_ms(1)));
    try std.testing.expectError(error.LsdSocketClosed, second.receive(io, &buffer, duration_ms(1)));
}

fn receive_matching(socket: *Socket, buffer: []u8, expected: []const u8) !Io.net.IncomingMessage {
    const io = testing_io;
    const timeout: Io.Timeout = .{ .deadline = duration_ms(1000).toTimestamp(io).? };
    for (0..32) |_| {
        const packet = try socket.receive(io, buffer, timeout);
        if (std.mem.eql(u8, packet.data, expected)) return packet;
    }
    return error.ExpectedLsdPacketMissing;
}

test "LSD socket: invalid startup options and oversized sends fail explicitly" {
    const io = testing_io;
    if (!multicast_supported) {
        const options: Options = .{ .interface = .{ .ip4 = .loopback(0) } };
        try std.testing.expectError(error.LsdMulticastUnsupported, Socket.open(io, options));
        return;
    }
    try std.testing.expectError(error.InvalidLsdHops, Socket.open(io, .{
        .interface = .{ .ip4 = .loopback(0) },
        .hops_max = 0,
    }));
    try std.testing.expectError(error.LsdInterfaceRequired, Socket.open(io, .{
        .interface = .{ .ip6 = .loopback(0) },
    }));
    var socket = try Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer socket.close(io);
    var buffer: [wire.bytes_max + 1]u8 = @splat(0x41);
    try std.testing.expectError(error.LsdPacketTooLarge, socket.send(io, &buffer, duration_ms(1)));
    try std.testing.expectError(error.BufferTooSmall, socket.receive(io, buffer[0..1400], .none));
}

test "LSD socket: oversized incoming datagrams are rejected without exposing a truncated packet" {
    if (!multicast_supported) return error.SkipZigTest;
    const io = testing_io;
    var socket = try Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer socket.close(io);
    var competitor = try Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer competitor.close(io);
    const destination = socket.destination;
    const buffer: [wire.bytes_max + 100]u8 = @splat(0x41);
    var incoming: [wire.bytes_max + 1]u8 = undefined;
    for ([_]usize{ wire.bytes_max + 1, buffer.len }) |length| {
        try socket.socket.sendTimeout(io, &destination, buffer[0..length], duration_ms(1000));
        for ([_]*Socket{ &socket, &competitor }) |receiver| {
            try std.testing.expectError(error.LsdPacketTooLarge, receiver.receive(
                io,
                &incoming,
                duration_ms(1000),
            ));
        }
    }
}

test "LSD socket: IPv6 loopback interface joins the prescribed group" {
    if (!multicast_supported) return error.SkipZigTest;
    const io = testing_io;
    const name = try Io.net.Interface.Name.fromSlice(if (builtin.os.tag == .macos) "lo0" else "lo");
    var address: Io.net.IpAddress = .{ .ip6 = .loopback(0) };
    address.ip6.interface = try name.resolve(io);
    var socket = try Socket.open(io, .{ .interface = address });
    defer socket.close(io);
    try std.testing.expectEqual(
        address.ip6.interface.index,
        socket.destination.ip6.interface.index,
    );
    try std.testing.expectEqualSlices(u8, &.{
        0xff, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xef, 0xc0, 0x98, 0x8f,
    }, &socket.destination.ip6.bytes);
}

const CanceledReceive = struct {
    socket: *Socket,
    ready: Io.Event = .unset,
    buffer: [wire.bytes_max + 1]u8 = undefined,

    fn run(self: *CanceledReceive, io: Io) !void {
        self.ready.set(io);
        _ = try self.socket.receive(io, &self.buffer, .none);
    }
};

test "LSD socket: blocked receive is canceled and joined before close" {
    if (!multicast_supported) return error.SkipZigTest;
    const io = testing_io;
    var socket = try Socket.open(io, .{ .interface = .{ .ip4 = .loopback(0) } });
    defer socket.close(io);
    var receiver: CanceledReceive = .{ .socket = &socket };
    var task = try io.concurrent(CanceledReceive.run, .{ &receiver, io });
    defer _ = task.cancel(io) catch {};
    try receiver.ready.wait(io);
    try std.testing.expectError(error.Canceled, task.cancel(io));
}
