const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const engine_module = @import("engine.zig");
const relay_origins = @import("relay_origins.zig");
const fixture = @import("../rtc_tracker_fixture.zig");
const Io = std.Io;
const Engine = engine_module.Engine;

const piece_bytes = 16384;
const content_bytes = 40000;

const Setup = struct {
    tracker: fixture.Tracker = undefined,
    content: [content_bytes]u8 = undefined,
    metainfo: [512]u8 = undefined,
    metainfo_len: usize = 0,
    envelope: [512]u8 = undefined,
    envelope_len: usize = 0,
    uri: [96]u8 = undefined,
    uri_len: usize = 0,
    url: [64]u8 = undefined,
    url_len: usize = 0,
    info_hash: [20]u8 = undefined,
    nodes: [64]@import("../bencode.zig").Node = undefined,
    files: [1]@import("../torrent/metainfo.zig").File = undefined,
    paths: [1]@import("../bencode.zig").Span = undefined,

    fn encode(self: *Setup) !void {
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index * 31 + 7);
        var info_bytes: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&info_bytes);
        try writer.print("d6:lengthi{d}e4:name7:rtc.bin12:piece lengthi{d}e6:pieces{d}:", .{
            content_bytes, piece_bytes, 3 * 20,
        });
        var offset: usize = 0;
        while (offset < content_bytes) : (offset += piece_bytes) {
            var hash: [20]u8 = undefined;
            const end = @min(content_bytes, offset + piece_bytes);
            std.crypto.hash.Sha1.hash(self.content[offset..end], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("e");
        const info = writer.buffered();
        const torrent = try @import("../torrent/metainfo.zig").parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
        self.info_hash = torrent.info_hash;
        const envelope = try @import("torrent_envelope.zig").encode(torrent, .{}, &self.envelope);
        self.envelope_len = envelope.len;
        self.metainfo_len = (try std.fmt.bufPrint(&self.metainfo, "d4:info{s}e", .{info})).len;
        self.uri_len = (try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(torrent.info_hash, .lower),
        })).len;
    }
};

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

fn wait_complete(engine: *Engine, handle: u32) !void {
    for (0..15000) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .complete) return;
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

const Observed = struct { download_rtc: bool = false, seed_rtc: bool = false };

fn observe_rtc(engine: *Engine, handle: u32, outgoing: bool) !bool {
    var peers: [8]engine_module.peer_stats.Info = undefined;
    for (try engine.peer_info(handle, &peers)) |*peer| {
        if (peer.connection != .rtc or peer.incoming() == outgoing) continue;
        if (peer.endpoint.getPort() == 0) continue;
        return true;
    }
    return false;
}

fn wait_complete_observed(
    leecher: *Engine,
    handle: u32,
    seeder: *Engine,
    seed_handle: u32,
) !Observed {
    var observed: Observed = .{};
    for (0..15000) |_| {
        observed.download_rtc = observed.download_rtc or try observe_rtc(leecher, handle, true);
        observed.seed_rtc = observed.seed_rtc or try observe_rtc(seeder, seed_handle, false);
        const snapshot = try leecher.snapshot(handle);
        if (snapshot.state == .complete) return observed;
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        try leecher.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

fn wait_relayed(engine: *Engine, bytes: u64) !engine_module.rtc_swarm.Snapshot {
    for (0..1000) |_| {
        const status = try engine.rtc_snapshot();
        if (status.bytes_inbound >= bytes) return status;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

test "engine RTC: configuration rejects hostile trackers and proxies before any slot" {
    const engine = try open_engine();
    defer close_engine(engine);
    try std.testing.expectError(error.RtcTrackerAddressRequired, engine.set_rtc_trackers(.{
        .trackers = &.{"wss://tracker.example/announce"},
    }));
    try std.testing.expectError(error.RtcBindAddressRequired, engine.set_rtc_trackers(.{
        .trackers = &.{"ws://127.0.0.1:9/announce"},
        .bind_address = .{ .ip4 = .unspecified(0) },
    }));
    const status = try engine.set_rtc_trackers(.{ .trackers = &.{"ws://127.0.0.1:9/announce"} });
    try std.testing.expectEqual(@as(u32, 1), status.trackers);
    try std.testing.expectEqual(@as(u32, 0), status.active_slots);
    _ = try engine.set_rtc_trackers(.{});
    try std.testing.expectEqual(@as(u32, 0), (try engine.rtc_snapshot()).trackers);
}

const NativeCase = struct {
    listen: ?Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    seed_address: Io.net.IpAddress = .{ .ip4 = .loopback(0) },
    keep_discovering: bool = true,
    prefer_downloaders: bool = false,
    offers_drop_first: u32 = 0,
};

test "engine RTC: native seed and native download transfer through WebRTC discovery" {
    try native_transfer(.{});
}

test "engine RTC: unspecified seed listener transfers to a non-discovering download" {
    try native_transfer(.{ .listen = .{ .ip4 = .unspecified(0) }, .keep_discovering = false });
}

test "engine RTC: a seed with its own listener bridges WebRTC peers without listen_tcp" {
    try native_transfer(.{ .listen = null, .seed_address = .{ .ip4 = .unspecified(0) } });
}

test "engine RTC: a listener bound to one interface address accepts WebRTC peers" {
    const interface = @import("testing/interface_address.zig");
    try native_transfer(.{ .listen = try interface.first_ip4(testing_io) });
}

test "engine RTC: a seed with its own listener on one interface address accepts WebRTC peers" {
    const interface = @import("testing/interface_address.zig");
    try native_transfer(.{ .listen = null, .seed_address = try interface.first_ip4(testing_io) });
}

test "engine RTC: a relay origin published after the bridge connects still labels the peer" {
    const io = testing_io;
    const setup = try std.testing.allocator.create(Setup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(@TypeOf(setup.*), setup);
    try setup.encode();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = &setup.content });
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root);
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    const seeder = try open_engine();
    defer close_engine(seeder);
    const seed_handle = try seeder.start_seed(.{
        .torrent = setup.metainfo[0..setup.metainfo_len],
        .source_path = try std.fmt.bufPrint(&source_path, "{s}/source", .{root[0..root_len]}),
        .address = .{ .ip4 = .loopback(0) },
        .announce_trackers = false,
    });
    const bridge = try bridge_seed(seeder, seed_handle);
    defer bridge.close(io);
    try seeder.runtime.io().sleep(.fromMilliseconds(100), .awake);
    const remote: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 192, 0, 2, 7 }, .port = 6881 } };
    const publisher: relay_origins.Publisher = .{ .table = &seeder.origins };
    const ticket = try publisher.publish(io, bridge, .{ .ip4 = .loopback(1) }, .{
        .address = remote,
        .transport = .rtc,
        .flags = .{ .encrypted = true },
    });
    defer relay_origins.retract(io, ticket);
    try send_handshake(bridge, setup.info_hash);
    for (0..2000) |_| {
        if (try observe_rtc(seeder, seed_handle, false)) break;
        try seeder.runtime.io().sleep(.fromMilliseconds(2), .awake);
    } else return error.Timeout;
    var peers: [8]engine_module.peer_stats.Info = undefined;
    const listed = try seeder.peer_info(seed_handle, &peers);
    try std.testing.expectEqual(@as(usize, 1), listed.len);
    try std.testing.expect(listed[0].endpoint.eql(&remote));
    try seeder.remove(seed_handle);
}

fn bridge_seed(seeder: *Engine, seed_handle: u32) !Io.net.Stream {
    for (0..5000) |_| {
        const snapshot = try seeder.snapshot(seed_handle);
        if (snapshot.network.listening) if (snapshot.network.bound_address) |address| {
            const timeout: Io.Timeout = .{ .duration = .{
                .clock = .awake,
                .raw = .fromMilliseconds(5000),
            } };
            return @import("../net/tcp_deadline.zig").connect(testing_io, address, timeout);
        };
        try seeder.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

fn send_handshake(stream: Io.net.Stream, info_hash: [20]u8) !void {
    var bytes: [68]u8 = undefined;
    bytes[0] = 19;
    @memcpy(bytes[1..20], "BitTorrent protocol");
    @memset(bytes[20..28], 0);
    @memcpy(bytes[28..48], &info_hash);
    @memcpy(bytes[48..68], "-ZT0000-relayorigin1");
    var buffer: [68]u8 = undefined;
    var writer = stream.writer(testing_io, &buffer);
    try writer.interface.writeAll(&bytes);
    try writer.interface.flush();
}

test "engine RTC: sibling sessions never receive each other's offers and converge repeatedly" {
    for (0..10) |_| try native_transfer(.{ .prefer_downloaders = true });
}

test "engine RTC: an unanswered offer is replaced within seconds" {
    const io = testing_io;
    const started = Io.Clock.awake.now(io).toMilliseconds();
    try native_transfer(.{ .prefer_downloaders = true, .offers_drop_first = 1 });
    const elapsed = Io.Clock.awake.now(io).toMilliseconds() - started;
    if (elapsed >= 15000) return error.RtcReofferTooSlow;
}

fn wait_rtc_slots(engine: *Engine, handle: u32, slots: u32) !void {
    for (0..5000) |_| {
        _ = try engine.snapshot(handle);
        if ((try engine.rtc_snapshot()).active_slots == slots) return;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

fn native_transfer(case: NativeCase) !void {
    const io = testing_io;
    const setup = try std.testing.allocator.create(Setup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(@TypeOf(setup.*), setup);
    try setup.encode();
    try setup.tracker.init(io);
    setup.tracker.prefer_downloaders = case.prefer_downloaders;
    setup.tracker.offers_drop_first = case.offers_drop_first;
    try setup.tracker.start();
    defer setup.tracker.stop();
    const url = try std.fmt.bufPrint(&setup.url, "ws://127.0.0.1:{d}/announce", .{
        setup.tracker.address().getPort(),
    });
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = &setup.content });
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root);
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const trackers = [_][]const u8{url};
    const seeder = try open_engine();
    defer close_engine(seeder);
    if (case.listen) |listen| _ = try seeder.listen_tcp(listen);
    _ = try seeder.set_rtc_trackers(.{ .trackers = &trackers });
    const seed_handle = try seeder.start_seed(.{
        .torrent = setup.metainfo[0..setup.metainfo_len],
        .source_path = try std.fmt.bufPrint(&source_path, "{s}/source", .{root[0..root_len]}),
        .address = case.seed_address,
        .announce_trackers = false,
    });
    try wait_rtc_slots(seeder, seed_handle, 2);
    try setup.tracker.wait_registered(1, 10000);
    const leecher = try open_engine();
    defer close_engine(leecher);
    _ = try leecher.set_rtc_trackers(.{ .trackers = &trackers });
    const handle = try leecher.start(.{
        .magnet = setup.uri[0..setup.uri_len],
        .torrent = setup.envelope[0..setup.envelope_len],
        .output_path = try std.fmt.bufPrint(&output_path, "{s}/output", .{root[0..root_len]}),
        .keep_discovering = case.keep_discovering,
        .timeout_ms = 30000,
    });
    var observed = try wait_complete_observed(leecher, handle, seeder, seed_handle);
    try std.testing.expect(observed.download_rtc);
    for (0..2000) |_| {
        if (observed.seed_rtc) break;
        observed.seed_rtc = try observe_rtc(seeder, seed_handle, false);
        try seeder.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expect(observed.seed_rtc);
    const output = try std.testing.allocator.alloc(u8, content_bytes);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u8, &setup.content, try leecher.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = content_bytes,
    }, output));
    const status = try wait_relayed(leecher, content_bytes);
    try std.testing.expect(status.sessions_connected >= 1);
    const counters = &setup.tracker.counters;
    try std.testing.expectEqual(@as(u32, 0), counters.downloader_offers.load(.acquire));
    const dropped = counters.offers_dropped.load(.acquire);
    try std.testing.expectEqual(case.offers_drop_first, dropped);
    try leecher.remove(handle);
    try seeder.remove(seed_handle);
    try std.testing.expectEqual(@as(u32, 0), (try seeder.rtc_snapshot()).active_slots);
}

const v2_content_bytes = 16000;
const Format = enum { v2, hybrid };

const V2Setup = struct {
    tracker: fixture.Tracker = undefined,
    content: [v2_content_bytes]u8 = undefined,
    torrent: [768]u8 = undefined,
    torrent_len: usize = 0,
    uri: [256]u8 = undefined,
    uri_len: usize = 0,
    url: [64]u8 = undefined,
    url_len: usize = 0,
    v1_hash: [20]u8 = undefined,
    v2_hash: [32]u8 = undefined,

    fn encode(self: *V2Setup, format: Format) !void {
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index * 13 + 5);
        var info: [512]u8 = undefined;
        var writer: Io.Writer = .fixed(&info);
        var root: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(&self.content, &root, .{});
        try writer.print("d9:file treed1:ad0:d6:lengthi{d}e11:pieces root32:", .{
            v2_content_bytes,
        });
        try writer.writeAll(&root);
        try writer.writeAll("eee");
        if (format == .hybrid)
            try writer.print("5:filesld6:lengthi{d}e4:pathl1:aeee", .{v2_content_bytes});
        try writer.writeAll("12:meta versioni2e4:name1:t12:piece lengthi16384e");
        if (format == .hybrid) {
            var piece: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(&self.content, &piece, .{});
            try writer.writeAll("6:pieces20:");
            try writer.writeAll(&piece);
        }
        try writer.writeAll("e");
        const bytes = writer.buffered();
        std.crypto.hash.Sha1.hash(bytes, &self.v1_hash, .{});
        std.crypto.hash.sha2.Sha256.hash(bytes, &self.v2_hash, .{});
        self.torrent_len = (try std.fmt.bufPrint(
            &self.torrent,
            "d4:info{s}12:piece layersdee",
            .{bytes},
        )).len;
        const v2_hex = std.fmt.bytesToHex(self.v2_hash, .lower);
        self.uri_len = (if (format == .hybrid)
            try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btmh:1220{s}&xt=urn:btih:{s}", .{
                v2_hex, std.fmt.bytesToHex(self.v1_hash, .lower),
            })
        else
            try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btmh:1220{s}", .{v2_hex})).len;
    }
};

fn transfer_v2(format: Format) !void {
    const io = testing_io;
    const setup = try std.testing.allocator.create(V2Setup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(@TypeOf(setup.*), setup);
    try setup.encode(format);
    try setup.tracker.init(io);
    try setup.tracker.start();
    defer setup.tracker.stop();
    const url = try std.fmt.bufPrint(&setup.url, "ws://127.0.0.1:{d}/announce", .{
        setup.tracker.address().getPort(),
    });
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "seed", .default_dir);
    try temporary.dir.writeFile(io, .{ .sub_path = "seed/a", .data = &setup.content });
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root);
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const trackers = [_][]const u8{url};
    const seeder = try open_engine();
    defer close_engine(seeder);
    _ = try seeder.listen_tcp(.{ .ip4 = .loopback(0) });
    _ = try seeder.set_rtc_trackers(.{ .trackers = &trackers });
    const seed_handle = try seeder.start_seed(.{
        .torrent = setup.torrent[0..setup.torrent_len],
        .source_path = try std.fmt.bufPrint(&source_path, "{s}/seed", .{root[0..root_len]}),
        .announce_trackers = false,
    });
    try std.testing.expectEqual(@as(u32, 2), (try seeder.rtc_snapshot()).active_slots);
    try setup.tracker.wait_registered(2, 10000);
    try std.testing.expect(setup.tracker.registered_with(setup.v2_hash[0..20].*));
    try std.testing.expectEqual(
        format == .hybrid,
        setup.tracker.registered_with(setup.v1_hash),
    );
    const leecher = try open_engine();
    defer close_engine(leecher);
    _ = try leecher.set_rtc_trackers(.{ .trackers = &trackers });
    const handle = try leecher.start(.{
        .magnet = setup.uri[0..setup.uri_len],
        .torrent = setup.torrent[0..setup.torrent_len],
        .output_path = try std.fmt.bufPrint(&output_path, "{s}/output", .{root[0..root_len]}),
        .keep_discovering = true,
        .timeout_ms = 30000,
    });
    try wait_complete(leecher, handle);
    const output = try std.testing.allocator.alloc(u8, v2_content_bytes);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u8, &setup.content, try leecher.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = v2_content_bytes,
    }, output));
    const status = try wait_relayed(leecher, v2_content_bytes);
    try std.testing.expect(status.sessions_connected >= 1);
    try leecher.remove(handle);
    try seeder.remove(seed_handle);
    try std.testing.expectEqual(@as(u32, 0), (try seeder.rtc_snapshot()).active_slots);
}

test "engine RTC: v2 seed and download use the truncated v2 hash on WebSocket trackers" {
    try transfer_v2(.v2);
}

test "engine RTC: hybrid seed and download announce both v1 and truncated v2 hashes" {
    try transfer_v2(.hybrid);
}

const turn_fixture = @import("../turn_fixture.zig");

test {
    _ = turn_fixture;
}

const TurnCase = enum { relayed, rejected };

fn turn_transfer(case: TurnCase) !void {
    const io = testing_io;
    const setup = try std.testing.allocator.create(Setup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(@TypeOf(setup.*), setup);
    try setup.encode();
    try setup.tracker.init(io);
    try setup.tracker.start();
    defer setup.tracker.stop();
    const relay = try std.testing.allocator.create(turn_fixture.Server);
    defer std.testing.allocator.destroy(relay);
    try relay.init(io, .{ .username = "zt-user", .password = "zt-credential" });
    try relay.start();
    defer relay.stop();
    const url = try std.fmt.bufPrint(&setup.url, "ws://127.0.0.1:{d}/announce", .{
        setup.tracker.address().getPort(),
    });
    var turn_url: [64]u8 = undefined;
    const turn_servers = [_]engine_module.rtc_swarm.TurnServer{.{
        .url = try std.fmt.bufPrint(&turn_url, "turn:127.0.0.1:{d}?transport=udp", .{
            relay.address().getPort(),
        }),
        .username = "zt-user",
        .credential = if (case == .relayed) "zt-credential" else "zt-wrong",
    }};
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = &setup.content });
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root);
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const trackers = [_][]const u8{url};
    const seeder = try open_engine();
    defer close_engine(seeder);
    _ = try seeder.listen_tcp(.{ .ip4 = .loopback(0) });
    _ = try seeder.set_rtc_trackers(.{ .trackers = &trackers });
    const seed_handle = try seeder.start_seed(.{
        .torrent = setup.metainfo[0..setup.metainfo_len],
        .source_path = try std.fmt.bufPrint(&source_path, "{s}/source", .{root[0..root_len]}),
        .announce_trackers = false,
    });
    try setup.tracker.wait_registered(2, 10000);
    const leecher = try open_engine();
    defer close_engine(leecher);
    try std.testing.expectEqual(@as(u32, 1), (try leecher.set_rtc_trackers(.{
        .trackers = &trackers,
        .turn_servers = &turn_servers,
        .impairment = .{ .direct_blocked = case == .relayed },
    })).turn_servers);
    const handle = try leecher.start(.{
        .magnet = setup.uri[0..setup.uri_len],
        .torrent = setup.envelope[0..setup.envelope_len],
        .output_path = try std.fmt.bufPrint(&output_path, "{s}/output", .{root[0..root_len]}),
        .keep_discovering = true,
        .timeout_ms = 30000,
    });
    try wait_complete(leecher, handle);
    const output = try std.testing.allocator.alloc(u8, content_bytes);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u8, &setup.content, try leecher.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = content_bytes,
    }, output));
    const status = try wait_relayed(leecher, content_bytes);
    try expect_turn(case, status, relay);
    try leecher.remove(handle);
    try seeder.remove(seed_handle);
}

fn expect_turn(
    case: TurnCase,
    status: engine_module.rtc_swarm.Snapshot,
    relay: *turn_fixture.Server,
) !void {
    if (case == .rejected) {
        try std.testing.expect(status.relay_failures >= 1);
        try std.testing.expectEqual(@as(u64, 0), status.sessions_relayed);
        try std.testing.expectEqual(@as(u32, 0), relay.counters.allocations.load(.acquire));
        return;
    }
    try std.testing.expect(status.sessions_relayed >= 1);
    try std.testing.expectEqual(@as(u64, 0), status.relay_failures);
    try std.testing.expect(relay.counters.allocations.load(.acquire) >= 1);
    try std.testing.expect(relay.counters.relayed_in.load(.acquire) > content_bytes / 1200);
    try std.testing.expect(relay.counters.relayed_out.load(.acquire) > 0);
}

test "engine RTC: TURN relay carries the transfer when direct host paths fail" {
    try turn_transfer(.relayed);
}

test "engine RTC: rejected TURN credentials fall back to direct host candidates" {
    try turn_transfer(.rejected);
}

test "engine RTC: TURN server settings are validated before any slot" {
    const engine = try open_engine();
    defer close_engine(engine);
    try std.testing.expectError(error.TurnTlsUnsupported, engine.set_rtc_trackers(.{
        .trackers = &.{"ws://127.0.0.1:9/announce"},
        .turn_servers = &.{.{ .url = "turns:127.0.0.1", .username = "a", .credential = "b" }},
    }));
    try std.testing.expectError(error.TurnServerAddressRequired, engine.set_rtc_trackers(.{
        .trackers = &.{"ws://127.0.0.1:9/announce"},
        .turn_servers = &.{.{ .url = "turn:turn.example", .username = "a", .credential = "b" }},
    }));
    try std.testing.expectEqual(@as(u32, 0), (try engine.rtc_snapshot()).turn_servers);
    const status = try engine.set_rtc_trackers(.{
        .trackers = &.{"ws://127.0.0.1:9/announce"},
        .turn_servers = &.{.{ .url = "turn:127.0.0.1", .username = "a", .credential = "b" }},
    });
    try std.testing.expectEqual(@as(u32, 1), status.turn_servers);
}
