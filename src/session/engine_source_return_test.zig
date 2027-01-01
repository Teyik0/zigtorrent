const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const merkle = @import("../torrent/merkle.zig");

const Engine = engine_module.Engine;
const piece_bytes_len = 16384;
const pieces_count = 6;
const poll_ms = 20;
const polls_max = 1500;
const names = "abcdef";

const Format = enum { v1, v2, hybrid };

const Fixture = struct {
    temporary: std.testing.TmpDir,
    seeder: *Engine,
    leecher: *Engine,
    root: [engine_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,
    torrent: [2048]u8 = undefined,
    torrent_len: usize = 0,
    magnet: [256]u8 = undefined,
    magnet_len: usize = 0,
    source: Io.net.IpAddress = undefined,
    seed: u32 = 0,
    handle: u32 = 0,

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

    fn start(self: *Fixture) !void {
        var buffer: [engine_module.path_bytes_max]u8 = undefined;
        self.seed = try self.seeder.start_seed(.{
            .torrent = self.torrent[0..self.torrent_len],
            .source_path = try self.path("source", &buffer),
            .announce_trackers = false,
        });
        self.handle = try self.leecher.start(.{
            .magnet = self.magnet[0..self.magnet_len],
            .torrent = self.torrent[0..self.torrent_len],
            .output_path = try self.path("output", &buffer),
            .keep_discovering = true,
            .dynamic_selection = true,
            .seed_after_download = .{},
            .timeout_ms = 120_000,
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

    fn download(self: *Fixture, pieces_wanted: u32) !u32 {
        for (0..polls_max) |_| {
            const pieces = try self.verified();
            if (pieces >= pieces_wanted) return pieces;
            if ((try self.leecher.torrent_status(self.handle)).num_peers == 0)
                _ = self.leecher.connect_peer(self.handle, self.source) catch {};
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn lose_source(self: *Fixture) !void {
        _ = try self.seeder.pause(self.seed);
        for (0..polls_max) |_| {
            if ((try self.leecher.torrent_status(self.handle)).num_peers == 0) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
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

fn check_source_returns(format: Format) !void {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(format);
    defer fixture.deinit();
    try fixture.start();
    errdefer std.debug.print("{t}: {d} of {d} pieces\n", .{
        format, fixture.verified() catch 0, pieces_count,
    });
    const before = try fixture.download(1);
    try fixture.lose_source();
    try std.testing.expect(before < pieces_count);
    try std.testing.expect(try fixture.verified() < pieces_count);
    _ = try fixture.seeder.resume_transfer(fixture.seed);
    _ = try fixture.leecher.set_rate_limits(fixture.handle, .{});
    _ = try fixture.download(pieces_count);
    try fixture.expect_output();
}

test "engine source return: a v1 download goes on when its only source comes back" {
    try check_source_returns(.v1);
}

test "engine source return: a v2 download goes on when its only source comes back" {
    try check_source_returns(.v2);
}

test "engine source return: a hybrid download goes on when its only source comes back" {
    try check_source_returns(.hybrid);
}
