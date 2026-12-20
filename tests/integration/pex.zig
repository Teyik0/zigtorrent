const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const fixture = @import("fixture.zig");
const network = @import("network.zig");
const tracker = @import("udp_tracker.zig");
const tcp_peer = @import("tcp_peer.zig");

const Mode = enum {
    valid,
    invalid_flags,
    unnegotiated,
    rate_limit,
    source_capacity,
    private,
    private_injection,
};
const Options = struct { mode: Mode = .valid, ipv6: bool = false };
const Gate = struct {
    relay_closed: std.atomic.Value(bool) = .init(false),
    provider_accepted: std.atomic.Value(bool) = .init(false),
    provider_pieces: u8 = 0,
    local_pex: bool = false,
};
const Peer = struct {
    listener: *Io.net.Server,
    data: *const fixture.Fixture,
    target: Io.net.IpAddress,
    gate: *Gate,
    mode: Mode,
};

fn handshake(connection: network.Connection, data: *const fixture.Fixture, extensions: bool) !bool {
    var hello: [68]u8 = undefined;
    try connection.read_exact(&hello);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
    try std.testing.expectEqualSlices(u8, &data.info_hash, hello[28..48]);
    const local_extensions = hello[25] & 16 != 0;
    @memset(hello[20..28], 0);
    if (extensions) hello[25] = 16;
    @memcpy(hello[48..68], "-ZGTEST-123456789012");
    try connection.write_all(&hello);
    return local_extensions;
}

fn send(connection: network.Connection, payload: []const u8) !void {
    var bytes: [2048]u8 = undefined;
    try connection.write_all(try network.frame(payload, &bytes));
}

fn compact(address: Io.net.IpAddress, output: []u8) []const u8 {
    const length: usize = switch (address) {
        .ip4 => |value| copy: {
            @memcpy(output[0..4], &value.bytes);
            break :copy 6;
        },
        .ip6 => |value| copy: {
            @memcpy(output[0..16], &value.bytes);
            break :copy 18;
        },
    };
    std.mem.writeInt(u16, output[length - 2 ..][0..2], address.getPort(), .big);
    return output[0..length];
}

fn pex_payload(peer: Peer, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("\x14\x02d");
    if (peer.mode == .source_capacity) {
        const quota_exceeded_peers = 51;
        try writer.print("5:added{d}:", .{quota_exceeded_peers * 6});
        for (0..quota_exceeded_peers) |index| {
            try writer.writeAll(&.{ 127, 0, 0, @intCast(index + 1) });
            var port: [2]u8 = undefined;
            std.mem.writeInt(u16, &port, peer.target.getPort(), .big);
            try writer.writeAll(&port);
        }
    } else {
        var address: [18]u8 = undefined;
        const bytes = compact(peer.target, &address);
        try writer.print("{s}{d}:", .{
            if (peer.target == .ip6) "6:added6" else "5:added",
            bytes.len,
        });
        try writer.writeAll(bytes);
        if (peer.mode == .invalid_flags) try writer.writeAll("7:added.f0:");
    }
    try writer.writeByte('e');
    return writer.buffered();
}

fn read_extension(connection: network.Connection, gate: *Gate) !void {
    var payload: [512]u8 = undefined;
    for (0..4) |_| {
        const bytes = try connection.read_frame(&payload);
        if (bytes.len < 2 or bytes[0] != 20 or bytes[1] != 0) continue;
        gate.local_pex = std.mem.indexOf(u8, bytes[2..], "6:ut_pexi2e") != null;
        return;
    }
    return error.MissingExtensionHandshake;
}

fn relay(peer: Peer) !void {
    const io = testing_io;
    const stream = try peer.listener.accept(io);
    defer stream.close(io);
    defer peer.gate.relay_closed.store(true, .release);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 5000),
    };
    const local_extensions = try handshake(connection, peer.data, true);
    if (peer.mode == .private or peer.mode == .private_injection) {
        try std.testing.expect(!local_extensions);
    } else {
        try std.testing.expect(local_extensions);
        try read_extension(connection, peer.gate);
        try std.testing.expect(peer.gate.local_pex);
    }
    if (peer.mode == .private) {
        try send(connection, "\x05\xc0");
        try send(connection, "\x01");
        return requests(connection, peer.data, null);
    }
    if (peer.mode != .unnegotiated and peer.mode != .private_injection) {
        try send(connection, "\x14\x00d1:md6:ut_pexi9eee");
    }
    if (peer.mode == .rate_limit) try send(connection, "\x14\x02d5:added0:e");
    var bytes: [2048]u8 = undefined;
    try send(connection, try pex_payload(peer, &bytes));
    try await_closed(connection);
}

fn await_closed(connection: network.Connection) !void {
    var payload: [2048]u8 = undefined;
    for (0..4096) |_| {
        _ = connection.read_frame(&payload) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer => return,
            else => return err,
        };
    }
    return error.FrameBudgetExhausted;
}

fn provider(peer: Peer) !void {
    const io = testing_io;
    const stream = try peer.listener.accept(io);
    defer stream.close(io);
    try std.testing.expect(!peer.gate.relay_closed.load(.acquire));
    peer.gate.provider_accepted.store(true, .release);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 5000),
    };
    _ = try handshake(connection, peer.data, false);
    try send(connection, "\x05\xc0");
    try send(connection, "\x01");
    try requests(connection, peer.data, &peer.gate.provider_pieces);
}

fn requests(
    connection: network.Connection,
    data: *const fixture.Fixture,
    pieces: ?*u8,
) !void {
    var bytes: [16397]u8 = undefined;
    for (0..4096) |_| {
        const payload = connection.read_frame(&bytes) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer => return,
            else => return err,
        };
        if (payload.len != 13 or payload[0] != 6) continue;
        const index = std.mem.readInt(u32, payload[1..5], .big);
        const begin = std.mem.readInt(u32, payload[5..9], .big);
        const length = std.mem.readInt(u32, payload[9..13], .big);
        try std.testing.expect(index < 2 and length > 0 and length <= 16384);
        const offset = @as(usize, index) * fixture.piece_len + begin;
        try std.testing.expect(offset + length <= data.data.len);
        if (pieces) |mask| mask.* |= @as(u8, 1) << @intCast(index);
        var response: [16397]u8 = undefined;
        std.mem.writeInt(u32, response[0..4], length + 9, .big);
        response[4] = 7;
        @memcpy(response[5..13], payload[1..9]);
        @memcpy(response[13..][0..length], data.data[offset..][0..length]);
        try connection.write_all(response[0 .. 13 + length]);
    }
    return error.FrameBudgetExhausted;
}

fn private_metainfo(test_context: *context.Context) !void {
    const data = &test_context.data;
    const start = data.info_len - 1;
    const suffix = "7:privatei1ee";
    @memcpy(data.info[start..][0..suffix.len], suffix);
    data.info_len = start + suffix.len;
    std.crypto.hash.Sha1.hash(data.info[0..data.info_len], &data.info_hash, .{});
    const prefix = "d8:announce1:x4:info";
    @memcpy(data.torrent[prefix.len..][0..data.info_len], data.info[0..data.info_len]);
    data.torrent_len = prefix.len + data.info_len + 1;
    data.torrent[data.torrent_len - 1] = 'e';
    try test_context.write("data.torrent", data.torrent[0..data.torrent_len]);
}

fn expected_error(mode: Mode) ?[]const u8 {
    return switch (mode) {
        .valid, .private => null,
        .invalid_flags => "PexInvalidMessage",
        .unnegotiated => "PexNotNegotiated",
        .rate_limit => "PexRateLimited",
        .source_capacity => "PexSourceCapacityExceeded",
        .private_injection => "UnexpectedExtension",
    };
}

fn run(options: Options) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    if (options.mode == .private or options.mode == .private_injection) {
        try private_metainfo(&test_context);
    }
    const ipv4: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var entry = try ipv4.listen(io, .{ .kernel_backlog = 1 });
    defer entry.deinit(io);
    const target: Io.net.IpAddress = if (options.ipv6) .{ .ip6 = .loopback(0) } else ipv4;
    var leaf = target.listen(io, .{ .kernel_backlog = 1 }) catch |err| {
        if (options.ipv6) return error.SkipZigTest;
        return err;
    };
    defer leaf.deinit(io);
    var gate: Gate = .{};
    var relay_task = try io.concurrent(relay, .{Peer{
        .listener = &entry,
        .data = &test_context.data,
        .target = leaf.socket.address,
        .gate = &gate,
        .mode = options.mode,
    }});
    defer _ = relay_task.cancel(io) catch {};
    var leaf_task = if (options.mode == .valid) try io.concurrent(provider, .{Peer{
        .listener = &leaf,
        .data = &test_context.data,
        .target = leaf.socket.address,
        .gate = &gate,
        .mode = options.mode,
    }}) else null;
    defer if (leaf_task) |*task| {
        _ = task.cancel(io) catch {};
    };
    var socket = try ipv4.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var identities: [1]tcp_peer.Observations = .{.{}};
    const ports = [_]u16{entry.socket.address.getPort()};
    var tracker_task = try io.concurrent(tracker.serve, .{
        io, &socket, &ports, &identities, &test_context.data,
    });
    defer _ = tracker_task.cancel(io) catch {};
    var address: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&address, "{f}", .{socket.address});
    try context.expect_result(try test_context.invoke(&.{
        "get", "data.torrent", text, "download", "4000",
    }), expected_error(options.mode));
    try relay_task.await(io);
    try tracker_task.await(io);
    if (leaf_task) |*task| {
        try task.await(io);
        try std.testing.expect(gate.provider_accepted.load(.acquire));
        try std.testing.expectEqual(@as(u8, 3), gate.provider_pieces);
    } else try expect_no_connection(&leaf);
    try test_context.expect_file(
        "download",
        if (expected_error(options.mode) == null) &test_context.data.data else "",
    );
}

fn accept_one(listener: *Io.net.Server) !void {
    const stream = try listener.accept(testing_io);
    stream.close(testing_io);
}

fn expect_no_connection(listener: *Io.net.Server) !void {
    try std.testing.expectError(error.Timeout, network.bounded(
        testing_io,
        accept_one,
        .{listener},
        50,
    ));
}

test "integration PEX: IPv4 contact starts a free worker before relay disconnect" {
    try run(.{});
}

test "integration PEX: IPv6 compact contact starts a free worker" {
    try run(.{ .ipv6 = true });
}

test "integration PEX: malformed flag vector cannot schedule its advertised endpoint" {
    try run(.{ .mode = .invalid_flags });
}

test "integration PEX: unnegotiated local extension ID cannot schedule a contact" {
    try run(.{ .mode = .unnegotiated });
}

test "integration PEX: rapid second update cannot schedule its advertised endpoint" {
    try run(.{ .mode = .rate_limit });
}

test "integration PEX: source quota rejects the whole update before connections" {
    try run(.{ .mode = .source_capacity });
}

test "integration PEX: private metadata transfers without advertising peer exchange" {
    try run(.{ .mode = .private });
}

test "integration PEX: private metadata rejects forced extension without connecting a contact" {
    try run(.{ .mode = .private_injection });
}
