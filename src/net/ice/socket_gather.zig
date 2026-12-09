const std = @import("std");
const testing_io = @import("../../io/testing.zig").io();
const gather = @import("gather.zig");
const types = @import("types.zig");
const Io = std.Io;

pub const Result = struct {
    candidate: types.Candidate,
    attempts: u8,
    ignored: u16,
};

pub fn collect(io: Io, socket: Io.net.Socket, options: struct {
    server: Io.net.IpAddress,
    now_ms: u64,
    timeout_ms: u32,
}) !Result {
    var transaction: [12]u8 = undefined;
    io.random(&transaction);
    var binding = try gather.Binding.init(.{
        .local_socket = 0,
        .local = socket.address,
        .server = options.server,
        .transaction = transaction,
        .now_ms = options.now_ms,
        .timeout_ms = options.timeout_ms,
    });
    defer binding.cancel();
    var input: [2049]u8 = undefined;
    var output: [2048]u8 = undefined;
    var ignored: u16 = 0;
    var received: u16 = 0;
    while (binding.state == .waiting) {
        const now = try now_ms(io);
        if (try binding.poll(now, &output)) |packet|
            try socket.sendTimeout(io, &packet.destination, packet.bytes, deadline(
                @min(binding.deadline_ms, now + 100),
            ));
        const packet = socket.receiveTimeout(io, &input, deadline(
            @min(binding.deadline_ms, now + 25),
        )) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        if (received == gather.packets_max) return error.GatherPacketsFull;
        received += 1;
        if (packet.flags.trunc) {
            ignored += 1;
            continue;
        }
        binding.receive(.{
            .local_socket = 0,
            .source = packet.from,
            .bytes = packet.data,
            .now_ms = try now_ms(io),
        }) catch {
            ignored += 1;
        };
    }
    if (binding.state == .rejected) return error.GatherServerRejected;
    return .{
        .candidate = try binding.candidate(.{ .priority = 1694498815, .foundation = 2 }),
        .attempts = binding.attempts,
        .ignored = ignored,
    };
}

fn now_ms(io: Io) !u64 {
    return std.math.cast(u64, Io.Clock.awake.now(io).toMilliseconds()) orelse
        error.ClockWentBackwards;
}

fn deadline(finish_ms: u64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
}

test "socket gathering: invalid configuration rejects before sending and preserves caller socket" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try address.bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer socket.close(io);
    try std.testing.expectError(error.GatherInvalidTimeout, collect(io, socket, .{
        .server = .{ .ip4 = .loopback(3478) },
        .now_ms = 0,
        .timeout_ms = 0,
    }));
    try std.testing.expectError(error.GatherAddressFamily, collect(io, socket, .{
        .server = .{ .ip6 = .loopback(3478) },
        .now_ms = 0,
        .timeout_ms = 100,
    }));
    try std.testing.expect(socket.address.getPort() != 0);
}
