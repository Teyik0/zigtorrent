const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const engine_module = @import("engine.zig");
const network_settings = @import("network_settings.zig");
const dht_node = @import("../dht/node.zig");
const node_state = @import("../dht/node_state.zig");
const dht_fixture = @import("../dht/node_fixture.zig");
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo.zig");
const Io = std.Io;
const Engine = engine_module.Engine;

const piece_bytes = 16384;
const content_bytes = 40000;
const poll_ms = 20;
const polls_max = 1500;

const Setup = struct {
    content: [content_bytes]u8 = undefined,
    metainfo: [512]u8 = undefined,
    metainfo_len: usize = 0,
    uri: [96]u8 = undefined,
    uri_len: usize = 0,
    nodes: [64]bencode.Node = undefined,
    files: [1]metainfo.File = undefined,
    paths: [1]bencode.Span = undefined,
    router_host: [64]u8 = undefined,
    routers: [1]dht_node.Router = undefined,

    fn encode(self: *Setup) !void {
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index * 13 + 5);
        var info_bytes: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&info_bytes);
        try writer.print("d6:lengthi{d}e4:name7:dht.bin12:piece lengthi{d}e6:pieces{d}:", .{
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
        const torrent = try metainfo.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
        self.metainfo_len = (try std.fmt.bufPrint(&self.metainfo, "d4:info{s}e", .{info})).len;
        self.uri_len = (try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(torrent.info_hash, .lower),
        })).len;
    }

    fn route_to(self: *Setup, address: Io.net.IpAddress) !void {
        self.routers[0] = .{
            .host = try network_settings.host_text(address, &self.router_host),
            .port = address.getPort(),
        };
    }

    fn dht_config(self: *const Setup) dht_node.Config {
        return .{
            .address_ip4 = .{ .ip4 = .loopback(0) },
            .routers = &self.routers,
            .settings = dht_fixture.permissive,
        };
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

fn wait_dht_routes(engine: *Engine) !void {
    for (0..polls_max) |_| {
        if ((try engine.dht_snapshot()).routing_nodes() >= 2) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.DhtRoutesNotConverged;
}

fn wait_announced(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.dht.announces >= 1) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.DhtAnnounceTimeout;
}

fn wait_complete(engine: *Engine, seeder: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        _ = try seeder.session_stats();
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .complete) return;
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine shared DHT: trackerless v1 transfer finds the seed through the shared node" {
    const io = testing_io;
    const setup = try std.testing.allocator.create(Setup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(Setup, setup);
    try setup.encode();
    var network: dht_fixture.Network(10) = undefined;
    try network.init(null);
    defer network.deinit();
    try network.wait_routes(3);
    try setup.route_to(network.addresses[0]);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = &setup.content });
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root);
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const seeder = try open_engine();
    defer close_engine(seeder);
    _ = try seeder.dht_start(setup.dht_config());
    try wait_dht_routes(seeder);
    const seed_handle = try seeder.start_seed(.{
        .torrent = setup.metainfo[0..setup.metainfo_len],
        .source_path = try std.fmt.bufPrint(&source_path, "{s}/source", .{root[0..root_len]}),
        .announce_trackers = false,
    });
    try wait_announced(seeder, seed_handle);
    try std.testing.expectEqual(@as(u16, 1), (try seeder.dht_snapshot()).torrents);
    const leecher = try open_engine();
    defer close_engine(leecher);
    _ = try leecher.dht_start(setup.dht_config());
    try wait_dht_routes(leecher);
    const handle = try leecher.start(.{
        .magnet = setup.uri[0..setup.uri_len],
        .output_path = try std.fmt.bufPrint(&output_path, "{s}/output", .{root[0..root_len]}),
        .timeout_ms = 30000,
    });
    try std.testing.expect(leecher.slots[0].options.shared_dht);
    try std.testing.expect(leecher.slots[0].dht_handle != null);
    try wait_complete(leecher, seeder, handle);
    var downloaded: [content_bytes]u8 = undefined;
    const read = try temporary.dir.readFile(io, "output", &downloaded);
    try std.testing.expectEqualSlices(u8, &setup.content, read);
    try std.testing.expectEqual(@as(usize, 0), seeder.slots[0].live.peers.length);
    try leecher.remove(handle);
    try std.testing.expectEqual(@as(u16, 0), (try leecher.dht_snapshot()).torrents);
    try seeder.remove(seed_handle);
}

test "engine shared DHT: save_state stores dht state and restores the node id" {
    const setup = try std.testing.allocator.create(Setup);
    defer std.testing.allocator.destroy(setup);
    in_place.assign_defaults(Setup, setup);
    var network: dht_fixture.Network(3) = undefined;
    try network.init(null);
    defer network.deinit();
    try network.wait_routes(1);
    try setup.route_to(network.addresses[0]);
    const output = try std.testing.allocator.alloc(u8, network_settings.state_bytes_max);
    defer std.testing.allocator.free(output);
    const first = try open_engine();
    defer close_engine(first);
    const started = try first.dht_start(setup.dht_config());
    try wait_dht_routes(first);
    const saved = try first.save_state(output);
    try std.testing.expect(std.mem.startsWith(u8, saved, "d9:dht stated7:node-id20:"));
    const dht_state = (try network_settings.decode_dht_state(saved)).?;
    const restored = try node_state.decode(dht_state);
    try std.testing.expectEqualSlices(u8, &started.ip4.node_id, &restored.ip4.?.node_id);
    _ = try first.dht_stop();
    try std.testing.expectEqualStrings(saved, try first.save_state(output[saved.len..]));
    const second = try open_engine();
    defer close_engine(second);
    try second.load_state(saved);
    const reopened = try second.dht_start(.{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .routers = &.{},
        .settings = dht_fixture.permissive,
    });
    try std.testing.expectEqualSlices(u8, &started.ip4.node_id, &reopened.ip4.node_id);
    const resaved = try second.save_state(output[saved.len..]);
    const kept = try node_state.decode((try network_settings.decode_dht_state(resaved)).?);
    try std.testing.expectEqualSlices(u8, &started.ip4.node_id, &kept.ip4.?.node_id);
    try second.load_state("d8:settingsd10:enable_dhti0eee");
    try std.testing.expect(!(try second.dht_snapshot()).listening());
    try std.testing.expectError(error.DhtDisabled, second.dht_start(setup.dht_config()));
    try std.testing.expectError(error.InvalidDhtState, second.load_state("d9:dht statei1ee"));
}

fn exchange_ping(io: Io, target: Io.net.IpAddress, wait_ms: i64) !bool {
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    const timeout: Io.Timeout = .{ .duration = .{
        .raw = .fromMilliseconds(wait_ms),
        .clock = .awake,
    } };
    const query = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping1:t2:f01:y1:qe";
    try socket.sendTimeout(io, &target, query, timeout);
    var bytes: [512]u8 = undefined;
    const packet = socket.receiveTimeout(io, &bytes, timeout) catch |err| switch (err) {
        error.Timeout => return false,
        else => return err,
    };
    return std.mem.indexOf(u8, packet.data, "1:t2:f0") != null;
}

fn wait_filtered(engine: *Engine) !void {
    for (0..polls_max) |_| {
        const status = try engine.dht_snapshot();
        if (status.ip4.traffic.filtered >= 1) {
            try std.testing.expectEqual(@as(u16, 0), status.ip4.traffic.routing_nodes);
            return;
        }
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine shared DHT: IP filter drops queries and routes from blocked nodes" {
    const engine = try open_engine();
    defer close_engine(engine);
    const io = engine.runtime.io();
    const started = try engine.dht_start(.{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .routers = &.{},
        .settings = dht_fixture.permissive,
    });
    const target = started.ip4.bound_address.?;
    try std.testing.expect(try exchange_ping(io, target, 1500));
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var last = loopback;
    last.ip4.bytes = .{ 127, 255, 255, 255 };
    var first = loopback;
    first.ip4.bytes = .{ 127, 0, 0, 0 };
    _ = try engine.set_ip_filter(&.{.{ .first = first, .last = last, .flags = 1 }});
    try std.testing.expect(!try exchange_ping(io, target, 300));
    try wait_filtered(engine);
    _ = try engine.set_ip_filter(&.{});
    try std.testing.expect(try exchange_ping(io, target, 1500));
}

test "engine shared DHT: wildcard and zero port requests share the wildcard listener" {
    const engine = try open_engine();
    defer close_engine(engine);
    const io = engine.runtime.io();
    const wildcard: Io.net.IpAddress = .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } };
    const listener = try engine.listen_tcp(wildcard);
    const port = listener.address.?.getPort();
    var exact = wildcard;
    exact.setPort(port);
    for ([_]Io.net.IpAddress{ exact, wildcard, .{ .ip4 = .loopback(0) } }) |requested| {
        const started = try engine.dht_start_listen(.{
            .address_ip4 = requested,
            .bootstrap = .{ .ip4 = .loopback(9) },
        });
        try std.testing.expect(engine.dht_shares_utp_socket());
        try std.testing.expectEqual(port, started.ip4.bound_address.?.getPort());
        try std.testing.expect(try exchange_ping(io, .{ .ip4 = .loopback(port) }, 1500));
        _ = try engine.dht_stop();
    }
    try engine.listen_tcp_stop();
    const alone = try engine.dht_start_listen(.{
        .address_ip4 = wildcard,
        .bootstrap = .{ .ip4 = .loopback(9) },
    });
    try std.testing.expect(!engine.dht_shares_utp_socket());
    try std.testing.expect(alone.ip4.bound_address.?.getPort() != 0);
    _ = try engine.dht_stop();
}

test "engine shared DHT: the DHT shares the uTP listen socket across listener changes" {
    const engine = try open_engine();
    defer close_engine(engine);
    const io = engine.runtime.io();
    const listener = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const port = listener.address.?.getPort();
    const started = try engine.dht_start_listen(.{
        .address_ip4 = .{ .ip4 = .loopback(port) },
        .bootstrap = .{ .ip4 = .loopback(9) },
    });
    try std.testing.expect(engine.dht_shares_utp_socket());
    try std.testing.expectEqual(port, started.ip4.bound_address.?.getPort());
    try std.testing.expectEqual(port, (try engine.listen_utp_snapshot()).address.?.getPort());
    try std.testing.expect(try exchange_ping(io, .{ .ip4 = .loopback(port) }, 1500));
    try engine.listen_tcp_stop();
    try std.testing.expect(!engine.dht_shares_utp_socket());
    const own = try engine.dht_snapshot();
    try std.testing.expect(own.listening());
    try std.testing.expectEqual(port, own.ip4.bound_address.?.getPort());
    try std.testing.expect(try exchange_ping(io, .{ .ip4 = .loopback(port) }, 1500));
    const again = try engine.listen_tcp(.{ .ip4 = .loopback(port) });
    try std.testing.expectEqual(port, again.address.?.getPort());
    try std.testing.expect(engine.dht_shares_utp_socket());
    try std.testing.expectEqual(port, (try engine.listen_utp_snapshot()).address.?.getPort());
    try std.testing.expect(try exchange_ping(io, .{ .ip4 = .loopback(port) }, 1500));
    _ = try engine.dht_stop();
    try std.testing.expect(!engine.dht_shares_utp_socket());
    try std.testing.expect(!try exchange_ping(io, .{ .ip4 = .loopback(port) }, 200));
}

fn named_listen(text: []const u8) !engine_module.DhtListen {
    var listen: engine_module.DhtListen = .{ .address_ip4 = .{ .ip4 = .loopback(0) } };
    try listen.set_bootstrap_host(text);
    return listen;
}

test "engine DHT: a host name bootstrap is resolved and queried" {
    const engine = try open_engine();
    defer close_engine(engine);
    const io = engine.runtime.io();
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const router = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer router.close(io);
    var text: [32]u8 = undefined;
    const named = try std.fmt.bufPrint(&text, "localhost:{d}", .{router.address.getPort()});
    _ = try engine.dht_start_listen(try named_listen(named));
    defer _ = engine.dht_stop() catch {};
    var bytes: [512]u8 = undefined;
    const received = try router.receiveTimeout(io, &bytes, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(5000) },
    });
    try std.testing.expect(received.data.len != 0 and received.data[0] == 'd');
}

test "engine DHT: host name bootstraps are refused fail-closed behind a proxy" {
    const engine = try open_engine();
    defer close_engine(engine);
    var settings = engine.session_settings();
    settings.proxy.kind = .socks5;
    settings.proxy.address = .{ .ip4 = .loopback(1) };
    try engine.apply_settings(settings);
    try std.testing.expectError(
        error.ProxyHostnameUnresolved,
        engine.dht_start_listen(try named_listen("localhost:6881")),
    );
    var listen: engine_module.DhtListen = .{};
    for ([_][]const u8{ "localhost", "a b:1", "host:0", ":1", "host:65536" }) |text| {
        try std.testing.expectError(error.InvalidDhtBootstrap, listen.set_bootstrap_host(text));
    }
}
