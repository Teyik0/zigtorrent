const std = @import("std");
const Io = std.Io;
const node_module = @import("node.zig");
const message = @import("message.zig");
const identity = @import("identity.zig");
const torrent_search = @import("torrent_search.zig");
const bencode = @import("../bencode.zig");
const Runtime = @import("../io/runtime.zig").Runtime;
const Node = node_module.Node;

const fixture = @import("node_fixture.zig");
const permissive = fixture.permissive;
const poll_ms = fixture.poll_ms;
const Network = fixture.Network;

const PeerSink = struct {
    mutex: Io.Mutex = .init,
    addresses: [64]Io.net.IpAddress = undefined,
    len: usize = 0,

    fn deliver(context: *anyopaque, io: Io, address: Io.net.IpAddress) void {
        const self: *PeerSink = @ptrCast(@alignCast(context));
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (self.addresses[0..self.len]) |previous| if (previous.eql(&address)) return;
        if (self.len == self.addresses.len) return;
        self.addresses[self.len] = address;
        self.len += 1;
    }

    fn sink(self: *PeerSink) node_module.Sink {
        return .{ .context = self, .deliver = deliver };
    }

    fn contains(self: *PeerSink, io: Io, address: Io.net.IpAddress) bool {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        for (self.addresses[0..self.len]) |previous| if (previous.eql(&address)) return true;
        return false;
    }
};

fn wait_peer(io: Io, sink: *PeerSink, address: Io.net.IpAddress) !void {
    for (0..600) |_| {
        if (sink.contains(io, address)) return;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.DhtPeerNotFound;
}

fn wait_search_response(io: Io, node: *Node) !node_module.Status {
    for (0..600) |_| {
        const status = try node.snapshot(io);
        if (status.ip4.traffic.searches.responses != 0) return status;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "DHT shared node: twenty node loopback network finds torrent peers through one node" {
    var network: Network(20) = undefined;
    try network.init(19);
    defer network.deinit();
    try network.wait_routes(4);
    const io = network.io();
    const info_hash: [20]u8 = @splat(0x7c);
    var publisher_sink: PeerSink = .{};
    var seeker_sink: PeerSink = .{};
    var reader_sink: PeerSink = .{};
    const publisher = try network.nodes[5].add_torrent(io, .{
        .info_hash = info_hash,
        .port = 7777,
        .seed = true,
        .sink = publisher_sink.sink(),
    });
    const seeker = try network.nodes[15].add_torrent(io, .{
        .info_hash = info_hash,
        .port = 0,
        .implied_port = true,
        .sink = seeker_sink.sink(),
    });
    _ = try network.nodes[19].add_torrent(io, .{
        .info_hash = info_hash,
        .port = 9,
        .announce = false,
        .sink = reader_sink.sink(),
    });
    try wait_peer(io, &seeker_sink, .{ .ip4 = .loopback(7777) });
    try wait_peer(io, &publisher_sink, network.addresses[15]);
    try wait_peer(io, &reader_sink, .{ .ip4 = .loopback(7777) });
    const reader_peer: Io.net.IpAddress = .{ .ip4 = .loopback(9) };
    try std.testing.expect(!publisher_sink.contains(io, reader_peer));
    const stats = try network.nodes[5].torrent_stats(io, publisher);
    try std.testing.expect(stats.announces_acknowledged >= 1);
    try std.testing.expect(stats.responders >= 1);
    try network.nodes[15].remove_torrent(io, seeker);
    try std.testing.expectError(
        error.InvalidDhtTorrent,
        network.nodes[15].torrent_stats(io, seeker),
    );
    const reader = try wait_search_response(io, network.nodes[19]);
    try std.testing.expectEqual(@as(u64, 0), reader.ip4.traffic.sent);
}

test "DHT shared node: save_state round trip restores identity and routes after restart" {
    var network: Network(3) = undefined;
    try network.init(null);
    defer network.deinit();
    try network.wait_routes(2);
    const io = network.io();
    const output = try std.testing.allocator.alloc(u8, node_module.state_bytes_max);
    defer std.testing.allocator.free(output);
    const before = try network.nodes[2].snapshot(io);
    var routes_saved = false;
    for (0..400) |_| {
        const saved = try network.nodes[2].save_state(io, output);
        const restored = try @import("node_state.zig").decode(saved);
        if (restored.ip4) |state| if (state.nodes.len >= 2 * 26) {
            routes_saved = true;
            break;
        };
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    try std.testing.expect(routes_saved);
    const saved = try network.nodes[2].save_state(io, output);
    const restored = try @import("node_state.zig").decode(saved);
    try std.testing.expectEqualSlices(u8, &before.ip4.node_id, &restored.ip4.?.node_id);
    try std.testing.expect(restored.ip4.?.nodes.len >= 2 * 26);
    _ = try network.nodes[2].stop(io);
    const status = try network.nodes[2].start(io, .{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .routers = &.{},
        .settings = permissive,
        .state = saved,
    });
    try std.testing.expectEqualSlices(u8, &before.ip4.node_id, &status.ip4.node_id);
    try network.wait_routes(1);
}

fn bind_ip6(io: Io) !?Io.net.Socket {
    const local: Io.net.IpAddress = .{ .ip6 = .loopback(0) };
    return local.bind(io, .{ .mode = .dgram, .protocol = .udp }) catch |err| switch (err) {
        error.AddressUnavailable, error.AddressFamilyUnsupported => null,
        else => err,
    };
}

test "DHT shared node: IPv6 routing table and BEP32 nodes6 state are kept separately" {
    const allocator = std.testing.allocator;
    const runtime = try allocator.create(Runtime);
    defer allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const probe = try bind_ip6(io) orelse return error.SkipZigTest;
    probe.close(io);
    const first = try allocator.create(Node);
    defer allocator.destroy(first);
    node_module.create_in_place(first);
    defer first.close(io);
    const second = try allocator.create(Node);
    defer allocator.destroy(second);
    node_module.create_in_place(second);
    defer second.close(io);
    const opened = try first.start(io, .{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .address_ip6 = .{ .ip6 = .loopback(0) },
        .routers = &.{},
        .settings = permissive,
    });
    const ip6_address = opened.ip6.bound_address orelse return error.MissingListenerAddress;
    const router: [1]node_module.Router = .{.{ .host = "::1", .port = ip6_address.getPort() }};
    _ = try second.start(io, .{
        .address_ip6 = .{ .ip6 = .loopback(0) },
        .routers = &router,
        .settings = permissive,
    });
    for (0..400) |_| {
        const status = try second.snapshot(io);
        if (status.ip6.traffic.routing_nodes >= 1) break;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.DhtRoutesNotConverged;
    const status = try second.snapshot(io);
    try std.testing.expect(!status.ip4_enabled);
    try std.testing.expectEqual(@as(u16, 0), status.ip4.traffic.routing_nodes);
    const output = try allocator.alloc(u8, node_module.state_bytes_max);
    defer allocator.free(output);
    var saved: []const u8 = "";
    for (0..200) |_| {
        saved = try second.save_state(io, output);
        const decoded = try @import("node_state.zig").decode(saved);
        if (decoded.ip6) |state| if (state.nodes.len != 0) break;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    const restored = try @import("node_state.zig").decode(saved);
    try std.testing.expect(restored.ip4 == null);
    try std.testing.expectEqual(@as(usize, 38), restored.ip6.?.nodes.len);
    try std.testing.expect(second.listener(.ip4) == null);
    try std.testing.expect(first.listener(.ip6) != null);
}

const Peer = struct { io: Io, socket: Io.net.Socket, target: Io.net.IpAddress };

fn exchange(peer: Peer, query: []const u8, output: []u8) !?[]const u8 {
    const io = peer.io;
    const socket = peer.socket;
    const target = peer.target;
    const timeout: Io.Timeout = .{ .duration = .{
        .raw = .fromMilliseconds(300),
        .clock = .awake,
    } };
    try socket.sendTimeout(io, &target, query, timeout);
    const packet = socket.receiveTimeout(io, output, timeout) catch |err| {
        if (err == error.Timeout) return null;
        return err;
    };
    return packet.data;
}

const ping = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping1:t2:p01:y1:qe";

test "DHT shared node: upload rate limit drops replies beyond dht_upload_rate_limit" {
    const allocator = std.testing.allocator;
    const runtime = try allocator.create(Runtime);
    defer allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const node = try allocator.create(Node);
    defer allocator.destroy(node);
    node_module.create_in_place(node);
    defer node.close(io);
    var limited = permissive;
    limited.upload_rate_limit = 100;
    const opened = try node.start(io, .{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .routers = &.{},
        .settings = limited,
    });
    const target = opened.ip4.bound_address.?;
    const socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
        .mode = .dgram,
        .protocol = .udp,
    });
    defer socket.close(io);
    var output: [512]u8 = undefined;
    var answered: u32 = 0;
    for (0..4) |_| {
        const peer: Peer = .{ .io = io, .socket = socket, .target = target };
        if (try exchange(peer, ping, &output) != null) answered += 1;
    }
    try std.testing.expect(answered >= 1 and answered < 4);
    const stopped = try node.stop(io);
    try std.testing.expect(stopped.ip4.traffic.upload_limited >= 1);
}

fn get_peers_token(peer: Peer, token: *[64]u8) ![]const u8 {
    var query: [torrent_search.query_bytes_max]u8 = undefined;
    const encoded = try torrent_search.encode_get_peers_query(.{
        .id = @splat('q'),
        .info_hash = @splat(0x44),
        .read_only = true,
        .transaction = "gp00".*,
    }, &query);
    var output: [1024]u8 = undefined;
    const reply = try exchange(peer, encoded, &output) orelse return error.DhtNoReply;
    var nodes: [128]bencode.Node = undefined;
    var contacts: [8]message.Contact = undefined;
    var peers: [16]Io.net.IpAddress = undefined;
    const parsed = try message.envelope(reply, &nodes);
    const decoded = try message.decode(parsed, .{ .contacts = &contacts, .peers = &peers });
    const value = decoded.success.token;
    @memcpy(token[0..value.len], value);
    return token[0..value.len];
}

fn announce(peer: Peer, token: []const u8) ![]const u8 {
    var query: [torrent_search.query_bytes_max]u8 = undefined;
    const encoded = try torrent_search.encode_announce(.{
        .id = @splat('q'),
        .info_hash = @splat(0x44),
        .port = 4321,
        .implied_port = false,
        .seed = false,
        .read_only = true,
        .token = token,
        .transaction = "an00".*,
    }, &query);
    var output: [512]u8 = undefined;
    const reply = try exchange(peer, encoded, &output) orelse return error.DhtNoReply;
    var nodes: [64]bencode.Node = undefined;
    const parsed = try message.envelope(reply, &nodes);
    return switch (try message.decode_announce(parsed)) {
        .success => "ok",
        .failure => |failure| if (failure.code == 203) "bad-token" else "failure",
    };
}

test "DHT shared node: announce_peer tokens are bound to the querying address" {
    const allocator = std.testing.allocator;
    const runtime = try allocator.create(Runtime);
    defer allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const node = try allocator.create(Node);
    defer allocator.destroy(node);
    node_module.create_in_place(node);
    defer node.close(io);
    const opened = try node.start(io, .{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .routers = &.{},
        .settings = permissive,
    });
    const target = opened.ip4.bound_address.?;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    const peer: Peer = .{ .io = io, .socket = socket, .target = target };
    var token_bytes: [64]u8 = undefined;
    const token = try get_peers_token(peer, &token_bytes);
    var forged: [64]u8 = undefined;
    @memcpy(forged[0..token.len], token);
    forged[0] ^= 0xff;
    try std.testing.expectEqualStrings("bad-token", try announce(peer, forged[0..token.len]));
    try std.testing.expectEqualStrings("ok", try announce(peer, token));
}

test "DHT shared node: external address vote regenerates a BEP42 compliant node id" {
    const allocator = std.testing.allocator;
    const runtime = try allocator.create(Runtime);
    defer allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const node = try allocator.create(Node);
    defer allocator.destroy(node);
    node_module.create_in_place(node);
    defer node.close(io);
    _ = try node.start(io, .{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .routers = &.{},
        .settings = permissive,
    });
    const external = try Io.net.IpAddress.parseLiteral("93.184.216.34:6881");
    try node.set_external_address(io, external);
    try node.set_external_address(io, try Io.net.IpAddress.parseLiteral("[2001:db8::1]:1"));
    for (0..100) |_| {
        const status = try node.snapshot(io);
        const published = status.ip4.traffic.identity_changes >= 1;
        if (identity.validate(.{ .address = external, .id = status.ip4.node_id })) |_| {
            if (published) return;
        } else |_| {}
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.DhtIdentityNotUpdated;
}
