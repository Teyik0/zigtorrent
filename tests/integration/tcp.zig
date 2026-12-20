const std = @import("std");
const testing_io = @import("io_testing").io();
const process = @import("process.zig");
const fixture = @import("fixture.zig");
const peer = @import("tcp_peer.zig");
const executable = @import("integration_options").executable;

fn run_peer(mode: peer.Mode) !void {
    const io = testing_io;
    var executable_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const executable_path = executable_buffer[0..try std.Io.Dir.cwd().realPathFile(
        io,
        executable,
        &executable_buffer,
    )];
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const data = fixture.Fixture.init();
    try directory.dir.writeFile(io, .{
        .sub_path = "data.torrent",
        .data = data.torrent[0..data.torrent_len],
    });
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    var address_buffer: [64]u8 = undefined;
    const endpoint = try std.fmt.bufPrint(&address_buffer, "{f}", .{server.socket.address});
    var worker = try io.concurrent(peer.serve, .{ io, &server, mode, &data });
    defer _ = worker.cancel(io) catch {};
    var stdout: [4096]u8 = undefined;
    var stderr: [32768]u8 = undefined;
    const result = try process.run(io, .{
        .argv = &.{
            executable_path,                        "fetch", "data.torrent", endpoint, "download",
            if (mode == .stall) "100" else "30000",
        },
        .cwd = .{ .dir = directory.dir },
        .timeout_ms = 10000,
    }, &stdout, &stderr);
    try worker.await(io);
    var output: [fixture.data_len + 1]u8 = undefined;
    const received = try directory.dir.readFile(io, "download", &output);
    if (mode == .valid) {
        try expect_exit(result, true);
        try std.testing.expectEqualSlices(u8, &data.data, received);
    } else {
        try expect_exit(result, false);
        try std.testing.expectEqual(@as(usize, 0), received.len);
        const expected = switch (mode) {
            .corrupt => "HashMismatch",
            .wrong_hash => "InfoHashMismatch",
            .truncate => "TruncatedFrame",
            .stall => "Timeout",
            else => return error.InvalidMode,
        };
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, expected) != null);
    }
}

pub fn expect_exit(result: process.Result, success: bool) !void {
    switch (result.term) {
        .exited => |code| try std.testing.expect((code == 0) == success),
        else => return error.UnexpectedTermination,
    }
}

test "integration TCP: test_fragmented_transfer" {
    try run_peer(.valid);
}

test "integration TCP: test_corruption" {
    try run_peer(.corrupt);
}

test "integration TCP: test_wrong_hash" {
    try run_peer(.wrong_hash);
}

test "integration TCP: test_truncated_connection" {
    try run_peer(.truncate);
}

test "integration TCP: test_stalled_handshake_times_out" {
    try run_peer(.stall);
}

test "integration TCP: test_existing_file_is_preserved" {
    const io = testing_io;
    var executable_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const executable_path = executable_buffer[0..try std.Io.Dir.cwd().realPathFile(
        io,
        executable,
        &executable_buffer,
    )];
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const data = fixture.Fixture.init();
    try directory.dir.writeFile(io, .{
        .sub_path = "data.torrent",
        .data = data.torrent[0..data.torrent_len],
    });
    try directory.dir.writeFile(io, .{ .sub_path = "existing", .data = "preserve" });
    var stdout: [4096]u8 = undefined;
    var stderr: [32768]u8 = undefined;
    const result = try process.run(io, .{
        .argv = &.{ executable_path, "fetch", "data.torrent", "127.0.0.1:1", "existing" },
        .cwd = .{ .dir = directory.dir },
        .timeout_ms = 10000,
    }, &stdout, &stderr);
    try expect_exit(result, false);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "PathAlreadyExists") != null);
    var output: [32]u8 = undefined;
    const preserved = try directory.dir.readFile(io, "existing", &output);
    try std.testing.expectEqualStrings("preserve", preserved);
}
