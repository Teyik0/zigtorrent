const std = @import("std");
const testing_io = @import("io_testing").io();
const process = @import("integration/process.zig");
const executable = @import("integration_options").executable;

test "integration CLI: missing command returns usage and explicit error" {
    var stdout: [4096]u8 = undefined;
    var stderr: [32768]u8 = undefined;
    const result = try process.run(testing_io, .{ .argv = &.{executable} }, &stdout, &stderr);
    switch (result.term) {
        .exited => |code| try std.testing.expect(code != 0),
        else => return error.UnexpectedTermination,
    }
    try std.testing.expect(std.mem.startsWith(u8, result.stdout, "usage: zigtorrent"));
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "MissingTorrentPath") != null);
}

test "integration CLI: output capture rejects exhaustion" {
    var stdout: [1]u8 = undefined;
    var stderr: [32768]u8 = undefined;
    try std.testing.expectError(error.OutputTooLarge, process.run(
        testing_io,
        .{ .argv = &.{executable} },
        &stdout,
        &stderr,
    ));
}

test "integration CLI: parent deadline kills and reaps a stalled child" {
    const io = testing_io;
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try address.listen(io, .{ .kernel_backlog = 1 });
    defer listener.deinit(io);
    var address_buffer: [64]u8 = undefined;
    const peer = try std.fmt.bufPrint(&address_buffer, "{f}", .{listener.socket.address});
    var stdout: [4096]u8 = undefined;
    var stderr: [32768]u8 = undefined;
    try std.testing.expectError(error.Timeout, process.run(io, .{
        .argv = &.{
            executable,
            "metadata",
            "0000000000000000000000000000000000000000",
            peer,
            "unused-integration-timeout-output",
            "5000",
        },
        .timeout_ms = 25,
    }, &stdout, &stderr));
}

test {
    _ = @import("integration/v2_selection.zig");
    _ = @import("integration/v2_upload.zig");
    _ = @import("integration/tcp.zig");
    _ = @import("integration/utp_cli.zig");
    _ = @import("integration/utp_close.zig");
    _ = @import("integration/utp_concurrent.zig");
    _ = @import("integration/utp_v2_cli.zig");
    _ = @import("integration/utp_ipv6.zig");
    _ = @import("integration/certificates.zig");
    _ = @import("integration/tls.zig");
    _ = @import("integration/https_cli.zig");
    _ = @import("integration/dht.zig");
    _ = @import("integration/dht_seed.zig");
    _ = @import("integration/dht_server.zig");
    _ = @import("integration/dht_routing.zig");
    _ = @import("integration/dht_cache.zig");
    _ = @import("integration/seed.zig");
    _ = @import("integration/seed_concurrency.zig");
    _ = @import("integration/seed_tracker.zig");
    _ = @import("integration/swarm.zig");
    _ = @import("integration/endgame.zig");
    _ = @import("integration/v2_transfer.zig");
    _ = @import("integration/hybrid.zig");
    _ = @import("integration/rarest.zig");
    _ = @import("integration/donthave.zig");
    _ = @import("integration/pipeline.zig");
    _ = @import("integration/pex.zig");
    _ = @import("integration/pex_outgoing.zig");
    _ = @import("integration/resume.zig");
    _ = @import("integration/download.zig");
    _ = @import("integration/download_upload.zig");
    _ = @import("integration/download_tracker.zig");
    _ = @import("integration/metadata.zig");
    _ = @import("integration/metadata_seed.zig");
    _ = @import("integration/magnet.zig");
    _ = @import("integration/tracker_udp.zig");
    _ = @import("integration/http_tracker.zig");
    _ = @import("integration/multifile.zig");
    _ = @import("integration/selection.zig");
    _ = @import("integration/magnet_tracker.zig");
}
