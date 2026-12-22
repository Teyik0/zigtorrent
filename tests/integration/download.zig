const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const fixture = @import("fixture.zig");
const peer = @import("tcp_peer.zig");
const tracker = @import("udp_tracker.zig");

const Options = struct {
    modes: []const peer.Mode,
    duplicate: bool = false,
    refused: bool = false,
    expected: ?[]const u8 = null,
    timeout: []const u8 = "5000",
};

fn transfer(options: Options) ![2]u8 {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listeners: [2]Io.net.Server = undefined;
    var listeners_len: usize = 0;
    defer for (listeners[0..listeners_len]) |*listener| listener.deinit(io);
    var workers: [2]Io.Future(anyerror!void) = undefined;
    var workers_len: usize = 0;
    defer for (workers[0..workers_len]) |*worker| {
        _ = worker.cancel(io) catch {};
    };
    var records: [2]peer.Observations = .{ .{}, .{} };
    var finished: [2]Io.Event = @splat(.unset);
    var ports: [3]u16 = undefined;
    var ports_len: usize = 0;
    if (options.refused) {
        var refused = try address.listen(io, .{ .kernel_backlog = 1 });
        ports[0] = refused.socket.address.getPort();
        refused.deinit(io);
        ports_len = 1;
    }
    for (options.modes, 0..) |mode, index| {
        listeners[index] = try address.listen(io, .{ .kernel_backlog = 1 });
        listeners_len += 1;
        ports[ports_len] = listeners[index].socket.address.getPort();
        ports_len += 1;
        if (options.duplicate) {
            ports[ports_len] = ports[ports_len - 1];
            ports_len += 1;
        }
        records[index].require_identity = true;
        workers[index] = try io.concurrent(serve_peer, .{
            io,              &listeners[index],
            mode,            &test_context.data,
            &records[index],
            PeerOrder{
                .previous = if (index == 0) null else &finished[index - 1],
                .finished = &finished[index],
            },
        });
        workers_len += 1;
    }
    var udp = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer udp.close(io);
    var tracker_worker = try io.concurrent(tracker.serve, .{
        io, &udp, ports[0..ports_len], records[0..options.modes.len], &test_context.data,
    });
    defer _ = tracker_worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{udp.address});
    try context.expect_result(try test_context.invoke(&.{
        "get", "data.torrent", text, "download", options.timeout,
    }), options.expected);
    try tracker_worker.await(io);
    for (workers[0..workers_len]) |*worker| try worker.await(io);
    try test_context.expect_file(
        "download",
        if (options.expected == null) &test_context.data.data else "",
    );
    return .{ records[0].pieces, records[1].pieces };
}

test "integration download: test_tracker_to_tcp_transfer" {
    _ = try transfer(.{ .modes = &.{.valid} });
}
test "integration download: test_wrong_infohash_falls_back_to_another_peer" {
    const masks = try transfer(.{ .modes = &.{ .wrong_hash, .valid } });
    try std.testing.expectEqual(@as(u8, 0), masks[0]);
    try std.testing.expectEqual(@as(u8, 3), masks[1]);
}
test "integration download: test_corruption_falls_back" {
    _ = try transfer(.{ .modes = &.{ .corrupt, .valid } });
}
test "integration download: test_unnegotiated_extension_falls_back" {
    _ = try transfer(.{ .modes = &.{ .unnegotiated, .valid } });
}
test "integration download: test_partial_peer_preserves_verified_piece" {
    const masks = try transfer(.{ .modes = &.{ .partial, .valid } });
    try std.testing.expectEqual(@as(u8, 3), masks[0] | masks[1]);
}
test "integration download: test_duplicate_peer_is_not_retried" {
    _ = try transfer(.{
        .modes = &.{.wrong_hash},
        .duplicate = true,
        .expected = "InfoHashMismatch",
    });
}
test "integration download: test_empty_peer_list" {
    _ = try transfer(.{ .modes = &.{}, .expected = "NoPeers" });
}
test "integration download: test_refused_connection_falls_back" {
    _ = try transfer(.{ .modes = &.{.valid}, .refused = true });
}
test "integration download: test_global_deadline_bounds_silent_peer" {
    _ = try transfer(.{ .modes = &.{.stall}, .expected = "Timeout", .timeout = "100" });
}
test "integration download: test_existing_output_is_preserved_before_discovery" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try test_context.write("download", "preserve");
    try context.expect_result(try test_context.invoke(&.{
        "get", "data.torrent", "127.0.0.1:1", "download", "100",
    }), "PathAlreadyExists");
    try test_context.expect_file("download", "preserve");
}

const PeerOrder = struct { previous: ?*Io.Event, finished: *Io.Event };

fn serve_peer(
    io: Io,
    listener: *Io.net.Server,
    mode: peer.Mode,
    data: *const fixture.Fixture,
    observed: *peer.Observations,
    order: PeerOrder,
) anyerror!void {
    defer order.finished.set(io);
    if (order.previous) |event| try event.wait(io);
    peer.serve_observed(io, listener, mode, data, observed) catch |err| {
        std.debug.print("download peer {s}: {s}, requests={d}, pieces={d}\n", .{
            @tagName(mode), @errorName(err), observed.count, observed.pieces,
        });
        return err;
    };
}
