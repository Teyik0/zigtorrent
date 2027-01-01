const std = @import("std");
const Io = std.Io;
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const discovery = @import("../session/discovery.zig");
const announcer = @import("announcer.zig");
const race = @import("race.zig");
const reputation = @import("reputation.zig");
const http_gate = @import("http_gate.zig");
const tiers = @import("tiers.zig");
const monitor_module = @import("monitor.zig");
const farewell = @import("farewell.zig");
const script = @import("download_lifecycle_test.zig");
const places_test = @import("http_gate_test.zig");

const body_plain = "d8:intervali1800e5:peers0:e";
const accept_ms_max = 60_000;
const wait_ms_max = 8000;
const counted_ms = 700;

fn timeout_ms(ms: i64) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(ms) } };
}

pub fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

pub const Load = struct {
    open: std.atomic.Value(u32) = .init(0),
    open_max: std.atomic.Value(u32) = .init(0),
    order: std.atomic.Value(u32) = .init(0),

    fn enter(self: *Load) u32 {
        const current = self.open.fetchAdd(1, .acq_rel) + 1;
        _ = self.open_max.fetchMax(current, .acq_rel);
        return self.order.fetchAdd(1, .acq_rel);
    }

    fn leave(self: *Load) void {
        _ = self.open.fetchSub(1, .acq_rel);
    }
};

pub const CountTracker = struct {
    server: Io.net.Server,
    delay_ms: i64 = 0,
    silent: std.atomic.Value(bool) = .init(false),
    load: ?*Load = null,
    body: []const u8 = body_plain,
    group: Io.Group = .init,
    open: std.atomic.Value(u32) = .init(0),
    open_max: std.atomic.Value(u32) = .init(0),
    started: std.atomic.Value(u32) = .init(0),
    stopped: std.atomic.Value(u32) = .init(0),
    arrival_order: std.atomic.Value(u32) = .init(0),
    started_ms: std.atomic.Value(i64) = .init(0),
    started_gap_ms: std.atomic.Value(i64) = .init(0),
    arrival_ms: std.atomic.Value(i64) = .init(0),

    fn init(io: Io) !CountTracker {
        return init_at(io, .{ .ip4 = .loopback(0) });
    }

    fn init_at(io: Io, address: Io.net.IpAddress) !CountTracker {
        return .{ .server = try address.listen(io, .{ .kernel_backlog = 512 }) };
    }

    fn deinit(self: *CountTracker, io: Io) void {
        self.group.cancel(io);
        self.server.deinit(io);
    }

    fn url(self: *const CountTracker, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "http://{f}/announce", .{self.server.socket.address});
    }

    fn url_path(self: *const CountTracker, output: []u8, path: []const u8) ![]const u8 {
        return std.fmt.bufPrint(output, "http://{f}{s}", .{ self.server.socket.address, path });
    }

    fn serve(self: *CountTracker, io: Io) anyerror!void {
        while (true) {
            const stream = try tcp_deadline.accept(io, &self.server, timeout_ms(accept_ms_max));
            self.group.concurrent(io, handle, .{ self, io, stream }) catch |err| {
                stream.close(io);
                return err;
            };
        }
    }

    fn handle(self: *CountTracker, io: Io, stream: Io.net.Stream) void {
        var bytes: [2048]u8 = undefined;
        const length = script.read_head(io, stream, &bytes) catch {
            stream.close(io);
            return;
        };
        const head = bytes[0..length];
        self.enter();
        self.arrival_ms.store(now_ms(io), .release);
        var counted = true;
        defer if (counted) self.leave();
        defer stream.close(io);
        const stopped = script.contains(head, "event=stopped");
        if (stopped) {
            _ = self.stopped.fetchAdd(1, .acq_rel);
        } else if (script.contains(head, "event=started")) {
            const current_ms = now_ms(io);
            const before_ms = self.started_ms.swap(current_ms, .acq_rel);
            self.started_gap_ms.store(current_ms - before_ms, .release);
            _ = self.started.fetchAdd(1, .acq_rel);
        }
        if (self.silent.load(.acquire) and !stopped) {
            io.sleep(.fromMilliseconds(counted_ms), .awake) catch return;
            self.leave();
            counted = false;
            hold(io, stream);
            return;
        }
        if (self.delay_ms > 0) io.sleep(.fromMilliseconds(self.delay_ms), .awake) catch return;
        var output: [512]u8 = undefined;
        const reply = std.fmt.bufPrint(
            &output,
            "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
            .{ self.body.len, self.body },
        ) catch return;
        self.leave();
        counted = false;
        script.write_all(io, stream, reply) catch {};
    }

    fn enter(self: *CountTracker) void {
        const current = self.open.fetchAdd(1, .acq_rel) + 1;
        _ = self.open_max.fetchMax(current, .acq_rel);
        if (self.load) |load| self.arrival_order.store(load.enter(), .release);
    }

    fn leave(self: *CountTracker) void {
        _ = self.open.fetchSub(1, .acq_rel);
        if (self.load) |load| load.leave();
    }
};

fn hold(io: Io, stream: Io.net.Stream) void {
    var buffer: [64]u8 = undefined;
    while (true) {
        var slices = [_][]u8{&buffer};
        const result = io.operate(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }) catch return;
        const received = result.net_read catch return;
        if (received.data_len == 0) return;
    }
}

pub const AddOptions = struct {
    body: []const u8 = body_plain,
    address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
};

pub const Farm = struct {
    trackers: []CountTracker,
    serving: []Io.Future(anyerror!void),
    url_bytes: [][128]u8,
    urls: [][]const u8,
    opened: usize = 0,

    pub fn init(count: usize) !Farm {
        const trackers = try std.testing.allocator.alloc(CountTracker, count);
        errdefer std.testing.allocator.free(trackers);
        const serving = try std.testing.allocator.alloc(Io.Future(anyerror!void), count);
        errdefer std.testing.allocator.free(serving);
        const url_bytes = try std.testing.allocator.alloc([128]u8, count);
        errdefer std.testing.allocator.free(url_bytes);
        const urls = try std.testing.allocator.alloc([]const u8, count);
        errdefer std.testing.allocator.free(urls);
        return .{
            .trackers = trackers,
            .serving = serving,
            .url_bytes = url_bytes,
            .urls = urls,
        };
    }

    pub fn add(self: *Farm, io: Io, load: ?*Load, silent: bool, delay_ms: i64) !void {
        return self.add_options(io, load, silent, delay_ms, .{});
    }

    pub fn add_options(
        self: *Farm,
        io: Io,
        load: ?*Load,
        silent: bool,
        delay_ms: i64,
        options: AddOptions,
    ) !void {
        const index = self.opened;
        const tracker = &self.trackers[index];
        tracker.* = try CountTracker.init_at(io, options.address);
        errdefer tracker.deinit(io);
        tracker.silent.store(silent, .release);
        tracker.delay_ms = delay_ms;
        tracker.load = load;
        tracker.body = options.body;
        self.urls[index] = try tracker.url(&self.url_bytes[index]);
        self.serving[index] = try io.concurrent(CountTracker.serve, .{ tracker, io });
        self.opened += 1;
    }

    pub fn destroy(self: *Farm, io: Io) void {
        for (self.trackers[0..self.opened], self.serving[0..self.opened]) |*tracker, *future| {
            _ = future.cancel(io) catch {};
            tracker.deinit(io);
        }
        std.testing.allocator.free(self.trackers);
        std.testing.allocator.free(self.serving);
        std.testing.allocator.free(self.url_bytes);
        std.testing.allocator.free(self.urls);
        self.opened = 0;
    }
};

const Harness = struct {
    workspace: announcer.Workspace,
    monitor: monitor_module.Monitor,
    uploaded: std.atomic.Value(u64),
    table: race.Table,
    gate: http_gate.Gate,
    task: announcer.Task,
    resolver: discovery.Source,

    fn create(io: Io) !*Harness {
        const harness = try std.testing.allocator.create(Harness);
        errdefer std.testing.allocator.destroy(harness);
        in_place.assign_defaults(announcer.Workspace, &harness.workspace);
        harness.monitor = .{};
        harness.uploaded = .init(0);
        harness.table = try .init(std.heap.page_allocator);
        harness.table.head_start_ms = 100;
        harness.gate = .{ .race = &harness.table };
        harness.task = .{
            .io = io,
            .workspace = &harness.workspace,
            .monitor = &harness.monitor,
            .uploaded_bytes = &harness.uploaded,
            .info_hash = @splat(1),
            .peer_id = @splat(2),
            .address = .{ .ip4 = .loopback(6881) },
            .timeout_ms = 1000,
            .key = 3,
            .network = .{ .limits = .{ .gate = &harness.gate } },
        };
        harness.resolver = .{ .workspace = &harness.workspace.resolver };
        return harness;
    }

    fn destroy(self: *Harness) void {
        self.table.deinit(std.heap.page_allocator);
        std.testing.allocator.destroy(self);
    }

    fn run(self: *Harness) !?u32 {
        return announcer.test_round(self.task, &self.resolver);
    }
};

const RaceTorrent = struct {
    task: announcer.Task,
    monitor: monitor_module.Monitor,
    workspace: announcer.Workspace,
    uploaded: std.atomic.Value(u64),
    resolver: discovery.Source,
    failure: ?anyerror,

    fn init(
        self: *RaceTorrent,
        index: usize,
        urls: []const []const u8,
        gate: *http_gate.Gate,
    ) void {
        in_place.assign_defaults(announcer.Workspace, &self.workspace);
        self.failure = null;
        self.uploaded = .init(index);
        self.monitor = .{};
        for (urls, 0..) |url, tier| {
            self.workspace.catalog.entries[tier] = .{ .tier = @intCast(tier), .url = url };
        }
        self.workspace.catalog.len = @intCast(urls.len);
        self.resolver = .{ .workspace = &self.workspace.resolver };
        self.task = .{
            .io = testing_io,
            .workspace = &self.workspace,
            .monitor = &self.monitor,
            .uploaded_bytes = &self.uploaded,
            .info_hash = @splat(1),
            .peer_id = @splat(2),
            .address = .{ .ip4 = .loopback(6881) },
            .timeout_ms = 1000,
            .key = 3,
            .fanout = .{ .announce_to_all_trackers = true, .announce_to_all_tiers = true },
            .network = .{ .limits = .{ .gate = gate } },
        };
        std.mem.writeInt(u64, self.task.info_hash[0..8], index, .big);
    }

    fn run(self: *RaceTorrent) void {
        _ = announcer.test_round(self.task, &self.resolver) catch |err| {
            self.failure = err;
        };
    }
};

const RoundState = struct {
    task: announcer.Task,
    resolver: discovery.Source,
    failure: ?anyerror = null,
};

fn run_round(state: *RoundState) anyerror!void {
    _ = announcer.test_round(state.task, &state.resolver) catch |err| {
        state.failure = err;
        return err;
    };
}

fn started_total(trackers: []const CountTracker) u32 {
    var total: u32 = 0;
    for (trackers) |*tracker| total += tracker.started.load(.acquire);
    return total;
}

fn stopped_total(trackers: []const CountTracker) u32 {
    var total: u32 = 0;
    for (trackers) |*tracker| total += tracker.stopped.load(.acquire);
    return total;
}

pub fn wait_open_started(
    io: Io,
    load: *const Load,
    trackers: []const CountTracker,
    count: u32,
) !void {
    const start_ms = now_ms(io);
    while (now_ms(io) - start_ms < wait_ms_max) {
        const open = load.open.load(.acquire);
        if (open == count and started_total(trackers) == count) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestUnexpectedResult;
}

pub fn wait_stopped(io: Io, trackers: []const CountTracker, count: u32) !void {
    const start_ms = now_ms(io);
    while (now_ms(io) - start_ms < wait_ms_max) {
        if (stopped_total(trackers) == count) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestUnexpectedResult;
}

pub fn open_board() !*farewell.Board {
    const board = try std.testing.allocator.create(farewell.Board);
    errdefer std.testing.allocator.destroy(board);
    board.* = try .init(std.heap.page_allocator);
    return board;
}

pub fn free_board(board: *farewell.Board) void {
    board.deinit(std.heap.page_allocator);
    std.testing.allocator.destroy(board);
}

fn same_tier_both_answer(io: Io) !void {
    var load: Load = .{};
    var farm = try Farm.init(2);
    defer farm.destroy(io);
    try farm.add(io, &load, false, 300);
    try farm.add(io, &load, false, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.workspace.catalog.len = 2;
    for (farm.urls, 0..) |url, index| {
        harness.workspace.catalog.entries[index] = .{ .tier = 0, .url = url };
    }
    try std.testing.expectEqual(@as(?u32, 1800), try harness.run());
    try std.testing.expectEqualStrings(farm.urls[0], harness.workspace.catalog.entries[0].url);
    try std.testing.expectEqualStrings(farm.urls[1], harness.workspace.catalog.entries[1].url);
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
}

fn same_tier_second_only(io: Io) !void {
    var load: Load = .{};
    var farm = try Farm.init(2);
    defer farm.destroy(io);
    try farm.add(io, &load, true, 0);
    try farm.add(io, &load, false, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.workspace.catalog.len = 2;
    for (farm.urls, 0..) |url, index| {
        harness.workspace.catalog.entries[index] = .{ .tier = 0, .url = url };
    }
    try std.testing.expectEqual(@as(?u32, 1800), try harness.run());
    try std.testing.expectEqualStrings(farm.urls[1], harness.workspace.catalog.entries[0].url);
    try std.testing.expectEqualStrings(farm.urls[0], harness.workspace.catalog.entries[1].url);
    try std.testing.expectEqual(@as(u32, 1), farm.trackers[0].started.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), farm.trackers[1].started.load(.acquire));
}

fn fanout_overlap(io: Io, fanout: tiers.Fanout) !void {
    var load: Load = .{};
    var farm = try Farm.init(8);
    defer farm.destroy(io);
    for (0..8) |_| try farm.add(io, &load, true, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.task.fanout = fanout;
    harness.workspace.catalog.len = 8;
    for (farm.urls, 0..) |url, index| {
        harness.workspace.catalog.entries[index] = .{ .tier = @intCast(index), .url = url };
    }
    try std.testing.expectEqual(@as(?u32, null), try harness.run());
    try std.testing.expectEqual(@as(u32, race.crowd_max), load.open_max.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), load.open.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
}

test "tracker race: ten silent trackers then a live one start it in under five seconds" {
    const io = testing_io;
    var load: Load = .{};
    var farm = try Farm.init(11);
    defer farm.destroy(io);
    for (0..10) |_| try farm.add(io, &load, true, 0);
    try farm.add(io, &load, false, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.workspace.catalog.len = 11;
    for (farm.urls, 0..) |url, index| {
        harness.workspace.catalog.entries[index] = .{ .tier = @intCast(index), .url = url };
    }
    const start_ms = now_ms(io);
    try std.testing.expectEqual(@as(?u32, 1800), try harness.run());
    const live = &farm.trackers[10];
    try std.testing.expectEqual(@as(u32, 1), live.started.load(.acquire));
    const started_ms = live.started_ms.load(.acquire);
    try std.testing.expect(started_ms != 0);
    try std.testing.expect(started_ms - start_ms < 5000);
    for (farm.trackers[0..10]) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
    }
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

test "tracker race: a late answer counts until the round ends" {
    const io = testing_io;
    var load: Load = .{};
    var farm = try Farm.init(2);
    defer farm.destroy(io);
    try farm.add(io, &load, false, 400);
    try farm.add(io, &load, false, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.workspace.catalog.len = 2;
    harness.workspace.catalog.entries[0] = .{ .tier = 0, .url = farm.urls[0] };
    harness.workspace.catalog.entries[1] = .{ .tier = 1, .url = farm.urls[1] };
    try std.testing.expectEqual(@as(?u32, 1800), try harness.run());
    for (farm.trackers) |*tracker| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
        try std.testing.expectEqual(@as(u32, 0), tracker.stopped.load(.acquire));
    }
    try std.testing.expectEqual(@as(usize, 2), harness.workspace.live_records().len);
    for (harness.workspace.live_records()) |record| {
        try std.testing.expect(record.started);
        try std.testing.expectEqual(@as(u8, 0), record.failed_rounds);
        try std.testing.expectEqual(@as(u32, 0), record.status.failures);
    }
    try std.testing.expectEqual(@as(u32, 0), harness.monitor.snapshot().failures);
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

test "tracker race: in one tier the earlier listed tracker wins when both answer" {
    try same_tier_both_answer(testing_io);
    try same_tier_second_only(testing_io);
}

test "tracker race: never more than three requests in flight for one torrent" {
    try fanout_overlap(testing_io, .{});
    try fanout_overlap(testing_io, .{
        .announce_to_all_tiers = true,
        .announce_to_all_trackers = true,
    });
}

test "tracker race: never more than 32 attempts for the engine" {
    const io = testing_io;
    const allocator = std.heap.page_allocator;
    var live = try places_test.LiveTracker.init(io);
    defer live.deinit(io);
    var live_future = try io.concurrent(places_test.LiveTracker.serve, .{ &live, io });
    defer _ = live_future.cancel(io) catch {};
    var silent: [3]Io.net.Server = undefined;
    var opened: usize = 0;
    defer for (silent[0..opened]) |*server| server.deinit(io);
    var url_bytes: [4][128]u8 = undefined;
    var urls: [4][]const u8 = undefined;
    urls[0] = try live.url(&url_bytes[0]);
    for (&silent, url_bytes[1..], urls[1..]) |*server, *bytes, *url| {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        server.* = try loopback.listen(io, .{ .kernel_backlog = 512 });
        opened += 1;
        url.* = try std.fmt.bufPrint(bytes, "http://{f}/announce", .{server.socket.address});
    }
    const harness = try Harness.create(io);
    defer harness.destroy();
    const torrents = try allocator.alloc(RaceTorrent, places_test.torrents_count);
    defer allocator.free(torrents);
    for (torrents, 0..) |*torrent, index| torrent.init(index, &urls, &harness.gate);
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (torrents) |*torrent| try group.concurrent(io, RaceTorrent.run, .{torrent});
    try group.await(io);
    for (torrents, 0..) |*torrent, index| {
        try std.testing.expectEqual(@as(?anyerror, null), torrent.failure);
        try std.testing.expect(live.arrivals[index].load(.acquire) != 0);
    }
    try std.testing.expect(harness.table.active_max <= race.attempts_max);
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
}

test "tracker race: a private torrent never has two requests in flight" {
    const io = testing_io;
    var load: Load = .{};
    var farm = try Farm.init(4);
    defer farm.destroy(io);
    for (0..4) |_| try farm.add(io, &load, true, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.task.private = true;
    harness.workspace.catalog.len = 4;
    for (farm.urls, 0..) |url, index| {
        harness.workspace.catalog.entries[index] = .{ .tier = @intCast(index), .url = url };
    }
    try std.testing.expectEqual(@as(?u32, null), try harness.run());
    try std.testing.expectEqual(@as(u32, 1), load.open_max.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), load.open.load(.acquire));
    for (farm.trackers, 0..) |*tracker, index| {
        try std.testing.expectEqual(@as(u32, 1), tracker.started.load(.acquire));
        const order = tracker.arrival_order.load(.acquire);
        try std.testing.expectEqual(@as(u32, @intCast(index)), order);
    }
}

test "tracker race: two URLs of the same host and port are never in flight together" {
    const io = testing_io;
    var load: Load = .{};
    var farm = try Farm.init(1);
    defer farm.destroy(io);
    try farm.add(io, &load, true, 0);
    const tracker = &farm.trackers[0];
    var a_bytes: [128]u8 = undefined;
    var b_bytes: [128]u8 = undefined;
    const a_url = try tracker.url_path(&a_bytes, "/a/announce");
    const b_url = try tracker.url_path(&b_bytes, "/b/announce");
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.workspace.catalog.len = 2;
    harness.workspace.catalog.entries[0] = .{ .tier = 0, .url = a_url };
    harness.workspace.catalog.entries[1] = .{ .tier = 1, .url = b_url };
    try std.testing.expectEqual(@as(?u32, null), try harness.run());
    try std.testing.expectEqual(@as(u32, 1), tracker.open_max.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), load.open_max.load(.acquire));
    try std.testing.expectEqual(@as(u32, 2), tracker.started.load(.acquire));
}

test "tracker race: a full table asks one after the other" {
    const io = testing_io;
    var load: Load = .{};
    var farm = try Farm.init(3);
    defer farm.destroy(io);
    try farm.add(io, &load, true, 0);
    try farm.add(io, &load, true, 0);
    try farm.add(io, &load, false, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    var held: [race.attempts_max]*race.Attempt = undefined;
    for (&held) |*attempt| {
        attempt.* = harness.table.claim(io) orelse return error.TestUnexpectedResult;
    }
    defer for (held) |attempt| harness.table.release(io, attempt);
    harness.workspace.catalog.len = 3;
    for (farm.urls, 0..) |url, index| {
        harness.workspace.catalog.entries[index] = .{ .tier = @intCast(index), .url = url };
    }
    try std.testing.expectEqual(@as(?u32, 1800), try harness.run());
    try std.testing.expectEqual(@as(u32, 1), load.open_max.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), load.open.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), farm.trackers[0].started.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), farm.trackers[1].started.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), farm.trackers[2].started.load(.acquire));
}

test "tracker race: a stop with three requests in flight stops each asked tracker once" {
    const io = testing_io;
    var load: Load = .{};
    var farm = try Farm.init(4);
    defer farm.destroy(io);
    for (0..4) |_| try farm.add(io, &load, true, 0);
    const board = try open_board();
    errdefer {
        _ = board.close(io);
        free_board(board);
    }
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.gate.farewells = board;
    harness.workspace.catalog.len = 4;
    for (farm.urls, 0..) |url, index| {
        harness.workspace.catalog.entries[index] = .{ .tier = @intCast(index), .url = url };
    }
    var state: RoundState = .{ .task = harness.task, .resolver = harness.resolver };
    var future = try io.concurrent(run_round, .{&state});
    defer _ = future.cancel(io) catch {};
    try wait_open_started(io, &load, farm.trackers, race.crowd_max);
    _ = future.cancel(io) catch {};
    try std.testing.expectEqual(@as(?anyerror, error.Canceled), state.failure);
    announcer.test_stop(harness.task);
    try wait_stopped(io, farm.trackers, race.crowd_max);
    for (farm.trackers, 0..) |*tracker, index| {
        const expected: u32 = if (index < race.crowd_max) 1 else 0;
        try std.testing.expectEqual(expected, tracker.started.load(.acquire));
        try std.testing.expectEqual(expected, tracker.stopped.load(.acquire));
    }
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
    try std.testing.expectEqual(@as(u32, 0), board.close(io));
    free_board(board);
}

test "tracker race: a proven tracker is asked without the table" {
    const io = testing_io;
    var load: Load = .{};
    var farm = try Farm.init(2);
    defer farm.destroy(io);
    try farm.add(io, &load, false, 0);
    try farm.add(io, &load, true, 0);
    const harness = try Harness.create(io);
    defer harness.destroy();
    harness.workspace.catalog.len = 2;
    for (farm.urls, 0..) |url, index| {
        harness.workspace.catalog.entries[index] = .{ .tier = @intCast(index), .url = url };
    }
    const tracker = reputation.of_text(farm.urls[0]).?;
    harness.gate.trackers.answered(tracker, now_ms(io));
    try std.testing.expectEqual(@as(?u32, 1800), try harness.run());
    try std.testing.expectEqual(@as(u32, 0), harness.table.active_max);
    try std.testing.expectEqual(@as(u32, 0), harness.table.active);
    try std.testing.expectEqual(@as(u32, 1), farm.trackers[0].started.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), farm.trackers[1].started.load(.acquire));
}
