const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");

const Engine = engine_module.Engine;
const poll_ms = 5;
const polls_max = 2000;
const payload = "udp-tracker-dial-payload-bytes";

const PeerTracker = struct {
    socket: Io.net.Socket,
    peer_port: u16,
    announces: std.atomic.Value(u32) = .init(0),

    fn open(io: Io, peer_port: u16) !PeerTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{
            .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .peer_port = peer_port,
        };
    }

    fn serve(self: *PeerTracker, io: Io) !void {
        var bytes: [256]u8 = undefined;
        while (true) {
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(15000) },
            });
            if (message.data.len < 16) continue;
            var reply: [26]u8 = @splat(0);
            const action = std.mem.readInt(u32, message.data[8..12], .big);
            std.mem.writeInt(u32, reply[0..4], action, .big);
            @memcpy(reply[4..8], message.data[12..16]);
            const length: usize = switch (action) {
                0 => connect: {
                    std.mem.writeInt(u64, reply[8..16], 77, .big);
                    break :connect 16;
                },
                1 => announce: {
                    _ = self.announces.fetchAdd(1, .acq_rel);
                    std.mem.writeInt(u32, reply[8..12], 1800, .big);
                    std.mem.writeInt(u32, reply[16..20], 1, .big);
                    reply[20..24].* = .{ 127, 0, 0, 1 };
                    std.mem.writeInt(u16, reply[24..26], self.peer_port, .big);
                    break :announce 26;
                },
                else => continue,
            };
            try self.socket.sendTimeout(io, &message.from, reply[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }
};

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    parent: [engine_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,

    fn init(self: *Fixture) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{ .transfers_limit = 2 });
        errdefer self.engine.deinit();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn path(self: *const Fixture, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], name });
    }
};

fn info_bytes(output: []u8) ![]const u8 {
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(payload, &digest, .{});
    return std.fmt.bufPrint(output, "d6:lengthi{d}e4:name4:dial12:piece lengthi16384e" ++
        "6:pieces20:{s}e", .{ payload.len, digest });
}

fn torrent_bytes(output: []u8, info: []const u8, announce: ?[]const u8) ![]const u8 {
    const tracker = announce orelse return std.fmt.bufPrint(output, "d4:info{s}e", .{info});
    return std.fmt.bufPrint(output, "d8:announce{d}:{s}4:info{s}e", .{
        tracker.len,
        tracker,
        info,
    });
}

fn wait_seeding(engine: *Engine, handle: u32) !u16 {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding)
            return snapshot.network.bound_address.?.getPort();
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_verified(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.progress.verified_bytes == payload.len) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_reannounced(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        if (engine.reannounce(handle)) |_| return else |err| switch (err) {
            error.InvalidTrackerStatus => {},
            else => return err,
        }
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

const Mode = enum { plain, dynamic };

fn dial_case(mode: Mode) !void {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "dial", .data = payload });
    var info_buffer: [256]u8 = undefined;
    const info = try info_bytes(&info_buffer);
    var seed_buffer: [320]u8 = undefined;
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = try torrent_bytes(&seed_buffer, info, null),
        .source_path = try fixture.path("dial", &seed_path),
        .announce_trackers = false,
    });
    var tracker = try PeerTracker.open(io, try wait_seeding(fixture.engine, seed_handle));
    defer tracker.socket.close(io);
    var serving = try io.concurrent(PeerTracker.serve, .{ &tracker, io });
    defer _ = serving.cancel(io) catch {};
    var url_buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "udp://{f}/announce", .{tracker.socket.address});
    var torrent_buffer: [384]u8 = undefined;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &hash, .{});
    var magnet_buffer: [96]u8 = undefined;
    const magnet = try std.fmt.bufPrint(&magnet_buffer, "magnet:?xt=urn:btih:{s}", .{
        std.fmt.bytesToHex(hash, .lower),
    });
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const dynamic = mode == .dynamic;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .torrent = try torrent_bytes(&torrent_buffer, info, url),
        .output_path = try fixture.path("out", &output_path),
        .dynamic_selection = dynamic,
        .keep_discovering = dynamic,
        .seed_after_download = if (dynamic) .{} else null,
        .timeout_ms = if (dynamic) std.math.maxInt(u32) else 20000,
    });
    try wait_verified(fixture.engine, handle);
    try std.testing.expect(tracker.announces.load(.acquire) >= 1);
    var read_buffer: [payload.len]u8 = undefined;
    const written = try fixture.temporary.dir.readFile(io, "out", &read_buffer);
    try std.testing.expectEqualStrings(payload, written);
    if (dynamic) try wait_reannounced(fixture.engine, handle);
    try fixture.engine.remove(handle);
    try fixture.engine.remove(seed_handle);
}

test "engine udp tracker: cached torrent announce peers are dialed on the plain path" {
    try dial_case(.plain);
}

test "engine udp tracker: cached torrent announce peers are dialed with dynamic seeding" {
    try dial_case(.dynamic);
}

fn wait_phase_seeding(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        const finished = snapshot.progress.phase == .seeding or snapshot.state == .complete;
        if (finished and snapshot.network.listening) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_announces(tracker: *PeerTracker, count: u32) !void {
    for (0..polls_max) |_| {
        if (tracker.announces.load(.acquire) >= count) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn replaced_after_finish(mode: Mode) !void {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "dial", .data = payload });
    var info_buffer: [256]u8 = undefined;
    const info = try info_bytes(&info_buffer);
    var seed_buffer: [320]u8 = undefined;
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = try torrent_bytes(&seed_buffer, info, null),
        .source_path = try fixture.path("dial", &seed_path),
        .announce_trackers = false,
    });
    const seed_port = try wait_seeding(fixture.engine, seed_handle);
    var tracker = try PeerTracker.open(io, seed_port);
    defer tracker.socket.close(io);
    var serving = try io.concurrent(PeerTracker.serve, .{ &tracker, io });
    defer _ = serving.cancel(io) catch {};
    var url_buffer: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "udp://{f}/announce", .{tracker.socket.address});
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &hash, .{});
    var magnet_buffer: [128]u8 = undefined;
    const magnet = try std.fmt.bufPrint(
        &magnet_buffer,
        "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}",
        .{ std.fmt.bytesToHex(hash, .lower), seed_port },
    );
    var torrent_buffer: [384]u8 = undefined;
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const dynamic = mode == .dynamic;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .torrent = try torrent_bytes(&torrent_buffer, info, null),
        .output_path = try fixture.path("out", &output_path),
        .dynamic_selection = dynamic,
        .seed_after_download = .{},
        .timeout_ms = 20000,
    });
    try wait_verified(fixture.engine, handle);
    try wait_phase_seeding(fixture.engine, handle);
    try std.testing.expectEqual(@as(u32, 0), tracker.announces.load(.acquire));
    try fixture.engine.replace_trackers(handle, &.{.{ .url = url, .tier = 0 }});
    _ = try fixture.engine.reannounce(handle);
    try wait_announces(&tracker, 1);
    const first = tracker.announces.load(.acquire);
    _ = try fixture.engine.reannounce(handle);
    try wait_announces(&tracker, first + 1);
    try fixture.engine.remove(handle);
    try fixture.engine.remove(seed_handle);
}

test "engine udp tracker: trackers replaced after a plain auto-seed finishes are announced" {
    try replaced_after_finish(.plain);
}

test "engine udp tracker: trackers replaced after a dynamic auto-seed finishes are announced" {
    try replaced_after_finish(.dynamic);
}
