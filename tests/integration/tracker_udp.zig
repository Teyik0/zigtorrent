const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const process = @import("process.zig");

pub const Mode = enum {
    valid,
    noise,
    failure,
    bad_port,
    capacity,
    oversized,
    flood,
    silent,
    retry,
};
const cookie: u64 = 0x0102030405060708;
const discover_peers_capacity = 128;

fn tracker(socket: *Io.net.Socket, mode: Mode) !void {
    const io = testing_io;
    const timeout = network.deadline(io, 22000);
    var packet: [2048]u8 = undefined;
    const initial = try socket.receiveTimeout(io, &packet, timeout);
    try std.testing.expectEqual(@as(usize, 16), initial.data.len);
    try std.testing.expectEqual(@as(u64, 0x41727101980), std.mem.readInt(u64, packet[0..8], .big));
    try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, packet[8..12], .big));
    const request = packet[0..16].*;
    const from = initial.from;
    if (mode == .silent) return io.sleep(.fromMilliseconds(300), .awake);
    if (mode == .retry) {
        const start = Io.Clock.awake.now(io).toMilliseconds();
        const repeated = try socket.receiveTimeout(io, &packet, timeout);
        try std.testing.expectEqualSlices(u8, &request, repeated.data);
        try std.testing.expect(from.eql(&repeated.from));
        try std.testing.expect(Io.Clock.awake.now(io).toMilliseconds() - start >= 14500);
    }
    var response: [20000]u8 = @splat(0);
    @memcpy(response[4..8], request[12..16]);
    std.mem.writeInt(u64, response[8..16], cookie, .big);
    if (mode == .failure) {
        std.mem.writeInt(u32, response[0..4], 3, .big);
        return socket.sendTimeout(io, &from, response[0..16], timeout);
    }
    if (mode == .noise or mode == .flood) {
        if (mode == .noise) {
            const address: Io.net.IpAddress = switch (socket.address) {
                .ip4 => .{ .ip4 = .loopback(0) },
                .ip6 => .{ .ip6 = .loopback(0) },
            };
            var other = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
            defer other.close(io);
            try other.sendTimeout(io, &from, response[0..16], timeout);
        }
        response[7] ^= 1;
        for (0..@as(usize, if (mode == .flood) 129 else 1)) |_| {
            try socket.sendTimeout(io, &from, response[0..16], timeout);
        }
        if (mode == .flood) return;
        response[7] ^= 1;
        try socket.sendTimeout(io, &from, "short", timeout);
    }
    try socket.sendTimeout(io, &from, response[0..16], timeout);
    const announce = try socket.receiveTimeout(io, &packet, timeout);
    try validate_announce(announce.data, &request);
    try std.testing.expect(from.eql(&announce.from));
    std.mem.writeInt(u32, response[0..4], 1, .big);
    @memcpy(response[4..8], packet[12..16]);
    std.mem.writeInt(u32, response[8..12], 1800, .big);
    std.mem.writeInt(u32, response[12..16], 2, .big);
    std.mem.writeInt(u32, response[16..20], 3, .big);
    const peer_len: usize = if (socket.address == .ip4) 6 else 18;
    const peers_count: usize = switch (mode) {
        .capacity => 129,
        .oversized => 1000,
        .bad_port => 2,
        else => 1,
    };
    for (0..peers_count) |index| {
        const entry = response[20 + index * peer_len ..][0..peer_len];
        if (peer_len == 6) @memcpy(entry[0..4], &[_]u8{ 127, 0, 0, 1 }) else entry[15] = 1;
        std.mem.writeInt(
            u16,
            entry[peer_len - 2 ..][0..2],
            if (mode == .bad_port and index == 0) 0 else 6881,
            .big,
        );
    }
    try socket.sendTimeout(io, &from, response[0 .. 20 + peers_count * peer_len], timeout);
}

fn validate_announce(packet: []const u8, request: *const [16]u8) !void {
    const fixture = @import("fixture.zig").Fixture.init();
    try std.testing.expectEqual(@as(usize, 98), packet.len);
    try std.testing.expectEqual(cookie, std.mem.readInt(u64, packet[0..8], .big));
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, packet[8..12], .big));
    try std.testing.expect(!std.mem.eql(u8, packet[12..16], request[12..16]));
    try std.testing.expectEqualSlices(u8, &fixture.info_hash, packet[16..36]);
    const expected = [_]u64{ 0, 40001, 0 };
    for (expected, 0..) |value, index| {
        try std.testing.expectEqual(
            value,
            std.mem.readInt(u64, packet[56 + index * 8 ..][0..8], .big),
        );
    }
    const zeros: [8]u8 = @splat(0);
    try std.testing.expectEqualSlices(u8, &zeros, packet[80..88]);
    try std.testing.expectEqual(@as(u32, 128), std.mem.readInt(u32, packet[92..96], .big));
    try std.testing.expectEqual(@as(u16, 6881), std.mem.readInt(u16, packet[96..98], .big));
}

fn invoke(mode: Mode, expected: ?[]const u8, ipv6: bool) !void {
    const io = testing_io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const address: Io.net.IpAddress = if (ipv6)
        .{ .ip6 = .loopback(0) }
    else
        .{ .ip4 = .loopback(0) };
    var socket = address.bind(io, .{ .mode = .dgram, .protocol = .udp }) catch |err| {
        if (ipv6) return error.SkipZigTest;
        return err;
    };
    defer socket.close(io);
    var worker = try io.concurrent(tracker, .{ &socket, mode });
    defer _ = worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{socket.address});
    const result = try process.run(io, .{
        .argv = &.{
            state.binary(),
            "discover",
            "data.torrent",
            text,
            "6881",
            if (mode == .silent) "100" else if (mode == .retry) "20000" else "3000",
        },
        .cwd = .{ .dir = state.directory.dir },
        .timeout_ms = 25000,
    }, &state.stdout, &state.stderr);
    try worker.await(io);
    try context.expect_result(result, expected);
    if (expected == null) {
        try std.testing.expect(
            std.mem.indexOf(u8, result.stdout, "interval: 1800 seconds") != null,
        );
        const peer = if (ipv6) "peer: [::1]:6881" else "peer: 127.0.0.1:6881";
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, peer) != null);
        const peers_printed: usize = if (mode == .capacity) discover_peers_capacity else 1;
        try std.testing.expectEqual(peers_printed, std.mem.count(u8, result.stdout, "peer:"));
    } else try std.testing.expect(std.mem.indexOf(u8, result.stdout, "peer:") == null);
    try state.expect_file("data.torrent", state.data.torrent[0..state.data.torrent_len]);
}

test "integration tracker UDP: test_ipv4" {
    try invoke(.valid, null, false);
}
test "integration tracker UDP: test_ipv6" {
    try invoke(.valid, null, true);
}
test "integration tracker UDP: test_spoofed_source_and_stale_transactions_are_ignored" {
    try invoke(.noise, null, false);
}
test "integration tracker UDP: test_error_response" {
    try invoke(.failure, "TrackerFailure", false);
}
test "integration tracker UDP: test_port_zero_peer_is_skipped" {
    try invoke(.bad_port, null, false);
}
test "integration tracker UDP: test_peer_capacity" {
    try invoke(.capacity, null, false);
}
test "integration tracker UDP: test_oversized_datagram" {
    const oversized = if (builtin.os.tag == .windows) "Timeout" else "PacketTooLarge";
    try invoke(.oversized, oversized, false);
}
test "integration tracker UDP: test_packet_budget" {
    try invoke(.flood, "TooManyPackets", false);
}
test "integration tracker UDP: test_timeout" {
    try invoke(.silent, "Timeout", false);
}
test "integration tracker UDP: test_connect_retransmission_after_fifteen_seconds" {
    try invoke(.retry, null, false);
}
