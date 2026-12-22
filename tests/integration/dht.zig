const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const metadata = @import("metadata_peer.zig");
const tcp_peer = @import("tcp_peer.zig");

const Mode = enum { valid, silent, wrong_id, malformed, forged };
const Contact = struct { id: [20]u8, address: Io.net.IpAddress };
const Query = struct { address: Io.net.IpAddress, transaction: [4]u8 };

const Gate = struct {
    count: std.atomic.Value(u32) = .init(0),
    ready: Io.Event = .unset,
    identity: metadata.Identity = .{},

    fn observe(self: *Gate, id: []const u8) !void {
        const io = testing_io;
        try self.identity.observe(id);
        if (self.count.fetchAdd(1, .acq_rel) + 1 == 3) self.ready.set(io);
        try self.ready.waitTimeout(io, network.deadline(io, 6000));
    }
};

const Node = struct {
    socket: Io.net.Socket,
    id: [20]u8,
    hash: [20]u8,
    mode: Mode = .valid,
    contacts: []const Contact = &.{},
    peer_port: ?u16 = null,
    peer_addresses: []const Io.net.IpAddress = &.{},
    gate: ?*Gate = null,
    queries: u32 = 0,

    fn init(ipv6: bool, id_byte: u8, hash: [20]u8) !Node {
        const address: Io.net.IpAddress = if (ipv6)
            .{ .ip6 = .loopback(0) }
        else
            .{ .ip4 = .loopback(0) };
        return .{
            .socket = address.bind(testing_io, .{
                .mode = .dgram,
                .protocol = .udp,
            }) catch |err| {
                if (ipv6) return error.SkipZigTest;
                return err;
            },
            .id = @splat(id_byte),
            .hash = hash,
        };
    }

    fn serve(self: *Node) anyerror!void {
        var bytes: [4096]u8 = undefined;
        const io = testing_io;
        const packet = try self.socket.receiveTimeout(io, &bytes, network.deadline(io, 6000));
        try std.testing.expect(!packet.flags.trunc);
        const query = try self.validate_query(packet.data, packet.from);
        if (self.gate) |gate| {
            const prefix = "d1:ad2:id20:";
            try gate.observe(packet.data[prefix.len..][0..20]);
        }
        if (self.mode == .silent) return;
        if (self.mode == .forged) try self.forge(query);
        const reply = try self.response(query.transaction, self.peer_port, &bytes);
        try self.socket.sendTimeout(io, &query.address, reply, network.deadline(io, 1000));
    }

    fn validate_query(self: *Node, bytes: []const u8, address: Io.net.IpAddress) !Query {
        const prefix = "d1:ad2:id20:";
        if (bytes.len < 66) return error.TruncatedQuery;
        try std.testing.expect(std.mem.startsWith(u8, bytes, prefix));
        const hash_key = "9:info_hash20:";
        const hash_start = prefix.len + 20;
        try std.testing.expectEqualStrings(hash_key, bytes[hash_start..][0..hash_key.len]);
        try std.testing.expectEqualSlices(
            u8,
            &self.hash,
            bytes[hash_start + hash_key.len ..][0..20],
        );
        try std.testing.expect(std.mem.indexOf(u8, bytes, "1:q9:get_peers") != null);
        try std.testing.expect(std.mem.indexOf(u8, bytes, "2:roi1e") != null);
        const wanted = if (self.socket.address == .ip6) "4:wantl2:n6e" else "4:wantl2:n4e";
        try std.testing.expect(std.mem.indexOf(u8, bytes, wanted) != null);
        const key = "1:t4:";
        const position = std.mem.lastIndexOf(u8, bytes, key) orelse return error.MissingTransaction;
        if (position + key.len + 4 > bytes.len) return error.TruncatedTransaction;
        self.queries += 1;
        try std.testing.expectEqual(@as(u32, 1), self.queries);
        return .{ .address = address, .transaction = bytes[position + key.len ..][0..4].* };
    }

    fn response(
        self: *Node,
        transaction: [4]u8,
        peer_port: ?u16,
        bytes: []u8,
    ) ![]const u8 {
        var writer: Io.Writer = .fixed(bytes);
        if (self.mode == .malformed) {
            try writer.writeAll("d1:rd2:id1:xe1:t4:");
        } else {
            try writer.writeAll("d1:rd2:id20:");
            const id: [20]u8 = if (self.mode == .wrong_id) @splat(0xfe) else self.id;
            try writer.writeAll(&id);
            if (self.contacts.len != 0) try self.write_contacts(&writer);
            if (self.contacts.len == 0 and peer_port == null and self.peer_addresses.len == 0) {
                try writer.writeAll("5:nodes0:");
            }
            try writer.writeAll("5:token1:t");
            if (peer_port != null or self.peer_addresses.len != 0) {
                try writer.writeAll("6:valuesl");
                if (peer_port) |port| {
                    const address: Io.net.IpAddress = if (self.socket.address == .ip6)
                        .{ .ip6 = .loopback(port) }
                    else
                        .{ .ip4 = .loopback(port) };
                    try write_peer(&writer, address);
                }
                for (self.peer_addresses) |address| try write_peer(&writer, address);
                try writer.writeAll("e");
            }
            try writer.writeAll("e1:t4:");
        }
        try writer.writeAll(&transaction);
        try writer.writeAll("1:y1:re");
        return writer.buffered();
    }

    fn write_contacts(self: *Node, writer: *Io.Writer) !void {
        const ipv6 = self.socket.address == .ip6;
        const length: usize = if (ipv6) 38 else 26;
        try writer.print("{s}{d}:", .{
            if (ipv6) "6:nodes6" else "5:nodes", self.contacts.len * length,
        });
        for (self.contacts) |contact| {
            try writer.writeAll(&contact.id);
            try write_address(writer, contact.address);
        }
    }

    fn forge(self: *Node, query: Query) !void {
        const io = testing_io;
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const socket = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
        defer socket.close(io);
        var bytes: [256]u8 = undefined;
        try socket.sendTimeout(io, &query.address, try self.response(
            query.transaction,
            65533,
            &bytes,
        ), network.deadline(io, 1000));
        var changed = query.transaction;
        changed[0] ^= 0xff;
        try self.socket.sendTimeout(io, &query.address, try self.response(
            changed,
            65534,
            &bytes,
        ), network.deadline(io, 1000));
    }
};

fn write_peer(writer: *Io.Writer, address: Io.net.IpAddress) !void {
    const length: usize = if (address == .ip6) 18 else 6;
    try writer.print("{d}:", .{length});
    try write_address(writer, address);
}

fn write_address(writer: *Io.Writer, address: Io.net.IpAddress) !void {
    switch (address) {
        .ip4 => |value| try writer.writeAll(&value.bytes),
        .ip6 => |value| try writer.writeAll(&value.bytes),
    }
    var port: [2]u8 = undefined;
    std.mem.writeInt(u16, &port, address.getPort(), .big);
    try writer.writeAll(&port);
}

fn invoke_lookup(test_context: *context.Context, address: Io.net.IpAddress) ![]const u8 {
    const hash = std.fmt.bytesToHex(test_context.data.info_hash, .lower);
    var endpoint: [128]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{address});
    const result = try test_context.invoke(&.{ "dht-peers", &hash, text, "5000" });
    try context.expect_result(result, null);
    return result.stdout;
}

fn lookup_branches(mode: Mode) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var nodes: [3]Node = undefined;
    var nodes_len: usize = 0;
    defer for (nodes[0..nodes_len]) |*node| node.socket.close(io);
    var gate: Gate = .{};
    var contacts: [3]Contact = undefined;
    for (&nodes, 0..) |*node, index| {
        node.* = try Node.init(false, @intCast(index + 1), test_context.data.info_hash);
        nodes_len += 1;
        node.gate = &gate;
        node.mode = if (index == 0) .silent else if (index == 1) mode else .valid;
        if (index == 1) node.peer_port = 65534;
        if (index == 2) node.peer_port = 4242;
        contacts[index] = .{ .id = node.id, .address = node.socket.address };
    }
    var bootstrap = try Node.init(false, 0x80, test_context.data.info_hash);
    defer bootstrap.socket.close(io);
    bootstrap.contacts = &contacts;
    var bootstrap_worker = try io.concurrent(Node.serve, .{&bootstrap});
    defer _ = bootstrap_worker.cancel(io) catch {};
    var workers: [3]Io.Future(anyerror!void) = undefined;
    var workers_len: usize = 0;
    defer for (workers[0..workers_len]) |*worker| {
        _ = worker.cancel(io) catch {};
    };
    for (&nodes, 0..) |*node, index| {
        workers[index] = try io.concurrent(Node.serve, .{node});
        workers_len += 1;
    }
    const output = try invoke_lookup(&test_context, bootstrap.socket.address);
    try bootstrap_worker.await(io);
    for (&workers) |*worker| try worker.await(io);
    try std.testing.expectEqual(@as(u32, 3), gate.count.load(.acquire));
    try std.testing.expect(std.mem.indexOf(u8, output, "peer: 127.0.0.1:4242") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "65534") == null);
}

fn direct_lookup(ipv6: bool, mode: Mode) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var node = try Node.init(ipv6, 1, test_context.data.info_hash);
    defer node.socket.close(io);
    node.mode = mode;
    node.peer_port = 4242;
    var worker = try io.concurrent(Node.serve, .{&node});
    defer _ = worker.cancel(io) catch {};
    const output = try invoke_lookup(&test_context, node.socket.address);
    try worker.await(io);
    const expected = if (ipv6) "peer: [::1]:4242" else "peer: 127.0.0.1:4242";
    try std.testing.expect(std.mem.indexOf(u8, output, "peers: 1") != null);
    try std.testing.expect(std.mem.indexOf(u8, output, expected) != null);
    try std.testing.expect(std.mem.indexOf(u8, output, "65533") == null);
    try std.testing.expect(std.mem.indexOf(u8, output, "65534") == null);
}

const TransferMode = enum { fresh, sparse, complete, private };

const Peer = struct {
    listener: *Io.net.Server,
    test_context: *context.Context,
    mode: TransferMode,
    observed: tcp_peer.Observations = .{},

    fn serve(self: *Peer) !void {
        const io = testing_io;
        var identity: metadata.Identity = .{};
        try metadata.serve(
            io,
            self.listener,
            .valid,
            self.test_context.data.info[0..self.test_context.data.info_len],
            &identity,
        );
        if (self.mode == .complete or self.mode == .private) {
            try expect_no_data(io, self.listener);
            return;
        }
        self.observed.identity = identity.bytes;
        try tcp_peer.serve_observed(
            io,
            self.listener,
            .valid,
            &self.test_context.data,
            &self.observed,
        );
    }
};

fn expect_no_data(io: Io, listener: *Io.net.Server) !void {
    try std.testing.expectError(
        error.Timeout,
        network.bounded(io, reject_data, .{ io, listener }, 150),
    );
}

fn reject_data(io: Io, listener: *Io.net.Server) !void {
    const stream = try listener.accept(io);
    stream.close(io);
    return error.UnexpectedDataConnection;
}

fn private_info(test_context: *context.Context) void {
    const extra = "7:privatei1e";
    const end = test_context.data.info_len - 1;
    @memcpy(test_context.data.info[end..][0..extra.len], extra);
    test_context.data.info[end + extra.len] = 'e';
    test_context.data.info_len += extra.len;
    std.crypto.hash.Sha1.hash(
        test_context.data.info[0..test_context.data.info_len],
        &test_context.data.info_hash,
        .{},
    );
}

fn transfer(mode: TransferMode) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    if (mode == .private) private_info(&test_context);
    if (mode == .sparse or mode == .complete) {
        var existing = test_context.data.data;
        if (mode == .sparse) existing[32768] ^= 1;
        try test_context.write("download", &existing);
    }
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var listener = try local.listen(io, .{ .kernel_backlog = 2 });
    defer listener.deinit(io);
    var node = try Node.init(false, 1, test_context.data.info_hash);
    defer node.socket.close(io);
    node.peer_port = listener.socket.address.getPort();
    var node_worker = try io.concurrent(Node.serve, .{&node});
    defer _ = node_worker.cancel(io) catch {};
    var peer = Peer{ .listener = &listener, .test_context = &test_context, .mode = mode };
    var peer_worker = try io.concurrent(Peer.serve, .{&peer});
    defer _ = peer_worker.cancel(io) catch {};
    try invoke_transfer(&test_context, node.socket.address, mode);
    try node_worker.await(io);
    try peer_worker.await(io);
    if (mode == .private or mode == .complete) try expect_no_data(io, &listener);
    if (mode == .private) {
        try expect_absent(&test_context);
    } else {
        try test_context.expect_file("download", &test_context.data.data);
        if (mode == .sparse) {
            try std.testing.expectEqual(@as(u8, 2), peer.observed.pieces);
            try std.testing.expectEqual(@as(usize, 1), peer.observed.count);
        }
        if (mode == .complete) try std.testing.expectEqual(@as(usize, 0), peer.observed.count);
    }
}

fn expect_absent(test_context: *context.Context) !void {
    try std.testing.expectError(
        error.FileNotFound,
        test_context.directory.dir.access(testing_io, "download", .{}),
    );
}

fn invoke_transfer(
    test_context: *context.Context,
    bootstrap: Io.net.IpAddress,
    mode: TransferMode,
) !void {
    var endpoint: [128]u8 = undefined;
    const address = try std.fmt.bufPrint(&endpoint, "{f}", .{bootstrap});
    const hash = std.fmt.bytesToHex(test_context.data.info_hash, .lower);
    var uri: [128]u8 = undefined;
    const text = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}", .{hash});
    const resume_existing = mode == .sparse or mode == .complete;
    try context.expect_result(try test_context.invoke(&.{
        if (resume_existing) "magnet-dht-resume" else "magnet-dht",
        text,
        address,
        "download",
        "6000",
    }), if (mode == .private) "PrivateTorrentDhtForbidden" else null);
}

test "integration DHT: three parallel referrals isolate silent malformed and wrong-ID nodes" {
    try lookup_branches(.wrong_id);
    try lookup_branches(.malformed);
}

test "integration DHT: reply source and transaction must both match" {
    try direct_lookup(false, .forged);
}

test "integration DHT: IPv6 values preserve their eighteen-byte compact endpoint" {
    try direct_lookup(true, .valid);
}

test "integration DHT: trackerless magnet resolves metadata and downloads exact data" {
    try transfer(.fresh);
}

test "integration DHT: sparse resume revalidates and requests only the corrupt piece" {
    try transfer(.sparse);
}

test "integration DHT: already complete resume never opens a data connection" {
    try transfer(.complete);
}

test "integration DHT: private metadata forbids DHT data before output creation" {
    try transfer(.private);
}

test "integration DHT: silent bootstrap reaches the caller deadline" {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var node = try Node.init(false, 1, test_context.data.info_hash);
    defer node.socket.close(io);
    const hash = std.fmt.bytesToHex(test_context.data.info_hash, .lower);
    var endpoint: [128]u8 = undefined;
    const address = try std.fmt.bufPrint(&endpoint, "{f}", .{node.socket.address});
    const result = try test_context.invoke(&.{ "dht-peers", &hash, address, "100" });
    try context.expect_result(result, "Timeout");
    try expect_absent(&test_context);
}

const Exhaustion = struct {
    sockets: [65]Io.net.Socket = undefined,
    servers: [65]Io.net.Server = undefined,
    addresses: [65]Io.net.IpAddress = undefined,
    contacts: [65]Contact = undefined,
    length: usize = 0,
    nodes: bool,

    fn init(self: *Exhaustion) !void {
        const io = testing_io;
        errdefer self.deinit();
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        for (&self.addresses, 0..) |*address, index| {
            if (self.nodes) {
                self.sockets[index] = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
                address.* = self.sockets[index].address;
            } else {
                self.servers[index] = try local.listen(io, .{ .kernel_backlog = 1 });
                address.* = self.servers[index].socket.address;
            }
            self.length += 1;
            self.contacts[index] = .{ .id = @splat(@intCast(index + 1)), .address = address.* };
        }
    }

    fn deinit(self: *Exhaustion) void {
        const io = testing_io;
        for (0..self.length) |index| {
            if (self.nodes) self.sockets[index].close(io) else self.servers[index].deinit(io);
        }
        self.length = 0;
    }

    fn touched(self: *Exhaustion, index: usize) !bool {
        const io = testing_io;
        var bytes: [256]u8 = undefined;
        if (self.nodes) {
            const socket = &self.sockets[index];
            _ = socket.receiveTimeout(io, &bytes, network.deadline(io, 5)) catch |err| {
                if (err == error.Timeout) return false;
                return err;
            };
            return true;
        }
        network.bounded(io, reject_data, .{ io, &self.servers[index] }, 5) catch |err| {
            if (err == error.Timeout) return false;
            if (err == error.UnexpectedDataConnection) return true;
            return err;
        };
        return true;
    }

    fn count_touched(self: *Exhaustion, start: usize, end: usize) !usize {
        var count: usize = 0;
        for (start..end) |index| {
            if (try self.touched(index)) count += 1;
        }
        return count;
    }
};

const contact_capacity = 64;

fn exhaust(nodes: bool) !void {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var entries = Exhaustion{ .nodes = nodes };
    try entries.init();
    defer entries.deinit();
    var node = try Node.init(false, 0x80, test_context.data.info_hash);
    defer node.socket.close(io);
    if (nodes) node.contacts = &entries.contacts else node.peer_addresses = &entries.addresses;
    var worker = try io.concurrent(Node.serve, .{&node});
    defer _ = worker.cancel(io) catch {};
    var endpoint: [128]u8 = undefined;
    const address = try std.fmt.bufPrint(&endpoint, "{f}", .{node.socket.address});
    const hash = std.fmt.bytesToHex(test_context.data.info_hash, .lower);
    if (nodes) {
        const result = try test_context.invoke(&.{
            "dht-peers", &hash, address, context.transfer_ms,
        });
        try context.expect_result(result, "NoPeers");
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, "TooManyDhtNodes") == null);
        try std.testing.expectEqual(@as(usize, 0), result.stdout.len);
        try worker.await(io);
        try std.testing.expectEqual(@as(usize, 0), try entries.count_touched(0, entries.length));
    } else {
        var uri: [128]u8 = undefined;
        const text = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}", .{hash});
        const result = try test_context.invoke(&.{
            "magnet-dht", text, address, "download", context.transfer_ms,
        });
        try context.expect_result(result, "");
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, "TooManyDhtPeers") == null);
        try worker.await(io);
        const surplus = try entries.count_touched(contact_capacity, entries.length);
        try std.testing.expectEqual(@as(usize, 0), surplus);
        try std.testing.expect(try entries.count_touched(0, contact_capacity) > 0);
    }
    try expect_absent(&test_context);
}

test "integration DHT: an oversized node reply is dropped without sending referrals" {
    try exhaust(true);
}

test "integration DHT: an oversized peer reply is truncated and never reaches surplus peers" {
    try exhaust(false);
}
