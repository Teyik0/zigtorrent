const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const fixture = @import("fixture.zig");
const network = @import("network.zig");

const Mode = enum { exchange, bad_hash, stalled, disabled, private };
const Options = struct { mode: Mode = .exchange, ipv6: bool = false };
const Gate = struct {
    ready: [2]Io.Event = @splat(.unset),
    announced: [2]Io.Event = @splat(.unset),
    sent: [2]u8 = @splat(0),
    pieces: [2]u8 = @splat(0),
};
const Peer = struct {
    listener: *Io.net.Server,
    other: Io.net.IpAddress,
    data: *const fixture.Fixture,
    gate: *Gate,
    index: u1,
    mode: Mode,
};

fn send(connection: network.Connection, payload: []const u8) !void {
    var bytes: [512]u8 = undefined;
    try connection.write_all(try network.frame(payload, &bytes));
}

fn compact(address: Io.net.IpAddress, output: []u8) []const u8 {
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
    return output[0..size];
}

fn local_handshake(connection: network.Connection, peer: Peer, hello: *[68]u8) !void {
    try connection.read_exact(hello);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
    try std.testing.expectEqualSlices(u8, &peer.data.info_hash, hello[28..48]);
    try std.testing.expectEqual(peer.mode != .private, hello[25] & 16 != 0);
    @memset(hello[20..28], 0);
    if (peer.mode != .private) hello[25] = 16;
    @memset(hello[48..68], @as(u8, 'A') + @as(u8, peer.index));
}

fn extension_handshake(connection: network.Connection, peer: Peer) !void {
    if (peer.mode == .private) return;
    var buffer: [512]u8 = undefined;
    const payload = try connection.read_frame(&buffer);
    var expected: [128]u8 = undefined;
    const hello = try std.fmt.bufPrint(
        &expected,
        "\x14\x00d1:md11:lt_donthavei3e6:lt_texi5e11:ut_metadatai1e6:ut_pexi2ee" ++
            "13:metadata_sizei{d}ee",
        .{peer.data.info_len},
    );
    try std.testing.expectEqualStrings(hello, payload);
    const response = if (peer.mode == .disabled)
        "\x14\x00d1:md6:ut_pexi0eee"
    else if (peer.index == 0)
        "\x14\x00d1:md6:ut_pexi9eee"
    else
        "\x14\x00d1:md6:ut_pexi17eee";
    try send(connection, response);
}

fn expect_announcement(connection: network.Connection, peer: Peer) !void {
    var expected: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&expected);
    try writer.writeAll(&.{ 20, if (peer.index == 0) 9 else 17 });
    const ipv6 = peer.other == .ip6;
    try writer.writeAll(if (ipv6) "d6:added618:" else "d5:added6:");
    var bytes: [18]u8 = undefined;
    try writer.writeAll(compact(peer.other, &bytes));
    try writer.writeAll(if (ipv6) "8:added6.f1:\x10e" else "7:added.f1:\x10e");
    var payload: [512]u8 = undefined;
    for (0..16) |_| {
        const message = try connection.read_frame(&payload);
        if (message.len == 0 or message[0] != 20) continue;
        try std.testing.expectEqualSlices(u8, writer.buffered(), message);
        peer.gate.sent[peer.index] += 1;
        peer.gate.announced[peer.index].set(connection.io);
        return;
    }
    return error.PexAnnouncementMissing;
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
    var hello: [68]u8 = undefined;
    try local_handshake(connection, peer, &hello);
    if (peer.index == 1 and peer.mode == .stalled) {
        peer.gate.ready[1].set(io);
        return expect_closed(connection);
    }
    if (peer.index == 1 and peer.mode == .bad_hash) {
        hello[28] ^= 1;
        try connection.write_all(&hello);
        peer.gate.ready[1].set(io);
        return;
    }
    try connection.write_all(&hello);
    try extension_handshake(connection, peer);
    peer.gate.ready[peer.index].set(io);
    try peer.gate.ready[1 - peer.index].waitTimeout(io, connection.timeout);
    if (peer.mode == .exchange) {
        try expect_announcement(connection, peer);
        try peer.gate.announced[1 - peer.index].waitTimeout(io, connection.timeout);
    }
    const mask: u8 = if (peer.mode == .bad_hash or peer.mode == .stalled)
        0xc0
    else if (peer.index == 0)
        0x80
    else
        0x40;
    try send(connection, &.{ 5, mask });
    try send(connection, "\x01");
    try serve_requests(connection, peer);
}

fn serve_requests(connection: network.Connection, peer: Peer) !void {
    var bytes: [16397]u8 = undefined;
    for (0..4096) |_| {
        const payload = connection.read_frame(&bytes) catch |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer => return,
            else => return err,
        };
        if (payload.len != 0 and payload[0] == 20) return error.UnexpectedPexAnnouncement;
        if (payload.len != 13 or payload[0] != 6) continue;
        const index = std.mem.readInt(u32, payload[1..5], .big);
        const begin = std.mem.readInt(u32, payload[5..9], .big);
        const length = std.mem.readInt(u32, payload[9..13], .big);
        try std.testing.expect(index < 2 and length > 0 and length <= 16384);
        if (peer.mode != .bad_hash and peer.mode != .stalled) {
            try std.testing.expectEqual(@as(u32, peer.index), index);
        }
        const offset = @as(usize, index) * fixture.piece_len + begin;
        try std.testing.expect(offset + length <= peer.data.data.len);
        peer.gate.pieces[peer.index] |= @as(u8, 1) << @intCast(index);
        var response: [16397]u8 = undefined;
        std.mem.writeInt(u32, response[0..4], length + 9, .big);
        response[4] = 7;
        @memcpy(response[5..13], payload[1..9]);
        @memcpy(response[13..][0..length], peer.data.data[offset..][0..length]);
        try connection.write_all(response[0 .. 13 + length]);
    }
    return error.FrameBudgetExhausted;
}

fn expect_closed(connection: network.Connection) !void {
    var byte: [1]u8 = undefined;
    try std.testing.expectError(error.EndOfStream, connection.read_exact(&byte));
}

fn tracker(
    socket: *Io.net.Socket,
    peers: [2]Io.net.IpAddress,
    data: *const fixture.Fixture,
) !void {
    const io = testing_io;
    const timeout = network.deadline(io, 5000);
    var packet: [128]u8 = undefined;
    const connect = try socket.receiveTimeout(io, &packet, timeout);
    try std.testing.expectEqual(@as(usize, 16), connect.data.len);
    try std.testing.expectEqual(@as(u64, 0x41727101980), std.mem.readInt(u64, packet[0..8], .big));
    var response: [128]u8 = @splat(0);
    @memcpy(response[4..8], packet[12..16]);
    std.mem.writeInt(u64, response[8..16], 123, .big);
    try socket.sendTimeout(io, &connect.from, response[0..16], timeout);
    const announce = try socket.receiveTimeout(io, &packet, timeout);
    try std.testing.expectEqual(@as(usize, 98), announce.data.len);
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, packet[8..12], .big));
    try std.testing.expectEqualSlices(u8, &data.info_hash, packet[16..36]);
    std.mem.writeInt(u32, response[0..4], 1, .big);
    @memcpy(response[4..8], packet[12..16]);
    std.mem.writeInt(u32, response[8..12], 1800, .big);
    std.mem.writeInt(u32, response[16..20], 2, .big);
    var size: usize = 20;
    for (peers) |peer| size += compact(peer, response[size..]).len;
    try socket.sendTimeout(io, &announce.from, response[0..size], timeout);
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

fn loopback(ipv6: bool) Io.net.IpAddress {
    if (ipv6) return .{ .ip6 = .loopback(0) };
    return .{ .ip4 = .loopback(0) };
}

fn run(options: Options) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    if (options.mode == .private) try private_metainfo(&test_context);
    const address = loopback(options.ipv6);
    var first = address.listen(io, .{ .kernel_backlog = 1 }) catch |err| {
        if (options.ipv6) return error.SkipZigTest;
        return err;
    };
    defer first.deinit(io);
    var second = try address.listen(io, .{ .kernel_backlog = 1 });
    defer second.deinit(io);
    var socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var gate: Gate = .{};
    var first_task = try io.concurrent(exchange, .{Peer{
        .listener = &first,
        .other = second.socket.address,
        .data = &test_context.data,
        .gate = &gate,
        .index = 0,
        .mode = options.mode,
    }});
    defer _ = first_task.cancel(io) catch {};
    var second_task = try io.concurrent(exchange, .{Peer{
        .listener = &second,
        .other = first.socket.address,
        .data = &test_context.data,
        .gate = &gate,
        .index = 1,
        .mode = options.mode,
    }});
    defer _ = second_task.cancel(io) catch {};
    var tracker_task = try io.concurrent(tracker, .{
        &socket, .{ first.socket.address, second.socket.address }, &test_context.data,
    });
    defer _ = tracker_task.cancel(io) catch {};
    var address_buffer: [64]u8 = undefined;
    const tracker_address = try std.fmt.bufPrint(&address_buffer, "{f}", .{socket.address});
    try context.expect_result(try test_context.invoke(&.{
        "get", "data.torrent", tracker_address, "download", "4000",
    }), null);
    try first_task.await(io);
    try second_task.await(io);
    try tracker_task.await(io);
    try test_context.expect_file("download", &test_context.data.data);
    try std.testing.expectEqual(@as(u8, 3), gate.pieces[0] | gate.pieces[1]);
    for (gate.sent) |sent| {
        try std.testing.expectEqual(@as(u8, if (options.mode == .exchange) 1 else 0), sent);
    }
}

test "integration outgoing PEX: IPv4 peers receive actual connected endpoints on remote IDs" {
    try run(.{});
}

test "integration outgoing PEX: IPv6 peers receive compact addresses and truthful flags" {
    try run(.{ .ipv6 = true });
}

test "integration outgoing PEX: bad-hash handshake is never published" {
    try run(.{ .mode = .bad_hash });
}

test "integration outgoing PEX: pending classic handshake is never published" {
    try run(.{ .mode = .stalled });
}

test "integration outgoing PEX: disabled remote mapping suppresses publication" {
    try run(.{ .mode = .disabled });
}

test "integration outgoing PEX: private metadata never advertises peer exchange" {
    try run(.{ .mode = .private });
}
