const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const farewell = @import("farewell.zig");
const tiers = @import("tiers.zig");
const http_client = @import("http_client.zig");
const http_url = @import("http_url.zig");
const client = @import("udp_client.zig");
const script = @import("download_lifecycle_test.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");

const messages_max = 320;
const journal_max = 32;
const body_plain = "d8:intervali1800e5:peers0:e";
const reply_plain = std.fmt.comptimePrint(
    "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
    .{ body_plain.len, body_plain },
);

const Arrivals = struct {
    seen: [messages_max]std.atomic.Value(bool) = @splat(.init(false)),
    count: std.atomic.Value(u32) = .init(0),

    fn record(self: *Arrivals, index: usize) void {
        if (index >= messages_max) return;
        if (!self.seen[index].swap(true, .acq_rel)) _ = self.count.fetchAdd(1, .acq_rel);
    }

    pub fn total(self: *const Arrivals) u32 {
        return self.count.load(.acquire);
    }
};

pub const SlowHttpTracker = struct {
    server: Io.net.Server,
    delay_ms: ?i64,
    started_delay_ms: i64 = 0,
    arrivals: Arrivals = .{},
    journal: [journal_max]std.atomic.Value(u8) = @splat(.init(0)),
    journal_len: std.atomic.Value(u32) = .init(0),
    started_ms: std.atomic.Value(i64) = .init(0),
    group: Io.Group = .init,

    pub fn init(io: Io, delay_ms: ?i64) !SlowHttpTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const server = try loopback.listen(io, .{ .kernel_backlog = 128 });
        return .{ .server = server, .delay_ms = delay_ms };
    }

    pub fn deinit(self: *SlowHttpTracker, io: Io) void {
        self.group.cancel(io);
        self.server.deinit(io);
    }

    pub fn serve(self: *SlowHttpTracker, io: Io) !void {
        while (true) {
            const stream = try tcp_deadline.accept(io, &self.server, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(20000) },
            });
            self.group.concurrent(io, reply, .{ self, io, stream }) catch |err| {
                stream.close(io);
                return err;
            };
        }
    }

    fn reply(self: *SlowHttpTracker, io: Io, stream: Io.net.Stream) void {
        defer stream.close(io);
        var bytes: [2048]u8 = undefined;
        const length = script.read_head(io, stream, &bytes) catch return;
        const index = number_after(bytes[0..length], "uploaded=") orelse return;
        if (!script.contains(bytes[0..length], "event=stopped")) {
            if (script.contains(bytes[0..length], "event=started")) {
                self.note('+');
                self.started_ms.store(now_ms(io), .release);
                io.sleep(.fromMilliseconds(self.started_delay_ms), .awake) catch return;
            }
            if (script.contains(bytes[0..length], "event=completed")) self.note('*');
            script.write_all(io, stream, reply_plain) catch {};
            return;
        }
        const delay_ms = self.delay_ms orelse {
            self.arrivals.record(index);
            self.note('-');
            _ = script.read_head(io, stream, &bytes) catch {};
            return;
        };
        io.sleep(.fromMilliseconds(delay_ms), .awake) catch return;
        self.arrivals.record(index);
        self.note('-');
        script.write_all(io, stream, reply_plain) catch {};
    }

    fn note(self: *SlowHttpTracker, event: u8) void {
        const index = self.journal_len.fetchAdd(1, .acq_rel);
        if (index < journal_max) self.journal[index].store(event, .release);
    }

    pub fn noted(self: *const SlowHttpTracker, output: *[journal_max]u8) []const u8 {
        const length = @min(self.journal_len.load(.acquire), journal_max);
        for (output[0..length], self.journal[0..length]) |*byte, *event| {
            byte.* = event.load(.acquire);
        }
        return output[0..length];
    }

    fn message(self: *const SlowHttpTracker, url: []const u8, index: u32) !farewell.Message {
        const tracker = farewell.Key.of(hash_of(index), url).tracker;
        return .{ .tracker = tracker, .budget_ms = 1000, .request = .{ .http = .{
            .address = self.server.socket.address,
            .url = try http_url.parse(url),
            .info_hash = hash_of(index),
            .peer_id = @splat(2),
            .port = 6881,
            .left_bytes = 0,
            .key = 3,
            .uploaded_bytes = index,
            .event = .stopped,
        } } };
    }

    pub fn url_changed(self: *const SlowHttpTracker, output: []u8) ![]const u8 {
        const address = self.server.socket.address;
        return std.fmt.bufPrint(output, "http://{f}/x/announce?passkey=2", .{address});
    }

    pub fn url_text(self: *const SlowHttpTracker, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "http://{f}/announce", .{self.server.socket.address});
    }
};

pub const TrackerPair = struct {
    silent: SlowHttpTracker,
    live: SlowHttpTracker,
    board: *farewell.Board,
    gate: http_client.Gate,
    tasks: Io.Group = .init,

    pub fn create(io: Io) !*TrackerPair {
        const pair = try std.testing.allocator.create(TrackerPair);
        errdefer std.testing.allocator.destroy(pair);
        const board = try open_board();
        errdefer free_board(board);
        board.silence_ms = 500;
        var silent = try SlowHttpTracker.init(io, null);
        errdefer silent.deinit(io);
        const live = try SlowHttpTracker.init(io, 0);
        pair.* = .{
            .silent = silent,
            .live = live,
            .board = board,
            .gate = .{ .farewells = board },
        };
        errdefer pair.live.deinit(io);
        errdefer pair.tasks.cancel(io);
        try pair.tasks.concurrent(io, serve, .{ &pair.silent, io });
        try pair.tasks.concurrent(io, serve, .{ &pair.live, io });
        return pair;
    }

    pub fn destroy(self: *TrackerPair, io: Io) void {
        _ = self.board.close(io);
        self.tasks.cancel(io);
        self.silent.deinit(io);
        self.live.deinit(io);
        free_board(self.board);
        std.testing.allocator.destroy(self);
    }

    fn serve(tracker: *SlowHttpTracker, io: Io) void {
        tracker.serve(io) catch {};
    }

    pub fn send_stopped(self: *TrackerPair, io: Io, index: u32) !void {
        for ([_]*SlowHttpTracker{ &self.live, &self.silent }) |tracker| {
            var bytes: [128]u8 = undefined;
            const url = try tracker.url_text(&bytes);
            try std.testing.expect(self.board.send(io, try tracker.message(url, index)));
        }
    }

    pub fn expect_live_first(self: *const TrackerPair) !void {
        for ([_]*const SlowHttpTracker{ &self.live, &self.silent }) |tracker| {
            var bytes: [journal_max]u8 = undefined;
            try std.testing.expectEqualStrings("-+", tracker.noted(&bytes));
        }
        const live_ms = self.live.started_ms.load(.acquire);
        try std.testing.expect(live_ms < self.silent.started_ms.load(.acquire));
    }
};

pub const SlowUdpTracker = struct {
    socket: Io.net.Socket,
    received: std.atomic.Value(u32) = .init(0),
    delay_ms: i64,
    arrivals: Arrivals = .{},
    group: Io.Group = .init,

    pub fn init(io: Io, delay_ms: i64) !SlowUdpTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
        return .{ .socket = socket, .delay_ms = delay_ms };
    }

    pub fn deinit(self: *SlowUdpTracker, io: Io) void {
        self.group.cancel(io);
        self.socket.close(io);
    }

    pub fn serve(self: *SlowUdpTracker, io: Io) !void {
        while (true) {
            var bytes: [256]u8 = undefined;
            const received = try self.socket.receiveTimeout(io, &bytes, .none);
            _ = self.received.fetchAdd(1, .acq_rel);
            if (received.data.len < 16) continue;
            var answer: [20]u8 = @splat(0);
            answer[0..4].* = received.data[8..12].*;
            answer[4..8].* = received.data[12..16].*;
            const announced = answer[3] == 1 and received.data.len >= 84;
            const stopped = announced and received.data[83] == 3;
            const index = if (stopped) std.mem.readInt(u64, received.data[72..80], .big) else null;
            try self.group.concurrent(io, reply, .{ self, io, received.from, answer, index });
        }
    }

    fn reply(
        self: *SlowUdpTracker,
        io: Io,
        address: Io.net.IpAddress,
        answer: [20]u8,
        index: ?u64,
    ) void {
        io.sleep(.fromMilliseconds(self.delay_ms), .awake) catch return;
        if (index) |value| self.arrivals.record(@intCast(value));
        const length: usize = if (answer[3] == 1) 20 else 16;
        self.socket.send(io, &address, answer[0..length]) catch {};
    }

    fn message(self: *const SlowUdpTracker, io: Io, index: u32) !farewell.Message {
        const address = self.socket.address;
        return .{ .tracker = 1, .budget_ms = 1000, .request = .{ .udp = .{
            .session = try client.Session.open(io, address, null, in_ms(io, 1000)),
            .options = .{
                .address = address,
                .info_hash = hash_of(index),
                .peer_id = @splat(2),
                .port = 6881,
                .left_bytes = 0,
                .uploaded_bytes = index,
                .event = .stopped,
            },
        } } };
    }
};

pub fn hash_of(index: u32) [20]u8 {
    var hash: [20]u8 = @splat(0x33);
    std.mem.writeInt(u32, hash[0..4], index, .big);
    return hash;
}

fn number_after(text: []const u8, name: []const u8) ?usize {
    const start = (std.mem.indexOf(u8, text, name) orelse return null) + name.len;
    const end = std.mem.indexOfNonePos(u8, text, start, "0123456789") orelse text.len;
    return std.fmt.parseInt(usize, text[start..end], 10) catch null;
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn in_ms(io: Io, duration_ms: i64) Io.Clock.Timestamp {
    return .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, now_ms(io) + duration_ms) * std.time.ns_per_ms),
    };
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

test "tracker farewell: 300 HTTP and 20 UDP messages all reach trackers that answer in 200 ms" {
    const io = testing_io;
    var http = try SlowHttpTracker.init(io, 200);
    defer http.deinit(io);
    var http_task = try io.concurrent(SlowHttpTracker.serve, .{ &http, io });
    defer _ = http_task.cancel(io) catch {};
    var udp = try SlowUdpTracker.init(io, 200);
    defer udp.deinit(io);
    var udp_task = try io.concurrent(SlowUdpTracker.serve, .{ &udp, io });
    defer _ = udp_task.cancel(io) catch {};
    var gate: http_client.Gate = .{ .active = 50 };
    const board = try open_board();
    defer free_board(board);
    var url_bytes: [128]u8 = undefined;
    const url = try http.url_text(&url_bytes);
    board.begin_close(io, farewell.quiet_ms_default);
    for (0..300) |index| {
        var message = try http.message(url, @intCast(index));
        message.request.http.limits.gate = &gate;
        try std.testing.expect(board.send(io, message));
    }
    for (0..20) |index| {
        try std.testing.expect(board.send(io, try udp.message(io, @intCast(index))));
    }
    try std.testing.expectEqual(@as(u32, 0), board.close(io));
    try std.testing.expectEqual(@as(u32, 300), http.arrivals.total());
    try std.testing.expectEqual(@as(u32, 20), udp.arrivals.total());
}

test "tracker farewell: 100 messages to a tracker that never answers share one time limit" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, null);
    defer remote.deinit(io);
    var task = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    const board = try open_board();
    defer free_board(board);
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    const start_ms = now_ms(io);
    board.begin_close(io, farewell.quiet_ms_default);
    for (0..100) |index| {
        try std.testing.expect(board.send(io, try remote.message(url, @intCast(index))));
    }
    _ = board.close(io);
    const waited_ms = now_ms(io) - start_ms;
    try std.testing.expect(waited_ms >= 900);
    try std.testing.expect(waited_ms < 4000);
    try std.testing.expect(!board.send(io, try remote.message(url, 1)));
}

test "tracker farewell: a full table makes the next message wait for a place and drops none" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, 200);
    defer remote.deinit(io);
    var task = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    const board = try open_board();
    defer free_board(board);
    const reserved = board.entries;
    defer board.entries = reserved;
    board.entries = reserved[0..2];
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    const start_ms = now_ms(io);
    for (0..7) |index| {
        try std.testing.expect(board.send(io, try remote.message(url, @intCast(index))));
    }
    try std.testing.expect(now_ms(io) - start_ms >= 400);
    board.wait_room(io);
    board.begin_close(io, farewell.quiet_ms_default);
    try std.testing.expectEqual(@as(u32, 0), board.close(io));
    try std.testing.expectEqual(@as(u32, 7), remote.arrivals.total());
}

test "tracker farewell: a torrent added again waits for its own message only" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, 300);
    defer remote.deinit(io);
    var task = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    const board = try open_board();
    defer free_board(board);
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    try std.testing.expect(board.send(io, try remote.message(url, 7)));
    try std.testing.expect(try board.wait_answered(io, .of(hash_of(8), url)) < 200);
    const elsewhere = "http://127.0.0.1:9/announce";
    try std.testing.expect(try board.wait_answered(io, .of(hash_of(7), elsewhere)) < 200);
    try std.testing.expectEqual(@as(u32, 0), remote.arrivals.total());
    _ = try board.wait_answered(io, .of(hash_of(7), url));
    try std.testing.expectEqual(@as(u32, 1), remote.arrivals.total());
    try std.testing.expectEqual(@as(u32, 0), board.close(io));
}

test "tracker farewell: a key names the server of a tracker and ignores path passkey and case" {
    const Key = farewell.Key;
    const first: Key = .of(hash_of(1), "http://tracker.example:80/announce?passkey=1");
    for ([_][]const u8{
        "HTTP://Tracker.Example:80/other", "http://tracker.example:80",
        "http://tracker.example:80?key=1", "http://tracker.example:80#part",
    }) |url| try std.testing.expectEqual(first, Key.of(hash_of(1), url));
    for ([_][]const u8{
        "udp://tracker.example:80/announce",   "http://tracker.example:81/announce",
        "http://tracker2.example:80/announce", "",
    }) |url| try std.testing.expect(first.tracker != Key.of(hash_of(1), url).tracker);
    const other: Key = .of(hash_of(2), "http://tracker.example:80");
    try std.testing.expectEqual(first.tracker, other.tracker);
    try std.testing.expect(!std.meta.eql(first, other));
}

test "tracker farewell: a silent tracker does not hold the messages of the others" {
    const io = testing_io;
    var silent = try SlowHttpTracker.init(io, null);
    defer silent.deinit(io);
    var silent_task = try io.concurrent(SlowHttpTracker.serve, .{ &silent, io });
    defer _ = silent_task.cancel(io) catch {};
    var remote = try SlowHttpTracker.init(io, 0);
    defer remote.deinit(io);
    var task = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    const board = try open_board();
    defer free_board(board);
    var silent_bytes: [128]u8 = undefined;
    const silent_url = try silent.url_text(&silent_bytes);
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    for (0..100) |index| {
        try std.testing.expect(board.send(io, try silent.message(silent_url, @intCast(index))));
        try std.testing.expect(board.send(io, try remote.message(url, @intCast(index))));
    }
    const start_ms = now_ms(io);
    const silent_key: farewell.Key = .of(hash_of(99), silent_url);
    try std.testing.expectError(error.Timeout, board.wait_answered(io, silent_key));
    for (0..100) |index| try board.wait_sent(io, .of(hash_of(@intCast(index)), url));
    try std.testing.expect(now_ms(io) - start_ms < 2500);
    try std.testing.expectEqual(@as(u32, 100), remote.arrivals.total());
    _ = board.close(io);
}

test "tracker farewell: the message owns its texts and goes out through the proxy only" {
    const io = testing_io;
    const test_relay = @import("../net/proxy/test_relay.zig");
    var remote = try script.ScriptHttpTracker.init(io, &.{body_plain});
    defer remote.server.deinit(io);
    var task = try io.concurrent(script.ScriptHttpTracker.serve, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    var relay = try test_relay.Relay.init(io, .http_connect);
    defer relay.deinit(io);
    var relay_task = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer _ = relay_task.cancel(io) catch {};
    const board = try open_board();
    defer free_board(board);
    var url_bytes: [128]u8 = undefined;
    var tracker_id = "session9".*;
    var options: http_client.Options = .{
        .address = remote.server.socket.address,
        .url = try http_url.parse(try remote.url(&url_bytes)),
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .port = 6881,
        .left_bytes = 5,
        .downloaded_bytes = 6,
        .uploaded_bytes = 7,
        .key = 0x0a0b0c0d,
        .tracker_id = &tracker_id,
        .proxy = .{ .address = relay.address(), .policy = .{ .kind = .http_connect } },
    };
    try options.limits.set_agent("Tofu/1");
    const message: farewell.Message = .{
        .request = .{ .http = options },
        .tracker = 1,
        .budget_ms = 1000,
    };
    try std.testing.expect(board.send(io, message));
    @memset(&url_bytes, 'x');
    @memset(&tracker_id, 'x');
    var denied = message;
    var denied_bytes: [128]u8 = undefined;
    denied.request.http.url = try http_url.parse(try remote.url(&denied_bytes));
    denied.request.http.proxy.?.policy.trackers = false;
    try std.testing.expect(board.send(io, denied));
    try std.testing.expectEqual(@as(u32, 0), board.close(io));
    try task.await(io);
    try std.testing.expectEqual(@as(u32, 1), relay.tunnels.load(.acquire));
    for ([_][]const u8{
        "event=stopped", "left=5",              "downloaded=6",       "uploaded=7",
        "key=168496141", "trackerid=session9 ", "User-Agent: Tofu/1",
    }) |part| try std.testing.expect(script.contains(remote.request(0), part));
}

test "tracker farewell: a stopped download hands over its final counters and returns at once" {
    const io = testing_io;
    var remote = try script.ScriptHttpTracker.init(io, &.{ body_plain, body_plain });
    defer remote.server.deinit(io);
    var task = try io.concurrent(script.ScriptHttpTracker.serve, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    const board = try open_board();
    defer free_board(board);
    const harness = try script.Harness.create(io);
    defer harness.destroy();
    var uploaded: std.atomic.Value(u64) = .init(0);
    var received: std.atomic.Value(u64) = .init(0);
    var service = harness.service(io);
    var gate: http_client.Gate = .{ .farewells = board };
    service.network.limits.gate = &gate;
    service.uploaded_bytes = &uploaded;
    service.received_bytes = &received;
    var url_bytes: [128]u8 = undefined;
    _ = try service.query(try script.http_query(&remote, try remote.url(&url_bytes), 0));
    uploaded.store(41, .release);
    received.store(42, .release);
    service.stop();
    uploaded.store(1, .release);
    try std.testing.expectEqual(@as(u32, 0), board.close(io));
    try task.await(io);
    try std.testing.expect(script.contains(remote.request(0), "event=started"));
    try std.testing.expect(script.contains(remote.request(1), "event=stopped"));
    try std.testing.expect(script.contains(remote.request(1), "uploaded=41"));
    try std.testing.expect(script.contains(remote.request(1), "downloaded=42"));
}

test "tracker farewell: close ends at its limit while answers still arrive and counts the rest" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, 800);
    defer remote.deinit(io);
    var task = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    const board = try open_board();
    defer free_board(board);
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    const start_ms = now_ms(io);
    board.begin_close(io, farewell.quiet_ms_default);
    for (0..300) |index| {
        try std.testing.expect(board.send(io, try remote.message(url, @intCast(index))));
    }
    const dropped = board.close(io);
    const waited_ms = now_ms(io) - start_ms;
    try std.testing.expect(waited_ms >= farewell.close_ms_max - 100);
    try std.testing.expect(waited_ms < farewell.close_ms_max + 1000);
    try std.testing.expect(dropped >= 100 and dropped < 300);
    try std.testing.expect(remote.arrivals.total() >= 300 - dropped);
}

fn fill_dead(io: Io, board: *farewell.Board, remote: *SlowHttpTracker, url: []const u8) !void {
    for (0..farewell.entries_max) |index| {
        try std.testing.expect(board.send(io, try remote.message(url, @intCast(index))));
    }
}

test "tracker farewell: a table full of dead trackers holds the next command for a bounded time" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, null);
    defer remote.deinit(io);
    var task = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    const board = try open_board();
    defer free_board(board);
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    try fill_dead(io, board, &remote, url);
    const start_ms = now_ms(io);
    board.wait_room(io);
    try std.testing.expect(now_ms(io) - start_ms < 3500);
    for (0..tiers.trackers_max) |index| {
        try std.testing.expect(board.send(io, try remote.message(url, @intCast(index))));
    }
    try std.testing.expect(now_ms(io) - start_ms < 3500);
    try std.testing.expect(board.close(io) > 0);
}

fn command_waits(board: *farewell.Board, io: Io, message: farewell.Message) bool {
    board.wait_room(io);
    return board.send(io, message);
}

test "tracker farewell: close ends within its limit while a command waits for a place" {
    const io = testing_io;
    var remote = try SlowHttpTracker.init(io, null);
    defer remote.deinit(io);
    var task = try io.concurrent(SlowHttpTracker.serve, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    const board = try open_board();
    defer free_board(board);
    var url_bytes: [128]u8 = undefined;
    const url = try remote.url_text(&url_bytes);
    try fill_dead(io, board, &remote, url);
    const message = try remote.message(url, 1);
    var command = try io.concurrent(command_waits, .{ board, io, message });
    const start_ms = now_ms(io);
    board.begin_close(io, farewell.quiet_ms_default);
    const dropped = board.close(io);
    _ = command.await(io);
    try std.testing.expect(now_ms(io) - start_ms < farewell.close_ms_max + 1000);
    try std.testing.expect(dropped >= farewell.entries_max / 2);
}
