const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const process = @import("process.zig");
const fixture = @import("fixture.zig");
const seed = @import("seed.zig");
const metadata = @import("metadata_peer.zig");

const Session = struct {
    test_context: context.Context,
    child: std.process.Child,
    address: Io.net.IpAddress,
    clients_opened: u8,

    fn start(self: *Session, limit: []const u8) !void {
        self.clients_opened = 0;
        try self.test_context.init();
        errdefer self.test_context.deinit();
        try self.test_context.write("source", &self.test_context.data.data);
        self.child = try self.test_context.spawn(&.{
            "seed", "data.torrent", "127.0.0.1:0", "source", "6000", limit,
        });
        errdefer self.child.kill(testing_io);
        var line: [128]u8 = undefined;
        self.address = try context.ready(&self.child, &line);
    }

    fn deinit(self: *Session) void {
        self.child.kill(testing_io);
        self.test_context.deinit();
    }

    fn finish(self: *Session, expected: ?[]const u8) !void {
        const result = try self.collect();
        try context.expect_result(result, expected);
        try self.test_context.expect_file("source", &self.test_context.data.data);
    }

    fn finish_reported(self: *Session) ![]const u8 {
        const result = try self.collect();
        try context.expect_result(result, null);
        return result.stderr;
    }

    fn collect(self: *Session) !process.Result {
        return process.finish(
            testing_io,
            &self.child,
            7000,
            &self.test_context.stdout,
            &self.test_context.stderr,
        );
    }
};

const Client = struct {
    connection: network.Connection,
    identity: [20]u8 = undefined,
    closed: bool = false,

    fn raw(session: *Session, extension_id: ?u8) !Client {
        const io = testing_io;
        const stream = try network.connect(io, session.address, 3000);
        errdefer stream.close(io);
        const connection = network.Connection{
            .io = io,
            .stream = stream,
            .timeout = network.deadline(io, 5000),
        };
        var hello: [68]u8 = @splat(0);
        @memcpy(hello[0..20], "\x13BitTorrent protocol");
        if (extension_id != null) hello[25] = 16;
        @memcpy(hello[28..48], &session.test_context.data.info_hash);
        @memset(hello[48..68], @as(u8, 'A') + session.clients_opened);
        session.clients_opened += 1;
        try connection.write_all(&hello);
        return .{ .connection = connection };
    }

    fn open(session: *Session, extension_id: ?u8) !Client {
        var result = try raw(session, extension_id);
        errdefer result.close();
        try result.finish_handshake(session, extension_id);
        return result;
    }

    fn finish_handshake(self: *Client, session: *Session, extension_id: ?u8) !void {
        var hello: [68]u8 = undefined;
        try self.connection.read_exact(&hello);
        try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
        try std.testing.expectEqualSlices(u8, &session.test_context.data.info_hash, hello[28..48]);
        self.identity = hello[48..68].*;
        var buffer: [32770]u8 = undefined;
        if (extension_id) |id| {
            try std.testing.expect(hello[25] & 16 != 0);
            var expected: [128]u8 = undefined;
            const response = try std.fmt.bufPrint(
                &expected,
                "\x14\x00d1:md12:ut_holepunchi4e11:ut_metadatai1e6:ut_pexi2ee" ++
                    "13:metadata_sizei{d}e11:upload_onlyi1ee",
                .{session.test_context.data.info_len},
            );
            try std.testing.expectEqualStrings(response, try self.connection.read_frame(&buffer));
            var payload: [128]u8 = undefined;
            try metadata.send(self.connection, try std.fmt.bufPrint(
                &payload,
                "\x14\x00d1:md11:ut_metadatai{d}eee",
                .{id},
            ));
        }
        try std.testing.expectEqualStrings("\x05\xc0", try self.connection.read_frame(&buffer));
        try self.connection.write_all("\x00\x00\x00\x01\x02");
        try std.testing.expectEqualStrings("\x01", try self.connection.read_frame(&buffer));
    }

    fn close(self: *Client) void {
        if (!self.closed) self.connection.stream.close(testing_io);
        self.closed = true;
    }

    fn request_metadata(self: Client, session: *Session, id: u8, rejected: bool) !void {
        try metadata.send(self.connection, "\x14\x01d8:msg_typei0e5:piecei0ee");
        var buffer: [32770]u8 = undefined;
        const response = try self.connection.read_frame(&buffer);
        try std.testing.expectEqual(@as(u8, 20), response[0]);
        try std.testing.expectEqual(id, response[1]);
        if (rejected) {
            try std.testing.expectEqualStrings("d8:msg_typei2e5:piecei0ee", response[2..]);
            return;
        }
        var header: [128]u8 = undefined;
        const expected = try std.fmt.bufPrint(
            &header,
            "d8:msg_typei1e5:piecei0e10:total_sizei{d}ee",
            .{session.test_context.data.info_len},
        );
        try std.testing.expect(std.mem.startsWith(u8, response[2..], expected));
        try std.testing.expectEqualSlices(
            u8,
            session.test_context.data.info[0..session.test_context.data.info_len],
            response[2 + expected.len ..],
        );
    }
};

fn expect_block(connection: network.Connection, data: *const fixture.Fixture, block: [3]u32) !void {
    var buffer: [16397]u8 = undefined;
    const response = try connection.read_frame(&buffer);
    const request = seed.request(block[0], block[1], block[2]);
    try std.testing.expectEqual(@as(usize, 9) + block[2], response.len);
    try std.testing.expectEqual(@as(u8, 7), response[0]);
    try std.testing.expectEqualSlices(u8, request[5..13], response[1..9]);
    const offset = block[0] * fixture.piece_len + block[1];
    try std.testing.expectEqualSlices(u8, data.data[offset..][0..block[2]], response[9..]);
}

test "integration seed concurrency: metadata IDs quotas and data remain peer-local" {
    var session: Session = undefined;
    try session.start("2");
    defer session.deinit();
    var first = try Client.open(&session, 7);
    defer first.close();
    var second = try Client.open(&session, 9);
    defer second.close();
    try std.testing.expectEqualSlices(u8, &first.identity, &second.identity);
    for (0..4) |_| try first.request_metadata(&session, 7, false);
    try first.request_metadata(&session, 7, true);
    try second.request_metadata(&session, 9, false);
    const first_block = [3]u32{ 0, 3, 16384 };
    const second_block = [3]u32{ 1, 7216, 17 };
    try first.connection.write_all(&seed.request(first_block[0], first_block[1], first_block[2]));
    const second_request = seed.request(second_block[0], second_block[1], second_block[2]);
    try second.connection.write_all(&second_request);
    try expect_block(second.connection, &session.test_context.data, second_block);
    try expect_block(first.connection, &session.test_context.data, first_block);
    first.close();
    second.close();
    try session.finish(null);
}

test "integration seed concurrency: third peer waits for a reusable bounded slot" {
    var session: Session = undefined;
    try session.start("3");
    defer session.deinit();
    var first = try Client.open(&session, null);
    defer first.close();
    var second = try Client.open(&session, null);
    defer second.close();
    var third = try Client.raw(&session, null);
    defer third.close();
    var byte: [1]u8 = undefined;
    var probe = third.connection;
    probe.timeout = network.deadline(testing_io, 100);
    try std.testing.expectError(error.Timeout, probe.read_exact(&byte));
    const second_block = [3]u32{ 0, 8191, 97 };
    try second.connection.write_all(&seed.request(0, 8191, 97));
    try expect_block(second.connection, &session.test_context.data, second_block);
    first.close();
    try third.finish_handshake(&session, null);
    const third_block = [3]u32{ 1, 0, 7233 };
    try third.connection.write_all(&seed.request(1, 0, 7233));
    try expect_block(third.connection, &session.test_context.data, third_block);
    second.close();
    third.close();
    try session.finish(null);
}

const Transfer = struct {
    connection: network.Connection,
    data: *const fixture.Fixture,
    gate: *Io.Event,
    index: u1,

    fn run(self: Transfer) !void {
        try self.gate.waitTimeout(testing_io, network.deadline(testing_io, 4000));
        for (0..8) |batch| {
            var requests: [4][3]u32 = undefined;
            for (&requests, 0..) |*request, offset| {
                const index: u32 = @intCast((batch + self.index) % 2);
                const length: u32 = 1024 + @as(u32, @intCast(offset)) * 17;
                const offset_bytes = batch * 113 + offset * 71 + @as(usize, self.index) * 29;
                const begin: u32 = @intCast(offset_bytes % 6000);
                request.* = .{ index, begin, length };
                try self.connection.write_all(&seed.request(index, begin, length));
            }
            for (requests) |request| try expect_block(self.connection, self.data, request);
        }
    }
};

test "integration seed concurrency: overlapping pipelined uploads keep independent caches" {
    const io = testing_io;
    var session: Session = undefined;
    try session.start("2");
    defer session.deinit();
    var first = try Client.open(&session, null);
    defer first.close();
    var second = try Client.open(&session, null);
    defer second.close();
    var gate: Io.Event = .unset;
    var first_worker = try io.concurrent(Transfer.run, .{Transfer{
        .connection = first.connection,
        .data = &session.test_context.data,
        .gate = &gate,
        .index = 0,
    }});
    defer _ = first_worker.cancel(io) catch {};
    var second_worker = try io.concurrent(Transfer.run, .{Transfer{
        .connection = second.connection,
        .data = &session.test_context.data,
        .gate = &gate,
        .index = 1,
    }});
    defer _ = second_worker.cancel(io) catch {};
    gate.set(io);
    try first_worker.await(io);
    try second_worker.await(io);
    first.close();
    second.close();
    try session.finish(null);
}

test "integration seed concurrency: a peer that resets is reported and the next one is served" {
    var session: Session = undefined;
    try session.start("2");
    defer session.deinit();
    var first = try Client.open(&session, null);
    defer first.close();
    for (0..first_unread_requests) |_| {
        try first.connection.write_all(&seed.request(0, 0, 16384));
    }
    var byte: [1]u8 = undefined;
    try first.connection.read_exact(&byte);
    first.close();
    var second = try Client.open(&session, null);
    defer second.close();
    const block = [3]u32{ 1, 0, 17 };
    try second.connection.write_all(&seed.request(1, 0, 17));
    try expect_block(second.connection, &session.test_context.data, block);
    second.close();
    const stderr = try session.finish_reported();
    try std.testing.expect(std.mem.startsWith(u8, stderr, "peer 127.0.0.1:"));
    try std.testing.expect(std.mem.indexOf(u8, stderr, " left: ") != null);
}

const first_unread_requests = 64;

test "integration seed concurrency: a peer that resets fails a seed limited to one connection" {
    var session: Session = undefined;
    try session.start("1");
    defer session.deinit();
    var first = try Client.open(&session, null);
    defer first.close();
    for (0..first_unread_requests) |_| {
        try first.connection.write_all(&seed.request(0, 0, 16384));
    }
    var byte: [1]u8 = undefined;
    try first.connection.read_exact(&byte);
    first.close();
    try session.finish("error: ");
}

test "integration seed concurrency: successful peer cannot mask fatal source corruption" {
    var session: Session = undefined;
    try session.start("2");
    defer session.deinit();
    var first = try Client.open(&session, null);
    defer first.close();
    var second = try Client.open(&session, null);
    defer second.close();
    const second_block = [3]u32{ 1, 0, 17 };
    try second.connection.write_all(&seed.request(1, 0, 17));
    try expect_block(second.connection, &session.test_context.data, second_block);
    second.close();
    session.test_context.data.data[0] ^= 1;
    try session.test_context.write("source", &session.test_context.data.data);
    try first.connection.write_all(&seed.request(0, 0, 17));
    var byte: [1]u8 = undefined;
    if (first.connection.read_exact(&byte)) |_| {
        return error.UnverifiedSourceDataServed;
    } else |err| switch (err) {
        error.EndOfStream, error.ConnectionResetByPeer, error.SocketUnconnected => {},
        else => return err,
    }
    first.close();
    try session.finish("HashMismatch");
}
