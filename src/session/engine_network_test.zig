const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const engine_module = @import("engine.zig");
const network_settings = @import("network_settings.zig");
const mse_policy = @import("../net/mse/policy.zig");

const Engine = engine_module.Engine;
const zero_magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000";
const proxy_state = "d14:proxy_hostname9:127.0.0.110:proxy_porti1080e10:proxy_typei2ee";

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

test "engine network: session state saves libtorrent defaults and loads partial updates" {
    const engine = try open_engine();
    defer close_engine(engine);
    const output = try std.testing.allocator.alloc(u8, network_settings.state_bytes_max);
    defer std.testing.allocator.free(output);
    const saved = try engine.save_state(output);
    try std.testing.expect(std.mem.startsWith(u8, saved, "d9:ip filter0:12:peer classes56:"));
    const settings_entry = "8:settingsd15:active_checkingi1e";
    try std.testing.expect(std.mem.indexOf(u8, saved, settings_entry) != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "14:out_enc_policyi1e") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "13:in_enc_policyi1e") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "10:ssl_listeni4433e") != null);
    try engine.load_state("d15:active_checkingi3e14:out_enc_policyi2ee");
    try std.testing.expectEqual(@as(u8, 3), engine.check_queue.active_checking_max);
    try std.testing.expectEqual(mse_policy.Policy.disabled, engine.network.encryption.out_policy);
    try std.testing.expectEqual(mse_policy.Policy.enabled, engine.network.encryption.in_policy);
    const again = try engine.save_state(output);
    const restored = try network_settings.decode(again, &network_settings.Settings{});
    try std.testing.expectEqual(@as(u8, 3), restored.active_checking);
    try std.testing.expectError(error.InvalidSessionState, engine.load_state("d14:out_enc_policy"));
    try std.testing.expectEqual(@as(u8, 3), engine.check_queue.active_checking_max);
    try std.testing.expectError(error.OverlappingBuffers, engine.load_state(
        std.mem.asBytes(&engine.network)[0..8],
    ));
}

test "engine network: required proxy fails closed before direct listeners and side channels" {
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state(proxy_state);
    try std.testing.expect(engine.network.proxy_config() != null);
    const loopback: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    try std.testing.expectError(error.ProxyExposureDenied, engine.listen_tcp(loopback));
    try std.testing.expectError(error.ProxyExposureDenied, engine.dht_start(.{
        .address_ip4 = loopback,
    }));
    try std.testing.expectError(error.ProxyExposureDenied, engine.lsd_start(.{}));
    try std.testing.expectError(error.ProxyExposureDenied, engine.natpmp_start(.{
        .gateway = .{ .ip4 = .loopback(5351) },
    }));
    try std.testing.expectError(error.ProxyExposureDenied, engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-proxy-utp-output",
        .transport = .utp,
    }));
    try std.testing.expectError(error.ProxyExposureDenied, engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-proxy-dht-output",
        .dht_bootstrap = .{ .ip4 = .loopback(6881) },
    }));
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-proxy-tcp-output",
    });
    const slot = &engine.slots[0];
    try std.testing.expectEqual(handle, slot.handle);
    try std.testing.expect(slot.options.proxy != null);
    try std.testing.expectEqual(mse_policy.Policy.enabled, slot.options.encryption.out_policy);
    try std.testing.expectError(error.EngineBusy, engine.load_state("d10:proxy_typei0ee"));
    try engine.remove(handle);
    try engine.load_state("d10:proxy_typei0ee");
    try std.testing.expect(engine.network.proxy_config() == null);
}

test "engine network: enabling a required proxy refuses while a direct service runs" {
    const engine = try open_engine();
    defer close_engine(engine);
    _ = try engine.dht_start(.{ .address_ip4 = .{ .ip4 = .loopback(0) }, .routers = &.{} });
    try std.testing.expectError(error.ProxyExposureDenied, engine.load_state(proxy_state));
    try std.testing.expect(engine.network.proxy_config() == null);
    _ = try engine.dht_stop();
    try engine.load_state(proxy_state);
    const relaxed = "d12:zt_proxy_dhti1e22:zt_proxy_udp_associatei1ee";
    try engine.load_state(relaxed);
    try std.testing.expect(engine.network.exposure().dht == false);
}

const loopback_lsd: [1]@import("../lsd/policy.zig").Network = .{
    .{ .address = .{ .ip4 = .loopback(0) }, .prefix_bits = 8 },
};
const required_proxy_without_lsd = "d10:enable_lsdi0e14:proxy_hostname9:127.0.0.1" ++
    "10:proxy_porti1080e10:proxy_typei2e16:zt_proxy_requirei1ee";

fn ensure_lsd(engine: *Engine) !void {
    try engine.load_state("d10:enable_lsdi1ee");
    if ((try engine.lsd_snapshot()).phase == .running) return;
    _ = try engine.lsd_start(.{ .networks = &loopback_lsd });
}

test "engine network: one apply disables LSD and DHT before validating a required proxy" {
    if (!@import("../lsd/socket.zig").multicast_supported) return error.SkipZigTest;
    const engine = try open_engine();
    defer close_engine(engine);
    try ensure_lsd(engine);
    _ = try engine.dht_start(.{ .address_ip4 = .{ .ip4 = .loopback(0) }, .routers = &.{} });
    try std.testing.expectError(error.ProxyExposureDenied, engine.load_state(
        required_proxy_without_lsd,
    ));
    try std.testing.expect(engine.network.proxy_config() == null);
    try std.testing.expectEqual(.running, (try engine.lsd_snapshot()).phase);
    try engine.load_state("d10:enable_dhti0e" ++ required_proxy_without_lsd[1..]);
    try std.testing.expect(engine.network.proxy_config() != null);
    try std.testing.expect(!engine.network.transports.enable_lsd);
    try std.testing.expect((try engine.lsd_snapshot()).phase != .running);
    try std.testing.expect(!(try engine.dht.snapshot(engine.runtime.io())).listening());
}

test "engine network: a required proxy apply keeps services when the request keeps them" {
    if (!@import("../lsd/socket.zig").multicast_supported) return error.SkipZigTest;
    const engine = try open_engine();
    defer close_engine(engine);
    try ensure_lsd(engine);
    try std.testing.expectError(error.ProxyExposureDenied, engine.load_state(
        "d10:enable_lsdi1e14:proxy_hostname9:127.0.0.110:proxy_porti1080e" ++
            "10:proxy_typei2e16:zt_proxy_requirei1ee",
    ));
    try std.testing.expectEqual(.running, (try engine.lsd_snapshot()).phase);
    try std.testing.expect(engine.network.proxy_config() == null);
    _ = try engine.lsd_stop();
}

test "engine network: SSL certificates require metadata an SSL torrent and a listener" {
    const engine = try open_engine();
    defer close_engine(engine);
    try std.testing.expectError(
        error.InvalidTransferHandle,
        engine.set_ssl_certificate(9, "c", "k"),
    );
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-ssl-certificate-output",
    });
    try std.testing.expectError(
        error.MetadataNotReady,
        engine.set_ssl_certificate(handle, "c", "k"),
    );
    try std.testing.expect((try engine.ssl_snapshot()).address == null);
    try engine.remove(handle);
}

test "engine network: I2P session follows settings and marks .i2p tracker torrents" {
    const fake = @import("../net/i2p/testing/fake_sam.zig");
    const io = testing_io;
    var bridge = try fake.Bridge.init(io, .none);
    defer bridge.deinit();
    try bridge.start();
    const engine = try open_engine();
    defer close_engine(engine);
    try std.testing.expectError(error.I2pSessionRequired, engine.i2p_start("zt"));
    var state_buffer: [128]u8 = undefined;
    const state_format = "d12:i2p_hostname9:127.0.0.18:i2p_porti{d}ee";
    const state = try std.fmt.bufPrint(&state_buffer, state_format, .{bridge.address().getPort()});
    try engine.load_state(state);
    try std.testing.expectError(error.TcpListenerRequired, engine.i2p_start("zt"));
    _ = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const status = try engine.i2p_start("zt");
    try std.testing.expect(status.active);
    try std.testing.expect(engine.i2p.local_destination_text() != null);
    const handle = try engine.start(.{
        .magnet = zero_magnet ++ "&tr=http%3A%2F%2Ftracker.i2p%2Fa",
        .output_path = "unused-i2p-output",
    });
    try std.testing.expect(try engine.torrent_is_i2p(handle));
    try std.testing.expect(engine.slots[0].options.announce.i2p_destination.len != 0);
    try std.testing.expectError(
        error.I2pMixedPeerDenied,
        engine.connect_peer(handle, .{ .ip4 = .loopback(6881) }),
    );
    try engine.remove(handle);
    try engine.i2p_stop();
    try std.testing.expect(!(try engine.i2p_snapshot()).active);
}

test "engine network: a listener bound to one interface address accepts I2P peers" {
    const interface = @import("testing/interface_address.zig");
    try test_i2p_incoming(try interface.first_ip4(testing_io));
}

test "engine network: a loopback listener accepts I2P peers" {
    try test_i2p_incoming(.{ .ip4 = .loopback(0) });
}

fn test_i2p_incoming(address: std.Io.net.IpAddress) !void {
    const fake = @import("../net/i2p/testing/fake_sam.zig");
    const io = testing_io;
    var bridge = try fake.Bridge.init(io, .none);
    defer bridge.deinit();
    try bridge.start();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    const engine = try open_engine();
    defer close_engine(engine);
    var state: [128]u8 = undefined;
    try engine.load_state(try std.fmt.bufPrint(
        &state,
        "d12:i2p_hostname9:127.0.0.18:i2p_porti{d}ee",
        .{bridge.address().getPort()},
    ));
    _ = try engine.listen_tcp(address);
    _ = try engine.i2p_start("seeder");
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root);
    var path: [engine_module.path_bytes_max]u8 = undefined;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    var metainfo: [128]u8 = undefined;
    const handle = try engine.start_seed(.{
        .torrent = try std.fmt.bufPrint(
            &metainfo,
            "d4:infod6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces20:{s}ee",
            .{&hash},
        ),
        .source_path = try std.fmt.bufPrint(&path, "{s}/a", .{root[0..root_len]}),
        .announce_trackers = false,
    });
    try wait_dispatchable(engine, handle);
    try expect_i2p_handshake(io, bridge.address(), .{
        .seeder = engine.i2p.local_destination_text().?,
        .info_hash = (try engine.metadata(handle)).info_hash,
    });
    try std.testing.expect(engine.origins.snapshot(io).resolved >= 1);
    try engine.remove(handle);
}

fn wait_dispatchable(engine: *Engine, handle: u32) !void {
    for (0..5000) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding) return;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

fn expect_i2p_handshake(
    io: std.Io,
    bridge_address: std.Io.net.IpAddress,
    peer: struct { seeder: []const u8, info_hash: [20]u8 },
) !void {
    const Service = engine_module.i2p_peers.Service;
    const echo = @import("testing/relay_echo.zig");
    const tcp_deadline = @import("../net/tcp_deadline.zig");
    const timeout: std.Io.Timeout = .{
        .duration = .{ .clock = .awake, .raw = .fromSeconds(5) },
    };
    const leecher = try std.testing.allocator.create(Service);
    defer std.testing.allocator.destroy(leecher);
    @import("../io/in_place.zig").assign_defaults(Service, leecher);
    _ = try leecher.start(io, .{
        .sam_address = bridge_address,
        .nickname = "leecher",
        .incoming_target = .{ .ip4 = .loopback(9) },
        .control_timeout_ms = 5000,
    });
    defer leecher.stop(io);
    const relay = try leecher.outgoing(io, peer.seeder, timeout);
    const stream = try tcp_deadline.connect(io, relay, timeout);
    defer stream.close(io);
    var bytes: [68]u8 = undefined;
    try echo.write_all(io, stream, try @import("../peer/handshake.zig").encode_handshake(.{
        .info_hash = peer.info_hash,
        .peer_id = @splat(9),
    }, &bytes));
    var reply: [68]u8 = undefined;
    var received: usize = 0;
    while (received < reply.len) {
        const count = try echo.read_some(io, stream, reply[received..]);
        if (count == 0) return error.EndOfStream;
        received += count;
    }
    try std.testing.expectEqualSlices(u8, &peer.info_hash, reply[28..48]);
}

const ssl_test_name = "ssl.bin";
const ssl_test_payload = "abc";
const ssl_pem_bytes_max = 8192;
const pkcs8_ed25519_prefix = "\x30\x2e\x02\x01\x00\x30\x05\x06\x03\x2b\x65\x70\x04\x22\x04\x20";

const SslPeer = struct {
    cert: [ssl_pem_bytes_max]u8 = undefined,
    cert_len: usize = 0,
    key: [128]u8 = undefined,
    key_len: usize = 0,

    fn init(self: *SslPeer, seed: u8) !void {
        const factory = @import("../crypto/testing/certificates.zig");
        var der: [factory.bytes_max]u8 = undefined;
        const leaf = try factory.create(.{
            .subject = "peer",
            .issuer = "torrent root",
            .subject_seed = @splat(seed),
            .issuer_seed = @splat(1),
            .key_usage = 1,
            .dns_name = ssl_test_name,
        }, &der);
        const ssl_cert = @import("../torrent/ssl_cert.zig");
        self.cert_len = (try ssl_cert.encode_pem(leaf, &self.cert)).len;
        var key_der: [48]u8 = undefined;
        @memcpy(key_der[0..16], pkcs8_ed25519_prefix);
        key_der[16..48].* = @splat(seed);
        var encoded: [64]u8 = undefined;
        const body = std.base64.standard.Encoder.encode(&encoded, &key_der);
        self.key_len = (try std.fmt.bufPrint(&self.key, "{s}\n{s}\n{s}\n", .{
            "-----BEGIN PRIVATE KEY-----", body, "-----END PRIVATE KEY-----",
        })).len;
    }
};

const SslTorrent = struct {
    info: [ssl_pem_bytes_max + 256]u8 = undefined,
    metainfo: [ssl_pem_bytes_max + 512]u8 = undefined,
    envelope: [ssl_pem_bytes_max + 512]u8 = undefined,
    uri: [128]u8 = undefined,
    nodes: [64]@import("../bencode.zig").Node = undefined,
    files: [1]@import("../torrent/metainfo.zig").File = undefined,
    paths: [1]@import("../bencode.zig").Span = undefined,
    metainfo_len: usize = 0,
    envelope_len: usize = 0,
    uri_len: usize = 0,
    info_hash: [20]u8 = undefined,

    fn init(self: *SslTorrent) !void {
        const factory = @import("../crypto/testing/certificates.zig");
        const ssl_cert = @import("../torrent/ssl_cert.zig");
        var der: [factory.bytes_max]u8 = undefined;
        const root = try factory.create(.{
            .subject = "torrent root",
            .issuer = "torrent root",
            .subject_seed = @splat(1),
            .issuer_seed = @splat(1),
            .is_ca = true,
            .key_usage = 32,
        }, &der);
        var pem: [ssl_pem_bytes_max]u8 = undefined;
        const root_pem = try ssl_cert.encode_pem(root, &pem);
        var writer: std.Io.Writer = .fixed(&self.info);
        try writer.print("d6:lengthi{d}e4:name{d}:{s}12:piece lengthi4e6:pieces20:", .{
            ssl_test_payload.len, ssl_test_name.len, ssl_test_name,
        });
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(ssl_test_payload, &hash, .{});
        try writer.writeAll(&hash);
        try writer.print("8:ssl-cert{d}:{s}e", .{ root_pem.len, root_pem });
        try self.finish(writer.buffered());
    }

    fn finish(self: *SslTorrent, info: []const u8) !void {
        const torrent_module = @import("../torrent/metainfo.zig");
        const torrent = try torrent_module.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
        const envelope = try @import("torrent_envelope.zig").encode(torrent, .{}, &self.envelope);
        self.envelope_len = envelope.len;
        self.info_hash = torrent.info_hash;
        var writer: std.Io.Writer = .fixed(&self.metainfo);
        try writer.print("d4:info{s}e", .{info});
        self.metainfo_len = writer.end;
        self.uri_len = (try std.fmt.bufPrint(&self.uri, "magnet:?xt=urn:btih:{s}", .{
            std.fmt.bytesToHex(torrent.info_hash, .lower),
        })).len;
    }
};

fn free_tcp_port(io: std.Io) !u16 {
    var server = try @import("../net/tcp_listener.zig").listen(io, .{
        .address = .{ .ip4 = .loopback(0) },
        .kernel_backlog = 1,
    });
    defer server.deinit(io);
    return server.socket.address.getPort();
}

fn ssl_engine(io: std.Io) !*Engine {
    return ssl_engine_at(io, .{ .ip4 = .loopback(0) });
}

fn ssl_engine_at(io: std.Io, address: std.Io.net.IpAddress) !*Engine {
    const engine = try open_engine();
    errdefer close_engine(engine);
    var state: [64]u8 = undefined;
    try engine.load_state(try std.fmt.bufPrint(&state, "d10:ssl_listeni{d}ee", .{
        try free_tcp_port(io),
    }));
    _ = try engine.listen_tcp(address);
    return engine;
}

fn wait_ssl_complete(engine: *Engine, handle: u32) !void {
    for (0..10000) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .complete) return;
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

test "engine network: SSL torrent transfers between two engines through mutual TLS" {
    try test_ssl_transfer(.{ .ip4 = .loopback(0) });
}

test "engine network: a listener bound to one interface address accepts SSL peers" {
    const interface = @import("testing/interface_address.zig");
    try test_ssl_transfer(try interface.first_ip4(testing_io));
}

fn test_ssl_transfer(seeder_address: std.Io.net.IpAddress) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = ssl_test_payload });
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_len = try temporary.dir.realPath(io, &root);
    var source_path: [engine_module.path_bytes_max]u8 = undefined;
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const torrent = try std.testing.allocator.create(SslTorrent);
    defer std.testing.allocator.destroy(torrent);
    torrent.* = .{};
    try torrent.init();
    var seeder_peer: SslPeer = .{};
    try seeder_peer.init(2);
    var leecher_peer: SslPeer = .{};
    try leecher_peer.init(3);
    const seeder = try ssl_engine_at(io, seeder_address);
    defer close_engine(seeder);
    const leecher = try ssl_engine(io);
    defer close_engine(leecher);
    const seed_handle = try seeder.start_seed(.{
        .torrent = torrent.metainfo[0..torrent.metainfo_len],
        .source_path = try std.fmt.bufPrint(&source_path, "{s}/source", .{root[0..root_len]}),
        .announce_trackers = false,
    });
    try seeder.set_ssl_certificate(
        seed_handle,
        seeder_peer.cert[0..seeder_peer.cert_len],
        seeder_peer.key[0..seeder_peer.key_len],
    );
    const seed_ssl = (try seeder.ssl_snapshot()).address.?;
    const handle = try leecher.start(.{
        .magnet = torrent.uri[0..torrent.uri_len],
        .torrent = torrent.envelope[0..torrent.envelope_len],
        .output_path = try std.fmt.bufPrint(&output_path, "{s}/output", .{root[0..root_len]}),
        .keep_discovering = true,
        .timeout_ms = 20000,
    });
    try leecher.set_ssl_certificate(
        handle,
        leecher_peer.cert[0..leecher_peer.cert_len],
        leecher_peer.key[0..leecher_peer.key_len],
    );
    _ = try leecher.connect_peer(handle, seed_ssl);
    try wait_ssl_complete(leecher, handle);
    var output: [ssl_test_payload.len]u8 = undefined;
    try std.testing.expectEqualStrings(ssl_test_payload, try leecher.read(handle, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = output.len,
    }, &output));
    try std.testing.expect((try leecher.ssl_snapshot()).relays.started >= 1);
    try std.testing.expect((try seeder.ssl_snapshot()).accepted >= 1);
}

fn set_peer_certificate(engine: *Engine, handle: u32, seed: u8) !void {
    const peer = try std.testing.allocator.create(SslPeer);
    defer std.testing.allocator.destroy(peer);
    @import("../io/in_place.zig").assign_defaults(SslPeer, peer);
    try peer.init(seed);
    try engine.set_ssl_certificate(handle, peer.cert[0..peer.cert_len], peer.key[0..peer.key_len]);
}

fn expect_plaintext_refused(
    io: std.Io,
    engine: *Engine,
    address: std.Io.net.IpAddress,
    info_hash: [20]u8,
) !void {
    const echo = @import("testing/relay_echo.zig");
    const before = (try engine.listen_tcp_snapshot()).rejected;
    const stream = try @import("../net/tcp_deadline.zig").connect(io, address, .{
        .duration = .{ .clock = .awake, .raw = .fromMilliseconds(5000) },
    });
    defer stream.close(io);
    var bytes: [68]u8 = undefined;
    try echo.write_all(io, stream, try @import("../peer/handshake.zig").encode_handshake(.{
        .info_hash = info_hash,
        .peer_id = @splat(9),
    }, &bytes));
    const received = echo.read_some(io, stream, &bytes) catch 0;
    try std.testing.expectEqual(@as(usize, 0), received);
    try std.testing.expect((try engine.listen_tcp_snapshot()).rejected > before);
}

fn wait_relay_failure(engine: *Engine) !void {
    for (0..5000) |_| {
        if ((try engine.ssl_snapshot()).relays.failed != 0) return;
        try engine.runtime.io().sleep(.fromMilliseconds(2), .awake);
    }
    return error.Timeout;
}

const SslPaths = struct {
    source: [engine_module.path_bytes_max]u8 = undefined,
    output: [engine_module.path_bytes_max]u8 = undefined,
};

fn start_ssl_pair(
    seeder: *Engine,
    leecher: *Engine,
    torrent: *const SslTorrent,
    root: []const u8,
) ![2]u32 {
    const paths = try std.testing.allocator.create(SslPaths);
    defer std.testing.allocator.destroy(paths);
    const seed_handle = try seeder.start_seed(.{
        .torrent = torrent.metainfo[0..torrent.metainfo_len],
        .source_path = try std.fmt.bufPrint(&paths.source, "{s}/source", .{root}),
        .announce_trackers = false,
    });
    try set_peer_certificate(seeder, seed_handle, 2);
    const handle = try leecher.start(.{
        .magnet = torrent.uri[0..torrent.uri_len],
        .torrent = torrent.envelope[0..torrent.envelope_len],
        .output_path = try std.fmt.bufPrint(&paths.output, "{s}/output", .{root}),
        .keep_discovering = true,
        .timeout_ms = 20000,
    });
    return .{ seed_handle, handle };
}

test "engine network: SSL torrent dials every peer through TLS and refuses plaintext" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "source", .data = ssl_test_payload });
    var root: [engine_module.path_bytes_max]u8 = undefined;
    const root_path = root[0..try temporary.dir.realPath(io, &root)];
    const torrent = try std.testing.allocator.create(SslTorrent);
    defer std.testing.allocator.destroy(torrent);
    @import("../io/in_place.zig").assign_defaults(SslTorrent, torrent);
    try torrent.init();
    const seeder = try ssl_engine(io);
    defer close_engine(seeder);
    const leecher = try ssl_engine(io);
    defer close_engine(leecher);
    const handles = try start_ssl_pair(seeder, leecher, torrent, root_path);
    const seed_ssl: std.Io.net.IpAddress = .{
        .ip4 = .loopback((try seeder.ssl_snapshot()).address.?.getPort()),
    };
    const seed_plain = (try seeder.listen_tcp_snapshot()).address.?;
    try expect_plaintext_refused(io, seeder, seed_plain, torrent.info_hash);
    try std.testing.expectError(
        error.SslCertificateRequired,
        leecher.connect_peer(handles[1], seed_ssl),
    );
    try set_peer_certificate(leecher, handles[1], 3);
    _ = try leecher.connect_peer(handles[1], seed_plain);
    try wait_relay_failure(leecher);
    try std.testing.expect((try leecher.snapshot(handles[1])).state != .complete);
    _ = try leecher.connect_peer(handles[1], seed_ssl);
    try wait_ssl_complete(leecher, handles[1]);
    var output: [ssl_test_payload.len]u8 = undefined;
    try std.testing.expectEqualStrings(ssl_test_payload, try leecher.read(handles[1], .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = output.len,
    }, &output));
    try std.testing.expect((try leecher.ssl_snapshot()).relays.started >= 2);
    try std.testing.expect((try seeder.ssl_snapshot()).accepted >= 1);
    try expect_plaintext_refused(io, seeder, seed_plain, torrent.info_hash);
}

test "engine uTP listener: startup region admits more than four concurrent inbound peers" {
    const utp_stream = @import("../net/utp/stream.zig");
    const utp_ingress = @import("utp_ingress.zig");
    const engine = try open_engine();
    defer close_engine(engine);
    const io = engine.runtime.io();
    _ = try engine.listen_tcp(.{ .ip4 = .loopback(0) });
    const listening = try engine.listen_utp_snapshot();
    const bridges = utp_ingress.engine_bridges(
        @as(u32, engine.seed_connections_max) + engine.download_peers_max,
    );
    const capacity = utp_ingress.engine_capacity(bridges);
    try std.testing.expectEqual(capacity.endpoints, listening.endpoints_capacity);
    try std.testing.expectEqual(bridges, listening.bridges_capacity);
    try std.testing.expect(listening.bridges_capacity > 16);
    const clients_len = 6;
    const workspaces = try std.testing.allocator.alloc(utp_stream.Workspace, clients_len);
    defer std.testing.allocator.free(workspaces);
    var clients: [clients_len]utp_stream.Stream = undefined;
    var opened: usize = 0;
    defer for (clients[0..opened]) |*client| client.deinit();
    for (&clients, workspaces) |*client, *workspace| {
        client.* = try utp_stream.Stream.connect(io, .{
            .address = listening.address orelse return error.TestUnexpectedResult,
            .timeout_ms = 5000,
        }, workspace);
        opened += 1;
    }
    for (0..500) |_| {
        if ((try engine.listen_utp_snapshot()).accepted >= clients_len) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    const status = try engine.listen_utp_snapshot();
    try std.testing.expectEqual(@as(u64, clients_len), status.accepted);
    try std.testing.expectEqual(@as(u64, 0), status.dropped);
}

const RelayFixture = struct {
    server: @import("../net/proxy/udp_fixture.zig").Server,
    peer: @import("../net/utp/multiplexer.zig").Multiplexer,
    state: [192]u8,
    magnet: [160]u8,
};

fn relay_now_us(io: std.Io) u64 {
    return @intCast(@divTrunc(std.Io.Clock.awake.now(io).nanoseconds, 1000));
}

fn relay_state(fixture: *RelayFixture) ![]const u8 {
    return std.fmt.bufPrint(
        &fixture.state,
        "d14:proxy_hostname9:127.0.0.110:proxy_porti{d}e10:proxy_typei2e" ++
            "22:zt_proxy_udp_associatei1ee",
        .{fixture.server.address().getPort()},
    );
}

fn open_relay_fixture(engine: *Engine, refuse_udp: bool) !*RelayFixture {
    const io = engine.runtime.io();
    const fixture = try std.testing.allocator.create(RelayFixture);
    errdefer std.testing.allocator.destroy(fixture);
    fixture.server = try .init(io, .{ .refuse_udp = refuse_udp });
    errdefer fixture.server.deinit(io);
    try fixture.server.start(io);
    @import("../io/in_place.zig").assign_defaults(@TypeOf(fixture.peer), &fixture.peer);
    try fixture.peer.start(io, .{ .address = .{ .ip4 = .loopback(0) } });
    return fixture;
}

fn close_relay_fixture(engine: *Engine, fixture: *RelayFixture) void {
    const io = engine.runtime.io();
    fixture.peer.stop(io) catch {};
    fixture.server.deinit(io);
    std.testing.allocator.destroy(fixture);
}

test "engine network: SOCKS5 UDP associate carries magnet uTP dials through the relay" {
    const engine = try open_engine();
    defer close_engine(engine);
    const fixture = try open_relay_fixture(engine, false);
    defer close_relay_fixture(engine, fixture);
    const io = engine.runtime.io();
    try engine.load_state(try relay_state(fixture));
    try std.testing.expect(engine.network.exposure().relayed_utp);
    const port = (try fixture.peer.address(io)).getPort();
    const magnet = try std.fmt.bufPrint(&fixture.magnet, "{s}&x.pe=127.0.0.1:{d}", .{
        zero_magnet,
        port,
    });
    const handle = try engine.start(.{
        .magnet = magnet,
        .output_path = "unused-proxy-relayed-utp-output",
        .transport = .utp,
    });
    const slot = &engine.slots[0];
    const shared = engine.utp_relay.shared(io) orelse return error.TestUnexpectedResult;
    try std.testing.expect(slot.options.utp_relay.? == shared);
    _ = try fixture.peer.accept(io, relay_now_us(io) + 5_000_000);
    const relayed = fixture.server.relay_address(0) orelse return error.TestUnexpectedResult;
    for (0..5000) |_| {
        if (fixture.server.counters.outbound.load(.acquire) >= 1) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    } else return error.Timeout;
    const snapshot = try engine.utp_relay_snapshot();
    try std.testing.expect(snapshot.running and snapshot.opened == 1);
    try std.testing.expect(relayed.getPort() != port);
    try engine.remove(handle);
}

fn required_relay_state(fixture: *RelayFixture) ![]const u8 {
    return std.fmt.bufPrint(
        &fixture.state,
        "d14:proxy_hostname9:127.0.0.110:proxy_porti{d}e10:proxy_typei2e" ++
            "16:zt_proxy_requirei1e22:zt_proxy_udp_associatei1ee",
        .{fixture.server.address().getPort()},
    );
}

test "engine network: a required SOCKS5 proxy admits uTP and auto through the associate" {
    const engine = try open_engine();
    defer close_engine(engine);
    const fixture = try open_relay_fixture(engine, false);
    defer close_relay_fixture(engine, fixture);
    const io = engine.runtime.io();
    try engine.load_state(try required_relay_state(fixture));
    try std.testing.expect(engine.network.exposure().relayed_utp);
    const utp = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-required-relay-utp-output",
        .transport = .utp,
    });
    const shared = engine.utp_relay.shared(io) orelse return error.TestUnexpectedResult;
    try std.testing.expect(engine.slots[0].options.utp_relay.? == shared);
    try engine.remove(utp);
    const auto = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-required-relay-auto-output",
        .transport_fallback = true,
    });
    const slot = &engine.slots[0];
    try std.testing.expect(slot.options.utp_relay.? == shared);
    try std.testing.expect(slot.options.transport == .tcp and slot.options.transport_fallback);
    try std.testing.expect(slot.options.proxy != null);
    try engine.remove(auto);
}

test "engine network: auto transport uses only the enabled transports" {
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state("d19:enable_outgoing_tcpi0ee");
    const utp_only = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-auto-utp-only-output",
        .transport_fallback = true,
    });
    const first = &engine.slots[0];
    try std.testing.expect(first.options.transport == .utp and !first.options.transport_fallback);
    try engine.remove(utp_only);
    try engine.load_state("d19:enable_outgoing_tcpi1e19:enable_outgoing_utpi0ee");
    const tcp_only = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-auto-tcp-only-output",
        .transport_fallback = true,
    });
    const second = &engine.slots[0];
    try std.testing.expect(second.options.transport == .tcp and !second.options.transport_fallback);
    try engine.remove(tcp_only);
    try engine.load_state("d19:enable_outgoing_tcpi0e19:enable_outgoing_utpi0ee");
    try std.testing.expectError(error.TransportDisabled, engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-auto-none-output",
        .transport_fallback = true,
    }));
}

test "engine network: a uTP magnet with an unusable explicit peer is rejected at start" {
    const engine = try open_engine();
    defer close_engine(engine);
    try std.testing.expectError(error.ScopedAddressUnsupported, engine.start(.{
        .magnet = zero_magnet ++ "&x.pe=%5Bfe80::1%5D:1",
        .output_path = "unused-scoped-utp-output",
        .transport = .utp,
    }));
    try std.testing.expectError(error.UnsupportedPeerAddress, engine.start(.{
        .magnet = zero_magnet ++ "&x.pe=127.0.0.1:1&x.pe=%5Bff02::1%5D:1",
        .output_path = "unused-multicast-utp-output",
        .transport = .utp,
    }));
    for (engine.slots) |*slot| try std.testing.expect(slot.state == .empty);
    const tcp = try engine.start(.{
        .magnet = zero_magnet ++ "&x.pe=%5Bff02::1%5D:1",
        .output_path = "unused-multicast-tcp-output",
    });
    try engine.remove(tcp);
}

test "engine network: a refused SOCKS5 UDP association keeps Engine uTP fail closed" {
    const engine = try open_engine();
    defer close_engine(engine);
    const fixture = try open_relay_fixture(engine, true);
    defer close_relay_fixture(engine, fixture);
    const io = engine.runtime.io();
    try engine.load_state(try required_relay_state(fixture));
    const port = (try fixture.peer.address(io)).getPort();
    const magnet = try std.fmt.bufPrint(&fixture.magnet, "{s}&x.pe=127.0.0.1:{d}", .{
        zero_magnet,
        port,
    });
    const utp = try engine.start(.{
        .magnet = magnet,
        .output_path = "unused-proxy-refused-utp-output",
        .transport = .utp,
    });
    const shared = engine.utp_relay.shared(io) orelse return error.TestUnexpectedResult;
    try std.testing.expect(engine.slots[0].options.utp_relay.? == shared);
    const refused = try engine.utp_relay_snapshot();
    try std.testing.expect(!refused.running and refused.failed >= 1);
    try std.testing.expectEqual(error.ProxyUdpAssociateFailed, refused.last_failure.?);
    try std.testing.expectError(
        error.Timeout,
        fixture.peer.accept(io, relay_now_us(io) + 300_000),
    );
    try engine.remove(utp);
    const auto = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-proxy-refused-auto-output",
        .transport_fallback = true,
    });
    const slot = &engine.slots[0];
    try std.testing.expect(slot.options.transport == .tcp and slot.options.transport_fallback);
    try std.testing.expect(slot.options.proxy != null);
    try engine.remove(auto);
}

test "engine network: SSL metadata from a magnet switches the swarm and admission to TLS" {
    const io = testing_io;
    const torrent = try std.testing.allocator.create(SslTorrent);
    defer std.testing.allocator.destroy(torrent);
    torrent.* = .{};
    try torrent.init();
    const engine = try ssl_engine(io);
    defer close_engine(engine);
    const handle = try engine.start(.{
        .magnet = torrent.uri[0..torrent.uri_len],
        .output_path = "unused-ssl-magnet-output",
        .transport = .utp,
        .transport_fallback = true,
    });
    const slot = &engine.slots[0];
    try std.testing.expect(slot.options.ssl_service == &engine.ssl);
    try std.testing.expect(slot.ssl_route == null);
    const info = torrent.metainfo[7 .. torrent.metainfo_len - 1];
    const parsed = try @import("../torrent/metainfo.zig").parse_info(info, .{
        .nodes = &torrent.nodes,
        .files = &torrent.files,
        .path_components = &torrent.paths,
    });
    const upgraded = try @import("magnet.zig").ssl_upgrade(io, parsed, slot.options);
    try std.testing.expectEqual(torrent.info_hash, upgraded.ssl_route.?.info_hash);
    try std.testing.expect(upgraded.transport == .tcp and !upgraded.transport_fallback);
    try std.testing.expect(upgraded.holepunch == null and upgraded.utp_relay == null);
    const required = engine.ssl.required_hash(io, torrent.info_hash).?;
    try std.testing.expectEqual(torrent.info_hash, required);
    const listener = (try engine.listen_tcp_snapshot()).address.?;
    try expect_plaintext_refused(io, engine, listener, torrent.info_hash);
    slot.live.publish_metadata(parsed);
    try set_peer_certificate(engine, handle, 4);
    try std.testing.expectEqual(torrent.info_hash, slot.ssl_route.?.info_hash);
    try engine.remove(handle);
    try std.testing.expect(engine.ssl.required_hash(io, torrent.info_hash) == null);
}

test "engine network: SSL relay capacity follows the Engine peer capacity at startup" {
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{ .transfers_limit = 4, .seed_connections_max = 8 });
    defer engine.deinit();
    const ssl_torrents = @import("ssl_torrents.zig");
    const expected = ssl_torrents.relay_capacity_for(4 * (8 + 8));
    try std.testing.expectEqual(expected, engine.ssl.relay_capacity());
    try std.testing.expect(engine.ssl.relay_capacity() > ssl_torrents.relays_max);
}

const CheckSeedTorrent = struct {
    data: [40_000]u8 = undefined,
    bytes: [512]u8 = undefined,
    length: usize = 0,
    info_hash: [20]u8 = undefined,

    fn init(self: *CheckSeedTorrent, tracker: []const u8) ![]const u8 {
        for (&self.data, 0..) |*byte, index| byte.* = @intCast(index % 251);
        var info: [256]u8 = undefined;
        var head = try std.fmt.bufPrint(&info, "d6:lengthi{d}e4:name5:relay" ++
            "12:piece lengthi{d}e6:pieces{d}:", .{ self.data.len, 16_384, 3 * 20 });
        var cursor = head.len;
        for (0..3) |index| {
            const end = @min(self.data.len, (index + 1) * 16_384);
            const piece = self.data[index * 16_384 .. end];
            std.crypto.hash.Sha1.hash(piece, info[cursor..][0..20], .{});
            cursor += 20;
        }
        info[cursor] = 'e';
        cursor += 1;
        head = info[0..cursor];
        std.crypto.hash.Sha1.hash(head, &self.info_hash, .{});
        const prefix = try std.fmt.bufPrint(&self.bytes, "d8:announce{d}:{s}4:info", .{
            tracker.len,
            tracker,
        });
        @memcpy(self.bytes[prefix.len..][0..head.len], head);
        self.bytes[prefix.len + head.len] = 'e';
        self.length = prefix.len + head.len + 1;
        return self.bytes[0..self.length];
    }
};

fn wait_checked_seed(engine: *Engine, handle: u32) !engine_module.TorrentStatus {
    for (0..1500) |_| {
        const status = try engine.torrent_status(handle);
        if (status.state != .checking_files and status.pieces_verified != 0) return status;
        try engine.runtime.io().sleep(.fromMilliseconds(10), .awake);
    }
    return error.Timeout;
}

test "engine check: full seed check maps corrupted pieces read-only and keeps a pause" {
    const engine = try open_engine();
    defer close_engine(engine);
    const io = engine.runtime.io();
    const torrent = try std.testing.allocator.create(CheckSeedTorrent);
    defer std.testing.allocator.destroy(torrent);
    const bytes = try torrent.init("udp://127.0.0.1:1");
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var damaged = torrent.data;
    damaged[20_000] ^= 0xff;
    const source = try temporary.dir.createFile(io, "relay", .{});
    try source.writePositionalAll(io, &damaged, 0);
    source.close(io);
    var parent: [4096]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    const source_path = try std.fmt.bufPrint(&path, "{s}/relay", .{parent[0..parent_len]});
    const handle = try engine.start_seed(.{
        .torrent = bytes,
        .source_path = source_path,
        .announce_trackers = false,
        .check_full = true,
    });
    const partial = try wait_checked_seed(engine, handle);
    try std.testing.expectEqual(@as(u32, 2), partial.pieces_verified);
    try std.testing.expect(!partial.finished);
    try std.testing.expectEqualStrings("", partial.error_name);
    try std.testing.expect(!try engine.have_piece(handle, 1));
    const rewritten = try temporary.dir.openFile(io, "relay", .{ .mode = .read_write });
    var check: [1]u8 = undefined;
    _ = try rewritten.readPositionalAll(io, &check, 20_000);
    try std.testing.expectEqual(damaged[20_000], check[0]);
    try rewritten.writePositionalAll(io, &torrent.data, 0);
    rewritten.close(io);
    try std.testing.expectEqual(engine_module.State.paused, (try engine.snapshot(handle)).state);
    _ = try engine.force_recheck(handle, 0);
    for (0..1500) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        if (status.pieces_verified == 3 and status.paused) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    } else return error.Timeout;
    try engine.remove(handle);
}
