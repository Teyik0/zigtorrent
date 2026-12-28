const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const wire = @import("../peer/message.zig");
const handshake = @import("../peer/handshake.zig");
const extension = @import("../peer/extension.zig");
const holepunch = @import("../peer/holepunch/root.zig");
const pex_publish = @import("v2_pex_publish.zig");

pub const local_holepunch_id: u8 = 4;
pub const sends_per_flush_max = 4;

const Driver = holepunch.driver.Driver;
const Action = holepunch.driver.Action;

pub const Relay = struct {
    pending_len: usize = 0,
    mutex: Io.Mutex align(@alignOf(usize)) = .init,
    driver: Driver = .{},
    pending: [holepunch.driver.actions_max]Action = undefined,

    pub fn init(self: *Relay) void {
        self.mutex = .init;
        self.driver.init(.{ .accept_unsolicited_connect = false, .relay_enabled = true });
        self.pending_len = 0;
    }

    pub fn connected(self: *Relay, io: Io, index: u8, endpoint: Io.net.IpAddress) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.on_peer_disconnected(index);
        self.driver.on_peer_connected(index, endpoint) catch {};
    }

    pub fn handshake_received(self: *Relay, io: Io, index: u8, extension_id: u8) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.on_extension_handshake(index, extension_id) catch {};
    }

    pub fn message(self: *Relay, io: Io, index: u8, payload: []const u8) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.on_extension_message(index, payload, now_ms(io)) catch {};
    }

    pub fn disconnected(self: *Relay, io: Io, index: u8) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.on_peer_disconnected(index);
        self.drop(index);
    }

    pub fn take_sends(self: *Relay, io: Io, index: u8, output: []Action) []Action {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        self.driver.tick(now_ms(io));
        self.pending_len += self.driver.poll(self.pending[self.pending_len..]).len;
        var count: usize = 0;
        var kept: usize = 0;
        for (self.pending[0..self.pending_len]) |action| {
            const mine = action == .send and action.send.peer_id == index;
            if (mine and count < output.len) {
                output[count] = action;
                count += 1;
                continue;
            }
            if (action != .send) continue;
            self.pending[kept] = action;
            kept += 1;
        }
        self.pending_len = kept;
        return output[0..count];
    }

    pub fn relayed(self: *Relay, io: Io) u64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.driver.counters.rendezvous_relayed;
    }

    fn drop(self: *Relay, index: u8) void {
        var kept: usize = 0;
        for (self.pending[0..self.pending_len]) |action| {
            if (action == .send and action.send.peer_id == index) continue;
            self.pending[kept] = action;
            kept += 1;
        }
        self.pending_len = kept;
    }
};

pub fn enabled(private_torrent: bool, proxied: bool) bool {
    return !private_torrent and !proxied;
}

pub fn remote_endpoint(channel: tcp.Channel, outgoing: ?Io.net.IpAddress) ?Io.net.IpAddress {
    if (outgoing) |address| return address;
    if (channel.utp) |transport| return transport.address;
    if (channel.network) |network| return network.stream.socket.address;
    return null;
}

pub fn register(channel: tcp.Channel, source: anytype, remote: handshake.Handshake) !void {
    const address = remote_endpoint(channel, source.outgoing_address) orelse return;
    if (source.relay) |relay| relay.connected(source.io, source.publication_index, address);
    const registry = source.publication orelse return;
    try registry.connected(source.io, source.publication_index, .{
        .address = address,
        .info_hash = remote.info_hash,
        .peer_id = remote.peer_id,
        .local_peer_id = source.peer_id,
        .private_torrent = source.torrent.private_torrent,
        .transport = if (channel.utp != null) .utp else .tcp,
        .outgoing = source.outgoing_address != null,
        .encrypted = channel.encryption != null,
    });
}

pub fn unregister(source: anytype) void {
    if (source.relay) |relay| relay.disconnected(source.io, source.publication_index);
    if (source.publication) |registry| registry.disconnected(source.io, source.publication_index);
}

pub fn extension_handshake(source: anytype, remote: *const extension.State) !void {
    if (source.relay) |relay|
        relay.handshake_received(source.io, source.publication_index, remote.holepunch_id);
    const registry = source.publication orelse return;
    try registry.listen_port(source.io, source.publication_index, remote.listen_port);
    try registry.set_holepunch(source.io, source.publication_index, remote.holepunch_id != 0);
}

pub fn extension_message(source: anytype, message: wire.Extended) bool {
    if (message.id != local_holepunch_id) return false;
    const relay = source.relay orelse return false;
    relay.message(source.io, source.publication_index, message.payload);
    return true;
}

pub fn flush(channel: tcp.Channel, source: anytype) !void {
    const relay = source.relay orelse return;
    var actions: [sends_per_flush_max]Action = undefined;
    for (relay.take_sends(source.io, source.publication_index, &actions)) |action| {
        var payload: [holepunch.message.payload_bytes_max]u8 = undefined;
        const encoded = try holepunch.message.encode(action.send.message, &payload);
        try channel.send(.{ .extended = .{ .id = action.send.extension_id, .payload = encoded } });
    }
}

fn now_ms(io: Io) u64 {
    return @intCast(@max(Io.Clock.awake.now(io).toMilliseconds(), 0));
}

const RelayTestPeer = struct {
    workspace: *@import("../net/utp/stream.zig").Workspace,
    stream: @import("../net/utp/stream.zig").Stream = undefined,
    frame: [4096]u8 = undefined,
    layout: wire.Layout,

    fn channel(self: *RelayTestPeer) tcp.Channel {
        return .{
            .utp = &self.stream,
            .utp_timeout = test_timeout(3000),
            .frame = &self.frame,
            .layout = self.layout,
        };
    }

    fn open(self: *RelayTestPeer, io: Io, seed_address: Io.net.IpAddress, info_hash: [20]u8) !void {
        const utp = @import("../net/utp/stream.zig");
        self.stream = try utp.Stream.connect(io, .{
            .address = seed_address,
            .timeout_ms = 3000,
        }, self.workspace);
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        var peer_id: [20]u8 = @splat(0);
        std.mem.writeInt(u16, peer_id[0..2], self.stream.socket.address.getPort(), .big);
        _ = try self.channel().exchange_handshake_features(.{
            .reserved = reserved,
            .info_hash = info_hash,
            .peer_id = peer_id,
        });
        var hello: [96]u8 = undefined;
        const payload = try std.fmt.bufPrint(
            &hello,
            "d1:md12:ut_holepunchi7e6:ut_pexi1ee1:pi{d}ee",
            .{self.stream.socket.address.getPort()},
        );
        try self.channel().send(.{ .extended = .{ .id = 0, .payload = payload } });
    }

    fn endpoint(self: *const RelayTestPeer) Io.net.IpAddress {
        return .{ .ip4 = .loopback(self.stream.socket.address.getPort()) };
    }

    fn await_extended(self: *RelayTestPeer, id: u8, output: []u8) ![]const u8 {
        for (0..64) |_| {
            const message = try self.channel().receive();
            if (message != .extended or message.extended.id != id) continue;
            const length = message.extended.payload.len;
            if (length > output.len) return error.TestUnexpectedResult;
            @memcpy(output[0..length], message.extended.payload);
            return output[0..length];
        }
        return error.TestUnexpectedResult;
    }
};

fn test_timeout(milliseconds: i64) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(milliseconds) } };
}

fn expect_holepunch_pex(
    peer: *RelayTestPeer,
    expected: Io.net.IpAddress,
    buffer: []u8,
) !extension.State {
    const hello = try peer.await_extended(0, buffer);
    var nodes: [64]@import("../bencode.zig").Node = undefined;
    var remote: extension.State = .{};
    try remote.apply(hello, &nodes);
    try std.testing.expectEqual(local_holepunch_id, remote.holepunch_id);
    const pex_payload = try peer.await_extended(1, buffer);
    const pex = try @import("../peer/pex.zig").decode(pex_payload, &nodes, .{});
    const added = try pex.added[0].get(0);
    try std.testing.expect(added.address.eql(&expected));
    try std.testing.expect(added.flags & holepunch.message.pex_flag_holepunch != 0);
    return remote;
}

const RelayFixture = struct {
    const seed = @import("seed.zig");
    const torrent_module = @import("../torrent/metainfo.zig");
    workspace: *seed.Workspace,
    temporary: std.testing.TmpDir,
    files: [1]torrent_module.File = undefined,
    paths: [1]@import("../bencode.zig").Span = undefined,
    source: [128]u8 = undefined,
    path: [4096]u8 = undefined,
    monitor: @import("seed_monitor.zig").Monitor = .{},

    fn torrent(self: *RelayFixture, io: Io) !torrent_module.Torrent {
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash("abc", &hash, .{});
        const text = try std.fmt.bufPrint(
            &self.source,
            "d4:infod6:lengthi3e4:name4:data12:piece lengthi3e6:pieces20:{s}ee",
            .{&hash},
        );
        const file = try self.temporary.dir.createFile(io, "source", .{});
        defer file.close(io);
        try file.writeStreamingAll(io, "abc");
        return torrent_module.parse(text, .{
            .nodes = self.workspace.begin_startup(),
            .files = &self.files,
            .path_components = &self.paths,
        });
    }

    fn source_path(self: *RelayFixture, io: Io) ![]const u8 {
        var parent: [4096]u8 = undefined;
        const length = try self.temporary.dir.realPath(io, &parent);
        return std.fmt.bufPrint(&self.path, "{s}/source", .{parent[0..length]});
    }

    fn address(self: *RelayFixture, io: Io) !Io.net.IpAddress {
        for (0..3000) |_| {
            if (self.monitor.snapshot().bound_address) |bound| return bound;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.TestStartTimeout;
    }
};

test "seed relay: a uTP seed publishes holepunch PEX and relays a rendezvous to both peers" {
    const io = testing_io;
    const seed = RelayFixture.seed;
    var fixture: RelayFixture = .{
        .workspace = try std.testing.allocator.create(seed.Workspace),
        .temporary = std.testing.tmpDir(.{}),
    };
    defer std.testing.allocator.destroy(fixture.workspace);
    defer fixture.temporary.cleanup();
    const peer_stats = @import("peer_stats.zig");
    const table = try std.testing.allocator.create(peer_stats.Table);
    defer std.testing.allocator.destroy(table);
    const table_storage = try std.testing.allocator.create(peer_stats.Storage);
    defer std.testing.allocator.destroy(table_storage);
    @import("../io/in_place.zig").assign_defaults(peer_stats.Table, table);
    @import("../io/in_place.zig").assign_defaults(peer_stats.Storage, table_storage);
    table.bind(table_storage);
    table.reset(.{});
    const torrent = try fixture.torrent(io);
    var task = try io.concurrent(seed.serve_with_workspace, .{ io, torrent, seed.Options{
        .transport = .utp,
        .address = .{ .ip4 = .loopback(0) },
        .source_path = try fixture.source_path(io),
        .persistent = true,
        .connections_limit = 2,
        .peer_timeout_ms = 5000,
        .monitor = &fixture.monitor,
        .peer_stats = table,
    }, fixture.workspace });
    defer _ = task.cancel(io) catch {};
    const seed_address = try fixture.address(io);
    const utp = @import("../net/utp/stream.zig");
    const transports = try std.testing.allocator.create([2]utp.Workspace);
    defer std.testing.allocator.destroy(transports);
    const layout: wire.Layout = .{
        .piece_count = 1,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 3,
    };
    var initiator: RelayTestPeer = .{ .workspace = &transports[0], .layout = layout };
    var target: RelayTestPeer = .{ .workspace = &transports[1], .layout = layout };
    try initiator.open(io, seed_address, torrent.info_hash);
    defer initiator.stream.deinit();
    try target.open(io, seed_address, torrent.info_hash);
    defer target.stream.deinit();
    var buffer: [512]u8 = undefined;
    const remote = try expect_holepunch_pex(&initiator, target.endpoint(), &buffer);
    var rendezvous: [holepunch.message.payload_bytes_max]u8 = undefined;
    try initiator.channel().send(.{ .extended = .{
        .id = remote.holepunch_id,
        .payload = try holepunch.message.encode(.{
            .kind = .rendezvous,
            .endpoint = target.endpoint(),
        }, &rendezvous),
    } });
    const to_initiator = try holepunch.message.decode(try initiator.await_extended(7, &buffer));
    try std.testing.expectEqual(holepunch.message.Kind.connect, to_initiator.kind);
    try std.testing.expect(to_initiator.endpoint.eql(&target.endpoint()));
    const to_target = try holepunch.message.decode(try target.await_extended(7, &buffer));
    try std.testing.expectEqual(holepunch.message.Kind.connect, to_target.kind);
    try std.testing.expect(to_target.endpoint.eql(&initiator.endpoint()));
    try expect_incoming_utp_peers(io, table);
}

fn expect_incoming_utp_peers(io: Io, table: *@import("peer_stats.zig").Table) !void {
    const peer_stats = @import("peer_stats.zig");
    var peers: [peer_stats.peers_max]peer_stats.Info = undefined;
    const tracked = table.snapshot(io, 0, &peers);
    try std.testing.expectEqual(@as(usize, 2), tracked.len);
    for (tracked) |info| {
        try std.testing.expect(info.incoming());
        try std.testing.expect(info.flags & peer_stats.Flags.utp_socket != 0);
        try std.testing.expect(info.flags & peer_stats.Flags.supports_extensions != 0);
        try std.testing.expectEqual(peer_stats.Source.incoming, info.source);
    }
}
