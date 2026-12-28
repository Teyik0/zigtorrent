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
        return error.TestSendMissing;
    }

    fn observe(self: *Fixture, handle: u32, family: Family) !void {
        const cpu = testing.CpuUse.start();
        try testing_io.sleep(.fromMilliseconds(observed_ms), .awake);
        try cpu.expect_mostly_idle();
        try std.testing.expect(self.refusal.refused_count() <= sends_max);
        const snapshot = try self.engine.snapshot(handle);
        try std.testing.expect(!std.mem.eql(u8, snapshot.error_name, "SystemResources"));
        if (family != .dht) return;
        try std.testing.expect((try self.engine.dht_snapshot()).listening());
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
