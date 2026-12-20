const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const fixture = @import("fixture.zig");
const network = @import("network.zig");
const tracker = @import("udp_tracker.zig");
const tcp_peer = @import("tcp_peer.zig");

const Mode = enum { stalled, simultaneous, corrupt };
const Gate = struct {
    slow_requested: Io.Event = .unset,
    duplicate_requested: Io.Event = .unset,
    corrupt_closed: Io.Event = .unset,
    canceled: u32 = 0,
    duplicates: u32 = 0,
};
const Peer = struct {
    listener: *Io.net.Server,
    data: *const fixture.Fixture,
    gate: *Gate,
    mode: Mode,
    fast: bool,
};

fn send(connection: network.Connection, payload: []const u8) !void {
    var frame: [256]u8 = undefined;
    try connection.write_all(try network.frame(payload, &frame));
}

const Response = struct { request: [13]u8, corrupt: bool = false };

fn respond(connection: network.Connection, data: *const fixture.Fixture, options: Response) !void {
    const request = options.request;
    const index = std.mem.readInt(u32, request[1..5], .big);
    const begin = std.mem.readInt(u32, request[5..9], .big);
    const length = std.mem.readInt(u32, request[9..13], .big);
    try std.testing.expect(index < 2 and length > 0 and length <= 16384);
    const offset = @as(usize, index) * fixture.piece_len + begin;
    try std.testing.expect(offset + length <= data.data.len);
    var bytes: [16397]u8 = undefined;
    std.mem.writeInt(u32, bytes[0..4], length + 9, .big);
    bytes[4] = 7;
    @memcpy(bytes[5..13], request[1..9]);
    @memcpy(bytes[13..][0..length], data.data[offset..][0..length]);
    if (options.corrupt) bytes[13] ^= 1;
    try connection.write_all(bytes[0 .. length + 13]);
}

fn serve(peer: Peer) anyerror!void {
    const io = testing_io;
    const stream = try peer.listener.accept(io);
    defer stream.close(io);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 5000),
    };
    var hello: [68]u8 = undefined;
    try connection.read_exact(&hello);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
    try std.testing.expectEqualSlices(u8, &peer.data.info_hash, hello[28..48]);
    @memset(hello[20..28], 0);
    @memset(hello[48..68], if (peer.fast) @as(u8, 'F') else @as(u8, 'S'));
    try connection.write_all(&hello);
    if (peer.fast) try peer.gate.slow_requested.waitTimeout(io, connection.timeout);
    try send(connection, "\x05\xc0");
    try send(connection, "\x01");
    if (peer.fast) try fast(peer, connection) else try slow(peer, connection);
}

fn slow(peer: Peer, connection: network.Connection) !void {
    const io = testing_io;
    var pending: [2][13]u8 = undefined;
    var other: ?[13]u8 = null;
    var count: usize = 0;
    var buffer: [512]u8 = undefined;
    while (count != pending.len) {
        const message = try connection.read_frame(&buffer);
        if (message.len == 0 or message[0] != 6) continue;
        try std.testing.expectEqual(@as(usize, 13), message.len);
        if (std.mem.readInt(u32, message[1..5], .big) != 0) {
            other = message[0..13].*;
            continue;
        }
        pending[count] = message[0..13].*;
        count += 1;
    }
    peer.gate.slow_requested.set(io);
    if (peer.mode != .stalled) {
        const ready = if (peer.mode == .corrupt)
            &peer.gate.corrupt_closed
        else
            &peer.gate.duplicate_requested;
        try ready.waitTimeout(io, connection.timeout);
        for (pending) |request| {
            respond(connection, peer.data, .{ .request = request }) catch |err| {
                if (!closed(err)) return err;
            };
        }
        if (other) |request| respond(connection, peer.data, .{ .request = request }) catch |err| {
            if (!closed(err)) return err;
        };
    }
    try receive_cancels(peer, connection);
}

fn receive_cancels(peer: Peer, connection: network.Connection) !void {
    var buffer: [512]u8 = undefined;
    for (0..64) |_| {
        const message = connection.read_frame(&buffer) catch |err| {
            if (closed(err)) return;
            return err;
        };
        if (message.len == 13 and message[0] == 6 and peer.mode != .stalled) {
            respond(connection, peer.data, .{ .request = message[0..13].* }) catch |err| {
                if (closed(err)) return;
                return err;
            };
            continue;
        }
        if (message.len == 0 or message[0] != 8) continue;
        try std.testing.expectEqual(@as(usize, 13), message.len);
        if (std.mem.readInt(u32, message[1..5], .big) != 0) continue;
        peer.gate.canceled += 1;
    }
    return error.FrameBudgetExhausted;
}

fn fast(peer: Peer, connection: network.Connection) !void {
    var buffer: [512]u8 = undefined;
    for (0..64) |_| {
        const message = connection.read_frame(&buffer) catch |err| {
            if (closed(err)) {
                if (peer.mode == .corrupt) peer.gate.corrupt_closed.set(testing_io);
                return;
            }
            return err;
        };
        if (message.len == 0 or message[0] != 6) continue;
        try std.testing.expectEqual(@as(usize, 13), message.len);
        const index = std.mem.readInt(u32, message[1..5], .big);
        if (index == 0) {
            peer.gate.duplicates += 1;
            peer.gate.duplicate_requested.set(testing_io);
        }
        respond(connection, peer.data, .{
            .request = message[0..13].*,
            .corrupt = index == 0 and peer.mode == .corrupt,
        }) catch |err| {
            if (!closed(err)) return err;
            if (peer.mode == .corrupt) peer.gate.corrupt_closed.set(testing_io);
            return;
        };
    }
    return error.FrameBudgetExhausted;
}

fn closed(err: anyerror) bool {
    return err == error.EndOfStream or err == error.ConnectionResetByPeer or
        err == error.BrokenPipe or err == error.SocketUnconnected;
}

fn transfer(mode: Mode) !Gate {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var gate: Gate = .{};
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listeners: [2]Io.net.Server = undefined;
    var listeners_len: usize = 0;
    defer for (listeners[0..listeners_len]) |*listener| listener.deinit(io);
    var workers: [2]Io.Future(anyerror!void) = undefined;
    var workers_len: usize = 0;
    defer for (workers[0..workers_len]) |*worker| {
        _ = worker.cancel(io) catch {};
    };
    var ports: [2]u16 = undefined;
    for (0..2) |index| {
        listeners[index] = try address.listen(io, .{ .kernel_backlog = 1 });
        listeners_len += 1;
        ports[index] = listeners[index].socket.address.getPort();
        workers[index] = try io.concurrent(serve, .{Peer{
            .listener = &listeners[index],
            .data = &test_context.data,
            .gate = &gate,
            .mode = mode,
            .fast = index == 1,
        }});
        workers_len += 1;
    }
    var socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var identities: [2]tcp_peer.Observations = .{ .{}, .{} };
    var tracker_worker = try io.concurrent(tracker.serve, .{
        io, &socket, &ports, &identities, &test_context.data,
    });
    defer _ = tracker_worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{socket.address});
    try context.expect_result(try test_context.invoke(&.{
        "get", "data.torrent", text, "download", "5000",
    }), null);
    try tracker_worker.await(io);
    for (&workers) |*worker| try worker.await(io);
    try test_context.expect_file("download", &test_context.data.data);
    return gate;
}

test "integration endgame: another peer completes a stalled final piece and cancels both blocks" {
    const result = try transfer(.stalled);
    try std.testing.expectEqual(@as(u32, 2), result.duplicates);
    try std.testing.expectEqual(@as(u32, 2), result.canceled);
}

test "integration endgame: simultaneous verified duplicates preserve exact output" {
    const result = try transfer(.simultaneous);
    try std.testing.expect(result.duplicates > 0);
}

test "integration endgame: corrupt duplicate cannot publish before the original verified piece" {
    const result = try transfer(.corrupt);
    try std.testing.expectEqual(@as(u32, 2), result.duplicates);
}
