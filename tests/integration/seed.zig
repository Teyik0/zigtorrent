const std = @import("std");
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const network = @import("network.zig");
const fixture = @import("fixture.zig");

pub const Seeder = struct {
    child: std.process.Child,
    address: Io.net.IpAddress,

    pub fn start(test_context: *context.Context, timeout: []const u8) !Seeder {
        var child = try test_context.spawn(&.{
            "seed", "data.torrent", "127.0.0.1:0", "source", timeout, "1",
        });
        errdefer child.kill(std.testing.io);
        var line: [128]u8 = undefined;
        return .{ .child = child, .address = try context.ready(&child, &line) };
    }

    pub fn finish(self: *Seeder, test_context: *context.Context, expected: ?[]const u8) !void {
        const result = try process.finish(
            std.testing.io,
            &self.child,
            5000,
            &test_context.stdout,
            &test_context.stderr,
        );
        try context.expect_result(result, expected);
    }
};

pub fn connect(address: Io.net.IpAddress, data: *const fixture.Fixture) !network.Connection {
    const io = std.testing.io;
    const stream = try network.connect(io, address, 3000);
    errdefer stream.close(io);
    const connection: network.Connection = .{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 3000),
    };
    var hello: [68]u8 = @splat(0);
    @memcpy(hello[0..20], "\x13BitTorrent protocol");
    @memcpy(hello[28..48], &data.info_hash);
    @memcpy(hello[48..68], "-ZGTEST-123456789012");
    try connection.write_all(&hello);
    try connection.read_exact(&hello);
    try std.testing.expectEqualStrings("\x13BitTorrent protocol", hello[0..20]);
    try std.testing.expectEqualSlices(u8, &data.info_hash, hello[28..48]);
    var buffer: [16393]u8 = undefined;
    try std.testing.expectEqualStrings("\x05\xc0", try connection.read_frame(&buffer));
    try connection.write_all("\x00\x00\x00\x01\x02");
    try std.testing.expectEqualStrings("\x01", try connection.read_frame(&buffer));
    return connection;
}

pub fn request(index: u32, begin: u32, length: u32) [17]u8 {
    var buffer: [17]u8 = undefined;
    std.mem.writeInt(u32, buffer[0..4], 13, .big);
    buffer[4] = 6;
    std.mem.writeInt(u32, buffer[5..9], index, .big);
    std.mem.writeInt(u32, buffer[9..13], begin, .big);
    std.mem.writeInt(u32, buffer[13..17], length, .big);
    return buffer;
}

fn initialize(test_context: *context.Context) !void {
    try test_context.init();
    errdefer test_context.deinit();
    try test_context.write("source", &test_context.data.data);
}

test "integration seed: test_independent_peer_non_aligned_and_pipelined_requests" {
    var test_context: context.Context = undefined;
    try initialize(&test_context);
    defer test_context.deinit();
    var seeder = try Seeder.start(&test_context, "3000");
    defer seeder.child.kill(std.testing.io);
    const connection = try connect(seeder.address, &test_context.data);
    {
        defer connection.stream.close(std.testing.io);
        const requests = [_][3]u32{ .{ 0, 3, 17 }, .{ 1, 7220, 13 }, .{ 0, 16384, 16384 } };
        for (requests) |item| try connection.write_all(&request(item[0], item[1], item[2]));
        var buffer: [16393]u8 = undefined;
        for (requests) |item| {
            const response = try connection.read_frame(&buffer);
            const sent = request(item[0], item[1], item[2]);
            try std.testing.expectEqual(@as(u8, 7), response[0]);
            try std.testing.expectEqualSlices(u8, sent[5..13], response[1..9]);
            const start = item[0] * fixture.piece_len + item[1];
            try std.testing.expectEqualSlices(
                u8,
                test_context.data.data[start..][0..item[2]],
                response[9..],
            );
        }
    }
    try seeder.finish(&test_context, null);
    try test_context.expect_file("source", &test_context.data.data);
}

test "integration seed: test_zigtorrent_to_zigtorrent" {
    var test_context: context.Context = undefined;
    try initialize(&test_context);
    defer test_context.deinit();
    var seeder = try Seeder.start(&test_context, "3000");
    defer seeder.child.kill(std.testing.io);
    var endpoint: [64]u8 = undefined;
    const address = try std.fmt.bufPrint(&endpoint, "{f}", .{seeder.address});
    try context.expect_result(try test_context.invoke(&.{
        "fetch", "data.torrent", address, "download", "3000",
    }), null);
    try test_context.expect_file("download", &test_context.data.data);
    try seeder.finish(&test_context, null);
}

fn rejected_request(mode: enum { invalid, truncated, changed }) !void {
    var test_context: context.Context = undefined;
    try initialize(&test_context);
    defer test_context.deinit();
    var seeder = try Seeder.start(&test_context, "3000");
    defer seeder.child.kill(std.testing.io);
    if (mode == .changed) {
        test_context.data.data[0] ^= 1;
        try test_context.write("source", &test_context.data.data);
    }
    const connection = try connect(seeder.address, &test_context.data);
    {
        defer connection.stream.close(std.testing.io);
        switch (mode) {
            .invalid => try connection.write_all(&request(1, 7233, 1)),
            .changed => try connection.write_all(&request(0, 0, 16384)),
            .truncated => {
                try connection.write_all("\x00\x00\x00\x0d\x06\x00");
                try connection.stream.shutdown(std.testing.io, .send);
            },
        }
        var byte: [1]u8 = undefined;
        try std.testing.expectError(error.EndOfStream, connection.read_exact(&byte));
    }
    try seeder.finish(&test_context, switch (mode) {
        .invalid => "InvalidBlockRange",
        .truncated => "TruncatedFrame",
        .changed => "HashMismatch",
    });
    try test_context.expect_file("source", &test_context.data.data);
}

test "integration seed: test_invalid_request_range" {
    try rejected_request(.invalid);
}
test "integration seed: test_truncated_request_is_not_clean_disconnect" {
    try rejected_request(.truncated);
}
test "integration seed: test_modified_source_is_not_served" {
    try rejected_request(.changed);
}

test "integration seed: test_silent_peer_times_out" {
    var test_context: context.Context = undefined;
    try initialize(&test_context);
    defer test_context.deinit();
    var seeder = try Seeder.start(&test_context, "100");
    defer seeder.child.kill(std.testing.io);
    const stream = try network.connect(std.testing.io, seeder.address, 3000);
    defer stream.close(std.testing.io);
    const connection: network.Connection = .{
        .io = std.testing.io,
        .stream = stream,
        .timeout = network.deadline(std.testing.io, 3000),
    };
    var hello: [68]u8 = undefined;
    try connection.read_exact(&hello);
    try seeder.finish(&test_context, "Timeout");
}

test "integration seed: test_no_client_expires" {
    var test_context: context.Context = undefined;
    try initialize(&test_context);
    defer test_context.deinit();
    var seeder = try Seeder.start(&test_context, "100");
    defer seeder.child.kill(std.testing.io);
    try seeder.finish(&test_context, "Timeout");
    if (network.connect(std.testing.io, seeder.address, 1000)) |stream| {
        stream.close(std.testing.io);
        return error.ListenerStillOpen;
    } else |err| switch (err) {
        error.ConnectionRefused => {},
        else => return err,
    }
}

test "integration seed: test_invalid_file_rejected_before_listen" {
    var test_context: context.Context = undefined;
    try initialize(&test_context);
    defer test_context.deinit();
    for ([_]bool{ false, true }) |corrupt| {
        const zeros: [fixture.data_len]u8 = @splat(0);
        const bytes = if (corrupt) &zeros else test_context.data.data[0 .. fixture.data_len - 1];
        try test_context.write("source", bytes);
        const result = try test_context.invoke(&.{
            "seed", "data.torrent", "127.0.0.1:0", "source",
        });
        try context.expect_result(result, if (corrupt) "HashMismatch" else "FileLengthMismatch");
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
        try test_context.expect_file("source", bytes);
    }
}
