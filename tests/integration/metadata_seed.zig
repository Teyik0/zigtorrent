const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const protocol = @import("metadata_peer.zig");
const seed = @import("seed.zig");
const process = @import("process.zig");

const Session = struct {
    context: context.Context,
    info_buffer: [22000]u8,
    info_len: usize,
    child: std.process.Child,
    address: Io.net.IpAddress,

    fn init(self: *Session, padded: bool, timeout: []const u8, limit: []const u8) !void {
        try self.context.init();
        errdefer self.context.deinit();
        const original = self.context.data.info[0..self.context.data.info_len];
        @memcpy(self.info_buffer[0..original.len], original);
        self.info_len = original.len;
        if (padded) {
            const suffix = "1:x20000:";
            @memcpy(self.info_buffer[original.len - 1 ..][0..suffix.len], suffix);
            const start = original.len - 1 + suffix.len;
            @memset(self.info_buffer[start..][0..20000], 0);
            self.info_buffer[start + 20000] = 'e';
            self.info_len = start + 20001;
        }
        var torrent: [23000]u8 = undefined;
        const prefix = "d8:announce1:x4:info";
        @memcpy(torrent[0..prefix.len], prefix);
        @memcpy(torrent[prefix.len..][0..self.info_len], self.info());
        torrent[prefix.len + self.info_len] = 'e';
        try self.context.write("data.torrent", torrent[0 .. prefix.len + self.info_len + 1]);
        try self.context.write("source", &self.context.data.data);
        self.child = try self.context.spawn(&.{
            "seed", "data.torrent", "127.0.0.1:0", "source", timeout, limit,
        });
        errdefer self.child.kill(testing_io);
        var line: [128]u8 = undefined;
        self.address = try context.ready(&self.child, &line);
    }

    fn info(self: *const Session) []const u8 {
        return self.info_buffer[0..self.info_len];
    }

    fn deinit(self: *Session) void {
        self.child.kill(testing_io);
        self.context.deinit();
    }

    fn finish(self: *Session, expected: ?[]const u8) !void {
        const result = try process.finish(
            testing_io,
            &self.child,
            5000,
            &self.context.stdout,
            &self.context.stderr,
        );
        try context.expect_result(result, expected);
        try self.context.expect_file("source", &self.context.data.data);
    }
};

const Client = struct {
    connection: network.Connection,
    identity: [20]u8,
};

fn connect(session: *Session, negotiate: bool) !Client {
    const io = testing_io;
    const stream = try network.connect(io, session.address, 3000);
    errdefer stream.close(io);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 4000),
    };
    var hello: [68]u8 = @splat(0);
    @memcpy(hello[0..20], "\x13BitTorrent protocol");
    hello[25] = 16;
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(session.info(), &digest, .{});
    @memcpy(hello[28..48], &digest);
    @memcpy(hello[48..68], "-ZGTEST-123456789012");
    try connection.write_all(&hello);
    try connection.read_exact(&hello);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
    try std.testing.expectEqualSlices(u8, &digest, hello[28..48]);
    try std.testing.expect(hello[25] & 16 != 0);
    var expected: [128]u8 = undefined;
    const handshake = try std.fmt.bufPrint(
        &expected,
        "\x14\x00d1:md12:ut_holepunchi4e11:ut_metadatai1e6:ut_pexi2ee" ++
            "13:metadata_sizei{d}e11:upload_onlyi1ee",
        .{session.info_len},
    );
    var buffer: [32770]u8 = undefined;
    try std.testing.expectEqualStrings(handshake, try connection.read_frame(&buffer));
    try std.testing.expectEqualStrings("\x05\xc0", try connection.read_frame(&buffer));
    if (negotiate) try protocol.send(connection, "\x14\x00d1:md11:ut_metadatai7eee");
    return .{ .connection = connection, .identity = hello[48..68].* };
}

fn request(connection: network.Connection, piece: u32, buffer: []u8) ![]u8 {
    var payload: [128]u8 = undefined;
    const request_bytes = try std.fmt.bufPrint(
        &payload,
        "\x14\x01d8:msg_typei0e5:piecei{d}ee",
        .{piece},
    );
    try protocol.send(connection, request_bytes);
    return connection.read_frame(buffer);
}

fn expect_metadata(session: *Session, connection: network.Connection, piece: u32, id: u8) !void {
    var buffer: [32770]u8 = undefined;
    const response = try request(connection, piece, &buffer);
    var header_buffer: [128]u8 = undefined;
    const header = try std.fmt.bufPrint(
        &header_buffer,
        "\x14{c}d8:msg_typei1e5:piecei{d}e10:total_sizei{d}ee",
        .{ id, piece, session.info_len },
    );
    try std.testing.expect(std.mem.startsWith(u8, response, header));
    const start = @as(usize, piece) * 16384;
    try std.testing.expectEqualSlices(
        u8,
        session.info()[start..@min(start + 16384, session.info_len)],
        response[header.len..],
    );
}

const Scenario = enum { exact, padded, mapping, rejects, quota, cache, unknown, no_mapping };

fn scenario(mode: Scenario) !void {
    var session: Session = undefined;
    try session.init(mode == .padded, "3000", "1");
    defer session.deinit();
    const client = try connect(&session, mode != .no_mapping);
    {
        defer client.connection.stream.close(testing_io);
        switch (mode) {
            .exact => try expect_metadata(&session, client.connection, 0, 7),
            .padded => for (0..2) |piece| {
                try expect_metadata(&session, client.connection, @intCast(piece), 7);
            },
            .mapping => {
                try expect_metadata(&session, client.connection, 0, 7);
                try protocol.send(client.connection, "\x14\x00d1:md11:ut_metadatai9eee");
                try expect_metadata(&session, client.connection, 0, 9);
            },
            .rejects => try rejects(client.connection),
            .quota => try quota(&session, client.connection),
            .cache => try cache(&session, client.connection),
            .unknown => {
                try protocol.send(client.connection, "\x14\x01d8:msg_typei99ee");
                try expect_metadata(&session, client.connection, 0, 7);
            },
            .no_mapping => {
                try protocol.send(client.connection, "\x14\x01d8:msg_typei0e5:piecei0ee");
                var byte: [1]u8 = undefined;
                try std.testing.expectError(error.EndOfStream, client.connection.read_exact(&byte));
            },
        }
    }
    try session.finish(if (mode == .no_mapping) "MetadataNotNegotiated" else null);
}

fn rejects(connection: network.Connection) !void {
    for ([_]u32{ 1, 4294967295 }) |piece| {
        var buffer: [32770]u8 = undefined;
        const response = try request(connection, piece, &buffer);
        var expected: [128]u8 = undefined;
        const text = try std.fmt.bufPrint(
            &expected,
            "\x14\x07d8:msg_typei2e5:piecei{d}ee",
            .{piece},
        );
        try std.testing.expectEqualStrings(text, response);
    }
}

fn unchoke(connection: network.Connection) !void {
    try protocol.send(connection, "\x02");
    var buffer: [32770]u8 = undefined;
    try std.testing.expectEqualStrings("\x01", try connection.read_frame(&buffer));
}

fn expect_data(session: *Session, connection: network.Connection) !void {
    try connection.write_all(&seed.request(0, 0, 17));
    var buffer: [32770]u8 = undefined;
    const response = try connection.read_frame(&buffer);
    try std.testing.expectEqualStrings("\x07\x00\x00\x00\x00\x00\x00\x00\x00", response[0..9]);
    try std.testing.expectEqualSlices(u8, session.context.data.data[0..17], response[9..]);
}

fn quota(session: *Session, connection: network.Connection) !void {
    for (0..4) |_| try expect_metadata(session, connection, 0, 7);
    var buffer: [32770]u8 = undefined;
    try std.testing.expectEqualStrings(
        "\x14\x07d8:msg_typei2e5:piecei0ee",
        try request(connection, 0, &buffer),
    );
    try unchoke(connection);
    try expect_data(session, connection);
}

fn cache(session: *Session, connection: network.Connection) !void {
    try unchoke(connection);
    try expect_data(session, connection);
    try expect_metadata(session, connection, 0, 7);
    try expect_data(session, connection);
}

test "integration metadata seed: test_exact_verified_info_bytes" {
    try scenario(.exact);
}

test "integration metadata seed: test_multiblock_metadata_and_short_last_block" {
    try scenario(.padded);
}

test "integration metadata seed: test_remote_mapping_updates_are_directional" {
    try scenario(.mapping);
}

test "integration metadata seed: test_out_of_range_requests_get_matching_rejects" {
    try scenario(.rejects);
}

test "integration metadata seed: test_metadata_repeat_quota_does_not_disable_data" {
    try scenario(.quota);
}

test "integration metadata seed: test_metadata_output_preserves_cached_piece_bytes" {
    try scenario(.cache);
}

test "integration metadata seed: test_unknown_metadata_kind_is_ignored" {
    try scenario(.unknown);
}

test "integration metadata seed: test_request_requires_remote_mapping" {
    try scenario(.no_mapping);
}

test "integration metadata seed: test_peer_identity_and_mapping_are_per_connection" {
    var session: Session = undefined;
    try session.init(false, "3000", "2");
    defer session.deinit();
    var identity: [20]u8 = undefined;
    {
        const client = try connect(&session, true);
        defer client.connection.stream.close(testing_io);
        identity = client.identity;
        try expect_metadata(&session, client.connection, 0, 7);
    }
    {
        const client = try connect(&session, false);
        defer client.connection.stream.close(testing_io);
        try std.testing.expectEqualSlices(u8, &identity, &client.identity);
        try protocol.send(client.connection, "\x14\x00d1:md11:ut_metadatai13eee");
        try expect_metadata(&session, client.connection, 0, 13);
    }
    try session.finish(null);
}

fn magnet_transfer(resume_existing: bool) !void {
    var session: Session = undefined;
    try session.init(false, "3000", "2");
    defer session.deinit();
    var uri_buffer: [256]u8 = undefined;
    const hash = std.fmt.bytesToHex(session.context.data.info_hash, .lower);
    const uri = try std.fmt.bufPrint(
        &uri_buffer,
        "magnet:?xt=urn:btih:{s}&x.pe={f}",
        .{ hash, session.address },
    );
    if (resume_existing) try session.context.write("download", session.context.data.data[0..32768]);
    try context.expect_result(try session.context.invoke(&.{
        if (resume_existing) "magnet-resume" else "magnet", uri, "download", context.transfer_ms,
    }), null);
    try session.context.expect_file("download", &session.context.data.data);
    try session.finish(null);
}

test "integration metadata seed: test_two_zig_processes_download_from_magnet" {
    try magnet_transfer(false);
}

test "integration metadata seed: test_two_zig_processes_resume_from_magnet" {
    try magnet_transfer(true);
}

test "integration metadata seed: test_ready_message_flood_cannot_extend_the_absolute_deadline" {
    var session: Session = undefined;
    try session.init(false, "500", "1");
    defer session.deinit();
    const client = try connect(&session, true);
    {
        defer client.connection.stream.close(testing_io);
        const zeros: [65536]u8 = @splat(0);
        for (0..32) |_| {
            client.connection.write_all(&zeros) catch |err| switch (err) {
                error.ConnectionResetByPeer, error.SocketUnconnected => break,
                else => return err,
            };
        }
        var byte: [1]u8 = undefined;
        if (client.connection.read_exact(&byte)) |_| {
            return error.UnexpectedFloodResponse;
        } else |err| switch (err) {
            error.EndOfStream, error.ConnectionResetByPeer => {},
            else => return err,
        }
    }
    try session.finish("Timeout");
}

test "integration metadata seed: test_invalid_connection_limits_are_rejected_before_listening" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try test_context.write("source", &test_context.data.data);
    for ([_][]const u8{ "0", "129" }) |limit| {
        const result = try test_context.invoke(&.{
            "seed", "data.torrent", "127.0.0.1:0", "source", "3000", limit,
        });
        try context.expect_result(result, "InvalidConnectionLimit");
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
    }
}
