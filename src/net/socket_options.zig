const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const Io = std.Io;
const posix = std.posix;

const native_os = builtin.os.tag;
const supported = native_os == .macos or native_os == .linux;
const ip_tos: u32 = if (native_os == .linux) 1 else 3;
const ipv6_tclass: u32 = if (native_os == .linux) 67 else 36;
const tcp_notsent_lowat: u32 = if (native_os == .linux) 25 else 0x201;
pub const dscp_max: u8 = 0x3f;

pub const Options = struct {
    send_buffer_bytes: u32 = 0,
    receive_buffer_bytes: u32 = 0,
    not_sent_low_watermark_bytes: u32 = 0,
    dscp: u8 = 0,
};

pub const Report = struct {
    applied: u8 = 0,
    failed: u8 = 0,
};

pub fn apply_stream(stream: Io.net.Stream, family: Io.net.IpAddress, options: Options) Report {
    if (!supported) return .{};
    return apply(stream.socket.handle, family, options);
}

pub fn apply(handle: posix.socket_t, family: Io.net.IpAddress, options: Options) Report {
    var report: Report = .{};
    if (!supported) return report;
    if (options.send_buffer_bytes != 0)
        set(&report, handle, posix.SOL.SOCKET, posix.SO.SNDBUF, options.send_buffer_bytes);
    if (options.receive_buffer_bytes != 0)
        set(&report, handle, posix.SOL.SOCKET, posix.SO.RCVBUF, options.receive_buffer_bytes);
    if (options.not_sent_low_watermark_bytes != 0) set(
        &report,
        handle,
        posix.IPPROTO.TCP,
        tcp_notsent_lowat,
        options.not_sent_low_watermark_bytes,
    );
    if (options.dscp != 0) {
        const traffic_class = @as(u32, options.dscp) << 2;
        switch (family) {
            .ip4 => set(&report, handle, posix.IPPROTO.IP, ip_tos, traffic_class),
            .ip6 => set(&report, handle, posix.IPPROTO.IPV6, ipv6_tclass, traffic_class),
        }
    }
    return report;
}

fn set(report: *Report, handle: posix.socket_t, level: i32, name: u32, value: u32) void {
    const bounded: c_int = @intCast(@min(value, std.math.maxInt(c_int)));
    const rc = posix.system.setsockopt(
        handle,
        level,
        name,
        @ptrCast(&bounded),
        @sizeOf(c_int),
    );
    if (posix.errno(rc) == .SUCCESS) report.applied += 1 else report.failed += 1;
}

fn read(handle: posix.socket_t, level: i32, name: u32) !c_int {
    var value: c_int = 0;
    var length: posix.socklen_t = @sizeOf(c_int);
    const rc = posix.system.getsockopt(handle, level, name, @ptrCast(&value), &length);
    if (posix.errno(rc) != .SUCCESS) return error.SocketOptionUnavailable;
    return value;
}

test "socket options: buffers, not-sent watermark and DSCP reach a real TCP socket" {
    if (!supported) return error.SkipZigTest;
    const io = testing_io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try local.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);
    var stream = try server.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    defer stream.close(io);
    const handle = stream.socket.handle;
    const report = apply_stream(stream, local, .{
        .send_buffer_bytes = 65536,
        .receive_buffer_bytes = 32768,
        .not_sent_low_watermark_bytes = 16384,
        .dscp = 1,
    });
    try std.testing.expectEqual(@as(u8, 4), report.applied);
    try std.testing.expectEqual(@as(u8, 0), report.failed);
    try std.testing.expect(try read(handle, posix.SOL.SOCKET, posix.SO.SNDBUF) >= 65536);
    try std.testing.expect(try read(handle, posix.SOL.SOCKET, posix.SO.RCVBUF) >= 32768);
    try std.testing.expectEqual(@as(c_int, 4), try read(handle, posix.IPPROTO.IP, ip_tos));
    const lowat = try read(handle, posix.IPPROTO.TCP, tcp_notsent_lowat);
    try std.testing.expectEqual(@as(c_int, 16384), lowat);
    try std.testing.expectEqual(Report{}, apply_stream(stream, local, .{}));
}
