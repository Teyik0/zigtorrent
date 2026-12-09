const std = @import("std");
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const network = @import("network.zig");
const wire = @import("dht_server.zig");
const cache_dir_permissions: Io.File.Permissions =
    if (@import("builtin").os.tag == .windows) .default_dir else .fromMode(0o700);

const Cached = struct {
    session: wire.Session,
    running: bool = false,

    fn init(self: *Cached) !void {
        self.running = false;
        self.session.node_id = null;
        try self.session.state.init();
        errdefer self.session.state.deinit();
        const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.session.socket = try local.bind(std.testing.io, .{ .mode = .dgram, .protocol = .udp });
    }

    fn deinit(self: *Cached) void {
        if (self.running) self.session.child.kill(std.testing.io);
        self.session.socket.close(std.testing.io);
        self.session.state.deinit();
    }

    fn start(
        self: *Cached,
        address: Io.net.IpAddress,
        timeout_ms: u32,
        bootstrap: ?Io.net.IpAddress,
    ) !void {
        self.session.node_id = null;
        var endpoint: [128]u8 = undefined;
        var duration: [16]u8 = undefined;
        var bootstrap_buffer: [128]u8 = undefined;
        const bind_address = try std.fmt.bufPrint(&endpoint, "{f}", .{address});
        const duration_text = try std.fmt.bufPrint(&duration, "{d}", .{timeout_ms});
        var arguments: [5][]const u8 = .{
            "dht-serve-cache", bind_address, "cache", duration_text, "",
        };
        if (bootstrap) |source| {
            arguments[4] = try std.fmt.bufPrint(&bootstrap_buffer, "{f}", .{source});
        }
        self.session.child = try self.session.state.spawn(arguments[0..if (bootstrap != null)
            @as(usize, 5)
        else
            4]);
        self.running = true;
        errdefer {
            self.session.child.kill(std.testing.io);
            self.running = false;
        }
        var ready: [128]u8 = undefined;
        self.session.address = try context.ready(&self.session.child, &ready);
    }

    fn finish(self: *Cached) !void {
        const state = &self.session.state;
        const result = try process.finish(
            std.testing.io,
            &self.session.child,
            5000,
            &state.stdout,
            &state.stderr,
        );
        self.running = false;
        try context.expect_result(result, null);
    }

    fn identity(self: *Cached) ![20]u8 {
        _ = try self.session.success(try self.session.query(.{ .method = .ping }));
        return self.session.node_id orelse error.MissingNodeIdentity;
    }

    fn nodes(self: *Cached, target: [20]u8) ![]const u8 {
        const reply = try self.session.success(try self.session.query(.{
            .method = .find_node,
            .target = target,
        }));
        const contacts = try wire.bytes_field(reply, "nodes");
        if (contacts.len % 26 != 0) return error.InvalidCompactNodes;
        return contacts;
    }

    fn await_contact(self: *Cached, id: [20]u8, address: Io.net.IpAddress) !void {
        var buffer: [18]u8 = undefined;
        const endpoint = try wire.compact(address, &buffer);
        for (0..16) |_| {
            const contacts = try self.nodes(id);
            var offset: usize = 0;
            while (offset < contacts.len) : (offset += 26) {
                if (!std.mem.eql(u8, contacts[offset..][0..20], &id)) continue;
                try std.testing.expectEqualSlices(u8, endpoint, contacts[offset + 20 ..][0..6]);
                return;
            }
            try std.testing.io.sleep(.fromMilliseconds(250), .awake);
        }
        return error.CachedRouteDidNotConverge;
    }
};

fn cache_bytes(state: *context.Context, output: []u8) ![]const u8 {
    return state.directory.dir.readFile(std.testing.io, "cache/routing.bin", output);
}

fn expect_snapshot(source: []const u8, own_id: [20]u8, peer_id: [20]u8) !void {
    try std.testing.expect(source.len >= 90);
    try std.testing.expectEqualStrings("ZDR1", source[0..4]);
    try std.testing.expectEqual(@as(u8, 4), source[4]);
    const count = std.mem.readInt(u16, source[6..8], .little);
    try std.testing.expect(count > 0 and count <= 1288);
    try std.testing.expectEqual(@as(usize, 64) + @as(usize, count) * 26, source.len);
    try std.testing.expectEqualSlices(u8, &own_id, source[8..28]);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(source[0..32]);
    hash.update(source[64..]);
    var digest: [32]u8 = undefined;
    hash.final(&digest);
    try std.testing.expectEqualSlices(u8, &digest, source[32..64]);
    for (0..count) |index| {
        if (std.mem.eql(u8, &peer_id, source[64 + index * 26 ..][0..20])) return;
    }
    return error.CachedPeerMissing;
}

test "integration DHT cache: clean restart revalidates saved contacts without bootstrap" {
    var bootstrap: wire.Session = undefined;
    try bootstrap.init(false, 15000);
    defer bootstrap.deinit();
    _ = try bootstrap.success(try bootstrap.query(.{ .method = .ping }));
    const peer_id = bootstrap.node_id orelse return error.MissingNodeIdentity;
    var cached: Cached = undefined;
    try cached.init();
    defer cached.deinit();
    try cached.start(.{ .ip4 = .loopback(0) }, 2000, bootstrap.address);
    const own_id = try cached.identity();
    const bound = cached.session.address;
    try cached.await_contact(peer_id, bootstrap.address);
    try cached.finish();
    var bytes: [49009]u8 = undefined;
    try expect_snapshot(try cache_bytes(&cached.session.state, &bytes), own_id, peer_id);
    try cached.start(bound, 2500, null);
    try std.testing.expectEqualSlices(u8, &own_id, &(try cached.identity()));
    try cached.await_contact(peer_id, bootstrap.address);
    try cached.finish();
}

fn stale_cache(state: *context.Context, endpoint: Io.net.IpAddress) !void {
    try state.directory.dir.createDir(std.testing.io, "cache", cache_dir_permissions);
    var bytes: [90]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZDR1");
    bytes[4] = 4;
    std.mem.writeInt(u16, bytes[6..8], 1, .little);
    @memset(bytes[8..28], 'S');
    @memset(bytes[64..84], 'D');
    var compact_buffer: [18]u8 = undefined;
    @memcpy(bytes[84..90], try wire.compact(endpoint, &compact_buffer));
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(bytes[0..32]);
    hash.update(bytes[64..]);
    hash.final(bytes[32..64]);
    try state.write("cache/routing.bin", &bytes);
}

test "integration DHT cache: stale loaded contact is never announced without a response" {
    const io = std.testing.io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const stale = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer stale.close(io);
    var cached: Cached = undefined;
    try cached.init();
    defer cached.deinit();
    try stale_cache(&cached.session.state, stale.address);
    try cached.start(local, 3500, null);
    try std.testing.expectEqual(@as(usize, 0), (try cached.nodes(@splat('D'))).len);
    try io.sleep(.fromMilliseconds(2250), .awake);
    try std.testing.expectEqual(@as(usize, 0), (try cached.nodes(@splat('D'))).len);
    try cached.finish();
}

test "integration DHT cache: corrupted input is refused before bind and left untouched" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try state.directory.dir.createDir(std.testing.io, "cache", cache_dir_permissions);
    const invalid = "ZDR1truncated-unrelated-cache";
    try state.write("cache/routing.bin", invalid);
    const result = try state.invoke(&.{ "dht-serve-cache", "127.0.0.1:0", "cache", "300" });
    try context.expect_result(result, "DhtCacheInvalid");
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
    try state.expect_file("cache/routing.bin", invalid);
}

test "integration DHT cache: live owner excludes a second process without disturbing UDP" {
    var cached: Cached = undefined;
    try cached.init();
    defer cached.deinit();
    try cached.start(.{ .ip4 = .loopback(0) }, 2500, null);
    const result = try cached.session.state.invoke(&.{
        "dht-serve-cache", "127.0.0.1:0", "cache", "300",
    });
    try context.expect_result(result, "DhtCacheBusy");
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
    _ = try cached.identity();
    try cached.finish();
}

fn answer_probe(
    socket: Io.net.Socket,
    server: Io.net.IpAddress,
    method: []const u8,
    id: [20]u8,
) !void {
    const io = std.testing.io;
    var incoming: [512]u8 = undefined;
    const packet = try socket.receiveTimeout(io, &incoming, network.deadline(io, 1500));
    try std.testing.expect(packet.from.eql(&server));
    try std.testing.expect(!packet.flags.trunc);
    try std.testing.expectEqualStrings("q", try wire.bytes_field(packet.data, "y"));
    try std.testing.expectEqualStrings(method, try wire.bytes_field(packet.data, "q"));
    const transaction = try wire.bytes_field(packet.data, "t");
    var output: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    try writer.writeAll("d1:rd2:id20:");
    try writer.writeAll(&id);
    if (std.mem.eql(u8, method, "find_node")) try writer.writeAll("5:nodes0:");
    try writer.print("e1:t{d}:", .{transaction.len});
    try writer.writeAll(transaction);
    try writer.writeAll("1:y1:re");
    try socket.sendTimeout(io, &server, writer.buffered(), network.deadline(io, 1000));
}

test "integration DHT cache: saved identity is only a hint until a fresh endpoint response" {
    const io = std.testing.io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const peer = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer peer.close(io);
    var cached: Cached = undefined;
    try cached.init();
    defer cached.deinit();
    try stale_cache(&cached.session.state, peer.address);
    try cached.start(local, 3500, null);
    try std.testing.expectEqual(@as(usize, 0), (try cached.nodes(@splat('D'))).len);
    const new_id: [20]u8 = @splat('R');
    try answer_probe(peer, cached.session.address, "ping", new_id);
    try answer_probe(peer, cached.session.address, "find_node", new_id);
    try cached.await_contact(new_id, peer.address);
    const contacts = try cached.nodes(@splat('D'));
    try std.testing.expectEqual(@as(usize, 26), contacts.len);
    try std.testing.expectEqualSlices(u8, &new_id, contacts[0..20]);
    try cached.finish();
}

fn await_checkpoint(cached: *Cached, own_id: [20]u8, peer_id: [20]u8) !void {
    var bytes: [49009]u8 = undefined;
    for (0..28) |_| {
        const source = cache_bytes(&cached.session.state, &bytes) catch |err| {
            if (err != error.FileNotFound) return err;
            try std.testing.io.sleep(.fromMilliseconds(250), .awake);
            continue;
        };
        try expect_snapshot(source, own_id, peer_id);
        return;
    }
    return error.PeriodicDhtCheckpointMissing;
}

test "integration DHT cache: periodic checkpoint survives process kill and releases the lock" {
    var bootstrap: wire.Session = undefined;
    try bootstrap.init(false, 15000);
    defer bootstrap.deinit();
    _ = try bootstrap.success(try bootstrap.query(.{ .method = .ping }));
    const peer_id = bootstrap.node_id orelse return error.MissingNodeIdentity;
    var cached: Cached = undefined;
    try cached.init();
    defer cached.deinit();
    try cached.start(.{ .ip4 = .loopback(0) }, 12000, bootstrap.address);
    const own_id = try cached.identity();
    const bound = cached.session.address;
    try cached.await_contact(peer_id, bootstrap.address);
    try await_checkpoint(&cached, own_id, peer_id);
    cached.session.child.kill(std.testing.io);
    cached.running = false;
    try cached.start(bound, 2500, null);
    try std.testing.expectEqualSlices(u8, &own_id, &(try cached.identity()));
    try cached.await_contact(peer_id, bootstrap.address);
    try cached.finish();
}

fn many_cached_contacts(
    state: *context.Context,
    sockets: []const Io.net.Socket,
    output: []u8,
) ![]const u8 {
    const length = 64 + sockets.len * 26;
    if (sockets.len > 1288 or output.len < length) return error.InvalidCacheFixture;
    const bytes = output[0..length];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZDR1");
    bytes[4] = 4;
    std.mem.writeInt(u16, bytes[6..8], @intCast(sockets.len), .little);
    @memset(bytes[8..28], 'S');
    for (sockets, 0..) |socket, index| {
        const record = bytes[64 + index * 26 ..][0..26];
        @memset(record[0..20], 'D');
        std.mem.writeInt(u16, record[18..20], @intCast(index), .big);
        var compact_buffer: [18]u8 = undefined;
        @memcpy(record[20..26], try wire.compact(socket.address, &compact_buffer));
    }
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    hash.update(bytes[0..32]);
    hash.update(bytes[64..]);
    hash.final(bytes[32..64]);
    try state.directory.dir.createDir(std.testing.io, "cache", cache_dir_permissions);
    try state.write("cache/routing.bin", bytes);
    return bytes;
}

fn finish_pending_replay(cached: *Cached) !void {
    const state = &cached.session.state;
    const result = try process.finish(
        std.testing.io,
        &cached.session.child,
        5000,
        &state.stdout,
        &state.stderr,
    );
    cached.running = false;
    try context.expect_result(result, null);
    try std.testing.expect(std.mem.indexOf(
        u8,
        result.stdout,
        "dht cache: replay pending, previous snapshot retained",
    ) != null);
}

test "integration DHT cache: short shutdown preserves unprobed tail beyond the candidate pool" {
    const io = std.testing.io;
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var sockets: [70]Io.net.Socket = undefined;
    var count: usize = 0;
    defer for (sockets[0..count]) |socket| socket.close(io);
    for (&sockets) |*socket| {
        socket.* = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
        count += 1;
    }
    var cached: Cached = undefined;
    try cached.init();
    defer cached.deinit();
    var original: [64 + 70 * 26]u8 = undefined;
    const expected = try many_cached_contacts(&cached.session.state, &sockets, &original);
    for (0..2) |_| {
        try cached.start(local, 500, null);
        try std.testing.expectEqual(@as(usize, 0), (try cached.nodes(@splat('D'))).len);
        try finish_pending_replay(&cached);
        var actual: [49009]u8 = undefined;
        const saved = try cache_bytes(&cached.session.state, &actual);
        try std.testing.expectEqualSlices(u8, expected, saved);
    }
}
