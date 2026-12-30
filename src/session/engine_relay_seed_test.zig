const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const udp_fixture = @import("../net/proxy/udp_fixture.zig");

const Engine = engine_module.Engine;
const poll_ms = 5;
const polls_max = 4000;
const piece_bytes = 16384;
const pieces_count = 5;
const content_bytes = piece_bytes * pieces_count - 777;
const peers_max = 4;
const late_proxy_wait_ms = 20000;

const RecordingTracker = struct {
    socket: Io.net.Socket,
    seeds: [peers_max]Io.net.IpAddress = undefined,
    seeds_len: std.atomic.Value(u32) = .init(0),
    announces: std.atomic.Value(u32) = .init(0),

    fn open(io: Io) !RecordingTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        return .{ .socket = try loopback.bind(io, .{ .mode = .dgram, .protocol = .udp }) };
    }

    fn serve(self: *RecordingTracker, io: Io) anyerror!void {
        var bytes: [256]u8 = undefined;
        while (true) {
            const message = try self.socket.receiveTimeout(io, &bytes, .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(30000) },
            });
            if (message.data.len < 16) continue;
            var reply: [20 + 6 * peers_max]u8 = @splat(0);
            const action = std.mem.readInt(u32, message.data[8..12], .big);
            std.mem.writeInt(u32, reply[0..4], action, .big);
            @memcpy(reply[4..8], message.data[12..16]);
            const length: usize = switch (action) {
                0 => connect: {
                    std.mem.writeInt(u64, reply[8..16], 55, .big);
                    break :connect 16;
                },
                1 => self.announce(message, &reply),
                else => continue,
            };
            try self.socket.sendTimeout(io, &message.from, reply[0..length], .{
                .duration = .{ .clock = .awake, .raw = .fromMilliseconds(1000) },
            });
        }
    }

    fn announce(self: *RecordingTracker, message: Io.net.IncomingMessage, reply: []u8) usize {
        if (message.data.len < 98) return 8;
        _ = self.announces.fetchAdd(1, .acq_rel);
        const left = std.mem.readInt(u64, message.data[64..72], .big);
        const stopped = std.mem.readInt(u32, message.data[80..84], .big) == 3;
        const port = std.mem.readInt(u16, message.data[96..98], .big);
        if (left == 0 and !stopped) self.record(message.from, port);
        std.mem.writeInt(u32, reply[8..12], 1800, .big);
        const count = self.seeds_len.load(.acquire);
        for (self.seeds[0..count], 0..) |seed, index| {
            const entry = reply[20 + index * 6 ..][0..6];
            entry[0..4].* = seed.ip4.bytes;
            std.mem.writeInt(u16, entry[4..6], seed.getPort(), .big);
        }
        return 20 + 6 * @as(usize, count);
    }

    fn record(self: *RecordingTracker, source: Io.net.IpAddress, port: u16) void {
        if (source != .ip4) return;
        var endpoint = source;
        endpoint.setPort(port);
        const count = self.seeds_len.load(.acquire);
        for (self.seeds[0..count]) |seed| if (seed.eql(&endpoint)) return;
        if (count == peers_max) return;
        self.seeds[count] = endpoint;
        self.seeds_len.store(count + 1, .release);
    }

    fn url(self: *const RecordingTracker, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "udp://{f}/announce", .{self.socket.address});
    }
};

const Payload = struct {
    content: [content_bytes]u8 = undefined,
    info: [256]u8 = undefined,
    info_len: usize = 0,
    torrent: [512]u8 = undefined,
    torrent_len: usize = 0,
    magnet: [96]u8 = undefined,
    magnet_len: usize = 0,

    fn encode(self: *Payload, tracker_url: []const u8) !void {
        for (&self.content, 0..) |*byte, index| byte.* = @truncate(index * 29 + 11);
        var writer: Io.Writer = .fixed(&self.info);
        try writer.print("d6:lengthi{d}e4:name5:relay12:piece lengthi{d}e6:pieces{d}:", .{
            content_bytes, piece_bytes, pieces_count * 20,
        });
        var offset: usize = 0;
        while (offset < content_bytes) : (offset += piece_bytes) {
            var hash: [20]u8 = undefined;
            const end = @min(content_bytes, offset + piece_bytes);
            std.crypto.hash.Sha1.hash(self.content[offset..end], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("e");
        const info = writer.buffered();
        self.info_len = info.len;
        var info_hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(info, &info_hash, .{});
        const torrent = try std.fmt.bufPrint(&self.torrent, "d8:announce{d}:{s}4:info{s}e", .{
            tracker_url.len,
            tracker_url,
            info,
        });
        self.torrent_len = torrent.len;
        self.magnet_len = (try std.fmt.bufPrint(&self.magnet, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(info_hash, .lower),
        })).len;
    }
};

const Fixture = struct {
    temporary: std.testing.TmpDir,
    relay: udp_fixture.Server,
    tracker: RecordingTracker,
    serving: ?Io.Future(anyerror!void) = null,
    payload: Payload = .{},
    seeder: *Engine,
    state: [192]u8 = undefined,
    root: [engine_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,

    fn init(self: *Fixture, options: udp_fixture.Options) !void {
        const io = testing_io;
        self.* = .{
            .temporary = std.testing.tmpDir(.{}),
            .relay = undefined,
            .tracker = undefined,
            .seeder = undefined,
        };
        errdefer self.temporary.cleanup();
        self.relay = try .init(io, options);
        errdefer self.relay.deinit(io);
        try self.relay.start(io);
        self.tracker = try RecordingTracker.open(io);
        errdefer self.tracker.socket.close(io);
        self.serving = try io.concurrent(RecordingTracker.serve, .{ &self.tracker, io });
        var url_buffer: [64]u8 = undefined;
        try self.payload.encode(try self.tracker.url(&url_buffer));
        const content = &self.payload.content;
        try self.temporary.dir.writeFile(io, .{ .sub_path = "relay", .data = content });
        self.root_len = try self.temporary.dir.realPath(io, &self.root);
        self.seeder = try open_engine();
    }

    fn deinit(self: *Fixture) void {
        const io = testing_io;
        close_engine(self.seeder);
        if (self.serving) |*serving| _ = serving.cancel(io) catch {};
        self.tracker.socket.close(io);
        self.relay.deinit(io);
        self.temporary.cleanup();
    }

    fn path(self: *const Fixture, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.root[0..self.root_len], name });
    }

    fn require_proxy(self: *Fixture) !void {
        const state = try std.fmt.bufPrint(
            &self.state,
            "d14:proxy_hostname9:127.0.0.110:proxy_porti{d}e10:proxy_typei2e" ++
                "16:zt_proxy_requirei1e22:zt_proxy_udp_associatei1ee",
            .{self.relay.address().getPort()},
        );
        try self.seeder.load_state(state);
        try std.testing.expect(!self.seeder.network.exposure().incoming_peers);
        try std.testing.expect(self.seeder.network.exposure().relayed_utp);
    }

    fn start_seed(self: *Fixture) !u32 {
        var source_path: [engine_module.path_bytes_max]u8 = undefined;
        return self.seeder.start_seed(.{
            .torrent = self.payload.torrent[0..self.payload.torrent_len],
            .source_path = try self.path("relay", &source_path),
            .transport_auto = true,
            .tracker_timeout_ms = 3000,
        });
    }

    fn start_download(self: *Fixture, engine: *Engine, name: []const u8) !u32 {
        var output_path: [engine_module.path_bytes_max]u8 = undefined;
        return engine.start(.{
            .magnet = self.payload.magnet[0..self.payload.magnet_len],
            .torrent = self.payload.torrent[0..self.payload.torrent_len],
            .output_path = try self.path(name, &output_path),
            .transport = .utp,
            .timeout_ms = 30000,
        });
    }

    fn association_index(self: *const Fixture, external: Io.net.IpAddress) !u32 {
        for (0..udp_fixture.associations_max) |index| {
            const relayed = self.relay.relay_address(@intCast(index)) orelse break;
            if (relayed.eql(&external)) return @intCast(index);
            const upstream = self.relay.upstream_address(@intCast(index)) orelse continue;
            if (upstream.eql(&external)) return @intCast(index);
        }
        return error.TestUnexpectedResult;
    }
};

fn open_engine() !*Engine {
    const engine = try std.testing.allocator.create(Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    return engine;
}

fn close_engine(engine: *Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

fn wait_listening(engine: *Engine, handle: u32) !Io.net.IpAddress {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening) {
            if (snapshot.network.bound_address) |address| return address;
        }
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_recorded(tracker: *const RecordingTracker, external: Io.net.IpAddress) !void {
    for (0..polls_max) |_| {
        const count = tracker.seeds_len.load(.acquire);
        for (tracker.seeds[0..count]) |seed| if (seed.eql(&external)) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_verified(engine: *Engine, handle: u32, polls: usize) !bool {
    for (0..polls) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return transfer_failure(engine, handle);
        if (snapshot.progress.verified_bytes == content_bytes) return true;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return false;
}

fn expect_unverified_for(engine: *Engine, handle: u32, duration_ms: i64) !void {
    const io = engine.runtime.io();
    const finish_ms = Io.Clock.awake.now(io).toMilliseconds() + duration_ms;
    while (Io.Clock.awake.now(io).toMilliseconds() < finish_ms) {
        if (try wait_verified(engine, handle, 1)) return error.TestUnexpectedResult;
    }
}

fn transfer_failure(engine: *Engine, handle: u32) anyerror {
    for (engine.slots) |*slot| if (slot.handle == handle) {
        const failure = slot.failure orelse break;
        std.debug.print("transfer {d} failed: {s}\n", .{ handle, @errorName(failure) });
        return failure;
    };
    return error.UnexpectedTransferFailure;
}

fn wait_stopped(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed or !snapshot.network.listening) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine relayed seed: a required SOCKS5 seed serves uTP through the UDP associate" {
    const io = testing_io;
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    try fixture.require_proxy();
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    try std.testing.expectError(error.ProxyExposureDenied, fixture.seeder.listen_tcp(loopback));
    try std.testing.expectError(error.ProxyExposureDenied, fixture.seeder.lsd_start(.{}));
    const seed = try fixture.start_seed();
    const external = try wait_listening(fixture.seeder, seed);
    _ = try fixture.association_index(external);
    try wait_recorded(&fixture.tracker, external);
    const downloader = try open_engine();
    defer close_engine(downloader);
    const handle = try fixture.start_download(downloader, "out");
    try std.testing.expect(try wait_verified(downloader, handle, polls_max));
    try std.testing.expect(fixture.relay.counters.inbound.load(.acquire) > 0);
    try std.testing.expect(fixture.relay.counters.outbound.load(.acquire) > 0);
    const uploaded = (try fixture.seeder.snapshot(seed)).network.uploaded_bytes;
    try std.testing.expect(uploaded >= content_bytes);
    try downloader.remove(handle);
    const output = try std.testing.allocator.alloc(u8, content_bytes);
    defer std.testing.allocator.free(output);
    const written = try fixture.temporary.dir.readFile(io, "out", output);
    try std.testing.expectEqualSlices(u8, &fixture.payload.content, written);
    try fixture.seeder.remove(seed);
}

test "engine relayed seed: TCP seeding stays refused behind a required SOCKS5 proxy" {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    try fixture.require_proxy();
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    try std.testing.expectError(error.ProxyExposureDenied, fixture.seeder.start_seed(.{
        .torrent = fixture.payload.torrent[0..fixture.payload.torrent_len],
        .source_path = try fixture.path("relay", &source_path),
        .transport = .tcp,
    }));
}

test "engine relayed seed: a broken associate stops seeding without direct exposure" {
    const io = testing_io;
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    try fixture.require_proxy();
    const seed = try fixture.start_seed();
    const external = try wait_listening(fixture.seeder, seed);
    const index = try fixture.association_index(external);
    try wait_recorded(&fixture.tracker, external);
    try fixture.relay.break_association(io, index);
    try wait_stopped(fixture.seeder, seed);
    const downloader = try open_engine();
    defer close_engine(downloader);
    const handle = try fixture.start_download(downloader, "out");
    try std.testing.expect(!try wait_verified(downloader, handle, 200));
    const progress = (try downloader.snapshot(handle)).progress;
    try std.testing.expectEqual(@as(u64, 0), progress.verified_bytes);
    try downloader.remove(handle);
    try fixture.seeder.remove(seed);
}

test "engine relayed seed: a restricted relay drops unsolicited peers before the seed" {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{ .inbound = .solicited_only });
    defer fixture.deinit();
    try fixture.require_proxy();
    const seed = try fixture.start_seed();
    const external = try wait_listening(fixture.seeder, seed);
    try wait_recorded(&fixture.tracker, external);
    const downloader = try open_engine();
    defer close_engine(downloader);
    const handle = try fixture.start_download(downloader, "out");
    try std.testing.expect(!try wait_verified(downloader, handle, 200));
    try std.testing.expect(fixture.relay.counters.unsolicited.load(.acquire) > 0);
    const network = (try fixture.seeder.snapshot(seed)).network;
    try std.testing.expectEqual(@as(u64, 0), network.uploaded_bytes);
    try downloader.remove(handle);
    try fixture.seeder.remove(seed);
}

fn reannounce_until(fixture: *Fixture, seed: u32, condition: anytype) !void {
    for (0..300) |_| {
        if (condition.met(fixture)) return;
        _ = fixture.seeder.reannounce(seed) catch {};
        try testing_io.sleep(.fromMilliseconds(100), .awake);
    }
    return error.Timeout;
}

const RefusedAtLeast = struct {
    count: u32,
    fn met(self: RefusedAtLeast, fixture: *Fixture) bool {
        return fixture.relay.counters.refused.load(.acquire) >= self.count;
    }
};

const AnnouncedAtLeast = struct {
    count: u32,
    fn met(self: AnnouncedAtLeast, fixture: *Fixture) bool {
        return fixture.tracker.announces.load(.acquire) >= self.count;
    }
};

test "engine relayed seed: a lost tracker associate is re-associated on reannounce" {
    const io = testing_io;
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    try fixture.require_proxy();
    const seed = try fixture.start_seed();
    const external = try wait_listening(fixture.seeder, seed);
    try wait_recorded(&fixture.tracker, external);
    const seed_index = try fixture.association_index(external);
    const tracker_index: u32 = if (seed_index == 0) 1 else 0;
    try std.testing.expect(fixture.relay.relay_address(tracker_index) != null);
    fixture.relay.set_refusing(true);
    try fixture.relay.break_association(io, tracker_index);
    const associations = fixture.relay.counters.associations.load(.acquire);
    try reannounce_until(fixture, seed, RefusedAtLeast{ .count = 1 });
    fixture.relay.set_refusing(false);
    const announced = fixture.tracker.announces.load(.acquire);
    try reannounce_until(fixture, seed, AnnouncedAtLeast{ .count = announced + 1 });
    const reopened = fixture.relay.counters.associations.load(.acquire);
    try std.testing.expect(reopened > associations);
    try std.testing.expect((try fixture.seeder.snapshot(seed)).network.listening);
    try fixture.seeder.remove(seed);
}

fn unused_tcp_port(io: Io) !u16 {
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try loopback.listen(io, .{});
    defer server.deinit(io);
    return server.socket.address.getPort();
}

fn proxied_downloader(state: []u8, port: u16) !*Engine {
    const engine = try open_engine();
    errdefer close_engine(engine);
    try engine.load_state(try std.fmt.bufPrint(
        state,
        "d14:proxy_hostname9:127.0.0.110:proxy_porti{d}e10:proxy_typei2e" ++
            "16:zt_proxy_requirei1e22:zt_proxy_udp_associatei1ee",
        .{port},
    ));
    return engine;
}

fn reannounce_until_verified(engine: *Engine, handle: u32) !void {
    for (0..400) |_| {
        if (try wait_verified(engine, handle, 20)) return;
        _ = engine.reannounce(handle) catch {};
    }
    return error.Timeout;
}

test "engine relayed seed: a downloader behind a late SOCKS5 proxy completes once it is up" {
    const io = testing_io;
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed = try fixture.seeder.start_seed(.{
        .torrent = fixture.payload.torrent[0..fixture.payload.torrent_len],
        .source_path = try fixture.path("relay", &source_path),
        .transport = .utp,
        .tracker_timeout_ms = 3000,
    });
    const seed_address = try wait_listening(fixture.seeder, seed);
    var external = seed_address;
    external.ip4.bytes = .{ 127, 0, 0, 1 };
    try wait_recorded(&fixture.tracker, external);
    const port = try unused_tcp_port(io);
    var state: [192]u8 = undefined;
    const downloader = try proxied_downloader(&state, port);
    defer close_engine(downloader);
    const handle = try fixture.start_download(downloader, "late");
    const down = try downloader.utp_relay_snapshot();
    try std.testing.expect(!down.running and down.failed >= 1);
    try std.testing.expectEqual(error.ProxyUdpAssociateFailed, down.last_failure.?);
    try std.testing.expect(!try wait_verified(downloader, handle, 40));
    var late = try udp_fixture.Server.init(io, .{ .port = port });
    defer late.deinit(io);
    try late.start(io);
    try reannounce_until_verified(downloader, handle);
    try std.testing.expect((try downloader.utp_relay_snapshot()).running);
    try std.testing.expect(late.counters.inbound.load(.acquire) > 0);
    try downloader.remove(handle);
    const output = try std.testing.allocator.alloc(u8, content_bytes);
    defer std.testing.allocator.free(output);
    const written = try fixture.temporary.dir.readFile(io, "late", output);
    try std.testing.expectEqualSlices(u8, &fixture.payload.content, written);
    try fixture.seeder.remove(seed);
}

fn start_seeding_download(fixture: *Fixture, engine: *Engine, dynamic: bool) !u32 {
    return start_seeding_download_with(fixture, engine, .{ .dynamic = dynamic });
}

const SeedingDownload = struct { dynamic: bool = false, auto: bool = false };

fn start_seeding_download_with(fixture: *Fixture, engine: *Engine, options: SeedingDownload) !u32 {
    const dynamic = options.dynamic;
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    return engine.start(.{
        .magnet = fixture.payload.magnet[0..fixture.payload.magnet_len],
        .torrent = fixture.payload.torrent[0..fixture.payload.torrent_len],
        .output_path = try fixture.path("seeding", &output_path),
        .transport = if (options.auto) .tcp else .utp,
        .transport_fallback = options.auto,
        .timeout_ms = 30000,
        .keep_discovering = dynamic,
        .dynamic_selection = dynamic,
        .seed_after_download = .{},
    });
}

fn relayed_seed_after_download(dynamic: bool, options: udp_fixture.Options) !void {
    try relayed_seed_after_download_with(.{ .dynamic = dynamic }, options);
}

fn relayed_seed_after_download_with(
    download: SeedingDownload,
    options: udp_fixture.Options,
) !void {
    const dynamic = download.dynamic;
    const io = testing_io;
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(options);
    defer fixture.deinit();
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed = try fixture.seeder.start_seed(.{
        .torrent = fixture.payload.torrent[0..fixture.payload.torrent_len],
        .source_path = try fixture.path("relay", &source_path),
        .transport = .utp,
        .tracker_timeout_ms = 3000,
    });
    var direct = try wait_listening(fixture.seeder, seed);
    direct.ip4.bytes = .{ 127, 0, 0, 1 };
    try wait_recorded(&fixture.tracker, direct);
    var state: [192]u8 = undefined;
    const relayed = try proxied_downloader(&state, fixture.relay.address().getPort());
    defer close_engine(relayed);
    const handle = try start_seeding_download_with(fixture, relayed, download);
    try std.testing.expect(try wait_verified(relayed, handle, polls_max));
    try fixture.seeder.remove(seed);
    const external = try wait_listening(relayed, handle);
    _ = try fixture.association_index(external);
    if (!dynamic) try wait_recorded(&fixture.tracker, external);
    const leecher = try open_engine();
    defer close_engine(leecher);
    const again = try fixture.start_download(leecher, "again");
    if (dynamic) _ = try leecher.connect_peer(again, external);
    try std.testing.expect(try wait_verified(leecher, again, polls_max));
    const uploaded = (try relayed.snapshot(handle)).network.uploaded_bytes;
    try std.testing.expect(uploaded >= content_bytes);
    try leecher.remove(again);
    const output = try std.testing.allocator.alloc(u8, content_bytes);
    defer std.testing.allocator.free(output);
    const written = try fixture.temporary.dir.readFile(io, "again", output);
    try std.testing.expectEqualSlices(u8, &fixture.payload.content, written);
    try relayed.remove(handle);
}

test "engine relayed seed: a finished download behind a required SOCKS5 proxy keeps seeding" {
    try relayed_seed_after_download(false, .{});
}

test "engine relayed seed: a finished download seeds behind a learning upstream SOCKS5 proxy" {
    try relayed_seed_after_download(false, .{
        .client_learning = .first_framed,
        .upstream = .except_callers,
    });
}

test "engine relayed seed: an auto-transport download seeds through the SOCKS5 associate" {
    try relayed_seed_after_download_with(.{ .auto = true }, .{});
}

test "engine relayed seed: a dynamic-selection download seeds through the SOCKS5 associate" {
    try relayed_seed_after_download(true, .{ .client_learning = .first_framed });
}

const handover_rounds = 6;

fn start_whole_dynamic(fixture: *Fixture) !u32 {
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    return fixture.seeder.start(.{
        .magnet = fixture.payload.magnet[0..fixture.payload.magnet_len],
        .torrent = fixture.payload.torrent[0..fixture.payload.torrent_len],
        .output_path = try fixture.path("relay", &output_path),
        .transport = .utp,
        .timeout_ms = 30000,
        .keep_discovering = true,
        .dynamic_selection = true,
        .resume_existing = true,
        .seed_after_download = .{},
    });
}

fn wait_handed_over(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const status = try engine.torrent_status(handle);
        if (status.state == .seeding) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_announced_listener(fixture: *Fixture, handle: u32) !Io.net.IpAddress {
    for (0..polls_max) |_| {
        const snapshot = try fixture.seeder.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        const bound = snapshot.network.bound_address;
        const count = fixture.tracker.seeds_len.load(.acquire);
        if (bound) |address| for (fixture.tracker.seeds[0..count]) |seed| {
            if (seed.eql(&address)) return address;
        };
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn serve_tracker_leecher(fixture: *Fixture, round: usize) !void {
    const io = testing_io;
    const leecher = try open_engine();
    defer close_engine(leecher);
    try leecher.load_state("d19:enable_incoming_tcpi0e19:enable_outgoing_tcpi0ee");
    var name: [32]u8 = undefined;
    const output_name = try std.fmt.bufPrint(&name, "handover-{d}", .{round});
    const handle = try fixture.start_download(leecher, output_name);
    try std.testing.expect(try wait_verified(leecher, handle, polls_max));
    try leecher.remove(handle);
    const output = try std.testing.allocator.alloc(u8, content_bytes);
    defer std.testing.allocator.free(output);
    const written = try fixture.temporary.dir.readFile(io, output_name, output);
    try std.testing.expectEqualSlices(u8, &fixture.payload.content, written);
}

fn whole_dynamic_handover(round: usize) !void {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    var state: [256]u8 = undefined;
    try require_proxy_utp_only(fixture.seeder, &state, fixture.relay.address().getPort());
    const handle = try start_whole_dynamic(fixture);
    try wait_handed_over(fixture.seeder, handle);
    const external = try wait_announced_listener(fixture, handle);
    _ = try fixture.association_index(external);
    try serve_tracker_leecher(fixture, round);
    const uploaded = (try fixture.seeder.snapshot(handle)).network.uploaded_bytes;
    try std.testing.expect(uploaded >= content_bytes);
    try fixture.seeder.remove(handle);
}

test "engine relayed seed: a whole dynamic torrent hands over behind SOCKS5 to a tracker peer" {
    for (0..handover_rounds) |round| try whole_dynamic_handover(round);
}

fn require_proxy_utp_only(engine: *Engine, state: []u8, port: u16) !void {
    try engine.load_state(try std.fmt.bufPrint(
        state,
        "d19:enable_incoming_tcpi0e19:enable_outgoing_tcpi0e" ++
            "14:proxy_hostname9:127.0.0.110:proxy_porti{d}e10:proxy_typei2e" ++
            "16:zt_proxy_requirei1e22:zt_proxy_udp_associatei1ee",
        .{port},
    ));
}

fn strict_relay_seed(options: udp_fixture.Options) !void {
    const io = testing_io;
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(options);
    defer fixture.deinit();
    var state: [256]u8 = undefined;
    try require_proxy_utp_only(fixture.seeder, &state, fixture.relay.address().getPort());
    const seed = try fixture.start_seed();
    const external = try wait_listening(fixture.seeder, seed);
    const index = try fixture.association_index(external);
    if (options.upstream == .always) {
        const upstream = fixture.relay.upstream_address(index).?;
        try std.testing.expect(upstream.eql(&external));
    }
    try wait_recorded(&fixture.tracker, external);
    const downloader = try open_engine();
    defer close_engine(downloader);
    try downloader.load_state("d19:enable_incoming_tcpi0e19:enable_outgoing_tcpi0ee");
    const handle = try fixture.start_download(downloader, "strict");
    try std.testing.expect(try wait_verified(downloader, handle, polls_max));
    try std.testing.expect(fixture.relay.counters.inbound.load(.acquire) > 0);
    try downloader.remove(handle);
    const output = try std.testing.allocator.alloc(u8, content_bytes);
    defer std.testing.allocator.free(output);
    const written = try fixture.temporary.dir.readFile(io, "strict", output);
    try std.testing.expectEqualSlices(u8, &fixture.payload.content, written);
    try fixture.seeder.remove(seed);
}

test "engine relayed seed: a proxy that learns the client from its first datagram admits peers" {
    try strict_relay_seed(.{ .client_learning = .first_framed });
}

test "engine relayed seed: a proxy with a separate upstream socket still reaches the seed" {
    try strict_relay_seed(.{ .upstream = .except_callers });
}

test "engine relayed seed: a learning proxy with a separate upstream socket admits peers" {
    try strict_relay_seed(.{ .client_learning = .first_framed, .upstream = .except_callers });
}

test "engine relayed seed: a proxy sending all third-party traffic upstream reaches the seed" {
    try strict_relay_seed(.{ .upstream = .always });
}

test "engine relayed seed: a learning proxy sending all traffic upstream reaches the seed" {
    try strict_relay_seed(.{ .client_learning = .first_framed, .upstream = .always });
}

test "engine relayed seed: a finished download seeds behind an always-upstream SOCKS5 proxy" {
    try relayed_seed_after_download(false, .{
        .client_learning = .first_framed,
        .upstream = .always,
    });
}

fn wait_refused_after(fixture: *Fixture, refused: u32) !bool {
    for (0..200) |_| {
        if (fixture.relay.counters.refused.load(.acquire) > refused) return true;
        try testing_io.sleep(.fromMilliseconds(50), .awake);
    }
    return false;
}

fn break_all(fixture: *Fixture) !void {
    for (0..udp_fixture.associations_max) |index| {
        if (fixture.relay.relay_address(@intCast(index)) == null) break;
        fixture.relay.break_association(testing_io, @intCast(index)) catch {};
    }
}

test "engine relayed seed: one reannounce after a refused associate retries the associate" {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    try fixture.require_proxy();
    const seed = try fixture.start_seed();
    const external = try wait_listening(fixture.seeder, seed);
    try wait_recorded(&fixture.tracker, external);
    const seed_index = try fixture.association_index(external);
    fixture.relay.set_refusing(true);
    for (0..udp_fixture.associations_max) |index| {
        if (index == seed_index) continue;
        if (fixture.relay.relay_address(@intCast(index)) == null) break;
        fixture.relay.break_association(testing_io, @intCast(index)) catch {};
    }
    try reannounce_until(fixture, seed, RefusedAtLeast{ .count = 1 });
    for (0..2) |_| {
        try testing_io.sleep(.fromMilliseconds(1500), .awake);
        const refused = fixture.relay.counters.refused.load(.acquire);
        _ = try fixture.seeder.reannounce(seed);
        try std.testing.expect(try wait_refused_after(fixture, refused));
    }
    try fixture.seeder.remove(seed);
}

test "engine relayed seed: a relayed download re-associates its tracker on one reannounce" {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    var state: [192]u8 = undefined;
    const downloader = try proxied_downloader(&state, fixture.relay.address().getPort());
    defer close_engine(downloader);
    const handle = try fixture.start_download(downloader, "pending");
    for (0..polls_max) |_| {
        if (fixture.tracker.announces.load(.acquire) >= 1) break;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    try std.testing.expect(fixture.tracker.announces.load(.acquire) >= 1);
    fixture.relay.set_refusing(true);
    try break_all(fixture);
    for (0..3) |_| {
        try testing_io.sleep(.fromMilliseconds(1500), .awake);
        const refused = fixture.relay.counters.refused.load(.acquire);
        _ = try downloader.reannounce(handle);
        try std.testing.expect(try wait_refused_after(fixture, refused));
    }
    fixture.relay.set_refusing(false);
    const announced = fixture.tracker.announces.load(.acquire);
    _ = try downloader.reannounce(handle);
    for (0..200) |_| {
        if (fixture.tracker.announces.load(.acquire) > announced) break;
        try testing_io.sleep(.fromMilliseconds(50), .awake);
    }
    try std.testing.expect(fixture.tracker.announces.load(.acquire) > announced);
    try downloader.remove(handle);
}

const LatePeers = enum { exact_peer, manual };

fn late_proxy_peers(kind: LatePeers) !void {
    const io = testing_io;
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed = try fixture.seeder.start_seed(.{
        .torrent = fixture.payload.torrent[0..fixture.payload.torrent_len],
        .source_path = try fixture.path("relay", &source_path),
        .transport = .utp,
        .announce_trackers = false,
    });
    var seed_address = try wait_listening(fixture.seeder, seed);
    seed_address.ip4.bytes = .{ 127, 0, 0, 1 };
    const port = try unused_tcp_port(io);
    var state: [192]u8 = undefined;
    const downloader = try proxied_downloader(&state, port);
    defer close_engine(downloader);
    var magnet: [160]u8 = undefined;
    const link = if (kind == .exact_peer) try std.fmt.bufPrint(&magnet, "{s}&x.pe={f}", .{
        fixture.payload.magnet[0..fixture.payload.magnet_len],
        seed_address,
    }) else fixture.payload.magnet[0..fixture.payload.magnet_len];
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try downloader.start(.{
        .magnet = link,
        .output_path = try fixture.path("late_peer", &output_path),
        .transport = .utp,
        .timeout_ms = 60000,
    });
    if (kind == .manual) _ = try downloader.connect_peer(handle, seed_address);
    try expect_unverified_for(downloader, handle, late_proxy_wait_ms);
    var late = try udp_fixture.Server.init(io, .{ .port = port });
    defer late.deinit(io);
    try late.start(io);
    try std.testing.expect(try wait_verified(downloader, handle, polls_max * 2));
    try std.testing.expect(late.counters.inbound.load(.acquire) > 0);
    try downloader.remove(handle);
    try fixture.seeder.remove(seed);
}

test "engine relayed seed: x.pe peers redial once a late SOCKS5 associate is up" {
    try late_proxy_peers(.exact_peer);
}

test "engine relayed seed: manual peers redial once a late SOCKS5 associate is up" {
    try late_proxy_peers(.manual);
}

const ProbeExpectation = enum { relay, upstream };

fn probe_learns(options: udp_fixture.Options, expected: ProbeExpectation) !void {
    return probe_learns_with(testing_io, options, expected);
}

fn probe_learns_with(
    listener_io: Io,
    options: udp_fixture.Options,
    expected: ProbeExpectation,
) !void {
    const seed_utp_relay = @import("seed_utp_relay.zig");
    const io = testing_io;
    var relay = try udp_fixture.Server.init(io, options);
    defer relay.deinit(io);
    try relay.start(io);
    var listener = try seed_utp_relay.Listener.associate(listener_io, .{ .config = .{
        .address = relay.address(),
        .policy = .{ .kind = .socks5, .udp_associate = true },
    } });
    defer listener.close(io);
    const learned = listener.external_address();
    const wanted = switch (expected) {
        .relay => relay.relay_address(0).?,
        .upstream => relay.upstream_address(0).?,
    };
    try std.testing.expect(learned.eql(&wanted));
}

test "engine relayed seed: the probe learns the port third parties see through the associate" {
    try probe_learns(.{}, .relay);
    try probe_learns(.{ .upstream = .except_callers }, .upstream);
    try probe_learns(.{ .upstream = .always }, .upstream);
    try probe_learns(.{ .client_learning = .first_framed, .upstream = .always }, .upstream);
    try probe_learns(.{ .inbound = .solicited_only }, .relay);
    try probe_learns(.{ .inbound = .solicited_only, .upstream = .always }, .relay);
}

test "engine relayed seed: a probe refused for lack of system buffers is sent again" {
    var refusal: @import("../io/testing.zig").SendRefusal = undefined;
    const io = refusal.install(testing_io, .{ .period = 2 });
    defer refusal.uninstall();
    try probe_learns_with(io, .{ .upstream = .always }, .upstream);
    try std.testing.expectEqual(@as(u32, 1), refusal.refused_count());
}

const quick_close_rounds = 8;

fn close_right_after_start(relay: *udp_fixture.Server) !void {
    const seed_utp_relay = @import("seed_utp_relay.zig");
    const mux = @import("../net/utp/multiplexer.zig");
    const io = testing_io;
    const multiplexer = try std.testing.allocator.create(mux.Multiplexer);
    defer std.testing.allocator.destroy(multiplexer);
    @import("../io/in_place.zig").assign_defaults(mux.Multiplexer, multiplexer);
    var listener = try seed_utp_relay.Listener.open(io, multiplexer, .{ .config = .{
        .address = relay.address(),
        .policy = .{ .kind = .socks5, .udp_associate = true },
    } });
    const started_ms = Io.Clock.awake.now(io).toMilliseconds();
    listener.close(io);
    try multiplexer.stop(io);
    const elapsed_ms = Io.Clock.awake.now(io).toMilliseconds() - started_ms;
    try std.testing.expect(elapsed_ms < 5000);
}

test "engine relayed seed: a listener closed as soon as it starts stops its watcher" {
    const io = testing_io;
    for (0..quick_close_rounds) |_| {
        var relay = try udp_fixture.Server.init(io, .{});
        defer relay.deinit(io);
        try relay.start(io);
        try close_right_after_start(&relay);
    }
}

test "engine relayed seed: echoed probe sources are validated before they are announced" {
    const echoed_address = @import("seed_utp_relay.zig").echoed_address;
    const relay: Io.net.IpAddress = .{ .ip4 = .loopback(4000) };
    const upstream: Io.net.IpAddress = .{ .ip4 = .loopback(4001) };
    try std.testing.expect(echoed_address(upstream, relay).?.eql(&upstream));
    const zero_port: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    try std.testing.expect(echoed_address(zero_port, relay) == null);
    const wildcard: Io.net.IpAddress = .{ .ip4 = .unspecified(4001) };
    try std.testing.expect(echoed_address(wildcard, relay) == null);
    const other_family: Io.net.IpAddress = .{ .ip6 = .loopback(4001) };
    try std.testing.expect(echoed_address(other_family, relay) == null);
}

fn slot_of(engine: *Engine, handle: u32) !*@TypeOf(engine.slots[0]) {
    for (engine.slots) |*slot| if (slot.handle == handle) return slot;
    return error.InvalidTransferHandle;
}

test "engine relayed seed: auto transport without incoming TCP still seeds over the associate" {
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    var state: [256]u8 = undefined;
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state(try std.fmt.bufPrint(
        &state,
        "d19:enable_incoming_tcpi0e" ++
            "14:proxy_hostname9:127.0.0.110:proxy_porti{d}e10:proxy_typei2e" ++
            "16:zt_proxy_requirei1e22:zt_proxy_udp_associatei1ee",
        .{fixture.relay.address().getPort()},
    ));
    const handle = try start_seeding_download_with(fixture, engine, .{ .auto = true });
    const config = (try slot_of(engine, handle)).options.seed_after_download.?;
    try std.testing.expectEqual(@as(?@import("../net/tcp.zig").Transport, .utp), config.transport);
    try std.testing.expect(!config.outgoing_only);
    try std.testing.expect(config.proxy != null);
    try engine.remove(handle);
}

test "engine relayed seed: a CONNECT-only proxy downloads over TCP and seeds outgoing only" {
    const io = testing_io;
    const test_relay = @import("../net/proxy/test_relay.zig");
    const fixture = try std.testing.allocator.create(Fixture);
    defer std.testing.allocator.destroy(fixture);
    try fixture.init(.{});
    defer fixture.deinit();
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed = try fixture.seeder.start_seed(.{
        .torrent = fixture.payload.torrent[0..fixture.payload.torrent_len],
        .source_path = try fixture.path("relay", &source_path),
        .transport = .tcp,
    });
    var seed_address = try wait_listening(fixture.seeder, seed);
    seed_address.ip4.bytes = .{ 127, 0, 0, 1 };
    var relay = try test_relay.Relay.init(io, .socks5);
    defer relay.deinit(io);
    var task = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer _ = task.cancel(io) catch {};
    var state: [192]u8 = undefined;
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state(try std.fmt.bufPrint(
        &state,
        "d14:proxy_hostname9:127.0.0.110:proxy_porti{d}e10:proxy_typei2e" ++
            "16:zt_proxy_requirei1ee",
        .{relay.address().getPort()},
    ));
    const handle = try start_seeding_download_with(fixture, engine, .{ .auto = true });
    const config = (try slot_of(engine, handle)).options.seed_after_download.?;
    try std.testing.expect(config.outgoing_only and config.proxy != null);
    _ = try engine.connect_peer(handle, seed_address);
    try std.testing.expect(try wait_verified(engine, handle, polls_max));
    const bound = try wait_listening(engine, handle);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &bound.ip4.bytes);
    try io.sleep(.fromMilliseconds(200), .awake);
    const snapshot = try engine.snapshot(handle);
    try std.testing.expect(snapshot.state != .failed);
    try std.testing.expect(relay.tunnels.load(.acquire) >= 1);
    try std.testing.expect(relay.target.?.eql(&seed_address));
    try engine.remove(handle);
    try fixture.seeder.remove(seed);
}
