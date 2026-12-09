const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const process = @import("process.zig");
const fixture = @import("fixture.zig");
const seed = @import("seed.zig");

const connection_id: u64 = 0x2143658701234567;
const url_data = "/a?b=c";
const payload_bytes: u32 = 23;
const Reply = enum { success, rejected, dropped };

const Tracker = struct {
    socket: Io.net.Socket,
    source: ?Io.net.IpAddress = null,
    identity: [20]u8 = undefined,
    key: ?u32 = null,
    transaction: ?u32 = null,
    peer_port: u16 = 0,
    info_hash: [20]u8,

    fn init(ipv6: bool, info_hash: [20]u8) !Tracker {
        const address: Io.net.IpAddress = if (ipv6)
            .{ .ip6 = .loopback(0) }
        else
            .{ .ip4 = .loopback(0) };
        return .{
            .socket = address.bind(testing_io, .{
                .mode = .dgram,
                .protocol = .udp,
            }) catch |err| {
                if (ipv6) return error.SkipZigTest;
                return err;
            },
            .info_hash = info_hash,
        };
    }

    fn connect(self: *Tracker) !void {
        const io = testing_io;
        var bytes: [256]u8 = undefined;
        const packet = try self.socket.receiveTimeout(io, &bytes, network.deadline(io, 5000));
        try std.testing.expect(!packet.flags.trunc);
        try std.testing.expectEqual(@as(usize, 16), packet.data.len);
        try std.testing.expectEqual(@as(u64, 0x41727101980), get(u64, &bytes, 0));
        try std.testing.expectEqual(@as(u32, 0), get(u32, &bytes, 8));
        if (self.source) |source| try std.testing.expect(packet.from.eql(&source));
        self.source = packet.from;
        const transaction = get(u32, &bytes, 12);
        if (self.transaction) |previous| try std.testing.expect(transaction != previous);
        self.transaction = transaction;
        var response: [16]u8 = @splat(0);
        @memcpy(response[4..8], bytes[12..16]);
        std.mem.writeInt(u64, response[8..16], connection_id, .big);
        try self.socket.sendTimeout(io, &packet.from, &response, network.deadline(io, 1000));
    }

    fn announce(self: *Tracker, event: u32) !u64 {
        return self.respond(event, false);
    }

    fn respond(self: *Tracker, event: u32, rejected: bool) !u64 {
        return self.receive(event, if (rejected) .rejected else .success);
    }

    fn receive(self: *Tracker, event: u32, reply: Reply) !u64 {
        const io = testing_io;
        var bytes: [256]u8 = undefined;
        const packet = try self.socket.receiveTimeout(io, &bytes, network.deadline(io, 5000));
        try std.testing.expect(!packet.flags.trunc);
        try std.testing.expectEqual(@as(usize, 107), packet.data.len);
        try std.testing.expect(packet.from.eql(&(self.source orelse return error.MissingSource)));
        try std.testing.expectEqual(connection_id, get(u64, &bytes, 0));
        try std.testing.expectEqual(@as(u32, 1), get(u32, &bytes, 8));
        const transaction = get(u32, &bytes, 12);
        try std.testing.expect(transaction != self.transaction);
        self.transaction = transaction;
        try std.testing.expectEqualSlices(u8, &self.info_hash, bytes[16..36]);
        if (event == 2) self.identity = bytes[36..56].*;
        try std.testing.expectEqualSlices(u8, &self.identity, bytes[36..56]);
        try std.testing.expectEqual(@as(u64, 0), get(u64, &bytes, 56));
        try std.testing.expectEqual(@as(u64, 0), get(u64, &bytes, 64));
        try std.testing.expectEqual(event, get(u32, &bytes, 80));
        try std.testing.expectEqual(@as(u32, 0), get(u32, &bytes, 84));
        const key = get(u32, &bytes, 88);
        if (self.key) |previous| try std.testing.expectEqual(previous, key);
        self.key = key;
        try std.testing.expectEqual(@as(i32, 0), get(i32, &bytes, 92));
        try std.testing.expectEqual(self.peer_port, get(u16, &bytes, 96));
        try std.testing.expectEqualSlices(u8, "\x02\x06/a?b=c\x00", packet.data[98..]);
        const uploaded = get(u64, &bytes, 72);
        if (reply == .dropped) return uploaded;
        var response: [20]u8 = @splat(0);
        std.mem.writeInt(u32, response[0..4], if (reply == .rejected) 3 else 1, .big);
        @memcpy(response[4..8], bytes[12..16]);
        std.mem.writeInt(u32, response[8..12], 1, .big);
        if (reply == .rejected) @memcpy(response[8..20], "denied-start");
        try self.socket.sendTimeout(io, &packet.from, &response, network.deadline(io, 1000));
        return uploaded;
    }
};

fn get(comptime T: type, bytes: []const u8, offset: usize) T {
    return std.mem.readInt(T, bytes[offset..][0..@sizeOf(T)], .big);
}

fn write_torrent(test_context: *context.Context, tracker_address: Io.net.IpAddress) !void {
    var url_buffer: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "udp://{f}{s}", .{ tracker_address, url_data });
    var bytes: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.print("d8:announce{d}:{s}4:info", .{ url.len, url });
    try writer.writeAll(test_context.data.info[0..test_context.data.info_len]);
    try writer.writeAll("e");
    try test_context.write("data.torrent", writer.buffered());
    try test_context.write("source", &test_context.data.data);
}

fn connect_peer(
    address: Io.net.IpAddress,
    data: *const fixture.Fixture,
    identity: [20]u8,
) !network.Connection {
    const io = testing_io;
    const stream = try network.connect(io, address, 3000);
    errdefer stream.close(io);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 5000),
    };
    var hello: [68]u8 = @splat(0);
    @memcpy(hello[0..20], "\x13BitTorrent protocol");
    @memcpy(hello[28..48], &data.info_hash);
    @memcpy(hello[48..68], "-ZGTEST-123456789012");
    try connection.write_all(&hello);
    try connection.read_exact(&hello);
    try std.testing.expectEqualSlices(u8, &data.info_hash, hello[28..48]);
    try std.testing.expectEqualSlices(u8, &identity, hello[48..68]);
    var frame: [64]u8 = undefined;
    try std.testing.expectEqualStrings("\x05\xc0", try connection.read_frame(&frame));
    try connection.write_all("\x00\x00\x00\x01\x02");
    try std.testing.expectEqualStrings("\x01", try connection.read_frame(&frame));
    return connection;
}

fn download_payload(connection: network.Connection, data: *const fixture.Fixture) !void {
    try connection.write_all(&seed.request(0, 7, payload_bytes));
    var bytes: [64]u8 = undefined;
    const frame = try connection.read_frame(&bytes);
    try std.testing.expectEqual(@as(usize, 9 + payload_bytes), frame.len);
    try std.testing.expectEqual(@as(u8, 7), frame[0]);
    try std.testing.expectEqual(@as(u32, 0), get(u32, frame, 1));
    try std.testing.expectEqual(@as(u32, 7), get(u32, frame, 5));
    try std.testing.expectEqualSlices(u8, data.data[7..][0..payload_bytes], frame[9..]);
}

fn periodic_upload(tracker: *Tracker) !void {
    for (0..3) |_| {
        const uploaded = try tracker.announce(0);
        if (uploaded == payload_bytes) return;
        try std.testing.expectEqual(@as(u64, 0), uploaded);
    }
    return error.UploadCounterNotObserved;
}

fn lifecycle(ipv6: bool) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var tracker = try Tracker.init(ipv6, test_context.data.info_hash);
    defer tracker.socket.close(io);
    try write_torrent(&test_context, tracker.socket.address);
    const listen = if (ipv6) "[::1]:0" else "127.0.0.1:0";
    var child = try test_context.spawn(&.{
        "seed-trackers", "data.torrent", listen, "source", "8000", "1", "1",
    });
    defer child.kill(io);
    var line: [128]u8 = undefined;
    const address = try context.ready(&child, &line);
    tracker.peer_port = address.getPort();
    try tracker.connect();
    try std.testing.expectEqual(@as(u64, 0), try tracker.announce(2));
    {
        const connection = try connect_peer(address, &test_context.data, tracker.identity);
        defer connection.stream.close(io);
        try download_payload(connection, &test_context.data);
        try periodic_upload(&tracker);
    }
    try std.testing.expectEqual(@as(u64, payload_bytes), try tracker.announce(3));
    const result = try process.finish(io, &child, 5000, &test_context.stdout, &test_context.stderr);
    try context.expect_result(result, null);
    try test_context.expect_file("source", &test_context.data.data);
}

test "integration seed tracker: started periodic uploaded counters stopped and stable UDP session" {
    try lifecycle(false);
}

test "integration seed tracker: IPv6 listener and tracker preserve identity and session" {
    try lifecycle(true);
}

const IdleFloor = enum { one_second, default };

fn idle_timeout(floor: IdleFloor) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var tracker = try Tracker.init(false, test_context.data.info_hash);
    defer tracker.socket.close(io);
    try write_torrent(&test_context, tracker.socket.address);
    const base_args = [_][]const u8{
        "seed-trackers", "data.torrent", "127.0.0.1:0", "source", "1800", "1",
    };
    var child = try test_context.spawn(switch (floor) {
        .one_second => &(base_args ++ [_][]const u8{"1"}),
        .default => &base_args,
    });
    defer child.kill(io);
    var line: [128]u8 = undefined;
    tracker.peer_port = (try context.ready(&child, &line)).getPort();
    try tracker.connect();
    try std.testing.expectEqual(@as(u64, 0), try tracker.announce(2));
    if (floor == .one_second) try std.testing.expectEqual(@as(u64, 0), try tracker.announce(0));
    try std.testing.expectEqual(@as(u64, 0), try tracker.announce(3));
    const result = try process.finish(io, &child, 5000, &test_context.stdout, &test_context.stderr);
    try context.expect_result(result, "Timeout");
    try test_context.expect_file("source", &test_context.data.data);
}

fn write_tiers(
    test_context: *context.Context,
    first: Io.net.IpAddress,
    second: Io.net.IpAddress,
) !void {
    var first_buffer: [128]u8 = undefined;
    var second_buffer: [128]u8 = undefined;
    const first_url = try std.fmt.bufPrint(&first_buffer, "udp://{f}{s}", .{ first, url_data });
    const second_url = try std.fmt.bufPrint(&second_buffer, "udp://{f}{s}", .{ second, url_data });
    var bytes: [768]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.print("d8:announce1:x13:announce-listll{d}:{s}el{d}:{s}ee4:info", .{
        first_url.len, first_url, second_url.len, second_url,
    });
    try writer.writeAll(test_context.data.info[0..test_context.data.info_len]);
    try writer.writeAll("e");
    try test_context.write("data.torrent", writer.buffered());
    try test_context.write("source", &test_context.data.data);
}

fn tier_fallback() !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var first = try Tracker.init(false, test_context.data.info_hash);
    defer first.socket.close(io);
    var second = try Tracker.init(false, test_context.data.info_hash);
    defer second.socket.close(io);
    try write_tiers(&test_context, first.socket.address, second.socket.address);
    var child = try test_context.spawn(&.{
        "seed-trackers", "data.torrent", "127.0.0.1:0", "source", "8000", "1",
    });
    defer child.kill(io);
    var line: [128]u8 = undefined;
    const address = try context.ready(&child, &line);
    first.peer_port = address.getPort();
    second.peer_port = address.getPort();
    try first.connect();
    try std.testing.expectEqual(@as(u64, 0), try first.respond(2, true));
    try second.connect();
    try std.testing.expectEqual(@as(u64, 0), try second.announce(2));
    try std.testing.expectEqualSlices(u8, &first.identity, &second.identity);
    try std.testing.expectEqual(first.key, second.key);
    {
        const connection = try connect_peer(address, &test_context.data, second.identity);
        defer connection.stream.close(io);
        try download_payload(connection, &test_context.data);
    }
    try std.testing.expectEqual(@as(u64, payload_bytes), try second.announce(3));
    const result = try process.finish(io, &child, 5000, &test_context.stdout, &test_context.stderr);
    try context.expect_result(result, null);
}

test "integration seed tracker: idle timeout still announces stopped before failure" {
    try idle_timeout(.one_second);
}

test "integration seed tracker: default interval floor suppresses a one second tracker interval" {
    try idle_timeout(.default);
}

test "integration seed tracker: rejection falls back across ordered tiers with stable identity" {
    try tier_fallback();
}

fn lost_started_response() !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var tracker = try Tracker.init(false, test_context.data.info_hash);
    defer tracker.socket.close(io);
    try write_torrent(&test_context, tracker.socket.address);
    var child = try test_context.spawn(&.{
        "seed-trackers", "data.torrent", "127.0.0.1:0", "source", "1000", "1",
    });
    defer child.kill(io);
    var line: [128]u8 = undefined;
    tracker.peer_port = (try context.ready(&child, &line)).getPort();
    try tracker.connect();
    try std.testing.expectEqual(@as(u64, 0), try tracker.receive(2, .dropped));
    try tracker.connect();
    try std.testing.expectEqual(@as(u64, 0), try tracker.announce(3));
    const result = try process.finish(io, &child, 2000, &test_context.stdout, &test_context.stderr);
    try context.expect_result(result, "Timeout");
    try test_context.expect_file("source", &test_context.data.data);
}

test "integration seed tracker: lost started response still stops the possibly registered seeder" {
    try lost_started_response();
}

test "integration seed tracker: unsupported schemes are visible in CLI diagnostics" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const url = "https://127.0.0.1/announce";
    var bytes: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.print("d8:announce{d}:{s}4:info", .{ url.len, url });
    try writer.writeAll(test_context.data.info[0..test_context.data.info_len]);
    try writer.writeAll("e");
    try test_context.write("data.torrent", writer.buffered());
    try test_context.write("source", &test_context.data.data);
    const result = try test_context.invoke(&.{
        "seed-trackers", "data.torrent", "127.0.0.1:0", "source", "500", "1",
    });
    try context.expect_result(result, "Timeout");
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "UnsupportedTrackerScheme") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "failures: 1") != null);
}
