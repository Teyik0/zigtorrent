const std = @import("std");
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const process = @import("process.zig");
const fixture = @import("fixture.zig");
const seed = @import("seed.zig");
const metadata = @import("metadata_peer.zig");

const token = "\x00node:opaque\xff";
const Ack = enum { valid, rejected, forged };

const Node = struct {
    socket: Io.net.Socket,
    hash: [20]u8,
    id: [20]u8 = @splat('N'),
    client_id: [20]u8 = undefined,
    source: ?Io.net.IpAddress = null,
    lookup_transaction: [4]u8 = undefined,
    announce_transaction: [4]u8 = undefined,
    peer_port: u16 = 0,

    fn init(ipv6: bool, hash: [20]u8) !Node {
        const address: Io.net.IpAddress = if (ipv6)
            .{ .ip6 = .loopback(0) }
        else
            .{ .ip4 = .loopback(0) };
        return .{
            .hash = hash,
            .socket = address.bind(std.testing.io, .{
                .mode = .dgram,
                .protocol = .udp,
            }) catch |err| {
                if (ipv6) return error.SkipZigTest;
                return err;
            },
        };
    }

    fn lookup(self: *Node) !void {
        const io = std.testing.io;
        var bytes: [1024]u8 = undefined;
        const packet = try self.socket.receiveTimeout(io, &bytes, network.deadline(io, 5000));
        try std.testing.expect(!packet.flags.trunc);
        const prefix = "d1:ad2:id20:";
        if (packet.data.len < prefix.len + 20) return error.TruncatedQuery;
        self.client_id = packet.data[prefix.len..][0..20].*;
        self.source = packet.from;
        self.lookup_transaction = try transaction(packet.data);
        var expected: [512]u8 = undefined;
        var writer: Io.Writer = .fixed(&expected);
        try self.write_prefix(&writer);
        try writer.writeAll("4:wantl2:");
        try writer.writeAll(if (self.socket.address == .ip6) "n6" else "n4");
        try writer.writeAll("ee1:q9:get_peers2:roi1e1:t4:");
        try writer.writeAll(&self.lookup_transaction);
        try writer.writeAll("1:y1:qe");
        try std.testing.expectEqualSlices(u8, writer.buffered(), packet.data);
        try self.reply_lookup();
    }

    fn write_prefix(self: *const Node, writer: *Io.Writer) !void {
        try writer.writeAll("d1:ad2:id20:");
        try writer.writeAll(&self.client_id);
        try writer.writeAll("9:info_hash20:");
        try writer.writeAll(&self.hash);
    }

    fn reply_lookup(self: *Node) !void {
        var bytes: [512]u8 = undefined;
        var writer: Io.Writer = .fixed(&bytes);
        try writer.writeAll("d1:rd2:id20:");
        try writer.writeAll(&self.id);
        try writer.writeAll(if (self.socket.address == .ip6) "6:nodes60:" else "5:nodes0:");
        try writer.print("5:token{d}:", .{token.len});
        try writer.writeAll(token);
        try writer.writeAll("e1:t4:");
        try writer.writeAll(&self.lookup_transaction);
        try writer.writeAll("1:y1:re");
        try self.send(writer.buffered());
    }

    fn announce(self: *Node) !void {
        const io = std.testing.io;
        var bytes: [1024]u8 = undefined;
        const packet = try self.socket.receiveTimeout(io, &bytes, network.deadline(io, 5000));
        try std.testing.expect(!packet.flags.trunc);
        try std.testing.expect(packet.from.eql(&(self.source orelse return error.MissingSource)));
        try std.testing.expect(packet.from.getPort() != self.peer_port);
        self.announce_transaction = try transaction(packet.data);
        const reused = std.mem.eql(u8, &self.lookup_transaction, &self.announce_transaction);
        try std.testing.expect(!reused);
        var expected: [512]u8 = undefined;
        var writer: Io.Writer = .fixed(&expected);
        try self.write_prefix(&writer);
        try writer.print("4:porti{d}e5:token{d}:", .{ self.peer_port, token.len });
        try writer.writeAll(token);
        try writer.writeAll("e1:q13:announce_peer2:roi1e1:t4:");
        try writer.writeAll(&self.announce_transaction);
        try writer.writeAll("1:y1:qe");
        try std.testing.expectEqualSlices(u8, writer.buffered(), packet.data);
    }

    fn acknowledge(self: *Node, mode: Ack) !void {
        var bytes: [128]u8 = undefined;
        if (mode == .rejected) {
            var writer: Io.Writer = .fixed(&bytes);
            try writer.writeAll("d1:eli203e9:bad tokene1:t4:");
            try writer.writeAll(&self.announce_transaction);
            try writer.writeAll("1:y1:ee");
            return self.send(writer.buffered());
        }
        if (mode == .valid) {
            return self.send(try self.ack_packet(self.announce_transaction, self.id, &bytes));
        }
        const local: Io.net.IpAddress = if (self.socket.address == .ip6)
            .{ .ip6 = .loopback(0) }
        else
            .{ .ip4 = .loopback(0) };
        const attacker = try local.bind(std.testing.io, .{ .mode = .dgram, .protocol = .udp });
        defer attacker.close(std.testing.io);
        try attacker.sendTimeout(std.testing.io, &self.source.?, try self.ack_packet(
            self.announce_transaction,
            self.id,
            &bytes,
        ), network.deadline(std.testing.io, 1000));
        var changed = self.announce_transaction;
        changed[0] ^= 0xff;
        try self.send(try self.ack_packet(changed, self.id, &bytes));
        try self.send(try self.ack_packet(self.announce_transaction, @splat('X'), &bytes));
    }

    fn ack_packet(_: *const Node, tx: [4]u8, id: [20]u8, bytes: []u8) ![]const u8 {
        var writer: Io.Writer = .fixed(bytes);
        try writer.writeAll("d1:rd2:id20:");
        try writer.writeAll(&id);
        try writer.writeAll("e1:t4:");
        try writer.writeAll(&tx);
        try writer.writeAll("1:y1:re");
        return writer.buffered();
    }

    fn send(self: *Node, bytes: []const u8) !void {
        const io = std.testing.io;
        const address = self.source orelse return error.MissingSource;
        try self.socket.sendTimeout(io, &address, bytes, network.deadline(io, 1000));
    }

    fn expect_quiet(self: *Node) !void {
        var bytes: [1024]u8 = undefined;
        try std.testing.expectError(error.Timeout, self.socket.receiveTimeout(
            std.testing.io,
            &bytes,
            network.deadline(std.testing.io, 50),
        ));
    }
};

fn transaction(bytes: []const u8) ![4]u8 {
    const key = "1:t4:";
    const offset = std.mem.lastIndexOf(u8, bytes, key) orelse return error.MissingTransaction;
    if (offset + key.len + 4 > bytes.len) return error.TruncatedTransaction;
    return bytes[offset + key.len ..][0..4].*;
}

const Session = struct {
    test_context: context.Context,
    node: Node,
    child: std.process.Child,
    address: Io.net.IpAddress,

    fn start(self: *Session, ipv6: bool) !void {
        const io = std.testing.io;
        try self.test_context.init();
        errdefer self.test_context.deinit();
        try self.test_context.write("source", &self.test_context.data.data);
        self.node = try Node.init(ipv6, self.test_context.data.info_hash);
        errdefer self.node.socket.close(io);
        const local: Io.net.IpAddress = if (ipv6)
            .{ .ip6 = .loopback(0) }
        else
            .{ .ip4 = .loopback(0) };
        var listen_buffer: [128]u8 = undefined;
        var bootstrap_buffer: [128]u8 = undefined;
        const listen = try std.fmt.bufPrint(&listen_buffer, "{f}", .{local});
        const bootstrap = try std.fmt.bufPrint(
            &bootstrap_buffer,
            "{f}",
            .{self.node.socket.address},
        );
        self.child = try self.test_context.spawn(&.{
            "seed-dht", "data.torrent", listen, "source", bootstrap, "1200", "3",
        });
        errdefer self.child.kill(io);
        var line: [128]u8 = @splat(0);
        self.address = context.ready(&self.child, &line) catch |err| {
            std.debug.print("DHT seed readiness {s}: {s}\n", .{
                @errorName(err), std.mem.sliceTo(&line, 0),
            });
            return err;
        };
        try std.testing.expect(self.address.getPort() != 0);
        self.node.peer_port = self.address.getPort();
    }

    fn deinit(self: *Session) void {
        self.child.kill(std.testing.io);
        self.node.socket.close(std.testing.io);
        self.test_context.deinit();
    }

    fn finish(self: *Session, mode: Ack) !void {
        const result = try process.finish(
            std.testing.io,
            &self.child,
            4000,
            &self.test_context.stdout,
            &self.test_context.stderr,
        );
        try context.expect_result(result, "Timeout");
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "dht: stopped") != null);
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, "lookups: 1") != null);
        const announced = if (mode == .valid) "announces: 1" else "announces: 0";
        try std.testing.expect(std.mem.indexOf(u8, result.stdout, announced) != null);
        if (mode == .rejected) {
            try std.testing.expect(std.mem.indexOf(u8, result.stdout, "failures: 1") != null);
            const rejected = std.mem.indexOf(u8, result.stdout, "DhtAnnounceRejected");
            try std.testing.expect(rejected != null);
        }
        try self.node.expect_quiet();
        try self.test_context.expect_file("source", &self.test_context.data.data);
    }
};

fn data_block(connection: network.Connection, data: *const fixture.Fixture, index: u32) !void {
    const begin: u32 = if (index == 0) 7 else 3;
    try connection.write_all(&seed.request(index, begin, 23));
    var bytes: [64]u8 = undefined;
    const frame = try connection.read_frame(&bytes);
    try std.testing.expectEqual(@as(usize, 32), frame.len);
    const request = seed.request(index, begin, 23);
    try std.testing.expectEqual(@as(u8, 7), frame[0]);
    try std.testing.expectEqualSlices(u8, request[5..13], frame[1..9]);
    const offset = index * fixture.piece_len + begin;
    try std.testing.expectEqualSlices(u8, data.data[offset..][0..23], frame[9..]);
}

fn extended_client(session: *Session) !network.Connection {
    const io = std.testing.io;
    const stream = try network.connect(io, session.address, 3000);
    errdefer stream.close(io);
    const connection = network.Connection{
        .io = io,
        .stream = stream,
        .timeout = network.deadline(io, 3000),
    };
    var hello: [68]u8 = @splat(0);
    @memcpy(hello[0..20], "\x13BitTorrent protocol");
    hello[25] = 16;
    @memcpy(hello[28..48], &session.test_context.data.info_hash);
    @memcpy(hello[48..68], "-ZGTEST-123456789012");
    try connection.write_all(&hello);
    try connection.read_exact(&hello);
    try std.testing.expectEqualSlices(u8, &session.test_context.data.info_hash, hello[28..48]);
    var bytes: [32770]u8 = undefined;
    const handshake = try connection.read_frame(&bytes);
    try std.testing.expect(std.mem.startsWith(
        u8,
        handshake,
        "\x14\x00d1:md12:ut_holepunchi4e11:ut_metadatai1e6:ut_pexi2ee",
    ));
    try std.testing.expectEqualStrings("\x05\xc0", try connection.read_frame(&bytes));
    try metadata.send(connection, "\x14\x00d1:md11:ut_metadatai7eee");
    try metadata.send(connection, "\x14\x01d8:msg_typei0e5:piecei0ee");
    const reply = try connection.read_frame(&bytes);
    const info = session.test_context.data.info[0..session.test_context.data.info_len];
    if (reply.len < info.len + 2) return error.TruncatedMetadataReply;
    try std.testing.expectEqualSlices(u8, info, reply[reply.len - info.len ..]);
    try std.testing.expectEqualSlices(u8, "\x14\x07", reply[0..2]);
    try connection.write_all("\x00\x00\x00\x01\x02");
    try std.testing.expectEqualStrings("\x01", try connection.read_frame(&bytes));
    return connection;
}

fn lifecycle(ipv6: bool, mode: Ack) !void {
    var session: Session = undefined;
    try session.start(ipv6);
    defer session.deinit();
    try session.node.lookup();
    try session.node.announce();
    {
        const first = try extended_client(&session);
        defer first.stream.close(std.testing.io);
        const second = try seed.connect(session.address, &session.test_context.data);
        defer second.stream.close(std.testing.io);
        try data_block(first, &session.test_context.data, 0);
        try data_block(second, &session.test_context.data, 1);
        try session.node.acknowledge(mode);
        try data_block(first, &session.test_context.data, 1);
    }
    try session.finish(mode);
}

fn rejected_source(private_source: bool) !void {
    const io = std.testing.io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try test_context.write("source", &test_context.data.data);
    if (private_source) {
        var torrent: [256]u8 = undefined;
        var writer: Io.Writer = .fixed(&torrent);
        try writer.writeAll("d4:info");
        try writer.writeAll(test_context.data.info[0 .. test_context.data.info_len - 1]);
        try writer.writeAll("7:privatei1eee");
        try test_context.write("data.torrent", writer.buffered());
    } else {
        var changed = test_context.data.data;
        changed[0] ^= 1;
        try test_context.write("source", &changed);
    }
    var node = try Node.init(false, test_context.data.info_hash);
    defer node.socket.close(io);
    var buffer: [128]u8 = undefined;
    const bootstrap = try std.fmt.bufPrint(&buffer, "{f}", .{node.socket.address});
    const result = try test_context.invoke(&.{
        "seed-dht", "data.torrent", "127.0.0.1:0", "source", bootstrap, "1000", "1",
    });
    const expected = if (private_source) "PrivateTorrentDhtForbidden" else "HashMismatch";
    try context.expect_result(result, expected);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
    try node.expect_quiet();
}

test "integration DHT seed: opaque token publishes actual TCP port while two clients transfer" {
    try lifecycle(false, .valid);
}

test "integration DHT seed: IPv6 lookup and announcement retain UDP identity" {
    try lifecycle(true, .valid);
}

test "integration DHT seed: forged source transaction and identity never acknowledge publication" {
    try lifecycle(false, .forged);
}

test "integration DHT seed: rejected announcement remains visible without stopping TCP" {
    try lifecycle(false, .rejected);
}

test "integration DHT seed: private source never opens listener or queries DHT" {
    try rejected_source(true);
}

test "integration DHT seed: corrupt source never opens listener or queries DHT" {
    try rejected_source(false);
}
