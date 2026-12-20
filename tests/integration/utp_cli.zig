const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");

comptime {
    _ = @import("utp_close.zig");
}

fn invalid(endpoint: []const u8, timeout: []const u8, expected: []const u8) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const result = try state.invoke(&.{
        "fetch-utp", "missing.torrent", endpoint, "download", timeout,
    });
    try context.expect_result(result, expected);
    try std.testing.expectError(error.FileNotFound, state.directory.dir.openFile(
        testing_io,
        "download",
        .{},
    ));
}

test "integration utp CLI: zero timeout fails before input and output" {
    try invalid("127.0.0.1:1", "0", "InvalidTimeout");
}

test "integration utp CLI: oversized timeout fails before input and output" {
    try invalid("127.0.0.1:1", "60001", "InvalidTimeout");
}

test "integration utp CLI: unsafe IPv6 peers fail before input and output" {
    try invalid("[fe80::1]:1", "300", "ScopedAddressUnsupported");
    try invalid("[::ffff:127.0.0.1]:1", "300", "UnsupportedPeerAddress");
}

test "integration utp CLI: zero port fails before input and output" {
    try invalid("127.0.0.1:0", "300", "InvalidPort");
}

test "integration utp CLI: silent real UDP endpoint reaches the network deadline" {
    const io = testing_io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var endpoint: [64]u8 = undefined;
    const before = Io.Clock.awake.now(io).toMilliseconds();
    const result = try state.invoke(&.{
        "fetch-utp",
        "data.torrent",
        try std.fmt.bufPrint(&endpoint, "{f}", .{socket.address}),
        "download",
        "300",
    });
    try context.expect_result(result, "Timeout");
    const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - before;
    try std.testing.expect(elapsed_ms >= 200 and elapsed_ms < 3000);
    var bytes: [2048]u8 = undefined;
    const syn = try socket.receiveTimeout(io, &bytes, network.deadline(io, 1000));
    try std.testing.expectEqual(@as(usize, 20), syn.data.len);
    try std.testing.expectEqual(@as(u8, 0x41), bytes[0]);
}

test "integration utp CLI: malformed SYNs precede exact Zig transfer and clean shutdown" {
    const io = testing_io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try state.write("data", &state.data.data);
    var seeder = try state.spawn(&.{ "seed-utp", "data.torrent", "127.0.0.1:0", "data", "7000" });
    defer seeder.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&seeder, &ready);
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var noise = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer noise.close(io);
    const timeout = network.deadline(io, 1000);
    try noise.sendTimeout(io, &address, "\x41", timeout);
    var malformed: [20]u8 = @splat(0);
    malformed[0] = 0x42;
    try noise.sendTimeout(io, &address, &malformed, timeout);
    malformed[0] = 0x41;
    malformed[1] = 1;
    try noise.sendTimeout(io, &address, &malformed, timeout);
    var endpoint: [64]u8 = undefined;
    const result = try state.invoke(&.{
        "fetch-utp",
        "data.torrent",
        try std.fmt.bufPrint(&endpoint, "{f}", .{address}),
        "download",
        "7000",
    });
    if (result.stderr.len != 0) std.debug.print("uTP fetch: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
    try state.expect_file("download", &state.data.data);
    const finished = try @import("process.zig").finish(
        io,
        &seeder,
        3000,
        &state.stdout,
        &state.stderr,
    );
    if (finished.stderr.len != 0) std.debug.print("uTP seed: {s}\n", .{finished.stderr});
    try context.expect_result(finished, null);
    try state.expect_file("data", &state.data.data);
}

test "integration utp CLI: corrupt seeding source fails before listener publication" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    state.data.data[0] ^= 0x80;
    try state.write("corrupt", &state.data.data);
    const result = try state.invoke(&.{
        "seed-utp", "data.torrent", "127.0.0.1:0", "corrupt", "7000",
    });
    try context.expect_result(result, "HashMismatch");
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
    try state.expect_file("corrupt", &state.data.data);
}

test "integration utp CLI: connection limits reject malformed or excessive before file access" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    for ([_][]const u8{ "129", "65536", "-1", "wrong" }) |limit| {
        const result = try state.invoke(&.{
            "seed-utp", "missing.torrent", "127.0.0.1:0", "missing-source", "100", limit,
        });
        try context.expect_result(result, "InvalidConnectionLimit");
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
    }
    for ([_][]const u8{ "0", "2", "128" }) |limit| {
        const result = try state.invoke(&.{
            "seed-utp", "missing.torrent", "127.0.0.1:0", "missing-source", "100", limit,
        });
        try context.expect_result(result, "FileNotFound");
    }
}

test "integration utp CLI: extra connection arguments are seed-only" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const result = try state.invoke(&.{
        "fetch-utp", "missing.torrent", "127.0.0.1:1", "download", "100", "2",
    });
    try context.expect_result(result, "InvalidArguments");
}
