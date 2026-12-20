const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");

const Engine = engine_module.Engine;
const source_bytes_max = 192;
const seeds_count = 3;

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    file_path: [engine_module.path_bytes_max]u8 = undefined,
    file_path_len: usize = 0,

    fn init(self: *Fixture) !void {
        const io = testing_io;
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        try self.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
        var parent: [engine_module.path_bytes_max]u8 = undefined;
        const parent_len = try self.temporary.dir.realPath(io, &parent);
        const joined = try std.fmt.bufPrint(&self.file_path, "{s}/a", .{parent[0..parent_len]});
        self.file_path_len = joined.len;
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{
            .transfers_limit = 8,
            .transfers_capacity = 8,
            .active_transfers_max = 4,
            .files_capacity = 16,
            .metadata_bytes_max = 64 * 1024,
        });
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn add_seed(self: *Fixture, index: usize) !u32 {
        var source: [source_bytes_max]u8 = undefined;
        var writer: Io.Writer = .fixed(&source);
        var digest: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash("abc", &digest, .{});
        try writer.print("d4:infod6:lengthi3e4:name5:s{d:0>4}", .{index});
        try writer.writeAll("12:piece lengthi16384e6:pieces20:");
        try writer.writeAll(&digest);
        try writer.writeAll("ee");
        return self.engine.start_seed(.{
            .torrent = writer.buffered(),
            .source_path = self.file_path[0..self.file_path_len],
            .announce_trackers = false,
        });
    }
};

fn seed_port(engine: *Engine, handle: u32) !u16 {
    for (0..2000) |_| {
        const value = try engine.snapshot(handle);
        if (value.state == .failed) return error.UnexpectedTransferFailure;
        if (value.network.listening) if (value.network.bound_address) |address| {
            if (address.getPort() != 0) return address.getPort();
        };
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

fn drain_kinds(engine: *Engine, kind: engine_module.alerts.Kind) !usize {
    const Alert = engine_module.alerts.Alert;
    const output = try std.testing.allocator.alloc(Alert, engine_module.alerts.pop_max);
    defer std.testing.allocator.free(output);
    var count: usize = 0;
    while (true) {
        const result = try engine.pop_alerts(output);
        for (result.alerts) |alert| count += @intFromBool(alert.kind == kind);
        if (result.pending == 0) return count;
    }
}

test "engine session: listen_tcp routes running seeds to each new shared listener" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [seeds_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| handle.* = try fixture.add_seed(index);
    var own: [seeds_count]u16 = undefined;
    for (handles, &own) |handle, *port| port.* = try seed_port(engine, handle);
    var settings = engine.session_settings();
    settings.alert_mask = engine_module.alerts.mask_all;
    try engine.apply_settings(settings);
    _ = try drain_kinds(engine, .torrent_paused);
    const first = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const first_port = first.address.?.getPort();
    for (handles) |handle| try std.testing.expectEqual(first_port, try seed_port(engine, handle));
    const second = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const second_port = second.address.?.getPort();
    for (handles) |handle| try std.testing.expectEqual(second_port, try seed_port(engine, handle));
    const added = try fixture.add_seed(seeds_count);
    try std.testing.expectEqual(second_port, try seed_port(engine, added));
    try std.testing.expectEqual(@as(usize, 0), try drain_kinds(engine, .torrent_paused));
    try engine.listen_tcp_stop();
    try std.testing.expect((try engine.listen_tcp_snapshot()).address == null);
    for (handles, &own) |handle, *port| {
        port.* = try seed_port(engine, handle);
        const state = (try engine.snapshot(handle)).state;
        try std.testing.expectEqual(engine_module.State.running, state);
    }
    for (own[0 .. seeds_count - 1], 1..) |port, next| {
        try std.testing.expect(std.mem.indexOfScalar(u16, own[next..], port) == null);
    }
}

test "engine session: a paused seed keeps its pause across a listener change" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const running = try fixture.add_seed(0);
    const paused = try fixture.add_seed(1);
    _ = try seed_port(engine, running);
    _ = try engine.pause(paused);
    const listener = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    try std.testing.expectEqual(engine_module.State.paused, (try engine.snapshot(paused)).state);
    _ = try engine.resume_transfer(paused);
    try std.testing.expectEqual(listener.address.?.getPort(), try seed_port(engine, paused));
}

test "engine session: enabling LSD in settings starts the service" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var settings = engine.session_settings();
    settings.transports.enable_lsd = false;
    try engine.apply_settings(settings);
    try std.testing.expect((try engine.lsd_snapshot()).phase != .running);
    settings.transports.enable_lsd = true;
    try engine.apply_settings(settings);
    const started = (try engine.lsd_snapshot()).phase == .running;
    try std.testing.expect(started or engine.lsd_autostart_error() != null);
    settings.transports.enable_lsd = false;
    try engine.apply_settings(settings);
    try std.testing.expect((try engine.lsd_snapshot()).phase != .running);
    try engine.load_state("d8:settingsd10:enable_lsdi1eee");
    const loaded = (try engine.lsd_snapshot()).phase == .running;
    try std.testing.expect(loaded or engine.lsd_autostart_error() != null);
    try std.testing.expect(engine.session_settings().transports.enable_lsd);
}

test "engine autostart: LSD starts at open and the DHT shares the first listener socket" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{ .network_autostart = true });
    defer engine.deinit();
    const lsd_started = (try engine.lsd_snapshot()).phase == .running;
    try std.testing.expect(lsd_started or engine.lsd_autostart_error() != null);
    var settings = engine.session_settings();
    settings.transports.enable_lsd = false;
    try settings.dht.set_bootstrap_text("127.0.0.1:9");
    try engine.apply_settings(settings);
    try std.testing.expect((try engine.lsd_snapshot()).phase != .running);
    try std.testing.expect(!(try engine.dht_snapshot()).ip4_enabled);
    const listener = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const status = try engine.dht_snapshot();
    try std.testing.expect(status.ip4_enabled);
    const bound = status.ip4.bound_address orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(listener.address.?.getPort(), bound.getPort());
}

test "engine autostart: the auto-started DHT resolves router names and yields to dht_start" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{ .network_autostart = true, .dht_system_resolver = true });
    defer engine.deinit();
    const io = engine.runtime.io();
    var settings = engine.session_settings();
    settings.transports.enable_lsd = false;
    try settings.dht.set_bootstrap_text("router.invalid:6881");
    try engine.apply_settings(settings);
    const listener = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const port = listener.address.?.getPort();
    try std.testing.expect((try engine.dht_snapshot()).ip4_enabled);
    var resolvers: [4]Io.net.IpAddress = undefined;
    const system = @import("../net/dns_client.zig").load_resolvers(io, &resolvers) catch &.{};
    const configured = engine.dht.ip4.routers.resolver;
    try std.testing.expectEqual(system.len != 0, configured != null);
    const router_address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const router = try router_address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer router.close(io);
    const started = try engine.dht_start_listen(.{
        .address_ip4 = .{ .ip4 = .unspecified(0) },
        .bootstrap = router.address,
    });
    try std.testing.expectEqual(port, started.ip4.bound_address.?.getPort());
    try std.testing.expect(engine.dht_shares_utp_socket());
    var bytes: [512]u8 = undefined;
    const query = try router.receiveTimeout(io, &bytes, .{ .duration = .{
        .raw = .fromMilliseconds(5000),
        .clock = .awake,
    } });
    try std.testing.expect(std.mem.startsWith(u8, query.data, "d"));
    try std.testing.expectError(error.DhtListenerAlreadyRunning, engine.dht_start_listen(.{
        .address_ip4 = .{ .ip4 = .unspecified(0) },
        .bootstrap = router.address,
    }));
    try expect_dht_messages_out(engine);
}

fn expect_dht_messages_out(engine: *Engine) !void {
    for (0..300) |_| {
        const stats = try engine.session_stats();
        if (stats.dht_messages_out != 0) {
            try std.testing.expect(stats.dht_bytes_out != 0);
            return;
        }
        try engine.runtime.io().sleep(.fromMilliseconds(20), .awake);
    }
    return error.TestUnexpectedResult;
}

test "engine autostart: test opens and disabled DHT keep listeners off the network" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    try std.testing.expect((try engine.lsd_snapshot()).phase != .running);
    _ = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    try std.testing.expect(!(try engine.dht_snapshot()).ip4_enabled);
    const quiet = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(quiet);
    quiet.prepare();
    try quiet.init_with_options(.{ .network_autostart = true });
    defer quiet.deinit();
    var settings = quiet.session_settings();
    settings.transports.enable_lsd = false;
    settings.dht.enabled = false;
    try quiet.apply_settings(settings);
    _ = try quiet.listen_tcp(.{ .ip4 = .loopback(0) });
    try std.testing.expect(!(try quiet.dht_snapshot()).ip4_enabled);
}
