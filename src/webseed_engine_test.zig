const std = @import("std");
const Io = std.Io;
const engine_module = @import("session/engine.zig");
const Server = @import("webseed_scheduler_test.zig").Server;
const Format = enum { v1, v2, hybrid };
const Metadata = struct { bytes: []const u8, info: []const u8 };

fn metadata(output: []u8, format: Format) !Metadata {
    var writer: Io.Writer = .fixed(output);
    var sha1: [20]u8 = undefined;
    var sha256: [32]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &sha1, .{});
    std.crypto.hash.sha2.Sha256.hash("abc", &sha256, .{});
    try writer.writeAll("d4:infod");
    const info_start: usize = 7;
    if (format != .v1) {
        try writer.writeAll("9:file treed1:fd0:d6:lengthi3e11:pieces root32:");
        try writer.writeAll(&sha256);
        try writer.writeAll("eee");
    }
    if (format != .v2) try writer.writeAll("6:lengthi3e");
    if (format != .v1) try writer.writeAll("12:meta versioni2e");
    try writer.writeAll("4:name1:f12:piece lengthi16384e");
    if (format != .v2) {
        try writer.writeAll("6:pieces20:");
        try writer.writeAll(&sha1);
    }
    try writer.writeByte('e');
    const info_end = writer.end;
    if (format != .v1) try writer.writeAll("12:piece layersde");
    try writer.writeByte('e');
    return .{ .bytes = output[0..writer.end], .info = output[info_start..info_end] };
}

fn magnet(output: []u8, value: Metadata, format: Format) ![]const u8 {
    if (format == .v2) {
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(value.info, &hash, .{});
        return std.fmt.bufPrint(output, "magnet:?xt=urn:btmh:1220{s}", .{
            std.fmt.bytesToHex(&hash, .lower),
        });
    }
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(value.info, &hash, .{});
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}", .{
        std.fmt.bytesToHex(&hash, .lower),
    });
}

fn wait_complete(engine: *engine_module.Engine, handle: u32) !void {
    const io = std.testing.io;
    const finish = Io.Clock.awake.now(io).addDuration(.fromSeconds(8));
    while (Io.Clock.awake.now(io).nanoseconds < finish.nanoseconds) {
        const state = try engine.snapshot(handle);
        if (state.state == .failed) {
            std.debug.print("Webseed Engine failure: {s}\n", .{state.error_name});
            return error.UnexpectedEngineFailure;
        }
        if (state.state == .complete) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.WebseedEngineObservationTimeout;
}

fn verify(engine: *engine_module.Engine, handle: u32) !void {
    const state = try engine.snapshot(handle);
    try std.testing.expectEqual(@as(u64, 3), state.progress.total_bytes);
    try std.testing.expectEqual(@as(u64, 3), state.progress.verified_bytes);
    var actual: [3]u8 = undefined;
    const bytes = try engine.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &actual);
    try std.testing.expectEqualStrings("abc", bytes);
}

fn replay_offline(
    engine: *engine_module.Engine,
    options: struct {
        format: Format,
        metadata: Metadata,
        path: []const u8,
        sources: []const engine_module.WebseedSource,
    },
) !void {
    var uri: [128]u8 = undefined;
    const handle = try engine.start(.{
        .magnet = try magnet(&uri, options.metadata, options.format),
        .torrent = options.metadata.bytes,
        .output_path = options.path,
        .timeout_ms = 5000,
        .resume_existing = true,
        .webseeds = options.sources,
    });
    defer engine.remove(handle) catch {};
    try wait_complete(engine, handle);
    try verify(engine, handle);
    try std.testing.expectEqual(@as(u64, 0), (try engine.snapshot(handle)).progress.written_bytes);
}

fn transfer(format: Format, direct: bool) !void {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const engine = try std.testing.allocator.create(engine_module.Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    var listener_open = true;
    defer if (listener_open) listener.deinit(io);
    var server: Server = .{ .io = io, .listener = &listener, .corrupt = false };
    var future = try io.concurrent(Server.run, .{&server});
    defer future.cancel(io) catch {};
    var source: [512]u8 = undefined;
    const value = try metadata(&source, format);
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var output: [4096]u8 = undefined;
    const path = try std.fmt.bufPrint(&output, "{s}/output", .{parent[0..length]});
    var url_buffer: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "http://127.0.0.1:{d}/f", .{
        listener.socket.address.getPort(),
    });
    const sources = [_]engine_module.WebseedSource{.{
        .url = url,
        .address = listener.socket.address,
    }};
    var uri: [128]u8 = undefined;
    const handle = if (direct) try engine.start_v2(.{
        .torrent = value.bytes,
        .address = .{ .ip4 = .loopback(0) },
        .output_path = path,
        .timeout_ms = 5000,
        .webseeds = &sources,
    }) else try engine.start(.{
        .magnet = try magnet(&uri, value, format),
        .torrent = value.bytes,
        .output_path = path,
        .timeout_ms = 5000,
        .webseeds = &sources,
    });
    var removed = false;
    defer if (!removed) engine.remove(handle) catch {};
    try wait_complete(engine, handle);
    try verify(engine, handle);
    try future.await(io);
    listener.deinit(io);
    listener_open = false;
    try std.testing.expectEqual(@as(u32, 1), server.requests);
    var exported: [512]u8 = undefined;
    const exported_source = try engine.export_torrent(handle, &exported);
    try engine.remove(handle);
    removed = true;
    try std.testing.expectError(error.InvalidTransferHandle, engine.snapshot(handle));
    try replay_offline(engine, .{
        .format = format,
        .metadata = .{ .bytes = exported_source, .info = value.info },
        .path = path,
        .sources = &sources,
    });
    try std.testing.expectEqual(@as(u32, 1), server.requests);
}

test "webseed Engine fixtures: generated metainfo parses with independent identities" {
    const bencode = @import("bencode.zig");
    var nodes: [64]bencode.Node = undefined;
    var source: [512]u8 = undefined;
    for ([_]Format{ .v1, .v2, .hybrid }) |format| {
        const value = try metadata(&source, format);
        if (format == .v1) {
            const meta = @import("torrent/metainfo.zig");
            var files: [1]meta.File = undefined;
            var paths: [4]bencode.Span = undefined;
            const parsed = try meta.parse(value.bytes, .{
                .nodes = &nodes,
                .files = &files,
                .path_components = &paths,
            });
            var expected: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(value.info, &expected, .{});
            try std.testing.expectEqualSlices(u8, &expected, &parsed.info_hash);
        } else {
            const meta = @import("torrent/metainfo_v2.zig");
            var files: [1]meta.File = undefined;
            var paths: [4]bencode.Span = undefined;
            const parsed = try meta.parse(value.bytes, .{
                .nodes = &nodes,
                .files = &files,
                .path_components = &paths,
            });
            var expected: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(value.info, &expected, .{});
            try std.testing.expectEqualSlices(u8, &expected, &parsed.info_hash);
            try std.testing.expectEqual(format == .hybrid, parsed.hybrid != null);
        }
    }
}

test "webseed Engine: imported v1 v2 and hybrid complete with no peer sources" {
    try transfer(.v1, false);
    try transfer(.v2, false);
    try transfer(.hybrid, false);
}

test "webseed Engine: direct v2 and hybrid complete with no peer endpoint" {
    try transfer(.v2, true);
    try transfer(.hybrid, true);
}

fn source_url(output: []u8, listener: *const Io.net.Server) ![]const u8 {
    return std.fmt.bufPrint(output, "http://127.0.0.1:{d}/f", .{listener.socket.address.getPort()});
}

fn wait_requests(server: *const Server) !void {
    const io = std.testing.io;
    const finish = Io.Clock.awake.now(io).addDuration(.fromSeconds(5));
    while (@atomicLoad(u32, &server.requests, .acquire) == 0) {
        if (Io.Clock.awake.now(io).nanoseconds >= finish.nanoseconds)
            return error.WebseedEngineObservationTimeout;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
}

test "webseed Engine: direct v2 picks up a web seed added at runtime" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const engine = try std.testing.allocator.create(engine_module.Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var corrupt_listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer corrupt_listener.deinit(io);
    var good_listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer good_listener.deinit(io);
    var silent_peer = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer silent_peer.deinit(io);
    var corrupt: Server = .{ .io = io, .listener = &corrupt_listener, .corrupt = true };
    var good: Server = .{ .io = io, .listener = &good_listener, .corrupt = false };
    var corrupt_future = try io.concurrent(Server.run, .{&corrupt});
    defer corrupt_future.cancel(io) catch {};
    var good_future = try io.concurrent(Server.run, .{&good});
    defer good_future.cancel(io) catch {};
    var source: [512]u8 = undefined;
    const value = try metadata(&source, .v2);
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var output: [4096]u8 = undefined;
    const path = try std.fmt.bufPrint(&output, "{s}/output", .{parent[0..length]});
    var corrupt_url: [128]u8 = undefined;
    const initial = [_]engine_module.WebseedSource{.{
        .url = try source_url(&corrupt_url, &corrupt_listener),
        .address = corrupt_listener.socket.address,
    }};
    const handle = try engine.start_v2(.{
        .torrent = value.bytes,
        .address = silent_peer.socket.address,
        .output_path = path,
        .timeout_ms = 8000,
        .webseeds = &initial,
    });
    defer engine.remove(handle) catch {};
    try wait_requests(&corrupt);
    try std.testing.expect((try engine.snapshot(handle)).state != .complete);
    var good_url: [128]u8 = undefined;
    _ = try engine.add_web_seed(handle, .{
        .url = try source_url(&good_url, &good_listener),
        .address = good_listener.socket.address,
    });
    try wait_complete(engine, handle);
    try verify(engine, handle);
    try good_future.await(io);
    try std.testing.expectEqual(@as(u32, 1), good.requests);
}

const test_relay = @import("net/proxy/test_relay.zig");

fn proxied_transfer(format: Format, kind: test_relay.Kind) !void {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const engine = try std.testing.allocator.create(engine_module.Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var relay = try test_relay.Relay.init(io, kind);
    defer relay.deinit(io);
    var relaying = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer _ = relaying.cancel(io) catch {};
    var settings = engine.network;
    settings.proxy.kind = switch (kind) {
        .socks5 => .socks5,
        .http_connect => .http_connect,
    };
    settings.proxy.address = relay.address();
    try engine.apply_settings(settings);
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var server: Server = .{ .io = io, .listener = &listener, .corrupt = false };
    var serving = try io.concurrent(Server.run, .{&server});
    defer serving.cancel(io) catch {};
    var source: [512]u8 = undefined;
    const value = try metadata(&source, format);
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var output: [4096]u8 = undefined;
    const path = try std.fmt.bufPrint(&output, "{s}/output", .{parent[0..length]});
    var url_buffer: [128]u8 = undefined;
    const url = try source_url(&url_buffer, &listener);
    const sources = [_]engine_module.WebseedSource{.{
        .url = url,
        .address = listener.socket.address,
    }};
    var uri: [128]u8 = undefined;
    const handle = try engine.start(.{
        .magnet = try magnet(&uri, value, format),
        .torrent = value.bytes,
        .output_path = path,
        .timeout_ms = 5000,
        .webseeds = &sources,
    });
    defer engine.remove(handle) catch {};
    try wait_complete(engine, handle);
    try verify(engine, handle);
    try std.testing.expectEqual(@as(u32, 1), server.requests);
    try std.testing.expect(relay.tunnels.load(.acquire) >= 1);
    try std.testing.expect(relay.target.?.eql(&listener.socket.address));
}

test "webseed Engine: v1 and v2 web seeds tunnel through SOCKS5 and HTTP CONNECT proxies" {
    for ([_]Format{ .v1, .v2, .hybrid }) |format| {
        for ([_]test_relay.Kind{ .socks5, .http_connect }) |kind| {
            try proxied_transfer(format, kind);
        }
    }
}

const ProxyKind = enum { direct, socks5, http_connect };

const EngineFixture = struct {
    engine: *engine_module.Engine,
    temporary: std.testing.TmpDir,
    path_buffer: [4096]u8 = undefined,
    path: []const u8 = "",

    fn init(fixture: *EngineFixture) !void {
        const io = std.testing.io;
        fixture.temporary = std.testing.tmpDir(.{});
        fixture.engine = try std.testing.allocator.create(engine_module.Engine);
        fixture.engine.prepare();
        try fixture.engine.init();
        var parent: [4096]u8 = undefined;
        const length = try fixture.temporary.dir.realPath(io, &parent);
        fixture.path = try std.fmt.bufPrint(&fixture.path_buffer, "{s}/output", .{
            parent[0..length],
        });
    }

    fn deinit(fixture: *EngineFixture) void {
        fixture.engine.deinit();
        std.testing.allocator.destroy(fixture.engine);
        fixture.temporary.cleanup();
    }

    fn allow_local_web_seeds(fixture: *EngineFixture) !void {
        var settings = fixture.engine.network;
        settings.allow_local_web_seeds = true;
        try fixture.engine.apply_settings(settings);
    }

    fn route(fixture: *EngineFixture, kind: ProxyKind, address: Io.net.IpAddress) !void {
        if (kind == .direct) return;
        var settings = fixture.engine.network;
        settings.proxy.kind = if (kind == .socks5) .socks5 else .http_connect;
        settings.proxy.address = address;
        try fixture.engine.apply_settings(settings);
    }
};

fn hostname_transfer(format: Format, kind: ProxyKind) !void {
    const io = std.testing.io;
    var fixture: EngineFixture = .{ .engine = undefined, .temporary = undefined };
    try fixture.init();
    defer fixture.deinit();
    const relay_kind: test_relay.Kind = if (kind == .http_connect) .http_connect else .socks5;
    var relay = try test_relay.Relay.init(io, relay_kind);
    defer relay.deinit(io);
    var relaying = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer _ = relaying.cancel(io) catch {};
    try fixture.route(kind, relay.address());
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var server: Server = .{ .io = io, .listener = &listener, .corrupt = false };
    var serving = try io.concurrent(Server.run, .{&server});
    defer serving.cancel(io) catch {};
    var source: [512]u8 = undefined;
    const value = try metadata(&source, format);
    var url_buffer: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "http://localhost:{d}/f", .{
        listener.socket.address.getPort(),
    });
    const sources = [_]engine_module.WebseedSource{.{ .url = url }};
    var uri: [128]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try magnet(&uri, value, format),
        .torrent = value.bytes,
        .output_path = fixture.path,
        .timeout_ms = 5000,
        .webseeds = &sources,
    });
    defer fixture.engine.remove(handle) catch {};
    try wait_complete(fixture.engine, handle);
    try verify(fixture.engine, handle);
    try std.testing.expectEqual(@as(u32, 1), server.requests);
    if (kind == .direct) return;
    try std.testing.expect(relay.tunnels.load(.acquire) >= 1);
    try std.testing.expectEqualStrings("localhost", relay.requested_hostname());
}

test "webseed Engine: sources without an address resolve locally or through proxy DNS" {
    for ([_]Format{ .v1, .v2, .hybrid }) |format| {
        for ([_]ProxyKind{ .direct, .socks5, .http_connect }) |kind| {
            try hostname_transfer(format, kind);
        }
    }
}

test "webseed Engine: proxy-only hostname sources fail closed without direct traffic" {
    const io = std.testing.io;
    var fixture: EngineFixture = .{ .engine = undefined, .temporary = undefined };
    try fixture.init();
    defer fixture.deinit();
    var closed = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    const unreachable_proxy = closed.socket.address;
    closed.deinit(io);
    try fixture.route(.socks5, unreachable_proxy);
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var server: Server = .{ .io = io, .listener = &listener, .corrupt = false };
    var serving = try io.concurrent(Server.run, .{&server});
    defer serving.cancel(io) catch {};
    var source: [512]u8 = undefined;
    const value = try metadata(&source, .v1);
    var url_buffer: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buffer, "http://localhost:{d}/f", .{
        listener.socket.address.getPort(),
    });
    const sources = [_]engine_module.WebseedSource{.{ .url = url }};
    var uri: [128]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try magnet(&uri, value, .v1),
        .torrent = value.bytes,
        .output_path = fixture.path,
        .timeout_ms = 2000,
        .webseeds = &sources,
    });
    try io.sleep(.fromMilliseconds(600), .awake);
    try std.testing.expect((try fixture.engine.snapshot(handle)).state != .complete);
    try std.testing.expectEqual(@as(u32, 0), server.requests);
    try fixture.engine.remove(handle);
    var settings = fixture.engine.network;
    settings.proxy.webseeds = false;
    try fixture.engine.apply_settings(settings);
    const denied = try fixture.engine.start(.{
        .magnet = try magnet(&uri, value, .v1),
        .torrent = value.bytes,
        .output_path = fixture.path,
        .timeout_ms = 2000,
        .webseeds = &sources,
    });
    defer fixture.engine.remove(denied) catch {};
    const listing = try fixture.engine.web_seeds(denied);
    try std.testing.expectEqual(@as(u32, 1), listing.count);
    try std.testing.expect(listing.entries[0].address == null);
    try std.testing.expectEqual(@as(u32, 0), server.requests);
}

const exact_fixture = @import("webseed/exact_source_test.zig");

fn exact_source_transfer(kind: ProxyKind) !void {
    const io = std.testing.io;
    var fixture: EngineFixture = .{ .engine = undefined, .temporary = undefined };
    try fixture.init();
    defer fixture.deinit();
    try fixture.allow_local_web_seeds();
    const relay_kind: test_relay.Kind = if (kind == .http_connect) .http_connect else .socks5;
    var relay = try test_relay.Relay.init(io, relay_kind);
    defer relay.deinit(io);
    var relaying = try io.concurrent(test_relay.Relay.run, .{ &relay, io });
    defer _ = relaying.cancel(io) catch {};
    try fixture.route(kind, relay.address());
    const host = if (kind == .direct) "127.0.0.1" else "localhost";
    var seed_listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer seed_listener.deinit(io);
    var seed: Server = .{ .io = io, .listener = &seed_listener, .corrupt = false };
    var seeding = try io.concurrent(Server.run, .{&seed});
    defer seeding.cancel(io) catch {};
    var seed_url: [128]u8 = undefined;
    const seed_text = try std.fmt.bufPrint(&seed_url, "http://{s}:{d}/f", .{
        host, seed_listener.socket.address.getPort(),
    });
    var body_buffer: [512]u8 = undefined;
    const body = try exact_fixture.torrent_bytes(
        &body_buffer,
        if (kind == .direct) null else seed_text,
    );
    var torrent_listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer torrent_listener.deinit(io);
    var torrents: exact_fixture.TorrentServer = .{
        .io = io,
        .listener = &torrent_listener,
        .body = body,
    };
    var serving = try io.concurrent(exact_fixture.TorrentServer.run, .{&torrents});
    defer serving.cancel(io) catch {};
    var uri: [512]u8 = undefined;
    const hash = exact_fixture.info_hash(body);
    const link = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}" ++
        "&xs=http://{s}:{d}/t.torrent{s}{s}", .{
        std.fmt.bytesToHex(&hash, .lower),
        host,
        torrent_listener.socket.address.getPort(),
        if (kind == .direct) "&ws=" else "",
        if (kind == .direct) seed_text else "",
    });
    const handle = try fixture.engine.start(.{
        .magnet = link,
        .output_path = fixture.path,
        .timeout_ms = 6000,
    });
    defer fixture.engine.remove(handle) catch {};
    try wait_complete(fixture.engine, handle);
    try verify(fixture.engine, handle);
    try std.testing.expect(torrents.requests.load(.acquire) >= 1);
    try std.testing.expectEqual(@as(u32, 1), seed.requests);
    if (kind == .direct) return;
    try std.testing.expectEqualStrings("localhost", relay.requested_hostname());
}

test "webseed Engine: magnet xs metadata feeds ws and url-list sources directly and proxied" {
    for ([_]ProxyKind{ .direct, .socks5, .http_connect }) |kind| try exact_source_transfer(kind);
}

fn exact_source_v2_transfer(format: Format) !void {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const engine = try std.testing.allocator.create(engine_module.Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    defer engine.deinit();
    var settings = engine.network;
    settings.allow_local_web_seeds = true;
    try engine.apply_settings(settings);
    var seed_listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer seed_listener.deinit(io);
    var seed: Server = .{ .io = io, .listener = &seed_listener, .corrupt = false };
    var seeding = try io.concurrent(Server.run, .{&seed});
    defer seeding.cancel(io) catch {};
    var source: [512]u8 = undefined;
    const value = try metadata(&source, format);
    var torrent_listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer torrent_listener.deinit(io);
    var torrents: exact_fixture.TorrentServer = .{
        .io = io,
        .listener = &torrent_listener,
        .body = value.bytes,
    };
    var serving = try io.concurrent(exact_fixture.TorrentServer.run, .{&torrents});
    defer serving.cancel(io) catch {};
    var uri: [512]u8 = undefined;
    var path: [4096]u8 = undefined;
    const handle = try engine.start(.{
        .magnet = try exact_magnet(&uri, value, format, .{
            .torrent_port = torrent_listener.socket.address.getPort(),
            .seed_port = seed_listener.socket.address.getPort(),
        }),
        .output_path = try temporary_path(&temporary, &path),
        .timeout_ms = 6000,
    });
    defer engine.remove(handle) catch {};
    try wait_complete(engine, handle);
    try verify(engine, handle);
    try std.testing.expect(torrents.requests.load(.acquire) >= 1);
}

const ExactPorts = struct { torrent_port: u16, seed_port: u16 };

fn exact_magnet(output: []u8, value: Metadata, format: Format, ports: ExactPorts) ![]const u8 {
    var v2: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(value.info, &v2, .{});
    var v1: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(value.info, &v1, .{});
    var writer: Io.Writer = .fixed(output);
    try writer.print("magnet:?xt=urn:btmh:1220{s}", .{std.fmt.bytesToHex(&v2, .lower)});
    if (format == .hybrid) try writer.print("&xt=urn:btih:{s}", .{std.fmt.bytesToHex(&v1, .lower)});
    try writer.print("&xs=http://127.0.0.1:{d}/t.torrent", .{ports.torrent_port});
    try writer.print("&ws=http://127.0.0.1:{d}/f", .{ports.seed_port});
    return writer.buffered();
}

fn temporary_path(temporary: *std.testing.TmpDir, output: []u8) ![]const u8 {
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(std.testing.io, &parent);
    return std.fmt.bufPrint(output, "{s}/output", .{parent[0..length]});
}

test "webseed Engine: btmh v2 and hybrid magnets adopt xs metadata verified by the v2 hash" {
    for ([_]Format{ .v2, .hybrid }) |format| try exact_source_v2_transfer(format);
}

fn start_magnet_web_seed(
    fixture: *EngineFixture,
    value: Metadata,
    listener: *const Io.net.Server,
    uri: []u8,
    path: []const u8,
) !u32 {
    var hash_uri: [128]u8 = undefined;
    const link = try std.fmt.bufPrint(uri, "{s}&ws=http://127.0.0.1:{d}/f", .{
        try magnet(&hash_uri, value, .v1),
        listener.socket.address.getPort(),
    });
    return fixture.engine.start(.{
        .magnet = link,
        .torrent = value.bytes,
        .output_path = path,
        .timeout_ms = 5000,
    });
}

test "webseed Engine: magnet web seeds on the local network wait for allow_local_web_seeds" {
    const io = std.testing.io;
    var fixture: EngineFixture = .{ .engine = undefined, .temporary = undefined };
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expect(!fixture.engine.network.allow_local_web_seeds);
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var server: Server = .{ .io = io, .listener = &listener, .corrupt = false };
    var serving = try io.concurrent(Server.run, .{&server});
    defer serving.cancel(io) catch {};
    var source: [512]u8 = undefined;
    const value = try metadata(&source, .v1);
    var uri: [256]u8 = undefined;
    const refused = try start_magnet_web_seed(&fixture, value, &listener, &uri, fixture.path);
    try io.sleep(.fromMilliseconds(600), .awake);
    try std.testing.expectEqual(@as(u32, 1), (try fixture.engine.web_seeds(refused)).count);
    try std.testing.expect((try fixture.engine.snapshot(refused)).state != .complete);
    try std.testing.expectEqual(@as(u32, 0), server.requests);
    try fixture.engine.remove(refused);
    try fixture.allow_local_web_seeds();
    var allowed_path: [4096]u8 = undefined;
    const path = try std.fmt.bufPrint(&allowed_path, "{s}-allowed", .{fixture.path});
    const allowed = try start_magnet_web_seed(&fixture, value, &listener, &uri, path);
    defer fixture.engine.remove(allowed) catch {};
    try wait_complete(fixture.engine, allowed);
    try verify(fixture.engine, allowed);
    try std.testing.expectEqual(@as(u32, 1), server.requests);
}

test "webseed Engine: user web seeds on the local network work under the default setting" {
    const io = std.testing.io;
    var fixture: EngineFixture = .{ .engine = undefined, .temporary = undefined };
    try fixture.init();
    defer fixture.deinit();
    try std.testing.expect(!fixture.engine.network.allow_local_web_seeds);
    var listener = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer listener.deinit(io);
    var server: Server = .{ .io = io, .listener = &listener, .corrupt = false };
    var serving = try io.concurrent(Server.run, .{&server});
    defer serving.cancel(io) catch {};
    var source: [512]u8 = undefined;
    const value = try metadata(&source, .v1);
    var url_buffer: [128]u8 = undefined;
    const sources = [_]engine_module.WebseedSource{.{
        .url = try source_url(&url_buffer, &listener),
    }};
    var uri: [128]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = try magnet(&uri, value, .v1),
        .torrent = value.bytes,
        .output_path = fixture.path,
        .timeout_ms = 5000,
        .webseeds = &sources,
    });
    defer fixture.engine.remove(handle) catch {};
    try wait_complete(fixture.engine, handle);
    try verify(fixture.engine, handle);
    try std.testing.expectEqual(@as(u32, 1), server.requests);
}
