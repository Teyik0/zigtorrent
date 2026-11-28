const std = @import("std");
const zigtorrent = @import("zigtorrent");
const Io = std.Io;
const utp = zigtorrent.utp_stream;
const bytes_max = 65536;
const lifetime_us = 10000000;

const Buffers = struct {
    to_tcp: [16384]u8,
    to_utp: [16384]u8,
};

const Bridge = struct {
    io: Io,
    stream: *utp.Stream,
    channel: zigtorrent.tcp.Channel,
    buffers: *Buffers,
    finish_us: u64,
    tcp_bytes: usize = 0,
    utp_bytes: usize = 0,

    fn run(self: *Bridge) !void {
        for (0..8192) |_| {
            if (try now_us(self.io) >= self.finish_us) return error.Timeout;
            if (!try self.forward_utp()) return;
            if (!try self.forward_tcp()) return;
        }
        return error.BridgeTurnLimit;
    }

    fn forward_utp(self: *Bridge) !bool {
        const finish_us = @min(self.finish_us, try now_us(self.io) + 2000);
        const read = self.stream.read_some(&self.buffers.to_tcp, finish_us) catch |err|
            switch (err) {
                error.Timeout => return true,
                else => return err,
            };
        if (read == 0) return false;
        if (read > bytes_max - self.tcp_bytes) return error.BridgeByteLimit;
        try self.channel.write_all(self.buffers.to_tcp[0..read]);
        self.tcp_bytes += read;
        return true;
    }

    fn forward_tcp(self: *Bridge) !bool {
        const finish_us = @min(self.finish_us, try now_us(self.io) + 2000);
        const read = self.channel.read_some(&self.buffers.to_utp, deadline(finish_us)) catch |err|
            switch (err) {
                error.Timeout => return true,
                else => return err,
            };
        if (read == 0) return false;
        if (read > bytes_max - self.utp_bytes) return error.BridgeByteLimit;
        try self.stream.write_all_until(self.buffers.to_utp[0..read], self.finish_us);
        self.utp_bytes += read;
        return true;
    }

    fn finish(self: *Bridge) void {
        const now = now_us(self.io) catch return;
        self.stream.finish_or_abort(@min(self.finish_us, now + 25000)) catch {};
    }
};

fn now_us(io: Io) !u64 {
    const value = @divTrunc(Io.Clock.awake.now(io).nanoseconds, 1000);
    if (value < 0 or value > std.math.maxInt(u64) - lifetime_us) return error.TimerOverflow;
    return @intCast(value);
}

fn deadline(finish_us: u64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_us) * 1000),
    } };
}

fn validate_upstream(text: []const u8) !Io.net.IpAddress {
    const address = try Io.net.IpAddress.parseLiteral(text);
    if (address != .ip4 or address.getPort() == 0 or
        !std.mem.eql(u8, &address.ip4.bytes, &.{ 127, 0, 0, 1 }))
        return error.InvalidBridgeUpstream;
    return address;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.InvalidBridgeArguments;
    const upstream = try validate_upstream(args[1]);
    var workspace: utp.Workspace = undefined;
    var buffers: Buffers = undefined;
    var runtime: zigtorrent.io_runtime.Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const finish_us = try now_us(io) + lifetime_us;
    var listener = try utp.Listener.init(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .timeout_ms = 10000,
        .finish_us = finish_us,
    });
    defer listener.deinit();
    var stdout_bytes: [128]u8 = undefined;
    var stdout = Io.File.Writer.init(.stdout(), io, &stdout_bytes);
    try stdout.interface.print("listening: {f}\n", .{listener.address});
    try stdout.interface.flush();
    var stream = try listener.accept(&workspace);
    defer stream.deinit();
    const peer = try zigtorrent.tcp_deadline.connect(io, upstream, deadline(finish_us));
    defer peer.close(io);
    var bridge: Bridge = .{
        .io = io,
        .stream = &stream,
        .buffers = &buffers,
        .finish_us = finish_us,
        .channel = .{
            .network = .{ .io = io, .stream = peer, .timeout = deadline(finish_us) },
            .frame = buffers.to_tcp[0..0],
            .layout = .{
                .piece_count = 0,
                .piece_length_bytes = 1,
                .last_piece_length_bytes = 0,
            },
        },
    };
    defer bridge.finish();
    try bridge.run();
}

test "v2 PEX bridge: restrict upstream to a concrete loopback TCP endpoint" {
    try std.testing.expectError(error.InvalidBridgeUpstream, validate_upstream("127.0.0.1:0"));
    try std.testing.expectError(error.InvalidBridgeUpstream, validate_upstream("192.0.2.1:1"));
    try std.testing.expectError(error.InvalidBridgeUpstream, validate_upstream("[::1]:1"));
    const upstream = try validate_upstream("127.0.0.1:1234");
    try std.testing.expectEqual(@as(u16, 1234), upstream.getPort());
}
