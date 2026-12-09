const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;

const Completion = union(enum) {
    stream: anyerror!Io.net.Stream,
    timer: Io.Cancelable!void,
};
const Select = Io.Select(Completion);

pub fn connect(io: Io, address: Io.net.IpAddress, timeout: Io.Timeout) !Io.net.Stream {
    const os = @import("builtin").os.tag;
    if (os == .macos or os == .linux)
        return @import("connect_posix.zig").connect(io, address, timeout);
    return race(io, connect_task, .{ io, address }, timeout);
}

pub fn accept(io: Io, server: *Io.net.Server, timeout: Io.Timeout) !Io.net.Stream {
    return race(io, accept_task, .{ io, server }, timeout);
}

fn connect_task(io: Io, address: Io.net.IpAddress) anyerror!Io.net.Stream {
    const os = @import("builtin").os.tag;
    if (os == .macos or os == .linux) return connect(io, address, timeout_ms(5000));
    return address.connect(io, .{ .mode = .stream, .protocol = .tcp });
}

fn accept_task(io: Io, server: *Io.net.Server) anyerror!Io.net.Stream {
    return server.accept(io);
}

fn timer_task(io: Io, timestamp: Io.Clock.Timestamp) Io.Cancelable!void {
    return timestamp.wait(io);
}

fn race(
    io: Io,
    comptime operation: anytype,
    args: std.meta.ArgsTuple(@TypeOf(operation)),
    timeout: Io.Timeout,
) !Io.net.Stream {
    const timestamp = timeout.toTimestamp(io) orelse return error.InvalidTimeout;
    while (!expired(io, timestamp)) {
        return race_once(io, operation, args, .{ .deadline = timestamp }) catch |err| {
            if (err != error.ConcurrencyUnavailable) return err;
            try io.sleep(.fromMilliseconds(1), .awake);
            continue;
        };
    }
    return error.Timeout;
}

fn race_once(
    io: Io,
    comptime operation: anytype,
    args: std.meta.ArgsTuple(@TypeOf(operation)),
    timeout: Io.Timeout,
) !Io.net.Stream {
    const timestamp = timeout.toTimestamp(io) orelse return error.InvalidTimeout;
    if (expired(io, timestamp)) return error.Timeout;
    var completions: [2]Completion = undefined;
    var select = Select.init(io, &completions);
    defer close_remaining(&select, io);
    try select.concurrent(.timer, timer_task, .{ io, timestamp });
    try select.concurrent(.stream, operation, args);
    switch (try select.await()) {
        .stream => |result| {
            const stream = try result;
            if (expired(io, timestamp)) {
                stream.close(io);
                return error.Timeout;
            }
            return stream;
        },
        .timer => |result| {
            try result;
            return error.Timeout;
        },
    }
}

fn expired(io: Io, timestamp: Io.Clock.Timestamp) bool {
    return timestamp.clock.now(io).nanoseconds >= timestamp.raw.nanoseconds;
}

fn close_remaining(select: *Select, io: Io) void {
    while (select.cancel()) |completion| {
        switch (completion) {
            .stream => |result| {
                if (result) |stream| stream.close(io) else |_| {}
            },
            .timer => {},
        }
    }
}

fn timeout_ms(milliseconds: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

test "TCP deadline: absent client expires and listener remains usable" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    try std.testing.expectError(error.Timeout, accept(io, &server, timeout_ms(10)));
    var future = try io.concurrent(connect_task, .{ io, server.socket.address });
    defer {
        if (future.cancel(io)) |stream| stream.close(io) else |_| {}
    }
    const stream = try accept(io, &server, timeout_ms(1000));
    defer stream.close(io);
}

fn blocked_task(io: Io) anyerror!Io.net.Stream {
    try io.sleep(.fromSeconds(5), .awake);
    return error.TestUnexpectedResult;
}

test "TCP deadline: pending operation is canceled and expired deadline starts nothing" {
    const io = testing_io;
    try std.testing.expectError(error.Timeout, race(io, blocked_task, .{io}, timeout_ms(10)));
    try std.testing.expectError(error.Timeout, race(io, blocked_task, .{io}, timeout_ms(0)));
    try std.testing.expectError(error.InvalidTimeout, race(io, blocked_task, .{io}, .none));
}

fn late_resource_task(io: Io, stream: Io.net.Stream) anyerror!Io.net.Stream {
    io.sleep(.fromSeconds(5), .awake) catch {};
    return stream;
}

test "TCP deadline: socket returned during cancellation is closed" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    const client = try connect(io, server.socket.address, timeout_ms(1000));
    const remote = accept(io, &server, timeout_ms(1000)) catch |err| {
        client.close(io);
        return err;
    };
    defer remote.close(io);
    try std.testing.expectError(
        error.Timeout,
        race(io, late_resource_task, .{ io, client }, timeout_ms(10)),
    );
    var bytes: [1]u8 = undefined;
    var slices = [_][]u8{&bytes};
    const result = try io.operateTimeout(.{ .net_read = .{
        .socket_handle = remote.socket.handle,
        .data = &slices,
    } }, timeout_ms(1000));
    try std.testing.expectEqual(@as(usize, 0), (try result.net_read).data_len);
}

test "TCP deadline: caller cancellation reaps the pending accept" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    var future = try io.concurrent(accept, .{ io, &server, timeout_ms(5000) });
    const result = future.cancel(io);
    if (result) |stream| {
        stream.close(io);
        return error.TestUnexpectedResult;
    } else |err| try std.testing.expectEqual(error.Canceled, err);
}

const TestCapacity = struct {
    var inherited: @TypeOf(@as(Io.VTable, undefined).groupConcurrent) = undefined;
    var calls: u32 = 0;

    fn concurrent(
        userdata: ?*anyopaque,
        group: *Io.Group,
        context: []const u8,
        alignment: std.mem.Alignment,
        start: *const fn (*const anyopaque) void,
    ) Io.ConcurrentError!void {
        calls += 1;
        if (calls == 2 or calls == 4) return error.ConcurrencyUnavailable;
        return inherited(userdata, group, context, alignment, start);
    }
};

test "TCP deadline: temporary task pressure cannot open partial connections" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 4 });
    defer server.deinit(io);
    var vtable = io.vtable.*;
    TestCapacity.inherited = vtable.groupConcurrent;
    TestCapacity.calls = 0;
    vtable.groupConcurrent = TestCapacity.concurrent;
    const pressured = Io{ .userdata = io.userdata, .vtable = &vtable };
    const stream = try connect(pressured, server.socket.address, timeout_ms(1000));
    defer stream.close(io);
    const remote = try accept(io, &server, timeout_ms(1000));
    defer remote.close(io);
    const os = @import("builtin").os.tag;
    const expected_calls: u32 = if (os == .macos or os == .linux) 0 else 6;
    try std.testing.expectEqual(expected_calls, TestCapacity.calls);
    if (accept(io, &server, timeout_ms(10))) |extra| {
        extra.close(io);
        return error.UnexpectedConnection;
    } else |err| try std.testing.expectEqual(error.Timeout, err);
}

fn verify_reconnect(io: Io, address: Io.net.IpAddress) !void {
    var server = try address.listen(io, .{ .kernel_backlog = 8 });
    defer server.deinit(io);
    var iteration: u32 = 0;
    while (iteration < 64) : (iteration += 1) {
        const client = try connect(io, server.socket.address, timeout_ms(1000));
        try verify_socket_flags(client);
        const remote = accept(io, &server, timeout_ms(1000)) catch |err| {
            client.close(io);
            return err;
        };
        remote.close(io);
        const fd = client.socket.handle;
        client.close(io);
        const os = @import("builtin").os.tag;
        if (os == .macos or os == .linux) {
            const rc = std.posix.system.fcntl(fd, std.posix.F.GETFD, @as(usize, 0));
            try std.testing.expectEqual(std.posix.E.BADF, std.posix.errno(rc));
        }
    }
}

test "TCP deadline: IPv4 reconnect stress releases every returned descriptor" {
    try verify_reconnect(testing_io, .{ .ip4 = .loopback(0) });
}

test "TCP deadline: IPv6 reconnect stress preserves address family" {
    try verify_reconnect(testing_io, .{ .ip6 = .loopback(0) });
}

test "TCP deadline: caller cancellation during repeated connect closes successful races" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
        .kernel_backlog = 8,
    });
    defer server.deinit(io);
    var iteration: u32 = 0;
    while (iteration < 64) : (iteration += 1) {
        var future = try io.concurrent(connect, .{ io, server.socket.address, timeout_ms(1000) });
        if (future.cancel(io)) |stream| {
            stream.close(io);
        } else |err| {
            try std.testing.expectEqual(error.Canceled, err);
        }
        if (accept(io, &server, timeout_ms(2))) |stream| {
            stream.close(io);
        } else |err| {
            try std.testing.expectEqual(error.Timeout, err);
        }
    }
}

test "TCP deadline: connect rejects missing and expired deadlines before opening a socket" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    try std.testing.expectError(error.InvalidTimeout, connect(io, address, .none));
    try std.testing.expectError(error.Timeout, connect(io, address, timeout_ms(0)));
}

fn verify_socket_flags(stream: Io.net.Stream) !void {
    const os = @import("builtin").os.tag;
    if (os != .macos and os != .linux) return;
    const posix = std.posix;
    const fd = stream.socket.handle;
    const flags = posix.system.fcntl(fd, posix.F.GETFL, @as(usize, 0));
    try std.testing.expectEqual(posix.E.SUCCESS, posix.errno(flags));
    const options: posix.O = @bitCast(@as(u32, @intCast(flags)));
    try std.testing.expect(!options.NONBLOCK);
    const descriptor_flags = posix.system.fcntl(fd, posix.F.GETFD, @as(usize, 0));
    try std.testing.expectEqual(posix.E.SUCCESS, posix.errno(descriptor_flags));
    try std.testing.expect(descriptor_flags & posix.FD_CLOEXEC != 0);
    if (os == .macos) {
        var enabled: c_int = 0;
        var length: posix.socklen_t = @sizeOf(c_int);
        const rc = posix.system.getsockopt(
            fd,
            posix.SOL.SOCKET,
            posix.SO.NOSIGPIPE,
            @ptrCast(&enabled),
            &length,
        );
        try std.testing.expectEqual(posix.E.SUCCESS, posix.errno(rc));
        try std.testing.expectEqual(@as(c_int, 1), enabled);
    }
}

fn probe_descriptor() !std.posix.fd_t {
    const posix = std.posix;
    const rc = posix.system.socket(posix.AF.INET, posix.SOCK.STREAM, posix.IPPROTO.TCP);
    if (posix.errno(rc) != .SUCCESS) return error.SocketCreationFailed;
    const fd: posix.fd_t = @intCast(rc);
    Io.Threaded.closeFd(fd);
    return fd;
}

test "TCP deadline: saturated loopback connect times out and cancellation leaks no descriptor" {
    const os = @import("builtin").os.tag;
    if (os != .macos and os != .linux) return;
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{
        .kernel_backlog = 1,
    });
    defer server.deinit(io);
    var clients: [16]Io.net.Stream = undefined;
    var clients_len: usize = 0;
    defer for (clients[0..clients_len]) |client| client.close(io);
    while (clients_len < clients.len) {
        const client = connect(io, server.socket.address, timeout_ms(20)) catch |err| {
            try std.testing.expectEqual(error.Timeout, err);
            break;
        };
        clients[clients_len] = client;
        clients_len += 1;
    }
    try std.testing.expect(clients_len < clients.len);
    const descriptor_before = try probe_descriptor();
    var future = try io.concurrent(connect, .{ io, server.socket.address, timeout_ms(5000) });
    try io.sleep(.fromMilliseconds(5), .awake);
    if (future.cancel(io)) |stream| {
        stream.close(io);
        return error.TestUnexpectedResult;
    } else |err| {
        try std.testing.expectEqual(error.Canceled, err);
    }
    try std.testing.expectEqual(descriptor_before, try probe_descriptor());
}
