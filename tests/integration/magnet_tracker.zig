const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const magnet = @import("magnet.zig");
const metadata = @import("metadata_peer.zig");
const tcp = @import("tcp_peer.zig");

const Mode = enum { valid, empty, failure, malformed, silent };
const Options = struct {
    trackers: []const Mode = &.{.valid},
    peers: []const magnet.Modes = &.{.{}},
    suffix: []const u8 = "/announce?auth=a%2Bb&other=c",
    named: bool = false,
    ipv6: bool = false,
    duplicate: bool = false,
    overflow: bool = false,
    expected: ?[]const u8 = null,
    timeout: []const u8 = "3000",
    left: [2]u64 = .{ 1, 1 },
};
const Shared = struct {
    identity: metadata.Identity = .{},
    key: ?[4]u8 = null,
    mutex: Io.Mutex = .init,

    fn observe(self: *Shared, packet: []const u8) !void {
        try self.identity.observe(packet[36..56]);
        try self.mutex.lock(testing_io);
        defer self.mutex.unlock(testing_io);
        if (self.key) |key| {
            try std.testing.expectEqualSlices(u8, &key, packet[88..92]);
        } else self.key = packet[88..92].*;
    }
};
const Tracker = struct {
    socket: Io.net.Socket,
    mode: Mode,
    ports: [65]u16 = undefined,
    ports_len: usize = 0,
    suffix: []const u8,
    left: u64,
    shared: *Shared,
    hash: [20]u8,
};

fn url_data(encoded: []const u8, expected: []const u8) !void {
    var offset: usize = 0;
    var matched: usize = 0;
    while (offset < encoded.len) {
        const kind = encoded[offset];
        offset += 1;
        if (kind == 0) break;
        if (kind == 1) continue;
        if (offset == encoded.len) return error.TruncatedOption;
        const len = encoded[offset];
        offset += 1;
        if (len > encoded.len - offset) return error.TruncatedOption;
        if (kind == 2) {
            if (len > expected.len - matched) return error.InvalidUrlData;
            try std.testing.expectEqualStrings(
                expected[matched..][0..len],
                encoded[offset..][0..len],
            );
            matched += len;
        }
        offset += len;
    }
    try std.testing.expectEqual(expected.len, matched);
}

fn tracker(state: *Tracker) anyerror!void {
    const io = testing_io;
    const timeout = network.deadline(io, 5000);
    var packet: [4096]u8 = undefined;
    const connect = try state.socket.receiveTimeout(io, &packet, timeout);
    try std.testing.expectEqual(@as(usize, 16), connect.data.len);
    try std.testing.expectEqual(@as(u64, 0x41727101980), std.mem.readInt(u64, packet[0..8], .big));
    try std.testing.expectEqual(@as(u32, 0), std.mem.readInt(u32, packet[8..12], .big));
    const address = connect.from;
    if (state.mode == .silent) {
        if (state.socket.receiveTimeout(io, &packet, network.deadline(io, 200))) |_| {
            return error.PrematureRetransmission;
        } else |err| switch (err) {
            error.Timeout => return,
            else => return err,
        }
    }
    var response: [2048]u8 = @splat(0);
    @memcpy(response[4..8], packet[12..16]);
    if (state.mode == .failure) {
        std.mem.writeInt(u32, response[0..4], 3, .big);
        return state.socket.sendTimeout(io, &address, response[0..8], timeout);
    }
    std.mem.writeInt(u64, response[8..16], 123, .big);
    try state.socket.sendTimeout(io, &address, response[0..16], timeout);
    const announce = try state.socket.receiveTimeout(io, &packet, timeout);
    try std.testing.expect(announce.data.len >= 98);
    try std.testing.expect(address.eql(&announce.from));
    try std.testing.expectEqual(@as(u64, 123), std.mem.readInt(u64, packet[0..8], .big));
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, packet[8..12], .big));
    try std.testing.expectEqualSlices(u8, &state.hash, packet[16..36]);
    try state.shared.observe(announce.data);
    try std.testing.expectEqual(state.left, std.mem.readInt(u64, packet[64..72], .big));
    try std.testing.expect(std.mem.readInt(u16, packet[96..98], .big) != 0);
    try std.testing.expectEqual(@as(u32, 64), std.mem.readInt(u32, packet[92..96], .big));
    try url_data(announce.data[98..], state.suffix);
    std.mem.writeInt(u32, response[0..4], 1, .big);
    @memcpy(response[4..8], packet[12..16]);
    std.mem.writeInt(u32, response[8..12], 1800, .big);
    std.mem.writeInt(u32, response[12..16], 1, .big);
    std.mem.writeInt(u32, response[16..20], @intCast(state.ports_len), .big);
    const width: usize = if (state.socket.address == .ip4) 6 else 18;
    for (state.ports[0..state.ports_len], 0..) |port, index| {
        const entry = response[20 + width * index ..][0..width];
        if (width == 6) @memcpy(entry[0..4], &[_]u8{ 127, 0, 0, 1 }) else entry[15] = 1;
        std.mem.writeInt(u16, entry[width - 2 ..][0..2], port, .big);
    }
    const length = 20 + width * state.ports_len;
    if (state.mode == .malformed) response[length] = 'x';
    try state.socket.sendTimeout(
        io,
        &address,
        response[0 .. length + @intFromBool(state.mode == .malformed)],
        timeout,
    );
}

fn dns(socket: *Io.net.Socket, stop: *std.atomic.Value(bool)) !void {
    const io = testing_io;
    var requests: usize = 0;
    while (!stop.load(.acquire)) {
        var packet: [4096]u8 = undefined;
        const query = socket.receiveTimeout(
            io,
            &packet,
            network.deadline(io, 100),
        ) catch |err| switch (err) {
            error.Timeout => continue,
            else => return err,
        };
        requests += 1;
        if (requests > 32) return error.DnsBudgetExhausted;
        var offset: usize = 12;
        while (offset < query.data.len and packet[offset] != 0) {
            const length = packet[offset];
            if (length > 63 or length + 1 > query.data.len - offset) return error.InvalidDns;
            offset += length + 1;
        }
        if (offset + 5 > query.data.len) return error.InvalidDns;
        const end = offset + 5;
        const kind = std.mem.readInt(u16, packet[offset + 1 ..][0..2], .big);
        const count: u16 = @intFromBool(kind == 1);
        var response: [4096]u8 = @splat(0);
        @memcpy(response[0..2], packet[0..2]);
        std.mem.writeInt(u16, response[2..4], 0x8180, .big);
        std.mem.writeInt(u16, response[4..6], 1, .big);
        std.mem.writeInt(u16, response[6..8], count, .big);
        @memcpy(response[12..end], packet[12..end]);
        const answer = "\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x1e\x00\x04\x7f\x00\x00\x01";
        if (count != 0) @memcpy(response[end..][0..answer.len], answer);
        try socket.sendTimeout(
            io,
            &query.from,
            response[0 .. end + if (count == 1) answer.len else @as(usize, 0)],
            network.deadline(io, 1000),
        );
    }
}

fn escaped(writer: *Io.Writer, bytes: []const u8) !void {
    const alphabet = "0123456789ABCDEF";
    for (bytes) |byte| {
        if (std.ascii.isAlphanumeric(byte) or byte == '-' or byte == '_' or byte == '.') {
            try writer.writeByte(byte);
        } else {
            try writer.writeAll(&[_]u8{ '%', alphabet[byte >> 4], alphabet[byte & 15] });
        }
    }
}

const Environment = struct {
    state: context.Context,
    state_initialized: bool = false,
    shared: Shared = .{},
    listeners: [2]Io.net.Server = undefined,
    listeners_len: usize = 0,
    trackers: [2]Tracker = undefined,
    trackers_len: usize = 0,
    workers: [4]Io.Future(anyerror!void) = undefined,
    workers_len: usize = 0,
    records: [2]tcp.Observations = .{ .{}, .{} },

    fn init(self: *Environment, options: Options, uri: *Io.Writer) !void {
        const io = testing_io;
        try self.state.init();
        self.state_initialized = true;
        const hash = std.fmt.bytesToHex(self.state.data.info_hash, .lower);
        try uri.print("magnet:?xt=urn:btih:{s}", .{hash});
        const address: Io.net.IpAddress = if (options.ipv6)
            .{ .ip6 = .loopback(0) }
        else
            .{ .ip4 = .loopback(0) };
        for (options.peers, 0..) |modes, index| {
            self.listeners[index] = address.listen(io, .{ .kernel_backlog = 2 }) catch |err| {
                if (options.ipv6) return error.SkipZigTest;
                return err;
            };
            self.listeners_len += 1;
            self.workers[self.workers_len] = try io.concurrent(magnet.serve, .{
                io,
                &self.listeners[index],
                modes,
                self.state.data.info[0..self.state.data.info_len],
                &self.state.data,
                &self.shared.identity,
                &self.records[index],
                null,
            });
            self.workers_len += 1;
        }
        for (
            options.trackers,
            0..,
        ) |mode, index| try self.add_tracker(options, uri, address, mode, index);
    }

    fn add_tracker(
        self: *Environment,
        options: Options,
        uri: *Io.Writer,
        address: Io.net.IpAddress,
        mode: Mode,
        index: usize,
    ) !void {
        const io = testing_io;
        self.trackers[index] = .{
            .socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp }),
            .mode = mode,
            .suffix = options.suffix,
            .left = options.left[index],
            .shared = &self.shared,
            .hash = self.state.data.info_hash,
        };
        self.trackers_len += 1;
        const target = &self.trackers[index];
        if (options.overflow) {
            for (0..65) |port| target.ports[port] = @intCast(port + 1);
            target.ports_len = 65;
        } else if (mode != .empty) {
            for (self.listeners[0..self.listeners_len], 0..) |listener, peer_index| {
                if (options.trackers.len > 1 and options.peers.len > 1 and peer_index != index) {
                    continue;
                }
                target.ports[target.ports_len] = listener.socket.address.getPort();
                target.ports_len += 1;
            }
        }
        var url_buffer: [1024]u8 = undefined;
        const hostname = if (options.named)
            "tracker.test"
        else if (options.ipv6) "[::1]" else "127.0.0.1";
        const url = try std.fmt.bufPrint(&url_buffer, "udp://{s}:{d}{s}", .{
            hostname, target.socket.address.getPort(), options.suffix,
        });
        for (0..@as(usize, if (options.duplicate and index == 0) 2 else 1)) |_| {
            try uri.writeAll("&tr=");
            try escaped(uri, url);
        }
        self.workers[self.workers_len] = try io.concurrent(tracker, .{target});
        self.workers_len += 1;
    }

    fn deinit(self: *Environment) void {
        const io = testing_io;
        for (self.workers[0..self.workers_len]) |*worker| _ = worker.cancel(io) catch {};
        for (self.trackers[0..self.trackers_len]) |*item| item.socket.close(io);
        for (self.listeners[0..self.listeners_len]) |*item| item.deinit(io);
        if (self.state_initialized) self.state.deinit();
    }
};

fn invoke(state: *context.Context, uri: []const u8, options: Options) !void {
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var socket = try address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(io);
    var stop: std.atomic.Value(bool) = .init(false);
    var worker = if (options.named) try io.concurrent(dns, .{ &socket, &stop }) else null;
    defer if (worker) |*future| {
        stop.store(true, .release);
        _ = future.cancel(io) catch {};
    };
    var endpoint: [64]u8 = undefined;
    const text = try std.fmt.bufPrint(&endpoint, "{f}", .{socket.address});
    const args = [_][]const u8{ "magnet", uri, "download", options.timeout, text };
    const result = try state.invoke(args[0..if (options.named) 5 else @as(usize, 4)]);
    stop.store(true, .release);
    if (worker) |*future| try future.await(io);
    try context.expect_result(result, options.expected);
    if (options.expected == null) try state.expect_file("download", &state.data.data) else {
        try std.testing.expectError(
            error.FileNotFound,
            state.directory.dir.openFile(io, "download", .{}),
        );
    }
}

fn transfer(options: Options) ![2]u8 {
    var env: Environment = .{ .state = undefined };
    var bytes: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&bytes);
    defer env.deinit();
    try env.init(options, &writer);
    try invoke(&env.state, writer.buffered(), options);
    for (env.workers[0..env.workers_len]) |*worker| try worker.await(testing_io);
    return .{ env.records[0].pieces, env.records[1].pieces };
}

fn hostname_peer(hostname: []const u8, named: bool) !void {
    var env: Environment = .{ .state = undefined };
    try env.state.init();
    env.state_initialized = true;
    defer env.deinit();
    const io = testing_io;
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    env.listeners[0] = try address.listen(io, .{ .kernel_backlog = 2 });
    env.listeners_len = 1;
    env.workers[0] = try io.concurrent(magnet.serve, .{
        io,                                              &env.listeners[0], magnet.Modes{},
        env.state.data.info[0..env.state.data.info_len], &env.state.data,   &env.shared.identity,
        &env.records[0],                                 null,
    });
    env.workers_len = 1;
    var uri: [256]u8 = undefined;
    const hash = std.fmt.bytesToHex(env.state.data.info_hash, .lower);
    const text = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}&x.pe={s}:{d}", .{
        hash, hostname, env.listeners[0].socket.address.getPort(),
    });
    try invoke(&env.state, text, .{ .named = named });
    try env.workers[0].await(io);
}

test "integration magnet tracker: test_tracker_only_magnet" {
    _ = try transfer(.{});
}
test "integration magnet tracker: test_url_data_spans_multiple_options" {
    var suffix: [276]u8 = @splat('p');
    suffix[0] = '/';
    @memcpy(suffix[261..], "?auth=a%2Bb&x=y");
    _ = try transfer(.{ .suffix = &suffix });
}
test "integration magnet tracker: test_duplicate_tracker_is_not_reannounced" {
    _ = try transfer(.{ .duplicate = true });
}
test "integration magnet tracker: test_metadata_failure_moves_to_next_tracker" {
    _ = try transfer(.{ .trackers = &.{ .valid, .valid }, .peers = &.{
        .{ .metadata_mode = .wrong_hash, .data_mode = null }, .{},
    } });
}
test "integration magnet tracker: data failure preserves metadata and verified pieces" {
    const masks = try transfer(.{ .trackers = &.{ .valid, .valid }, .peers = &.{
        .{ .data_mode = .partial }, .{ .metadata_mode = null },
    }, .left = .{ 1, 7233 } });
    try std.testing.expectEqual(@as(u8, 2), masks[1]);
}
test "integration magnet tracker: test_empty_tracker_falls_back" {
    _ = try transfer(.{ .trackers = &.{ .empty, .valid } });
}
test "integration magnet tracker: test_tracker_failure_falls_back" {
    _ = try transfer(.{ .trackers = &.{ .failure, .valid } });
}
test "integration magnet tracker: test_malformed_tracker_falls_back" {
    _ = try transfer(.{ .trackers = &.{ .malformed, .valid } });
}
test "integration magnet tracker: test_empty_swarm_does_not_create_output" {
    _ = try transfer(.{ .trackers = &.{.empty}, .peers = &.{}, .expected = "NoPeers" });
}
test "integration magnet tracker: test_tracker_deadline_does_not_create_output" {
    _ = try transfer(.{
        .trackers = &.{.silent},
        .peers = &.{},
        .expected = "Timeout",
        .timeout = "100",
    });
}
test "integration magnet tracker: test_peer_capacity_drops_excess_tracker_peers" {
    const refused = if (builtin.os.tag == .windows) "Timeout" else "ConnectionRefused";
    _ = try transfer(.{ .peers = &.{}, .overflow = true, .expected = refused });
}
test "integration magnet tracker: test_tracker_hostname_uses_explicit_bounded_dns" {
    _ = try transfer(.{ .named = true });
}
test "integration magnet tracker: test_explicit_peer_hostname_uses_bounded_dns" {
    try hostname_peer("seed.test", true);
}
test "integration magnet tracker: test_localhost_peer_uses_local_resolution" {
    try hostname_peer("localhost", false);
}
test "integration magnet tracker: test_ipv6_tracker_and_peer" {
    _ = try transfer(.{ .ipv6 = true });
}
