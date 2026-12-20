const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");

const piece_bytes = 4096;
const Mode = enum { initial, have, invalid_padding };
const Options = struct { mode: Mode = .initial, ipv6: bool = false };
const Data = struct {
    bytes: [4 * piece_bytes]u8,
    torrent: [256]u8,
    torrent_len: usize,
    hash: [20]u8,

    fn init() !Data {
        var result: Data = undefined;
        for (&result.bytes, 0..) |*byte, index| byte.* = @intCast(index % 251);
        var info: [192]u8 = undefined;
        var writer: Io.Writer = .fixed(&info);
        try writer.writeAll("d6:lengthi16384e4:name4:data12:piece lengthi4096e6:pieces80:");
        for (0..4) |index| {
            var hash: [20]u8 = undefined;
            const piece = result.bytes[index * piece_bytes ..][0..piece_bytes];
            std.crypto.hash.Sha1.hash(piece, &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeByte('e');
        std.crypto.hash.Sha1.hash(writer.buffered(), &result.hash, .{});
        var torrent: Io.Writer = .fixed(&result.torrent);
        try torrent.writeAll("d4:info");
        try torrent.writeAll(writer.buffered());
        try torrent.writeByte('e');
        result.torrent_len = torrent.end;
        return result;
    }
};
const Gate = struct {
    secondary_ready: Io.Event = .unset,
    update_needed: Io.Event = .unset,
    update_done: Io.Event = .unset,
    order: [4]u32 = undefined,
    requests: usize = 0,
};
const Peer = struct {
    listener: *Io.net.Server,
    data: *const Data,
    gate: *Gate,
    mode: Mode,
    secondary: bool,
};

fn send(connection: network.Connection, payload: []const u8) !void {
    var frame: [128]u8 = undefined;
    try connection.write_all(try network.frame(payload, &frame));
}

fn handshake(connection: network.Connection, peer: Peer) !void {
    var bytes: [68]u8 = undefined;
    try connection.read_exact(&bytes);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", bytes[0..20]);
    try std.testing.expectEqualSlices(u8, &peer.data.hash, bytes[28..48]);
    @memset(bytes[20..28], 0);
    @memset(bytes[48..68], if (peer.secondary) @as(u8, 'S') else @as(u8, 'P'));
    try connection.write_all(&bytes);
}

fn wait_control(connection: network.Connection, expected: u8) !void {
    var bytes: [64]u8 = undefined;
    for (0..16) |_| {
        const message = try connection.read_frame(&bytes);
        if (message.len == 1 and message[0] == expected) return;
        if (message.len != 0 and message[0] == 6) return error.UnexpectedRequest;
    }
    return error.ControlFrameMissing;
}

fn wait_closed(connection: network.Connection) !void {
    var bytes: [64]u8 = undefined;
    for (0..32) |_| {
        const message = connection.read_frame(&bytes) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => return,
            else => return err,
        };
        if (message.len != 0 and message[0] == 6) return error.UnexpectedRequest;
    }
    return error.FrameBudgetExhausted;
}

fn secondary(connection: network.Connection, peer: Peer) !void {
    if (peer.mode == .invalid_padding) {
        try send(connection, &.{ 5, 0xc1 });
        try wait_closed(connection);
        peer.gate.secondary_ready.set(connection.io);
        return;
    }
    try send(connection, &.{ 5, if (peer.mode == .have) @as(u8, 0x80) else @as(u8, 0xc0) });
    try send(connection, "\x02");
    try wait_control(connection, 1);
    peer.gate.secondary_ready.set(connection.io);
    if (peer.mode == .have) {
        try peer.gate.update_needed.waitTimeout(connection.io, connection.timeout);
        try send(connection, &.{ 4, 0, 0, 0, 2 });
        try send(connection, "\x03");
        try wait_control(connection, 0);
        try send(connection, "\x02");
        try wait_control(connection, 1);
        peer.gate.update_done.set(connection.io);
    }
    try wait_closed(connection);
}

fn primary(connection: network.Connection, peer: Peer) !void {
    try send(connection, &.{ 5, 0xf0 });
    try peer.gate.secondary_ready.waitTimeout(connection.io, connection.timeout);
    try send(connection, "\x01");
    var bytes: [64]u8 = undefined;
    for (0..64) |_| {
        const message = connection.read_frame(&bytes) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => return,
            else => return err,
        };
        if (message.len == 0 or message[0] != 6) continue;
        try std.testing.expectEqual(@as(usize, 13), message.len);
        const index = std.mem.readInt(u32, message[1..5], .big);
        try std.testing.expect(index < 4 and peer.gate.requests < 4);
        try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, message[5..9], .big));
        const length = std.mem.readInt(u32, message[9..13], .big);
        try std.testing.expectEqual(@as(u32, piece_bytes), length);
        peer.gate.order[peer.gate.requests] = index;
        peer.gate.requests += 1;
        if (peer.mode == .have and peer.gate.requests == 1) {
            peer.gate.update_needed.set(connection.io);
            try peer.gate.update_done.waitTimeout(connection.io, connection.timeout);
        }
        try respond(connection, peer.data, index);
    }
    return error.FrameBudgetExhausted;
}

fn respond(connection: network.Connection, data: *const Data, index: u32) !void {
    var bytes: [13 + piece_bytes]u8 = undefined;
    std.mem.writeInt(u32, bytes[0..4], piece_bytes + 9, .big);
    bytes[4] = 7;
    std.mem.writeInt(u32, bytes[5..9], index, .big);
    std.mem.writeInt(u32, bytes[9..13], 0, .big);
    @memcpy(bytes[13..], data.bytes[@as(usize, index) * piece_bytes ..][0..piece_bytes]);
    try connection.write_all(&bytes);
}

fn exchange(peer: Peer) !void {
    const io = testing_io;
    const stream = try peer.listener.accept(io);
    defer stream.close(io);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 5000),
    };
    try handshake(connection, peer);
    if (peer.secondary) return secondary(connection, peer);
    return primary(connection, peer);
}

fn compact(address: Io.net.IpAddress, output: []u8) usize {
    const size: usize = switch (address) {
        .ip4 => |value| copy: {
            @memcpy(output[0..4], &value.bytes);
            break :copy 6;
        },
        .ip6 => |value| copy: {
            @memcpy(output[0..16], &value.bytes);
            break :copy 18;
        },
    };
    std.mem.writeInt(u16, output[size - 2 ..][0..2], address.getPort(), .big);
    return size;
}

fn tracker(socket: *Io.net.Socket, peers: [2]Io.net.IpAddress, data: *const Data) !void {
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
        try std.testing.expectEqualSlices(u8, &data.hash, packet[16..36]);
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

fn run(options: Options) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const data = try Data.init();
    try test_context.write("rarest.torrent", data.torrent[0..data.torrent_len]);
    const address: Io.net.IpAddress = if (options.ipv6)
        .{ .ip6 = .loopback(0) }
    else
        .{ .ip4 = .loopback(0) };
    var first = address.listen(io, .{ .kernel_backlog = 1 }) catch |err| switch (err) {
        error.AddressFamilyUnsupported, error.AddressUnavailable => {
            if (options.ipv6) return error.SkipZigTest;
            return err;
        },
        else => return err,
    };
    defer first.deinit(io);
    var second = try address.listen(io, .{ .kernel_backlog = 1 });
    defer second.deinit(io);
    var gate: Gate = .{};
    var first_worker = try io.concurrent(exchange, .{Peer{
        .listener = &first,
        .data = &data,
        .gate = &gate,
        .mode = options.mode,
        .secondary = false,
    }});
    defer _ = first_worker.cancel(io) catch {};
    var second_worker = try io.concurrent(exchange, .{Peer{
        .listener = &second,
        .data = &data,
        .gate = &gate,
        .mode = options.mode,
        .secondary = true,
    }});
    defer _ = second_worker.cancel(io) catch {};
    var socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var tracker_worker = try io.concurrent(tracker, .{
        &socket, .{ first.socket.address, second.socket.address }, &data,
    });
    defer _ = tracker_worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{socket.address});
    try context.expect_result(try test_context.invoke(&.{
        "get", "rarest.torrent", text, "download", "5000",
    }), null);
    try first_worker.await(io);
    try second_worker.await(io);
    try tracker_worker.await(io);
    try test_context.expect_file("download", &data.bytes);
    try std.testing.expectEqual(@as(usize, 4), gate.requests);
    const expected: [4]u32 = switch (options.mode) {
        .initial => .{ 2, 3, 0, 1 },
        .have => .{ 1, 2, 3, 0 },
        .invalid_padding => .{ 0, 1, 2, 3 },
    };
    try std.testing.expectEqual(expected, gate.order);
}

test "integration rarest: IPv4 chooses scarce pieces before common lower indices" {
    try run(.{});
}

test "integration rarest: IPv6 chooses scarce pieces before common lower indices" {
    try run(.{ .ipv6 = true });
}

test "integration rarest: HAVE update changes rarity before the next piece claim" {
    try run(.{ .mode = .have });
}

test "integration rarest: invalid padding never contributes to observed availability" {
    try run(.{ .mode = .invalid_padding });
}
