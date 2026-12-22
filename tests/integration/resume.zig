const std = @import("std");
const testing_io = @import("io_testing").io();
const builtin = @import("builtin");
const Io = std.Io;
const context = @import("context.zig");
const fixture = @import("fixture.zig");
const peer = @import("tcp_peer.zig");
const network = @import("network.zig");

fn inode(test_context: *context.Context) !Io.File.INode {
    const file = try test_context.directory.dir.openFile(testing_io, "download", .{});
    defer file.close(testing_io);
    return (try file.stat(testing_io)).inode;
}

pub fn repair(test_context: *context.Context, expected_mask: u8) !void {
    const io = testing_io;
    const initial_inode = try inode(test_context);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 1 });
    defer listener.deinit(io);
    var observed: peer.Observations = .{};
    var worker = try io.concurrent(peer.serve_observed, .{
        io, &listener, peer.Mode.valid, &test_context.data, &observed,
    });
    defer _ = worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{listener.socket.address});
    try context.expect_result(try test_context.invoke(&.{
        "resume", "data.torrent", text, "download", context.transfer_ms,
    }), null);
    try worker.await(io);
    try test_context.expect_file("download", &test_context.data.data);
    try std.testing.expectEqual(initial_inode, try inode(test_context));
    try std.testing.expectEqual(expected_mask, observed.pieces);
}

fn initial_repair(mode: enum { truncated, corrupt, empty }) !void {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var changed = test_context.data.data;
    changed[0] ^= 1;
    const initial = switch (mode) {
        .truncated => test_context.data.data[0..32868],
        .corrupt => &changed,
        .empty => "",
    };
    try test_context.write("download", initial);
    try repair(&test_context, switch (mode) {
        .truncated => 2,
        .corrupt => 1,
        .empty => 3,
    });
}

test "integration resume: test_truncated_last_piece" {
    try initial_repair(.truncated);
}
test "integration resume: test_corrupt_first_piece_preserves_valid_last_piece" {
    try initial_repair(.corrupt);
}
test "integration resume: test_empty_file" {
    try initial_repair(.empty);
}

test "integration resume: test_complete_file_needs_no_network" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try test_context.write("download", &test_context.data.data);
    try context.expect_result(try test_context.invoke(&.{
        "resume", "data.torrent", "127.0.0.1:1", "download", "3000",
    }), null);
    try test_context.expect_file("download", &test_context.data.data);
}

test "integration resume: test_oversized_file_is_unchanged" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var bytes: [fixture.data_len + 8]u8 = undefined;
    @memcpy(bytes[0..fixture.data_len], &test_context.data.data);
    @memcpy(bytes[fixture.data_len..], "preserve");
    try test_context.write("download", &bytes);
    try context.expect_result(try test_context.invoke(&.{
        "resume", "data.torrent", "127.0.0.1:1", "download", "3000",
    }), "FileTooLarge");
    try test_context.expect_file("download", &bytes);
}

test "integration resume: test_resume_requires_an_existing_file" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try context.expect_result(try test_context.invoke(&.{
        "resume", "data.torrent", "127.0.0.1:1", "download", "3000",
    }), "FileNotFound");
    try std.testing.expectError(
        error.FileNotFound,
        test_context.directory.dir.openFile(testing_io, "download", .{}),
    );
}

test "integration resume: test_cooperating_writer_lock_is_respected" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try test_context.write("download", test_context.data.data[0..fixture.piece_len]);
    const locked = try test_context.directory.dir.openFile(testing_io, "download", .{
        .mode = .read_write,
        .lock = .exclusive,
        .lock_nonblocking = true,
    });
    defer locked.close(testing_io);
    try context.expect_result(try test_context.invoke(&.{
        "resume", "data.torrent", "127.0.0.1:1", "download", "3000",
    }), "WouldBlock");
    try test_context.expect_file("download", test_context.data.data[0..fixture.piece_len]);
}

test "integration resume: test_killed_download_resumes_same_file" {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 1 });
    defer listener.deinit(io);
    var observed: peer.Observations = .{};
    var worker = try io.concurrent(peer.serve_observed, .{
        io, &listener, peer.Mode.crash, &test_context.data, &observed,
    });
    defer _ = worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{listener.socket.address});
    var child = try test_context.spawn(&.{
        "fetch", "data.torrent", text, "download", context.transfer_ms,
    });
    defer child.kill(io);
    try observed.ready.waitTimeout(io, network.deadline(io, 5000));
    child.kill(io);
    observed.release.set(io);
    try worker.await(io);
    try test_context.expect_file("download", test_context.data.data[0..fixture.piece_len]);
    try repair(&test_context, 2);
}
