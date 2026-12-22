test {
    _ = @import("net/proxy/root.zig");
    _ = @import("net/proxy/route.zig");
}

const std = @import("std");
const testing_io = @import("io/testing.zig").io();
const Io = std.Io;
const proxy = @import("net/proxy/root.zig");
const client = proxy.client;

const Oracle = struct {
    kind: proxy.policy.Kind,
    auth: bool = false,
    refusal: bool = false,
    truncate: bool = false,
};

fn finish(io: Io) Io.Clock.Timestamp {
    return (Io.Timeout{ .duration = .{
        .clock = .awake,
        .raw = .fromSeconds(3),
    } }).toTimestamp(io).?;
}

fn read_exact(io: Io, stream: Io.net.Stream, bytes: []u8) !void {
    const deadline = finish(io);
    var offset: usize = 0;
    while (offset < bytes.len) {
        var slices = [_][]u8{bytes[offset..]};
        const result = try io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, .{ .deadline = deadline });
        const count = (try result.net_read).data_len;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
}

fn send_fragmented(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    const deadline = finish(io);
    for (bytes) |byte| {
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &.{&.{byte}},
        } }, .{ .deadline = deadline });
        if (try result.net_write != 1) return error.EndOfStream;
    }
}

fn send_refusal(io: Io, stream: Io.net.Stream, bytes: []const u8) !void {
    send_fragmented(io, stream, bytes) catch |err| switch (err) {
        error.ConnectionResetByPeer, error.SocketUnconnected => {},
        else => return err,
    };
}

fn expect_wire(io: Io, stream: Io.net.Stream, expected: []const u8) !void {
    var buffer: [1024]u8 = undefined;
    if (expected.len > buffer.len) return error.TestUnexpectedResult;
    try read_exact(io, stream, buffer[0..expected.len]);
    try std.testing.expectEqualSlices(u8, expected, buffer[0..expected.len]);
}

fn fake_proxy(io: Io, server: *Io.net.Server, oracle: Oracle) !void {
    const stream = try server.accept(io);
    defer stream.close(io);
    switch (oracle.kind) {
        .http_connect => {
            const expected = if (oracle.auth)
                "CONNECT peer.test:6881 HTTP/1.1\r\nHost: peer.test:6881\r\n" ++
                    "Proxy-Authorization: Basic dTpw\r\n\r\n"
            else
                "CONNECT peer.test:6881 HTTP/1.1\r\nHost: peer.test:6881\r\n\r\n";
            try expect_wire(io, stream, expected);
            if (oracle.truncate) return send_fragmented(io, stream, "HTTP/1.1 20");
            try send_fragmented(io, stream, if (oracle.refusal)
                "HTTP/1.1 407 Refused\r\n\r\n"
            else
                "HTTP/1.1 200 OK\r\n\r\n");
        },
        .socks4a => {
            try expect_wire(io, stream, "\x04\x01\x1a\xe1\x00\x00\x00\x01\x00" ++
                "peer.test\x00");
            if (oracle.truncate) return send_fragmented(io, stream, "\x00\x5a");
            try send_fragmented(io, stream, if (oracle.refusal)
                "\x00\x5b\x00\x00\x00\x00\x00\x00"
            else
                "\x00\x5a\x00\x00\x00\x00\x00\x00");
        },
        .socks5 => {
            try expect_wire(io, stream, if (oracle.auth) "\x05\x01\x02" else "\x05\x01\x00");
            try send_fragmented(io, stream, if (oracle.auth) "\x05\x02" else "\x05\x00");
            if (oracle.auth) {
                try expect_wire(io, stream, "\x01\x01u\x01p");
                try send_fragmented(io, stream, "\x01\x00");
            }
            try expect_wire(io, stream, "\x05\x01\x00\x03\x09peer.test\x1a\xe1");
            if (oracle.truncate) return send_fragmented(io, stream, "\x05\x00\x00\x01");
            if (oracle.refusal)
                return send_refusal(io, stream, "\x05\x05\x00\x01\x7f\x00\x00\x01\x23\x28");
            try send_fragmented(io, stream, "\x05\x00\x00\x01\x7f\x00\x00\x01\x23\x28");
        },
        else => return error.TestUnexpectedResult,
    }
    if (oracle.refusal) return;
    try send_fragmented(io, stream, "tunnel");
    try expect_wire(io, stream, "payload");
}

fn exercise(oracle: Oracle) !void {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    var worker = try io.concurrent(fake_proxy, .{ io, &server, oracle });
    defer worker.cancel(io) catch {};
    const result = client.dial(io, .{
        .proxy_address = server.socket.address,
        .config = .{ .kind = oracle.kind },
        .request = .{ .use = .peer_tcp, .privacy = .public },
        .destination = .{ .address = .{ .hostname = "peer.test" }, .port = 6881 },
        .credentials = if (oracle.auth) .{ .username = "u", .password = "p" } else null,
        .deadline = finish(io),
    });
    if (oracle.truncate) {
        try std.testing.expectError(error.EndOfStream, result);
    } else if (oracle.refusal) {
        try std.testing.expectError(error.ProxyRefused, result);
    } else {
        const stream = try result;
        defer stream.close(io);
        try expect_wire(io, stream, "tunnel");
        try send_fragmented(io, stream, "payload");
    }
    try worker.await(io);
}

test "independent TCP proxy oracle exact hostname auth tunnel refusal truncation" {
    for ([_]proxy.policy.Kind{ .http_connect, .socks4a, .socks5 }) |kind| {
        try exercise(.{ .kind = kind });
        try exercise(.{ .kind = kind, .refusal = true });
        try exercise(.{ .kind = kind, .truncate = true });
        if (kind != .socks4a) try exercise(.{ .kind = kind, .auth = true });
    }
}

fn stalled_negotiation(io: Io, stream: Io.net.Stream) !void {
    _ = try client.negotiate(io, stream, .{
        .kind = .socks5,
        .destination = .{ .address = .{ .hostname = "peer.test" }, .port = 6881 },
        .deadline = finish(io),
    });
    stream.close(io);
}

test "proxy timeout closes socket without a direct retry" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    const stream = try server.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    const remote = try server.accept(io);
    defer remote.close(io);
    const deadline = (Io.Timeout{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(10),
    } }).toTimestamp(io).?;
    try std.testing.expectError(error.Timeout, client.negotiate(io, stream, .{
        .kind = .socks5,
        .destination = .{ .address = .{ .hostname = "peer.test" }, .port = 6881 },
        .deadline = deadline,
    }));
    try expect_wire(io, remote, "\x05\x01\x00");
    var byte: [1]u8 = undefined;
    try std.testing.expectError(error.EndOfStream, read_exact(io, remote, &byte));
}

test "proxy caller cancellation closes socket" {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try address.listen(io, .{ .kernel_backlog = 1 });
    defer server.deinit(io);
    const stream = try server.socket.address.connect(io, .{ .mode = .stream, .protocol = .tcp });
    const remote = try server.accept(io);
    defer remote.close(io);
    var pending = try io.concurrent(stalled_negotiation, .{ io, stream });
    defer pending.cancel(io) catch {};
    try expect_wire(io, remote, "\x05\x01\x00");
    try std.testing.expectError(error.Canceled, pending.cancel(io));
    var byte: [1]u8 = undefined;
    try std.testing.expectError(error.EndOfStream, read_exact(io, remote, &byte));
}

test "dial rejects strict discovery and local DNS before connecting proxy socket" {
    const io = testing_io;
    const endpoint: proxy.socks5.Endpoint = .{
        .address = .{ .hostname = "never-resolve.invalid" },
        .port = 6881,
    };
    const proxy_address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    try std.testing.expectError(error.SourceRouteDenied, client.dial(io, .{
        .proxy_address = proxy_address,
        .config = .{ .kind = .http_connect },
        .request = .{ .use = .dht, .privacy = .public },
        .destination = endpoint,
        .deadline = finish(io),
    }));
    try std.testing.expectError(error.LocalResolutionRequired, client.dial(io, .{
        .proxy_address = proxy_address,
        .config = .{ .kind = .socks5, .dns = .local },
        .request = .{ .use = .peer_tcp, .privacy = .public },
        .destination = endpoint,
        .deadline = finish(io),
    }));
    try std.testing.expectError(error.SourceRouteDenied, client.dial(io, .{
        .proxy_address = proxy_address,
        .config = .{ .kind = .socks4 },
        .request = .{ .use = .peer_tcp, .privacy = .public },
        .destination = endpoint,
        .deadline = finish(io),
    }));
}

const udp_fixture = @import("net/proxy/udp_fixture.zig");
const udp_relay = proxy.udp_relay;
const in_place = @import("io/in_place.zig");
const Runtime = @import("io/runtime.zig").Runtime;
const utp_mux = @import("net/utp/multiplexer.zig");
const utp_stream = @import("net/utp/stream.zig");
const dht_listener = @import("dht/listener.zig");
const scrape_lookup = @import("dht/scrape_lookup.zig");
const tracker_udp = @import("tracker/udp.zig");
const tracker_client = @import("tracker/udp_client.zig");

const loopback_any: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
const transfer_bytes = 24 * 1024;

fn relay_config(address: Io.net.IpAddress) proxy.Config {
    return .{
        .address = address,
        .policy = .{ .kind = .socks5, .udp_associate = true, .discovery = true },
    };
}

fn now_us(io: Io) u64 {
    return @intCast(@divTrunc(Io.Clock.awake.now(io).nanoseconds, 1000));
}

fn short_timeout(milliseconds: i64) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

const RelayHarness = struct {
    runtime: *Runtime,
    relay: *udp_fixture.Server,

    fn init(options: udp_fixture.Options) !RelayHarness {
        const allocator = std.testing.allocator;
        const runtime = try allocator.create(Runtime);
        errdefer allocator.destroy(runtime);
        try runtime.init();
        errdefer runtime.deinit();
        const relay = try allocator.create(udp_fixture.Server);
        errdefer allocator.destroy(relay);
        relay.* = try udp_fixture.Server.init(runtime.io(), options);
        errdefer relay.deinit(runtime.io());
        try relay.start(runtime.io());
        return .{ .runtime = runtime, .relay = relay };
    }

    fn deinit(self: RelayHarness) void {
        self.relay.deinit(self.runtime.io());
        self.runtime.deinit();
        std.testing.allocator.destroy(self.relay);
        std.testing.allocator.destroy(self.runtime);
    }

    fn io(self: RelayHarness) Io {
        return self.runtime.io();
    }
};

fn create_mux() !*utp_mux.Multiplexer {
    const multiplexer = try std.testing.allocator.create(utp_mux.Multiplexer);
    in_place.assign_defaults(utp_mux.Multiplexer, multiplexer);
    return multiplexer;
}

const EchoPeer = struct {
    multiplexer: *utp_mux.Multiplexer,
    workspace: *utp_stream.Workspace,
    bytes: [transfer_bytes]u8 = undefined,
    source: ?Io.net.IpAddress = null,

    fn run(self: *EchoPeer, io: Io) !void {
        const handle = try self.multiplexer.accept(io, now_us(io) + 5_000_000);
        var stream = try utp_stream.Stream.from_multiplexer(io, handle, .{
            .timeout_ms = 5000,
        }, self.workspace);
        defer stream.deinit();
        self.source = stream.address;
        try stream.read_all(&self.bytes);
        try stream.write_all(&self.bytes);
        var done: [1]u8 = undefined;
        try stream.read_all(&done);
    }
};

fn relayed_dial(
    io: Io,
    multiplexer: *utp_mux.Multiplexer,
    peer: Io.net.IpAddress,
    workspace: *utp_stream.Workspace,
) !utp_stream.Stream {
    const finish_us = now_us(io) + 5_000_000;
    const handle = try multiplexer.reserve_outgoing(io, .{
        .address = peer,
        .connection_id = 0x4242,
        .finish_us = finish_us,
    });
    return utp_stream.Stream.connect_multiplexer(io, handle, .{
        .timeout_ms = 5000,
        .finish_us = finish_us,
    }, workspace);
}

fn exchange_payload(stream: *utp_stream.Stream, payload: []const u8, echo: []u8) !void {
    try stream.write_all(payload);
    try stream.read_all(echo);
    try std.testing.expectEqualSlices(u8, payload, echo);
    try stream.write_all("!");
}

fn start_relayed_mux(
    io: Io,
    multiplexer: *utp_mux.Multiplexer,
    proxy_address: Io.net.IpAddress,
) !udp_relay.Association {
    const socket = try loopback_any.bind(io, .{ .mode = .dgram, .protocol = .udp });
    errdefer socket.close(io);
    var association = try udp_relay.Association.open(io, .{
        .config = relay_config(proxy_address),
        .source = socket.address,
        .deadline = finish(io),
    });
    errdefer association.close(io);
    try multiplexer.start_bound_options(io, socket, .{ .relay = association.relay });
    return association;
}

test "SOCKS5 UDP associate: uTP transfer is encapsulated through the relay multiplexer" {
    const harness = try RelayHarness.init(.{});
    defer harness.deinit();
    const io = harness.io();
    const allocator = std.testing.allocator;
    const server_mux = try create_mux();
    defer allocator.destroy(server_mux);
    try server_mux.start(io, .{ .address = loopback_any });
    defer server_mux.stop(io) catch {};
    const client_mux = try create_mux();
    defer allocator.destroy(client_mux);
    var association = try start_relayed_mux(io, client_mux, harness.relay.address());
    defer association.close(io);
    defer client_mux.stop(io) catch {};
    const workspaces = try allocator.alloc(utp_stream.Workspace, 2);
    defer allocator.free(workspaces);
    const peer = try allocator.create(EchoPeer);
    defer allocator.destroy(peer);
    peer.* = .{ .multiplexer = server_mux, .workspace = &workspaces[0] };
    var serving = try io.concurrent(EchoPeer.run, .{ peer, io });
    defer serving.cancel(io) catch {};
    var stream = try relayed_dial(io, client_mux, try server_mux.address(io), &workspaces[1]);
    defer stream.deinit();
    const payload = try allocator.alloc(u8, transfer_bytes * 2);
    defer allocator.free(payload);
    for (payload[0..transfer_bytes], 0..) |*byte, index| byte.* = @truncate(index *% 31);
    try exchange_payload(&stream, payload[0..transfer_bytes], payload[transfer_bytes..]);
    try serving.await(io);
    const relayed = harness.relay.relay_address(0) orelse return error.TestUnexpectedResult;
    try std.testing.expect(peer.source.?.eql(&relayed));
    try std.testing.expect(harness.relay.counters.outbound.load(.acquire) >= 2);
    try std.testing.expect(harness.relay.counters.inbound.load(.acquire) >= 2);
}

test "SOCKS5 UDP associate: relayed multiplexer drops datagrams that bypass the relay" {
    const harness = try RelayHarness.init(.{});
    defer harness.deinit();
    const io = harness.io();
    const client_mux = try create_mux();
    defer std.testing.allocator.destroy(client_mux);
    var association = try start_relayed_mux(io, client_mux, harness.relay.address());
    defer association.close(io);
    defer client_mux.stop(io) catch {};
    const stranger = try loopback_any.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer stranger.close(io);
    const bound = try client_mux.address(io);
    const syn = "\x41\x00\x12\x34\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x01\x00\x00";
    try stranger.sendTimeout(io, &bound, syn, short_timeout(500));
    try std.testing.expectError(error.Timeout, client_mux.accept(io, now_us(io) + 200_000));
    try std.testing.expect(client_mux.snapshot(io).malformed >= 1);
    try std.testing.expectEqual(@as(u64, 0), client_mux.snapshot(io).created);
}

test "SOCKS5 UDP associate: refused association fails closed without direct UDP" {
    const harness = try RelayHarness.init(.{ .refuse_udp = true });
    defer harness.deinit();
    const io = harness.io();
    const socket = try loopback_any.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    try std.testing.expectError(error.ProxyRefused, udp_relay.Association.open(io, .{
        .config = relay_config(harness.relay.address()),
        .source = socket.address,
        .deadline = finish(io),
    }));
    try std.testing.expectEqual(@as(u32, 1), harness.relay.counters.refused.load(.acquire));
    var tracker = try FakeTracker.init(io);
    defer tracker.socket.close(io);
    var packet: [512]u8 = undefined;
    var peers: [4]tracker_udp.Peer = undefined;
    const config = relay_config(harness.relay.address());
    try std.testing.expectError(error.ProxyRefused, tracker_client.discover(io, .{
        .address = tracker.socket.address,
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .left_bytes = 1,
        .port = 6881,
        .timeout_ms = 2000,
        .proxy = config,
    }, .{ .packet = &packet, .peers = &peers }));
    var unused: [64]u8 = undefined;
    try std.testing.expectError(
        error.Timeout,
        tracker.socket.receiveTimeout(io, &unused, short_timeout(100)),
    );
    var closed = config;
    closed.policy.udp_associate = false;
    try std.testing.expect(!proxy.exposure(closed).relayed_utp);
    try std.testing.expect(!proxy.exposure(closed).udp_trackers);
}

const FakeTracker = struct {
    socket: Io.net.Socket,
    sources: [2]Io.net.IpAddress = undefined,

    fn init(io: Io) !FakeTracker {
        return .{ .socket = try loopback_any.bind(io, .{ .mode = .dgram, .protocol = .udp }) };
    }

    fn serve(self: *FakeTracker, io: Io) !void {
        var bytes: [256]u8 = undefined;
        const connect = try self.socket.receiveTimeout(io, &bytes, short_timeout(3000));
        self.sources[0] = connect.from;
        if (connect.data.len != 16) return error.InvalidRequest;
        var reply: [16]u8 = undefined;
        std.mem.writeInt(u32, reply[0..4], 0, .big);
        @memcpy(reply[4..8], connect.data[12..16]);
        std.mem.writeInt(u64, reply[8..16], 0x1122334455667788, .big);
        try self.socket.sendTimeout(io, &connect.from, &reply, short_timeout(1000));
        const announce = try self.socket.receiveTimeout(io, &bytes, short_timeout(3000));
        self.sources[1] = announce.from;
        if (announce.data.len < 98) return error.InvalidRequest;
        var response: [26]u8 = undefined;
        std.mem.writeInt(u32, response[0..4], 1, .big);
        @memcpy(response[4..8], announce.data[12..16]);
        std.mem.writeInt(u32, response[8..12], 1800, .big);
        std.mem.writeInt(u32, response[12..16], 1, .big);
        std.mem.writeInt(u32, response[16..20], 2, .big);
        @memcpy(response[20..26], "\x0a\x00\x00\x09\x1a\xe1");
        try self.socket.sendTimeout(io, &announce.from, &response, short_timeout(1000));
    }
};

test "SOCKS5 UDP associate: UDP tracker announce sends the tracker hostname to the proxy" {
    const harness = try RelayHarness.init(.{});
    defer harness.deinit();
    const io = harness.io();
    var tracker = try FakeTracker.init(io);
    defer tracker.socket.close(io);
    const hosts = [_]udp_fixture.Host{.{
        .name = "tracker.test",
        .address = tracker.socket.address,
    }};
    harness.relay.options.hosts = &hosts;
    var serving = try io.concurrent(FakeTracker.serve, .{ &tracker, io });
    defer serving.cancel(io) catch {};
    var packet: [512]u8 = undefined;
    var peers: [4]tracker_udp.Peer = undefined;
    const placeholder: Io.net.IpAddress = .{ .ip4 = .{
        .bytes = @splat(0),
        .port = tracker.socket.address.getPort(),
    } };
    const response = try tracker_client.discover(io, .{
        .address = placeholder,
        .hostname = "tracker.test",
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .left_bytes = 1,
        .port = 6881,
        .timeout_ms = 3000,
        .proxy = relay_config(harness.relay.address()),
    }, .{ .packet = &packet, .peers = &peers });
    try serving.await(io);
    try std.testing.expectEqual(@as(u32, 2), response.success.seeders);
    try std.testing.expectEqual(@as(usize, 1), response.success.peers.len);
    try std.testing.expectEqual(@as(u32, 2), harness.relay.counters.named.load(.acquire));
    const relayed = harness.relay.relay_address(0) orelse return error.TestUnexpectedResult;
    for (tracker.sources) |source| try std.testing.expect(source.eql(&relayed));
    var local = relay_config(harness.relay.address());
    local.policy.dns = .local;
    try std.testing.expectError(error.LocalResolutionRequired, tracker_client.discover(io, .{
        .address = placeholder,
        .hostname = "tracker.test",
        .info_hash = @splat(1),
        .peer_id = @splat(2),
        .left_bytes = 1,
        .port = 6881,
        .timeout_ms = 1000,
        .proxy = local,
    }, .{ .packet = &packet, .peers = &peers }));
}

const DhtPair = struct {
    direct: *dht_listener.Listener,
    relayed: *dht_listener.Listener,

    fn init() !DhtPair {
        const allocator = std.testing.allocator;
        const direct = try allocator.create(dht_listener.Listener);
        errdefer allocator.destroy(direct);
        in_place.assign_defaults(dht_listener.Listener, direct);
        const relayed = try allocator.create(dht_listener.Listener);
        in_place.assign_defaults(dht_listener.Listener, relayed);
        return .{ .direct = direct, .relayed = relayed };
    }

    fn deinit(self: DhtPair, io: Io) void {
        self.relayed.close(io);
        self.direct.close(io);
        std.testing.allocator.destroy(self.relayed);
        std.testing.allocator.destroy(self.direct);
    }
};

fn wait_dht(io: Io, pair: DhtPair, relay: *udp_fixture.Server) !void {
    for (0..200) |_| {
        const status = try pair.relayed.snapshot(io);
        const inbound = relay.counters.inbound.load(.acquire);
        if (status.contacts_len >= 1 and inbound >= 1) return;
        try io.sleep(.fromMilliseconds(25), .awake);
    }
    return error.DhtRelayNotConverged;
}

const dht_pings_max = 5;

fn expect_dht_ping(io: Io, socket: Io.net.Socket, destination: Io.net.IpAddress) !void {
    for (0..dht_pings_max) |_| {
        dht_ping(io, socket, destination) catch |err| {
            if (err == error.Timeout) continue;
            return err;
        };
        return;
    }
    return error.Timeout;
}

fn dht_ping(io: Io, socket: Io.net.Socket, destination: Io.net.IpAddress) !void {
    const query = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping1:t2:p01:y1:qe";
    try socket.sendTimeout(io, &destination, query, short_timeout(1000));
    const deadline = short_timeout(1500).toTimestamp(io) orelse return error.InvalidTimeout;
    var bytes: [512]u8 = undefined;
    while (true) {
        const reply = try socket.receiveTimeout(io, &bytes, .{ .deadline = deadline });
        if (!reply.from.eql(&destination)) continue;
        if (std.mem.indexOf(u8, reply.data, "1:t2:p01:y1:r") != null) return;
    }
}

test "SOCKS5 UDP associate: DHT bootstrap and ping travel through the relay only" {
    const harness = try RelayHarness.init(.{});
    defer harness.deinit();
    const io = harness.io();
    const pair = try DhtPair.init();
    defer pair.deinit(io);
    const direct = try pair.direct.start(io, .{ .address = loopback_any });
    var association = try udp_relay.Association.open(io, .{
        .config = relay_config(harness.relay.address()),
        .deadline = finish(io),
    });
    defer association.close(io);
    const relayed = try pair.relayed.start(io, .{
        .address = loopback_any,
        .bootstrap = direct.bound_address.?,
        .relay = association.relay,
    });
    try wait_dht(io, pair, harness.relay);
    const prober = try loopback_any.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer prober.close(io);
    const relay_socket = harness.relay.relay_address(0) orelse return error.TestUnexpectedResult;
    try expect_dht_ping(io, prober, relay_socket);
    try std.testing.expectError(error.Timeout, dht_ping(io, prober, relayed.bound_address.?));
    const workspace = try std.testing.allocator.create(scrape_lookup.Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.SourceRouteDenied, pair.relayed.scrape(io, .{
        .client = .{ .timing = .{ .deadline_ms = 0, .timeout_ms = 1 } },
        .info_hash = @splat(3),
    }, workspace));
}

const Engine = @import("session/engine.zig").Engine;

fn open_relayed_engine(proxy_address: Io.net.IpAddress) !*Engine {
    const engine = try std.testing.allocator.create(Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    errdefer engine.deinit();
    var state_buffer: [256]u8 = undefined;
    const state = try std.fmt.bufPrint(&state_buffer, "d14:proxy_hostname15:relay.localhost" ++
        "10:proxy_porti{d}e10:proxy_typei2e12:zt_proxy_dhti1e22:zt_proxy_udp_associatei1ee", .{
        proxy_address.getPort(),
    });
    try engine.load_state(state);
    return engine;
}

fn close_engine(engine: *Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

fn wait_outbound(io: Io, relay: *udp_fixture.Server) !void {
    for (0..200) |_| {
        if (relay.counters.outbound.load(.acquire) >= 1) return;
        try io.sleep(.fromMilliseconds(25), .awake);
    }
    return error.RelayIdle;
}

test "SOCKS5 UDP associate: engine DHT runs through the relay and releases it on stop" {
    const harness = try RelayHarness.init(.{});
    defer harness.deinit();
    const io = harness.io();
    const pair = try DhtPair.init();
    defer pair.deinit(io);
    const direct = try pair.direct.start(io, .{ .address = loopback_any });
    const engine = try open_relayed_engine(harness.relay.address());
    defer close_engine(engine);
    try std.testing.expect(!engine.network.exposure().dht);
    try std.testing.expectEqualStrings("relay.localhost", engine.network.proxy.hostname().?);
    try std.testing.expect(engine.network.proxy.address.eql(&harness.relay.address()));
    const routers = [_]@import("dht/node.zig").Router{.{
        .host = "127.0.0.1",
        .port = direct.bound_address.?.getPort(),
    }};
    const status = try engine.dht_start(.{
        .address_ip4 = loopback_any,
        .address_ip6 = .{ .ip6 = .loopback(0) },
        .routers = &routers,
    });
    try std.testing.expect(status.ip4_enabled and !status.ip6_enabled);
    try std.testing.expect(engine.dht_relay.active(io));
    try wait_outbound(io, harness.relay);
    try std.testing.expectEqual(@as(u32, 1), harness.relay.counters.associations.load(.acquire));
    _ = try engine.dht_stop();
    try std.testing.expect(!engine.dht_relay.active(io));
}

fn wait_dht_relay(engine: *Engine, io: Io, opened: u64) !void {
    for (0..400) |_| {
        const status = try engine.dht_relay_snapshot();
        if (status.running and status.opened >= opened) return;
        try io.sleep(.fromMilliseconds(25), .awake);
    }
    return error.DhtRelayNotReopened;
}

test "SOCKS5 UDP associate: engine DHT re-associates after a refusal and stays closed meanwhile" {
    const harness = try RelayHarness.init(.{ .refuse_udp = true });
    defer harness.deinit();
    const io = harness.io();
    const pair = try DhtPair.init();
    defer pair.deinit(io);
    const direct = try pair.direct.start(io, .{ .address = loopback_any });
    const engine = try open_relayed_engine(harness.relay.address());
    defer close_engine(engine);
    const routers = [_]@import("dht/node.zig").Router{.{
        .host = "127.0.0.1",
        .port = direct.bound_address.?.getPort(),
    }};
    const status = try engine.dht_start(.{ .address_ip4 = loopback_any, .routers = &routers });
    try std.testing.expect(status.ip4_enabled);
    try std.testing.expect(engine.dht_relay.active(io));
    try std.testing.expect(!(try engine.dht_relay_snapshot()).running);
    try io.sleep(.fromMilliseconds(300), .awake);
    try std.testing.expectEqual(@as(u32, 0), harness.relay.counters.outbound.load(.acquire));
    try std.testing.expect((try pair.direct.snapshot(io)).contacts_len == 0);
    harness.relay.set_refusing(false);
    try wait_dht_relay(engine, io, 1);
    try wait_outbound(io, harness.relay);
    harness.relay.set_refusing(true);
    try harness.relay.break_association(io, 0);
    const outbound = harness.relay.counters.outbound.load(.acquire);
    harness.relay.set_refusing(false);
    try wait_dht_relay(engine, io, 2);
    for (0..400) |_| {
        if (harness.relay.counters.outbound.load(.acquire) > outbound) break;
        try io.sleep(.fromMilliseconds(25), .awake);
    }
    try std.testing.expect(harness.relay.counters.outbound.load(.acquire) > outbound);
    const reopened = harness.relay.relay_address(1) orelse return error.TestUnexpectedResult;
    try std.testing.expect((try engine.dht_relay_snapshot()).relay_address.?.eql(&reopened));
    const prober = try loopback_any.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer prober.close(io);
    try expect_dht_ping(io, prober, reopened);
    const stale = harness.relay.relay_address(0) orelse return error.TestUnexpectedResult;
    try std.testing.expectError(error.Timeout, dht_ping(io, prober, stale));
    _ = try engine.dht_stop();
    try std.testing.expect(!engine.dht_relay.active(io));
}
