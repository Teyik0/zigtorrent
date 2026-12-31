const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const in_place = @import("../io/in_place.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const proxy = @import("../net/proxy/root.zig");
const test_relay = @import("../net/proxy/test_relay.zig");
const udp_fixture = @import("../net/proxy/udp_fixture.zig");
const announce_network = @import("announce_network.zig");
const announcer = @import("announcer.zig");
const http_url = @import("http_url.zig");
const http_client = @import("http_client.zig");
const farewell = @import("farewell.zig");
const farewell_test = @import("farewell_test.zig");
const lifecycle = @import("download_lifecycle.zig");
const monitor_module = @import("monitor.zig");
const progress_module = @import("../session/progress.zig");

const Protocol = enum { udp, http };
const Role = enum { seed, download };
const Moment = enum { at_rest, during_announce, after_timeout };
const Fault = enum { none, silent, lost, reopened };
const Case = struct { protocol: Protocol, role: Role, moment: Moment, fault: Fault = .none };
const Totals = struct { downloaded_bytes: u64, left_bytes: u64, uploaded_bytes: u64 };
const Outcome = struct { stopped: ?Totals, stop_ms: i64, close_ms: i64, direct: u32 };

const sources_max = 32;
const stop_ms_max = 500;
const close_ms_max = 2500;
const crowd_torrents = 300;
const crowd_connections_seen_max = 2 * farewell.workers_max;
const announce_bytes_min = 98;
const total_bytes = 32775;
const verified_bytes_final = 32768;
const uploaded_bytes_final = 9007199254740993;
const downloaded_bytes_final = 65543;
const io_timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

const Tracker = struct {
    socket: Io.net.Socket,
    server: Io.net.Server,
    interval_s: u32,
    refreshed: Io.Event = .unset,
    stopped: ?Totals = null,
    accepted: u32 = 0,
    sources: [sources_max]Io.net.IpAddress = undefined,
    sources_len: u32 = 0,

    fn init(io: Io, interval_s: u32) !Tracker {
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
        errdefer socket.close(io);
        return .{
            .socket = socket,
            .server = try local.listen(io, .{}),
            .interval_s = interval_s,
        };
    }

    fn deinit(self: *Tracker, io: Io) void {
        self.server.deinit(io);
        self.socket.close(io);
    }

    fn address(self: *const Tracker, protocol: Protocol) Io.net.IpAddress {
        return switch (protocol) {
            .udp => self.socket.address,
            .http => self.server.socket.address,
        };
    }

    fn serve(self: *Tracker, io: Io, protocol: Protocol) !void {
        while (self.stopped == null) switch (protocol) {
            .udp => try self.answer_datagram(io),
            .http => try self.answer_request(io),
        };
    }

    fn answer_datagram(self: *Tracker, io: Io) !void {
        var bytes: [256]u8 = undefined;
        const message = try self.socket.receiveTimeout(io, &bytes, io_timeout);
        if (message.data.len < 16) return error.TestUnexpectedResult;
        if (self.sources_len == sources_max) return error.TestUnexpectedResult;
        self.sources[self.sources_len] = message.from;
        self.sources_len += 1;
        var reply: [20]u8 = @splat(0);
        @memcpy(reply[0..4], message.data[8..12]);
        @memcpy(reply[4..8], message.data[12..16]);
        if (message.data.len < announce_bytes_min) {
            std.mem.writeInt(u64, reply[8..16], 77, .big);
            return self.socket.sendTimeout(io, &message.from, reply[0..16], io_timeout);
        }
        std.mem.writeInt(u32, reply[8..12], self.interval_s, .big);
        switch (std.mem.readInt(u32, message.data[80..84], .big)) {
            0 => return self.refreshed.set(io),
            3 => self.stopped = .{
                .downloaded_bytes = std.mem.readInt(u64, message.data[56..64], .big),
                .left_bytes = std.mem.readInt(u64, message.data[64..72], .big),
                .uploaded_bytes = std.mem.readInt(u64, message.data[72..80], .big),
            },
            else => {},
        }
        try self.socket.sendTimeout(io, &message.from, &reply, io_timeout);
    }

    fn answer_request(self: *Tracker, io: Io) !void {
        const stream = try tcp_deadline.accept(io, &self.server, io_timeout);
        defer stream.close(io);
        self.accepted += 1;
        var bytes: [2048]u8 = undefined;
        const request = read_request(io, stream, &bytes) catch |err| {
            if (err == error.EndOfStream) return;
            return err;
        };
        if (std.mem.indexOf(u8, request, "event=stopped") != null) {
            self.stopped = .{
                .downloaded_bytes = try number_after(request, "downloaded="),
                .left_bytes = try number_after(request, "left="),
                .uploaded_bytes = try number_after(request, "uploaded="),
            };
        } else if (std.mem.indexOf(u8, request, "event=started") == null) {
            self.refreshed.set(io);
            if (read_request(io, stream, &bytes)) |_| {} else |err| {
                if (err == error.Canceled) return err;
            }
            return;
        }
        var body: [64]u8 = undefined;
        const text = try std.fmt.bufPrint(&body, "d8:intervali{d}e5:peers0:e", .{self.interval_s});
        var reply: [256]u8 = undefined;
        try write_all(io, stream, try std.fmt.bufPrint(
            &reply,
            "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
            .{ text.len, text },
        ));
    }
};

fn number_after(text: []const u8, name: []const u8) !u64 {
    const start = (std.mem.indexOf(u8, text, name) orelse return error.TestUnexpectedResult) +
        name.len;
    const end = std.mem.indexOfAnyPos(u8, text, start, "& ") orelse
        return error.TestUnexpectedResult;
    return std.fmt.parseInt(u64, text[start..end], 10);
}

fn read_request(io: Io, stream: Io.net.Stream, output: []u8) ![]const u8 {
    var count: usize = 0;
    while (count < output.len) {
        var slices = [_][]u8{output[count..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, io_timeout);
        const received = (try result.net_read).data_len;
        if (received == 0) return error.EndOfStream;
        count += received;
        if (std.mem.indexOf(u8, output[0..count], "\r\n\r\n") != null) return output[0..count];
    }
    return error.BufferTooSmall;
}

fn write_all(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var sent: usize = 0;
    while (sent < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[sent..]},
        } }, io_timeout);
        sent += try result.net_write;
    }
}

const Torrent = struct {
    monitor: monitor_module.Monitor = .{},
    progress: progress_module.Progress = .{},
    uploaded: std.atomic.Value(u64) = .init(0),
    downloaded: std.atomic.Value(u64) = .init(0),

    fn finish(self: *Torrent) void {
        self.uploaded.store(uploaded_bytes_final, .release);
        self.downloaded.store(downloaded_bytes_final, .release);
        self.progress.set_verified_bytes(verified_bytes_final);
    }

    fn wait_moment(self: *Torrent, io: Io, tracker: *Tracker, relay: *Proxy, case: Case) !void {
        const finish_ms = now_ms(io) + 5000;
        while (self.monitor.snapshot().announces == 0) try poll(io, finish_ms);
        if (case.moment == .after_timeout) relay.fail(io, case.fault);
        switch (case.moment) {
            .at_rest => {},
            .during_announce => try tracker.refreshed.waitTimeout(io, io_timeout),
            .after_timeout => while (self.monitor.snapshot().failures == 0)
                try poll(io, finish_ms),
        }
        if (case.moment != .after_timeout) relay.fail(io, case.fault);
        self.finish();
    }
};

fn poll(io: Io, finish_ms: i64) !void {
    if (now_ms(io) >= finish_ms) return error.Timeout;
    try io.sleep(.fromMilliseconds(5), .awake);
}

const Proxy = struct {
    datagrams: udp_fixture.Server,
    streams: test_relay.Relay,
    gate: http_client.Gate,

    fn network(self: *Proxy, protocol: Protocol) announce_network.Network {
        return .{ .proxy = self.config(protocol), .limits = .{ .gate = &self.gate } };
    }

    fn direct_messages(self: *const Proxy, tracker: *const Tracker) u32 {
        var direct = tracker.accepted -| self.streams.tunnels.load(.acquire);
        for (tracker.sources[0..tracker.sources_len]) |source| {
            for (0..self.datagrams.slots_len.load(.acquire)) |index| {
                const relayed = self.datagrams.relay_address(@intCast(index)).?;
                if (source.getPort() == relayed.getPort()) break;
            } else direct += 1;
        }
        return direct;
    }

    fn config(self: *const Proxy, protocol: Protocol) proxy.Config {
        return .{
            .address = switch (protocol) {
                .udp => self.datagrams.address(),
                .http => self.streams.address(),
            },
            .policy = .{ .kind = .socks5, .udp_associate = true },
        };
    }

    fn fail(self: *Proxy, io: Io, fault: Fault) void {
        if (fault == .none) return;
        const count = self.datagrams.slots_len.load(.acquire);
        for (0..count) |index| switch (fault) {
            .none => unreachable,
            .silent => self.datagrams.mute(),
            .lost, .reopened => self.datagrams.break_association(io, @intCast(index)) catch {},
        };
        if (fault == .lost) self.datagrams.set_refusing(true);
    }
};

fn stop_seed(io: Io, tracker: *Tracker, relay: *Proxy, case: Case) !i64 {
    var url: [64]u8 = undefined;
    var workspace: announcer.Workspace = undefined;
    in_place.assign_defaults(announcer.Workspace, &workspace);
    workspace.catalog.len = 1;
    workspace.catalog.entries[0] = .{ .tier = 0, .url = try tracker_url(tracker, case, &url) };
    var torrent: Torrent = .{};
    var handle = (try announcer.Task.start(.{
        .io = io,
        .workspace = &workspace,
        .monitor = &torrent.monitor,
        .uploaded_bytes = &torrent.uploaded,
        .downloaded_bytes = &torrent.downloaded,
        .left_bytes = total_bytes - verified_bytes_final,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .address = .{ .ip4 = .loopback(6881) },
        .key = 3,
        .timeout_ms = timeout_ms(case),
        .announce_interval_s_min = 1,
        .network = relay.network(case.protocol),
    })).?;
    defer handle.cancel(io);
    try torrent.wait_moment(io, tracker, relay, case);
    const started_ms = now_ms(io);
    handle.cancel(io);
    return now_ms(io) - started_ms;
}

fn stop_download(io: Io, tracker: *Tracker, relay: *Proxy, case: Case) !i64 {
    var url: [64]u8 = undefined;
    const text = try tracker_url(tracker, case, &url);
    var workspace: lifecycle.Workspace = undefined;
    in_place.assign_defaults(lifecycle.Workspace, &workspace);
    var torrent: Torrent = .{};
    torrent.progress.metadata(total_bytes, 2);
    torrent.progress.transferring();
    const service: lifecycle.Service = .{
        .io = io,
        .workspace = &workspace,
        .monitor = &torrent.monitor,
        .progress = &torrent.progress,
        .uploaded_bytes = &torrent.uploaded,
        .received_bytes = &torrent.downloaded,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(io) + 20000,
        .timeout_ms = timeout_ms(case),
        .network = relay.network(case.protocol),
    };
    defer service.stop();
    _ = try service.query(.{
        .address = tracker.address(case.protocol),
        .http_url = if (case.protocol == .http) try http_url.parse(text) else null,
        .port = 6881,
        .left_bytes = total_bytes,
        .url = text,
    });
    var refresh = (try service.start()).?;
    defer refresh.cancel(io);
    try torrent.wait_moment(io, tracker, relay, case);
    const started_ms = now_ms(io);
    refresh.cancel(io);
    service.stop();
    return now_ms(io) - started_ms;
}

fn timeout_ms(case: Case) u32 {
    return if (case.moment == .after_timeout) 400 else 3000;
}

fn tracker_url(tracker: *const Tracker, case: Case, output: []u8) ![]const u8 {
    return std.fmt.bufPrint(output, "{s}://{f}/announce", .{
        @tagName(case.protocol), tracker.address(case.protocol),
    });
}

fn run_case(case: Case) !Outcome {
    const io = testing_io;
    var tracker: Tracker = try .init(io, if (case.moment == .at_rest) 1800 else 1);
    defer tracker.deinit(io);
    const board = try farewell_test.open_board();
    defer farewell_test.free_board(board);
    defer _ = board.close(io);
    var relay: Proxy = .{
        .gate = .{ .farewells = board },
        .datagrams = try .init(io, .{}),
        .streams = try .init(io, .socks5),
    };
    defer relay.streams.deinit(io);
    defer relay.datagrams.deinit(io);
    try relay.datagrams.start(io);
    var tunnel = try io.concurrent(test_relay.Relay.run, .{ &relay.streams, io });
    defer tunnel.cancel(io) catch {};
    var server = try io.concurrent(Tracker.serve, .{ &tracker, io, case.protocol });
    defer server.cancel(io) catch {};
    const stop_ms = try switch (case.role) {
        .seed => stop_seed(io, &tracker, &relay, case),
        .download => stop_download(io, &tracker, &relay, case),
    };
    const started_ms = now_ms(io);
    _ = board.close(io);
    const close_ms = now_ms(io) - started_ms;
    server.cancel(io) catch {};
    return .{
        .stopped = tracker.stopped,
        .stop_ms = stop_ms,
        .close_ms = close_ms,
        .direct = relay.direct_messages(&tracker),
    };
}

fn expect_final_totals(protocol: Protocol, role: Role, fault: Fault) !void {
    for (std.enums.values(Moment)) |moment| {
        const case: Case = .{
            .protocol = protocol,
            .role = role,
            .moment = moment,
            .fault = fault,
        };
        const outcome = try run_case(case);
        errdefer std.debug.print("{t} {t} {t} {t}: {any}\n", .{
            protocol, role, moment, fault, outcome,
        });
        try std.testing.expectEqual(@as(?Totals, .{
            .downloaded_bytes = downloaded_bytes_final,
            .left_bytes = total_bytes - verified_bytes_final,
            .uploaded_bytes = uploaded_bytes_final,
        }), outcome.stopped);
        try std.testing.expectEqual(@as(u32, 0), outcome.direct);
        try std.testing.expect(outcome.stop_ms < stop_ms_max);
    }
}

fn expect_no_direct_message(role: Role, fault: Fault) !void {
    for (std.enums.values(Moment)) |moment| {
        const case: Case = .{ .protocol = .udp, .role = role, .moment = moment, .fault = fault };
        const outcome = try run_case(case);
        errdefer std.debug.print("{t} {t} {t}: {any}\n", .{ role, moment, fault, outcome });
        try std.testing.expectEqual(@as(?Totals, null), outcome.stopped);
        try std.testing.expectEqual(@as(u32, 0), outcome.direct);
        try std.testing.expect(outcome.stop_ms < stop_ms_max);
        const limit_ms: i64 = if (fault == .lost) stop_ms_max else close_ms_max;
        try std.testing.expect(outcome.close_ms < limit_ms);
    }
}

test "tracker proxied stop: a UDP seed sends its final totals through a working proxy" {
    try expect_final_totals(.udp, .seed, .none);
}

test "tracker proxied stop: a UDP download sends its final totals through a working proxy" {
    try expect_final_totals(.udp, .download, .none);
}

test "tracker proxied stop: a UDP torrent reconnects to a proxy that closed the association" {
    try expect_final_totals(.udp, .seed, .reopened);
    try expect_final_totals(.udp, .download, .reopened);
}

test "tracker proxied stop: an HTTP torrent sends its final totals through a working proxy" {
    try expect_final_totals(.http, .seed, .none);
    try expect_final_totals(.http, .download, .none);
}

test "tracker proxied stop: a silent proxy delays no stop and nothing leaves outside it" {
    try expect_no_direct_message(.seed, .silent);
    try expect_no_direct_message(.download, .silent);
}

test "tracker proxied stop: a refusing proxy delays no stop and nothing leaves outside it" {
    try expect_no_direct_message(.seed, .lost);
    try expect_no_direct_message(.download, .lost);
}

const CrowdProxy = struct {
    server: Io.net.Server,
    tracker: Io.net.IpAddress,
    silent: bool,
    group: Io.Group = .init,
    live: std.atomic.Value(u32) = .init(0),
    live_max: std.atomic.Value(u32) = .init(0),
    forwarded: std.atomic.Value(u32) = .init(0),

    fn serve(self: *CrowdProxy, io: Io) !void {
        while (true) {
            const stream = try self.server.accept(io);
            self.group.concurrent(io, hold, .{ self, io, stream }) catch |err| {
                stream.close(io);
                return err;
            };
        }
    }

    fn hold(self: *CrowdProxy, io: Io, stream: Io.net.Stream) void {
        defer stream.close(io);
        const live = self.live.fetchAdd(1, .acq_rel) + 1;
        defer _ = self.live.fetchSub(1, .acq_rel);
        _ = self.live_max.fetchMax(live, .acq_rel);
        self.relay(io, stream) catch {};
    }

    fn relay(self: *CrowdProxy, io: Io, stream: Io.net.Stream) !void {
        if (self.silent) {
            var bytes: [64]u8 = undefined;
            while (true) try read_exact(io, stream, bytes[0..1]);
        }
        var handshake: [10]u8 = undefined;
        try read_exact(io, stream, handshake[0..3]);
        try write_all(io, stream, "\x05\x00");
        try read_exact(io, stream, &handshake);
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
        defer socket.close(io);
        var reply: [10]u8 = .{ 5, 0, 0, 1, 127, 0, 0, 1, 0, 0 };
        std.mem.writeInt(u16, reply[8..10], socket.address.getPort(), .big);
        try write_all(io, stream, &reply);
        var client: ?Io.net.IpAddress = null;
        while (!proxy.udp_relay.control_lost(io, stream)) {
            var bytes: [512]u8 = undefined;
            const message = socket.receiveTimeout(io, bytes[10..], .{ .duration = .{
                .clock = .awake,
                .raw = .fromMilliseconds(2),
            } }) catch |err| if (err == error.Timeout) continue else return err;
            if (!message.from.eql(&self.tracker)) {
                client = message.from;
                try socket.sendTimeout(io, &self.tracker, message.data[10..], io_timeout);
                _ = self.forwarded.fetchAdd(1, .acq_rel);
                continue;
            }
            bytes[0..8].* = .{ 0, 0, 0, 1, 127, 0, 0, 1 };
            std.mem.writeInt(u16, bytes[8..10], self.tracker.getPort(), .big);
            const answer = bytes[0 .. 10 + message.data.len];
            try socket.sendTimeout(io, &(client orelse return), answer, io_timeout);
        }
    }
};

fn read_exact(io: Io, stream: Io.net.Stream, output: []u8) !void {
    var count: usize = 0;
    while (count < output.len) {
        var slices = [_][]u8{output[count..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, io_timeout);
        const received = (try result.net_read).data_len;
        if (received == 0) return error.EndOfStream;
        count += received;
    }
}

const Crowd = struct { arrived: u32, direct: u32, connections_max: u32, close_ms: i64 };

fn stop_crowd(silent: bool) !Crowd {
    const io = testing_io;
    var tracker: farewell_test.SlowUdpTracker = try .init(io, 20);
    defer tracker.deinit(io);
    var tracker_task = try io.concurrent(farewell_test.SlowUdpTracker.serve, .{ &tracker, io });
    defer _ = tracker_task.cancel(io) catch {};
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var relay: CrowdProxy = .{
        .server = try local.listen(io, .{ .kernel_backlog = 128 }),
        .tracker = tracker.socket.address,
        .silent = silent,
    };
    defer relay.server.deinit(io);
    defer relay.group.cancel(io);
    var relay_task = try io.concurrent(CrowdProxy.serve, .{ &relay, io });
    defer _ = relay_task.cancel(io) catch {};
    const board = try farewell_test.open_board();
    defer farewell_test.free_board(board);
    const started_ms = now_ms(io);
    board.begin_close(io, farewell.quiet_ms_default);
    for (0..crowd_torrents) |index| {
        const request: farewell.Udp = .{
            .options = .{
                .address = tracker.socket.address,
                .info_hash = farewell_test.hash_of(@intCast(index)),
                .peer_id = @splat(2),
                .port = 6881,
                .left_bytes = 0,
                .uploaded_bytes = index,
                .event = .stopped,
            },
            .config = .{
                .address = relay.server.socket.address,
                .policy = .{ .kind = .socks5, .udp_associate = true },
            },
        };
        try std.testing.expect(board.send(io, .{
            .request = .{ .udp = request },
            .tracker = 1,
            .budget_ms = 1000,
        }));
    }
    _ = board.close(io);
    return .{
        .arrived = tracker.arrivals.total(),
        .direct = tracker.received.load(.acquire) -| relay.forwarded.load(.acquire),
        .connections_max = relay.live_max.load(.acquire),
        .close_ms = now_ms(io) - started_ms,
    };
}

test "tracker proxied stop: 300 torrents share few proxy connections and all totals arrive" {
    const crowd = try stop_crowd(false);
    errdefer std.debug.print("{any}\n", .{crowd});
    try std.testing.expectEqual(@as(u32, crowd_torrents), crowd.arrived);
    try std.testing.expectEqual(@as(u32, 0), crowd.direct);
    try std.testing.expect(crowd.connections_max < crowd_connections_seen_max);
    try std.testing.expect(crowd.close_ms < farewell.close_ms_max);
}

test "tracker proxied stop: 300 torrents behind a silent proxy share one time limit" {
    const crowd = try stop_crowd(true);
    errdefer std.debug.print("{any}\n", .{crowd});
    try std.testing.expectEqual(@as(u32, 0), crowd.arrived);
    try std.testing.expectEqual(@as(u32, 0), crowd.direct);
    try std.testing.expect(crowd.connections_max < crowd_connections_seen_max);
    try std.testing.expect(crowd.close_ms < close_ms_max);
}
