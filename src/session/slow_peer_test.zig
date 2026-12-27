const std = @import("std");
const Io = std.Io;
const testing_module = @import("../io/testing.zig");
const testing_io = testing_module.io();
const ManualClock = testing_module.ManualClock;
const bencode = @import("../bencode.zig");
const tcp = @import("../net/tcp.zig");
const connect = @import("../net/tcp_deadline.zig");
const wire = @import("../peer/message.zig");
const merkle = @import("../torrent/merkle.zig");
const metainfo = @import("../torrent/metainfo.zig");
const metainfo_v2 = @import("../torrent/metainfo_v2.zig");
const swarm = @import("swarm.zig");
const v2_download = @import("v2_download.zig");
const seed_monitor = @import("seed_monitor.zig");

const piece_bytes = 4 * wire.block_bytes_max;
const piece_count = 64;
const content_bytes = piece_count * piece_bytes;
const frame_bytes = 13 + wire.block_bytes_max;
const peer_timeout_ms = 3000;
const answer_interval_ms = peer_timeout_ms - 500;
const fast_answers = 64;
const slow_answers_max = 16;
const next_frame_bytes = 9;
const settle_ms = 20;
const layout: wire.Layout = .{
    .piece_count = piece_count,
    .piece_length_bytes = piece_bytes,
    .last_piece_length_bytes = piece_bytes,
};

const Seed = struct {
    server: Io.net.Server,
    info_hash: [20]u8,
    content: []const u8,
    received: ?*seed_monitor.Monitor = null,
    answered: u32 = 0,
    buffer: [2 * frame_bytes]u8 = undefined,

    fn init(content: []const u8, info_hash: [20]u8) !Seed {
        return .{
            .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(testing_io, .{}),
            .info_hash = info_hash,
            .content = content,
        };
    }

    fn deinit(self: *Seed) void {
        self.server.deinit(testing_io);
    }

    fn run(self: *Seed) !void {
        const timeout: Io.Timeout = .{ .duration = .{
            .clock = .awake,
            .raw = .fromSeconds(20),
        } };
        const stream = try connect.accept(testing_io, &self.server, timeout);
        defer stream.close(testing_io);
        var frame: [frame_bytes]u8 = undefined;
        const channel: tcp.Channel = .{
            .network = .{ .io = testing_io, .stream = stream, .timeout = timeout },
            .frame = &frame,
            .layout = layout,
        };
        _ = try channel.exchange_handshake_features(.{
            .reserved = @splat(0),
            .info_hash = self.info_hash,
            .peer_id = @splat(9),
        });
        const bits: [piece_count / 8]u8 = @splat(0xff);
        try channel.send(.{ .bitfield = &bits });
        try channel.send(.unchoke);
        if (self.received != null) return self.trickle(channel);
        while (true) {
            const request = try next_request(channel);
            try channel.write_all(try self.encode(request, &self.buffer));
            self.answered += 1;
        }
    }

    fn trickle(self: *Seed, channel: tcp.Channel) !void {
        var request = try next_request(channel);
        var sent_bytes: usize = 0;
        while (self.answered < fast_answers + slow_answers_max) : (self.answered += 1) {
            if (self.answered >= fast_answers) try self.pass_interval();
            const following = try next_request(channel);
            const current = try self.encode(request, &self.buffer);
            _ = try self.encode(following, self.buffer[current.len..]);
            try channel.write_all(self.buffer[sent_bytes .. current.len + next_frame_bytes]);
            sent_bytes = next_frame_bytes;
            request = following;
        }
    }

    fn pass_interval(self: *Seed) !void {
        const answered_bytes = @as(u64, self.answered) * wire.block_bytes_max;
        while (self.received.?.received_bytes.load(.acquire) < answered_bytes)
            try testing_io.sleep(.fromMilliseconds(1), .awake);
        try testing_io.sleep(.fromMilliseconds(settle_ms), .awake);
        ManualClock.advance(answer_interval_ms);
    }

    fn encode(self: *const Seed, request: wire.Request, output: []u8) ![]const u8 {
        const begin = @as(usize, request.piece_index) * piece_bytes + request.begin_bytes;
        return wire.encode(.{ .piece = .{
            .piece_index = request.piece_index,
            .begin_bytes = request.begin_bytes,
            .block = self.content[begin..][0..request.length_bytes],
        } }, layout, output);
    }

    fn next_request(channel: tcp.Channel) !wire.Request {
        while (true) {
            const bytes = try channel.receive_frame();
            if (bytes.len < 5 or bytes[4] != 6) continue;
            return (try wire.decode(bytes, layout)).message.request;
        }
    }
};

const Session = struct {
    content: []u8,
    temporary: std.testing.TmpDir,
    monitor: seed_monitor.Monitor = .{},

    fn init() !Session {
        const content = try std.testing.allocator.alloc(u8, content_bytes);
        for (content, 0..) |*byte, index|
            byte.* = @truncate(index *% 31 +% index / wire.block_bytes_max *% 7);
        return .{ .content = content, .temporary = std.testing.tmpDir(.{}) };
    }

    fn deinit(self: *Session) void {
        self.temporary.cleanup();
        std.testing.allocator.free(self.content);
    }

    fn expect_stored(self: *Session, path: []const u8) !void {
        const stored = try std.testing.allocator.alloc(u8, content_bytes);
        defer std.testing.allocator.free(stored);
        const file = try self.temporary.dir.openFile(testing_io, path, .{});
        defer file.close(testing_io);
        const length = try file.readPositionalAll(testing_io, stored, 0);
        try std.testing.expectEqual(stored.len, length);
        try std.testing.expect(std.mem.eql(u8, self.content, stored));
    }

    fn check(self: *Session, info_hash: [20]u8, download: anytype) !void {
        const allocator = std.testing.allocator;
        const seeds = try allocator.create([2]Seed);
        defer allocator.destroy(seeds);
        const slow = &seeds[0];
        const honest = &seeds[1];
        slow.* = try .init(self.content, info_hash);
        defer slow.deinit();
        slow.received = &self.monitor;
        honest.* = try .init(self.content, info_hash);
        defer honest.deinit();
        var trickling = try testing_io.concurrent(Seed.run, .{slow});
        defer _ = trickling.cancel(testing_io) catch {};
        const outcome = download.fetch(ManualClock.io(), slow.server.socket.address);
        _ = trickling.cancel(testing_io) catch {};
        try std.testing.expectError(error.PeerTimeout, outcome);
        try std.testing.expect(slow.answered > fast_answers);
        try std.testing.expect(slow.answered < fast_answers + slow_answers_max);
        var serving = try testing_io.concurrent(Seed.run, .{honest});
        defer _ = serving.cancel(testing_io) catch {};
        try download.fetch(testing_io, honest.server.socket.address);
        try std.testing.expect(honest.answered != 0);
    }
};

const DownloadV1 = struct {
    torrent: metainfo.Torrent,
    file: Io.File,
    monitor: *seed_monitor.Monitor,
    workspace: *swarm.Workspace,

    fn fetch(self: *DownloadV1, io: Io, address: Io.net.IpAddress) !void {
        const current_ms = Io.Clock.awake.now(io).toMilliseconds();
        return swarm.transfer(io, self.torrent, .{
            .storage = .{ .single = self.file },
            .peers = &.{address},
            .peer_id = @splat(1),
            .deadline_ms = current_ms + 120_000,
            .peer_timeout_ms = peer_timeout_ms,
            .network = self.monitor,
        }, self.workspace);
    }
};

const DownloadV2 = struct {
    torrent: metainfo_v2.Torrent,
    output_path: []const u8,
    resumed: bool = false,
    monitor: *seed_monitor.Monitor,
    workspace: *v2_download.Workspace,

    fn fetch(self: *DownloadV2, io: Io, address: Io.net.IpAddress) !void {
        defer self.resumed = true;
        return v2_download.fetch(io, self.torrent, .{
            .address = address,
            .output_path = self.output_path,
            .timeout_ms = 120_000,
            .resume_existing = self.resumed,
            .peer_timeout_ms = peer_timeout_ms,
            .peer_id = @splat(1),
            .network = self.monitor,
        }, self.workspace);
    }
};

test "slow peer: a v1 session drops a trickling peer and an honest one completes" {
    const allocator = std.testing.allocator;
    var session = try Session.init();
    defer session.deinit();
    var hashes: [piece_count * 20]u8 = undefined;
    for (0..piece_count) |index| {
        const piece = session.content[index * piece_bytes ..][0..piece_bytes];
        std.crypto.hash.Sha1.hash(piece, hashes[index * 20 ..][0..20], .{});
    }
    var info: [2048]u8 = undefined;
    const source = try std.fmt.bufPrint(
        &info,
        "d6:lengthi{d}e4:name1:x12:piece lengthi{d}e6:pieces{d}:{s}e",
        .{ content_bytes, piece_bytes, hashes.len, hashes },
    );
    var nodes: [32]bencode.Node = undefined;
    var files: [1]metainfo.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const file = try session.temporary.dir.createFile(testing_io, "x", .{ .read = true });
    defer file.close(testing_io);
    try file.setLength(testing_io, content_bytes);
    var download: DownloadV1 = .{
        .torrent = try metainfo.parse_info(source, .{
            .nodes = &nodes,
            .files = &files,
            .path_components = &paths,
        }),
        .file = file,
        .monitor = &session.monitor,
        .workspace = try allocator.create(swarm.Workspace),
    };
    defer allocator.destroy(download.workspace);
    try session.check(download.torrent.info_hash, &download);
    try session.expect_stored("x");
}

fn write_v2(content: []const u8, buffer: []u8) ![]const u8 {
    const root = try merkle.root(content);
    var writer: Io.Writer = .fixed(buffer);
    try writer.print("d4:infod9:file treed1:ad0:d6:lengthi{d}e11:pieces root32:", .{
        content.len,
    });
    try writer.writeAll(&root);
    try writer.print("eee12:meta versioni2e4:name1:x12:piece lengthi{d}ee", .{piece_bytes});
    try writer.writeAll("12:piece layersd32:");
    try writer.writeAll(&root);
    try writer.print("{d}:", .{piece_count * root.len});
    for (0..piece_count) |index| {
        const hash = try merkle.piece_root(.{
            .bytes = content[index * piece_bytes ..][0..piece_bytes],
            .file_length_bytes = content.len,
            .piece_length_bytes = piece_bytes,
            .piece_index = index,
        });
        try writer.writeAll(&hash);
    }
    try writer.writeAll("ee");
    return writer.buffered();
}

test "slow peer: a v2 session drops a trickling peer and an honest one completes" {
    const allocator = std.testing.allocator;
    var session = try Session.init();
    defer session.deinit();
    var source: [4096]u8 = undefined;
    var nodes: [64]bencode.Node = undefined;
    var files: [1]metainfo_v2.File = undefined;
    var paths: [4]bencode.Span = undefined;
    var parent: [4096]u8 = undefined;
    const parent_len = try session.temporary.dir.realPath(testing_io, &parent);
    var path: [4100]u8 = undefined;
    var download: DownloadV2 = .{
        .torrent = try metainfo_v2.parse(try write_v2(session.content, &source), .{
            .nodes = &nodes,
            .files = &files,
            .path_components = &paths,
        }),
        .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..parent_len]}),
        .monitor = &session.monitor,
        .workspace = try allocator.create(v2_download.Workspace),
    };
    defer allocator.destroy(download.workspace);
    try session.check(download.torrent.info_hash[0..20].*, &download);
    try session.expect_stored("out/a");
}
