const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const in_place = @import("../io/in_place.zig");
const lifecycle = @import("download_lifecycle.zig");
const http_url = @import("http_url.zig");
const tiers = @import("tiers.zig");
const monitor_module = @import("monitor.zig");
const tracker_status = @import("tracker_status.zig");
const progress_module = @import("../session/progress.zig");
const peer_inbox = @import("../session/peer_inbox.zig");
const alerts = @import("../session/alerts.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");

const requests_max = 8;
const request_bytes_max = 2048;

pub const ScriptHttpTracker = struct {
    server: Io.net.Server,
    bodies: []const []const u8,
    requests: [requests_max][request_bytes_max]u8 = undefined,
    request_lens: [requests_max]usize = @splat(0),
    served: usize = 0,

    pub fn init(io: Io, bodies: []const []const u8) !ScriptHttpTracker {
        std.debug.assert(bodies.len <= requests_max);
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .server = try loopback.listen(io, .{ .kernel_backlog = 4 }), .bodies = bodies };
    }

    pub fn serve(self: *ScriptHttpTracker, io: Io) !void {
        for (self.bodies, 0..) |body, index| {
            const stream = try tcp_deadline.accept(io, &self.server, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) },
            });
            defer stream.close(io);
            self.request_lens[index] = try read_head(io, stream, &self.requests[index]);
            self.served = index + 1;
            var output: [1024]u8 = undefined;
            const response = try std.fmt.bufPrint(
                &output,
                "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
                .{ body.len, body },
            );
            try write_all(io, stream, response);
        }
    }

    pub fn request(self: *const ScriptHttpTracker, index: usize) []const u8 {
        return self.requests[index][0..self.request_lens[index]];
    }

    pub fn url(self: *const ScriptHttpTracker, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "http://{f}/announce", .{self.server.socket.address});
    }
};

pub fn read_head(io: Io, stream: Io.net.Stream, output: []u8) !usize {
    var count: usize = 0;
    while (count < output.len) {
        var slices = [_][]u8{output[count..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) } });
        const received = try result.net_read;
        if (received.data_len == 0) return error.EndOfStream;
        count += received.data_len;
        if (std.mem.indexOf(u8, output[0..count], "\r\n\r\n") != null) return count;
    }
    return error.BufferTooSmall;
}

pub fn write_all(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    var sent: usize = 0;
    while (sent < bytes.len) {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{bytes[sent..]},
        } }, .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(2000) } });
        const count = try result.net_write;
        if (count == 0) return error.EndOfStream;
        sent += count;
    }
}

pub fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

pub const Harness = struct {
    workspace: lifecycle.Workspace,
    monitor: monitor_module.Monitor,
    progress: progress_module.Progress,
    inbox: peer_inbox.Inbox,
    inbox_records: peer_inbox.Records,
    queue: alerts.Queue,
    sink: alerts.Sink,
    statuses: [lifecycle.records_max]lifecycle.Status,

    pub fn create(io: Io) !*Harness {
        const harness = try std.testing.allocator.create(Harness);
        in_place.assign_defaults(lifecycle.Workspace, &harness.workspace);
        harness.monitor = .{};
        harness.progress = .{};
        harness.inbox = .{ .records = &harness.inbox_records };
        harness.queue.reset();
        try harness.queue.configure(io, 64, alerts.mask_all);
        harness.sink = .{ .queue = &harness.queue, .handle = 9 };
        return harness;
    }

    pub fn destroy(self: *Harness) void {
        std.testing.allocator.destroy(self);
    }

    pub fn service(self: *Harness, io: Io) lifecycle.Service {
        return .{
            .io = io,
            .workspace = &self.workspace,
            .monitor = &self.monitor,
            .progress = &self.progress,
            .info_hash = @splat(1),
            .peer_id = @splat(2),
            .key = 0x01020304,
            .deadline_ms = now_ms(io) + 10000,
            .timeout_ms = 1000,
            .alert_sink = &self.sink,
        };
    }

    fn kinds(self: *Harness, io: Io, output: []alerts.Alert) []const alerts.Alert {
        return self.queue.pop(io, output).alerts;
    }
};

pub fn http_query(remote: *const ScriptHttpTracker, url: []const u8, tier: u8) !lifecycle.Query {
    return .{
        .address = remote.server.socket.address,
        .http_url = try http_url.parse(url),
        .port = 6881,
        .left_bytes = 1,
        .url = url,
        .tier = tier,
        .tracker_index = tier,
    };
}

test "download tracker parity: warning tracker id min interval failure and status" {
    const io = testing_io;
    var remote = try ScriptHttpTracker.init(io, &.{
        "d8:intervali1800e12:min intervali600e5:peers0:10:tracker id4:tid7" ++
            "15:warning message4:slowe",
        "d14:failure reason6:bannede",
        "d8:intervali60e5:peers0:e",
    });
    defer remote.server.deinit(io);
    var future = try io.concurrent(ScriptHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const harness = try Harness.create(io);
    defer harness.destroy();
    const service = harness.service(io);
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url(&url_bytes);
    const query = try http_query(&remote, url, 0);
    const started_ms = now_ms(io);
    try std.testing.expect((try service.query(query)) == .success);
    const first = (try service.statuses(&harness.statuses))[0];
    try std.testing.expectEqualStrings(url, first.url);
    try std.testing.expectEqual(tracker_status.MessageKind.warning, first.entry.message_kind);
    try std.testing.expectEqualStrings("slow", first.entry.message_bytes());
    try std.testing.expectEqualStrings("tid7", first.entry.tracker_id_bytes());
    try std.testing.expect(first.working);
    try std.testing.expect(first.next_announce_ms >= started_ms + 1800 * 1000);
    try std.testing.expect(first.min_announce_ms >= started_ms + 600 * 1000);
    try std.testing.expect((try service.next_announce_ms()).? == first.next_announce_ms);
    try harness.monitor.request_reannounce(io);
    try service.refresh_waiting(now_ms(io) + 5000);
    const deferred = (try service.statuses(&harness.statuses))[0];
    try std.testing.expectEqual(first.min_announce_ms, deferred.next_announce_ms);
    try std.testing.expectEqual(@as(usize, 1), remote.served);
    try std.testing.expect((try service.query(query)) == .failure);
    try std.testing.expect(contains(remote.request(1), "&trackerid=tid7"));
    try std.testing.expect(!contains(remote.request(1), "event="));
    const failed = (try service.statuses(&harness.statuses))[0];
    try std.testing.expectEqual(tracker_status.MessageKind.failure, failed.entry.message_kind);
    try std.testing.expectEqualStrings("banned", failed.entry.message_bytes());
    try std.testing.expect(!failed.working);
    service.stop();
    try future.await(io);
    try std.testing.expect(contains(remote.request(2), "event=stopped"));
    try std.testing.expect(contains(remote.request(2), "&trackerid=tid7"));
    var output: [8]alerts.Alert = undefined;
    var replies: [8]alerts.Alert = undefined;
    var announces: usize = 0;
    var replies_len: usize = 0;
    for (harness.kinds(io, &output)) |alert| {
        if (alert.kind == .tracker_announce) {
            announces += 1;
            continue;
        }
        replies[replies_len] = alert;
        replies_len += 1;
    }
    const posted = replies[0..replies_len];
    try std.testing.expectEqual(@as(usize, 2), announces);
    try std.testing.expectEqual(@as(usize, 4), posted.len);
    try std.testing.expectEqual(alerts.Kind.tracker_reply, posted[0].kind);
    try std.testing.expectEqual(alerts.Kind.trackerid, posted[1].kind);
    try std.testing.expectEqual(alerts.Kind.tracker_warning, posted[2].kind);
    try std.testing.expectEqual(alerts.Kind.tracker_error, posted[3].kind);
    try std.testing.expectEqualStrings("TrackerFailure", posted[3].error_name);
    try std.testing.expectEqual(@as(u32, 9), posted[3].handle);
}

const TierCase = struct {
    fanout: tiers.Fanout,
    first: []const []const u8,
    second: []const []const u8,
    second_served: usize,
};

fn tier_case(case: TierCase) !void {
    const io = testing_io;
    var primary = try ScriptHttpTracker.init(io, case.first);
    defer primary.server.deinit(io);
    var backup = try ScriptHttpTracker.init(io, case.second);
    defer backup.server.deinit(io);
    var primary_future = try io.concurrent(ScriptHttpTracker.serve, .{ &primary, io });
    defer _ = primary_future.cancel(io) catch {};
    var backup_future = try io.concurrent(ScriptHttpTracker.serve, .{ &backup, io });
    defer _ = backup_future.cancel(io) catch {};
    const harness = try Harness.create(io);
    defer harness.destroy();
    var service = harness.service(io);
    service.fanout = case.fanout;
    var primary_bytes: [128]u8 = undefined;
    var backup_bytes: [128]u8 = undefined;
    const backup_url = try backup.url(&backup_bytes);
    const primary_url = try primary.url(&primary_bytes);
    _ = try service.query(try http_query(&backup, backup_url, 1));
    _ = try service.query(try http_query(&primary, primary_url, 0));
    for (harness.workspace.live_records()) |*record| record.schedule.next_ms = 0;
    try service.refresh_waiting(now_ms(io) + 5000);
    for (harness.workspace.live_records()) |*record| {
        if (record.query != null and record.working) record.schedule.next_ms = 0;
    }
    try service.refresh_waiting(now_ms(io) + 5000);
    const ordered = try service.statuses(&harness.statuses);
    try std.testing.expectEqual(@as(u8, 0), ordered[0].tier);
    try std.testing.expectEqualStrings(primary_url, ordered[0].url);
    try std.testing.expectEqual(case.second_served, backup.served);
    try std.testing.expectEqual(case.first.len, primary.served);
    for (harness.workspace.live_records()) |*record| record.started_attempted = false;
    service.stop();
}

test "download tracker parity: BEP 12 tiers announce only the first working tier" {
    const ok = "d8:intervali60e5:peers0:e";
    try tier_case(.{
        .fanout = .{},
        .first = &.{ ok, ok, ok },
        .second = &.{ok},
        .second_served = 1,
    });
}

test "download tracker parity: BEP 12 failure of the working tier fails over to the next" {
    const ok = "d8:intervali60e5:peers0:e";
    const bad = "d14:failure reason4:downe";
    try tier_case(.{
        .fanout = .{},
        .first = &.{ ok, bad },
        .second = &.{ ok, ok, ok },
        .second_served = 3,
    });
}

test "download tracker parity: announce_to_all_tiers announces every tier" {
    const ok = "d8:intervali60e5:peers0:e";
    try tier_case(.{
        .fanout = .{ .announce_to_all_tiers = true },
        .first = &.{ ok, ok, ok },
        .second = &.{ ok, ok, ok },
        .second_served = 3,
    });
}

test "download tracker parity: BEP 7 addresses peers6 numwant 200 and HTTP scrape" {
    const io = testing_io;
    const hash: [20]u8 = @splat(1);
    var remote = try ScriptHttpTracker.init(io, &.{
        "d8:intervali60e5:peers0:e",
        "d8:intervali60e5:peers0:6:peers618:\x20\x01\x0d\xb8\x00\x00\x00\x00" ++
            "\x00\x00\x00\x00\x00\x00\x00\x07\x1a\xe1e",
        "d5:filesd20:" ++ hash ++ "d8:completei4e10:downloadedi9e10:incompletei2eeee",
        "d8:intervali60e5:peers0:e",
    });
    defer remote.server.deinit(io);
    var future = try io.concurrent(ScriptHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    const harness = try Harness.create(io);
    defer harness.destroy();
    var service = harness.service(io);
    service.peer_inbox = &harness.inbox;
    service.network.addresses = .{ .ipv4 = .{ 198, 51, 100, 4 }, .ipv6 = @splat(0) };
    service.network.addresses.ipv6.?[15] = 9;
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url(&url_bytes);
    _ = try service.query(try http_query(&remote, url, 0));
    harness.workspace.records[0].schedule.next_ms = 0;
    try service.refresh_waiting(now_ms(io) + 5000);
    try std.testing.expect(contains(remote.request(0), "&ipv4=198.51.100.4"));
    try std.testing.expect(contains(remote.request(0), "&ipv6=0%3A0%3A0%3A0%3A0%3A0%3A0%3A9"));
    try std.testing.expect(contains(remote.request(1), "&numwant=200"));
    var revision: u64 = 0;
    const delivered = (try harness.inbox.next_since(io, &revision)).?;
    try std.testing.expect(delivered == .ip6);
    try std.testing.expectEqual(@as(u16, 6881), delivered.getPort());
    try std.testing.expectEqual(@as(u32, 1), try service.scrape_now(null));
    try std.testing.expect(contains(remote.request(2), "GET /scrape?info_hash="));
    const scraped = (try service.statuses(&harness.statuses))[0].entry.scrape.?;
    try std.testing.expectEqual(@as(u32, 4), scraped.complete);
    try std.testing.expectEqual(@as(u32, 9), harness.monitor.snapshot().swarm.?.downloaded);
    service.stop();
    try future.await(io);
}

const ScrapeUdpTracker = struct {
    socket: Io.net.Socket,
    connects: u32 = 0,
    announces: u32 = 0,
    scrapes: u32 = 0,

    fn serve(self: *ScrapeUdpTracker, io: Io, packets: usize) !void {
        for (0..packets) |_| {
            var bytes: [256]u8 = undefined;
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(3000) },
            });
            var response: [20]u8 = @splat(0);
            const action = std.mem.readInt(u32, message.data[8..12], .big);
            std.mem.writeInt(u32, response[0..4], action, .big);
            @memcpy(response[4..8], message.data[12..16]);
            switch (action) {
                0 => {
                    self.connects += 1;
                    std.mem.writeInt(u64, response[8..16], 77, .big);
                },
                1 => {
                    self.announces += 1;
                    std.mem.writeInt(u32, response[8..12], 60, .big);
                },
                else => {
                    self.scrapes += 1;
                    std.mem.writeInt(u32, response[8..12], 5, .big);
                    std.mem.writeInt(u32, response[12..16], 6, .big);
                    std.mem.writeInt(u32, response[16..20], 7, .big);
                },
            }
            try self.socket.sendTimeout(io, &message.from, &response, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }
};

test "download tracker parity: BEP 15 cached connection id serves announces and scrape" {
    const io = testing_io;
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var remote: ScrapeUdpTracker = .{
        .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(ScrapeUdpTracker.serve, .{ &remote, io, 5 });
    defer _ = future.cancel(io) catch {};
    const harness = try Harness.create(io);
    defer harness.destroy();
    var service = harness.service(io);
    service.scrape_interval_ms = lifecycle.scrape_interval_ms_min;
    _ = try service.query(.{
        .address = remote.socket.address,
        .port = 6881,
        .left_bytes = 1,
        .url = "udp://tracker.test/announce",
    });
    harness.workspace.records[0].schedule.next_ms = 0;
    try service.refresh_waiting(now_ms(io) + 5000);
    const deferred = (try service.statuses(&harness.statuses))[0];
    try std.testing.expect(deferred.entry.scrape == null);
    try std.testing.expect(deferred.entry.scrape_next_ms >= now_ms(io) + 59000);
    harness.workspace.records[0].status.scrape_next_ms = 0;
    try service.refresh_waiting(now_ms(io) + 5000);
    const status = (try service.statuses(&harness.statuses))[0];
    try std.testing.expectEqual(@as(u32, 6), status.entry.scrape.?.downloaded);
    try std.testing.expect(status.entry.scrape_next_ms >= now_ms(io) + 59000);
    service.stop();
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 1), remote.connects);
    try std.testing.expectEqual(@as(u32, 3), remote.announces);
    try std.testing.expectEqual(@as(u32, 1), remote.scrapes);
    var output: [8]alerts.Alert = undefined;
    var scrape_replies: usize = 0;
    for (harness.kinds(io, &output)) |alert| {
        if (alert.kind == .scrape_reply) scrape_replies += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), scrape_replies);
}

test "download tracker parity: options reject invalid scrape interval numwant and stop budget" {
    const io = testing_io;
    const harness = try Harness.create(io);
    defer harness.destroy();
    var service = harness.service(io);
    const query: lifecycle.Query = .{
        .address = .{ .ip4 = .loopback(6969) },
        .port = 6881,
        .left_bytes = 1,
    };
    service.scrape_interval_ms = 1;
    try std.testing.expectError(error.InvalidScrapeInterval, service.query(query));
    service.scrape_interval_ms = 0;
    service.num_want = -2;
    try std.testing.expectError(error.InvalidNumWant, service.query(query));
    service.num_want = lifecycle.num_want_default;
    service.stop_timeout_ms = 60001;
    try std.testing.expectError(error.InvalidTimeout, service.query(query));
    try std.testing.expectEqual(@as(i32, 200), lifecycle.num_want_default);
    try std.testing.expectEqual(@as(?i64, null), try service.next_announce_ms());
}

test "download tracker parity: IP filtered tracker is never contacted and stays unrecorded" {
    const io = testing_io;
    const ip_filter_controller = @import("../net/ip_filter_controller.zig");
    const ip_filter = @import("../net/ip_filter.zig");
    var remote = try ScriptHttpTracker.init(io, &.{"d8:intervali60e5:peers0:e"});
    defer remote.server.deinit(io);
    const filter = try std.testing.allocator.create(ip_filter_controller.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(ip_filter_controller.Controller, filter);
    const blocked = remote.server.socket.address;
    _ = try filter.configure(io, &.{try ip_filter.Range.addresses(blocked, blocked)});
    const harness = try Harness.create(io);
    defer harness.destroy();
    var service = harness.service(io);
    service.ip_filter = filter;
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url(&url_bytes);
    const query = try http_query(&remote, url, 0);
    try std.testing.expectError(error.TrackerBlocked, service.query(query));
    try std.testing.expectEqual(@as(usize, 0), (try service.statuses(&harness.statuses)).len);
    try std.testing.expect(http_client_retryable(error.TrackerBlocked));
    var accepted = true;
    _ = tcp_deadline.accept(io, &remote.server, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(200) },
    }) catch {
        accepted = false;
    };
    try std.testing.expect(!accepted);
    try std.testing.expectEqual(@as(usize, 0), remote.served);
    _ = try filter.configure(io, &.{});
    var future = try io.concurrent(ScriptHttpTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    try std.testing.expect((try service.query(query)) == .success);
    try std.testing.expectEqual(@as(usize, 1), remote.served);
}

fn http_client_retryable(err: anyerror) bool {
    return @import("http_client.zig").retryable(err);
}
