const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const script = @import("../tracker/download_lifecycle_test.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");

const Engine = engine_module.Engine;
const poll_ms = 20;
const polls_max = 600;
const quiet_ms = 2500;
const tracker_timeout_ms = 1000;
const hashes_per_tracker = 4;
const hashes_max = 32;
const refusal = "d14:failure reason2:noe";

fn timeout_ms(ms: i64) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(ms) } };
}

const Journal = struct {
    hashes: [hashes_max]std.atomic.Value(u64) = @splat(.init(0)),
    len: std.atomic.Value(u32) = .init(0),

    fn note(self: *Journal, hash: [8]u8) void {
        const index = self.len.fetchAdd(1, .acq_rel);
        if (index < hashes_max) self.hashes[index].store(@bitCast(hash), .release);
    }

    fn expect_once(self: *const Journal) !void {
        try std.testing.expectEqual(@as(u32, hashes_per_tracker), self.len.load(.acquire));
        const hashes = self.hashes[0..hashes_per_tracker];
        for (hashes, 0..) |*hash, index| for (hashes[0..index]) |*previous| {
            try std.testing.expect(hash.load(.acquire) != previous.load(.acquire));
        };
    }
};

fn requested_hash(head: []const u8) ?[8]u8 {
    const name = "info_hash=";
    var next = (std.mem.indexOf(u8, head, name) orelse return null) + name.len;
    var hash: [8]u8 = undefined;
    for (&hash) |*byte| {
        if (next + 3 > head.len) return null;
        if (head[next] != '%') {
            byte.* = head[next];
            next += 1;
            continue;
        }
        byte.* = std.fmt.parseInt(u8, head[next + 1 .. next + 3], 16) catch return null;
        next += 3;
    }
    return hash;
}

const HttpTracker = struct {
    server: Io.net.Server,
    silent: bool,
    journal: Journal = .{},
    group: Io.Group = .init,

    fn serve(self: *HttpTracker, io: Io) anyerror!void {
        while (true) {
            const stream = try tcp_deadline.accept(io, &self.server, timeout_ms(60_000));
            self.group.concurrent(io, handle, .{ self, io, stream }) catch |err| {
                stream.close(io);
                return err;
            };
        }
    }

    fn handle(self: *HttpTracker, io: Io, stream: Io.net.Stream) void {
        defer stream.close(io);
        var bytes: [2048]u8 = undefined;
        const length = script.read_head(io, stream, &bytes) catch return;
        const head = bytes[0..length];
        if (script.contains(head, "event=started"))
            self.journal.note(requested_hash(head) orelse return);
        if (self.silent) {
            _ = script.read_head(io, stream, &bytes) catch {};
            return;
        }
        script.write_all(io, stream, std.fmt.comptimePrint(
            "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}",
            .{ refusal.len, refusal },
        )) catch {};
    }
};

const UdpTracker = struct {
    socket: Io.net.Socket,
    silent: bool,
    journal: Journal = .{},

    fn serve(self: *UdpTracker, io: Io) anyerror!void {
        while (true) {
            var bytes: [512]u8 = undefined;
            const received = try self.socket.receiveTimeout(io, &bytes, .none);
            if (received.data.len < 16) continue;
            var answer: [16]u8 = @splat(0);
            answer[4..8].* = received.data[12..16].*;
            if (received.data[11] == 1 and received.data.len >= 84) {
                if (received.data[83] == 2) self.journal.note(received.data[16..24].*);
                if (self.silent) continue;
                answer[3] = 3;
                answer[8..16].* = "rejected".*;
            }
            try self.socket.send(io, &received.from, &answer);
        }
    }
};

const Trackers = struct {
    http: [2]HttpTracker,
    udp: [2]UdpTracker,
    serving: [4]Io.Future(anyerror!void),

    fn open(self: *Trackers, io: Io) !void {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        for (&self.http, 0..) |*tracker, index| tracker.* = .{
            .server = try loopback.listen(io, .{ .kernel_backlog = 128 }),
            .silent = index == 1,
        };
        for (&self.udp, 0..) |*tracker, index| tracker.* = .{
            .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .silent = index == 1,
        };
        for (&self.http, self.serving[0..2]) |*tracker, *future|
            future.* = try io.concurrent(HttpTracker.serve, .{ tracker, io });
        for (&self.udp, self.serving[2..]) |*tracker, *future|
            future.* = try io.concurrent(UdpTracker.serve, .{ tracker, io });
    }

    fn close(self: *Trackers, io: Io) void {
        for (&self.serving) |*future| _ = future.cancel(io) catch {};
        for (&self.http) |*tracker| {
            tracker.group.cancel(io);
            tracker.server.deinit(io);
        }
        for (&self.udp) |*tracker| tracker.socket.close(io);
    }

    fn url(self: *const Trackers, index: usize, output: []u8) ![]const u8 {
        if (index < 2) return std.fmt.bufPrint(output, "http://{f}/announce", .{
            self.http[index].server.socket.address,
        });
        return std.fmt.bufPrint(output, "udp://{f}/announce", .{
            self.udp[index - 2].socket.address,
        });
    }

    fn journal(self: *const Trackers, index: usize) *const Journal {
        return if (index < 2) &self.http[index].journal else &self.udp[index - 2].journal;
    }

    fn wait_asked(self: *const Trackers, io: Io) !void {
        for (0..polls_max) |_| {
            for (0..4) |index| {
                if (self.journal(index).len.load(.acquire) < hashes_per_tracker) break;
            } else return;
            try io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.TrackerEntryTimeout;
    }
};

const Version = enum { v1, v2, hybrid };

const Torrent = struct {
    source: [640]u8 = undefined,
    source_len: usize = 0,
    uri: [256]u8 = undefined,
    uri_len: usize = 0,

    fn build(self: *Torrent, version: Version, url: []const u8, name: u8) !void {
        var writer: Io.Writer = .fixed(&self.source);
        try writer.print("d8:announce{d}:{s}4:info", .{ url.len, url });
        const info_start = writer.end;
        try write_info(&writer, version, name);
        const info = writer.buffered()[info_start..];
        var uri: Io.Writer = .fixed(&self.uri);
        try uri.writeAll("magnet:?");
        if (version != .v2) {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(info, &hash, .{});
            try uri.print("xt=urn:btih:{x}&", .{&hash});
        }
        if (version != .v1) {
            var hash: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
            try uri.print("xt=urn:btmh:1220{x}&", .{&hash});
            try writer.writeAll("12:piece layersde");
        }
        try uri.writeAll("dn=private");
        try writer.writeAll("e");
        self.source_len = writer.end;
        self.uri_len = uri.end;
    }

    fn write_info(writer: *Io.Writer, version: Version, name: u8) !void {
        var piece: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash("abc", &piece, .{});
        var root: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash("abc", &root, .{});
        try writer.writeAll("d");
        if (version != .v1)
            try writer.print("9:file treed1:ad0:d6:lengthi3e11:pieces root32:{s}eee", .{&root});
        if (version == .hybrid) try writer.writeAll("5:filesld6:lengthi3e4:pathl1:aeee");
        if (version == .v1) try writer.writeAll("6:lengthi3e");
        if (version != .v1) try writer.writeAll("12:meta versioni2e");
        try writer.print("4:name1:{c}12:piece lengthi16384e", .{name});
        if (version != .v2) try writer.print("6:pieces20:{s}", .{&piece});
        try writer.writeAll("7:privatei1ee");
    }
};

fn start_torrents(engine: *Engine, trackers: *const Trackers, root: []const u8, tofu: bool) !void {
    for (0..4) |index| for (std.enums.values(Version)) |version| {
        var url_bytes: [64]u8 = undefined;
        var torrent: Torrent = .{};
        const name = 'a' + @as(u8, @intCast(index));
        try torrent.build(version, try trackers.url(index, &url_bytes), name);
        var path: [engine_module.path_bytes_max]u8 = undefined;
        _ = try engine.start(.{
            .magnet = torrent.uri[0..torrent.uri_len],
            .torrent = torrent.source[0..torrent.source_len],
            .output_path = try std.fmt.bufPrint(&path, "{s}/{t}-{c}", .{ root, version, name }),
            .keep_discovering = true,
            .timeout_ms = 60_000,
            .source_timeout_ms = tracker_timeout_ms,
            .dynamic_selection = tofu,
            .seed_after_download = if (tofu)
                .{ .tracker_timeout_ms = tracker_timeout_ms }
            else
                null,
        });
    };
}

fn expect_asked_once(tofu: bool) !void {
    const io = testing_io;
    const trackers = try std.testing.allocator.create(Trackers);
    defer std.testing.allocator.destroy(trackers);
    try trackers.open(io);
    defer trackers.close(io);
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try directory.dir.realPath(io, &root);
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{ .transfers_limit = 12 });
    defer engine.deinit();
    try start_torrents(engine, trackers, root[0..root_len], tofu);
    try trackers.wait_asked(io);
    try io.sleep(.fromMilliseconds(quiet_ms), .awake);
    for (0..4) |index| {
        errdefer std.debug.print("tracker {d}, started {d} times\n", .{
            index, trackers.journal(index).len.load(.acquire),
        });
        try trackers.journal(index).expect_once();
    }
}

test "private tracker: a download leaves a failed tracker to its schedule" {
    try expect_asked_once(false);
}

test "private tracker: a download that seeds after leaves a failed tracker to its schedule" {
    try expect_asked_once(true);
}
