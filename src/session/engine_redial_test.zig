const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const engine_module = @import("engine.zig");
const network_settings = @import("network_settings.zig");
const alerts = @import("alerts.zig");
const dht_fixture = @import("../dht/node_fixture.zig");
const dht_node = @import("../dht/node.zig");
const IgnoringPeer = @import("testing/ignoring_peer.zig").Peer;
const Io = std.Io;
const Engine = engine_module.Engine;

const poll_ms = 20;
const polls_max = 1500;
const announce_interval_s = 1800;

const PeerTracker = struct {
    socket: Io.net.Socket,
    peer: Io.net.IpAddress,
    announces: std.atomic.Value(u32) = .init(0),

    fn open(io: Io, peer: Io.net.IpAddress) !PeerTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{
            .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .peer = peer,
        };
    }

    fn serve(self: *PeerTracker, io: Io) !void {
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
                _ = self.announces.fetchAdd(1, .acq_rel);
                std.mem.writeInt(u32, reply[0..4], 1, .big);
                std.mem.writeInt(u32, reply[8..12], announce_interval_s, .big);
                reply[20..24].* = self.peer.ip4.bytes;
                std.mem.writeInt(u16, reply[24..26], self.peer.getPort(), .big);
            }
            const length: usize = if (connecting) 16 else reply.len;
            try self.socket.send(io, &message.from, reply[0..length]);
        }
    }
};

const Fixture = struct {
    engine: *Engine,
    directory: std.testing.TmpDir,
    peer: IgnoringPeer = .{},
    torrent: [512]u8 = undefined,
    torrent_len: usize = 0,
    info_hash: [32]u8 = undefined,
    root: [engine_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,

    fn init(self: *Fixture) !void {
        self.* = .{ .engine = undefined, .directory = std.testing.tmpDir(.{}) };
        errdefer self.directory.cleanup();
        try self.encode();
        self.root_len = try self.directory.dir.realPath(testing_io, &self.root);
        try self.peer.open(testing_io);
        errdefer self.peer.close(testing_io);
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init();
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.peer.close(testing_io);
        self.directory.cleanup();
    }

    fn encode(self: *Fixture) !void {
        var root: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash("abc", &root, .{});
        var info_bytes: [256]u8 = undefined;
        const info = try std.fmt.bufPrint(
            &info_bytes,
            "d9:file treed1:ad0:d6:lengthi3e11:pieces root32:{s}eee" ++
                "12:meta versioni2e4:name1:t12:piece lengthi16384ee",
            .{&root},
        );
        std.crypto.hash.sha2.Sha256.hash(info, &self.info_hash, .{});
        const torrent = try std.fmt.bufPrint(
            &self.torrent,
            "d4:info{s}12:piece layersdee",
            .{info},
        );
        self.torrent_len = torrent.len;
    }

    fn start(self: *Fixture, tracker: ?Io.net.IpAddress) !u32 {
        var uri: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&uri);
        try writer.print("magnet:?xt=urn:btmh:1220{s}", .{
            std.fmt.bytesToHex(self.info_hash, .lower),
        });
        if (tracker) |address| try writer.print("&tr=udp://127.0.0.1:{d}", .{address.getPort()});
        var path: [engine_module.path_bytes_max]u8 = undefined;
        return self.engine.start(.{
            .magnet = writer.buffered(),
            .torrent = self.torrent[0..self.torrent_len],
            .output_path = try std.fmt.bufPrint(&path, "{s}/output", .{
                self.root[0..self.root_len],
            }),
            .transport = .utp,
            .keep_discovering = true,
            .timeout_ms = 60_000,
        });
    }

    fn finish(self: *Fixture, handle: u32) !void {
        const io = testing_io;
        try self.directory.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
        self.peer.close(io);
        _ = try self.engine.start_seed(.{
            .torrent = self.torrent[0..self.torrent_len],
            .source_path = self.root[0..self.root_len],
            .transport = .utp,
            .address = self.peer.address,
            .announce_trackers = false,
        });
        for (0..polls_max) |_| {
            const snapshot = try self.engine.snapshot(handle);
            if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
            if (snapshot.state == .complete) return;
            try io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn expect_peer_listed(self: *Fixture, handle: u32) !void {
        var output: [64]alerts.Alert = undefined;
        while (true) {
            const popped = try self.engine.pop_alerts(&output);
            for (popped.alerts) |alert| {
                if (alert.handle == handle and alert.kind == .peer_connect) return;
            }
            if (popped.pending == 0) return error.PeerNeverListed;
        }
    }
};

test "engine redial: a v2 peer lost between two distant announces is dialed again" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var tracker = try PeerTracker.open(io, fixture.peer.address);
    defer tracker.socket.close(io);
    var serving = try io.concurrent(PeerTracker.serve, .{ &tracker, io });
    defer _ = serving.cancel(io) catch {};
    const handle = try fixture.start(tracker.socket.address);
    try fixture.peer.ignore(io, 3);
    try std.testing.expectEqual(@as(u32, 1), tracker.announces.load(.acquire));
    try fixture.finish(handle);
}

test "engine redial: a v2 peer found once in the DHT is dialed again without a lookup" {
    const io = testing_io;
    var network: dht_fixture.Network(10) = undefined;
    try network.init(null);
    defer network.deinit();
    try network.wait_routes(3);
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const announcer = network.nodes[5];
    const published = try announcer.add_torrent(network.io(), .{
        .info_hash = fixture.info_hash[0..20].*,
        .port = fixture.peer.address.getPort(),
    });
    for (0..polls_max) |_| {
        if ((try announcer.torrent_stats(network.io(), published)).announces_acknowledged >= 1) break;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.DhtAnnounceTimeout;
    var host: [64]u8 = undefined;
    const router: [1]dht_node.Router = .{.{
        .host = try network_settings.host_text(network.addresses[0], &host),
        .port = network.addresses[0].getPort(),
    }};
    _ = try fixture.engine.dht_start(.{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .routers = &router,
        .settings = dht_fixture.permissive,
    });
    const handle = try fixture.start(null);
    try fixture.peer.ignore(io, 1);
    _ = try fixture.engine.dht_stop();
    try fixture.peer.ignore(io, 2);
    try fixture.finish(handle);
}

test "engine redial: a v2 peer added by hand is dialed again when it stays silent" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var settings = fixture.engine.network;
    settings.alert_mask = alerts.mask_all;
    try fixture.engine.apply_settings(settings);
    const handle = try fixture.start(null);
    _ = try fixture.engine.connect_peer(handle, fixture.peer.address);
    try fixture.peer.ignore(io, 3);
    try fixture.finish(handle);
    try fixture.expect_peer_listed(handle);
}

test "engine redial: a v2 magnet dials nobody until connection_speed allows it" {
    const io = testing_io;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var settings = fixture.engine.network;
    settings.dialing.connection_speed = 0;
    settings.dialing.torrent_connect_boost = 0;
    try fixture.engine.apply_settings(settings);
    var tracker = try PeerTracker.open(io, fixture.peer.address);
    defer tracker.socket.close(io);
    var serving = try io.concurrent(PeerTracker.serve, .{ &tracker, io });
    defer _ = serving.cancel(io) catch {};
    const handle = try fixture.start(tracker.socket.address);
    for (0..polls_max) |_| {
        if (tracker.announces.load(.acquire) != 0) break;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.Timeout;
    try fixture.peer.expect_silence(io, 500);
    settings.dialing.connection_speed = 30;
    try fixture.engine.apply_settings(settings);
    try fixture.peer.ignore(io, 1);
    try fixture.finish(handle);
}
