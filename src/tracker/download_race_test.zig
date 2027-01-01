const std = @import("std");
const Io = std.Io;
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const lifecycle = @import("download_lifecycle.zig");
const discovery = @import("../session/discovery.zig");
const peer_inbox = @import("../session/peer_inbox.zig");
const monitor_module = @import("monitor.zig");
const progress_module = @import("../session/progress.zig");
const http_gate = @import("http_gate.zig");
const http_url = @import("http_url.zig");
const tiers = @import("tiers.zig");
const race = @import("race.zig");
const reputation = @import("reputation.zig");
const places_test = @import("http_gate_test.zig");
const helpers = @import("race_test.zig");

const head_start_ms: i64 = 100;
const time_limit_ms: u32 = 1000;
const wait_ms_max: i64 = 8000;
const listening_port: u16 = 6881;
const peer_body_prefix = "d8:intervali1800e5:peers6:";

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

const Harness = struct {
    workspace: lifecycle.Workspace,
    monitor: monitor_module.Monitor,
    progress: progress_module.Progress,
    inbox_records: peer_inbox.Records,
    inbox: peer_inbox.Inbox,
    source_workspace: discovery.Workspace,
    table: race.Table,
    gate: http_gate.Gate,
    service: lifecycle.Service,

    fn create(io: Io) !*Harness {
        const harness = try std.testing.allocator.create(Harness);
        errdefer std.testing.allocator.destroy(harness);
        in_place.assign_defaults(lifecycle.Workspace, &harness.workspace);
        harness.monitor = .{};
        harness.progress = .{};
        harness.inbox = .{ .records = &harness.inbox_records };
        harness.table = try race.Table.init(std.heap.page_allocator);
        harness.table.head_start_ms = head_start_ms;
        harness.gate = .{ .race = &harness.table };
        harness.service = .{
            .io = io,
            .workspace = &harness.workspace,
            .peer_inbox = &harness.inbox,
            .monitor = &harness.monitor,
            .progress = &harness.progress,
            .info_hash = @splat(1),
            .peer_id = @splat(2),
            .key = 3,
            .deadline_ms = now_ms(io) + wait_ms_max,
            .timeout_ms = time_limit_ms,
            .fanout = .{},
            .listen_port = listening_port,
            .network = .{ .limits = .{ .gate = &harness.gate } },
        };
        return harness;
    }

    fn destroy(self: *Harness) void {
        self.service.stop();
        self.table.deinit(std.heap.page_allocator);
        std.testing.allocator.destroy(self);
    }
};

fn create_context(io: Io) discovery.Context {
    return .{
        .listening_port = listening_port,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .key = 3,
        .deadline_ms = now_ms(io) + wait_ms_max,
        .operation_timeout_ms = time_limit_ms,
    };
}

fn attach_source(source: *discovery.Source, harness: *Harness) void {
    source.tracking = &harness.service;
    source.peer_inbox = &harness.inbox;
    source.fanout = .{};
    source.network.limits.gate = &harness.gate;
}

fn catalog_of(urls: []const []const u8) !tiers.Catalog {
    var catalog: tiers.Catalog = .{};
    for (urls, 0..) |url, index| try catalog.append(url, @intCast(index));
    return catalog;
}

fn peer_body(buffer: []u8, peer: Io.net.IpAddress) ![]const u8 {
    const ip4 = switch (peer) {
        .ip4 => |value| value,
        .ip6 => return error.TestUnexpectedResult,
    };
    @memcpy(buffer[0..peer_body_prefix.len], peer_body_prefix);
    @memcpy(buffer[peer_body_prefix.len..][0..4], &ip4.bytes);
    std.mem.writeInt(u16, buffer[peer_body_prefix.len + 4 ..][0..2], ip4.port, .big);
    buffer[peer_body_prefix.len + 6] = 'e';
    return buffer[0 .. peer_body_prefix.len + 7];
}

fn inbox_has(io: Io, inbox: *peer_inbox.Inbox, address: Io.net.IpAddress) !bool {
    var revision: u64 = 0;
    var addresses: [peer_inbox.peers_max]Io.net.IpAddress = undefined;
    const copied = try inbox.copy_since(io, &revision, &addresses);
    for (copied) |item| if (item.eql(&address)) return true;
    return false;
}

fn wait_inbox(io: Io, inbox: *peer_inbox.Inbox, address: Io.net.IpAddress) !void {
    const start_ms = now_ms(io);
    while (now_ms(io) - start_ms < wait_ms_max) {
        if (try inbox_has(io, inbox, address)) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestUnexpectedResult;
}

fn wait_open(io: Io, load: *const helpers.Load, count: u32) !void {
    const start_ms = now_ms(io);
    while (now_ms(io) - start_ms < wait_ms_max) {
        if (load.open.load(.acquire) == count) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestUnexpectedResult;
}

fn admit_started(
    harness: *Harness,
    address: Io.net.IpAddress,
    url: []const u8,
    tier: u8,
) !*lifecycle.Record {
    const record = try harness.workspace.admit(.{
        .address = address,
        .http_url = try http_url.parse(url),
        .port = listening_port,
        .left_bytes = 1,
        .url = url,
        .tier = tier,
        .tracker_index = tier,
    });
    record.started = true;
    record.started_attempted = true;
    record.working = true;
    return record;
}

const BatchRunner = struct {
    source: *discovery.Source,
    context: discovery.Context,
    failure: ?anyerror = null,
    batch: ?discovery.Batch = null,

    fn run(self: *BatchRunner) void {
        self.batch = self.source.next_batch(testing_io, self.context) catch |err| {
            self.failure = err;
            return;
        };
    }
};

test "tracker race: a download first announces reach a live tracker after ten silent ones" {
    const io = testing_io;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(6100) };
    var body_buffer: [64]u8 = undefined;
    const body = try peer_body(&body_buffer, peer);
    var load: helpers.Load = .{};
    var farm = try helpers.Farm.init(11);
    defer farm.destroy(io);
    for (0..10) |_| try farm.add(io, &load, true, 0);
    try farm.add_options(io, &load, false, 0, .{ .body = body });
    const harness = try Harness.create(io);
    defer harness.destroy();
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    const start_ms = now_ms(io);
    const batch = (try source.next_batch(io, create_context(io))) orelse
        return error.TestUnexpectedResult;
    try std.testing.expect(now_ms(io) - start_ms < 5000);
    try std.testing.expectEqual(@as(usize, 1), batch.end - batch.start);
    try std.testing.expect(source.peers()[batch.start].eql(&peer));
    for (farm.trackers[0..10]) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
    try std.testing.expectEqual(@as(u32, 1), farm.trackers[10].started.load(.acquire));
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

test "tracker race: a download counts a late first answer after a fast tracker" {
    const io = testing_io;
    const peer_a: Io.net.IpAddress = .{ .ip4 = .loopback(6201) };
    const peer_b: Io.net.IpAddress = .{ .ip4 = .loopback(6202) };
    var body_a_buffer: [64]u8 = undefined;
    var body_b_buffer: [64]u8 = undefined;
    const body_a = try peer_body(&body_a_buffer, peer_a);
    const body_b = try peer_body(&body_b_buffer, peer_b);
    var farm = try helpers.Farm.init(2);
    defer farm.destroy(io);
    try farm.add_options(io, null, false, 400, .{ .body = body_a });
    try farm.add_options(io, null, false, 0, .{ .body = body_b });
    const harness = try Harness.create(io);
    defer harness.destroy();
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    const batch = (try source.next_batch(io, create_context(io))) orelse
        return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 1), batch.end - batch.start);
    try std.testing.expect(source.peers()[batch.start].eql(&peer_b));
    var loop = (try harness.service.start()) orelse return error.TestUnexpectedResult;
    defer loop.cancel(io);
    try wait_inbox(io, &harness.inbox, peer_a);
    loop.cancel(io);
    const records = harness.workspace.live_records();
    try std.testing.expectEqual(@as(usize, 2), records.len);
    for (records) |record| try std.testing.expect(record.started);
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
        try std.testing.expectEqual(@as(u32, 0), tracker.stopped.load(.acquire));
    }
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

test "tracker race: a download first announces never have more than three in flight" {
    const io = testing_io;
    var load: helpers.Load = .{};
    var farm = try helpers.Farm.init(8);
    defer farm.destroy(io);
    for (0..8) |_| try farm.add(io, &load, true, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    const result = try source.next_batch(io, create_context(io));
    try std.testing.expectEqual(@as(?discovery.Batch, null), result);
    try wait_open(io, &load, 0);
    try std.testing.expectEqual(@as(u32, race.crowd_max), load.open_max.load(.acquire));
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

test "tracker race: a download tick re-announces after the head start" {
    const io = testing_io;
    var farm = try helpers.Farm.init(2);
    defer farm.destroy(io);
    try farm.add(io, null, false, 0);
    try farm.add(io, null, false, 0);
    farm.trackers[0].silent.store(true, .release);
    const harness = try Harness.create(io);
    defer harness.destroy();
    _ = try admit_started(harness, farm.trackers[0].server.socket.address, farm.urls[0], 0);
    _ = try admit_started(harness, farm.trackers[1].server.socket.address, farm.urls[1], 1);
    try std.testing.expect(harness.monitor.queue_reannounce(io));
    const finish_ms = now_ms(io) + wait_ms_max;
    while (farm.trackers[1].arrival_ms.load(.acquire) == 0) {
        try std.testing.expect(now_ms(io) < finish_ms);
        const call_start = now_ms(io);
        try harness.service.refresh_waiting(now_ms(io) + @as(i64, time_limit_ms));
        try std.testing.expect(now_ms(io) - call_start < 500);
        try io.sleep(.fromMilliseconds(2), .awake);
    }
    const first_ms = farm.trackers[0].arrival_ms.load(.acquire);
    const second_ms = farm.trackers[1].arrival_ms.load(.acquire);
    try std.testing.expect(first_ms != 0);
    const delta = second_ms - first_ms;
    try std.testing.expect(delta >= head_start_ms / 2);
    try std.testing.expect(delta < @as(i64, time_limit_ms) / 2);
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

test "tracker race: a private download asks one tracker at a time in tier order" {
    const io = testing_io;
    var load: helpers.Load = .{};
    var farm = try helpers.Farm.init(4);
    defer farm.destroy(io);
    for (0..4) |_| try farm.add(io, &load, true, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    source.private_torrent = true;
    harness.service.private = true;
    const result = try source.next_batch(io, create_context(io));
    try std.testing.expectEqual(@as(?discovery.Batch, null), result);
    try wait_open(io, &load, 0);
    try std.testing.expectEqual(@as(u32, 1), load.open_max.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), harness.table.active_max);
    for (farm.trackers, 0..) |*tracker, index| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
        const order = tracker.arrival_order.load(.acquire);
        try std.testing.expectEqual(@as(u32, @intCast(index)), order);
    }
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

test "tracker race: a stop hands three download first announces to the farewell board" {
    const io = testing_io;
    var load: helpers.Load = .{};
    var farm = try helpers.Farm.init(4);
    defer farm.destroy(io);
    for (0..4) |_| try farm.add(io, &load, true, 0);
    const board = try helpers.open_board();
    errdefer {
        _ = board.close(io);
        helpers.free_board(board);
    }
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.gate.farewells = board;
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    var runner: BatchRunner = .{ .source = &source, .context = create_context(io) };
    var future = try io.concurrent(BatchRunner.run, .{&runner});
    defer future.cancel(io);
    try helpers.wait_open_started(io, &load, farm.trackers, race.crowd_max);
    future.cancel(io);
    try std.testing.expectEqual(@as(?anyerror, error.Canceled), runner.failure);
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
    try std.testing.expectEqual(@as(u32, 0), board.close(io));
    try helpers.wait_stopped(io, farm.trackers, race.crowd_max);
    for (farm.trackers, 0..) |*tracker, index| {
        const expected: u32 = if (index < race.crowd_max) 1 else 0;
        try std.testing.expectEqual(expected, tracker.started.load(.acquire));
        try std.testing.expectEqual(expected, tracker.stopped.load(.acquire));
    }
    helpers.free_board(board);
}

test "tracker race: a stop of two download re-announces stops each tracker once" {
    const io = testing_io;
    var load: helpers.Load = .{};
    var farm = try helpers.Farm.init(2);
    defer farm.destroy(io);
    for (0..2) |_| try farm.add(io, &load, true, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    _ = try admit_started(harness, farm.trackers[0].server.socket.address, farm.urls[0], 0);
    _ = try admit_started(harness, farm.trackers[1].server.socket.address, farm.urls[1], 1);
    try std.testing.expect(harness.monitor.queue_reannounce(io));
    const finish_ms = now_ms(io) + wait_ms_max;
    while (load.open.load(.acquire) != 2) {
        try std.testing.expect(now_ms(io) < finish_ms);
        try harness.service.refresh_waiting(now_ms(io) + @as(i64, time_limit_ms));
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
    try helpers.wait_stopped(io, farm.trackers, 2);
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 0), tracker.started.load(.acquire));
        try std.testing.expectEqual(@as(u32, 1), tracker.stopped.load(.acquire));
    }
}

test "tracker race: a download retries the second address after the first refuses" {
    const io = testing_io;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(6801) };
    var body_buffer: [64]u8 = undefined;
    const body = try peer_body(&body_buffer, peer);
    var farm = try helpers.Farm.init(2);
    defer farm.destroy(io);
    const ipv6: Io.net.IpAddress = .{ .ip6 = .loopback(0) };
    try farm.add_options(io, null, false, 0, .{ .body = body, .address = ipv6 });
    try farm.add(io, null, true, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    var url_bytes: [128]u8 = undefined;
    const localhost_url = try std.fmt.bufPrint(
        &url_bytes,
        "http://localhost:{d}/announce",
        .{farm.trackers[0].server.socket.address.getPort()},
    );
    var urls: [2][]const u8 = .{ localhost_url, farm.urls[1] };
    const catalog = try catalog_of(urls[0..]);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    const batch = (try source.next_batch(io, create_context(io))) orelse
        return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 1), batch.end - batch.start);
    try std.testing.expect(source.peers()[batch.start].eql(&peer));
    try std.testing.expectEqual(@as(u32, 1), farm.trackers[0].started.load(.acquire));
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

test "tracker race: a download with a full table asks the live tracker one at a time" {
    const io = testing_io;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(6901) };
    var body_buffer: [64]u8 = undefined;
    const body = try peer_body(&body_buffer, peer);
    var load: helpers.Load = .{};
    var farm = try helpers.Farm.init(3);
    defer farm.destroy(io);
    try farm.add(io, &load, true, 0);
    try farm.add(io, &load, true, 0);
    try farm.add_options(io, &load, false, 0, .{ .body = body });
    const harness = try Harness.create(io);
    defer harness.destroy();
    var held: [race.attempts_max]*race.Attempt = undefined;
    var claimed: usize = 0;
    var held_live = true;
    errdefer {
        if (held_live) for (held[0..claimed]) |attempt| harness.table.release(io, attempt);
    }
    for (&held) |*attempt| {
        attempt.* = harness.table.claim_download(io) orelse
            return error.TestUnexpectedResult;
        claimed += 1;
    }
    try std.testing.expectEqual(@as(?*race.Attempt, null), harness.table.claim_download(io));
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    const batch = (try source.next_batch(io, create_context(io))) orelse
        return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 1), batch.end - batch.start);
    try std.testing.expect(source.peers()[batch.start].eql(&peer));
    try wait_open(io, &load, 0);
    try std.testing.expectEqual(@as(u32, 1), load.open_max.load(.acquire));
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
    for (held) |attempt| harness.table.release(io, attempt);
    held_live = false;
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

fn walk_again(
    io: Io,
    harness: *Harness,
    source: *discovery.Source,
    first: discovery.TrackerMask,
) !?discovery.Batch {
    var context = create_context(io);
    context.operation_timeout_ms = harness.service.timeout_ms;
    context.deadline_ms = harness.service.deadline_ms;
    attach_source(source, harness);
    try source.replay_trackers(io, context, first);
    return source.next_batch(io, context);
}

fn walk_every_tier(
    io: Io,
    harness: *Harness,
    source: *discovery.Source,
) !?discovery.Batch {
    attach_source(source, harness);
    source.fanout = null;
    var context = create_context(io);
    context.deadline_ms = harness.service.deadline_ms;
    try source.replay_trackers(io, context, 7);
    return source.next_batch(io, context);
}

fn expect_waiting(io: Io, harness: *Harness, farm: *const helpers.Farm, failed: usize) !void {
    const records = harness.service.workspace.live_records();
    for (farm.trackers[0..failed], farm.urls[0..failed]) |*tracker, url| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
        for (records) |*record| {
            if (!std.mem.eql(u8, record.query.?.url, url)) continue;
            try std.testing.expect(record.schedule.next_ms > now_ms(io) + 5000);
            break;
        } else return error.TestUnexpectedResult;
    }
}

fn expect_answer_first(waiting: bool) !void {
    const io = testing_io;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(7002) };
    var body_buffer: [64]u8 = undefined;
    const body = try peer_body(&body_buffer, peer);
    var farm = try helpers.Farm.init(4);
    defer farm.destroy(io);
    for (0..3) |_| try farm.add(io, null, true, 0);
    try farm.add_options(io, null, false, 5 * head_start_ms, .{ .body = body });
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.service.timeout_ms = 3000;
    harness.service.deadline_ms = now_ms(io) + 60_000;
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    source.wait_for_peers = waiting;
    const batch = (try walk_again(io, harness, &source, 15)) orelse
        return error.TestUnexpectedResult;
    try std.testing.expect(source.peers()[batch.start].eql(&peer));
    const live = &farm.trackers[3];
    try std.testing.expect(now_ms(io) - live.started_ms.load(.acquire) < 2000);
    try std.testing.expectEqual(@as(u32, 1), live.started.load(.acquire));
    try expect_waiting(io, harness, &farm, 1);
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
    harness.service.stop();
}

test "tracker race: a walk takes the answer at once and asks no failed tracker again" {
    for ([_]bool{ true, false }) |waiting| try expect_answer_first(waiting);
}

fn expect_private_walk(waiting: bool) !void {
    const io = testing_io;
    var load: helpers.Load = .{};
    var farm = try helpers.Farm.init(3);
    defer farm.destroy(io);
    try farm.add_options(io, &load, false, 0, .{ .body = "d14:failure reason2:noe" });
    try farm.add(io, &load, true, 0);
    try farm.add(io, &load, false, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.service.private = true;
    harness.service.deadline_ms = now_ms(io) + 60_000;
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    source.private_torrent = true;
    source.wait_for_peers = waiting;
    try std.testing.expectEqual(
        @as(?discovery.Batch, null),
        try walk_every_tier(io, harness, &source),
    );
    if (waiting) try expect_waiting(io, harness, &farm, 2);
    for (farm.trackers, [3]u32{ 2, 2, 1 }) |*tracker, count| {
        const expected = if (waiting) 1 else count;
        try std.testing.expectEqual(expected, tracker.started.load(.acquire));
    }
    if (waiting) for (farm.trackers, 0..) |*tracker, index| {
        const order = tracker.arrival_order.load(.acquire);
        try std.testing.expectEqual(@as(u32, @intCast(index)), order);
    };
    harness.service.stop();
}

test "tracker race: a private download that waits leaves failed trackers to their schedule" {
    try expect_private_walk(true);
}

test "tracker race: a private download that ends without peers asks failed trackers again" {
    try expect_private_walk(false);
}

test "tracker race: a private download asks a tracker again that had no free place" {
    const io = testing_io;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(7004) };
    var body_buffer: [64]u8 = undefined;
    const body = try peer_body(&body_buffer, peer);
    var farm = try helpers.Farm.init(2);
    defer farm.destroy(io);
    try farm.add_options(io, null, false, 0, .{ .body = body });
    try farm.add(io, null, false, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.service.private = true;
    harness.service.deadline_ms = now_ms(io) + 60_000;
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    source.private_torrent = true;
    source.wait_for_peers = true;
    var context = create_context(io);
    context.deadline_ms = harness.service.deadline_ms;
    harness.gate.configure(io, 1);
    const held = try harness.gate.enter(io, 99, .none);
    try source.replay_trackers(io, context, 1);
    try std.testing.expect(source.last_error == error.TrackerDeferred);
    try std.testing.expectEqual(@as(u32, 0), farm.trackers[0].started.load(.acquire));
    harness.gate.leave(io, held, .unclear);
    const batch = (try source.next_batch(io, context)) orelse return error.TestUnexpectedResult;
    try std.testing.expect(source.peers()[batch.start].eql(&peer));
    try std.testing.expectEqual(@as(u32, 1), farm.trackers[0].started.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), farm.trackers[1].started.load(.acquire));
    harness.service.stop();
}

test "tracker race: a failed obfuscated tracker is not repeated and its plain URL stays unasked" {
    const io = testing_io;
    var farm = try helpers.Farm.init(2);
    defer farm.destroy(io);
    try farm.add_options(io, null, false, 0, .{ .body = "d14:failure reason2:noe" });
    try farm.add(io, null, false, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.service.deadline_ms = now_ms(io) + 60_000;
    var plain_bytes: [128]u8 = undefined;
    const plain = try std.fmt.bufPrint(&plain_bytes, "{s}/plain", .{farm.urls[0]});
    harness.service.network.obfuscated_urls = farm.urls[0..1];
    const catalog = try catalog_of(&.{ farm.urls[0], plain, farm.urls[1] });
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    try source.set_network(harness.service.network);
    source.wait_for_peers = true;
    try std.testing.expectEqual(
        @as(?discovery.Batch, null),
        try walk_every_tier(io, harness, &source),
    );
    try std.testing.expectEqual(@as(usize, 3), source.trackers_len);
    try std.testing.expectEqual(@as(discovery.TrackerMask, 1), source.obfuscated_failures);
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
    harness.service.stop();
}

test "tracker race: a tracker never asked does not wait behind a failed one" {
    const io = testing_io;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(7003) };
    var body_buffer: [64]u8 = undefined;
    const body = try peer_body(&body_buffer, peer);
    var farm = try helpers.Farm.init(4);
    defer farm.destroy(io);
    try farm.add_options(io, null, false, 0, .{ .body = "d14:failure reason2:noe" });
    for (0..2) |_| try farm.add(io, null, true, 0);
    try farm.add_options(io, null, false, 0, .{ .body = body });
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.service.timeout_ms = 3000;
    harness.service.deadline_ms = now_ms(io) + 60_000;
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    source.wait_for_peers = true;
    const start_ms = now_ms(io);
    const batch = (try walk_again(io, harness, &source, 7)) orelse
        return error.TestUnexpectedResult;
    try std.testing.expect(now_ms(io) - start_ms < 2000);
    try std.testing.expect(source.peers()[batch.start].eql(&peer));
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
    harness.service.stop();
}

test "tracker race: a download leaves trackers that all failed to their schedule" {
    const io = testing_io;
    var farm = try helpers.Farm.init(4);
    defer farm.destroy(io);
    for (0..4) |_| try farm.add(io, null, true, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.service.deadline_ms = now_ms(io) + 60_000;
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    source.wait_for_peers = true;
    try std.testing.expectEqual(
        @as(?discovery.Batch, null),
        try walk_again(io, harness, &source, 15),
    );
    try harness.service.refresh_waiting(harness.service.deadline_ms);
    try expect_waiting(io, harness, &farm, 4);
    harness.service.stop();
}

test "tracker race: a download replay with three silent trackers and one live is fast" {
    const io = testing_io;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(7001) };
    var body_buffer: [64]u8 = undefined;
    const body = try peer_body(&body_buffer, peer);
    var farm = try helpers.Farm.init(4);
    defer farm.destroy(io);
    for (0..3) |_| try farm.add(io, null, true, 0);
    try farm.add_options(io, null, false, 0, .{ .body = body });
    const harness = try Harness.create(io);
    defer harness.destroy();
    const catalog = try catalog_of(farm.urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    const mask: discovery.TrackerMask = 15;
    const start_ms = now_ms(io);
    try source.replay_trackers(io, create_context(io), mask);
    try std.testing.expect(now_ms(io) - start_ms < 2000);
    const finish_ms = now_ms(io) + wait_ms_max;
    while (true) {
        if (try inbox_has(io, &harness.inbox, peer)) break;
        try std.testing.expect(now_ms(io) < finish_ms);
        try harness.service.refresh_waiting(now_ms(io) + @as(i64, time_limit_ms));
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    harness.service.stop();
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

const Sharing = enum { several, private, single };
const Shared = struct { asked: [2]bool, elapsed_ms: i64 };
const SharedOptions = struct {
    sharing: Sharing = .several,
    raced: bool = true,
    first_silent: bool = false,
    second_body: ?[]const u8 = null,
    second_delay_ms: i64 = 0,
};

fn asked_with_a_full_share(options: SharedOptions) !Shared {
    const io = testing_io;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(7101) };
    var body_buffer: [64]u8 = undefined;
    const body = try peer_body(&body_buffer, peer);
    var farm = try helpers.Farm.init(2);
    defer farm.destroy(io);
    try farm.add_options(io, null, options.first_silent, 0, .{ .body = body });
    const second_body = options.second_body orelse body;
    try farm.add_options(io, null, false, options.second_delay_ms, .{ .body = second_body });
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.gate.configure(io, 8);
    harness.service.timeout_ms = 3000;
    if (!options.raced) harness.gate.race = null;
    const tracker = reputation.of_text(farm.urls[0]).?;
    var held: [2]http_gate.Place = undefined;
    for (&held) |*place| place.* = try harness.gate.enter_shared(io, tracker, 10);
    defer for (held) |place| harness.gate.leave(io, place, .unclear);
    const count: usize = if (options.sharing == .single) 1 else 2;
    const catalog = try catalog_of(farm.urls[0..count]);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    source.private_torrent = options.sharing == .private;
    harness.service.private = source.private_torrent;
    var context = create_context(io);
    context.operation_timeout_ms = 3000;
    const start_ms = now_ms(io);
    const batch = (try source.next_batch(io, context)) orelse return error.TestUnexpectedResult;
    const elapsed_ms = now_ms(io) - start_ms;
    try std.testing.expect(source.peers()[batch.start].eql(&peer));
    harness.service.stop();
    return .{ .elapsed_ms = elapsed_ms, .asked = .{
        farm.trackers[0].started.load(.acquire) != 0,
        farm.trackers[1].started.load(.acquire) != 0,
    } };
}

test "tracker places: only a public download with another tracker leaves a full share" {
    for ([_]bool{ true, false }) |raced| {
        const several = try asked_with_a_full_share(.{ .raced = raced });
        try std.testing.expectEqual([2]bool{ false, true }, several.asked);
        const private = try asked_with_a_full_share(.{ .raced = raced, .sharing = .private });
        try std.testing.expectEqual([2]bool{ true, false }, private.asked);
        const single = try asked_with_a_full_share(.{ .raced = raced, .sharing = .single });
        try std.testing.expectEqual([2]bool{ true, false }, single.asked);
    }
}

test "tracker places: a download asks a tracker without a free place again after the others" {
    for ([_]bool{ true, false }) |raced| {
        const refusal = "d14:failure reason2:noe";
        const shared = try asked_with_a_full_share(.{ .raced = raced, .second_body = refusal });
        try std.testing.expectEqual([2]bool{ true, true }, shared.asked);
    }
}

test "tracker places: a download does not ask again while another tracker may still answer" {
    const shared = try asked_with_a_full_share(.{ .first_silent = true, .second_delay_ms = 1300 });
    try std.testing.expectEqual([2]bool{ false, true }, shared.asked);
    try std.testing.expect(shared.elapsed_ms < 2500);
}

fn asked_over_udp_with_a_full_share(options: SharedOptions) ![2]bool {
    const io = testing_io;
    var trackers: [2]places_test.LiveUdpTracker = undefined;
    trackers[0] = try .init(io);
    defer trackers[0].deinit(io);
    trackers[1] = try .init(io);
    defer trackers[1].deinit(io);
    var first = try io.concurrent(places_test.LiveUdpTracker.serve, .{ &trackers[0], io });
    defer _ = first.cancel(io) catch {};
    var second = try io.concurrent(places_test.LiveUdpTracker.serve, .{ &trackers[1], io });
    defer _ = second.cancel(io) catch {};
    var url_bytes: [2][128]u8 = undefined;
    var urls: [2][]const u8 = undefined;
    for (&trackers, &url_bytes, &urls) |*tracker, *bytes, *url| url.* = try tracker.url(bytes);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.gate.configure(io, 8);
    if (!options.raced) harness.gate.race = null;
    const tracker = reputation.of_text(urls[0]).?;
    var held: [2]http_gate.Place = undefined;
    for (&held) |*place| place.* = try harness.gate.enter_udp(io, tracker, 10);
    defer for (held) |place| harness.gate.leave(io, place, .unclear);
    const catalog = try catalog_of(urls[0..if (options.sharing == .single) 1 else 2]);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    attach_source(&source, harness);
    source.private_torrent = options.sharing == .private;
    harness.service.private = source.private_torrent;
    var context = create_context(io);
    context.operation_timeout_ms = 3000;
    const batch = (try source.next_batch(io, context)) orelse return error.TestUnexpectedResult;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(7101) };
    try std.testing.expect(source.peers()[batch.start].eql(&peer));
    const asked: [2]bool = .{
        trackers[0].announces.load(.acquire) != 0,
        trackers[1].announces.load(.acquire) != 0,
    };
    harness.service.stop();
    return asked;
}

test "tracker places: a public download with another tracker leaves a busy UDP tracker" {
    for ([_]bool{ true, false }) |raced| {
        const several = try asked_over_udp_with_a_full_share(.{ .raced = raced });
        try std.testing.expectEqual([2]bool{ false, true }, several);
        const private = try asked_over_udp_with_a_full_share(.{
            .raced = raced,
            .sharing = .private,
        });
        try std.testing.expectEqual([2]bool{ true, false }, private);
        const single = try asked_over_udp_with_a_full_share(.{
            .raced = raced,
            .sharing = .single,
        });
        try std.testing.expectEqual([2]bool{ true, false }, single);
    }
}

test "tracker race: a download asks no UDP tracker twice" {
    const io = testing_io;
    var trackers: [4]places_test.LiveUdpTracker = undefined;
    var serving: [4]Io.Future(anyerror!void) = undefined;
    var opened: usize = 0;
    defer for (trackers[0..opened], serving[0..opened]) |*tracker, *future| {
        _ = future.cancel(io) catch {};
        tracker.deinit(io);
    };
    var url_bytes: [4][128]u8 = undefined;
    var urls: [4][]const u8 = undefined;
    for (&trackers, &serving, &url_bytes, &urls, 0..) |*tracker, *future, *bytes, *url, index| {
        tracker.* = try .init(io);
        errdefer tracker.deinit(io);
        tracker.silent = index < 3;
        tracker.delay_ms = 5 * head_start_ms;
        url.* = try tracker.url(bytes);
        future.* = try io.concurrent(places_test.LiveUdpTracker.serve, .{ tracker, io });
        opened += 1;
    }
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.service.timeout_ms = 3000;
    harness.service.deadline_ms = now_ms(io) + 60_000;
    const catalog = try catalog_of(&urls);
    var source = try discovery.Source.init_catalog(catalog, &harness.source_workspace, &.{});
    defer source.deinit(io);
    source.wait_for_peers = true;
    const batch = (try walk_again(io, harness, &source, 15)) orelse
        return error.TestUnexpectedResult;
    const peer: Io.net.IpAddress = .{ .ip4 = .loopback(7101) };
    try std.testing.expect(source.peers()[batch.start].eql(&peer));
    for (&trackers) |*tracker|
        try std.testing.expectEqual(@as(u32, 1), tracker.connects.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), trackers[3].announces.load(.acquire));
    harness.service.stop();
}
