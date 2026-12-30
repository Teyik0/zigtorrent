const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const message = @import("message.zig");
const identity = @import("identity.zig");
const candidates_module = @import("candidates.zig");
const Resend = @import("resend.zig").Resend;
const RefusingSend = @import("resend.zig").RefusingSend;
const udp_send = @import("../net/udp_send.zig");

pub const nodes_max = candidates_module.nodes_max;
pub const peers_max = candidates_module.peers_max;
pub const queries_in_flight_max = candidates_module.queries_in_flight_max;
pub const packets_max = 256;
pub const Workspace = struct {
    candidates: candidates_module.Candidates = .{},
    packet: [message.packet_bytes_max]u8 = undefined,
    parser_nodes: [message.packet_bytes_max / 2 + 1]bencode.Node = undefined,
    contacts: [nodes_max]message.Contact = undefined,
    peers: [peers_max]Io.net.IpAddress = undefined,
};
pub const Token = struct {
    bytes: [message.token_bytes_max]u8 = undefined,
    len: u16 = 0,
    valid: bool = false,
};

pub const Options = struct {
    bootstrap: Io.net.IpAddress,
    info_hash: [20]u8,
    node_id: [20]u8,
    deadline_ms: i64,
    timeout_ms: u32,
    tokens: ?*[nodes_max]Token = null,
    transaction_seed: ?u32 = null,
};

pub fn get_peers(io: Io, options: Options, workspace: *Workspace) ![]const Io.net.IpAddress {
    if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
    try message.validate_address(options.bootstrap);
    if (now_ms(io) >= options.deadline_ms) return error.Timeout;
    const local: Io.net.IpAddress = switch (options.bootstrap) {
        .ip4 => .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
        .ip6 => .{ .ip6 = .{ .bytes = @splat(0), .port = 0 } },
    };
    const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    return get_peers_with_socket(io, options, socket, workspace);
}

pub fn get_peers_with_socket(
    io: Io,
    options: Options,
    socket: Io.net.Socket,
    workspace: *Workspace,
) ![]const Io.net.IpAddress {
    if (options.timeout_ms == 0 or options.timeout_ms > 60000) return error.InvalidTimeout;
    try message.validate_address(options.bootstrap);
    if (std.meta.activeTag(socket.address) != std.meta.activeTag(options.bootstrap)) {
        return error.AddressFamilyUnsupported;
    }
    if (now_ms(io) >= options.deadline_ms) return error.Timeout;
    workspace.candidates = .{};
    if (options.tokens) |tokens| tokens.* = @splat(.{});
    try workspace.candidates.add(options.bootstrap, null);
    var entropy: [4]u8 = undefined;
    io.random(&entropy);
    var search = Search{
        .io = io,
        .socket = socket,
        .options = options,
        .workspace = workspace,
        .transaction_seed = options.transaction_seed orelse std.mem.readInt(u32, &entropy, .big),
    };
    try search.run();
    const candidates = &workspace.candidates;
    if (candidates.peers_len != 0) return candidates.peers[0..candidates.peers_len];
    return if (now_ms(io) >= options.deadline_ms) error.Timeout else error.NoPeers;
}

const Search = struct {
    io: Io,
    socket: Io.net.Socket,
    options: Options,
    workspace: *Workspace,
    transaction_seed: u32,
    packets: u32 = 0,

    fn run(self: *Search) !void {
        const candidates = &self.workspace.candidates;
        var resend: Resend = .start(now_ms(self.io));
        while (now_ms(self.io) < self.options.deadline_ms) {
            try self.io.checkCancel();
            candidates.expire(now_ms(self.io));
            if (self.bootstrap_silent() and resend.due(now_ms(self.io))) try self.send_again(0);
            while (try candidates.take(self.options.info_hash, .{
                .now_ms = now_ms(self.io),
                .timeout_ms = self.options.timeout_ms,
                .transaction_seed = self.transaction_seed,
            })) |index| try self.send(index);
            if (candidates.active == 0) return;
            if (self.packets == packets_max) return error.TooManyPackets;
            var finish_ms = candidates.next_deadline(self.options.deadline_ms);
            if (self.bootstrap_silent()) finish_ms = @min(finish_ms, resend.next_ms);
            const packet = self.socket.receiveTimeout(self.io, &self.workspace.packet, deadline(
                finish_ms,
            )) catch |err| {
                if (err == error.Timeout) continue;
                if (peer_failure(err)) {
                    try self.count_packet();
                    continue;
                }
                return err;
            };
            try self.count_packet();
            if (packet.flags.trunc) continue;
            try self.receive(packet.from, packet.data);
        }
    }

    fn bootstrap_silent(self: *const Search) bool {
        const record = self.workspace.candidates.records[0];
        return record.status == .active and record.id == null;
    }

    fn count_packet(self: *Search) !void {
        if (self.packets >= packets_max) return error.TooManyPackets;
        self.packets += 1;
    }

    fn send(self: *Search, index: u8) !void {
        self.transmit(index) catch |err| {
            if (!peer_failure(err)) return err;
            self.workspace.candidates.finish(index, false);
        };
    }

    fn send_again(self: *Search, index: u8) !void {
        self.transmit(index) catch |err| if (!peer_failure(err)) return err;
    }

    fn transmit(self: *Search, index: u8) !void {
        const record = self.workspace.candidates.records[index];
        var output: [256]u8 = undefined;
        const request = try message.encode_query(.{
            .id = self.options.node_id,
            .info_hash = self.options.info_hash,
            .transaction = record.transaction,
            .ipv6 = self.options.bootstrap == .ip6,
        }, &output);
        return udp_send.send(self.io, &self.socket, &record.address, request, deadline(@min(
            record.deadline_ms,
            self.options.deadline_ms,
        )));
    }

    fn receive(self: *Search, address: Io.net.IpAddress, source: []const u8) !void {
        const candidates = &self.workspace.candidates;
        if (!candidates.expected_source(address)) return;
        const parsed = message.envelope(source, &self.workspace.parser_nodes) catch return;
        const index = candidates.matches(address, parsed.transaction) orelse return;
        const finish_ms = @min(candidates.records[index].deadline_ms, self.options.deadline_ms);
        if (now_ms(self.io) >= finish_ms) {
            candidates.finish(index, false);
            return;
        }
        const response = message.decode(parsed, .{
            .contacts = &self.workspace.contacts,
            .peers = &self.workspace.peers,
        }) catch |err| {
            if (err == error.UnexpectedDhtMessage) return;
            candidates.finish(index, false);
            return;
        };
        if (response == .failure) {
            candidates.finish(index, false);
            return;
        }
        const value = response.success;
        const expected = candidates.records[index].id;
        if (std.mem.eql(u8, &value.id, &self.options.node_id) or
            (expected != null and !std.mem.eql(u8, &expected.?, &value.id)))
        {
            candidates.finish(index, false);
            return;
        }
        const compliant = compliant_identity(address, value.id);
        if (self.options.tokens) |tokens| {
            const token = &tokens[index];
            token.* = .{};
            if (compliant) {
                @memcpy(token.bytes[0..value.token.len], value.token);
                token.len = @intCast(value.token.len);
                token.valid = true;
            }
        }
        candidates.records[index].id = value.id;
        candidates.finish(index, compliant);
        for (value.peers) |peer| {
            if (candidates.peers_len == peers_max) break;
            try candidates.add_peer(peer);
        }
        for (value.contacts) |contact| {
            if (std.meta.activeTag(contact.address) != std.meta.activeTag(self.options.bootstrap)) {
                continue;
            }
            if (std.mem.eql(u8, &contact.id, &self.options.node_id)) continue;
            if (candidates.len == nodes_max) break;
            try candidates.add(contact.address, contact.id);
        }
    }
};

fn compliant_identity(address: Io.net.IpAddress, id: [20]u8) bool {
    identity.validate(.{ .address = address, .id = id }) catch return false;
    return true;
}

fn peer_failure(err: anyerror) bool {
    return switch (err) {
        error.Timeout,
        error.ConnectionRefused,
        error.PortUnreachable,
        error.HostUnreachable,
        error.NetworkUnreachable,
        error.NetworkDown,
        => true,
        else => false,
    };
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn deadline(finish_ms: i64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
}

const TestTracker = struct {
    socket: Io.net.Socket,
    found: bool,
    lost_packets: u8 = 0,

    fn serve(self: *TestTracker, io: Io) !void {
        var packet: [256]u8 = undefined;
        for (0..self.lost_packets) |_|
            _ = try self.socket.receiveTimeout(io, &packet, deadline(now_ms(io) + 2000));
        const request = try self.socket.receiveTimeout(io, &packet, deadline(now_ms(io) + 2000));
        var nodes: [64]bencode.Node = undefined;
        const parsed = try message.envelope(request.data, &nodes);
        const readonly_index = parsed.tree.get(parsed.tree.root_index, "ro") orelse
            return error.MissingReadonly;
        const readonly = parsed.tree.get_node(readonly_index) orelse return error.MissingReadonly;
        try std.testing.expectEqual(@as(i64, 1), readonly.data.integer);
        var response: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&response);
        try writer.writeAll("d1:rd2:id20:abcdefghijklmnopqrst");
        try writer.writeAll(if (self.found)
            "5:token5:owned6:valuesl6:\x7f\x00\x00\x01\x04\xd2e"
        else
            "5:nodes0:5:token5:owned");
        try writer.writeAll("e1:t4:");
        try writer.writeAll(parsed.transaction);
        try writer.writeAll("1:y1:re");
        try self.socket.sendTimeout(
            io,
            &request.from,
            writer.buffered(),
            deadline(now_ms(io) + 1000),
        );
    }
};

test "DHT lookup: readonly UDP query finds peers or terminates an empty search" {
    const io = testing_io;
    for ([_]bool{ true, false }) |found| {
        var remote = TestTracker{
            .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
                .mode = .dgram,
                .protocol = .udp,
            }),
            .found = found,
        };
        defer remote.socket.close(io);
        var future = try io.concurrent(TestTracker.serve, .{ &remote, io });
        defer _ = future.cancel(io) catch {};
        var workspace: Workspace = undefined;
        in_place.assign_defaults(Workspace, &workspace);
        var tokens: [nodes_max]Token = @splat(.{});
        const options = Options{
            .tokens = &tokens,
            .bootstrap = remote.socket.address,
            .info_hash = @splat(2),
            .node_id = @splat(3),
            .deadline_ms = now_ms(io) + 2000,
            .timeout_ms = 1000,
        };
        if (found) {
            const result = try get_peers(io, options, &workspace);
            try std.testing.expectEqual(@as(usize, 1), result.len);
            try std.testing.expectEqual(@as(u16, 1234), result[0].getPort());
        } else try std.testing.expectError(error.NoPeers, get_peers(io, options, &workspace));
        try future.await(io);
        @memset(&workspace.packet, 0xa5);
        try std.testing.expect(tokens[0].valid);
        try std.testing.expectEqualStrings("owned", tokens[0].bytes[0..tokens[0].len]);
    }
}

test "DHT lookup: a lost first query is sent again before the lookup ends" {
    const io = testing_io;
    var remote = TestTracker{
        .socket = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).bind(io, .{
            .mode = .dgram,
            .protocol = .udp,
        }),
        .found = true,
        .lost_packets = 2,
    };
    defer remote.socket.close(io);
    var future = try io.concurrent(TestTracker.serve, .{ &remote, io });
    defer _ = future.cancel(io) catch {};
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    const peers = try get_peers(io, .{
        .bootstrap = remote.socket.address,
        .info_hash = @splat(2),
        .node_id = @splat(3),
        .deadline_ms = now_ms(io) + 5000,
        .timeout_ms = 5000,
    }, &workspace);
    try std.testing.expectEqual(@as(usize, 1), peers.len);
    try future.await(io);
}

test "DHT lookup: a refused repeat keeps the first query pending" {
    var refusing: RefusingSend = .{ .now_ms = 1000 };
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1234) };
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try workspace.candidates.add(address, null);
    _ = try workspace.candidates.take(@splat(0), .{
        .now_ms = 1000,
        .timeout_ms = 1000,
        .transaction_seed = 1,
    });
    var search = Search{
        .io = refusing.io(),
        .socket = .{ .handle = undefined, .address = address },
        .options = .{
            .bootstrap = address,
            .info_hash = @splat(0),
            .node_id = @splat(0),
            .deadline_ms = 2000,
            .timeout_ms = 1000,
        },
        .workspace = &workspace,
        .transaction_seed = 1,
    };
    try search.send_again(0);
    try std.testing.expect(search.bootstrap_silent());
    try search.send(0);
    try std.testing.expectEqual(.failed, workspace.candidates.records[0].status);
}

test "DHT lookup: a query refused for lack of system buffers expires instead of failing" {
    const testing = @import("../io/testing.zig");
    var refusal: testing.SendRefusal = undefined;
    const io = refusal.install(testing_io, .{ .period = 1 });
    defer refusal.uninstall();
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const remote = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer remote.close(io);
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    try std.testing.expectError(error.NoPeers, get_peers(io, .{
        .bootstrap = remote.address,
        .info_hash = @splat(2),
        .node_id = @splat(3),
        .deadline_ms = now_ms(io) + 5000,
        .timeout_ms = 50,
    }, &workspace));
    try std.testing.expectEqual(@as(u32, 1), refusal.refused_count());
}

test "DHT lookup: a matching packet cannot revive an expired request" {
    const io = testing_io;
    var workspace: Workspace = undefined;
    in_place.assign_defaults(Workspace, &workspace);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1234) };
    try workspace.candidates.add(address, null);
    const now = now_ms(io);
    const index = (try workspace.candidates.take(@splat(0), .{
        .now_ms = now - 100,
        .timeout_ms = 1,
        .transaction_seed = 0x74657374,
    })).?;
    var search = Search{
        .io = io,
        .socket = undefined,
        .options = .{
            .bootstrap = address,
            .info_hash = @splat(0),
            .node_id = @splat(0),
            .deadline_ms = now + 1000,
            .timeout_ms = 1000,
        },
        .workspace = &workspace,
        .transaction_seed = 0,
    };
    try search.receive(address, "d1:rd2:id20:abcdefghijklmnopqrst5:token0:" ++
        "6:valuesl6:\x7f\x00\x00\x01\x04\xd2ee1:t4:test1:y1:re");
    try std.testing.expectEqual(.failed, workspace.candidates.records[index].status);
    try std.testing.expectEqual(@as(u8, 0), workspace.candidates.peers_len);
    try std.testing.expectEqual(@as(u8, 0), workspace.candidates.active);
}

const IdentityFixture = struct {
    workspace: Workspace = .{},
    tokens: [nodes_max]Token = @splat(.{}),
    search: Search = undefined,

    fn init(self: *IdentityFixture, address: Io.net.IpAddress, expected: ?[20]u8) !void {
        const io = testing_io;
        const now = now_ms(io);
        in_place.assign_defaults(@TypeOf(self.*), self);
        try self.workspace.candidates.add(address, expected);
        _ = try self.workspace.candidates.take(@splat(0), .{
            .now_ms = now,
            .timeout_ms = 10000,
            .transaction_seed = 0x74657374,
        });
        self.search = .{
            .io = io,
            .socket = undefined,
            .options = .{
                .bootstrap = address,
                .info_hash = @splat(0),
                .node_id = @splat(0),
                .deadline_ms = now + 10000,
                .timeout_ms = 10000,
                .tokens = &self.tokens,
            },
            .workspace = &self.workspace,
            .transaction_seed = 0,
        };
    }

    fn receive(self: *IdentityFixture, id: [20]u8) !void {
        const address = self.workspace.candidates.records[0].address;
        var output: [512]u8 = undefined;
        var writer: Io.Writer = .fixed(&output);
        try writer.writeAll("d1:rd2:id20:");
        try writer.writeAll(&id);
        try writer.writeAll(if (address == .ip6) "6:nodes638:" else "5:nodes26:");
        const contact_id: [20]u8 = @splat(9);
        try writer.writeAll(&contact_id);
        switch (address) {
            .ip4 => |value| try writer.writeAll(&value.bytes),
            .ip6 => |value| try writer.writeAll(&value.bytes),
        }
        try writer.writeAll("\x00\x01");
        try writer.writeAll("5:token5:owned6:valuesl6:\x7f\x00\x00\x01\x04\xd2ee1:t4:");
        try writer.writeAll(&self.workspace.candidates.records[0].transaction);
        try writer.writeAll("1:y1:re");
        try self.search.receive(address, writer.buffered());
    }
};

test "DHT lookup: BEP42 invalid public IDs keep peers and contacts but cannot supply tokens" {
    for ([_][]const u8{ "124.31.75.21:1234", "[2001:4860:4860::8888]:1234" }) |source| {
        const address = try Io.net.IpAddress.parseLiteral(source);
        for ([_]bool{ false, true }) |compliant| {
            var id = identity.create(.{ .address = address, .random = @splat(4) });
            if (!compliant) id[0] ^= 1;
            var fixture: IdentityFixture = undefined;
            in_place.assign_defaults(IdentityFixture, &fixture);
            try fixture.init(address, id);
            fixture.tokens[0] = .{ .valid = true, .len = 5 };
            try fixture.receive(id);
            const candidates = &fixture.workspace.candidates;
            try std.testing.expectEqual(compliant, fixture.tokens[0].valid);
            try std.testing.expectEqual(@as(u16, if (compliant) 5 else 0), fixture.tokens[0].len);
            if (compliant) {
                try std.testing.expectEqual(.done, candidates.records[0].status);
                try std.testing.expectEqualStrings("owned", fixture.tokens[0].bytes[0..5]);
            } else try std.testing.expectEqual(.failed, candidates.records[0].status);
            try std.testing.expectEqual(@as(u8, 0), candidates.active);
            try std.testing.expectEqual(@as(u8, 1), candidates.peers_len);
            try std.testing.expectEqual(@as(u16, 1234), candidates.peers[0].getPort());
            try std.testing.expectEqual(@as(u8, 2), candidates.len);
            try std.testing.expectEqual(.queued, candidates.records[1].status);
            const expected_contact_id: [20]u8 = @splat(9);
            const received_contact_id = candidates.records[1].id.?;
            try std.testing.expectEqualSlices(u8, &expected_contact_id, &received_contact_id);
        }
    }
}

test "DHT lookup: BEP42 validation never overrides the expected node ID guard" {
    const address = try Io.net.IpAddress.parseLiteral("124.31.75.21:1234");
    const id = identity.create(.{ .address = address, .random = @splat(4) });
    var other = id;
    other[3] ^= 1;
    var fixture: IdentityFixture = undefined;
    in_place.assign_defaults(IdentityFixture, &fixture);
    try fixture.init(address, other);
    try fixture.receive(id);
    try std.testing.expect(!fixture.tokens[0].valid);
    try std.testing.expectEqual(.failed, fixture.workspace.candidates.records[0].status);
    try std.testing.expectEqual(@as(u8, 0), fixture.workspace.candidates.peers_len);
    try std.testing.expectEqual(@as(u8, 1), fixture.workspace.candidates.len);
}

test "DHT lookup: local IPv4 and IPv6 policies retain legacy token interoperability" {
    for ([_][]const u8{
        "127.0.0.1:1234", "[::1]:1234", "[fc00::1]:1234", "[fe80::1]:1234",
    }) |source| {
        const address = try Io.net.IpAddress.parseLiteral(source);
        const id: [20]u8 = @splat(6);
        var fixture: IdentityFixture = undefined;
        in_place.assign_defaults(IdentityFixture, &fixture);
        try fixture.init(address, id);
        try fixture.receive(id);
        try std.testing.expect(fixture.tokens[0].valid);
        try std.testing.expectEqual(.done, fixture.workspace.candidates.records[0].status);
        try std.testing.expectEqual(@as(u8, 1), fixture.workspace.candidates.peers_len);
    }
}

test "DHT lookup: an oversized values list is truncated and never aborts the lookup" {
    const address = try Io.net.IpAddress.parseLiteral("127.0.0.1:1234");
    var fixture: IdentityFixture = undefined;
    in_place.assign_defaults(IdentityFixture, &fixture);
    try fixture.init(address, @splat(6));
    const values_len = peers_max + 36;
    var output: [1400]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const id: [20]u8 = @splat(6);
    try writer.writeAll("d1:rd2:id20:");
    try writer.writeAll(&id);
    try writer.writeAll("5:token1:k6:valuesl");
    for (0..values_len) |index| {
        try writer.writeAll("6:\x7f\x00\x00\x01");
        var port: [2]u8 = undefined;
        std.mem.writeInt(u16, &port, @intCast(2000 + index), .big);
        try writer.writeAll(&port);
    }
    try writer.writeAll("ee1:t4:");
    try writer.writeAll(&fixture.workspace.candidates.records[0].transaction);
    try writer.writeAll("1:y1:re");
    try fixture.search.receive(address, writer.buffered());
    const candidates = &fixture.workspace.candidates;
    try std.testing.expectEqual(.done, candidates.records[0].status);
    try std.testing.expectEqual(@as(u8, peers_max), candidates.peers_len);
}
