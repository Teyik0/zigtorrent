const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");

const block_bytes = 16384;
const data_bytes = block_bytes * 10 + 7;
const blocks_max = 11;
const requests_max = 8;
const complete_mask: u16 = (1 << blocks_max) - 1;
const queue_limit_handshake = "\x00\x00\x00\x12\x14\x00d1:mde4:reqqi8ee";
const Mode = enum { reverse, choke, corrupt };
const Command = enum { fetch, get };

const Fixture = struct {
    data: [data_bytes]u8,
    info: [160]u8,
    info_len: usize,
    info_hash: [20]u8,
    torrent: [256]u8,
    torrent_len: usize,

    fn init() !Fixture {
        var result: Fixture = undefined;
        for (&result.data, 0..) |*byte, index| byte.* = @intCast((index * 7 + 3) % 251);
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(&result.data, &hash, .{});
        var info: Io.Writer = .fixed(&result.info);
        try info.print("d6:lengthi{d}e4:name4:data12:piece lengthi{d}e6:pieces20:", .{
            data_bytes, data_bytes,
        });
        try info.writeAll(&hash);
        try info.writeAll("e");
        result.info_len = info.end;
        std.crypto.hash.Sha1.hash(result.info[0..result.info_len], &result.info_hash, .{});
        var torrent: Io.Writer = .fixed(&result.torrent);
        try torrent.writeAll("d8:announce1:x4:info");
        try torrent.writeAll(result.info[0..result.info_len]);
        try torrent.writeAll("e");
        result.torrent_len = torrent.end;
        return result;
    }
};

const Request = struct {
    begin: u32,
    length: u32,

    fn bit(self: Request) u16 {
        return @as(u16, 1) << @intCast(self.begin / block_bytes);
    }
};

const Observations = struct {
    request_count: u32 = 0,
    window_peak: usize = 0,
    replacement_mask: u16 = 0,
    identity: [20]u8 = undefined,
    ready: Io.Event = .unset,
};

const Peer = struct {
    io: Io,
    server: *Io.net.Server,
    data: *const Fixture,
    observed: *Observations,
    mode: Mode,
    require_identity: bool,
    limits_queue: bool,

    fn serve(self: Peer) !void {
        try network.bounded(self.io, exchange, .{self}, 7000);
    }

    fn exchange(self: Peer) !void {
        const stream = try self.server.accept(self.io);
        defer stream.close(self.io);
        const connection = network.Connection{
            .io = self.io,
            .stream = stream,
            .timeout = network.deadline(self.io, 5000),
        };
        try self.handshake(connection);
        var initial: [requests_max]Request = undefined;
        const mask = try self.collect(connection, &initial, 0);
        try self.expect_full(connection);
        if (self.mode == .choke) {
            try self.choke(connection, &initial, mask);
        } else {
            try self.reply_reverse(connection, &initial, true);
            try self.tail(connection, mask, 3);
        }
    }

    fn handshake(self: Peer, connection: network.Connection) !void {
        var hello: [68]u8 = undefined;
        try connection.read_exact(&hello);
        try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
        try std.testing.expectEqualSlices(u8, &self.data.info_hash, hello[28..48]);
        if (self.require_identity) {
            try self.observed.ready.waitTimeout(self.io, connection.timeout);
            try std.testing.expectEqualSlices(u8, &self.observed.identity, hello[48..68]);
        }
        @memset(hello[20..28], 0);
        if (self.limits_queue) hello[25] = 0x10;
        @memset(hello[48..68], 'P');
        try connection.write_all(&hello);
        if (self.limits_queue) try connection.write_all(queue_limit_handshake);
        try connection.write_all("\x00\x00\x00\x02\x05\x80\x00\x00\x00\x01\x01");
    }

    fn collect(self: Peer, connection: network.Connection, output: []Request, exclude: u16) !u16 {
        var count: usize = 0;
        var mask: u16 = 0;
        var bytes: [1024]u8 = undefined;
        for (0..128) |_| {
            const payload = try connection.read_frame(&bytes);
            if (payload.len == 0 or payload[0] != 6) continue;
            const request = try parse_request(payload);
            try std.testing.expect((request.bit() & (mask | exclude)) == 0);
            output[count] = request;
            mask |= request.bit();
            count += 1;
            self.observed.request_count += 1;
            if (count == output.len) {
                self.observed.window_peak = @max(self.observed.window_peak, count);
                return mask;
            }
        }
        return error.FrameBudgetExhausted;
    }

    fn expect_full(self: Peer, connection: network.Connection) !void {
        var bytes: [32]u8 = undefined;
        const bounded = network.Connection{
            .io = self.io,
            .stream = connection.stream,
            .timeout = network.deadline(self.io, 50),
        };
        if (bounded.read_frame(&bytes)) |_| return error.PipelineExceeded else |err| {
            try std.testing.expectEqual(error.Timeout, err);
        }
    }

    fn send_piece(
        self: Peer,
        connection: network.Connection,
        request: Request,
        corrupt: bool,
    ) !void {
        var bytes: [block_bytes + 13]u8 = undefined;
        std.mem.writeInt(u32, bytes[0..4], request.length + 9, .big);
        bytes[4] = 7;
        std.mem.writeInt(u32, bytes[5..9], 0, .big);
        std.mem.writeInt(u32, bytes[9..13], request.begin, .big);
        @memcpy(bytes[13..][0..request.length], self.data.data[request.begin..][0..request.length]);
        if (corrupt) bytes[13] ^= 1;
        try connection.write_all(bytes[0 .. request.length + 13]);
    }

    fn reply_reverse(
        self: Peer,
        connection: network.Connection,
        requests: []const Request,
        duplicate: bool,
    ) !void {
        var remaining = requests.len;
        while (remaining != 0) {
            remaining -= 1;
            const request = requests[remaining];
            const corrupt = self.mode == .corrupt and request.begin == block_bytes * 10;
            try self.send_piece(connection, request, corrupt);
            if (duplicate and remaining + 1 == requests.len) {
                try self.send_piece(connection, request, true);
            }
        }
    }

    fn tail(self: Peer, connection: network.Connection, exclude: u16, count: usize) !void {
        var requests: [3]Request = undefined;
        const mask = try self.collect(connection, requests[0..count], exclude);
        try std.testing.expectEqual(complete_mask, mask | exclude);
        try self.reply_reverse(connection, requests[0..count], false);
    }

    fn choke(
        self: Peer,
        connection: network.Connection,
        initial: []const Request,
        initial_mask: u16,
    ) !void {
        const received = initial[initial.len - 1];
        try self.send_piece(connection, received, false);
        var refill: [1]Request = undefined;
        _ = try self.collect(connection, &refill, initial_mask);
        try self.expect_full(connection);
        try connection.write_all("\x00\x00\x00\x01\x00");
        try self.send_piece(connection, initial[0], true);
        try connection.write_all("\x00\x00\x00\x01\x01");
        var replacement: [requests_max]Request = undefined;
        const mask = try self.collect(connection, &replacement, received.bit());
        self.observed.replacement_mask = mask;
        try self.expect_full(connection);
        try self.reply_reverse(connection, &replacement, false);
        try self.tail(connection, mask | received.bit(), 2);
    }
};

fn parse_request(payload: []const u8) !Request {
    if (payload.len != 13 or payload[0] != 6) return error.InvalidRequest;
    if (std.mem.readInt(u32, payload[1..5], .big) != 0) return error.InvalidPiece;
    const begin = std.mem.readInt(u32, payload[5..9], .big);
    const length = std.mem.readInt(u32, payload[9..13], .big);
    if (begin % block_bytes != 0 or begin >= data_bytes or
        length != @min(block_bytes, data_bytes - begin)) return error.InvalidBlock;
    return .{ .begin = begin, .length = length };
}

fn tracker(io: Io, socket: *Io.net.Socket, peer: Peer) anyerror!void {
    const timeout = network.deadline(io, 5000);
    var bytes: [128]u8 = undefined;
    const hello = try socket.receiveTimeout(io, &bytes, timeout);
    try std.testing.expectEqual(@as(usize, 16), hello.data.len);
    try std.testing.expectEqual(@as(u64, 0x41727101980), std.mem.readInt(u64, bytes[0..8], .big));
    var response: [26]u8 = @splat(0);
    @memcpy(response[4..8], bytes[12..16]);
    std.mem.writeInt(u64, response[8..16], 123, .big);
    try socket.sendTimeout(io, &hello.from, response[0..16], timeout);
    const announce = try socket.receiveTimeout(io, &bytes, timeout);
    try std.testing.expectEqual(@as(usize, 98), announce.data.len);
    try std.testing.expectEqualSlices(u8, &peer.data.info_hash, bytes[16..36]);
    peer.observed.identity = bytes[36..56].*;
    peer.observed.ready.set(io);
    std.mem.writeInt(u32, response[0..4], 1, .big);
    @memcpy(response[4..8], bytes[12..16]);
    std.mem.writeInt(u32, response[8..12], 1800, .big);
    @memcpy(response[20..24], &[_]u8{ 127, 0, 0, 1 });
    std.mem.writeInt(u16, response[24..26], peer.server.socket.address.getPort(), .big);
    try socket.sendTimeout(io, &announce.from, &response, timeout);
}

fn expect_unverified(test_context: *context.Context, written_bytes_max: u64) !void {
    const io = testing_io;
    const file = try test_context.directory.dir.openFile(io, "download", .{});
    defer file.close(io);
    try std.testing.expect((try file.stat(io)).size <= written_bytes_max);
}

fn compare_output(test_context: *context.Context, data: *const Fixture) !void {
    const io = testing_io;
    const file = try test_context.directory.dir.openFile(io, "download", .{});
    defer file.close(io);
    try std.testing.expectEqual(@as(u64, data_bytes), (try file.stat(io)).size);
    var bytes: [4096]u8 = undefined;
    var offset: usize = 0;
    while (offset < data_bytes) {
        const length = @min(bytes.len, data_bytes - offset);
        const actual = try file.readPositionalAll(io, bytes[0..length], offset);
        try std.testing.expectEqual(length, actual);
        try std.testing.expectEqualSlices(u8, data.data[offset..][0..length], bytes[0..length]);
        offset += length;
    }
}

fn scenario(command: Command, mode: Mode) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const data = try Fixture.init();
    try test_context.write("data.torrent", data.torrent[0..data.torrent_len]);
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try local.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    var observed: Observations = .{};
    const peer = Peer{
        .io = io,
        .server = &server,
        .data = &data,
        .observed = &observed,
        .mode = mode,
        .require_identity = command == .get,
        .limits_queue = command == .get,
    };
    var worker = try io.concurrent(Peer.serve, .{peer});
    defer _ = worker.cancel(io) catch {};
    var udp = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer udp.close(io);
    var tracker_worker: ?Io.Future(anyerror!void) = null;
    defer if (tracker_worker) |*future| {
        _ = future.cancel(io) catch {};
    };
    const endpoint = if (command == .get) udp.address else server.socket.address;
    if (command == .get) tracker_worker = try io.concurrent(tracker, .{ io, &udp, peer });
    var address: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&address, "{f}", .{endpoint});
    const result = try test_context.invoke(&.{
        @tagName(command), "data.torrent", text, "download", "8000",
    });
    try worker.await(io);
    if (tracker_worker) |*future| try future.await(io);
    try context.expect_result(result, if (mode == .corrupt) "HashMismatch" else null);
    if (mode == .corrupt) {
        try expect_unverified(&test_context, if (command == .get) data_bytes else 0);
    } else try compare_output(&test_context, &data);
    try std.testing.expectEqual(@as(usize, requests_max), observed.window_peak);
    try std.testing.expectEqual(@as(u32, if (mode == .choke) 19 else 11), observed.request_count);
    if (mode == .choke) {
        try std.testing.expectEqual(@as(u32, 8), @popCount(observed.replacement_mask));
    }
}

test "integration pipeline: fetch waits for eight requests and accepts reversed duplicates" {
    try scenario(.fetch, .reverse);
}

test "integration pipeline: tracker download pipelines and verifies the short last block" {
    try scenario(.get, .reverse);
}

test "integration pipeline: fetch choke drops pending requests but preserves received data" {
    try scenario(.fetch, .choke);
}

test "integration pipeline: tracker download resumes a choked window without stale blocks" {
    try scenario(.get, .choke);
}

test "integration pipeline: corrupt fetch never writes an unverified piece" {
    try scenario(.fetch, .corrupt);
}

test "integration pipeline: corrupt tracker piece never reports successful completion" {
    try scenario(.get, .corrupt);
}
