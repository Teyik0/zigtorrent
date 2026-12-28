const std = @import("std");
const builtin = @import("builtin");
const testing = @import("../io/testing.zig");
const packet = @import("../net/utp/packet.zig");
const socket_failure = @import("../io/socket_failure.zig");
const engine_module = @import("engine.zig");
const Io = std.Io;

const Engine = engine_module.Engine;
const testing_io = testing.io();
const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
const pause_ms = @import("../net/utp/multiplexer.zig").network_error_pause_ms;
const faults_raised = 3;
const answer_ms = 1500;
const observed_ms = 1000;
const poll_ms = 5;
const polls_max = 4000;
const close_ms_max = if (builtin.os.tag == .windows) 10_000 else 5000;
const payload_bytes = 1024 * 1024;
const piece_bytes = 16 * 1024;
const pieces_count = payload_bytes / piece_bytes;

const Family = enum { utp, dht };

const Node = struct {
    engine: *Engine,
    faults: testing.ReceiveFaults,

    fn init(self: *Node) !void {
        self.engine = try open_engine();
        const runtime = &self.engine.runtime;
        const faulty = self.faults.install(runtime.io());
        runtime.vtable.batchAwaitConcurrent = faulty.vtable.batchAwaitConcurrent;
        runtime.vtable.operate = faulty.vtable.operate;
    }

    fn deinit(self: *Node) void {
        close_engine(self.engine);
        self.faults.uninstall();
    }

    fn start_dht(self: *Node, address: Io.net.IpAddress) !Io.net.IpAddress {
        const started = try self.engine.dht_start_listen(.{
            .address_ip4 = address,
            .bootstrap = .{ .ip4 = .loopback(9) },
        });
        return started.ip4.bound_address.?;
    }

    fn expect_survives(self: *Node, family: Family, target: Io.net.IpAddress) !void {
        try std.testing.expect(try answers(family, target));
        self.faults.raise(faults_raised);
        _ = try answers(family, target);
        try wait_raised(&self.faults);
        try std.testing.expect(try answers(family, target));
        try std.testing.expectEqual(@as(u32, faults_raised), self.faults.raised_count());
    }
};

fn open_engine() !*Engine {
    const engine = try std.testing.allocator.create(Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{ .transfers_limit = 2 });
    return engine;
}

fn close_engine(engine: *Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

fn wait_raised(faults: *const testing.ReceiveFaults) !void {
    for (0..polls_max) |_| {
        if (faults.raised_count() != 0) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn answers(family: Family, target: Io.net.IpAddress) !bool {
    const socket = try loopback.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(testing_io);
    const timeout = (Io.Timeout{ .duration = .{
        .clock = .awake,
        .raw = .fromMilliseconds(answer_ms),
    } }).toDeadline(testing_io);
    var output: [packet.header_bytes]u8 = undefined;
    const request = switch (family) {
        .dht => "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping1:t2:f01:y1:qe",
        .utp => try packet.encode(.{
            .kind = .syn,
            .connection_id = 1000,
            .timestamp_us = 1,
            .timestamp_difference_us = 0,
            .window_size = 65536,
            .seq_nr = 7,
            .ack_nr = 0,
        }, &output),
    };
    try socket.sendTimeout(testing_io, &target, request, timeout);
    var bytes: [1500]u8 = undefined;
    const reply = socket.receiveTimeout(testing_io, &bytes, timeout) catch |err| switch (err) {
        error.Timeout => return false,
        else => return err,
    };
    return switch (family) {
        .dht => std.mem.indexOf(u8, reply.data, "1:t2:f0") != null,
        .utp => (try packet.decode(reply.data)).kind == .state,
    };
}

test "engine receive faults: the uTP listener survives an unknown datagram status" {
    var node: Node = undefined;
    try node.init();
    defer node.deinit();
    _ = try node.engine.listen_tcp(loopback);
    try node.expect_survives(.utp, (try node.engine.listen_utp_snapshot()).address.?);
}

test "engine receive faults: the DHT on the shared socket survives an unknown datagram status" {
    var node: Node = undefined;
    try node.init();
    defer node.deinit();
    const listener = try node.engine.listen_tcp(loopback);
    const address = try node.start_dht(listener.address.?);
    try std.testing.expect(node.engine.dht_shares_utp_socket());
    try node.expect_survives(.dht, address);
}

test "engine receive faults: the DHT on its own socket survives an unknown datagram status" {
    var node: Node = undefined;
    try node.init();
    defer node.deinit();
    const address = try node.start_dht(loopback);
    try std.testing.expect(!node.engine.dht_shares_utp_socket());
    try node.expect_survives(.dht, address);
    try std.testing.expect((try node.engine.dht_snapshot()).listening());
}

test "engine receive faults: a lasting receive error neither spins nor delays the close" {
    var node: Node = undefined;
    try node.init();
    var closed = false;
    defer if (!closed) node.deinit();
    const dht = try node.start_dht(loopback);
    _ = try node.engine.listen_tcp(loopback);
    const utp = (try node.engine.listen_utp_snapshot()).address.?;
    try std.testing.expect(!node.engine.dht_shares_utp_socket());
    node.faults.raise(testing.ReceiveFaults.endless);
    _ = try answers(.dht, dht);
    _ = try answers(.utp, utp);
    const before = node.faults.raised_count();
    const started_ms = Io.Clock.awake.now(testing_io).toMilliseconds();
    try testing_io.sleep(.fromMilliseconds(observed_ms), .awake);
    const raised = node.faults.raised_count() - before;
    const elapsed_ms = Io.Clock.awake.now(testing_io).toMilliseconds() - started_ms;
    const rounds_max: u64 = @intCast(2 * (@divTrunc(elapsed_ms, pause_ms) + 2));
    try std.testing.expect(raised != 0);
    try std.testing.expect(raised <= rounds_max * socket_failure.refused_receives_max);
    const multiplexer = node.engine.utp_ingress.shared_multiplexer().?;
    try std.testing.expect(multiplexer.snapshot(testing_io).network_errors != 0);
    node.faults.raise(0);
    try std.testing.expect(try answers(.dht, dht));
    try std.testing.expect(try answers(.utp, utp));
    node.faults.raise(testing.ReceiveFaults.endless);
    _ = try answers(.utp, utp);
    const closing_ms = Io.Clock.awake.now(testing_io).toMilliseconds();
    node.deinit();
    closed = true;
    const close_ms = Io.Clock.awake.now(testing_io).toMilliseconds() - closing_ms;
    try std.testing.expect(close_ms < close_ms_max);
}

const Source = struct {
    temporary: std.testing.TmpDir,
    info: [pieces_count * 20 + 128]u8,
    torrent: [pieces_count * 20 + 160]u8,
    root: [engine_module.path_bytes_max]u8,
    root_len: usize,

    fn init(self: *Source) ![]const u8 {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.root_len = try self.temporary.dir.realPath(testing_io, &self.root);
        const bytes = try std.testing.allocator.alloc(u8, payload_bytes);
        defer std.testing.allocator.free(bytes);
        for (bytes, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% index / 257);
        try self.temporary.dir.writeFile(testing_io, .{ .sub_path = "utp", .data = bytes });
        const head = try std.fmt.bufPrint(
            &self.info,
            "d6:lengthi{d}e4:name3:utp12:piece lengthi{d}e6:pieces{d}:",
            .{ payload_bytes, piece_bytes, pieces_count * 20 },
        );
        for (0..pieces_count) |index| {
            const digest = self.info[head.len + index * 20 ..][0..20];
            std.crypto.hash.Sha1.hash(bytes[index * piece_bytes ..][0..piece_bytes], digest, .{});
        }
        const length = head.len + pieces_count * 20;
        self.info[length] = 'e';
        return self.info[0 .. length + 1];
    }

    fn path(self: *const Source, name: []const u8, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.root[0..self.root_len], name });
    }
};

fn wait_listening(engine: *Engine, handle: u32) !u16 {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding)
            return snapshot.network.bound_address.?.getPort();
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_verified(engine: *Engine, handle: u32, bytes: u64) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.progress.verified_bytes >= bytes) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine receive faults: a uTP download survives an unknown datagram status" {
    const source = try std.testing.allocator.create(Source);
    defer std.testing.allocator.destroy(source);
    const info = try source.init();
    defer source.temporary.cleanup();
    const torrent = try std.fmt.bufPrint(&source.torrent, "d4:info{s}e", .{info});
    const seeder = try open_engine();
    defer close_engine(seeder);
    var node: Node = undefined;
    try node.init();
    defer node.deinit();
    _ = try seeder.set_rate_limits(0, .{ .upload_limit_bytes_s = payload_bytes / 2 });
    var path: [engine_module.path_bytes_max]u8 = undefined;
    const seed = try seeder.start_seed(.{
        .torrent = torrent,
        .source_path = try source.path("utp", &path),
        .announce_trackers = false,
        .transport = .utp,
    });
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &hash, .{});
    var magnet: [128]u8 = undefined;
    const handle = try node.engine.start(.{
        .magnet = try std.fmt.bufPrint(&magnet, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
            std.fmt.bytesToHex(hash, .lower),
            try wait_listening(seeder, seed),
        }),
        .torrent = torrent,
        .output_path = try source.path("out", &path),
        .transport = .utp,
        .transport_fallback = false,
        .timeout_ms = 60000,
    });
    try wait_verified(node.engine, handle, piece_bytes);
    node.faults.raise(faults_raised);
    try wait_verified(node.engine, handle, payload_bytes);
    try std.testing.expectEqual(@as(u32, faults_raised), node.faults.raised_count());
}
