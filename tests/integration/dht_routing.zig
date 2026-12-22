const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const process = @import("process.zig");
const wire = @import("dht_server.zig");
const Session = wire.Session;
const Query = wire.Query;

const Topology = struct {
    a: Session,
    b: Session,
    c: Session,

    fn init(self: *Topology, ipv6: bool) !void {
        try self.a.init(ipv6, 15000);
        errdefer self.a.deinit();
        try self.c.init_with_bootstrap(ipv6, 15000, self.a.address);
        errdefer self.c.deinit();
        const c_id = try identity(&self.c);
        try await_contact(&self.a, c_id, self.c.address);
        try self.b.init_with_bootstrap(ipv6, 15000, self.a.address);
        errdefer self.b.deinit();
        try await_contact(&self.b, c_id, self.c.address);
    }

    fn deinit(self: *Topology) void {
        self.b.deinit();
        self.c.deinit();
        self.a.deinit();
    }
};

fn identity(session: *Session) ![20]u8 {
    _ = try session.success(try session.query(.{ .method = .ping }));
    return session.node_id orelse error.MissingNodeIdentity;
}

fn nodes(reply: []const u8, ipv6: bool) ![]const u8 {
    const encoded = try wire.bytes_field(reply, if (ipv6) "nodes6" else "nodes");
    const stride: usize = if (ipv6) 38 else 26;
    if (encoded.len % stride != 0) return error.InvalidCompactNodes;
    return encoded;
}

fn contains_contact(encoded: []const u8, id: [20]u8, address: Io.net.IpAddress) !bool {
    var buffer: [18]u8 = undefined;
    const endpoint = try wire.compact(address, &buffer);
    const stride = 20 + endpoint.len;
    var offset: usize = 0;
    while (offset < encoded.len) : (offset += stride) {
        const contact = encoded[offset..][0..stride];
        if (!std.mem.eql(u8, contact[0..20], &id)) continue;
        try std.testing.expectEqualSlices(u8, endpoint, contact[20..]);
        return true;
    }
    return false;
}

fn find(session: *Session, target: [20]u8) ![]const u8 {
    const reply = try session.success(try session.query(.{
        .method = .find_node,
        .target = target,
    }));
    return nodes(reply, session.address == .ip6);
}

fn await_contact(session: *Session, id: [20]u8, address: Io.net.IpAddress) !void {
    for (0..16) |_| {
        if (try contains_contact(try find(session, id), id, address)) return;
        try testing_io.sleep(.fromMilliseconds(250), .awake);
    }
    return error.DhtRoutingDidNotConverge;
}

fn referral(ipv6: bool) !void {
    var topology: Topology = undefined;
    try topology.init(ipv6);
    defer topology.deinit();
    const c_id = try identity(&topology.c);
    const contacts = try find(&topology.b, c_id);
    try std.testing.expect(try contains_contact(contacts, c_id, topology.c.address));
    try std.testing.expectEqualSlices(u8, &c_id, contacts[0..20]);
    const reply = try topology.b.success(try topology.b.query(.{
        .method = .get_peers,
        .want = .both,
    }));
    try std.testing.expect((try wire.field(reply, "values")) == null);
    try std.testing.expect(try contains_contact(
        try nodes(reply, ipv6),
        c_id,
        topology.c.address,
    ));
    try std.testing.expectEqual(@as(usize, 0), (try nodes(reply, !ipv6)).len);
}

test "integration DHT routing: correlated IPv4 bootstrap exposes actual nearest referral" {
    try referral(false);
}

test "integration DHT routing: correlated IPv6 bootstrap exposes actual nearest referral" {
    try referral(true);
}

test "integration DHT routing: read-only observation is never inserted" {
    var session: Session = undefined;
    try session.init(false, 3000);
    defer session.deinit();
    const id = try identity(&session);
    for (0..3) |_| {
        try std.testing.expectEqual(@as(usize, 0), (try find(&session, id)).len);
        try testing_io.sleep(.fromMilliseconds(250), .awake);
    }
}

fn spoof_reply(
    socket: Io.net.Socket,
    destination: Io.net.IpAddress,
    transaction: []const u8,
    id: [20]u8,
) !void {
    var bytes: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    try writer.writeAll("d1:rd2:id20:");
    try writer.writeAll(&id);
    try writer.print("e1:t{d}:", .{transaction.len});
    try writer.writeAll(transaction);
    try writer.writeAll("1:y1:re");
    try socket.sendTimeout(
        testing_io,
        &destination,
        writer.buffered(),
        network.deadline(testing_io, 1000),
    );
}

fn poison(session: *Session) !void {
    const io = testing_io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const candidate = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer candidate.close(io);
    const impostor = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer impostor.close(io);
    var request: [512]u8 = undefined;
    const query: Query = .{ .method = .ping, .read_only = false };
    const encoded = try wire.encode(query, session.state.data.info_hash, &request);
    try candidate.sendTimeout(io, &session.address, encoded, network.deadline(io, 1000));
    var response: [4096]u8 = undefined;
    for (0..3) |_| {
        const packet = try candidate.receiveTimeout(io, &response, network.deadline(io, 1000));
        try std.testing.expect(packet.from.eql(&session.address));
        if (!std.mem.eql(u8, try wire.bytes_field(packet.data, "y"), "q")) continue;
        try std.testing.expectEqualStrings("ping", try wire.bytes_field(packet.data, "q"));
        const transaction = try wire.bytes_field(packet.data, "t");
        try spoof_reply(impostor, session.address, transaction, @splat('N'));
        try spoof_reply(candidate, session.address, "unmatched", @splat('N'));
        try spoof_reply(candidate, session.address, transaction, @splat('X'));
        return;
    }
    return error.MissingAdmissionProbe;
}

test "integration DHT routing: uncorrelated source transaction identity never admit a node" {
    var session: Session = undefined;
    try session.init(false, 5000);
    defer session.deinit();
    try poison(&session);
    try testing_io.sleep(.fromMilliseconds(2250), .awake);
    try std.testing.expectEqual(@as(usize, 0), (try find(&session, @splat('N'))).len);
    try std.testing.expectEqual(@as(usize, 0), (try find(&session, @splat('X'))).len);
}

fn invalid_bootstrap(
    address: []const u8,
    bootstrap: []const u8,
    expected: []const u8,
) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const result = try state.invoke(&.{ "dht-serve", address, "300", bootstrap });
    try context.expect_result(result, expected);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
}

test "integration DHT routing: invalid bootstrap rejects before readiness" {
    try invalid_bootstrap("127.0.0.1:0", "not-an-address", "InvalidAddress");
    try invalid_bootstrap("127.0.0.1:0", "127.0.0.1:0", "InvalidPort");
    try invalid_bootstrap("127.0.0.1:0", "224.0.0.1:12345", "InvalidDhtAddress");
    try invalid_bootstrap("127.0.0.1:0", "0.0.0.0:12345", "InvalidDhtAddress");
}

test "integration DHT routing: bootstrap address family mismatch rejects before readiness" {
    try invalid_bootstrap("127.0.0.1:0", "[::1]:12345", "AddressFamilyUnsupported");
}

fn await_peer(session: *Session, expected: Io.net.IpAddress) !void {
    for (0..16) |_| {
        const reply = try session.success(try session.query(.{ .method = .get_peers }));
        const encoded = (try wire.field(reply, "values")) orelse {
            try testing_io.sleep(.fromMilliseconds(250), .awake);
            continue;
        };
        try std.testing.expect(encoded[0] == 'l' and encoded[encoded.len - 1] == 'e');
        var offset: usize = 1;
        const actual = try wire.string(encoded, &offset);
        var buffer: [18]u8 = undefined;
        try std.testing.expectEqualSlices(u8, try wire.compact(expected, &buffer), actual);
        try std.testing.expectEqual(encoded.len - 1, offset);
        return;
    }
    return error.DhtPeerNotPublished;
}

test "integration DHT routing: B follows referrals to announced peers and flushes" {
    const io = testing_io;
    var a: Session = undefined;
    try a.init(false, 15000);
    defer a.deinit();
    var c: Session = undefined;
    try c.init_with_bootstrap(false, 15000, a.address);
    defer c.deinit();
    const c_id = try identity(&c);
    try await_contact(&a, c_id, c.address);
    const state = &c.state;
    try state.write("source", &state.data.data);
    var bootstrap: [128]u8 = undefined;
    const seed_bootstrap = try std.fmt.bufPrint(&bootstrap, "{f}", .{c.address});
    var seeder = try state.spawn(&.{
        "seed-dht", "data.torrent", "127.0.0.1:0", "source", seed_bootstrap, "6000", "3",
    });
    defer seeder.kill(io);
    var ready: [128]u8 = undefined;
    const seed_address = try context.ready(&seeder, &ready);
    try await_peer(&c, seed_address);
    var b: Session = undefined;
    try b.init_with_bootstrap(false, 15000, a.address);
    defer b.deinit();
    try await_contact(&b, c_id, c.address);
    const reply = try b.success(try b.query(.{ .method = .get_peers }));
    try std.testing.expect((try wire.field(reply, "values")) == null);
    const hash = std.fmt.bytesToHex(state.data.info_hash, .lower);
    var uri_buffer: [128]u8 = undefined;
    const uri = try std.fmt.bufPrint(&uri_buffer, "magnet:?xt=urn:btih:{s}", .{hash});
    var lookup_buffer: [128]u8 = undefined;
    const lookup = try std.fmt.bufPrint(&lookup_buffer, "{f}", .{b.address});
    const downloaded = try state.invoke(&.{
        "magnet-dht", uri, lookup, "download", context.transfer_ms,
    });
    try context.expect_result(downloaded, null);
    try state.expect_file("download", &state.data.data);
    const seeded = try process.finish(io, &seeder, 8000, &state.stdout, &state.stderr);
    try context.expect_result(seeded, "Timeout");
    errdefer std.debug.print("seed stdout: {s}\nseed stderr: {s}\n", .{
        seeded.stdout, seeded.stderr,
    });
    try std.testing.expect(std.mem.indexOf(u8, seeded.stdout, "announces: 2") != null);
}

const RestartPeer = struct {
    socket: Io.net.Socket,
    server: Io.net.IpAddress,
    response: [4096]u8 = undefined,
    find_queries: u8 = 0,

    fn init(server: Io.net.IpAddress) !RestartPeer {
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{
            .socket = try local.bind(testing_io, .{ .mode = .dgram, .protocol = .udp }),
            .server = server,
        };
    }

    fn observe(self: *RestartPeer, id: [20]u8) !void {
        var bytes: [512]u8 = undefined;
        const query: Query = .{ .method = .ping, .read_only = false, .id = id };
        const packet = try wire.encode(query, @splat(0), &bytes);
        try self.socket.sendTimeout(
            testing_io,
            &self.server,
            packet,
            network.deadline(testing_io, 1000),
        );
    }

    fn request(self: *RestartPeer, method: []const u8) ![]const u8 {
        const io = testing_io;
        const timeout = network.deadline(io, 1500);
        for (0..3) |_| {
            const packet = try self.socket.receiveTimeout(io, &self.response, timeout);
            try std.testing.expect(packet.from.eql(&self.server));
            try std.testing.expect(!packet.flags.trunc);
            const kind = try wire.bytes_field(packet.data, "y");
            if (std.mem.eql(u8, kind, "r")) {
                try std.testing.expectEqualStrings("tx", try wire.bytes_field(packet.data, "t"));
                continue;
            }
            try std.testing.expectEqualStrings("q", kind);
            try std.testing.expectEqualStrings(method, try wire.bytes_field(packet.data, "q"));
            if (std.mem.eql(u8, method, "find_node")) self.find_queries += 1;
            return wire.bytes_field(packet.data, "t");
        }
        return error.MissingRestartProbe;
    }

    fn respond(self: *RestartPeer, method: []const u8, id: [20]u8) !void {
        const transaction = try self.request(method);
        var bytes: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&bytes);
        try writer.writeAll("d1:rd2:id20:");
        try writer.writeAll(&id);
        if (std.mem.eql(u8, method, "find_node")) try writer.writeAll("5:nodes0:");
        try writer.print("e1:t{d}:", .{transaction.len});
        try writer.writeAll(transaction);
        try writer.writeAll("1:y1:re");
        try self.socket.sendTimeout(
            testing_io,
            &self.server,
            writer.buffered(),
            network.deadline(testing_io, 1000),
        );
    }
};

fn await_absent(session: *Session, id: [20]u8, address: Io.net.IpAddress) !void {
    for (0..12) |_| {
        if (!try contains_contact(try find(session, id), id, address)) return;
        try testing_io.sleep(.fromMilliseconds(250), .awake);
    }
    return error.UnresponsiveNodeStillPublished;
}

test "integration DHT routing: restarted BAD endpoint is probed and admits its new identity" {
    const io = testing_io;
    var session: Session = undefined;
    try session.init(false, 9000);
    defer session.deinit();
    var peer = try RestartPeer.init(session.address);
    defer peer.socket.close(io);
    const endpoint = peer.socket.address;
    const old_id: [20]u8 = @splat('O');
    const new_id: [20]u8 = @splat('R');
    try peer.observe(old_id);
    try peer.respond("ping", old_id);
    try await_contact(&session, old_id, endpoint);
    _ = try peer.request("find_node");
    _ = try peer.request("find_node");
    try std.testing.expectEqual(@as(u8, 2), peer.find_queries);
    try await_absent(&session, old_id, endpoint);
    try peer.observe(new_id);
    try peer.respond("ping", new_id);
    try peer.respond("find_node", new_id);
    try std.testing.expectEqual(@as(u8, 3), peer.find_queries);
    try await_contact(&session, new_id, endpoint);
    const contacts = try find(&session, old_id);
    try std.testing.expect(!try contains_contact(contacts, old_id, endpoint));
    try std.testing.expect(try contains_contact(contacts, new_id, endpoint));
    try std.testing.expectEqual(@as(usize, 26), contacts.len);
}
