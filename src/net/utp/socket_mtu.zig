const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const builtin = @import("builtin");
const Io = std.Io;
const socket_options = @import("../socket_options.zig");

pub const receive_buffer_bytes = 4 * 1024 * 1024;

pub const Send = struct {
    destination: *const Io.net.IpAddress,
    bytes: []const u8,
    timeout: Io.Timeout,
    probe: bool = false,
};
const Setting = struct { level: i32, name: u32, probe_value: c_int };

pub fn initialize(io: Io, socket: *const Io.net.Socket) !bool {
    return switch (builtin.os.tag) {
        .macos, .linux => if (native_io(io)) initialize_native(socket) else false,
        else => false,
    };
}

pub fn widen_receive_buffer(io: Io, socket: *const Io.net.Socket) void {
    if (!native_io(io)) return;
    _ = socket_options.apply(socket.handle, socket.address, .{
        .receive_buffer_bytes = receive_buffer_bytes,
    });
}

pub fn send(io: Io, socket: *const Io.net.Socket, options: Send) !void {
    if (!options.probe)
        return socket.sendTimeout(io, options.destination, options.bytes, options.timeout);
    switch (builtin.os.tag) {
        .macos, .linux => {
            if (!native_io(io)) return error.PathMtuUnsupported;
            try send_probe(io, socket, options);
        },
        else => return error.PathMtuUnsupported,
    }
}

pub fn native_io(io: Io) bool {
    return io.vtable.netBindIp == Io.Threaded.global_single_threaded.io().vtable.netBindIp;
}

pub fn probe_active(socket: *const Io.net.Socket) !bool {
    return switch (builtin.os.tag) {
        .macos, .linux => try read_mode(socket) == setting(socket).probe_value,
        else => error.PathMtuUnsupported,
    };
}

fn initialize_native(socket: *const Io.net.Socket) !bool {
    set_probe_mode(socket, true) catch return false;
    set_probe_mode(socket, false) catch return error.PathMtuRestoreFailed;
    return true;
}

fn send_probe(io: Io, socket: *const Io.net.Socket, options: Send) !void {
    try io.checkCancel();
    try set_probe_mode(socket, true);
    const result = socket.sendTimeout(io, options.destination, options.bytes, options.timeout);
    set_probe_mode(socket, false) catch return error.PathMtuRestoreFailed;
    return result;
}

fn setting(socket: *const Io.net.Socket) Setting {
    if (socket.address == .ip6) return .{
        .level = std.posix.IPPROTO.IPV6,
        .name = if (builtin.os.tag == .linux) std.os.linux.IPV6.MTU_DISCOVER else 62,
        .probe_value = if (builtin.os.tag == .linux) 3 else 1,
    };
    return .{
        .level = std.posix.IPPROTO.IP,
        .name = if (builtin.os.tag == .linux) std.os.linux.IP.MTU_DISCOVER else 28,
        .probe_value = if (builtin.os.tag == .linux) 3 else 1,
    };
}

fn set_probe_mode(socket: *const Io.net.Socket, enabled: bool) !void {
    const option = setting(socket);
    const value: c_int = if (enabled) option.probe_value else 0;
    const bytes = std.mem.asBytes(&value);
    const result = std.posix.system.setsockopt(
        socket.handle,
        option.level,
        option.name,
        bytes.ptr,
        @intCast(bytes.len),
    );
    if (std.posix.errno(result) != .SUCCESS) return error.PathMtuSocketOption;
}

fn read_mode(socket: *const Io.net.Socket) !c_int {
    const option = setting(socket);
    var value: c_int = undefined;
    var length: std.posix.socklen_t = @sizeOf(c_int);
    const result = std.posix.system.getsockopt(
        socket.handle,
        option.level,
        option.name,
        std.mem.asBytes(&value).ptr,
        &length,
    );
    if (std.posix.errno(result) != .SUCCESS or length != @sizeOf(c_int))
        return error.PathMtuSocketOption;
    return value;
}

test "uTP socket MTU: native IPv4 and IPv6 probes restore normal transmission" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    try test_roundtrip(.{ .ip4 = .loopback(0) });
    try test_roundtrip(.{ .ip6 = .loopback(0) });
}

fn test_roundtrip(address: Io.net.IpAddress) !void {
    const io = testing_io;
    const receiver = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer receiver.close(io);
    const sender = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer sender.close(io);
    try std.testing.expect(try initialize(io, &sender));
    try std.testing.expectEqual(@as(c_int, 0), try read_mode(&sender));
    var context: TestContext = .{ .io = io, .socket = sender };
    test_context = &context;
    defer test_context = null;
    var vtable = io.vtable.*;
    vtable.batchAwaitConcurrent = TestContext.await_batch;
    const observed_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    const payload: [1400]u8 = @splat(0x37);
    var received: [1500]u8 = undefined;
    for ([_]bool{ false, true, false }) |probe| {
        context.expected_mode = if (probe) setting(&sender).probe_value else 0;
        try send(observed_io, &sender, .{
            .destination = &receiver.address,
            .bytes = &payload,
            .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(1) } },
            .probe = probe,
        });
        const message = try receiver.receiveTimeout(io, &received, .{
            .duration = .{ .clock = .awake, .raw = .fromSeconds(1) },
        });
        try std.testing.expectEqualSlices(u8, &payload, message.data);
        try std.testing.expectEqual(@as(c_int, 0), try read_mode(&sender));
    }
    try std.testing.expect(!context.invalid_mode);
    try std.testing.expect(context.calls >= 3);
}

threadlocal var test_context: ?*TestContext = null;
const TestContext = struct {
    io: Io,
    socket: Io.net.Socket,
    expected_mode: c_int = 0,
    calls: usize = 0,
    invalid_mode: bool = false,
    failure: ?Io.Batch.AwaitConcurrentError = null,

    fn unsupported_bind(
        _: ?*anyopaque,
        _: *const Io.net.IpAddress,
        _: Io.net.IpAddress.BindOptions,
    ) Io.net.IpAddress.BindError!Io.net.Socket {
        return error.Unexpected;
    }

    fn await_batch(
        userdata: ?*anyopaque,
        batch: *Io.Batch,
        timeout: Io.Timeout,
    ) Io.Batch.AwaitConcurrentError!void {
        const context = test_context orelse return error.ConcurrencyUnavailable;
        context.calls += 1;
        const mode = read_mode(&context.socket) catch {
            context.invalid_mode = true;
            return error.ConcurrencyUnavailable;
        };
        if (mode != context.expected_mode) context.invalid_mode = true;
        if (context.failure) |err| return err;
        return context.io.vtable.batchAwaitConcurrent(userdata, batch, timeout);
    }
};

test "uTP socket MTU: native oversized datagram error still restores fragmentation" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    try std.testing.expect(try initialize(io, &socket));
    const bytes: [65536]u8 = @splat(0x48);
    try std.testing.expectError(error.MessageOversize, send(io, &socket, .{
        .destination = &socket.address,
        .bytes = &bytes,
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(1) } },
        .probe = true,
    }));
    try std.testing.expectEqual(@as(c_int, 0), try read_mode(&socket));
}

test "uTP socket MTU: timeout and cancellation restore the native socket mode" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    try std.testing.expect(try initialize(io, &socket));
    var context: TestContext = .{ .io = io, .socket = socket };
    context.expected_mode = setting(&socket).probe_value;
    test_context = &context;
    defer test_context = null;
    var vtable = io.vtable.*;
    vtable.batchAwaitConcurrent = TestContext.await_batch;
    const observed_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    for ([_]Io.Batch.AwaitConcurrentError{ error.Timeout, error.Canceled }) |failure| {
        context.failure = failure;
        try std.testing.expectError(failure, send(observed_io, &socket, .{
            .destination = &socket.address,
            .bytes = "probe",
            .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(1) } },
            .probe = true,
        }));
        try std.testing.expectEqual(@as(c_int, 0), try read_mode(&socket));
    }
    try std.testing.expect(!context.invalid_mode);
}

test "uTP socket MTU: custom Io backend cannot mutate unrelated native socket modes" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    try set_probe_mode(&socket, true);
    var vtable = io.vtable.*;
    vtable.netBindIp = TestContext.unsupported_bind;
    const virtual_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try std.testing.expect(!try initialize(virtual_io, &socket));
    try std.testing.expectError(error.PathMtuUnsupported, send(virtual_io, &socket, .{
        .destination = &socket.address,
        .bytes = "probe",
        .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(1) } },
        .probe = true,
    }));
    try std.testing.expectEqual(setting(&socket).probe_value, try read_mode(&socket));
}
