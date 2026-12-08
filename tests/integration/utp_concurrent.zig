const std = @import("std");
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const network = @import("network.zig");

const Relay = struct {
    socket: Io.net.Socket,
    upstream: Io.net.IpAddress,
    client: ?Io.net.IpAddress = null,
    gate_after_bytes: ?usize,
    released: std.atomic.Value(bool) = .init(false),
    gated: Io.Event = .unset,
    held: [1500]u8 = undefined,
    held_len: usize = 0,
    replayed: bool = false,
    data_bytes: usize = 0,
    packets: usize = 0,
    connection_id: ?u16 = null,
    server_sequence: u16 = 0,
    wire_id: ?u16 = null,
    original_id: ?u16 = null,

    fn serve(self: *Relay) !void {
        const io = std.testing.io;
        const finish = network.deadline(io, 20000);
        const finish_ms = Io.Clock.awake.now(io).toMilliseconds() + 20000;
        var bytes: [1501]u8 = undefined;
        for (0..32768) |_| {
            try io.checkCancel();
            if (Io.Clock.awake.now(io).toMilliseconds() >= finish_ms) return error.Timeout;
            if (self.held_len != 0 and !self.replayed and self.released.load(.acquire)) {
                const client = self.client orelse return error.MissingRelayClient;
                try self.socket.sendTimeout(io, &client, self.held[0..self.held_len], finish);
                self.replayed = true;
            }
            const timeout = network.deadline(io, 20);
            const received = self.socket.receiveTimeout(io, &bytes, timeout) catch |err|
                switch (err) {
                    error.Timeout => continue,
                    else => return err,
                };
            if (received.flags.trunc or received.data.len > 1500) return error.RelayPacketLimit;
            self.packets += 1;
            const source = bytes[0..received.data.len];
            if (self.upstream.eql(&received.from)) {
                if (source.len >= 20) self.server_sequence = sequence_of(source);
                try self.translate(source, true);
                if (try self.gate(source)) continue;
                const client = self.client orelse return error.MissingRelayClient;
                try self.socket.sendTimeout(io, &client, source, finish);
            } else {
                if (self.client) |client| {
                    if (!client.eql(&received.from)) return error.UnexpectedRelayClient;
                } else self.client = received.from;
                if (source.len >= 20 and source[0] == 0x41) {
                    const id = std.mem.readInt(u16, source[2..4], .big);
                    self.connection_id = self.wire_id orelse id;
                }
                try self.translate(source, false);
                try self.socket.sendTimeout(io, &self.upstream, source, finish);
            }
        }
        return error.RelayPacketLimit;
    }

    fn translate(self: *Relay, bytes: []u8, from_server: bool) !void {
        const wire_id = self.wire_id orelse return;
        if (bytes.len < 20) return error.TruncatedRelayPacket;
        const id = std.mem.readInt(u16, bytes[2..4], .big);
        const syn = bytes[0] == 0x41;
        if (!from_server and syn) {
            if (self.original_id) |previous| {
                if (previous != id) return error.UnexpectedConnectionId;
            } else self.original_id = id;
        }
        const original_id = self.original_id orelse return error.MissingConnectionId;
        const expected = if (from_server) wire_id else if (syn) original_id else original_id +% 1;
        if (id != expected) return error.UnexpectedConnectionId;
        const mapped = if (from_server) original_id else if (syn) wire_id else wire_id +% 1;
        std.mem.writeInt(u16, bytes[2..4], mapped, .big);
    }

    fn gate(self: *Relay, bytes: []const u8) !bool {
        if (bytes.len < 20 or bytes[0] != 0x01) return false;
        self.data_bytes += bytes.len - 20;
        const threshold = self.gate_after_bytes orelse return false;
        if (self.released.load(.acquire) or self.data_bytes <= threshold) return false;
        if (self.held_len == 0) {
            @memcpy(self.held[0..bytes.len], bytes);
            self.held_len = bytes.len;
            self.gated.set(std.testing.io);
        }
        return true;
    }

    fn reset(self: *Relay) !void {
        const id = self.connection_id orelse return error.MissingConnectionId;
        const bytes = packet(.{ .kind = 0x31, .id = id +% 1, .ack = self.server_sequence });
        try self.socket.sendTimeout(
            std.testing.io,
            &self.upstream,
            &bytes,
            network.deadline(std.testing.io, 1000),
        );
    }
};

fn sequence_of(bytes: []const u8) u16 {
    return std.mem.readInt(u16, bytes[16..18], .big);
}

fn report(relay: *const Relay) void {
    std.debug.print("uTP relay: packets={d} data={d} held={d} released={any} replayed={any}\n", .{
        relay.packets,                 relay.data_bytes, relay.held_len,
        relay.released.load(.acquire), relay.replayed,
    });
}

const Packet = struct { kind: u8, id: u16, sequence: u16 = 100, ack: u16 = 0 };

fn packet(options: Packet) [20]u8 {
    var bytes: [20]u8 = @splat(0);
    bytes[0] = options.kind;
    std.mem.writeInt(u16, bytes[2..4], options.id, .big);
    std.mem.writeInt(u32, bytes[4..8], 1, .big);
    std.mem.writeInt(u32, bytes[12..16], 65536, .big);
    std.mem.writeInt(u16, bytes[16..18], options.sequence, .big);
    std.mem.writeInt(u16, bytes[18..20], options.ack, .big);
    return bytes;
}

fn socket() !Io.net.Socket {
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    return address.bind(std.testing.io, .{ .mode = .dgram, .protocol = .udp });
}

fn seed(state: *context.Context, limit: []const u8, timeout: []const u8) !std.process.Child {
    try state.write("data", &state.data.data);
    return state.spawn(&.{ "seed-utp", "data.torrent", "127.0.0.1:0", "data", timeout, limit });
}

fn endpoint(address: Io.net.IpAddress, buffer: []u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{f}", .{address});
}

const Fetch = struct {
    address: Io.net.IpAddress,
    path: []const u8,
    resume_existing: bool = false,
};

fn fetch(state: *context.Context, options: Fetch) !std.process.Child {
    var text: [64]u8 = undefined;
    return state.spawn(&.{
        if (options.resume_existing) "resume-utp" else "fetch-utp",
        "data.torrent",
        try endpoint(options.address, &text),
        options.path,
        "18000",
    });
}

fn finish_child(state: *context.Context, child: *std.process.Child, timeout_ms: u32) !void {
    const result = try process.finish(
        std.testing.io,
        child,
        timeout_ms,
        &state.stdout,
        &state.stderr,
    );
    if (result.stderr.len != 0) std.debug.print("concurrent uTP: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
}

fn wait_gated(relay: *Relay) !void {
    try relay.gated.wait(std.testing.io);
}

fn cancel_relay(future: anytype) !void {
    _ = future.cancel(std.testing.io) catch |err| switch (err) {
        error.Canceled => {},
        else => return err,
    };
}

fn expect_bytes(state: *context.Context, name: []const u8, expected: []const u8) !void {
    const io = std.testing.io;
    const file = try state.directory.dir.openFile(io, name, .{});
    defer file.close(io);
    try std.testing.expectEqual(@as(u64, expected.len), (try file.stat(io)).size);
    var buffer: [65536]u8 = undefined;
    var offset: usize = 0;
    while (offset < expected.len) {
        const count = @min(expected.len - offset, buffer.len);
        const actual = try file.readPositionalAll(io, buffer[0..count], offset);
        try std.testing.expectEqual(count, actual);
        try std.testing.expectEqualSlices(u8, expected[offset..][0..count], buffer[0..count]);
        offset += count;
    }
}

fn two_clients(state: *context.Context, data: []const u8) !void {
    const io = std.testing.io;
    try state.write("data", data);
    var seeder = try state.spawn(&.{
        "seed-utp", "data.torrent", "127.0.0.1:0", "data", "20000", "2",
    });
    defer seeder.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&seeder, &ready);
    var proxy: Relay = .{
        .socket = try socket(),
        .upstream = address,
        .gate_after_bytes = 0,
        .wire_id = 65535,
    };
    defer proxy.socket.close(io);
    var relay = try io.concurrent(Relay.serve, .{&proxy});
    errdefer report(&proxy);
    defer _ = relay.cancel(io) catch {};
    var first = try fetch(state, .{ .address = proxy.socket.address, .path = "first" });
    defer first.kill(io);
    try network.bounded(io, wait_gated, .{&proxy}, 3000);
    var second_proxy: Relay = .{
        .socket = try socket(),
        .upstream = address,
        .gate_after_bytes = null,
        .wire_id = 65535,
    };
    defer second_proxy.socket.close(io);
    var second_relay = try io.concurrent(Relay.serve, .{&second_proxy});
    errdefer report(&second_proxy);
    defer _ = second_relay.cancel(io) catch {};
    var second = try fetch(state, .{ .address = second_proxy.socket.address, .path = "second" });
    defer second.kill(io);
    try finish_child(state, &second, 15000);
    try expect_bytes(state, "second", data);
    try std.testing.expect(!proxy.released.load(.acquire));
    proxy.released.store(true, .release);
    try finish_child(state, &first, 15000);
    try expect_bytes(state, "first", data);
    try finish_child(state, &seeder, 4000);
    try cancel_relay(&relay);
    try cancel_relay(&second_relay);
    try std.testing.expect(proxy.held_len > 20 and proxy.replayed);
    try std.testing.expectEqual(@as(?u16, 65535), proxy.connection_id);
    try std.testing.expectEqual(@as(?u16, 65535), second_proxy.connection_id);
    try expect_bytes(state, "data", data);
}

test "integration utp concurrent: second transfer completes while first stream is gated" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try two_clients(&state, &state.data.data);
}

test "integration utp concurrent: separate staging across two 4MiB piece streams" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const piece_bytes = 4 * 1024 * 1024;
    const data = try std.testing.allocator.alloc(u8, piece_bytes + 123);
    defer std.testing.allocator.free(data);
    for (data, 0..) |*byte, index| byte.* = @intCast(index % 251);
    var hashes: [40]u8 = undefined;
    std.crypto.hash.Sha1.hash(data[0..piece_bytes], hashes[0..20], .{});
    std.crypto.hash.Sha1.hash(data[piece_bytes..], hashes[20..40], .{});
    var metainfo: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&metainfo);
    try writer.print("d4:infod6:lengthi{d}e4:name5:large12:piece lengthi{d}e6:pieces40:", .{
        data.len, piece_bytes,
    });
    try writer.writeAll(&hashes);
    try writer.writeAll("ee");
    try state.write("data.torrent", writer.buffered());
    try two_clients(&state, data);
}

fn send(socket_value: Io.net.Socket, address: Io.net.IpAddress, options: Packet) !void {
    const bytes = packet(options);
    try socket_value.sendTimeout(
        std.testing.io,
        &address,
        &bytes,
        network.deadline(std.testing.io, 1000),
    );
}

fn has_state(socket_value: Io.net.Socket, address: Io.net.IpAddress, id: u16, ms: u32) !bool {
    return try state_sequence(socket_value, address, id, ms) != null;
}

fn state_sequence(socket_value: Io.net.Socket, address: Io.net.IpAddress, id: u16, ms: u32) !?u16 {
    const io = std.testing.io;
    const until = network.deadline(io, ms);
    var bytes: [1501]u8 = undefined;
    for (0..32) |_| {
        const received = socket_value.receiveTimeout(io, &bytes, until) catch |err| {
            if (err == error.Timeout) return null;
            return err;
        };
        if (!received.from.eql(&address) or received.flags.trunc or received.data.len < 20)
            return error.UnexpectedUtpDatagram;
        if (bytes[0] == 0x21 and std.mem.readInt(u16, bytes[2..4], .big) == id)
            return std.mem.readInt(u16, bytes[16..18], .big);
    }
    return error.UtpPacketLimit;
}

test "integration utp concurrent: source and ID isolation preserve full slots and recycling" {
    const io = std.testing.io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    var seeder = try seed(&state, "4", "15000");
    defer seeder.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&seeder, &ready);
    const a = try socket();
    defer a.close(io);
    const b = try socket();
    defer b.close(io);
    const outsider = try socket();
    defer outsider.close(io);
    try send(a, address, .{ .kind = 0x41, .id = 65535 });
    const a_ack = try state_sequence(a, address, 65535, 1000) orelse return error.MissingState;
    try send(b, address, .{ .kind = 0x41, .id = 42 });
    const b_ack = try state_sequence(b, address, 42, 1000) orelse return error.MissingState;
    try send(outsider, address, .{ .kind = 0x31, .id = 0, .ack = a_ack });
    try send(a, address, .{ .kind = 0x31, .id = 43, .ack = b_ack });
    try send(outsider, address, .{ .kind = 0x41, .id = 500 });
    try std.testing.expect(!try has_state(outsider, address, 500, 300));
    try send(a, address, .{ .kind = 0x31, .id = 0, .ack = a_ack });
    const outsider_ack = try state_sequence(outsider, address, 500, 1000) orelse
        return error.MissingState;
    try send(outsider, address, .{ .kind = 0x31, .id = 501, .ack = outsider_ack });
    var proxy: Relay = .{
        .socket = try socket(),
        .upstream = address,
        .gate_after_bytes = 0,
    };
    defer proxy.socket.close(io);
    var relay = try io.concurrent(Relay.serve, .{&proxy});
    errdefer report(&proxy);
    defer _ = relay.cancel(io) catch {};
    var healthy = try fetch(&state, .{ .address = proxy.socket.address, .path = "healthy" });
    defer healthy.kill(io);
    try network.bounded(io, wait_gated, .{&proxy}, 3000);
    try send(b, address, .{ .kind = 0x31, .id = 43, .ack = b_ack });
    proxy.released.store(true, .release);
    try finish_child(&state, &healthy, 12000);
    try state.expect_file("healthy", &state.data.data);
    try finish_child(&state, &seeder, 4000);
    try cancel_relay(&relay);
    try state.expect_file("data", &state.data.data);
}

test "integration utp concurrent: persistent deadline survives hostile UDP and releases port" {
    const io = std.testing.io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    var seeder = try seed(&state, "0", "600");
    defer seeder.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&seeder, &ready);
    const noise = try socket();
    defer noise.close(io);
    var bytes: [1501]u8 = @splat(0);
    for (0..16) |index| {
        bytes[0] = if (index % 2 == 0) 0x42 else 0xf1;
        const length = if (index == 0) bytes.len else index;
        try noise.sendTimeout(io, &address, bytes[0..length], network.deadline(io, 1000));
    }
    try finish_child(&state, &seeder, 3000);
    const rebound = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    rebound.close(io);
    try state.expect_file("data", &state.data.data);
}

fn wait_partial(state: *context.Context) !void {
    const io = std.testing.io;
    var bytes: [40001]u8 = undefined;
    for (0..100) |_| {
        const actual = state.directory.dir.readFile(io, "partial", &bytes) catch |err| {
            if (err != error.FileNotFound) return err;
            try io.sleep(.fromMilliseconds(20), .awake);
            continue;
        };
        if (actual.len >= 32768 and std.mem.eql(u8, actual[0..32768], state.data.data[0..32768])) {
            try std.testing.expect(!std.mem.eql(u8, actual, &state.data.data));
            return;
        }
        try io.sleep(.fromMilliseconds(20), .awake);
    }
    return error.VerifiedPrefixNotWritten;
}

test "integration utp concurrent: interrupted verified prefix resumes after peer slot reset" {
    const io = std.testing.io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    var seeder = try seed(&state, "2", "20000");
    defer seeder.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&seeder, &ready);
    var proxy: Relay = .{ .socket = try socket(), .upstream = address, .gate_after_bytes = 34000 };
    defer proxy.socket.close(io);
    var relay = try io.concurrent(Relay.serve, .{&proxy});
    errdefer report(&proxy);
    defer _ = relay.cancel(io) catch {};
    var first = try fetch(&state, .{ .address = proxy.socket.address, .path = "partial" });
    defer first.kill(io);
    try network.bounded(io, wait_gated, .{&proxy}, 5000);
    try wait_partial(&state);
    first.kill(io);
    try cancel_relay(&relay);
    try proxy.reset();
    var resumed_proxy: Relay = .{
        .socket = try socket(),
        .upstream = address,
        .gate_after_bytes = null,
    };
    defer resumed_proxy.socket.close(io);
    var resumed_relay = try io.concurrent(Relay.serve, .{&resumed_proxy});
    errdefer report(&resumed_proxy);
    defer _ = resumed_relay.cancel(io) catch {};
    var resumed = try fetch(&state, .{
        .address = resumed_proxy.socket.address,
        .path = "partial",
        .resume_existing = true,
    });
    defer resumed.kill(io);
    try finish_child(&state, &resumed, 12000);
    try state.expect_file("partial", &state.data.data);
    try finish_child(&state, &seeder, 4000);
    try cancel_relay(&resumed_relay);
    try std.testing.expect(resumed_proxy.data_bytes > 7233 and resumed_proxy.data_bytes < 32768);
    try state.expect_file("data", &state.data.data);
}
