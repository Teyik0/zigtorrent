const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const Sha256 = std.crypto.hash.sha2.Sha256;
const bencode = @import("../bencode.zig");
const tcp = @import("../net/tcp.zig");
const connect = @import("../net/tcp_deadline.zig");
const wire = @import("../peer/message.zig");
const hash_wire = @import("../peer/hash.zig");
const handshake = @import("../peer/handshake.zig");
const merkle = @import("../torrent/merkle.zig");
const block_picker = @import("../torrent/block_picker.zig");
const torrent_module = @import("../torrent/metainfo_v2.zig");
const layout_module = @import("../torrent/v2_layout.zig");
const candidates_module = @import("peer_candidates.zig");
const stream_module = @import("stream.zig");
const download = @import("v2_download.zig");
const v2_swarm = @import("v2_swarm.zig");
const v2_leaves = @import("v2_leaves.zig");
const storage_files = @import("../storage/files.zig");
const v2_storage = @import("../storage/v2.zig");
const verified_files = @import("../storage/verified_files.zig");
const v2_pex = @import("v2_pex.zig");
const incoming_tcp = @import("incoming_tcp.zig");
const incoming_routes = @import("incoming_routes.zig");
const class_rates = @import("class_rates.zig");
const peer_classes = @import("peer_classes.zig");
const download_peers = @import("download_peers.zig");
const resume_controls = @import("resume_controls.zig");
const job_pool = @import("../io/job_pool.zig");
const CommitLimit = @import("engine_commit_limit_test.zig").CommitLimit;
const discovery = @import("discovery.zig");
const discovery_work = @import("v2_discovery_work.zig");
const tiers = @import("../tracker/tiers.zig");
const dial_control = @import("dial_control.zig");

const piece_bytes = 32768;
const file_a_bytes = 20 * piece_bytes + 8192;
const file_b_bytes = 40000;
const content_bytes = file_a_bytes + file_b_bytes;
const pieces_a = 21;
const pieces_b = 2;
const piece_count = pieces_a + pieces_b;
const pad_bytes = pieces_a * piece_bytes - file_a_bytes;

const Fixture = struct {
    content: [content_bytes]u8,
    source: [8192]u8,
    nodes: [256]bencode.Node,
    files: [8]torrent_module.File,
    paths: [16]bencode.Span,
    torrent: torrent_module.Torrent,

    fn init(self: *Fixture, hybrid: bool) !void {
        for (&self.content, 0..) |*byte, index| {
            byte.* = @truncate(index *% 31 +% index / wire.block_bytes_max *% 7);
        }
        const root_a = try merkle.root(self.content[0..file_a_bytes]);
        const root_b = try merkle.root(self.content[file_a_bytes..]);
        var writer: Io.Writer = .fixed(&self.source);
        try writer.print("d4:infod9:file treed1:ad0:d6:lengthi{d}e11:pieces root32:", .{
            file_a_bytes,
        });
        try writer.writeAll(&root_a);
        try writer.print("ee1:bd0:d6:lengthi{d}e11:pieces root32:", .{file_b_bytes});
        try writer.writeAll(&root_b);
        try writer.writeAll("eee");
        if (hybrid) try writer.print(
            "5:filesld6:lengthi{d}e4:pathl1:aeed4:attr1:p6:lengthi{d}eed6:lengthi{d}e4:pathl1:beee",
            .{ file_a_bytes, pad_bytes, file_b_bytes },
        );
        try writer.print("12:meta versioni2e4:name1:t12:piece lengthi{d}e", .{piece_bytes});
        if (hybrid) try self.write_sha1(&writer);
        try writer.writeAll("e12:piece layersd");
        try self.write_layers(&writer, root_a, root_b);
        try writer.writeAll("ee");
        self.torrent = try torrent_module.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }

    fn write_sha1(self: *const Fixture, writer: *Io.Writer) !void {
        try writer.print("6:pieces{d}:", .{piece_count * 20});
        for (0..piece_count) |index| {
            var digest = std.crypto.hash.Sha1.init(.{});
            const span = piece_span(index);
            digest.update(self.content[span.start..span.end]);
            if (index == pieces_a - 1) {
                const zeros: [pad_bytes]u8 = @splat(0);
                digest.update(&zeros);
            }
            var output: [20]u8 = undefined;
            digest.final(&output);
            try writer.writeAll(&output);
        }
    }

    fn write_layers(
        self: *const Fixture,
        writer: *Io.Writer,
        root_a: merkle.Hash,
        root_b: merkle.Hash,
    ) !void {
        const a_first = std.mem.order(u8, &root_a, &root_b) == .lt;
        for (0..2) |position| {
            const first_file = (position == 0) == a_first;
            const root = if (first_file) root_a else root_b;
            const start: usize = if (first_file) 0 else pieces_a;
            const count: usize = if (first_file) pieces_a else pieces_b;
            try writer.print("32:", .{});
            try writer.writeAll(&root);
            try writer.print("{d}:", .{count * 32});
            for (start..start + count) |index| {
                const span = piece_span(index);
                const file_length: u64 = if (first_file) file_a_bytes else file_b_bytes;
                const hash = try merkle.piece_root(.{
                    .bytes = self.content[span.start..span.end],
                    .file_length_bytes = file_length,
                    .piece_length_bytes = piece_bytes,
                    .piece_index = index - start,
                });
                try writer.writeAll(&hash);
            }
        }
    }
};

const Span = struct { start: usize, end: usize };

fn piece_span(index: usize) Span {
    if (index < pieces_a) {
        const start = index * piece_bytes;
        return .{ .start = start, .end = @min(start + piece_bytes, file_a_bytes) };
    }
    const start = file_a_bytes + (index - pieces_a) * piece_bytes;
    return .{ .start = start, .end = @min(start + piece_bytes, content_bytes) };
}

const accepts_max = 3;
const seeds_max = 40;

const Presence = struct {
    live: std.atomic.Value(u32) = .init(0),
    peak: std.atomic.Value(u32) = .init(0),
    expected: u32,

    fn enter(self: *Presence, io: Io) !void {
        const now = self.live.fetchAdd(1, .acq_rel) + 1;
        _ = self.peak.fetchMax(now, .acq_rel);
        for (0..10000) |_| {
            if (self.peak.load(.acquire) >= self.expected) return;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.TestGateTimeout;
    }

    fn leave(self: *Presence) void {
        _ = self.live.fetchSub(1, .acq_rel);
    }
};

const Outage = struct {
    refusals: u32 = 0,
    blocks_before: u32,
    dropped_ms: ?i64 = null,
    returned_ms: ?i64 = null,

    fn due(self: *const Outage, blocks_served: u32) bool {
        return self.dropped_ms == null and blocks_served >= self.blocks_before;
    }
};

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn timeout_ms(value: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(value) } };
}

const Seed = struct {
    io: Io,
    server: Io.net.Server,
    fixture: *const Fixture,
    identity: u8,
    corrupt_piece: ?u32 = null,
    hidden_piece: ?u32 = null,
    delay_ms: u32 = 0,
    blocks_served: u32 = 0,
    accepted: bool = false,
    dial: ?Io.net.IpAddress = null,
    listen_port: ?u16 = null,
    legacy: bool = false,
    pieces_mask: ?[3]u8 = null,
    presence: ?*Presence = null,
    connections: u32 = 0,
    outage: ?Outage = null,
    greeted: Io.Event = .unset,

    fn run(self: *Seed) anyerror!void {
        try self.refuse_connections();
        for (0..accepts_max) |attempt| {
            const stream = if (self.dial) |address|
                try connect.connect(self.io, address, timeout_ms(8000))
            else
                try connect.accept(self.io, &self.server, timeout_ms(8000));
            defer stream.close(self.io);
            self.accepted = true;
            var frame: [hash_wire.frame_bytes_max]u8 = undefined;
            const channel: tcp.Channel = .{
                .network = .{ .io = self.io, .stream = stream, .timeout = timeout_ms(8000) },
                .frame = &frame,
                .layout = try layout_module.layout_for_native(self.fixture.torrent),
            };
            self.greet(channel) catch |err| {
                if (err != error.InfoHashMismatch or attempt + 1 == accepts_max) return err;
                continue;
            };
            self.connections += 1;
            self.greeted.set(self.io);
            if (self.outage) |*outage| if (outage.dropped_ms != null) {
                outage.returned_ms = now_ms(self.io);
            };
            if (self.presence) |presence| try presence.enter(self.io);
            defer if (self.presence) |presence| presence.leave();
            self.serve(channel) catch |err| {
                if (!closed(err)) return err;
                return;
            };
            self.outage.?.dropped_ms = now_ms(self.io);
        }
    }

    fn refuse_connections(self: *Seed) !void {
        const outage = self.outage orelse return;
        for (0..outage.refusals) |_| {
            const stream = try connect.accept(self.io, &self.server, timeout_ms(8000));
            stream.close(self.io);
        }
    }

    fn info_hash(self: *const Seed) [20]u8 {
        if (self.legacy) return self.fixture.torrent.hybrid.?.info_hash;
        return self.fixture.torrent.info_hash[0..20].*;
    }

    fn greet(self: *Seed, channel: tcp.Channel) !void {
        var hello: [handshake.handshake_bytes_len]u8 = undefined;
        const expected = self.info_hash();
        var reserved: [8]u8 = @splat(0);
        if (self.listen_port != null) reserved[5] = 0x10;
        const local: handshake.Handshake = .{
            .reserved = reserved,
            .info_hash = expected,
            .peer_id = @splat(self.identity),
        };
        if (self.dial != null) {
            try channel.write_all(try handshake.encode_handshake(local, &hello));
            try channel.read_all(&hello);
            _ = try handshake.decode_handshake(&hello, .{ .info_hash = expected });
        } else {
            try channel.read_all(&hello);
            _ = try handshake.decode_handshake(&hello, .{ .info_hash = expected });
            try channel.write_all(try handshake.encode_handshake(local, &hello));
        }
        var bits: [3]u8 = .{ 0xff, 0xff, 0xfe };
        if (self.pieces_mask) |mask| {
            for (&bits, mask) |*byte, allowed| byte.* &= allowed;
        }
        if (self.hidden_piece) |index| bits[index / 8] &= ~(@as(u8, 0x80) >> @intCast(index % 8));
        try channel.send(.{ .bitfield = &bits });
        if (self.listen_port) |port| {
            var payload: [32]u8 = undefined;
            const hello_fields = try std.fmt.bufPrint(&payload, "d1:mde1:pi{d}ee", .{port});
            try channel.send(.{ .extended = .{ .id = 0, .payload = hello_fields } });
        }
        try channel.send(.unchoke);
    }

    fn serve(self: *Seed, channel: tcp.Channel) !void {
        var revealed = self.hidden_piece == null;
        while (true) {
            if (!revealed and self.blocks_served >= 10) {
                revealed = true;
                try channel.send(.{ .have = self.hidden_piece.? });
            }
            if (self.outage) |outage| if (outage.due(self.blocks_served)) return;
            const bytes = try channel.receive_frame();
            if (bytes.len < 5) continue;
            switch (bytes[4]) {
                6 => try self.answer(channel, (try wire.decode(bytes, channel.layout)).message),
                21 => try self.answer_hashes(channel, bytes),
                else => {},
            }
        }
    }

    fn answer(self: *Seed, channel: tcp.Channel, message: wire.Message) !void {
        const request = message.request;
        const span = piece_span(request.piece_index);
        const begin = span.start + request.begin_bytes;
        if (begin + request.length_bytes > span.end) return error.TestUnexpectedRange;
        var block: [wire.block_bytes_max]u8 = undefined;
        const data = block[0..request.length_bytes];
        @memcpy(data, self.fixture.content[begin..][0..request.length_bytes]);
        if (self.corrupt_piece == request.piece_index) data[0] ^= 0x5a;
        if (self.delay_ms != 0) try self.io.sleep(.fromMilliseconds(self.delay_ms), .awake);
        self.blocks_served += 1;
        try channel.send(.{ .piece = .{
            .piece_index = request.piece_index,
            .begin_bytes = request.begin_bytes,
            .block = data,
        } });
    }

    fn answer_hashes(self: *Seed, channel: tcp.Channel, bytes: []const u8) !void {
        const request = switch (try hash_wire.decode(bytes)) {
            .request => |value| value,
            else => return error.TestUnexpectedHash,
        };
        var hashes: [64 * 32]u8 = undefined;
        if (request.length > 64) return error.TestUnexpectedHash;
        try leaves_for(self.fixture, request, hashes[0 .. request.length * 32]);
        var output: [hash_wire.frame_bytes_max]u8 = undefined;
        try channel.write_all(try hash_wire.encode(.{ .hashes = .{
            .request = request,
            .hashes = hashes[0 .. request.length * 32],
        } }, &output));
    }
};

fn leaves_for(fixture: *const Fixture, request: hash_wire.Request, output: []u8) !void {
    const torrent = fixture.torrent;
    const file_index: usize = for (torrent.files, 0..) |file, index| {
        const span = file.pieces_root orelse continue;
        if (std.mem.eql(u8, torrent.source[span.start..span.end], &request.root)) break index;
    } else return error.TestUnknownRoot;
    const first: usize = if (file_index == 0) 0 else file_a_bytes;
    const length: usize = if (file_index == 0) file_a_bytes else file_b_bytes;
    for (0..request.length) |position| {
        const offset = (@as(usize, request.index) + position) * wire.block_bytes_max;
        const target = output[position * 32 ..][0..32];
        if (offset >= length) {
            @memset(target, 0);
            continue;
        }
        const end = @min(offset + wire.block_bytes_max, length);
        Sha256.hash(fixture.content[first + offset .. first + end], target, .{});
    }
}

fn closed(err: anyerror) bool {
    return switch (err) {
        error.EndOfStream,
        error.ConnectionResetByPeer,
        error.ConnectionReset,
        error.BrokenPipe,
        error.SocketUnconnected,
        error.ConnectionAborted,
        error.TruncatedFrame,
        => true,
        else => false,
    };
}

const Swarm = struct {
    seeds: [seeds_max]Seed = undefined,
    tasks: [seeds_max]?Io.Future(anyerror!void) = @splat(null),
    count: usize = 0,

    fn start(self: *Swarm, io: Io, fixture: *const Fixture, count: usize) !void {
        for (0..count) |index| {
            self.seeds[index] = .{
                .io = io,
                .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}),
                .fixture = fixture,
                .identity = @intCast(0x40 + index),
            };
            self.count += 1;
        }
    }

    fn launch(self: *Swarm, io: Io) !void {
        for (self.seeds[0..self.count], 0..) |*seed, index| {
            self.tasks[index] = try io.concurrent(Seed.run, .{seed});
        }
    }

    fn deinit(self: *Swarm, io: Io) void {
        for (&self.tasks) |*slot| {
            if (slot.*) |*task| _ = task.cancel(io) catch {};
            slot.* = null;
        }
        for (self.seeds[0..self.count]) |*seed| seed.server.deinit(io);
    }

    fn address(self: *const Swarm, index: usize) Io.net.IpAddress {
        return self.seeds[index].server.socket.address;
    }
};

const FetchPatch = struct {
    address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    peers_max: u8 = 4,
    inbound: ?incoming_tcp.Inbound = null,
    class_limiter: ?*class_rates.Limiter = null,
    work: ?*discovery_work.Work = null,
    dialing: ?dial_control.Dialing = null,
    pex_nodes: ?[]bencode.Node = null,
};

const Run = struct {
    fixture: *Fixture,
    scratch: *download.Workspace,
    temporary: std.testing.TmpDir,
    live: stream_module.Live = .{},
    live_inboxes: stream_module.InboxRecords = .{},
    peer_memory: ?download_peers.Arena = null,

    fn init(hybrid: bool) !Run {
        const fixture = try std.testing.allocator.create(Fixture);
        errdefer std.testing.allocator.destroy(fixture);
        try fixture.init(hybrid);
        return .{
            .fixture = fixture,
            .scratch = try std.testing.allocator.create(download.Workspace),
            .temporary = std.testing.tmpDir(.{}),
        };
    }

    fn deinit(self: *Run) void {
        self.live.close(testing_io);
        self.temporary.cleanup();
        std.testing.allocator.destroy(self.scratch);
        std.testing.allocator.destroy(self.fixture);
    }

    fn fetch_with(self: *Run, patch: FetchPatch) !void {
        const io = testing_io;
        var parent: [4096]u8 = undefined;
        const length = try self.temporary.dir.realPath(io, &parent);
        var path: [4096]u8 = undefined;
        try download.fetch(io, self.fixture.torrent, .{
            .address = patch.address,
            .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..length]}),
            .timeout_ms = 15000,
            .peer_timeout_ms = 3000,
            .peer_id = @splat(0x71),
            .live = &self.live,
            .peers_max = patch.peers_max,
            .inbound = patch.inbound,
            .class_limiter = patch.class_limiter,
            .peer_memory = self.peer_memory,
            .work = patch.work,
            .dialing = patch.dialing,
            .pex_nodes = patch.pex_nodes,
        }, self.scratch);
    }

    fn fetch(self: *Run, swarm: *Swarm, peers_max: u8) !void {
        const io = testing_io;
        self.live.bind_inboxes(&self.live_inboxes);
        for (1..swarm.count) |index| try self.live.peers.push(io, swarm.address(index));
        var parent: [4096]u8 = undefined;
        const length = try self.temporary.dir.realPath(io, &parent);
        var path: [4096]u8 = undefined;
        try download.fetch(io, self.fixture.torrent, .{
            .address = swarm.address(0),
            .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..length]}),
            .timeout_ms = 15000,
            .peer_timeout_ms = 3000,
            .peer_id = @splat(0x71),
            .live = &self.live,
            .peers_max = peers_max,
            .peer_memory = self.peer_memory,
        }, self.scratch);
    }

    fn expect_files(self: *Run) !void {
        const io = testing_io;
        self.live.close(io);
        const names = [_][]const u8{ "out/a", "out/b" };
        const spans = [_]Span{
            .{ .start = 0, .end = file_a_bytes },
            .{ .start = file_a_bytes, .end = content_bytes },
        };
        var bytes: [file_a_bytes]u8 = undefined;
        for (names, spans) |name, span| {
            const file = try self.temporary.dir.openFile(io, name, .{});
            defer file.close(io);
            const expected = self.fixture.content[span.start..span.end];
            const count = try file.readPositionalAll(io, bytes[0..expected.len], 0);
            try std.testing.expectEqual(expected.len, count);
            try std.testing.expectEqualSlices(u8, expected, bytes[0..count]);
            const stat = try file.stat(io);
            try std.testing.expectEqual(@as(u64, expected.len), stat.size);
        }
    }
};

fn eight_peer_download(hybrid: bool) !void {
    const io = testing_io;
    var run = try Run.init(hybrid);
    defer run.deinit();
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 8);
    for (swarm.seeds[0..swarm.count]) |*seed| seed.delay_ms = 3;
    try swarm.launch(io);
    try run.fetch(&swarm, 8);
    try run.expect_files();
    var contributing: u32 = 0;
    var total: u32 = 0;
    for (swarm.seeds[0..swarm.count]) |seed| {
        contributing += @intFromBool(seed.blocks_served != 0);
        total += seed.blocks_served;
    }
    try std.testing.expect(contributing >= 2);
    try std.testing.expect(total >= 44);
    for (run.scratch.candidates.records[0..run.scratch.candidates.len]) |record| {
        try std.testing.expect(record.status != .banned);
    }
}

test "v2 swarm: eight data peers download a pure v2 torrent with exact bytes" {
    try eight_peer_download(false);
}

fn scaled_download(hybrid: bool) !void {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var run = try Run.init(hybrid);
    defer run.deinit();
    var arena = try download_peers.Arena.init(allocator, seeds_max);
    defer arena.deinit(allocator);
    const swarm = try allocator.create(Swarm);
    defer allocator.destroy(swarm);
    swarm.* = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, seeds_max);
    var presence: Presence = .{ .expected = seeds_max };
    for (swarm.seeds[0..swarm.count]) |*seed| seed.presence = &presence;
    try swarm.launch(io);
    try std.testing.expectError(error.InvalidPeerLimit, run.fetch(swarm, seeds_max));
    run.peer_memory = arena;
    try run.fetch(swarm, seeds_max);
    try run.expect_files();
    try std.testing.expect(presence.peak.load(.acquire) >= seeds_max);
}

fn fetch_first(run: *Run, swarm: *const Swarm) anyerror!void {
    return run.fetch_with(.{
        .address = swarm.address(0),
        .peers_max = @intCast(swarm.count),
    });
}

const warm_threads = 64;

fn warm_thread(io: Io, started: *std.atomic.Value(u32)) void {
    _ = started.fetchAdd(1, .acq_rel);
    while (started.load(.acquire) < warm_threads)
        io.sleep(.fromMilliseconds(1), .awake) catch return;
}

fn warm_up(io: Io) !void {
    var started: std.atomic.Value(u32) = .init(0);
    var group: Io.Group = .init;
    defer group.cancel(io);
    for (0..warm_threads) |_| try group.concurrent(io, warm_thread, .{ io, &started });
    try group.await(io);
}

fn wait_present(io: Io, presence: *const Presence) !void {
    for (0..5000) |_| {
        if (presence.live.load(.acquire) != 0) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "v2 swarm: peers without memory are connected once memory is back" {
    if (comptime builtin.os.tag != .windows) return error.SkipZigTest;
    const io = testing_io;
    const allocator = std.heap.page_allocator;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    var run = try Run.init(false);
    defer run.deinit();
    var arena = try download_peers.Arena.init(allocator, 8);
    defer arena.deinit(allocator);
    try arena.region().commit_base();
    run.peer_memory = arena;
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 8);
    var presence: Presence = .{ .expected = 8 };
    for (swarm.seeds[0..swarm.count]) |*seed| seed.presence = &presence;
    try warm_up(io);
    try swarm.launch(io);
    run.live.bind_inboxes(&run.live_inboxes);
    var fetched = try io.concurrent(fetch_first, .{ &run, &swarm });
    defer fetched.cancel(io) catch {};
    try wait_present(io, &presence);
    try io.sleep(.fromMilliseconds(100), .awake);
    try limit.allow(16 * 1024);
    for (1..swarm.count) |index| try run.live.peers.push(io, swarm.address(index));
    try io.sleep(.fromMilliseconds(200), .awake);
    try std.testing.expectEqual(@as(u32, 1), presence.peak.load(.acquire));
    try limit.lift();
    try fetched.await(io);
    try run.expect_files();
    try std.testing.expectEqual(@as(u32, 8), presence.peak.load(.acquire));
    for (run.scratch.candidates.records[0..run.scratch.candidates.len]) |record| {
        try std.testing.expect(record.status != .banned);
    }
}

test "v2 swarm scale: forty data peers stay connected at once through a startup arena" {
    try scaled_download(false);
}

test "v2 swarm scale: forty hybrid data peers stay connected at once through a startup arena" {
    try scaled_download(true);
}

test "v2 swarm: eight data peers download a hybrid torrent with exact bytes" {
    try eight_peer_download(true);
}

test "v2 swarm: a corrupt peer is banned by merkle while the honest peer completes" {
    const io = testing_io;
    var run = try Run.init(false);
    defer run.deinit();
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 2);
    swarm.seeds[0].hidden_piece = 4;
    swarm.seeds[0].delay_ms = 3;
    swarm.seeds[1].corrupt_piece = 4;
    try swarm.launch(io);
    try run.fetch(&swarm, 2);
    try run.expect_files();
    const pool = &run.scratch.candidates;
    var banned: u32 = 0;
    for (pool.records[0..pool.len]) |record| {
        const corrupt = record.address.eql(&swarm.address(1));
        try std.testing.expectEqual(corrupt, record.status == .banned);
        banned += @intFromBool(record.status == .banned);
    }
    try std.testing.expectEqual(@as(u32, 1), banned);
}

const Bench = struct {
    fixture: *Fixture,
    workspace: *v2_swarm.Workspace,
    pool: candidates_module.Pool = .{},
    verified: [3]u8 = @splat(0),
    priorities: [piece_count]u8 = @splat(block_picker.priority_default),
    shared: v2_swarm.Shared = undefined,

    fn init(self: *Bench, config: v2_swarm.Config) !void {
        return self.init_priorities(config, @splat(block_picker.priority_default));
    }

    fn init_priorities(
        self: *Bench,
        config: v2_swarm.Config,
        priorities: [piece_count]u8,
    ) !void {
        self.* = .{
            .fixture = try std.testing.allocator.create(Fixture),
            .workspace = try std.testing.allocator.create(v2_swarm.Workspace),
            .priorities = priorities,
        };
        try self.fixture.init(false);
        for (0..2) |index| {
            const address: Io.net.IpAddress = .{ .ip4 = .loopback(@intCast(index + 1)) };
            const candidate = try self.pool.admit_direct(address);
            try self.pool.activate(candidate);
        }
        self.shared = try v2_swarm.Shared.init(.{
            .io = testing_io,
            .torrent = self.fixture.torrent,
            .storage = undefined,
            .workspace = self.workspace,
            .candidates = &self.pool,
            .verified = &self.verified,
            .priorities = &self.priorities,
            .finish_ms = Io.Clock.awake.now(testing_io).toMilliseconds() + 5000,
            .seed = 1,
            .config = config,
        });
        try self.shared.connect_worker(0, 0);
        try self.shared.connect_worker(1, 1);
    }

    fn deinit(self: *Bench) void {
        std.testing.allocator.destroy(self.workspace);
        std.testing.allocator.destroy(self.fixture);
    }

    fn pick(self: *Bench, worker: u8, output: []block_picker.Block) ![]block_picker.Block {
        return self.pick_within(worker, output, .{});
    }

    fn pick_within(
        self: *Bench,
        worker: u8,
        output: []block_picker.Block,
        limits: v2_swarm.PickLimits,
    ) ![]block_picker.Block {
        const all: [3]u8 = .{ 0xff, 0xff, 0xfe };
        return self.shared.pick_within(worker, &all, output, limits);
    }

    fn deliver(
        self: *Bench,
        worker: u8,
        block: block_picker.Block,
        corrupt: bool,
    ) !v2_swarm.Received {
        const span = piece_span(block.piece_index);
        const begin = block.block_index * wire.block_bytes_max;
        const length = @min(wire.block_bytes_max, span.end - span.start - begin);
        var bytes: [wire.block_bytes_max]u8 = undefined;
        @memcpy(bytes[0..length], self.fixture.content[span.start + begin ..][0..length]);
        if (corrupt) bytes[7] ^= 0x01;
        return self.shared.accept(worker, .{
            .piece_index = block.piece_index,
            .begin_bytes = @intCast(begin),
            .block = bytes[0..length],
        });
    }
};

test "v2 swarm inbound room: the oldest half-open helper is evicted like the v1 swarm" {
    var bench: Bench = undefined;
    try bench.init(.{ .peers_max = 4 });
    defer bench.deinit();
    try std.testing.expect(!bench.shared.request_room());
    bench.shared.mark_connecting(0);
    try std.testing.expect(!bench.shared.request_room());
    bench.shared.mark_connecting(2);
    bench.shared.connecting_since_ms[2] = 10;
    bench.shared.mark_connecting(3);
    bench.shared.connecting_since_ms[3] = 20;
    try std.testing.expect(bench.shared.request_room());
    try std.testing.expect(bench.shared.evicted(2));
    try std.testing.expect(!bench.shared.evicted(3) and !bench.shared.evicted(0));
    try bench.shared.connect_worker(2, null);
    try std.testing.expect(bench.shared.evicted(2));
    try std.testing.expect(!try bench.shared.identified(2, @splat(9), .outgoing));
    try std.testing.expectEqual(@as(?i64, null), bench.shared.connecting_since_ms[2]);
    try std.testing.expect(bench.shared.request_room());
    try std.testing.expect(bench.shared.evicted(3));
    try std.testing.expectEqual(@as(u64, 2), bench.shared.inbound_evictions);
    bench.shared.clear_connecting(3);
    try std.testing.expect(!bench.shared.request_room());
}

test "v2 swarm BEP 40: yourip ranks candidates and evicts the lowest priority peer" {
    var bench: Bench = undefined;
    try bench.init(.{ .peers_max = 2 });
    defer bench.deinit();
    const local = try Io.net.IpAddress.parseLiteral("123.213.32.10:0");
    const near = try Io.net.IpAddress.parseLiteral("123.213.32.234:2");
    const far = try Io.net.IpAddress.parseLiteral("98.76.54.32:1");
    const priority = @import("../peer/peer_priority.zig");
    const high = if (try priority.priority(local, near) > try priority.priority(local, far))
        near
    else
        far;
    const low = if (high.eql(&near)) far else near;
    const other = try Io.net.IpAddress.parseLiteral("[2001:db8::1]:3");
    bench.shared.addresses[0] = other;
    bench.shared.addresses[1] = low;
    bench.shared.consider_eviction_locked(false);
    try std.testing.expect(!bench.shared.evicted(0) and !bench.shared.evicted(1));
    bench.shared.learn_external_locked(local);
    bench.shared.learn_external_locked(far);
    try std.testing.expect(bench.pool.priority_local.?.eql(&local));
    bench.shared.consider_eviction_locked(false);
    try std.testing.expect(!bench.shared.evicted(1));
    _ = try bench.pool.admit_direct(high);
    bench.shared.consider_eviction_locked(false);
    try std.testing.expect(bench.shared.evicted(1));
    try std.testing.expect(!bench.shared.evicted(0));
    try std.testing.expectEqual(@as(u64, 1), bench.shared.priority_evictions);
    bench.shared.consider_eviction_locked(false);
    try std.testing.expectEqual(@as(u64, 1), bench.shared.priority_evictions);
}

test "v2 swarm smart ban: merkle leaves blame only the contributor of the corrupt block" {
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    var bench: Bench = undefined;
    try bench.init(.{ .hooks = .{ .bans = &bans } });
    defer bench.deinit();
    var first: [1]block_picker.Block = undefined;
    var second: [1]block_picker.Block = undefined;
    const honest = try bench.pick(0, &first);
    const corrupt = try bench.pick(1, &second);
    try std.testing.expectEqual(honest[0].piece_index, corrupt[0].piece_index);
    try std.testing.expect(honest[0].block_index != corrupt[0].block_index);
    try std.testing.expectEqual(v2_swarm.Received.stored, try bench.deliver(0, honest[0], false));
    try std.testing.expectEqual(v2_swarm.Received.failed, try bench.deliver(1, corrupt[0], true));
    try std.testing.expectEqual(@as(u32, 0), bench.shared.banned_peers);
    try std.testing.expect(try bench.shared.take_query(1) != null);
    try std.testing.expect(try bench.shared.reject_query(1, bench.workspace.queries[0].?.request));
    const request = (try bench.shared.take_query(0)) orelse return error.TestQueryMissing;
    try std.testing.expectEqual(@as(u32, 0), request.base_layer);
    try std.testing.expectEqual(@as(u32, 2), request.length);
    var hashes: [64]u8 = undefined;
    try leaves_for(bench.fixture, request, &hashes);
    const resolved = try bench.shared.resolve_query(0, .{ .request = request, .hashes = &hashes });
    try std.testing.expect(resolved.matched and !resolved.banned_self);
    try std.testing.expectEqual(candidates_module.Status.banned, bench.pool.records[1].status);
    try std.testing.expectEqual(candidates_module.Status.active, bench.pool.records[0].status);
    try std.testing.expect(bench.shared.evicted(1) and !bench.shared.evicted(0));
    try std.testing.expectEqual(@as(?hash_wire.Request, null), try bench.shared.take_query(0));
    try std.testing.expect(bans.banned(bench.pool.records[1].address));
}

fn open_mixed_query(bench: *Bench) !void {
    var first: [1]block_picker.Block = undefined;
    var second: [1]block_picker.Block = undefined;
    const honest = try bench.pick(0, &first);
    const corrupt = try bench.pick(1, &second);
    try std.testing.expectEqual(v2_swarm.Received.stored, try bench.deliver(0, honest[0], false));
    try std.testing.expectEqual(v2_swarm.Received.failed, try bench.deliver(1, corrupt[0], true));
}

test "v2 swarm smart ban: hash queries track every worker index up to the peer capacity" {
    var bench: Bench = undefined;
    try bench.init(.{});
    defer bench.deinit();
    try open_mixed_query(&bench);
    var worker: u8 = 0;
    while (worker < v2_swarm.peers_capacity) : (worker += 1) {
        const request = (try bench.shared.take_query(worker)) orelse
            return error.TestQueryMissing;
        try std.testing.expect(try bench.shared.reject_query(worker, request));
    }
    try std.testing.expectEqual(@as(?hash_wire.Request, null), try bench.shared.take_query(200));
    try std.testing.expectEqual(@as(?hash_wire.Request, null), try bench.shared.take_query(5));
    bench.shared.release_worker(5);
    try std.testing.expect(try bench.shared.take_query(5) != null);
    try std.testing.expectEqual(@as(?hash_wire.Request, null), try bench.shared.take_query(200));
}

test "v2 swarm smart ban: stale hash queries expire and free their slot" {
    var bench: Bench = undefined;
    try bench.init(.{});
    defer bench.deinit();
    try open_mixed_query(&bench);
    const query = &bench.workspace.queries[0].?;
    query.opened_ms -= v2_swarm.query_ms_max - 1000;
    try std.testing.expect(try bench.shared.take_query(0) != null);
    query.opened_ms -= v2_swarm.query_ms_max;
    try std.testing.expect(try bench.shared.take_query(1) == null);
    try std.testing.expect(bench.workspace.queries[0] != null);
    query.opened_ms -= v2_swarm.query_ms_max;
    try std.testing.expect(try bench.shared.take_query(1) == null);
    try std.testing.expect(bench.workspace.queries[0] == null);
}

test "v2 swarm smart ban: a recycled candidate slot is never banned for an old contribution" {
    var bench: Bench = undefined;
    try bench.init(.{});
    defer bench.deinit();
    try open_mixed_query(&bench);
    const request = (try bench.shared.take_query(0)) orelse return error.TestQueryMissing;
    const stale = bench.pool.peer_key(1);
    bench.pool.generations[1] +%= 1;
    try std.testing.expectEqual(@as(?u8, null), bench.pool.key_index(stale));
    var hashes: [64]u8 = undefined;
    try leaves_for(bench.fixture, request, &hashes);
    const resolved = try bench.shared.resolve_query(0, .{ .request = request, .hashes = &hashes });
    try std.testing.expect(resolved.matched and !resolved.banned_self);
    try std.testing.expectEqual(@as(u32, 0), bench.shared.banned_peers);
    try std.testing.expectEqual(candidates_module.Status.active, bench.pool.records[1].status);
    try std.testing.expect(!bench.shared.evicted(1));
}

test "v2 swarm smart ban: forged leaf hashes are rejected against the piece layer" {
    var bench: Bench = undefined;
    try bench.init(.{});
    defer bench.deinit();
    var first: [1]block_picker.Block = undefined;
    var second: [1]block_picker.Block = undefined;
    const honest = try bench.pick(0, &first);
    const corrupt = try bench.pick(1, &second);
    _ = try bench.deliver(0, honest[0], false);
    _ = try bench.deliver(1, corrupt[0], true);
    const request = (try bench.shared.take_query(1)) orelse return error.TestQueryMissing;
    var hashes: [64]u8 = undefined;
    try leaves_for(bench.fixture, request, &hashes);
    hashes[0] ^= 0xff;
    try std.testing.expectError(
        error.MerkleRootMismatch,
        bench.shared.resolve_query(1, .{ .request = request, .hashes = &hashes }),
    );
    try std.testing.expectEqual(@as(u32, 0), bench.shared.banned_peers);
    try std.testing.expect(try bench.shared.take_query(0) != null);
}

test "v2 swarm commit: a piece that lost its priority before commit is dropped not written" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "unwanted", .{ .read = true });
    defer file.close(io);
    var bench: Bench = undefined;
    try bench.init(.{});
    defer bench.deinit();
    bench.shared.storage = .{ .single = file };
    var blocks: [2]block_picker.Block = undefined;
    const picked = try bench.pick(0, &blocks);
    try std.testing.expectEqual(@as(usize, 2), picked.len);
    const index = picked[0].piece_index;
    try std.testing.expectEqual(index, picked[1].piece_index);
    const remaining = bench.shared.remaining;
    bench.priorities[index] = 0;
    try std.testing.expectEqual(v2_swarm.Received.stored, try bench.deliver(0, picked[0], false));
    try std.testing.expectEqual(v2_swarm.Received.stored, try bench.deliver(0, picked[1], false));
    try std.testing.expect(!v2_swarm.has(&bench.verified, index));
    try std.testing.expectEqual(@as(?usize, null), bench.workspace.picker.slot_index(index));
    try std.testing.expectEqual(remaining, bench.shared.remaining);
    try std.testing.expectEqual(@as(u64, 0), (try file.stat(io)).size);
}

test "v2 swarm smart ban: a sole contributor of a failed piece is banned immediately" {
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    var bench: Bench = undefined;
    try bench.init(.{ .hooks = .{ .bans = &bans } });
    defer bench.deinit();
    var blocks: [2]block_picker.Block = undefined;
    const picked = try bench.pick(1, &blocks);
    try std.testing.expectEqual(@as(usize, 2), picked.len);
    try std.testing.expectEqual(v2_swarm.Received.stored, try bench.deliver(1, picked[0], true));
    const outcome = try bench.deliver(1, picked[1], false);
    try std.testing.expectEqual(v2_swarm.Received.banned_self, outcome);
    try std.testing.expectEqual(candidates_module.Status.banned, bench.pool.records[1].status);
    try std.testing.expectEqual(@as(?hash_wire.Request, null), try bench.shared.take_query(0));
    try std.testing.expect(bans.banned(bench.pool.records[1].address));
    try std.testing.expectEqual(@as(usize, 1), bans.count());
}

test "v2 swarm verification: a helper reports a corrupt piece to the peer that sent it" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var bench: Bench = undefined;
    try bench.init(.{});
    defer bench.deinit();
    bench.shared.open_verifying(pool);
    defer bench.shared.close_verifying();
    var blocks: [2]block_picker.Block = undefined;
    const picked = try bench.pick(1, &blocks);
    const index = picked[0].piece_index;
    try std.testing.expectEqual(v2_swarm.Received.stored, try bench.deliver(1, picked[0], true));
    try std.testing.expectEqual(v2_swarm.Received.stored, try bench.deliver(1, picked[1], false));
    while (bench.shared.verify_jobs.assist(io)) {}
    try std.testing.expect(!bench.shared.take_mismatch(0));
    try std.testing.expect(bench.shared.take_mismatch(1));
    try std.testing.expect(!bench.shared.take_mismatch(1));
    try std.testing.expect(!v2_swarm.has(&bench.verified, index));
    try std.testing.expectEqual(candidates_module.Status.banned, bench.pool.records[1].status);
}

fn help_verifying(shared: *v2_swarm.Shared) Io.Cancelable!void {
    _ = shared.verify_jobs.assist(shared.io);
    try shared.io.checkCancel();
}

fn unlock_later(shared: *v2_swarm.Shared) void {
    shared.io.sleep(.fromMilliseconds(100), .awake) catch {};
    shared.commit_mutex.unlock(shared.io);
}

test "v2 swarm verification: a stop order given while a peer verifies still stops the peer" {
    const io = testing_io;
    var bench: Bench = undefined;
    try bench.init(.{});
    defer bench.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "stopped", .{ .read = true });
    defer file.close(io);
    const shared = &bench.shared;
    shared.storage = .{ .single = file };
    shared.open_verifying(null);
    defer shared.close_verifying();
    shared.verify_jobs.jobs_limit = 1;
    for (&shared.verify_jobs.helpers) |*helper| helper.phase = .running;
    var blocks: [2]block_picker.Block = undefined;
    const picked = try bench.pick(0, &blocks);
    for (picked) |block|
        try std.testing.expectEqual(v2_swarm.Received.stored, try bench.deliver(0, block, false));
    try std.testing.expectEqual(@as(u8, 1), shared.verify_jobs.len);
    shared.commit_mutex.lockUncancelable(io);
    var helping = try io.concurrent(help_verifying, .{shared});
    while (shared.commit_mutex.state.load(.acquire) != .contended)
        try io.sleep(.fromMilliseconds(1), .awake);
    var unlocking = try io.concurrent(unlock_later, .{shared});
    defer unlocking.await(io);
    try std.testing.expectError(error.Canceled, helping.cancel(io));
    try std.testing.expectEqual(@as(?anyerror, null), shared.failure);
    try std.testing.expect(v2_swarm.has(&bench.verified, picked[0].piece_index));
}

test "v2 swarm verification: helpers store every piece and signal the end of the transfer" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var bench: Bench = undefined;
    try bench.init(.{});
    defer bench.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "verified", .{ .read = true });
    defer file.close(io);
    bench.shared.storage = .{ .single = file };
    bench.shared.open_verifying(pool);
    defer bench.shared.close_verifying();
    var blocks: [2]block_picker.Block = undefined;
    while (true) {
        const picked = try bench.pick(0, &blocks);
        if (picked.len == 0 and !bench.shared.verify_jobs.assist(io)) break;
        for (picked) |block| {
            const received = try bench.deliver(0, block, false);
            try std.testing.expect(received == .stored or received == .verified);
        }
    }
    try std.testing.expect(try bench.shared.complete());
    try std.testing.expect(bench.shared.settled.isSet());
}

fn PieceOf(comptime piece_length_bytes: u32) type {
    return struct {
        const Self = @This();
        const length_bytes = piece_length_bytes - 5;
        const poisoned_index = @min(100, block_count / 2);
        const block_count = length_bytes / wire.block_bytes_max + 1;

        content: [length_bytes]u8,
        source: [512]u8,
        nodes: [64]bencode.Node,
        files: [1]torrent_module.File,
        paths: [2]bencode.Span,
        torrent: torrent_module.Torrent,
        workspace: v2_swarm.Workspace,
        verified: [1]u8,
        priorities: [1]u8,
        candidates: candidates_module.Pool,
        shared: v2_swarm.Shared,

        fn init(self: *Self, output: Io.File, pool: *job_pool.Pool) !void {
            for (&self.content, 0..) |*byte, index| byte.* = @truncate(index / 251);
            const root = try merkle.root(&self.content);
            var writer: Io.Writer = .fixed(&self.source);
            try writer.print("d4:infod9:file treed1:ad0:d6:lengthi{d}e11:pieces root32:", .{
                length_bytes,
            });
            try writer.writeAll(&root);
            try writer.print("eee12:meta versioni2e4:name1:t12:piece lengthi{d}ee", .{
                piece_length_bytes,
            });
            try writer.writeAll("12:piece layersdee");
            self.torrent = try torrent_module.parse(writer.buffered(), .{
                .nodes = &self.nodes,
                .files = &self.files,
                .path_components = &self.paths,
            });
            self.verified = .{0};
            self.priorities = .{block_picker.priority_default};
            self.candidates = .{};
            for (1..3) |port| {
                const address: Io.net.IpAddress = .{ .ip4 = .loopback(@intCast(port)) };
                try self.candidates.activate(try self.candidates.admit_direct(address));
            }
            self.shared = try v2_swarm.Shared.init(.{
                .io = testing_io,
                .torrent = self.torrent,
                .storage = .{ .single = output },
                .workspace = &self.workspace,
                .candidates = &self.candidates,
                .verified = &self.verified,
                .priorities = &self.priorities,
                .finish_ms = Io.Clock.awake.now(testing_io).toMilliseconds() + 10000,
                .seed = 1,
            });
            for (0..2) |worker| try self.shared.connect_worker(@intCast(worker), @intCast(worker));
            self.shared.open_verifying(pool);
        }

        fn deliver_piece(self: *Self, poisoned: bool) !void {
            return self.deliver_blocks(block_count, poisoned);
        }

        fn deliver_blocks(self: *Self, count: usize, poisoned: bool) !void {
            try self.queue_blocks(count, poisoned);
            while (self.shared.verify_jobs.assist(testing_io)) {}
        }

        fn queue_blocks(self: *Self, count: usize, poisoned: bool) !void {
            var blocks: [block_count]block_picker.Block = undefined;
            const picked = try self.shared.pick(0, "\x80", blocks[0..count]);
            try std.testing.expectEqual(count, picked.len);
            for (picked, 0..) |block, index| {
                const begin = block.block_index * wire.block_bytes_max;
                const end = @min(begin + wire.block_bytes_max, length_bytes);
                var bytes: [wire.block_bytes_max]u8 = undefined;
                const payload = bytes[0 .. end - begin];
                @memcpy(payload, self.content[begin..end]);
                const worker: u8 = @intFromBool(poisoned and index == poisoned_index);
                if (worker == 1) payload[3] ^= 0x10;
                const received = try self.shared.accept(worker, .{
                    .piece_index = 0,
                    .begin_bytes = begin,
                    .block = payload,
                });
                try std.testing.expect(received != .ignored);
            }
        }
    };
}

const LargePiece = PieceOf(4 * 1024 * 1024);

test "v2 swarm verification: a large piece stays in memory and its repeat poisoner is banned" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const output = try temporary.dir.createFile(io, "large", .{ .read = true });
    defer output.close(io);
    const large = try std.testing.allocator.create(LargePiece);
    defer std.testing.allocator.destroy(large);
    try large.init(output, pool);
    defer large.shared.close_verifying();
    try std.testing.expect(!large.shared.staged);
    const statuses = &large.candidates.records;
    for (0..4) |_| {
        try std.testing.expect(statuses[1].status != .banned);
        try large.deliver_piece(true);
        try std.testing.expectEqual(@as(u8, 0), large.verified[0]);
    }
    try std.testing.expectEqual(candidates_module.Status.banned, statuses[1].status);
    try large.deliver_piece(false);
    try std.testing.expect(try large.shared.complete());
    const stored = try std.testing.allocator.alloc(u8, LargePiece.length_bytes);
    defer std.testing.allocator.free(stored);
    try std.testing.expectEqual(stored.len, try output.readPositionalAll(io, stored, 0));
    try std.testing.expectEqualSlices(u8, &large.content, stored);
}

test "v2 swarm verification: hashed chunks reach the file and free their memory early" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const output = try temporary.dir.createFile(io, "early", .{ .read = true });
    defer output.close(io);
    const large = try std.testing.allocator.create(LargePiece);
    defer std.testing.allocator.destroy(large);
    try large.init(output, pool);
    defer large.shared.close_verifying();
    const early = LargePiece.block_count - 1;
    try large.deliver_blocks(early, false);
    const held = &large.workspace.blocks;
    try std.testing.expectEqual(@as(u32, v2_leaves.chunk_blocks_max - 1), held.held());
    try std.testing.expect((try output.stat(io)).size != 0);
    try std.testing.expectEqual(@as(u8, 0), large.verified[0]);
    try large.deliver_blocks(1, false);
    try std.testing.expect(try large.shared.complete());
    try std.testing.expectEqual(@as(u32, 0), held.held());
    const stored = try std.testing.allocator.alloc(u8, LargePiece.length_bytes);
    defer std.testing.allocator.free(stored);
    try std.testing.expectEqual(stored.len, try output.readPositionalAll(io, stored, 0));
    try std.testing.expectEqualSlices(u8, &large.content, stored);
}

test "v2 swarm verification: the chunk completing a corrupt piece never reaches the file" {
    const io = testing_io;
    const chunk_bytes = v2_leaves.chunk_blocks_max * wire.block_bytes_max;
    const Paired = PieceOf(2 * chunk_bytes);
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const paired = try std.testing.allocator.create(Paired);
    defer std.testing.allocator.destroy(paired);
    const stored = try std.testing.allocator.alloc(u8, Paired.length_bytes);
    defer std.testing.allocator.free(stored);
    const output = try temporary.dir.createFile(io, "paired", .{ .read = true });
    defer output.close(io);
    try paired.init(output, pool);
    defer paired.shared.close_verifying();
    try paired.deliver_piece(true);
    try std.testing.expectEqual(@as(u8, 0), paired.verified[0]);
    @memset(stored, 0);
    _ = try output.readPositionalAll(io, stored, 0);
    const first_written = !std.mem.allEqual(u8, stored[0..chunk_bytes], 0);
    const second_written = !std.mem.allEqual(u8, stored[chunk_bytes..], 0);
    try std.testing.expect(first_written != second_written);
}

const CrossedWrites = struct {
    const crossing_ms_max = 5000;

    var base: Io = undefined;
    var vtable: Io.VTable = undefined;
    var workspace: *storage_files.Workspace = undefined;
    var entered: std.atomic.Value(u32) = .init(0);
    var inside: std.atomic.Value(u32) = .init(0);
    var inside_max: std.atomic.Value(u32) = .init(0);
    var held_back: std.atomic.Value(bool) = .init(false);
    var unclaimed: std.atomic.Value(u32) = .init(0);

    fn open(io: Io, target: *storage_files.Workspace) Io {
        base = io;
        vtable = io.vtable.*;
        vtable.fileWritePositional = write;
        workspace = target;
        entered = .init(0);
        inside = .init(0);
        inside_max = .init(0);
        held_back = .init(false);
        unclaimed = .init(0);
        return .{ .userdata = io.userdata, .vtable = &vtable };
    }

    fn write(
        userdata: ?*anyopaque,
        file: Io.File,
        header: []const u8,
        data: []const []const u8,
        splat: usize,
        offset: u64,
    ) Io.File.WritePositionalError!usize {
        _ = inside_max.fetchMax(inside.fetchAdd(1, .acq_rel) + 1, .acq_rel);
        defer _ = inside.fetchSub(1, .acq_rel);
        check_claimed(file);
        if (entered.fetchAdd(1, .acq_rel) < 2) wait_crossing();
        check_claimed(file);
        return base.vtable.fileWritePositional(userdata, file, header, data, splat, offset);
    }

    fn wait_crossing() void {
        for (0..crossing_ms_max) |_| {
            if (inside_max.load(.acquire) == 2) return;
            if (workspace.pool_lock.state.load(.acquire) == .contended)
                return held_back.store(true, .release);
            base.sleep(.fromMilliseconds(1), .awake) catch return;
        }
    }

    fn check_claimed(file: Io.File) void {
        for (workspace.active_entries()) |entry| {
            if (workspace.pooled() and !entry.handle_open) continue;
            if (entry.file.handle == file.handle and entry.access == .exclusive) return;
        }
        _ = unclaimed.fetchAdd(1, .acq_rel);
    }
};

const TwoFiles = struct {
    const chunk = v2_leaves.chunk_blocks_max;
    const piece_blocks = 2 * chunk;
    const piece_length_bytes = piece_blocks * wire.block_bytes_max;
    const file_bytes = piece_length_bytes - 5;

    content: [2][file_bytes]u8,
    source: [512]u8,
    nodes: [64]bencode.Node,
    files: [2]torrent_module.File,
    paths: [4]bencode.Span,
    torrent: torrent_module.Torrent,
    workspace: v2_swarm.Workspace,
    storage_workspace: v2_storage.Workspace,
    verified: [1]u8,
    priorities: [2]u8,
    candidates: candidates_module.Pool,
    shared: v2_swarm.Shared,

    fn describe(self: *TwoFiles) !void {
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod9:file treed");
        for (&self.content, "ab", 0..) |*content, name, file| {
            for (content, 0..) |*byte, index| byte.* = @truncate(index / 251 + 97 * file);
            try writer.print("1:{c}d0:d6:lengthi{d}e11:pieces root32:", .{ name, file_bytes });
            try writer.writeAll(&try merkle.root(content));
            try writer.writeAll("ee");
        }
        try writer.print("e12:meta versioni2e4:name1:t12:piece lengthi{d}ee", .{
            piece_length_bytes,
        });
        try writer.writeAll("12:piece layersdee");
        self.torrent = try torrent_module.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }

    fn start(self: *TwoFiles, storage: storage_files.Storage, pool: *job_pool.Pool) !void {
        self.verified = .{0};
        self.priorities = @splat(block_picker.priority_default);
        self.candidates = .{};
        try std.testing.expect(try verified_files.settle(testing_io, storage, .{
            .bits = &self.verified,
            .layout = .{ .v2 = self.torrent.files },
        }));
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
        try self.candidates.activate(try self.candidates.admit_direct(address));
        self.shared = try v2_swarm.Shared.init(.{
            .io = CrossedWrites.open(testing_io, storage.multi),
            .torrent = self.torrent,
            .storage = storage,
            .workspace = &self.workspace,
            .candidates = &self.candidates,
            .verified = &self.verified,
            .priorities = &self.priorities,
            .finish_ms = Io.Clock.awake.now(testing_io).toMilliseconds() + 30000,
            .seed = 1,
        });
        try self.shared.connect_worker(0, 0);
        self.shared.open_verifying(pool);
    }

    fn deliver(self: *TwoFiles) !void {
        var blocks: [2 * piece_blocks]block_picker.Block = undefined;
        const picked = try self.shared.pick(0, "\xc0", &blocks);
        try std.testing.expectEqual(blocks.len, picked.len);
        for (0..2) |half| for (picked) |block| {
            if (block.block_index / chunk != half) continue;
            const begin = block.block_index * wire.block_bytes_max;
            const end = @min(begin + wire.block_bytes_max, file_bytes);
            const received = try self.shared.accept(0, .{
                .piece_index = block.piece_index,
                .begin_bytes = begin,
                .block = self.content[block.piece_index][begin..end],
            });
            try std.testing.expect(received != .ignored);
        };
        while (self.shared.verify_jobs.assist(testing_io)) {}
    }
};

fn cross_two_writes(file_pool_size: u32) !void {
    const allocator = std.testing.allocator;
    const io = testing_io;
    const pool = try allocator.create(job_pool.Pool);
    defer allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    var memory = try storage_files.Memory.init(allocator, .{ .file_pool_size = 1 });
    defer memory.deinit(allocator);
    const crossed = try allocator.create(TwoFiles);
    defer allocator.destroy(crossed);
    try crossed.describe();
    const storage = try v2_storage.open_native(io, crossed.torrent, .{
        .path = try std.fmt.bufPrint(&path, "{s}/crossed", .{parent[0..length]}),
        .memory = memory,
        .file_pool_size = file_pool_size,
    }, &crossed.storage_workspace);
    defer storage.close(io);
    try std.testing.expectEqual(file_pool_size != 0, storage.multi.pooled());
    try crossed.start(storage, pool);
    defer crossed.shared.close_verifying();
    try crossed.deliver();
    try std.testing.expect(try crossed.shared.complete());
    const inside_max: u32 = if (file_pool_size == 0) 2 else 1;
    try std.testing.expectEqual(inside_max, CrossedWrites.inside_max.load(.acquire));
    try std.testing.expectEqual(file_pool_size != 0, CrossedWrites.held_back.load(.acquire));
    try std.testing.expectEqual(@as(u32, 0), CrossedWrites.unclaimed.load(.acquire));
    for (&crossed.content, [_][]const u8{ "crossed/a", "crossed/b" }) |*content, name| {
        const stored = try temporary.dir.readFileAlloc(io, name, allocator, .unlimited);
        defer allocator.free(stored);
        try std.testing.expectEqualSlices(u8, content, stored);
    }
}

test "v2 swarm verification: two files are written at the same time under their own locks" {
    try cross_two_writes(0);
}

test "v2 swarm verification: a pool of one file makes the second write wait its turn" {
    try cross_two_writes(1);
}

test "v2 swarm resume: a killed early write resumes from the file without a strike" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const output = try temporary.dir.createFile(io, "killed", .{ .read = true });
    defer output.close(io);
    const fixture = try LiveFixture.create();
    defer std.testing.allocator.destroy(fixture);
    const large = try std.testing.allocator.create(LargePiece);
    defer std.testing.allocator.destroy(large);
    try large.init(output, pool);
    defer large.shared.close_verifying();
    large.shared.config.live = &fixture.live;
    const received = v2_leaves.chunk_blocks_max + 4;
    try large.deliver_blocks(received, false);
    large.shared.publish_live();
    try output.setLength(io, LargePiece.length_bytes);
    for (0..2) |_| {
        large.shared.close_verifying();
        try large.init(output, pool);
        large.shared.config.live = &fixture.live;
        try large.shared.capture_unfinished();
        try large.shared.restore_unfinished();
        try std.testing.expectEqual(
            @as(u32, v2_leaves.chunk_blocks_max),
            large.shared.restored_blocks,
        );
        large.shared.publish_live();
    }
    try large.deliver_blocks(LargePiece.block_count - v2_leaves.chunk_blocks_max, false);
    try std.testing.expect(try large.shared.complete());
    for (large.candidates.records[0..2]) |record|
        try std.testing.expect(record.status != .banned);
}

test "v2 swarm resume: blocks of jobs dropped at a stop are requested again" {
    const io = testing_io;
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const output = try temporary.dir.createFile(io, "dropped", .{ .read = true });
    defer output.close(io);
    const fixture = try LiveFixture.create();
    defer std.testing.allocator.destroy(fixture);
    const large = try std.testing.allocator.create(LargePiece);
    defer std.testing.allocator.destroy(large);
    try large.init(output, pool);
    defer large.shared.close_verifying();
    large.shared.config.live = &fixture.live;
    for (&large.shared.verify_jobs.helpers) |*helper| helper.phase = .running;
    const jobs_waiting = 3;
    try large.queue_blocks(jobs_waiting * v2_leaves.chunk_blocks_max, false);
    try std.testing.expectEqual(@as(u8, jobs_waiting), large.shared.verify_jobs.len);
    large.shared.close_verifying();
    try std.testing.expectEqual(@as(u8, 0), large.shared.verify_jobs.len);
    large.shared.publish_live();
    try large.init(output, pool);
    large.shared.config.live = &fixture.live;
    try large.shared.capture_unfinished();
    try large.shared.restore_unfinished();
    try std.testing.expectEqual(@as(u32, 0), large.shared.restored_blocks);
    try large.deliver_piece(false);
    try std.testing.expect(try large.shared.complete());
    const stored = try std.testing.allocator.alloc(u8, LargePiece.length_bytes);
    defer std.testing.allocator.free(stored);
    try std.testing.expectEqual(stored.len, try output.readPositionalAll(io, stored, 0));
    try std.testing.expectEqualSlices(u8, &large.content, stored);
}

test "v2 swarm smart ban: a corrupt block is traced after its bytes left memory" {
    const io = testing_io;
    const Traced = PieceOf(1024 * 1024);
    const pool = try std.testing.allocator.create(job_pool.Pool);
    defer std.testing.allocator.destroy(pool);
    pool.* = .{};
    defer pool.close(io);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const output = try temporary.dir.createFile(io, "traced", .{ .read = true });
    defer output.close(io);
    const traced = try std.testing.allocator.create(Traced);
    defer std.testing.allocator.destroy(traced);
    try traced.init(output, pool);
    defer traced.shared.close_verifying();
    try traced.deliver_piece(true);
    try std.testing.expect((try output.stat(io)).size != 0);
    try std.testing.expectEqual(@as(u8, 0), traced.verified[0]);
    const query = &traced.workspace.queries[0].?;
    try std.testing.expectEqual(@as(u32, Traced.block_count), query.block_count);
    for (query.leaves[0..Traced.block_count], 0..) |leaf, index| {
        const begin = index * wire.block_bytes_max;
        const end = @min(begin + wire.block_bytes_max, Traced.length_bytes);
        const honest = try merkle.root(traced.content[begin..end]);
        const matches = std.mem.eql(u8, &honest, &leaf);
        try std.testing.expectEqual(index != Traced.poisoned_index, matches);
    }
    try traced.deliver_piece(false);
    try std.testing.expect(try traced.shared.complete());
}

test "v2 swarm picker: deadlines precede stream urgency which precedes partial pieces" {
    var bench: Bench = undefined;
    try bench.init(.{ .piece_deadlines = &.{
        .{ .piece_index = 5, .deadline_ms = 10 },
        .{ .piece_index = 2, .deadline_ms = 0 },
    } });
    defer bench.deinit();
    var output: [4]block_picker.Block = undefined;
    const picked = try bench.pick(0, &output);
    const expected = [_]u32{ 2, 2, 5, 5 };
    for (picked, expected) |block, index| try std.testing.expectEqual(index, block.piece_index);
    var urgent: [3]u8 = .{ 0, 0x10, 0 };
    bench.shared.config.piece_deadlines = &.{};
    var partial: [1]block_picker.Block = undefined;
    const started = try bench.pick(1, &partial);
    bench.shared.config.required = &urgent;
    var next: [1]block_picker.Block = undefined;
    const ranked = try bench.pick(1, &next);
    try std.testing.expectEqual(@as(u32, 11), ranked[0].piece_index);
    try std.testing.expect(started[0].piece_index != 11);
}

test "v2 swarm streams: required pieces of an unselected file count as remaining work" {
    const required: [3]u8 = .{ 0, 0x10, 0 };
    var bench: Bench = undefined;
    try bench.init_priorities(.{ .required = &required }, @splat(0));
    defer bench.deinit();
    try std.testing.expectEqual(@as(u32, 1), bench.shared.remaining);
    try std.testing.expect(!try bench.shared.complete());
    var output: [8]block_picker.Block = undefined;
    const picked = try bench.pick(0, &output);
    try std.testing.expect(picked.len != 0);
    for (picked) |block| try std.testing.expectEqual(@as(u32, 11), block.piece_index);
}

test "v2 swarm picker: sequential mode ignores rarity and starts from the first missing piece" {
    for ([_]bool{ false, true }) |sequential| {
        var bench: Bench = undefined;
        try bench.init(.{ .sequential = sequential });
        defer bench.deinit();
        const all: [3]u8 = .{ 0xff, 0xff, 0xfe };
        try bench.shared.observe(0, .{ .bitfield = &all }, &all);
        try bench.shared.observe(1, .{ .bitfield = &.{ 0xf0, 0, 0 } }, &all);
        var output: [1]block_picker.Block = undefined;
        const picked = try bench.pick(0, &output);
        const expected: u32 = if (sequential) 0 else 4;
        try std.testing.expectEqual(expected, picked[0].piece_index);
    }
}

test "v2 swarm picker: strict endgame adds at most one duplicate request per late block" {
    var bench: Bench = undefined;
    try bench.init(.{});
    defer bench.deinit();
    @memset(&bench.priorities, 0);
    bench.priorities[0] = block_picker.priority_default;
    bench.shared.remaining = 1;
    var first: [4]block_picker.Block = undefined;
    try std.testing.expectEqual(@as(usize, 2), (try bench.pick(0, &first)).len);
    var duplicate: [4]block_picker.Block = undefined;
    const rescue: v2_swarm.PickLimits = .{ .reach = .{ .rate_bytes_s = 4 * 1024 * 1024 } };
    try std.testing.expectEqual(@as(usize, 0), (try bench.pick(1, &duplicate)).len);
    try std.testing.expectEqual(
        @as(usize, 0),
        (try bench.pick_within(1, &duplicate, rescue)).len,
    );
    bench.shared.arrivals.received(0, .{
        .now_ms = Io.Clock.awake.now(testing_io).toMilliseconds(),
        .blocks = 2,
        .rate_bytes_s = 1024,
    });
    try std.testing.expectEqual(
        @as(usize, 0),
        (try bench.pick_within(1, &duplicate, rescue)).len,
    );
    for (0..3) |worker| bench.shared.arrivals.dry_since_ms[worker].store(0, .monotonic);
    try std.testing.expectEqual(
        @as(usize, 2),
        (try bench.pick_within(1, &duplicate, rescue)).len,
    );
    for (duplicate[0..2]) |block| {
        try std.testing.expectEqual(@as(u64, 3), bench.workspace.picker.requesters(block));
    }
    var third: [4]block_picker.Block = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try bench.pick_within(2, &third, rescue)).len);
}

test "v2 swarm share mode: only rare profitable pieces are admitted as uploads repay them" {
    var bench: Bench = undefined;
    try bench.init(.{ .share_mode = .{ .ratio_target = 1 } });
    defer bench.deinit();
    const shared = &bench.shared;
    _ = try shared.choke_decision(0, .{ .interested = false, .remote_seed = true });
    _ = try shared.choke_decision(1, .{ .interested = true });
    const all: [3]u8 = .{ 0xff, 0xff, 0xfe };
    try shared.observe(0, .{ .bitfield = &all }, &all);
    var blocks: [8]block_picker.Block = undefined;
    const initial = try bench.pick(0, &blocks);
    try std.testing.expect(initial.len != 0);
    const first = initial[0].piece_index;
    for (initial) |block| try std.testing.expectEqual(first, block.piece_index);
    try std.testing.expectEqual(@as(u32, 1), admitted_count(&bench));
    shared.abort(0, initial);
    v2_swarm.mark(&bench.verified, first);
    var idle: [8]block_picker.Block = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try bench.pick(0, &idle)).len);
    try std.testing.expectEqual(@as(u32, 1), admitted_count(&bench));
    _ = try shared.choke_decision(1, .{ .interested = true, .uploaded_bytes = piece_bytes });
    var next: [8]block_picker.Block = undefined;
    const repaid = try bench.pick(0, &next);
    try std.testing.expect(repaid.len != 0);
    try std.testing.expect(repaid[0].piece_index != first);
    try std.testing.expectEqual(@as(u32, 2), admitted_count(&bench));
}

fn admitted_count(bench: *Bench) u32 {
    var admitted: u32 = 0;
    for (bench.workspace.share_allowed[0..3]) |byte| admitted += @popCount(byte);
    return admitted;
}

test "v2 swarm share mode: a zero ratio target is rejected before any peer work" {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(false);
    const options: download.Options = .{
        .address = .{ .ip4 = .loopback(1) },
        .output_path = "unused",
        .share_mode = .{ .ratio_target = 0 },
    };
    const workspace = try std.testing.allocator.create(download.Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(
        error.InvalidShareTarget,
        download.fetch(testing_io, fixture.torrent, options, workspace),
    );
}

test "v2 swarm upload mode: no blocks are picked until upload mode is cleared" {
    var flag: std.atomic.Value(bool) = .init(true);
    var bench: Bench = undefined;
    try bench.init(.{ .upload_mode = &flag });
    defer bench.deinit();
    var blocks: [4]block_picker.Block = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try bench.pick(0, &blocks)).len);
    try std.testing.expect(bench.shared.upload_mode());
    flag.store(false, .release);
    try std.testing.expect((try bench.pick(0, &blocks)).len != 0);
}

test "v2 swarm duplicates: the closed address waits for the connection that stays" {
    for ([_]v2_swarm.Direction{ .outgoing, .incoming }, 0..) |second, kept| {
        var bench: Bench = undefined;
        try bench.init(.{ .local_peer_id = @splat(1) });
        defer bench.deinit();
        const remote: [20]u8 = @splat(2);
        try std.testing.expect(try bench.shared.identified(0, remote, .outgoing));
        try std.testing.expectEqual(kept == 1, try bench.shared.identified(1, remote, second));
        const dropped: u8 = @intCast(1 - kept);
        bench.shared.release_worker(dropped);
        bench.pool.finish(dropped);
        try std.testing.expect(!bench.pool.requeue_due(100_000));
        bench.shared.release_worker(@intCast(kept));
        bench.pool.finish(@intCast(kept));
        try std.testing.expect(bench.pool.requeue_due(100_000));
        const waiting = bench.pool.records[dropped];
        try std.testing.expectEqual(candidates_module.Status.queued, waiting.status);
    }
}

test "v2 swarm duplicates: the connection opened by the greater peer id survives" {
    var bench: Bench = undefined;
    try bench.init(.{ .local_peer_id = @splat(1) });
    defer bench.deinit();
    const remote: [20]u8 = @splat(2);
    try std.testing.expect(try bench.shared.identified(0, remote, .outgoing));
    try std.testing.expect(try bench.shared.identified(1, remote, .incoming));
    try std.testing.expect(bench.shared.evicted(0) and !bench.shared.evicted(1));
    bench.shared.release_worker(0);
    try bench.shared.connect_worker(0, 0);
    try std.testing.expect(!try bench.shared.identified(0, remote, .incoming));
    try std.testing.expectEqual(@as(u64, 2), bench.shared.duplicates_closed);
    const other: [20]u8 = @splat(3);
    try std.testing.expect(try bench.shared.identified(0, other, .outgoing));
}

const InboundRoute = struct {
    io: Io,
    server: Io.net.Server,
    layout: wire.Layout,
    queue: incoming_tcp.Queue = .{},
    ticket: incoming_routes.Ticket = .{ .index = 0, .generation = 1, .handle = 1 },
    routed: u32 = 0,

    fn run(self: *InboundRoute, count: u32) anyerror!void {
        for (0..count) |_| {
            const stream = try connect.accept(self.io, &self.server, timeout_ms(8000));
            var prefix: [handshake.prefix_bytes_len]u8 = undefined;
            var frame: [64]u8 = undefined;
            const channel: tcp.Channel = .{
                .network = .{ .io = self.io, .stream = stream, .timeout = timeout_ms(8000) },
                .frame = &frame,
                .layout = self.layout,
            };
            channel.read_all(&prefix) catch |err| {
                stream.close(self.io);
                return err;
            };
            const accepted: incoming_tcp.Accepted = .{ .stream = stream, .prefix = prefix };
            self.queue.offer(self.io, self.ticket, accepted) catch |err| {
                stream.close(self.io);
                return err;
            };
            self.routed += 1;
        }
    }

    fn inbound(self: *InboundRoute) incoming_tcp.Inbound {
        return .{ .queue = &self.queue, .ticket = self.ticket };
    }
};

test "v2 swarm inbound: routed v2 and v1 hash peers that dial us complete a hybrid download" {
    const io = testing_io;
    var run = try Run.init(true);
    defer run.deinit();
    var route: InboundRoute = .{
        .io = io,
        .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}),
        .layout = try layout_module.layout_for_native(run.fixture.torrent),
    };
    defer route.server.deinit(io);
    try route.queue.activate(io, route.ticket);
    defer route.queue.retire(io, route.ticket);
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 2);
    for (swarm.seeds[0..2]) |*seed| {
        seed.dial = route.server.socket.address;
        seed.delay_ms = 1;
    }
    swarm.seeds[0].pieces_mask = .{ 0xff, 0x00, 0x00 };
    swarm.seeds[1].pieces_mask = .{ 0x00, 0xff, 0xfe };
    swarm.seeds[1].legacy = true;
    var router = try io.concurrent(InboundRoute.run, .{ &route, 2 });
    defer _ = router.cancel(io) catch {};
    try swarm.launch(io);
    run.live.keep_discovering = true;
    try run.fetch_with(.{ .inbound = route.inbound() });
    try run.expect_files();
    try std.testing.expectEqual(@as(u32, 2), route.routed);
    for (swarm.seeds[0..2]) |seed| try std.testing.expect(seed.blocks_served != 0);
    var incoming: u32 = 0;
    const pool = &run.scratch.candidates;
    for (pool.records[0..pool.len]) |record| {
        try std.testing.expect(record.status != .banned);
        incoming += @intFromBool(record.incoming);
    }
    try std.testing.expectEqual(@as(u32, 2), incoming);
}

const BackgroundFetch = struct {
    run: *Run,
    patch: FetchPatch,
    done: Io.Event = .unset,

    fn fetch(self: *BackgroundFetch) anyerror!void {
        defer self.done.set(testing_io);
        return self.run.fetch_with(self.patch);
    }
};

const tracker_timeout_ms = 1000;

const Discovered = struct {
    peers_max: u8 = 4,
    known: ?usize = null,
    tracker: ?[]const u8 = null,
    inbound: ?incoming_tcp.Inbound = null,
};

fn fetch_discovered(run: *Run, swarm: *const Swarm, settings: Discovered) anyerror!void {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(discovery.Workspace);
    defer std.testing.allocator.destroy(workspace);
    const known = settings.known orelse swarm.count;
    for (0..known) |index| workspace.peers[index] = swarm.address(index);
    run.live.bind_inboxes(&run.live_inboxes);
    var catalog: tiers.Catalog = .{};
    if (settings.tracker) |url| _ = try catalog.append_new_fitting(url, 0);
    var source = try discovery.Source.init_catalog(catalog, workspace, &.{});
    source.peers_len = known;
    source.peer_inbox = &run.live.peers;
    source.wait_for_peers = true;
    var work: discovery_work.Work = .{
        .source = &source,
        .tracker_mask = 0,
        .replay_required = false,
        .context = .{
            .info_hash = run.fixture.torrent.info_hash[0..20].*,
            .peer_id = @splat(0x71),
            .key = 3,
            .deadline_ms = now_ms(io) + 15000,
            .operation_timeout_ms = tracker_timeout_ms,
        },
    };
    defer work.stop(io);
    try run.fetch_with(.{
        .peers_max = settings.peers_max,
        .work = &work,
        .inbound = settings.inbound,
    });
}

test "v2 swarm redial: a peer that gave data then left is dialed one second later" {
    const io = testing_io;
    var run = try Run.init(false);
    defer run.deinit();
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 1);
    const seed = &swarm.seeds[0];
    seed.outage = .{ .refusals = 2, .blocks_before = 4 };
    try swarm.launch(io);
    try fetch_discovered(&run, &swarm, .{});
    try run.expect_files();
    const outage = seed.outage.?;
    const absent_ms = outage.returned_ms.? - outage.dropped_ms.?;
    try std.testing.expect(absent_ms >= 950);
    try std.testing.expect(absent_ms < 3000);
    try std.testing.expectEqual(@as(u32, 2), seed.connections);
}

test "v2 swarm redial: a returning peer respects the limit and keeps healthy peers" {
    const io = testing_io;
    for ([_]usize{ 2, 3 }) |known| {
        var run = try Run.init(false);
        defer run.deinit();
        var swarm: Swarm = .{};
        defer swarm.deinit(io);
        var presence: Presence = .{ .expected = 0 };
        try swarm.start(io, run.fixture, known);
        for (swarm.seeds[0..known]) |*seed| {
            seed.delay_ms = 100;
            seed.presence = &presence;
        }
        swarm.seeds[0].outage = .{ .blocks_before = 4 };
        try swarm.launch(io);
        try fetch_discovered(&run, &swarm, .{ .peers_max = 2 });
        try run.expect_files();
        try std.testing.expectEqual(@as(u32, 2), presence.peak.load(.acquire));
        for (swarm.seeds[1..known]) |seed|
            try std.testing.expectEqual(@as(u32, 1), seed.connections);
        if (known == 2) try std.testing.expectEqual(@as(u32, 2), swarm.seeds[0].connections);
    }
}

test "v2 swarm dialing: the connect boost caps the dials of a session at speed zero" {
    const io = testing_io;
    var control: dial_control.Control = .{};
    control.configure(io, .{ .attempts_per_s = 0 });
    var run = try Run.init(false);
    defer run.deinit();
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 3);
    for (swarm.seeds[0..3]) |*seed| seed.delay_ms = 100;
    try swarm.launch(io);
    run.live.bind_inboxes(&run.live_inboxes);
    for (1..3) |index| try run.live.peers.push(io, swarm.address(index));
    try run.fetch_with(.{
        .address = swarm.address(0),
        .peers_max = 3,
        .dialing = .{ .control = &control, .connect_boost = 2 },
    });
    try run.expect_files();
    var connections: u32 = 0;
    for (swarm.seeds[0..3]) |seed| connections += seed.connections;
    try std.testing.expectEqual(@as(u32, 2), connections);
}

test "v2 swarm dialing: a peer that calls us completes a session at speed zero" {
    const io = testing_io;
    var control: dial_control.Control = .{};
    control.configure(io, .{ .attempts_per_s = 0 });
    var run = try Run.init(false);
    defer run.deinit();
    var route: InboundRoute = .{
        .io = io,
        .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}),
        .layout = try layout_module.layout_for_native(run.fixture.torrent),
    };
    defer route.server.deinit(io);
    try route.queue.activate(io, route.ticket);
    defer route.queue.retire(io, route.ticket);
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 2);
    swarm.seeds[0].dial = route.server.socket.address;
    swarm.seeds[0].delay_ms = 1;
    var router = try io.concurrent(InboundRoute.run, .{ &route, 1 });
    defer _ = router.cancel(io) catch {};
    try swarm.launch(io);
    run.live.bind_inboxes(&run.live_inboxes);
    run.live.keep_discovering = true;
    try run.live.peers.push(io, swarm.address(1));
    try run.fetch_with(.{
        .inbound = route.inbound(),
        .dialing = .{ .control = &control, .connect_boost = 0 },
    });
    try run.expect_files();
    try std.testing.expect(swarm.seeds[0].blocks_served != 0);
    try std.testing.expectEqual(@as(u32, 0), swarm.seeds[1].connections);
}

test "v2 swarm inbound: a peer that announces its listen port does not stop the download" {
    const io = testing_io;
    var run = try Run.init(false);
    defer run.deinit();
    var route: InboundRoute = .{
        .io = io,
        .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}),
        .layout = try layout_module.layout_for_native(run.fixture.torrent),
    };
    defer route.server.deinit(io);
    try route.queue.activate(io, route.ticket);
    defer route.queue.retire(io, route.ticket);
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 1);
    swarm.seeds[0].dial = route.server.socket.address;
    swarm.seeds[0].listen_port = 6882;
    var router = try io.concurrent(InboundRoute.run, .{ &route, 1 });
    defer _ = router.cancel(io) catch {};
    try swarm.launch(io);
    run.live.keep_discovering = true;
    var nodes: [v2_pex.nodes_min]bencode.Node = undefined;
    var background: BackgroundFetch = .{
        .run = &run,
        .patch = .{ .inbound = route.inbound(), .pex_nodes = &nodes },
    };
    var fetching = try io.concurrent(BackgroundFetch.fetch, .{&background});
    background.done.waitTimeout(io, timeout_ms(10000)) catch |err| {
        _ = fetching.cancel(io) catch {};
        return err;
    };
    try fetching.await(io);
    try run.expect_files();
    const record = run.scratch.candidates.records[0];
    try std.testing.expectEqual(@as(u16, 6882), record.address.getPort());
    try std.testing.expect(!record.incoming);
}

test "v2 swarm inbound: a peer that calls us does not wait for a silent tracker" {
    const io = testing_io;
    const silent = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{ .mode = .dgram });
    defer silent.close(io);
    var url: [64]u8 = undefined;
    const tracker = try std.fmt.bufPrint(&url, "udp://127.0.0.1:{d}", .{silent.address.getPort()});
    var run = try Run.init(false);
    defer run.deinit();
    var route: InboundRoute = .{
        .io = io,
        .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}),
        .layout = try layout_module.layout_for_native(run.fixture.torrent),
    };
    defer route.server.deinit(io);
    try route.queue.activate(io, route.ticket);
    defer route.queue.retire(io, route.ticket);
    var router = try io.concurrent(InboundRoute.run, .{ &route, 1 });
    defer _ = router.cancel(io) catch {};
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 2);
    swarm.seeds[0].delay_ms = 100;
    swarm.seeds[1].dial = route.server.socket.address;
    swarm.tasks[0] = try io.concurrent(Seed.run, .{&swarm.seeds[0]});
    const settings: Discovered = .{ .known = 1, .tracker = tracker, .inbound = route.inbound() };
    var future = try io.concurrent(fetch_discovered, .{ &run, &swarm, settings });
    defer _ = future.cancel(io) catch {};
    var packet: [512]u8 = undefined;
    for (0..2) |_| _ = try silent.receiveTimeout(io, &packet, timeout_ms(5000));
    try swarm.seeds[0].greeted.waitTimeout(io, timeout_ms(5000));
    const called_ms = now_ms(io);
    swarm.tasks[1] = try io.concurrent(Seed.run, .{&swarm.seeds[1]});
    try swarm.seeds[1].greeted.waitTimeout(io, timeout_ms(10000));
    const waited_ms = now_ms(io) - called_ms;
    try future.await(io);
    try run.expect_files();
    try std.testing.expect(waited_ms < tracker_timeout_ms / 2);
}

test "v2 swarm classes: a zero TCP download class stalls requests until it is lifted" {
    const io = testing_io;
    var registry: peer_classes.Registry = .{};
    _ = try registry.set(io, .tcp, .{ .download_limit_bytes_s = 0 });
    var limiter = class_rates.Limiter.init(&registry);
    var run = try Run.init(false);
    defer run.deinit();
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 1);
    try swarm.launch(io);
    var background: BackgroundFetch = .{ .run = &run, .patch = .{
        .address = swarm.address(0),
        .peers_max = 1,
        .class_limiter = &limiter,
    } };
    var future = try io.concurrent(BackgroundFetch.fetch, .{&background});
    defer _ = future.cancel(io) catch {};
    try io.sleep(.fromMilliseconds(400), .awake);
    try std.testing.expect(swarm.seeds[0].accepted);
    try std.testing.expectEqual(@as(u32, 0), swarm.seeds[0].blocks_served);
    _ = try registry.set(io, .tcp, .{ .download_limit_bytes_s = -1 });
    try future.await(io);
    try run.expect_files();
    try std.testing.expect(swarm.seeds[0].blocks_served >= piece_count);
}

const SwarmTracker = struct {
    socket: Io.net.Socket,
    v2_hash: [20]u8,
    v1_hash: [20]u8,
    v2_peer: Io.net.IpAddress,
    v1_peer: Io.net.IpAddress,
    v2_announces: std.atomic.Value(u32) = .init(0),
    v1_announces: std.atomic.Value(u32) = .init(0),
    stopped: std.atomic.Value(bool) = .init(false),

    fn serve(self: *SwarmTracker, io: Io) !void {
        var bytes: [512]u8 = undefined;
        while (!self.stopped.load(.acquire)) {
            const request = self.socket.receiveTimeout(io, &bytes, timeout_ms(100)) catch |err| {
                if (err == error.Timeout) continue;
                return err;
            };
            if (request.data.len == 16) {
                var response: [16]u8 = @splat(0);
                @memcpy(response[4..8], request.data[12..16]);
                std.mem.writeInt(u64, response[8..16], 77, .big);
                try self.socket.send(io, &request.from, &response);
                continue;
            }
            if (request.data.len < 98) return error.TestUnexpectedPacket;
            try self.answer(io, request.from, request.data);
        }
    }

    fn answer(self: *SwarmTracker, io: Io, from: Io.net.IpAddress, data: []const u8) !void {
        const hash = data[16..36];
        const v2 = std.mem.eql(u8, hash, &self.v2_hash);
        if (!v2 and !std.mem.eql(u8, hash, &self.v1_hash)) return error.TestUnexpectedHash;
        const counter = if (v2) &self.v2_announces else &self.v1_announces;
        _ = counter.fetchAdd(1, .acq_rel);
        const peer = if (v2) self.v2_peer else self.v1_peer;
        var response: [26]u8 = @splat(0);
        std.mem.writeInt(u32, response[0..4], 1, .big);
        @memcpy(response[4..8], data[12..16]);
        std.mem.writeInt(u32, response[8..12], 1800, .big);
        std.mem.writeInt(u32, response[16..20], 1, .big);
        @memcpy(response[20..24], &peer.ip4.bytes);
        std.mem.writeInt(u16, response[24..26], peer.getPort(), .big);
        try self.socket.send(io, &from, &response);
    }
};

fn hybrid_uri(output: []u8, torrent: torrent_module.Torrent, port: u16) ![]const u8 {
    return std.fmt.bufPrint(
        output,
        "magnet:?xt=urn:btmh:1220{s}&xt=urn:btih:{s}&tr=udp://127.0.0.1:{d}",
        .{
            std.fmt.bytesToHex(&torrent.info_hash, .lower),
            std.fmt.bytesToHex(&torrent.hybrid.?.info_hash, .lower),
            port,
        },
    );
}

test "v2 swarm hybrid: separate v1 and v2 tracker announces each feed one download swarm" {
    const io = testing_io;
    const v2_magnet = @import("v2_magnet.zig");
    const magnet_module = @import("../torrent/magnet.zig");
    var run = try Run.init(true);
    defer run.deinit();
    var swarm: Swarm = .{};
    defer swarm.deinit(io);
    try swarm.start(io, run.fixture, 2);
    swarm.seeds[0].pieces_mask = .{ 0xff, 0x0f, 0x00 };
    swarm.seeds[1].pieces_mask = .{ 0x00, 0xf0, 0xfe };
    swarm.seeds[1].legacy = true;
    const torrent = run.fixture.torrent;
    const v1_hash = torrent.hybrid.?.info_hash;
    var tracker: SwarmTracker = .{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(
            io,
            .{ .mode = .dgram, .protocol = .udp },
        ),
        .v2_hash = torrent.info_hash[0..20].*,
        .v1_hash = v1_hash,
        .v2_peer = swarm.address(0),
        .v1_peer = swarm.address(1),
    };
    defer tracker.socket.close(io);
    var remote = try io.concurrent(SwarmTracker.serve, .{ &tracker, io });
    defer _ = remote.cancel(io) catch {};
    try swarm.launch(io);
    var uri_bytes: [256]u8 = undefined;
    const uri = try hybrid_uri(&uri_bytes, torrent, tracker.socket.address.getPort());
    var parameters: [8]magnet_module.Parameter = undefined;
    var decoded: [256]u8 = undefined;
    const magnet = try magnet_module.parse(uri, .{
        .parameters = &parameters,
        .decoded = &decoded,
    });
    const workspace = try std.testing.allocator.create(v2_magnet.Workspace);
    defer std.testing.allocator.destroy(workspace);
    defer run.live.close(io);
    run.live.bind_inboxes(&run.live_inboxes);
    var catalogue = torrent;
    var address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var cache: v2_magnet.Cache = .{ .resolved = true };
    var progress: @import("progress.zig").Progress = .{};
    var monitor: @import("seed_monitor.zig").Monitor = .{};
    var parent: [4096]u8 = undefined;
    const length = try run.temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    try v2_magnet.get(io, magnet, .{
        .info_hash = torrent.info_hash,
        .info_hash_v1 = v1_hash,
        .catalogue = &catalogue,
        .address = &address,
        .cache = &cache,
        .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..length]}),
        .timeout_ms = 15000,
        .source_timeout_ms = 2000,
        .progress = &progress,
        .live = &run.live,
        .network = &monitor,
        .tracker_entropy = @splat(9),
    }, workspace);
    tracker.stopped.store(true, .release);
    try remote.await(io);
    try run.expect_files();
    try std.testing.expect(tracker.v2_announces.load(.acquire) >= 1);
    try std.testing.expect(tracker.v1_announces.load(.acquire) >= 1);
    for (swarm.seeds[0..2]) |seed| try std.testing.expect(seed.blocks_served != 0);
}

const LiveFixture = struct {
    live: stream_module.Live,
    priorities: [piece_count]u8,
    availability: [piece_count]u8,
    queue: [v2_swarm.piece_slots_max]stream_module.piece_controls.QueueEntry,
    deadlines: [8]stream_module.piece_controls.Deadline,
    deadline_alerts: [8]bool,
    deadline_snapshot: [8]stream_module.piece_controls.Deadline,

    fn create() !*LiveFixture {
        const self = try std.testing.allocator.create(LiveFixture);
        @import("../io/in_place.zig").assign_defaults(stream_module.Live, &self.live);
        self.live.pieces.attach(.{
            .priorities = &self.priorities,
            .availability = &self.availability,
            .queue = &self.queue,
            .deadlines = &self.deadlines,
            .deadline_alerts = &self.deadline_alerts,
            .deadline_snapshot = &self.deadline_snapshot,
        });
        return self;
    }
};

fn pick_piece(bench: *Bench, worker: u8) !u32 {
    var output: [1]block_picker.Block = undefined;
    const picked = try bench.pick(worker, &output);
    if (picked.len == 0) return error.TestNothingPicked;
    return picked[0].piece_index;
}

test "v2 swarm live pieces: priority zero pieces are skipped and remaining excludes them" {
    const io = testing_io;
    const fixture = try LiveFixture.create();
    defer std.testing.allocator.destroy(fixture);
    var table: [piece_count]u8 = @splat(0);
    table[7] = 4;
    table[9] = 4;
    try fixture.live.pieces.set_priorities(io, &table);
    var bench: Bench = undefined;
    try bench.init(.{ .live = &fixture.live, .sequential = true });
    defer bench.deinit();
    try std.testing.expectEqual(@as(u32, 2), bench.shared.remaining);
    try std.testing.expectEqual(@as(u32, 7), try pick_piece(&bench, 0));
    try std.testing.expectEqual(@as(u32, 7), try pick_piece(&bench, 0));
    try std.testing.expectEqual(@as(u32, 9), try pick_piece(&bench, 0));
    try fixture.live.pieces.reset_priorities(io);
    try std.testing.expectEqual(@as(u32, 9), try pick_piece(&bench, 0));
    try std.testing.expectEqual(@as(u32, piece_count), bench.shared.remaining);
}

test "v2 swarm live pieces: a piece under verification is never reaped from its slot" {
    const io = testing_io;
    const fixture = try LiveFixture.create();
    defer std.testing.allocator.destroy(fixture);
    var bench: Bench = undefined;
    try bench.init(.{ .live = &fixture.live, .sequential = true });
    defer bench.deinit();
    var first: [1]block_picker.Block = undefined;
    const picked = try bench.pick(0, &first);
    try std.testing.expectEqual(@as(usize, 1), picked.len);
    const index = picked[0].piece_index;
    const picker = &bench.shared.workspace.picker;
    _ = try picker.mark_writing(0, picked[0]);
    _ = try picker.mark_finished(picked[0]);
    try std.testing.expect(picker.idle(index));
    const slot = picker.slot_index(index) orelse return error.TestSlotMissing;
    bench.shared.verifying[slot] = index;
    var table: [piece_count]u8 = @splat(4);
    table[index] = 0;
    try fixture.live.pieces.set_priorities(io, &table);
    var output: [1]block_picker.Block = undefined;
    _ = try bench.pick(1, &output);
    try std.testing.expectEqual(@as(?usize, slot), picker.slot_index(index));
    bench.shared.verifying[slot] = null;
    _ = try bench.pick(1, &output);
    try std.testing.expectEqual(@as(?usize, null), picker.slot_index(index));
}

test "v2 swarm live pieces: sequential and deadlines apply mid-download and progress publishes" {
    const io = testing_io;
    const fixture = try LiveFixture.create();
    defer std.testing.allocator.destroy(fixture);
    var bench: Bench = undefined;
    try bench.init(.{ .live = &fixture.live, .sequential = true });
    defer bench.deinit();
    const all: [3]u8 = .{ 0xff, 0xff, 0xfe };
    try bench.shared.observe(0, .{ .bitfield = &all }, &all);
    try bench.shared.observe(1, .{ .bitfield = &.{ 0xf0, 0, 0 } }, &all);
    var whole: [2]block_picker.Block = undefined;
    const rare = try bench.pick(0, &whole);
    try std.testing.expectEqual(@as(usize, 2), rare.len);
    for (rare) |block| try std.testing.expectEqual(@as(u32, 4), block.piece_index);
    fixture.live.pieces.set_sequential(true);
    try std.testing.expectEqual(@as(u32, 0), try pick_piece(&bench, 1));
    try fixture.live.pieces.set_deadline(io, .{ .piece_index = 15, .deadline_ms = 1 }, false);
    try std.testing.expectEqual(@as(u32, 15), try pick_piece(&bench, 1));
    bench.shared.publish_live();
    var counts: [piece_count]u8 = undefined;
    const published = (try fixture.live.pieces.copy_availability(io, &counts)).?;
    try std.testing.expectEqual(@as(u8, 2), published[0]);
    try std.testing.expectEqual(@as(u8, 1), published[4]);
    var queue: [v2_swarm.piece_slots_max]stream_module.piece_controls.QueueEntry = undefined;
    const entries = (try fixture.live.pieces.copy_queue(io, &queue)).?;
    try std.testing.expectEqual(@as(usize, 3), entries.len);
    for (entries) |entry| {
        const index = entry.piece_index;
        try std.testing.expect(index == 0 or index == 4 or index == 15);
        const requested = stream_module.piece_controls.BlockState.requested;
        try std.testing.expectEqual(requested, entry.states[0]);
    }
}

test "v2 swarm connections per IP: a second peer from one IP is refused unless allowed" {
    for ([_]bool{ true, false }) |allowed| {
        var bench: Bench = undefined;
        try bench.init(.{ .allow_multiple_connections_per_ip = allowed });
        defer bench.deinit();
        const host: [4]u8 = .{ 198, 51, 100, 4 };
        const first: Io.net.IpAddress = .{ .ip4 = .{ .bytes = host, .port = 6881 } };
        const second: Io.net.IpAddress = .{ .ip4 = .{ .bytes = host, .port = 6882 } };
        try std.testing.expect(try bench.shared.identified_at(0, @splat(1), .outgoing, first));
        const kept = try bench.shared.identified_at(1, @splat(2), .incoming, second);
        try std.testing.expectEqual(allowed, kept);
        bench.shared.release_worker(0);
        try std.testing.expect(try bench.shared.identified_at(1, @splat(2), .incoming, second));
    }
}

test "v2 swarm connections per IP: loopback peers are distinct local clients" {
    var bench: Bench = undefined;
    try bench.init(.{ .allow_multiple_connections_per_ip = false });
    defer bench.deinit();
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    const second: Io.net.IpAddress = .{ .ip4 = .loopback(6882) };
    try std.testing.expect(try bench.shared.identified_at(0, @splat(1), .outgoing, first));
    try std.testing.expect(try bench.shared.identified_at(1, @splat(2), .incoming, second));
    try std.testing.expect(!bench.shared.ip_busy(2, second));
}

test "v2 swarm resume: unfinished blocks load from storage and complete the piece" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "partial", .{ .read = true });
    defer file.close(io);
    const fixture = try LiveFixture.create();
    defer std.testing.allocator.destroy(fixture);
    try fixture.live.pieces.restore_unfinished(io, &.{
        .{ .piece = 3, .bitmask = "\x80" },
        .{ .piece = 5, .bitmask = "\xc0" },
        .{ .piece = 9, .bitmask = "\x40" },
    });
    var bench: Bench = undefined;
    try bench.init(.{ .live = &fixture.live });
    defer bench.deinit();
    try file.writePositionalAll(io, bench.fixture.content[0..file_a_bytes], 0);
    bench.shared.storage = .{ .single = file };
    try std.testing.expectEqual(@as(u8, 3), bench.shared.unfinished_len);
    try bench.shared.restore_unfinished();
    try std.testing.expectEqual(@as(u8, 0), bench.shared.unfinished_len);
    try std.testing.expectEqual(@as(u32, 2), bench.shared.restored_blocks);
    const picker = &bench.shared.workspace.picker;
    try std.testing.expect(picker.slot_index(5) == null);
    const finished = block_picker.BlockState.finished;
    const restored_3 = picker.block_state(.{ .piece_index = 3, .block_index = 0 });
    const restored_9 = picker.block_state(.{ .piece_index = 9, .block_index = 1 });
    try std.testing.expectEqual(finished, restored_3);
    try std.testing.expectEqual(finished, restored_9);
    bench.shared.publish_live();
    var queue: [v2_swarm.piece_slots_max]stream_module.piece_controls.QueueEntry = undefined;
    const entries = (try fixture.live.pieces.copy_queue(io, &queue)).?;
    try std.testing.expectEqual(@as(usize, 2), entries.len);
    for (entries) |*entry| {
        var mask: [1]u8 = undefined;
        const exported = try stream_module.piece_controls.unfinished_bitmask(entry, &mask);
        const expected: []const u8 = if (entry.piece_index == 3) "\x80" else "\x40";
        try std.testing.expectEqualSlices(u8, expected, exported);
    }
    var output: [2]block_picker.Block = undefined;
    const picked = try bench.pick(0, &output);
    try std.testing.expectEqual(@as(usize, 2), picked.len);
    for (picked) |block| {
        const expected_block: u32 = if (block.piece_index == 3) 1 else 0;
        try std.testing.expect(block.piece_index == 3 or block.piece_index == 9);
        try std.testing.expectEqual(expected_block, block.block_index);
        try std.testing.expectEqual(v2_swarm.Received.verified, try bench.deliver(0, block, false));
    }
    try std.testing.expect(v2_swarm.has(&bench.verified, 3));
    try std.testing.expect(v2_swarm.has(&bench.verified, 9));
}
