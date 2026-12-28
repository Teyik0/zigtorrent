const std = @import("std");
const builtin = @import("builtin");
const testing = @import("../io/testing.zig");
const engine_module = @import("engine.zig");
const Io = std.Io;

const Engine = engine_module.Engine;
const testing_io = testing.io();
const observed_ms = 3000;
const first_send_ms_max = 10_000;
const poll_ms = 10;
const sends_max = 100;
const close_ms_max = if (builtin.os.tag == .windows) 10_000 else 5000;
const outage_ms = 3000;
const finish_ms_max = 60_000;
const payload_bytes = 1024 * 1024;
const piece_bytes = 16 * 1024;
const pieces_count = payload_bytes / piece_bytes;
const magnet_hash = "magnet:?xt=urn:btih:1111111111111111111111111111111111111111";

const Family = enum { utp, dht, tracker };

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    refusal: testing.SendRefusal,
    silent: Io.net.Socket,

    fn init(self: *Fixture) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.silent = try loopback.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
        errdefer self.silent.close(testing_io);
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{ .transfers_limit = 2 });
        const runtime = &self.engine.runtime;
        const refused_io = self.refusal.install(runtime.io(), .{ .period = 1 });
        runtime.vtable.batchAwaitConcurrent = refused_io.vtable.batchAwaitConcurrent;
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.refusal.uninstall();
        self.silent.close(testing_io);
        self.temporary.cleanup();
    }

    fn start(self: *Fixture, family: Family) !u32 {
        const address = self.silent.address;
        var magnet: [160]u8 = undefined;
        const text = switch (family) {
            .utp => try std.fmt.bufPrint(&magnet, "{s}&x.pe={f}", .{ magnet_hash, address }),
            .dht => magnet_hash,
            .tracker => try std.fmt.bufPrint(
                &magnet,
                "{s}&tr=udp://{f}/announce",
                .{ magnet_hash, address },
            ),
        };
        if (family == .dht) _ = try self.engine.dht_start_listen(.{
            .address_ip4 = .{ .ip4 = .loopback(0) },
            .bootstrap = address,
        });
        var parent: [engine_module.path_bytes_max]u8 = undefined;
        const length = try self.temporary.dir.realPath(testing_io, &parent);
        var output: [engine_module.path_bytes_max]u8 = undefined;
        return self.engine.start(.{
            .magnet = text,
            .output_path = try std.fmt.bufPrint(&output, "{s}/refused", .{parent[0..length]}),
            .transport = if (family == .utp) .utp else .tcp,
        });
    }

    fn wait_refused(self: *const Fixture) !void {
        for (0..first_send_ms_max / poll_ms) |_| {
            if (self.refusal.refused_count() != 0) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn observe(self: *Fixture, handle: u32, family: Family) !void {
        const cpu = testing.CpuUse.start();
        try testing_io.sleep(.fromMilliseconds(observed_ms), .awake);
        try cpu.expect_mostly_idle();
        try std.testing.expect(self.refusal.refused_count() <= sends_max);
        const snapshot = try self.engine.snapshot(handle);
        try std.testing.expect(!std.mem.eql(u8, snapshot.error_name, "SystemResources"));
        if (family != .dht) return;
        const dht = try self.engine.dht_snapshot();
        try std.testing.expect(dht.listening());
        try std.testing.expect(dht.ip4.traffic.network_errors != 0);
    }
};

fn refuse_every_send(family: Family) !void {
    var fixture: Fixture = undefined;
    try fixture.init();
    var closed = false;
    defer if (!closed) fixture.deinit();
    const handle = try fixture.start(family);
    try fixture.wait_refused();
    try fixture.observe(handle, family);
    const started_ms = Io.Clock.awake.now(testing_io).toMilliseconds();
    fixture.deinit();
    closed = true;
    const elapsed_ms = Io.Clock.awake.now(testing_io).toMilliseconds() - started_ms;
    try std.testing.expect(elapsed_ms < close_ms_max);
}

test "engine: uTP dials all refused for lack of system buffers stay idle and close quickly" {
    try refuse_every_send(.utp);
}

test "engine: DHT queries all refused for lack of system buffers stay idle and close quickly" {
    try refuse_every_send(.dht);
}

test "engine: UDP announces all refused for lack of system buffers stay idle and close quickly" {
    try refuse_every_send(.tracker);
}

const Swarm = struct {
    temporary: std.testing.TmpDir,
    seeder: *Engine,
    leecher: *Engine,
    refusal: testing.SendRefusal,
    parent: [engine_module.path_bytes_max]u8,
    parent_len: usize,
    info: [pieces_count * 20 + 128]u8,
    torrent: [pieces_count * 20 + 160]u8,

    fn init(self: *Swarm, failure: Io.net.Socket.SendError) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
        self.seeder = try open_engine();
        errdefer close_engine(self.seeder);
        self.leecher = try open_engine();
        const runtime = &self.leecher.runtime;
        const faulty = self.refusal.install(runtime.io(), .{ .period = 1, .failure = failure });
        self.refusal.set_active(false);
        runtime.vtable.batchAwaitConcurrent = faulty.vtable.batchAwaitConcurrent;
    }

    fn deinit(self: *Swarm) void {
        close_engine(self.leecher);
        self.refusal.uninstall();
        close_engine(self.seeder);
        self.temporary.cleanup();
    }

    fn write_payload(self: *Swarm) ![]const u8 {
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

    fn path(self: *const Swarm, name: []const u8, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], name });
    }

    fn start(self: *Swarm) !u32 {
        const info = try self.write_payload();
        const torrent = try std.fmt.bufPrint(&self.torrent, "d4:info{s}e", .{info});
        _ = try self.seeder.set_rate_limits(0, .{ .upload_limit_bytes_s = payload_bytes / 4 });
        var output: [engine_module.path_bytes_max]u8 = undefined;
        const seed = try self.seeder.start_seed(.{
            .torrent = torrent,
            .source_path = try self.path("utp", &output),
            .announce_trackers = false,
            .transport = .utp,
        });
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(info, &hash, .{});
        var magnet: [128]u8 = undefined;
        return self.leecher.start(.{
            .magnet = try std.fmt.bufPrint(&magnet, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
                std.fmt.bytesToHex(hash, .lower),
                try wait_seeding(self.seeder, seed),
            }),
            .torrent = torrent,
            .output_path = try self.path("out", &output),
            .transport = .utp,
            .transport_fallback = false,
            .timeout_ms = finish_ms_max,
        });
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

fn wait_seeding(engine: *Engine, handle: u32) !u16 {
    for (0..first_send_ms_max / poll_ms) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding)
            return snapshot.network.bound_address.?.getPort();
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_verified(engine: *Engine, handle: u32, bytes: u64) !void {
    for (0..finish_ms_max / poll_ms) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) {
            std.debug.print("the transfer ended with {s}\n", .{snapshot.error_name});
            return error.UnexpectedTransferFailure;
        }
        if (snapshot.progress.verified_bytes >= bytes) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn expect_dht_answers(target: Io.net.IpAddress) !void {
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const socket = try local.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
    defer socket.close(testing_io);
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } };
    const query = "d1:ad2:id20:abcdefghijklmnopqrste1:q4:ping1:t2:f01:y1:qe";
    try socket.sendTimeout(testing_io, &target, query, timeout);
    var bytes: [1500]u8 = undefined;
    const reply = try socket.receiveTimeout(testing_io, &bytes, timeout);
    try std.testing.expect(std.mem.indexOf(u8, reply.data, "1:t2:f0") != null);
}

const Recovery = enum { finishes, stays_running };

fn survive_outage(failure: Io.net.Socket.SendError, recovery: Recovery) !void {
    const swarm = try std.testing.allocator.create(Swarm);
    defer std.testing.allocator.destroy(swarm);
    try swarm.init(failure);
    defer swarm.deinit();
    const dht = try swarm.leecher.dht_start_listen(.{
        .address_ip4 = .{ .ip4 = .loopback(0) },
        .bootstrap = .{ .ip4 = .loopback(9) },
    });
    const handle = try swarm.start();
    try wait_verified(swarm.leecher, handle, piece_bytes);
    swarm.refusal.set_active(true);
    try testing_io.sleep(.fromMilliseconds(outage_ms), .awake);
    swarm.refusal.set_active(false);
    try std.testing.expect(swarm.refusal.refused_count() != 0);
    switch (recovery) {
        .finishes => try wait_verified(swarm.leecher, handle, payload_bytes),
        .stays_running => {
            const snapshot = try swarm.leecher.snapshot(handle);
            try std.testing.expect(snapshot.state != .failed);
        },
    }
    try std.testing.expect((try swarm.leecher.dht_snapshot()).listening());
    try expect_dht_answers(dht.ip4.bound_address.?);
}

test "engine: a uTP download and the DHT go on after a firewall refused every send" {
    try survive_outage(error.Unexpected, .finishes);
}

test "engine: a uTP download and the DHT go on after the system denied every send" {
    try survive_outage(error.AccessDenied, .finishes);
}

test "engine: a network cut ends neither the uTP download nor the DHT" {
    try survive_outage(error.NetworkUnreachable, .stays_running);
}
