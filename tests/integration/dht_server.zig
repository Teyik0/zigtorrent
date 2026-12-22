const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const process = @import("process.zig");

pub const Method = enum { ping, find_node, get_peers, announce_peer, unknown };
pub const Want = enum { absent, both, empty, unknown };
pub const Query = struct {
    method: Method,
    transaction: [2]u8 = "tx".*,
    token: []const u8 = &.{},
    port: u16 = 4242,
    implied_port: bool = false,
    want: Want = .absent,
    read_only: bool = true,
    target: ?[20]u8 = null,
    id: [20]u8 = @splat('N'),
};

pub fn string(source: []const u8, offset: *usize) ![]const u8 {
    const begin = offset.*;
    while (offset.* < source.len and std.ascii.isDigit(source[offset.*])) offset.* += 1;
    if (offset.* == begin or offset.* >= source.len or source[offset.*] != ':') {
        return error.InvalidResponseString;
    }
    const digits = source[begin..offset.*];
    if (digits.len > 1 and digits[0] == '0') return error.InvalidResponseLength;
    const length = try std.fmt.parseInt(usize, digits, 10);
    offset.* += 1;
    if (length > source.len - offset.*) return error.TruncatedResponseString;
    const value = source[offset.*..][0..length];
    offset.* += length;
    return value;
}

fn value_end(source: []const u8, start: usize) !usize {
    var offset = start;
    var depth: usize = 0;
    for (0..512) |_| {
        if (offset >= source.len) return error.TruncatedResponse;
        switch (source[offset]) {
            'd', 'l' => {
                if (depth == 16) return error.ResponseTooDeep;
                depth += 1;
                offset += 1;
            },
            'e' => {
                if (depth == 0) return error.InvalidResponseEnd;
                depth -= 1;
                offset += 1;
                if (depth == 0) return offset;
            },
            'i' => {
                const begin = offset + 1;
                const end = std.mem.indexOfScalarPos(u8, source, begin, 'e') orelse
                    return error.TruncatedResponseInteger;
                if (end - begin > 20) return error.ResponseIntegerTooLarge;
                _ = try std.fmt.parseInt(i64, source[begin..end], 10);
                offset = end + 1;
                if (depth == 0) return offset;
            },
            '0'...'9' => {
                _ = try string(source, &offset);
                if (depth == 0) return offset;
            },
            else => return error.InvalidResponseType,
        }
    }
    return error.ResponseWorkLimit;
}

pub fn field(source: []const u8, name: []const u8) !?[]const u8 {
    if (source.len < 2 or source[0] != 'd' or source[source.len - 1] != 'e') {
        return error.InvalidResponseDictionary;
    }
    var offset: usize = 1;
    var previous: ?[]const u8 = null;
    var result: ?[]const u8 = null;
    for (0..32) |_| {
        if (offset == source.len - 1) return result;
        const key = try string(source, &offset);
        if (previous) |before| {
            if (std.mem.order(u8, before, key) != .lt) return error.InvalidResponseKeys;
        }
        previous = key;
        const end = try value_end(source, offset);
        if (std.mem.eql(u8, key, name)) result = source[offset..end];
        offset = end;
    }
    return error.TooManyResponseFields;
}

pub fn bytes_field(source: []const u8, name: []const u8) ![]const u8 {
    const encoded = (try field(source, name)) orelse return error.MissingResponseField;
    var offset: usize = 0;
    const bytes = try string(encoded, &offset);
    if (offset != encoded.len) return error.InvalidResponseField;
    return bytes;
}

pub fn compact(address: Io.net.IpAddress, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    switch (address) {
        .ip4 => |value| try writer.writeAll(&value.bytes),
        .ip6 => |value| try writer.writeAll(&value.bytes),
    }
    var port: [2]u8 = undefined;
    std.mem.writeInt(u16, &port, address.getPort(), .big);
    try writer.writeAll(&port);
    return writer.buffered();
}

pub fn encode(query: Query, hash: [20]u8, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d1:ad2:id20:");
    try writer.writeAll(&query.id);
    if (query.method == .announce_peer and query.implied_port) {
        try writer.writeAll("12:implied_porti1e");
    }
    if (query.method == .get_peers or query.method == .announce_peer) {
        try writer.writeAll("9:info_hash20:");
        try writer.writeAll(&hash);
    }
    if (query.method == .announce_peer) {
        try writer.print("4:porti{d}e5:token{d}:", .{ query.port, query.token.len });
        try writer.writeAll(query.token);
    }
    if (query.method == .find_node) {
        try writer.writeAll("6:target20:");
        try writer.writeAll(&(query.target orelse hash));
    }
    if (query.want != .absent) {
        try writer.writeAll(switch (query.want) {
            .both => "4:wantl2:n42:n6e",
            .empty => "4:wantle",
            .unknown => "4:wantl2:n9e",
            .absent => return error.InvalidWantInvariant,
        });
    }
    const name = @tagName(query.method);
    try writer.print("e1:q{d}:{s}", .{ name.len, name });
    if (query.read_only) try writer.writeAll("2:roi1e");
    try writer.writeAll("1:t2:");
    try writer.writeAll(&query.transaction);
    try writer.writeAll("1:y1:qe");
    return writer.buffered();
}

pub const Session = struct {
    state: context.Context,
    child: std.process.Child,
    address: Io.net.IpAddress,
    socket: Io.net.Socket,
    node_id: ?[20]u8 = null,
    response: [4096]u8 = undefined,

    pub fn init(self: *Session, ipv6: bool, timeout_ms: u32) !void {
        try self.init_with_bootstrap(ipv6, timeout_ms, null);
    }

    pub fn init_with_bootstrap(
        self: *Session,
        ipv6: bool,
        timeout_ms: u32,
        bootstrap: ?Io.net.IpAddress,
    ) !void {
        const io = testing_io;
        self.node_id = null;
        try self.state.init();
        errdefer self.state.deinit();
        const local: Io.net.IpAddress = if (ipv6)
            .{ .ip6 = .loopback(0) }
        else
            .{ .ip4 = .loopback(0) };
        self.socket = local.bind(io, .{ .mode = .dgram, .protocol = .udp }) catch |err| {
            const unsupported = err == error.AddressFamilyUnsupported or
                err == error.AddressUnavailable;
            if (ipv6 and unsupported) {
                return error.SkipZigTest;
            }
            return err;
        };
        errdefer self.socket.close(io);
        var endpoint: [128]u8 = undefined;
        var duration: [16]u8 = undefined;
        const bind_address = try std.fmt.bufPrint(&endpoint, "{f}", .{local});
        const timeout = try std.fmt.bufPrint(&duration, "{d}", .{timeout_ms});
        var bootstrap_buffer: [128]u8 = undefined;
        self.child = if (bootstrap) |address|
            try self.state.spawn(&.{
                "dht-serve",                                                bind_address, timeout,
                try std.fmt.bufPrint(&bootstrap_buffer, "{f}", .{address}),
            })
        else
            try self.state.spawn(&.{ "dht-serve", bind_address, timeout });
        errdefer self.child.kill(io);
        var ready: [128]u8 = undefined;
        self.address = try context.ready(&self.child, &ready);
        try std.testing.expect(self.address.getPort() != 0);
    }

    pub fn deinit(self: *Session) void {
        self.child.kill(testing_io);
        self.socket.close(testing_io);
        self.state.deinit();
    }

    pub fn exchange(
        self: *Session,
        socket: Io.net.Socket,
        request: []const u8,
        transaction: []const u8,
        kind: []const u8,
    ) ![]const u8 {
        const io = testing_io;
        try socket.sendTimeout(io, &self.address, request, network.deadline(io, 1000));
        const packet = try socket.receiveTimeout(io, &self.response, network.deadline(io, 1000));
        try std.testing.expect(packet.from.eql(&self.address));
        try std.testing.expect(!packet.flags.trunc);
        try std.testing.expectEqualStrings(transaction, try bytes_field(packet.data, "t"));
        try std.testing.expectEqualStrings(kind, try bytes_field(packet.data, "y"));
        return packet.data;
    }

    pub fn query(self: *Session, value: Query) ![]const u8 {
        var request: [512]u8 = undefined;
        const kind = if (value.method == .unknown or value.want == .empty) "e" else "r";
        const bytes = try encode(value, self.state.data.info_hash, &request);
        return self.exchange(self.socket, bytes, &value.transaction, kind);
    }

    pub fn success(self: *Session, response: []const u8) ![]const u8 {
        const reply = (try field(response, "r")) orelse return error.MissingResponse;
        const id = try bytes_field(reply, "id");
        try std.testing.expectEqual(@as(usize, 20), id.len);
        if (self.node_id) |previous| {
            try std.testing.expectEqualSlices(u8, &previous, id);
        } else {
            self.node_id = id[0..20].*;
        }
        var bytes: [18]u8 = undefined;
        const source = try compact(self.socket.address, &bytes);
        try std.testing.expectEqualSlices(u8, source, try bytes_field(response, "ip"));
        return reply;
    }

    fn token(self: *Session) ![24]u8 {
        const reply = try self.success(try self.query(.{ .method = .get_peers }));
        const nodes_key = if (self.address == .ip6) "nodes6" else "nodes";
        try std.testing.expectEqual(@as(usize, 0), (try bytes_field(reply, nodes_key)).len);
        try std.testing.expect((try field(reply, "values")) == null);
        const value = try bytes_field(reply, "token");
        try std.testing.expectEqual(@as(usize, 24), value.len);
        return value[0..24].*;
    }
};

fn expect_error(response: []const u8, code: u16) !void {
    const list = (try field(response, "e")) orelse return error.MissingError;
    var prefix: [32]u8 = undefined;
    const expected = try std.fmt.bufPrint(&prefix, "li{d}e", .{code});
    try std.testing.expect(std.mem.startsWith(u8, list, expected));
}

fn expect_peer(reply: []const u8, address: Io.net.IpAddress) !void {
    const list = (try field(reply, "values")) orelse return error.MissingPeers;
    try std.testing.expect(list.len >= 2 and list[0] == 'l' and list[list.len - 1] == 'e');
    var offset: usize = 1;
    const peer = try string(list, &offset);
    try std.testing.expectEqual(list.len - 1, offset);
    var bytes: [18]u8 = undefined;
    try std.testing.expectEqualSlices(u8, try compact(address, &bytes), peer);
}

fn announce(ipv6: bool, implied: bool) !void {
    var session: Session = undefined;
    try session.init(ipv6, 3000);
    defer session.deinit();
    const token = try session.token();
    _ = try session.success(try session.query(.{
        .method = .announce_peer,
        .token = &token,
        .implied_port = implied,
    }));
    const reply = try session.success(try session.query(.{ .method = .get_peers, .want = .both }));
    try std.testing.expectEqual(@as(usize, 0), (try bytes_field(reply, "nodes")).len);
    try std.testing.expectEqual(@as(usize, 0), (try bytes_field(reply, "nodes6")).len);
    var expected = session.socket.address;
    const expected_port = if (implied) expected.getPort() else 4242;
    switch (expected) {
        .ip4 => |*value| value.port = expected_port,
        .ip6 => |*value| value.port = expected_port,
    }
    try expect_peer(reply, expected);
}

test "integration DHT server: ping transaction identity and find_node empty routing" {
    var session: Session = undefined;
    try session.init(false, 3000);
    defer session.deinit();
    const query: Query = .{ .method = .ping, .transaction = "\x00\xff".* };
    const reply = try session.success(try session.query(query));
    try std.testing.expect((try field(reply, "token")) == null);
    const found = try session.success(try session.query(.{ .method = .find_node }));
    try std.testing.expectEqual(@as(usize, 0), (try bytes_field(found, "nodes")).len);
}

test "integration DHT server: IPv4 token announce and compact peer" {
    try announce(false, false);
}
test "integration DHT server: implied_port chooses the UDP source port" {
    try announce(false, true);
}
test "integration DHT server: IPv6 values remain 18-byte compact addresses" {
    try announce(true, false);
}

test "integration DHT server: bad token is 203 and does not populate registry" {
    var session: Session = undefined;
    try session.init(false, 3000);
    defer session.deinit();
    var token = try session.token();
    token[0] ^= 1;
    var request: [512]u8 = undefined;
    try expect_error(try session.exchange(session.socket, try encode(.{
        .method = .announce_peer,
        .token = &token,
    }, session.state.data.info_hash, &request), "tx", "e"), 203);
    _ = try session.token();
}

test "integration DHT server: token binds the source IP not merely transaction" {
    var session: Session = undefined;
    try session.init(false, 3000);
    defer session.deinit();
    const token = try session.token();
    const other = try Io.net.IpAddress.parseLiteral("127.0.0.2:0");
    const attacker = other.bind(testing_io, .{ .mode = .dgram, .protocol = .udp }) catch |err| {
        if (err == error.AddressUnavailable) return error.SkipZigTest;
        return err;
    };
    defer attacker.close(testing_io);
    var request: [512]u8 = undefined;
    try expect_error(try session.exchange(attacker, try encode(.{
        .method = .announce_peer,
        .token = &token,
    }, session.state.data.info_hash, &request), "tx", "e"), 203);
    _ = try session.token();
}

test "integration DHT server: unknown method 204 malformed argument 203 and empty want 203" {
    var session: Session = undefined;
    try session.init(false, 3000);
    defer session.deinit();
    try expect_error(try session.query(.{ .method = .unknown }), 204);
    const malformed = "d1:ad2:id1:xe1:q4:ping1:t2:m01:y1:qe";
    try expect_error(try session.exchange(session.socket, malformed, "m0", "e"), 203);
    try expect_error(try session.query(.{ .method = .get_peers, .want = .empty }), 203);
    const query: Query = .{ .method = .get_peers, .want = .unknown };
    const reply = try session.success(try session.query(query));
    try std.testing.expect((try field(reply, "nodes")) == null);
    try std.testing.expect((try field(reply, "nodes6")) == null);
}

test "integration DHT server: noise oversize and unsolicited replies drop then ping recovers" {
    const io = testing_io;
    var session: Session = undefined;
    try session.init(false, 3000);
    defer session.deinit();
    const oversized: [8192]u8 = @splat('x');
    const packets = [_][]const u8{
        "garbage",                                         &oversized,
        "d1:rd2:id20:NNNNNNNNNNNNNNNNNNNNe1:t2:rs1:y1:re", "d1:eli203e3:bade1:t2:er1:y1:ee",
    };
    for (packets) |packet| {
        try session.socket.sendTimeout(io, &session.address, packet, network.deadline(io, 1000));
    }
    var bytes: [4096]u8 = undefined;
    const quiet = session.socket.receiveTimeout(io, &bytes, network.deadline(io, 100));
    try std.testing.expectError(error.Timeout, quiet);
    _ = try session.success(try session.query(.{ .method = .ping }));
}

test "integration DHT server: maximum global timeout admits ping and prompt cleanup" {
    var session: Session = undefined;
    try session.init(false, std.math.maxInt(u32));
    defer session.deinit();
    const query: Query = .{ .method = .ping, .transaction = "mx".* };
    _ = try session.success(try session.query(query));
}

test "integration DHT server: configured timeout is a normal clean exit" {
    var session: Session = undefined;
    try session.init(false, 250);
    defer session.deinit();
    const result = try process.finish(
        testing_io,
        &session.child,
        1500,
        &session.state.stdout,
        &session.state.stderr,
    );
    try context.expect_result(result, null);
}

fn invalid(address: []const u8, timeout: []const u8, expected: []const u8) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const result = try state.invoke(&.{ "dht-serve", address, timeout });
    try context.expect_result(result, expected);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
}

test "integration DHT server: invalid CLI timeouts reject before listening" {
    try invalid("127.0.0.1:0", "0", "InvalidTimeout");
    try invalid("127.0.0.1:0", "4294967296", "InvalidTimeout");
    try invalid("127.0.0.1:0", "-1", "InvalidTimeout");
    try invalid("127.0.0.1:0", "invalid", "InvalidTimeout");
}

test "integration DHT server: invalid CLI bind address rejects before listening" {
    try invalid("not-an-address", "300", "InvalidAddress");
}

fn await_announcement(session: *Session, seed_address: Io.net.IpAddress) !void {
    const io = testing_io;
    for (0..10) |_| {
        const reply = try session.success(try session.query(.{ .method = .get_peers }));
        if ((try field(reply, "values")) != null) return expect_peer(reply, seed_address);
        try io.sleep(.fromMilliseconds(250), .awake);
    }
    return error.DhtSeedNotAnnounced;
}

test "integration DHT server: seed-dht registry discovery magnet-dht and disk flush interoperate" {
    const io = testing_io;
    var session: Session = undefined;
    try session.init(false, 7000);
    defer session.deinit();
    try session.state.write("source", &session.state.data.data);
    var bootstrap: [128]u8 = undefined;
    const endpoint = try std.fmt.bufPrint(&bootstrap, "{f}", .{session.address});
    var seed_process = try session.state.spawn(&.{
        "seed-dht", "data.torrent", "127.0.0.1:0", "source", endpoint, "6000", "3",
    });
    defer seed_process.kill(io);
    var ready: [128]u8 = undefined;
    const seed_address = try context.ready(&seed_process, &ready);
    try await_announcement(&session, seed_address);
    const hash = std.fmt.bytesToHex(session.state.data.info_hash, .lower);
    var uri: [128]u8 = undefined;
    const result = try session.state.invoke(&.{
        "magnet-dht",        try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}", .{hash}),
        endpoint,            "download",
        context.transfer_ms,
    });
    try context.expect_result(result, null);
    try session.state.expect_file("download", &session.state.data.data);
    const seeded = try process.finish(
        io,
        &seed_process,
        8000,
        &session.state.stdout,
        &session.state.stderr,
    );
    try context.expect_result(seeded, "Timeout");
    try std.testing.expect(std.mem.indexOf(u8, seeded.stdout, "announces: 1") != null);
    const served = try process.finish(
        io,
        &session.child,
        2000,
        &session.state.stdout,
        &session.state.stderr,
    );
    try context.expect_result(served, null);
}
