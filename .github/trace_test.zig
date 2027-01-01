const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const merkle = @import("../torrent/merkle.zig");

const Engine = engine_module.Engine;
const piece_bytes_len = 16384;
const pieces_count = names.len;
const poll_ms = 20;
const names = "abcdefghijklmnop";
const away_ms = 1000;
const wait_ms_max = 120_000;
const interval_s_long = 1800;
const interval_s_short = 2;
const event_completed = 1;

const Format = enum { v1, v2, hybrid };
const Known = enum { given, tracker, tracker_again };

fn now_ms() i64 {
    return Io.Clock.awake.now(testing_io).toMilliseconds();
}

const Tracker = struct {
    socket: Io.net.Socket,
    peer: Io.net.IpAddress,
    interval_s: u32,
    announces: std.atomic.Value(u32) = .init(0),

    fn serve(self: *Tracker, io: Io) !void {
        var bytes: [256]u8 = undefined;
        while (true) {
            const message = try self.socket.receive(io, &bytes);
            if (message.data.len < 16) continue;
            var reply: [26]u8 = @splat(0);
            @memcpy(reply[4..8], message.data[12..16]);
            const connecting = std.mem.readInt(u32, message.data[8..12], .big) == 0;
            if (connecting) {
                std.mem.writeInt(u64, reply[8..16], 99, .big);
            } else {
                if (message.data.len < 98) continue;
                if (std.mem.readInt(u32, message.data[80..84], .big) != event_completed)
                    _ = self.announces.fetchAdd(1, .acq_rel);
                std.mem.writeInt(u32, reply[0..4], 1, .big);
                std.mem.writeInt(u32, reply[8..12], self.interval_s, .big);
                reply[20..24].* = self.peer.ip4.bytes;
                std.mem.writeInt(u16, reply[24..26], self.peer.getPort(), .big);
            }
            const length: usize = if (connecting) 16 else reply.len;
            try self.socket.send(io, &message.from, reply[0..length]);
        }
    }
};

const Fixture = struct {
    temporary: std.testing.TmpDir,
    seeder: *Engine,
    leecher: *Engine,
    root: [engine_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,
    torrent: [8192]u8 = undefined,
    torrent_len: usize = 0,
    magnet: [256]u8 = undefined,
    magnet_len: usize = 0,
    source: Io.net.IpAddress = undefined,
    tracker: Tracker = undefined,
    seed: u32 = 0,
    handle: u32 = 0,
    format: Format = .v1,
    away: i64 = 0,

    fn init(self: *Fixture, format: Format) !void {
        self.* = .{
            .temporary = std.testing.tmpDir(.{}),
            .seeder = undefined,
            .leecher = undefined,
        };
        errdefer self.temporary.cleanup();
        self.root_len = try self.temporary.dir.realPath(testing_io, &self.root);
        try self.encode(format);
        try self.temporary.dir.createDir(testing_io, "source", .default_dir);
        for (0..pieces_count) |index| {
            var name_bytes: [8]u8 = undefined;
            const name = try std.fmt.bufPrint(&name_bytes, "source/{c}", .{names[index]});
            const bytes = piece(index);
            try self.temporary.dir.writeFile(testing_io, .{ .sub_path = name, .data = &bytes });
        }
        self.seeder = try open_engine();
        errdefer close_engine(self.seeder);
        self.leecher = try open_engine();
        errdefer close_engine(self.leecher);
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.source = (try self.seeder.listen_tcp(loopback)).address.?;
        _ = try self.leecher.listen_tcp(loopback);
        var settings = self.leecher.session_settings();
        settings.tracker.min_announce_interval_s = 1;
        try self.leecher.apply_settings(settings);
        self.tracker = .{
            .socket = try loopback.bind(testing_io, .{ .mode = .dgram, .protocol = .udp }),
            .peer = self.source,
            .interval_s = interval_s_long,
        };
    }

    fn deinit(self: *Fixture) void {
        close_engine(self.leecher);
        close_engine(self.seeder);
        self.temporary.cleanup();
    }

    fn encode(self: *Fixture, format: Format) !void {
        var writer: Io.Writer = .fixed(&self.torrent);
        try writer.writeAll("d4:info");
        const info_start = writer.end;
        try writer.writeAll("d");
        if (format != .v1) try write_tree(&writer);
        if (format != .v2) {
            try writer.writeAll("5:filesl");
            for (names) |name|
                try writer.print("d6:lengthi{d}e4:pathl1:{c}ee", .{ piece_bytes_len, name });
            try writer.writeAll("e");
        }
        if (format != .v1) try writer.writeAll("12:meta versioni2e");
        try writer.print("4:name1:t12:piece lengthi{d}e", .{piece_bytes_len});
        if (format != .v2) {
            try writer.print("6:pieces{d}:", .{pieces_count * 20});
            for (0..pieces_count) |index| {
                var hash: [20]u8 = undefined;
                std.crypto.hash.Sha1.hash(&piece(index), &hash, .{});
                try writer.writeAll(&hash);
            }
        }
        try writer.writeAll("e");
        const info = writer.buffered()[info_start..];
        if (format != .v1) try writer.writeAll("12:piece layersde");
        try writer.writeAll("e");
        self.torrent_len = writer.end;
        try self.encode_magnet(format, info);
    }

    fn encode_magnet(self: *Fixture, format: Format, info: []const u8) !void {
        var writer: Io.Writer = .fixed(&self.magnet);
        try writer.writeAll("magnet:?");
        if (format != .v2) {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(info, &hash, .{});
            try writer.print("xt=urn:btih:{s}", .{std.fmt.bytesToHex(hash, .lower)});
        }
        if (format == .hybrid) try writer.writeAll("&");
        if (format != .v1) {
            var hash: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
            try writer.print("xt=urn:btmh:1220{s}", .{std.fmt.bytesToHex(hash, .lower)});
        }
        self.magnet_len = writer.end;
    }

    fn path(self: *const Fixture, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.root[0..self.root_len], name });
    }

    fn open_seed(self: *Fixture) !void {
        var buffer: [engine_module.path_bytes_max]u8 = undefined;
        self.seed = try self.seeder.start_seed(.{
            .torrent = self.torrent[0..self.torrent_len],
            .source_path = try self.path("source", &buffer),
            .announce_trackers = false,
        });
        const end_ms = now_ms() + wait_ms_max;
        while (now_ms() < end_ms) {
            if ((try self.seeder.snapshot(self.seed)).progress.phase == .seeding) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn start(self: *Fixture, known: Known) !void {
        var buffer: [engine_module.path_bytes_max]u8 = undefined;
        try self.open_seed();
        if (known == .tracker_again) self.tracker.interval_s = interval_s_short;
        var uri: [512]u8 = undefined;
        var writer: Io.Writer = .fixed(&uri);
        try writer.writeAll(self.magnet[0..self.magnet_len]);
        if (known != .given)
            try writer.print("&tr=udp://127.0.0.1:{d}", .{self.tracker.socket.address.getPort()});
        self.handle = try self.leecher.start(.{
            .magnet = writer.buffered(),
            .torrent = self.torrent[0..self.torrent_len],
            .output_path = try self.path("output", &buffer),
            .keep_discovering = true,
            .dynamic_selection = true,
            .seed_after_download = .{},
            .timeout_ms = 2 * wait_ms_max,
        });
        _ = try self.leecher.set_rate_limits(self.handle, .{
            .download_limit_bytes_s = piece_bytes_len,
        });
    }

    fn verified(self: *Fixture) !u32 {
        const snapshot = try self.leecher.snapshot(self.handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        return @intCast(snapshot.progress.verified_bytes / piece_bytes_len);
    }

    fn ended(self: *Fixture) []const u8 {
        const snapshot = self.leecher.snapshot(self.handle) catch return "gone";
        return snapshot.error_name;
    }

    fn give_once(self: *Fixture) !void {
        const end_ms = now_ms() + wait_ms_max;
        while (now_ms() < end_ms) {
            if (self.leecher.connect_peer(self.handle, self.source)) |_| return else |_| {}
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn wait_pieces(self: *Fixture, wanted: u32) !void {
        const end_ms = now_ms() + wait_ms_max;
        while (now_ms() < end_ms) {
            self.leecher.tick();
            if (try self.verified() >= wanted) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn wait_named(self: *Fixture) !void {
        const before = self.tracker.announces.load(.acquire);
        const end_ms = now_ms() + wait_ms_max;
        while (now_ms() < end_ms) {
            self.leecher.tick();
            if (self.tracker.announces.load(.acquire) != before) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn wait_no_peer(self: *Fixture) !void {
        const end_ms = now_ms() + wait_ms_max;
        while (now_ms() < end_ms) {
            self.leecher.tick();
            if ((try self.leecher.torrent_status(self.handle)).num_peers == 0) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn record_peers(self: *Fixture, closing_ms: i64, closed_ms: i64) !void {
        var last: u32 = 99;
        var sockets_ms: i64 = 0;
        while (now_ms() < closed_ms + self.away) {
            const count = (try self.leecher.torrent_status(self.handle)).num_peers;
            const at_ms = now_ms() - closed_ms;
            if (count != last) {
                std.debug.print("PEERS {t} away {d}: {d} at {d} ms after the close, close took {d} ms\n", .{
                    self.format, self.away, count, at_ms, closed_ms - closing_ms,
                });
                var infos: [8]@import("peer_stats.zig").Info = undefined;
                for (try self.leecher.peer_info(self.handle, &infos)) |info|
                    std.debug.print("PEERS {t}:   connected {d} ms ago, flags 0x{x}, {d} bytes\n", .{
                        self.format, now_ms() - info.connected_ms, info.flags, info.downloaded_bytes,
                    });
            }
            if (count != last or (count != 0 and at_ms >= sockets_ms)) {
                self.print_sockets(at_ms);
                sockets_ms = at_ms + 400;
            }
            last = count;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
    }

    fn print_sockets(self: *Fixture, at_ms: i64) void {
        const allocator = std.heap.page_allocator;
        const result = std.process.run(allocator, testing_io, .{
            .argv = &.{ "netstat", "-an" },
        }) catch |err| return std.debug.print("SOCKET {t}\n", .{err});
        defer allocator.free(result.stdout);
        defer allocator.free(result.stderr);
        var buffer: [8]u8 = undefined;
        const port = std.fmt.bufPrint(&buffer, "{d}", .{self.source.getPort()}) catch return;
        var lines = std.mem.tokenizeAny(u8, result.stdout, "\r\n");
        while (lines.next()) |line| if (std.mem.indexOf(u8, line, port) != null)
            std.debug.print("SOCKET {t} source {s}, {d} ms: {s}\n", .{ self.format, port, at_ms, line });
    }

    fn lose_source(self: *Fixture) !void {
        const next = try open_engine();
        const closing_ms = now_ms();
        close_engine(self.seeder);
        self.seeder = next;
        const closed_ms = now_ms();
        try self.record_peers(closing_ms, closed_ms);
    }

    fn run(self: *Fixture, known: Known) !void {
        try self.start(known);
        if (known == .given) try self.give_once();
        try self.wait_pieces(1);
        try self.lose_source();
        const before = try self.verified();
        _ = try self.seeder.listen_tcp(self.source);
        try self.open_seed();
        _ = try self.leecher.set_rate_limits(self.handle, .{});
        const back_ms = now_ms();
        try self.wait_pieces(before + 1);
        std.debug.print("BACK {t} away {d}: data {d} ms after the return\n", .{
            self.format, self.away, now_ms() - back_ms,
        });
        try self.wait_pieces(pieces_count);
        try self.expect_output();
    }

    fn expect_output(self: *Fixture) !void {
        for (0..pieces_count) |index| {
            var name_bytes: [8]u8 = undefined;
            const name = try std.fmt.bufPrint(&name_bytes, "output/{c}", .{names[index]});
            var bytes: [piece_bytes_len + 1]u8 = undefined;
            const written = try self.temporary.dir.readFile(testing_io, name, &bytes);
            try std.testing.expectEqualSlices(u8, &piece(index), written);
        }
    }
};

fn piece(index: usize) [piece_bytes_len]u8 {
    return @splat(@intCast('0' + index));
}

fn write_tree(writer: *Io.Writer) !void {
    try writer.writeAll("9:file treed");
    for (names, 0..) |name, index| {
        const root = try merkle.root(&piece(index));
        try writer.print("1:{c}d0:d6:lengthi{d}e11:pieces root32:", .{ name, piece_bytes_len });
        try writer.writeAll(&root);
        try writer.writeAll("ee");
    }
    try writer.writeAll("e");
}

fn open_engine() !*Engine {
    const engine = try std.testing.allocator.create(Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    return engine;
}

fn close_engine(engine: *Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

fn check_source_returns(format: Format, away: i64) !void {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(format);
    fixture.format = format;
    fixture.away = away;
    defer fixture.deinit();
    defer fixture.tracker.socket.close(testing_io);
    var serving = try testing_io.concurrent(Tracker.serve, .{ &fixture.tracker, testing_io });
    defer serving.cancel(testing_io) catch {};
    fixture.run(.given) catch |err| {
        std.debug.print("{t} {t}: {t}, {d} of {d} pieces, {d} announces, ended '{s}'\n", .{
            format,          Known.given,
            err,             fixture.verified() catch 0,
            pieces_count,    fixture.tracker.announces.load(.acquire),
            fixture.ended(),
        });
        return err;
    };
}

test "source trace: v1 1000" {
    try check_source_returns(.v1, 1000);
}

test "source trace: v2 1000" {
    try check_source_returns(.v2, 1000);
}

test "source trace: hybrid 1000" {
    try check_source_returns(.hybrid, 1000);
}

test "source trace: v1 15000" {
    try check_source_returns(.v1, 15000);
}

test "source trace: v2 15000" {
    try check_source_returns(.v2, 15000);
}

test "source trace: hybrid 15000" {
    try check_source_returns(.hybrid, 15000);
}
