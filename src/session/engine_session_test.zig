const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const dht_node = @import("../dht/node.zig");
const node_state = @import("../dht/node_state.zig");
const tcp_listener = @import("../net/tcp_listener.zig");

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

const AnnounceReader = struct {
    socket: Io.net.Socket,
    engine: *Engine,
    bytes: [1024]u8 = undefined,

    fn answer(self: *AnnounceReader, packet: Io.net.IncomingMessage) !void {
        const query = packet.data;
        if (!std.mem.endsWith(u8, query, "1:y1:qe")) return;
        const transaction = std.mem.lastIndexOf(u8, query, "1:t") orelse return;
        var reply: [128]u8 = undefined;
        const encoded = try std.fmt.bufPrint(
            &reply,
            "d1:rd2:id20:announce-reader-node5:nodes0:5:token2:tke{s}re",
            .{query[transaction .. query.len - "qe".len]},
        );
        try self.socket.send(self.engine.runtime.io(), &packet.from, encoded);
    }

    fn next(self: *AnnounceReader, port: u16) !Io.net.IncomingMessage {
        const io = self.engine.runtime.io();
        var expected: [16]u8 = undefined;
        const field = try std.fmt.bufPrint(&expected, "4:porti{d}e", .{port});
        for (0..1500) |_| {
            _ = try self.engine.session_stats();
            const packet = self.socket.receiveTimeout(io, &self.bytes, .{ .duration = .{
                .raw = .fromMilliseconds(20),
                .clock = .awake,
            } }) catch |err| switch (err) {
                error.Timeout => continue,
                else => return err,
            };
            const announced = std.mem.indexOf(u8, packet.data, "13:announce_peer") != null;
            if (announced and std.mem.indexOf(u8, packet.data, field) != null) return packet;
            try self.answer(packet);
        }
        return error.Timeout;
    }
};

fn wait_saved_nodes(engine: *Engine) !void {
    const io = engine.runtime.io();
    const output = try std.testing.allocator.alloc(u8, dht_node.state_bytes_max);
    defer std.testing.allocator.free(output);
    for (0..1500) |_| {
        const saved = try node_state.decode(try engine.dht.save_state(io, output));
        if (saved.ip4) |state| if (state.nodes.len != 0) return;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    return error.DhtRoutesNotConverged;
}

fn hold_datagram_port(io: Io) !Io.net.Socket {
    const any: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var refused: [512]Io.net.Socket = undefined;
    var refused_len: usize = 0;
    defer for (refused[0..refused_len]) |*socket| socket.close(io);
    while (refused_len < refused.len) {
        const holder = try any.bind(io, .{ .mode = .dgram, .protocol = .udp });
        var server = tcp_listener.listen(io, .{ .address = holder.address }) catch |err| {
            refused[refused_len] = holder;
            refused_len += 1;
            if (err == error.Canceled) return err;
            continue;
        };
        server.deinit(io);
        return holder;
    }
    return error.AddressInUse;
}

fn listen_beside_holder(engine: *Engine, taken: Io.net.IpAddress) !Io.net.IpAddress {
    _ = try drain_kinds(engine, .listen_failed);
    const listener = try engine.listen_tcp(taken);
    try std.testing.expect(listener.address.?.eql(&taken));
    try std.testing.expect((try engine.listen_utp_snapshot()).address == null);
    try std.testing.expectEqual(@as(usize, 1), try drain_kinds(engine, .listen_failed));
    const status = try engine.dht_snapshot();
    return status.ip4.bound_address orelse error.MissingListenerAddress;
}

test "engine autostart: a chosen port taken in UDP leaves the DHT on a free port" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = engine.runtime.io();
    engine.network_autostart = true;
    var settings = engine.session_settings();
    settings.alert_mask = engine_module.alerts.mask_all;
    settings.dht.enabled = false;
    try settings.dht.set_bootstrap_text("127.0.0.1:9");
    try engine.apply_settings(settings);
    const direct = settings.proxy;
    const any: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const holder = try hold_datagram_port(io);
    defer holder.close(io);
    const taken = holder.address;
    try std.testing.expectError(error.MissingListenerAddress, listen_beside_holder(engine, taken));
    settings.dht.enabled = true;
    settings.proxy.kind = .socks5;
    settings.proxy.address = .{ .ip4 = .loopback(9) };
    settings.proxy.dht = true;
    settings.proxy.require = false;
    try engine.apply_settings(settings);
    try std.testing.expectError(error.MissingListenerAddress, listen_beside_holder(engine, taken));
    settings.proxy = direct;
    try engine.apply_settings(settings);
    const bound = try listen_beside_holder(engine, taken);
    try std.testing.expect(bound.getPort() != 0 and bound.getPort() != taken.getPort());
    try std.testing.expectEqual([4]u8{ 127, 0, 0, 1 }, bound.ip4.bytes);
    const moved = try engine.listen_tcp(any);
    try std.testing.expect(engine.dht_shares_utp_socket());
    const shared = (try engine.dht_snapshot()).ip4.bound_address.?;
    try std.testing.expectEqual(moved.address.?.getPort(), shared.getPort());
}

test "engine autostart: a DHT on its own port announces the TCP port and keeps its nodes" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = engine.runtime.io();
    engine.network_autostart = true;
    const any: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const datagram: Io.net.IpAddress.BindOptions = .{ .mode = .dgram, .protocol = .udp };
    var reader: AnnounceReader = .{ .socket = try any.bind(io, datagram), .engine = engine };
    defer reader.socket.close(io);
    var settings = engine.session_settings();
    settings.alert_mask = engine_module.alerts.mask_all;
    var router: [32]u8 = undefined;
    try settings.dht.set_bootstrap_text(try std.fmt.bufPrint(&router, "127.0.0.1:{d}", .{
        reader.socket.address.getPort(),
    }));
    try engine.apply_settings(settings);
    const holder = try hold_datagram_port(io);
    defer holder.close(io);
    const taken = holder.address;
    const bound = try listen_beside_holder(engine, taken);
    const handle = try fixture.add_seed(0);
    try std.testing.expectEqual(taken.getPort(), try seed_port(engine, handle));
    const first = try reader.next(taken.getPort());
    try std.testing.expectEqual(bound.getPort(), first.from.getPort());
    try std.testing.expect(std.mem.indexOf(u8, first.data, "implied_port") == null);
    try wait_saved_nodes(engine);
    const node_id = (try engine.dht_snapshot()).ip4.node_id;
    try settings.dht.set_bootstrap_text("127.0.0.1:9");
    try engine.apply_settings(settings);
    const moved = (try engine.listen_tcp(any)).address.?;
    try std.testing.expect(engine.dht_shares_utp_socket());
    try std.testing.expectEqual(node_id, (try engine.dht_snapshot()).ip4.node_id);
    const second = try reader.next(moved.getPort());
    try std.testing.expectEqual(moved.getPort(), second.from.getPort());
}
