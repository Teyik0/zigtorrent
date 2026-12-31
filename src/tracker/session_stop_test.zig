const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const in_place = @import("../io/in_place.zig");
const announcer = @import("announcer.zig");
const client = @import("udp_client.zig");
const codec = @import("udp.zig");
const lifecycle = @import("download_lifecycle.zig");
const monitor_module = @import("monitor.zig");
const progress_module = @import("../session/progress.zig");

const announce_bytes_min = 98;
const uploaded_bytes_final = 9007199254740993;
const downloaded_bytes_final = 65543;
const packet_timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };

const Totals = struct { downloaded_bytes: u64, left_bytes: u64, uploaded_bytes: u64 };

const SilentRefreshTracker = struct {
    socket: Io.net.Socket,
    lost_starts_max: u32 = 0,
    start_lost: Io.Event = .unset,
    start_answered: Io.Event = .unset,
    refreshed: Io.Event = .unset,
    connects: u32 = 0,
    starts: u32 = 0,
    stopped: ?Totals = null,

    fn init(io: Io) !SilentRefreshTracker {
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp }) };
    }

    fn serve(self: *SilentRefreshTracker, io: Io) !void {
        var bytes: [256]u8 = undefined;
        while (self.stopped == null) {
            const message = try self.socket.receiveTimeout(io, &bytes, packet_timeout);
            if (message.data.len < 16) return error.TestUnexpectedResult;
            var reply: [20]u8 = @splat(0);
            @memcpy(reply[0..4], message.data[8..12]);
            @memcpy(reply[4..8], message.data[12..16]);
            var reply_bytes: usize = 20;
            if (message.data.len < announce_bytes_min) {
                self.connects += 1;
                std.mem.writeInt(u64, reply[8..16], 77, .big);
                reply_bytes = 16;
            } else {
                std.mem.writeInt(u32, reply[8..12], 1, .big);
                const event = std.mem.readInt(u32, message.data[80..84], .big);
                if (event == 0) {
                    self.refreshed.set(io);
                    continue;
                }
                if (event == 2) {
                    self.starts += 1;
                    if (self.starts <= self.lost_starts_max) {
                        self.start_lost.set(io);
                        continue;
                    }
                    self.start_answered.set(io);
                }
                if (event == 3) self.stopped = .{
                    .downloaded_bytes = std.mem.readInt(u64, message.data[56..64], .big),
                    .left_bytes = std.mem.readInt(u64, message.data[64..72], .big),
                    .uploaded_bytes = std.mem.readInt(u64, message.data[72..80], .big),
                };
            }
            try self.socket.sendTimeout(io, &message.from, reply[0..reply_bytes], packet_timeout);
        }
    }

    fn expect_direct_stop(self: *const SilentRefreshTracker, left_bytes: u64) !void {
        try std.testing.expectEqual(@as(?Totals, .{
            .downloaded_bytes = downloaded_bytes_final,
            .left_bytes = left_bytes,
            .uploaded_bytes = uploaded_bytes_final,
        }), self.stopped);
        try std.testing.expectEqual(@as(u32, 1), self.connects);
    }
};

test "tracker session stop: a seed stopped during an announce sends its final totals at once" {
    const io = testing_io;
    var tracker: SilentRefreshTracker = try .init(io);
    defer tracker.socket.close(io);
    var server = try io.concurrent(SilentRefreshTracker.serve, .{ &tracker, io });
    defer server.cancel(io) catch {};
    var url: [64]u8 = undefined;
    var workspace: announcer.Workspace = undefined;
    in_place.assign_defaults(announcer.Workspace, &workspace);
    workspace.catalog.len = 1;
    workspace.catalog.entries[0] = .{
        .tier = 0,
        .url = try std.fmt.bufPrint(&url, "udp://{f}", .{tracker.socket.address}),
    };
    var monitor: monitor_module.Monitor = .{};
    var uploaded: std.atomic.Value(u64) = .init(0);
    var downloaded: std.atomic.Value(u64) = .init(0);
    var handle = (try announcer.Task.start(.{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .uploaded_bytes = &uploaded,
        .downloaded_bytes = &downloaded,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .address = .{ .ip4 = .loopback(6881) },
        .key = 3,
        .announce_interval_s_min = 1,
    })).?;
    defer handle.cancel(io);
    try tracker.refreshed.waitTimeout(io, packet_timeout);
    uploaded.store(uploaded_bytes_final, .release);
    downloaded.store(downloaded_bytes_final, .release);
    handle.cancel(io);
    try server.await(io);
    try tracker.expect_direct_stop(0);
}

test "tracker session stop: a seed sends a lost started again before it stops" {
    const io = testing_io;
    var tracker: SilentRefreshTracker = try .init(io);
    defer tracker.socket.close(io);
    tracker.lost_starts_max = 1;
    var server = try io.concurrent(SilentRefreshTracker.serve, .{ &tracker, io });
    defer server.cancel(io) catch {};
    var url: [64]u8 = undefined;
    var workspace: announcer.Workspace = undefined;
    in_place.assign_defaults(announcer.Workspace, &workspace);
    workspace.catalog.len = 1;
    workspace.catalog.entries[0] = .{
        .tier = 0,
        .url = try std.fmt.bufPrint(&url, "udp://{f}", .{tracker.socket.address}),
    };
    var monitor: monitor_module.Monitor = .{};
    var uploaded: std.atomic.Value(u64) = .init(0);
    var handle = (try announcer.Task.start(.{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .uploaded_bytes = &uploaded,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .address = .{ .ip4 = .loopback(6881) },
        .key = 3,
        .timeout_ms = 300,
    })).?;
    defer handle.cancel(io);
    try tracker.start_lost.waitTimeout(io, packet_timeout);
    try monitor.request_reannounce(io);
    try tracker.start_answered.waitTimeout(io, packet_timeout);
    handle.cancel(io);
    try server.await(io);
    try std.testing.expect(tracker.stopped != null);
    try std.testing.expectEqual(@as(u32, 2), tracker.starts);
    try std.testing.expectEqual(@as(u32, 2), tracker.connects);
}

test "tracker session stop: a download stopped during an announce sends its final totals at once" {
    const io = testing_io;
    var tracker: SilentRefreshTracker = try .init(io);
    defer tracker.socket.close(io);
    var server = try io.concurrent(SilentRefreshTracker.serve, .{ &tracker, io });
    defer server.cancel(io) catch {};
    var workspace: lifecycle.Workspace = undefined;
    in_place.assign_defaults(lifecycle.Workspace, &workspace);
    var monitor: monitor_module.Monitor = .{};
    var progress: progress_module.Progress = .{};
    progress.metadata(32775, 2);
    progress.transferring();
    var uploaded: std.atomic.Value(u64) = .init(0);
    var received: std.atomic.Value(u64) = .init(0);
    const service: lifecycle.Service = .{
        .io = io,
        .workspace = &workspace,
        .monitor = &monitor,
        .progress = &progress,
        .uploaded_bytes = &uploaded,
        .received_bytes = &received,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 10000,
        .timeout_ms = 3000,
    };
    defer service.stop();
    _ = try service.query(.{
        .address = tracker.socket.address,
        .port = 6881,
        .left_bytes = 32775,
    });
    var refresh = (try service.start()).?;
    defer refresh.cancel(io);
    try tracker.refreshed.waitTimeout(io, packet_timeout);
    uploaded.store(uploaded_bytes_final, .release);
    received.store(downloaded_bytes_final, .release);
    progress.set_verified_bytes(32768);
    refresh.cancel(io);
    service.stop();
    try server.await(io);
    try tracker.expect_direct_stop(7);
}

const RequestKind = enum { announce, scrape };

const ReceivedRequest = struct {
    from: Io.net.IpAddress,
    connection: u64,
    action: u32,
    transaction: u32,

    fn next(io: Io, socket: *const Io.net.Socket) !ReceivedRequest {
        var bytes: [256]u8 = undefined;
        const message = try socket.receiveTimeout(io, &bytes, packet_timeout);
        if (message.data.len < 16) return error.TestUnexpectedResult;
        return .{
            .from = message.from,
            .connection = std.mem.readInt(u64, message.data[0..8], .big),
            .action = std.mem.readInt(u32, message.data[8..12], .big),
            .transaction = std.mem.readInt(u32, message.data[12..16], .big),
        };
    }

    fn answer(
        self: *const ReceivedRequest,
        io: Io,
        socket: *const Io.net.Socket,
        value: u32,
    ) !void {
        var reply: [20]u8 = @splat(0);
        std.mem.writeInt(u32, reply[0..4], self.action, .big);
        std.mem.writeInt(u32, reply[4..8], self.transaction, .big);
        std.mem.writeInt(u32, reply[8..12], value, .big);
        try socket.sendTimeout(io, &self.from, &reply, packet_timeout);
    }
};

fn request_first_value(
    io: Io,
    session: *client.Session,
    kind: RequestKind,
    event: codec.Event,
) !u32 {
    var packet: [64]u8 = undefined;
    switch (kind) {
        .announce => {
            var peers: [1]codec.Peer = undefined;
            const response = try session.announce(io, .{
                .address = session.address,
                .info_hash = @splat(1),
                .peer_id = @splat(2),
                .left_bytes = 0,
                .event = event,
                .port = 6881,
            }, .{ .packet = &packet, .peers = &peers });
            if (response != .success) return error.TestUnexpectedResult;
            return response.success.interval_seconds;
        },
        .scrape => {
            var stats: [1]codec.Scrape = undefined;
            const response = try session.scrape(io, .{
                .address = session.address,
                .info_hashes = &.{@as([20]u8, @splat(1))},
            }, .{ .packet = &packet, .stats = &stats });
            if (response != .success) return error.TestUnexpectedResult;
            return response.success[0].seeders;
        },
    }
}

fn expect_late_answer_ignored(kind: RequestKind) !void {
    const io = testing_io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var session: client.Session = try .init(io, socket.address);
    defer session.deinit(io);
    var interrupted = try io.concurrent(request_first_value, .{
        io, &session, kind, codec.Event.none,
    });
    defer _ = interrupted.cancel(io) catch 0;
    const connect = try ReceivedRequest.next(io, &socket);
    try std.testing.expectEqual(@as(u32, 0), connect.action);
    try connect.answer(io, &socket, 77);
    const late = try ReceivedRequest.next(io, &socket);
    try std.testing.expectError(error.Canceled, interrupted.cancel(io));
    try late.answer(io, &socket, 111);
    var last = try io.concurrent(request_first_value, .{
        io, &session, kind, codec.Event.stopped,
    });
    defer _ = last.cancel(io) catch 0;
    const received = try ReceivedRequest.next(io, &socket);
    try std.testing.expectEqual(late.action, received.action);
    try std.testing.expectEqual(late.connection, received.connection);
    try std.testing.expect(late.transaction != received.transaction);
    try received.answer(io, &socket, 222);
    try std.testing.expectEqual(@as(u32, 222), try last.await(io));
}

test "tracker session stop: the late answer of an interrupted announce is ignored" {
    try expect_late_answer_ignored(.announce);
}

test "tracker session stop: the late answer of an interrupted scrape is ignored" {
    try expect_late_answer_ignored(.scrape);
}
