const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const fixture = @import("fixture.zig");
const network = @import("network.zig");

const Mode = enum { initial, mapped, active, short, long, invalid_index };
const Options = struct { mode: Mode = .initial, ipv6: bool = false };
const Gate = struct {
    ready: Io.Event = .unset,
    changed: Io.Event = .unset,
    primary_requests: u32 = 0,
    secondary_requests: u32 = 0,
    primary_first: ?u32 = null,
    primary_closed: std.atomic.Value(bool) = .init(false),
};
const Peer = struct {
    listener: *Io.net.Server,
    data: *const fixture.Fixture,
    gate: *Gate,
    mode: Mode,
    secondary: bool,
};

fn send(connection: network.Connection, payload: []const u8) !void {
    var frame: [256]u8 = undefined;
    try connection.write_all(try network.frame(payload, &frame));
}

fn handshake(connection: network.Connection, peer: Peer) !void {
    var bytes: [68]u8 = undefined;
    try connection.read_exact(&bytes);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", bytes[0..20]);
    try std.testing.expectEqualSlices(u8, &peer.data.info_hash, bytes[28..48]);
    try std.testing.expect(bytes[25] & 16 != 0);
    @memset(bytes[20..28], 0);
    bytes[25] = 16;
    @memset(bytes[48..68], if (peer.secondary) @as(u8, 'S') else @as(u8, 'P'));
    try connection.write_all(&bytes);
    var payload: [512]u8 = undefined;
    const hello = try connection.read_frame(&payload);
    try std.testing.expect(hello.len > 2 and hello[0] == 20 and hello[1] == 0);
    try std.testing.expect(std.mem.indexOf(u8, hello[2..], "11:lt_donthavei3e") != null);
}

fn wait_control(connection: network.Connection, expected: u8) !void {
    var bytes: [256]u8 = undefined;
    for (0..32) |_| {
        const message = try connection.read_frame(&bytes);
        if (message.len == 1 and message[0] == expected) return;
        if (message.len != 0 and message[0] == 6) return error.UnexpectedRequest;
    }
    return error.ControlFrameMissing;
}

fn acknowledge(connection: network.Connection) !void {
    try send(connection, "\x02");
    try wait_control(connection, 1);
}

fn wait_closed(connection: network.Connection) !void {
    var bytes: [256]u8 = undefined;
    for (0..64) |_| {
        const message = connection.read_frame(&bytes) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => return,
            else => return err,
        };
        if (message.len != 0 and message[0] == 6) return error.UnexpectedRequest;
    }
    return error.FrameBudgetExhausted;
}

fn respond(
    connection: network.Connection,
    data: *const fixture.Fixture,
    request: []const u8,
) !void {
    try std.testing.expectEqual(@as(usize, 13), request.len);
    const index = std.mem.readInt(u32, request[1..5], .big);
    const begin = std.mem.readInt(u32, request[5..9], .big);
    const length = std.mem.readInt(u32, request[9..13], .big);
    const offset = @as(usize, index) * fixture.piece_len + begin;
    try std.testing.expect(index < 2 and length > 0 and length <= 16384);
    try std.testing.expect(offset + length <= data.data.len);
    var bytes: [16397]u8 = undefined;
    std.mem.writeInt(u32, bytes[0..4], length + 9, .big);
    bytes[4] = 7;
    @memcpy(bytes[5..13], request[1..9]);
    @memcpy(bytes[13..][0..length], data.data[offset..][0..length]);
    try connection.write_all(bytes[0 .. 13 + length]);
}

fn requests(connection: network.Connection, peer: Peer) !void {
    var bytes: [256]u8 = undefined;
    for (0..64) |_| {
        const message = connection.read_frame(&bytes) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => return,
            else => return err,
        };
        if (message.len == 0 or message[0] != 6) continue;
        try std.testing.expectEqual(@as(usize, 13), message.len);
        const index = std.mem.readInt(u32, message[1..5], .big);
        if (peer.secondary) {
            peer.gate.secondary_requests += 1;
        } else {
            if (peer.gate.primary_first == null) peer.gate.primary_first = index;
            peer.gate.primary_requests += 1;
        }
        try respond(connection, peer.data, message);
    }
    return error.FrameBudgetExhausted;
}

fn initial(connection: network.Connection, peer: Peer) !void {
    if (peer.secondary) {
        try send(connection, "\x05\x80");
        if (peer.mode == .mapped) {
            try send(connection, "\x14\x00d1:md11:lt_donthavei9eee");
        }
        try acknowledge(connection);
        peer.gate.ready.set(connection.io);
        try send(connection, "\x14\x03\x00\x00\x00\x00");
        try send(connection, "\x03");
        try wait_control(connection, 0);
        try acknowledge(connection);
        peer.gate.changed.set(connection.io);
        return wait_closed(connection);
    }
    try send(connection, "\x05\xc0");
    try peer.gate.ready.waitTimeout(connection.io, connection.timeout);
    try peer.gate.changed.waitTimeout(connection.io, connection.timeout);
    try send(connection, "\x01");
    return requests(connection, peer);
}

fn read_request(connection: network.Connection, output: *[13]u8) !void {
    var bytes: [256]u8 = undefined;
    for (0..32) |_| {
        const message = try connection.read_frame(&bytes);
        if (message.len == 0 or message[0] != 6) continue;
        try std.testing.expectEqual(@as(usize, 13), message.len);
        try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, message[1..5], .big));
        output.* = message[0..13].*;
        return;
    }
    return error.RequestMissing;
}

fn active(connection: network.Connection, peer: Peer) !void {
    if (peer.secondary) {
        try send(connection, "\x05\xc0");
        try acknowledge(connection);
        peer.gate.ready.set(connection.io);
        try peer.gate.changed.waitTimeout(connection.io, connection.timeout);
        try std.testing.expect(!peer.gate.primary_closed.load(.acquire));
        try send(connection, "\x01");
        return requests(connection, peer);
    }
    try send(connection, "\x05\x80");
    try peer.gate.ready.waitTimeout(connection.io, connection.timeout);
    try send(connection, "\x01");
    var first: [13]u8 = undefined;
    var late: [13]u8 = undefined;
    try read_request(connection, &first);
    try read_request(connection, &late);
    peer.gate.primary_requests = 2;
    try respond(connection, peer.data, &first);
    try send(connection, "\x14\x03\x00\x00\x00\x00");
    try respond(connection, peer.data, &late);
    try acknowledge(connection);
    peer.gate.changed.set(connection.io);
    try wait_closed(connection);
}

fn hostile(connection: network.Connection, peer: Peer) !void {
    if (peer.secondary) {
        try send(connection, "\x05\xc0");
        try acknowledge(connection);
        peer.gate.ready.set(connection.io);
        try peer.gate.changed.waitTimeout(connection.io, connection.timeout);
        try std.testing.expect(peer.gate.primary_closed.load(.acquire));
        try send(connection, "\x01");
        return requests(connection, peer);
    }
    try send(connection, "\x05\x00");
    try peer.gate.ready.waitTimeout(connection.io, connection.timeout);
    const payload: []const u8 = switch (peer.mode) {
        .short => "\x14\x03\x00\x00\x00",
        .long => "\x14\x03\x00\x00\x00\x00\x00",
        .invalid_index => "\x14\x03\x00\x00\x00\x02",
        else => return error.InvalidTestMode,
    };
    try send(connection, payload);
    try wait_closed(connection);
    peer.gate.primary_closed.store(true, .release);
    peer.gate.changed.set(connection.io);
}

fn exchange(peer: Peer) !void {
    const io = testing_io;
    const stream = try peer.listener.accept(io);
    defer stream.close(io);
    defer if (!peer.secondary) peer.gate.primary_closed.store(true, .release);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 5000),
    };
    try handshake(connection, peer);
    switch (peer.mode) {
        .initial, .mapped => try initial(connection, peer),
        .active => try active(connection, peer),
        .short, .long, .invalid_index => try hostile(connection, peer),
    }
}

fn compact(address: Io.net.IpAddress, output: []u8) usize {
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
    return length;
}

fn tracker(socket: *Io.net.Socket, peers: [2]Io.net.IpAddress, data: *const fixture.Fixture) !void {
    const io = testing_io;
    const timeout = network.deadline(io, 6000);
    var packet: [128]u8 = undefined;
    const connect = try socket.receiveTimeout(io, &packet, timeout);
    try std.testing.expectEqual(@as(usize, 16), connect.data.len);
    try std.testing.expectEqual(@as(u64, 0x41727101980), std.mem.readInt(u64, packet[0..8], .big));
    var response: [128]u8 = @splat(0);
    @memcpy(response[4..8], packet[12..16]);
    std.mem.writeInt(u64, response[8..16], 123, .big);
    try socket.sendTimeout(io, &connect.from, response[0..16], timeout);
    for (0..4) |_| {
        const incoming = try socket.receiveTimeout(io, &packet, timeout);
        try std.testing.expectEqual(@as(usize, 98), incoming.data.len);
        try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, packet[8..12], .big));
        try std.testing.expectEqualSlices(u8, &data.info_hash, packet[16..36]);
        const event = std.mem.readInt(u32, packet[80..84], .big);
        std.mem.writeInt(u32, response[0..4], 1, .big);
        @memcpy(response[4..8], packet[12..16]);
        std.mem.writeInt(u32, response[8..12], 1800, .big);
        @memset(response[12..20], 0);
        var size: usize = 20;
        if (event == 2) for (peers) |peer| {
            size += compact(peer, response[size..]);
        };
        try socket.sendTimeout(io, &incoming.from, response[0..size], timeout);
        if (event == 3) return;
    }
    return error.TrackerEventBudget;
}

fn listeners(address: Io.net.IpAddress, ipv6: bool) ![2]Io.net.Server {
    const io = testing_io;
    var first = address.listen(io, .{ .kernel_backlog = 1 }) catch |err| switch (err) {
        error.AddressFamilyUnsupported, error.AddressUnavailable => {
            if (ipv6) return error.SkipZigTest;
            return err;
        },
        else => return err,
    };
    errdefer first.deinit(io);
    return .{ first, try address.listen(io, .{ .kernel_backlog = 1 }) };
}

fn run(options: Options) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const address: Io.net.IpAddress = if (options.ipv6)
        .{ .ip6 = .loopback(0) }
    else
        .{ .ip4 = .loopback(0) };
    var servers = try listeners(address, options.ipv6);
    defer for (&servers) |*server| server.deinit(io);
    var gate: Gate = .{};
    var primary_worker = try io.concurrent(exchange, .{Peer{
        .listener = &servers[0],
        .data = &test_context.data,
        .gate = &gate,
        .mode = options.mode,
        .secondary = false,
    }});
    defer _ = primary_worker.cancel(io) catch {};
    var secondary_worker = try io.concurrent(exchange, .{Peer{
        .listener = &servers[1],
        .data = &test_context.data,
        .gate = &gate,
        .mode = options.mode,
        .secondary = true,
    }});
    defer _ = secondary_worker.cancel(io) catch {};
    var socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var tracker_worker = try io.concurrent(tracker, .{
        &socket, .{ servers[0].socket.address, servers[1].socket.address }, &test_context.data,
    });
    defer _ = tracker_worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{socket.address});
    try context.expect_result(try test_context.invoke(&.{
        "get", "data.torrent", text, "download", "5000",
    }), null);
    try primary_worker.await(io);
    try secondary_worker.await(io);
    try tracker_worker.await(io);
    try test_context.expect_file("download", &test_context.data.data);
    switch (options.mode) {
        .initial, .mapped => {
            try std.testing.expectEqual(@as(?u32, 0), gate.primary_first);
            try std.testing.expectEqual(@as(u32, 3), gate.primary_requests);
            try std.testing.expectEqual(@as(u32, 0), gate.secondary_requests);
        },
        .active => {
            try std.testing.expectEqual(@as(u32, 2), gate.primary_requests);
            try std.testing.expectEqual(@as(u32, 2), gate.secondary_requests);
        },
        .short, .long, .invalid_index => {
            try std.testing.expectEqual(@as(u32, 0), gate.primary_requests);
            try std.testing.expectEqual(@as(u32, 3), gate.secondary_requests);
        },
    }
}

test "integration donthave: sender need not advertise its own support to withdraw a piece" {
    try run(.{});
}

test "integration donthave: remote mapping does not override the local receive ID" {
    try run(.{ .mode = .mapped });
}

test "integration donthave: IPv6 withdrawal changes the next rarest-first claim" {
    try run(.{ .ipv6 = true });
}

test "integration donthave: active withdrawal discards partial and late blocks for sibling retry" {
    try run(.{ .mode = .active });
}

test "integration donthave: short payload closes only the hostile peer" {
    try run(.{ .mode = .short });
}

test "integration donthave: long payload closes only the hostile peer" {
    try run(.{ .mode = .long });
}

test "integration donthave: invalid piece index closes only the hostile peer" {
    try run(.{ .mode = .invalid_index });
}
