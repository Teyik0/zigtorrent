const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const in_place = @import("../io/in_place.zig");
const swarm = @import("swarm.zig");
const tcp = @import("../net/tcp.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const wire = @import("../peer/message.zig");
const bencode = @import("../bencode.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const incoming_listener = @import("incoming_listener.zig");
const download_peers = @import("download_peers.zig");
const resume_controls = @import("resume_controls.zig");

const piece_count = 16;
const piece_bytes_len = wire.block_bytes_max;
const data_bytes_len = piece_count * piece_bytes_len;
const local_peer_id: [20]u8 = @splat(5);
const remote_timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(10) } };

const Share = enum { all, even, odd };

const Gate = struct {
    arrived: std.atomic.Value(u32) = .init(0),
    expected: u32,

    fn arrive_and_wait(self: *Gate, io: Io) !void {
        _ = self.arrived.fetchAdd(1, .acq_rel);
        for (0..10000) |_| {
            if (self.arrived.load(.acquire) >= self.expected) return;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.TestGateTimeout;
    }
};

const Remote = struct {
    info_hash: [20]u8,
    peer_id: [20]u8,
    data: []const u8,
    share: Share = .all,
    corrupt: bool = false,
    gate: ?*Gate = null,
    settle_ms: u32 = 0,
    served_blocks: u32 = 0,
    refused: bool = false,
    second_refused: ?bool = null,

    fn dial(self: *Remote, io: Io, target: Io.net.IpAddress) anyerror!void {
        const socket = try tcp_deadline.connect(io, target, remote_timeout);
        defer socket.close(io);
        var frame: [wire.block_bytes_max + 13]u8 = undefined;
        try self.session(io, socket, &frame);
    }

    fn redial(self: *Remote, io: Io, target: Io.net.IpAddress, gate: *Gate) anyerror!void {
        defer _ = gate.arrived.fetchAdd(1, .acq_rel);
        try self.dial(io, target);
        const socket = try tcp_deadline.connect(io, target, remote_timeout);
        defer socket.close(io);
        var frame: [wire.block_bytes_max + 13]u8 = undefined;
        const channel = remote_channel(io, socket, &frame);
        self.second_refused = if (channel.exchange_handshake_features(self.handshake())) |_|
            false
        else |_|
            true;
    }

    fn listen(self: *Remote, io: Io, server: *Io.net.Server) anyerror!void {
        const socket = try server.accept(io);
        defer socket.close(io);
        var frame: [wire.block_bytes_max + 13]u8 = undefined;
        try self.session(io, socket, &frame);
    }

    fn session(self: *Remote, io: Io, socket: Io.net.Stream, frame: []u8) !void {
        var channel = remote_channel(io, socket, frame);
        const handshake_failed = if (channel.exchange_handshake_features(self.handshake())) |_|
            false
        else |_|
            true;
        self.refused = handshake_failed;
        if (self.gate) |gate| try gate.arrive_and_wait(io);
        if (handshake_failed) return;
        if (self.settle_ms != 0) try io.sleep(.fromMilliseconds(self.settle_ms), .awake);
        var bits: [piece_count / 8]u8 = @splat(0);
        for (0..piece_count) |piece| {
            if (self.owns(@intCast(piece))) bits[piece / 8] |= @as(u8, 0x80) >> @intCast(piece % 8);
        }
        channel.send(.{ .bitfield = &bits }) catch return;
        self.serve(&channel) catch return;
    }

    fn serve(self: *Remote, channel: *tcp.Channel) !void {
        var block: [wire.block_bytes_max]u8 = undefined;
        while (true) {
            const message = channel.receive() catch return;
            switch (message) {
                .interested => try channel.send(.unchoke),
                .request => |request| {
                    if (!self.owns(request.piece_index)) return error.TestUnexpectedRequest;
                    const offset = request.piece_index * piece_bytes_len + request.begin_bytes;
                    const bytes = block[0..request.length_bytes];
                    @memcpy(bytes, self.data[offset..][0..request.length_bytes]);
                    if (self.corrupt) bytes[0] ^= 0xff;
                    try channel.send(.{ .piece = .{
                        .piece_index = request.piece_index,
                        .begin_bytes = request.begin_bytes,
                        .block = bytes,
                    } });
                    self.served_blocks += 1;
                },
                else => {},
            }
        }
    }

    fn owns(self: *const Remote, piece: u32) bool {
        return switch (self.share) {
            .all => true,
            .even => piece % 2 == 0,
            .odd => piece % 2 == 1,
        };
    }

    fn handshake(self: *const Remote) @import("../peer/handshake.zig").Handshake {
        return .{ .info_hash = self.info_hash, .peer_id = self.peer_id };
    }
};

fn remote_channel(io: Io, socket: Io.net.Stream, frame: []u8) tcp.Channel {
    return .{
        .network = .{ .io = io, .stream = socket, .timeout = remote_timeout },
        .frame = frame,
        .layout = .{
            .piece_count = piece_count,
            .piece_length_bytes = piece_bytes_len,
            .last_piece_length_bytes = piece_bytes_len,
        },
    };
}

const Fixture = struct {
    data: []u8,
    nodes: [32]bencode.Node = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,
    info: [piece_count * 20 + 128]u8 = undefined,
    torrent: torrent_module.Torrent = undefined,
    workspace: *swarm.Workspace,
    listener: *incoming_listener.Listener,
    route: incoming_listener.Route = undefined,
    temporary: std.testing.TmpDir,
    file: Io.File = undefined,

    fn init(self: *Fixture) !void {
        const allocator = std.testing.allocator;
        const io = testing_io;
        self.* = .{
            .data = try allocator.alloc(u8, data_bytes_len),
            .workspace = try allocator.create(swarm.Workspace),
            .listener = try allocator.create(incoming_listener.Listener),
            .temporary = std.testing.tmpDir(.{}),
        };
        for (self.data, 0..) |*byte, index| byte.* = @truncate((index *% 151) ^ (index >> 7));
        in_place.assign_defaults(incoming_listener.Listener, self.listener);
        try self.parse();
        _ = try self.listener.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
        self.route = try self.listener.acquire(io, .{
            .handle = 1,
            .hashes = &.{self.torrent.info_hash},
        });
        self.file = try self.temporary.dir.createFile(io, "data", .{ .read = true });
    }

    fn deinit(self: *Fixture) void {
        const allocator = std.testing.allocator;
        const io = testing_io;
        self.file.close(io);
        self.temporary.cleanup();
        self.listener.stop(io);
        allocator.destroy(self.listener);
        allocator.destroy(self.workspace);
        allocator.free(self.data);
    }

    fn parse(self: *Fixture) !void {
        var hashes: [piece_count * 20]u8 = undefined;
        for (0..piece_count) |piece| {
            const bytes = self.data[piece * piece_bytes_len ..][0..piece_bytes_len];
            std.crypto.hash.Sha1.hash(bytes, hashes[piece * 20 ..][0..20], .{});
        }
        const info = try std.fmt.bufPrint(
            &self.info,
            "d6:lengthi{d}e4:name1:x12:piece lengthi{d}e6:pieces{d}:{s}e",
            .{ self.data.len, piece_bytes_len, hashes.len, &hashes },
        );
        self.torrent = try torrent_module.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }

    fn remote(self: *const Fixture, peer_id: u8) Remote {
        return .{
            .info_hash = self.torrent.info_hash,
            .peer_id = @splat(peer_id),
            .data = self.data,
        };
    }

    fn address(self: *const Fixture) Io.net.IpAddress {
        return self.route.address;
    }

    fn download(self: *Fixture, options: struct {
        peers: []const Io.net.IpAddress = &.{},
        peers_max: u8 = 4,
        peer_timeout_ms: u32 = 10000,
        peer_memory: ?download_peers.Arena = null,
        bans: ?*resume_controls.Bans = null,
    }) !void {
        const io = testing_io;
        try swarm.transfer(io, self.torrent, .{
            .storage = .{ .single = self.file },
            .peers = options.peers,
            .peers_max = options.peers_max,
            .peer_id = local_peer_id,
            .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 20000,
            .peer_timeout_ms = options.peer_timeout_ms,
            .peer_memory = options.peer_memory,
            .bans = options.bans,
            .inbound = .{
                .queue = self.route.queue,
                .ticket = self.route.ticket,
                .listen_port = self.route.address.getPort(),
            },
        }, self.workspace);
    }

    fn expect_written(self: *Fixture) !void {
        const written = try std.testing.allocator.alloc(u8, data_bytes_len);
        defer std.testing.allocator.free(written);
        const length = try self.file.readPositionalAll(testing_io, written, 0);
        try std.testing.expectEqual(@as(usize, data_bytes_len), length);
        try std.testing.expectEqualSlices(u8, self.data, written);
    }
};

test "swarm inbound: a downloader without candidates completes from a seed that dials in" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var seed = fixture.remote(9);
    var task = try io.concurrent(Remote.dial, .{ &seed, io, fixture.address() });
    defer task.cancel(io) catch {};
    try fixture.download(.{});
    try fixture.expect_written();
    try std.testing.expect(!seed.refused);
    try std.testing.expectEqual(@as(u32, piece_count), seed.served_blocks);
}

test "swarm inbound: inbound and outbound peers share one download symmetrically" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var outbound = fixture.remote(7);
    outbound.share = .even;
    var inbound = fixture.remote(8);
    inbound.share = .odd;
    var listening = try io.concurrent(Remote.listen, .{ &outbound, io, &server });
    defer listening.cancel(io) catch {};
    var dialing = try io.concurrent(Remote.dial, .{ &inbound, io, fixture.address() });
    defer dialing.cancel(io) catch {};
    try fixture.download(.{ .peers = &.{server.socket.address} });
    try fixture.expect_written();
    try std.testing.expectEqual(@as(u32, piece_count / 2), outbound.served_blocks);
    try std.testing.expectEqual(@as(u32, piece_count / 2), inbound.served_blocks);
}

fn duplicate_resolution(remote_id: u8) !void {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var gate: Gate = .{ .expected = 2 };
    var outbound = fixture.remote(remote_id);
    outbound.gate = &gate;
    outbound.settle_ms = 300;
    var inbound = outbound;
    var listening = try io.concurrent(Remote.listen, .{ &outbound, io, &server });
    defer listening.cancel(io) catch {};
    var dialing = try io.concurrent(Delayed.dial, .{ &inbound, &gate, io, fixture.address() });
    defer dialing.cancel(io) catch {};
    try fixture.download(.{ .peers = &.{server.socket.address} });
    try fixture.expect_written();
    const remote_initiates = remote_id > local_peer_id[0];
    const kept = if (remote_initiates) inbound else outbound;
    const dropped = if (remote_initiates) outbound else inbound;
    try std.testing.expectEqual(@as(u32, piece_count), kept.served_blocks);
    try std.testing.expectEqual(@as(u32, 0), dropped.served_blocks);
}

const Delayed = struct {
    fn dial(remote: *Remote, gate: *Gate, io: Io, target: Io.net.IpAddress) anyerror!void {
        try first_arrival(gate, io);
        try remote.dial(io, target);
    }

    fn redial(remote: *Remote, gate: *Gate, io: Io, target: Io.net.IpAddress) anyerror!void {
        try first_arrival(gate, io);
        try remote.redial(io, target, gate);
    }

    fn first_arrival(gate: *Gate, io: Io) !void {
        for (0..10000) |_| {
            if (gate.arrived.load(.acquire) >= 1) return;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.TestGateTimeout;
    }
};

test "swarm inbound: a greater remote peer id keeps its incoming duplicate" {
    try duplicate_resolution(9);
}

test "swarm inbound: a lower remote peer id keeps the local outgoing duplicate" {
    try duplicate_resolution(1);
}

test "swarm inbound: peers_max refuses an inbound peer beyond the occupied slots" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var gate: Gate = .{ .expected = 3 };
    var seeds: [3]Remote = undefined;
    for (&seeds, 0..) |*seed, index| {
        seed.* = fixture.remote(@intCast(10 + index));
        seed.gate = &gate;
    }
    var tasks: [3]Io.Future(anyerror!void) = undefined;
    var started: usize = 0;
    defer for (tasks[0..started]) |*task| task.cancel(io) catch {};
    for (&tasks, &seeds) |*task, *seed| {
        task.* = try io.concurrent(Remote.dial, .{ seed, io, fixture.address() });
        started += 1;
    }
    try fixture.download(.{ .peers_max = 2 });
    try fixture.expect_written();
    var refused: u32 = 0;
    var served: u32 = 0;
    for (seeds) |seed| {
        refused += @intFromBool(seed.refused);
        served += seed.served_blocks;
    }
    try std.testing.expectEqual(@as(u32, 1), refused);
    try std.testing.expect(served >= piece_count);
}

test "swarm inbound: smart ban bans a corrupt inbound peer and refuses its reconnection" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var gate: Gate = .{ .expected = 2 };
    var good = fixture.remote(11);
    good.gate = &gate;
    var bad = fixture.remote(12);
    bad.corrupt = true;
    var serving = try io.concurrent(Remote.dial, .{ &good, io, fixture.address() });
    defer serving.cancel(io) catch {};
    var corrupting = try io.concurrent(Delayed.redial, .{ &bad, &gate, io, fixture.address() });
    defer corrupting.cancel(io) catch {};
    try fixture.download(.{ .peers_max = 2 });
    try fixture.expect_written();
    try std.testing.expect(bad.served_blocks >= 1);
    try std.testing.expectEqual(@as(?bool, true), bad.second_refused);
    try std.testing.expectEqual(@as(u32, piece_count), good.served_blocks);
}

const Blackhole = struct {
    accepted: std.atomic.Value(bool) = .init(false),

    fn run(self: *Blackhole, io: Io, server: *Io.net.Server) anyerror!void {
        const socket = try server.accept(io);
        defer socket.close(io);
        self.accepted.store(true, .release);
        var byte: [1]u8 = undefined;
        var reader = socket.reader(io, &byte);
        _ = reader.interface.takeByte() catch {};
    }
};

const AfterBlackhole = struct {
    fn dial(remote: *Remote, hole: *Blackhole, io: Io, target: Io.net.IpAddress) anyerror!void {
        for (0..10000) |_| {
            if (hole.accepted.load(.acquire)) break;
            try io.sleep(.fromMilliseconds(1), .awake);
        } else return error.TestGateTimeout;
        try remote.dial(io, target);
    }
};

test "swarm inbound: a full swarm replaces a half-open outgoing attempt with an inbound seed" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var hole: Blackhole = .{};
    var holding = try io.concurrent(Blackhole.run, .{ &hole, io, &server });
    defer holding.cancel(io) catch {};
    var seed = fixture.remote(9);
    var dialing = try io.concurrent(AfterBlackhole.dial, .{ &seed, &hole, io, fixture.address() });
    defer dialing.cancel(io) catch {};
    try fixture.download(.{
        .peers = &.{server.socket.address},
        .peers_max = 1,
        .peer_timeout_ms = 1500,
    });
    try fixture.expect_written();
    try std.testing.expect(!seed.refused);
    try std.testing.expectEqual(@as(u32, piece_count), seed.served_blocks);
}

const EngineSetup = struct {
    const content_bytes_len = 3 * piece_bytes_len + 1000;
    content: [content_bytes_len]u8 = undefined,
    metainfo: [512]u8 = undefined,
    metainfo_len: usize = 0,
    envelope: [512]u8 = undefined,
    envelope_len: usize = 0,
    uri: [96]u8 = undefined,
    uri_len: usize = 0,
    nodes: [64]bencode.Node = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,

    fn encode(self: *EngineSetup) !void {
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index * 37 + 11);
        var info_bytes: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&info_bytes);
        try writer.print("d6:lengthi{d}e4:name7:inb.bin12:piece lengthi{d}e6:pieces{d}:", .{
            content_bytes_len, piece_bytes_len, 4 * 20,
        });
        var offset: usize = 0;
        while (offset < content_bytes_len) : (offset += piece_bytes_len) {
            var hash: [20]u8 = undefined;
            const end = @min(content_bytes_len, offset + piece_bytes_len);
            std.crypto.hash.Sha1.hash(self.content[offset..end], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("e");
        const info = writer.buffered();
        const torrent = try torrent_module.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
        const envelope = try @import("torrent_envelope.zig").encode(torrent, .{}, &self.envelope);
        self.envelope_len = envelope.len;
        self.metainfo_len = (try std.fmt.bufPrint(&self.metainfo, "d4:info{s}e", .{info})).len;
        self.uri_len = (try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(torrent.info_hash, .lower),
        })).len;
    }
};

const engine_module = @import("engine.zig");

fn open_engine() !*engine_module.Engine {
    const engine = try std.testing.allocator.create(engine_module.Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    return engine;
}

fn close_engine(engine: *engine_module.Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

fn wait_verified(engine: *engine_module.Engine, handle: u32, bytes: u64) !void {
    for (0..15000) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.progress.verified_bytes >= bytes) return;
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

fn wait_listening(engine: *engine_module.Engine, handle: u32) !void {
    for (0..5000) |_| {
        if ((try engine.snapshot(handle)).network.listening) return;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

fn engine_inbound(seed_transport: tcp.Transport) !void {
    const io = testing_io;
    const setup = try std.testing.allocator.create(EngineSetup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(EngineSetup, setup);
    try setup.encode();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = &setup.content });
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root);
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const leecher = try open_engine();
    defer close_engine(leecher);
    const listening = (try leecher.listen_tcp(.{ .ip4 = .loopback(0) })).address.?;
    const handle = try leecher.start(.{
        .magnet = setup.uri[0..setup.uri_len],
        .torrent = setup.envelope[0..setup.envelope_len],
        .output_path = try std.fmt.bufPrint(&output_path, "{s}/output", .{root[0..root_len]}),
        .keep_discovering = true,
        .dynamic_selection = true,
        .seed_after_download = .{},
        .timeout_ms = 30000,
    });
    const seeder = try open_engine();
    defer close_engine(seeder);
    const seed_handle = try seeder.start_seed(.{
        .torrent = setup.metainfo[0..setup.metainfo_len],
        .source_path = try std.fmt.bufPrint(&source_path, "{s}/source", .{root[0..root_len]}),
        .announce_trackers = false,
        .transport = seed_transport,
    });
    try wait_listening(leecher, handle);
    _ = try seeder.connect_peer(seed_handle, listening);
    try wait_verified(leecher, handle, EngineSetup.content_bytes_len);
    const output = try std.testing.allocator.alloc(u8, EngineSetup.content_bytes_len);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u8, &setup.content, try leecher.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = EngineSetup.content_bytes_len,
    }, output));
    try leecher.remove(handle);
    try seeder.remove(seed_handle);
}

test "swarm inbound engine: a downloader with no candidates completes from a dialing TCP seed" {
    try engine_inbound(.tcp);
}

test "swarm inbound engine: a uTP seed relayed by uTP ingress becomes a download peer" {
    try engine_inbound(.utp);
}

const scale_peers = 40;

const ScaleSwarm = struct {
    remotes: [scale_peers]Remote = undefined,
    servers: [scale_peers]Io.net.Server = undefined,
    addresses: [scale_peers]Io.net.IpAddress = undefined,
    tasks: [scale_peers]?Io.Future(anyerror!void) = @splat(null),
    opened: usize = 0,

    fn start(self: *ScaleSwarm, io: Io, fixture: *const Fixture, gate: *Gate) !void {
        for (0..scale_peers) |index| {
            self.servers[index] = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
            self.opened += 1;
            self.addresses[index] = self.servers[index].socket.address;
            self.remotes[index] = fixture.remote(@intCast(0x80 + index));
            self.remotes[index].gate = gate;
        }
        for (0..scale_peers) |index| {
            self.tasks[index] = try io.concurrent(
                Remote.listen,
                .{ &self.remotes[index], io, &self.servers[index] },
            );
        }
    }

    fn stop(self: *ScaleSwarm, io: Io) void {
        for (&self.tasks) |*slot| {
            if (slot.*) |*task| _ = task.cancel(io) catch {};
            slot.* = null;
        }
        for (self.servers[0..self.opened]) |*server| server.deinit(io);
    }

    fn served_blocks(self: *const ScaleSwarm) u32 {
        var total: u32 = 0;
        for (self.remotes) |remote| total += remote.served_blocks;
        return total;
    }
};

test "swarm scale: forty outgoing peers stay connected at once through a startup arena" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var arena = try download_peers.Arena.init(allocator, scale_peers);
    defer arena.deinit(allocator);
    var gate: Gate = .{ .expected = scale_peers };
    const swarm_peers = try allocator.create(ScaleSwarm);
    defer allocator.destroy(swarm_peers);
    swarm_peers.* = .{};
    try swarm_peers.start(io, &fixture, &gate);
    defer swarm_peers.stop(io);
    try std.testing.expectError(error.InvalidPeerLimit, fixture.download(.{
        .peers = &swarm_peers.addresses,
        .peers_max = scale_peers,
    }));
    try fixture.download(.{
        .peers = &swarm_peers.addresses,
        .peers_max = scale_peers,
        .peer_memory = arena,
    });
    try fixture.expect_written();
    try std.testing.expect(gate.arrived.load(.acquire) >= scale_peers);
    try std.testing.expect(swarm_peers.served_blocks() >= piece_count);
    for (swarm_peers.remotes) |remote| try std.testing.expect(!remote.refused);
}

test "swarm bans: tracker and incoming peers from a banned address are refused" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    _ = try bans.ban(io, .{ .ip4 = .loopback(1) });
    var banned_server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer banned_server.deinit(io);
    var good_server = try (Io.net.IpAddress{ .ip6 = .loopback(0) }).listen(io, .{});
    defer good_server.deinit(io);
    var gate: Gate = .{ .expected = 2 };
    var banned = fixture.remote(6);
    var good = fixture.remote(7);
    good.gate = &gate;
    var inbound = fixture.remote(8);
    inbound.gate = &gate;
    var banned_task = try io.concurrent(Remote.listen, .{ &banned, io, &banned_server });
    defer banned_task.cancel(io) catch {};
    var good_task = try io.concurrent(Remote.listen, .{ &good, io, &good_server });
    defer good_task.cancel(io) catch {};
    var inbound_task = try io.concurrent(Remote.dial, .{ &inbound, io, fixture.address() });
    defer inbound_task.cancel(io) catch {};
    try fixture.download(.{
        .peers = &.{ banned_server.socket.address, good_server.socket.address },
        .bans = &bans,
    });
    try fixture.expect_written();
    try std.testing.expectEqual(@as(u32, piece_count), good.served_blocks);
    try std.testing.expectEqual(@as(u32, 0), banned.served_blocks);
    try std.testing.expect(inbound.refused);
    try std.testing.expectEqual(@as(u32, 0), inbound.served_blocks);
    const record = fixture.workspace.candidates.records[0];
    try std.testing.expect(record.address.eql(&banned_server.socket.address));
    try std.testing.expect(record.status == .banned);
}
