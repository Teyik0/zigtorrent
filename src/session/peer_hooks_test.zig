const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const in_place = @import("../io/in_place.zig");
const bencode = @import("../bencode.zig");
const tcp = @import("../net/tcp.zig");
const wire = @import("../peer/message.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const alerts = @import("alerts.zig");
const peer_stats = @import("peer_stats.zig");
const swarm = @import("swarm.zig");

const piece_bytes = wire.block_bytes_max;
const piece_count = 2;
const seed_peer_id = "-qB4650-abcdefghijkl".*;
const seed_version = "HookSeed/1.0";

const HookSeed = struct {
    server: Io.net.Server,
    info_hash: [20]u8,
    data: []const u8,
    table: *peer_stats.Table,
    corrupt_first: bool = false,
    corrupted: bool = false,
    observed: ?peer_stats.Info = null,

    fn run(self: *HookSeed, io: Io) anyerror!void {
        const socket = try self.server.accept(io);
        defer socket.close(io);
        var frame: [piece_bytes + 13]u8 = undefined;
        const channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = socket, .timeout = .{ .duration = .{
                .clock = .awake,
                .raw = .fromSeconds(10),
            } } },
            .frame = &frame,
            .layout = .{
                .piece_count = piece_count,
                .piece_length_bytes = piece_bytes,
                .last_piece_length_bytes = piece_bytes,
            },
        };
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        _ = try channel.exchange_handshake_features(.{
            .reserved = reserved,
            .info_hash = self.info_hash,
            .peer_id = seed_peer_id,
        });
        try channel.send(.{ .extended = .{
            .id = 0,
            .payload = "d1:mde1:v" ++ std.fmt.comptimePrint("{d}", .{seed_version.len}) ++
                ":" ++ seed_version ++ "e",
        } });
        try channel.send(.{ .bitfield = &.{0xc0} });
        while (true) {
            const message = channel.receive() catch return;
            switch (message) {
                .interested => try channel.send(.unchoke),
                .request => |request| try self.serve(io, channel, request),
                else => {},
            }
        }
    }

    fn serve(self: *HookSeed, io: Io, channel: tcp.Channel, request: wire.Request) !void {
        if (request.piece_index == 1 and !self.corrupt_first) try self.observe(io);
        const offset = request.piece_index * piece_bytes + request.begin_bytes;
        var block: [piece_bytes]u8 = undefined;
        const bytes = block[0..request.length_bytes];
        @memcpy(bytes, self.data[offset..][0..request.length_bytes]);
        if (self.corrupt_first and !self.corrupted) {
            bytes[0] ^= 0xff;
            self.corrupted = true;
        }
        try channel.send(.{ .piece = .{
            .piece_index = request.piece_index,
            .begin_bytes = request.begin_bytes,
            .block = bytes,
        } });
    }

    fn observe(self: *HookSeed, io: Io) !void {
        var output: [peer_stats.peers_max]peer_stats.Info = undefined;
        for (0..400) |_| {
            const now_ms = Io.Clock.awake.now(io).toMilliseconds();
            const peers = self.table.snapshot(io, now_ms, &output);
            if (peers.len == 1 and peers[0].downloaded_bytes >= piece_bytes) {
                self.observed = peers[0];
                return;
            }
            try io.sleep(.fromMilliseconds(10), .awake);
        }
        return error.TestPeerStatsNotPublished;
    }
};

const HookTorrent = struct {
    nodes: [32]bencode.Node = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,
    info: [piece_count * 20 + 128]u8 = undefined,

    fn parse(self: *HookTorrent, data: []const u8) !torrent_module.Torrent {
        var hashes: [piece_count * 20]u8 = undefined;
        for (0..piece_count) |piece| {
            const bytes = data[piece * piece_bytes ..][0..piece_bytes];
            std.crypto.hash.Sha1.hash(bytes, hashes[piece * 20 ..][0..20], .{});
        }
        const info = try std.fmt.bufPrint(
            &self.info,
            "d6:lengthi{d}e4:name1:x12:piece lengthi{d}e6:pieces{d}:{s}e",
            .{ data.len, piece_bytes, hashes.len, &hashes },
        );
        return torrent_module.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

const Fixture = struct {
    queue: *alerts.Queue,
    table: *peer_stats.Table,
    table_storage: *peer_stats.Storage,
    workspace: *swarm.Workspace,
    sink: alerts.Sink = .{},

    fn init(self: *Fixture, io: Io) !void {
        self.queue = try std.testing.allocator.create(alerts.Queue);
        errdefer std.testing.allocator.destroy(self.queue);
        self.table = try std.testing.allocator.create(peer_stats.Table);
        errdefer std.testing.allocator.destroy(self.table);
        self.table_storage = try std.testing.allocator.create(peer_stats.Storage);
        errdefer std.testing.allocator.destroy(self.table_storage);
        self.workspace = try std.testing.allocator.create(swarm.Workspace);
        self.queue.reset();
        try self.queue.configure(io, 256, alerts.mask_all);
        self.sink = .{ .queue = self.queue, .handle = 5 };
        in_place.assign_defaults(peer_stats.Table, self.table);
        in_place.assign_defaults(peer_stats.Storage, self.table_storage);
        self.table.bind(self.table_storage);
        self.table.reset(self.sink);
    }

    fn deinit(self: *Fixture) void {
        std.testing.allocator.destroy(self.workspace);
        std.testing.allocator.destroy(self.table_storage);
        std.testing.allocator.destroy(self.table);
        std.testing.allocator.destroy(self.queue);
    }

    fn count(self: *Fixture, io: Io, kind: alerts.Kind, piece: ?u32) !usize {
        var output: [alerts.pop_max]alerts.Alert = undefined;
        var matched: usize = 0;
        for (self.queue.pop(io, &output).alerts) |alert| {
            if (alert.kind != kind) continue;
            if (piece) |index| if (alert.payload != .piece or alert.payload.piece != index)
                continue;
            matched += 1;
        }
        return matched;
    }
};

fn run_transfer(corrupt_first: bool, fixture: *Fixture) !HookSeed {
    const io = testing_io;
    var data: [piece_count * piece_bytes]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @truncate((index *% 37) ^ (index >> 7));
    var metadata: HookTorrent = .{};
    const torrent = try metadata.parse(&data);
    var seed: HookSeed = .{
        .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}),
        .info_hash = torrent.info_hash,
        .data = &data,
        .table = fixture.table,
        .corrupt_first = corrupt_first,
    };
    defer seed.server.deinit(io);
    var task = try io.concurrent(HookSeed.run, .{ &seed, io });
    defer task.cancel(io) catch {};
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    const result = swarm.transfer(io, torrent, .{
        .storage = .{ .single = file },
        .peers = &.{seed.server.socket.address},
        .peer_id = @splat(1),
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 8000,
        .peer_timeout_ms = 6000,
        .alert_sink = &fixture.sink,
        .peer_stats = fixture.table,
    }, fixture.workspace);
    if (!corrupt_first) {
        try result;
        var written: [data.len]u8 = undefined;
        try std.testing.expectEqual(data.len, try file.readPositionalAll(io, &written, 0));
        try std.testing.expectEqualSlices(u8, &data, &written);
    } else result catch {};
    return seed;
}

test "swarm hooks: loopback transfer publishes peer info client flags and totals" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init(io);
    defer fixture.deinit();
    const seed = try run_transfer(false, &fixture);
    const info = seed.observed orelse return error.TestPeerStatsNotPublished;
    const Flags = peer_stats.Flags;
    try std.testing.expectEqualStrings(seed_version, info.client_name());
    try std.testing.expectEqualSlices(u8, &seed_peer_id, &info.peer_id);
    try std.testing.expect(info.flags & Flags.outgoing_connection != 0);
    try std.testing.expect(info.flags & Flags.supports_extensions != 0);
    try std.testing.expect(info.flags & Flags.interesting != 0);
    try std.testing.expect(info.flags & Flags.seed != 0);
    try std.testing.expect(info.flags & Flags.utp_socket == 0);
    try std.testing.expect(info.flags & Flags.remote_choked == 0);
    try std.testing.expectEqual(@as(u64, piece_bytes), info.downloaded_bytes);
    try std.testing.expectEqual(@as(u32, piece_count), info.pieces_count);
    try std.testing.expectEqual(@as(u32, 1_000_000), info.progress_ppm);
    var output: [peer_stats.peers_max]peer_stats.Info = undefined;
    try std.testing.expectEqual(@as(usize, 0), fixture.table.snapshot(io, 0, &output).len);
    const swarm_state = fixture.table.swarm_snapshot(io);
    try std.testing.expect(swarm_state.distributed_full_copies >= 1);
    var popped: [alerts.pop_max]alerts.Alert = undefined;
    const events = fixture.queue.pop(io, &popped).alerts;
    var connects: usize = 0;
    var disconnects: usize = 0;
    for (events) |event| {
        connects += @intFromBool(event.kind == .peer_connect);
        disconnects += @intFromBool(event.kind == .peer_disconnected);
    }
    try std.testing.expectEqual(@as(usize, 1), connects);
    try std.testing.expectEqual(@as(usize, 1), disconnects);
}

test "swarm hooks: a corrupt piece posts hash_failed for that piece" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init(io);
    defer fixture.deinit();
    const seed = try run_transfer(true, &fixture);
    try std.testing.expect(seed.corrupted);
    try std.testing.expect(try fixture.count(io, .hash_failed, null) >= 1);
}
