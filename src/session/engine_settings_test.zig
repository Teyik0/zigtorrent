const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const engine_module = @import("engine.zig");
const network_settings = @import("network_settings.zig");
const choker = @import("choker.zig");

const Engine = engine_module.Engine;
const zero_magnet = "magnet:?xt=urn:btih:0000000000000000000000000000000000000000";
const loopback: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };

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

fn saved_settings(engine: *Engine) !network_settings.Settings {
    const output = try std.testing.allocator.alloc(u8, network_settings.state_bytes_max);
    defer std.testing.allocator.free(output);
    const saved = try engine.save_state(output);
    return network_settings.decode(saved, &network_settings.Settings{});
}

test "engine settings: global rate limit keys drive the session rate controller live" {
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state("d8:settingsd19:download_rate_limiti64000e" ++
        "17:upload_rate_limiti32000eee");
    const limits = try engine.rate_limits(0);
    try std.testing.expectEqual(@as(i32, 64000), limits.download_limit_bytes_s);
    try std.testing.expectEqual(@as(i32, 32000), limits.upload_limit_bytes_s);
    _ = try engine.set_rate_limits(0, .{ .download_limit_bytes_s = 1000 });
    const saved = try saved_settings(engine);
    try std.testing.expectEqual(@as(i32, 1000), saved.rates.download_rate_limit);
    try std.testing.expectEqual(@as(i32, 0), saved.rates.upload_rate_limit);
    try engine.load_state("d8:settingsd19:download_rate_limiti0eee");
    const cleared = try engine.rate_limits(0);
    try std.testing.expectEqual(@as(i32, -1), cleared.download_limit_bytes_s);
}

test "engine settings: transport and LSD switches refuse listeners and transfers" {
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state("d8:settingsd19:enable_incoming_tcpi0e19:enable_incoming_utpi0e" ++
        "10:enable_lsdi0e19:enable_outgoing_utpi0eee");
    try std.testing.expectError(error.TransportDisabled, engine.listen_tcp(loopback));
    try engine.load_state("d8:settingsd19:enable_incoming_utpi1eee");
    const utp_only = try engine.listen_tcp(loopback);
    try std.testing.expect(utp_only.address != null);
    try std.testing.expect(engine.listener_utp_only);
    try std.testing.expectEqual(utp_only.address.?.getPort(), (try engine.listen_utp_snapshot()).address.?.getPort());
    try engine.listen_tcp_stop();
    try std.testing.expectError(error.TransportDisabled, engine.lsd_start(.{}));
    try std.testing.expectError(error.TransportDisabled, engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-utp-output",
        .transport = .utp,
    }));
    try engine.load_state("d8:settingsd19:enable_incoming_tcpi1eee");
    const status = try engine.listen_tcp(loopback);
    try std.testing.expect(status.address != null);
    try engine.load_state("d8:settingsd19:enable_incoming_tcpi0eee");
    const stopped = try engine.listen_tcp_snapshot();
    try std.testing.expect(stopped.address == null);
}

test "engine settings: choking request queue and connection keys reach new torrents" {
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state("d8:settingsd17:choking_algorithmi2e17:connections_limiti2e" ++
        "21:max_out_request_queuei16e28:num_optimistic_unchoke_slotsi1e" ++
        "20:peer_connect_timeouti9e18:request_queue_timei5e19:send_redundant_havei0e" ++
        "16:unchoke_intervali4e19:unchoke_slots_limiti3eee");
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-swarm-output",
    });
    defer engine.remove(handle) catch {};
    const tuning = engine.slots[0].options.swarm_tuning;
    try std.testing.expectEqual(choker.Algorithm.rate_based, tuning.choking.algorithm);
    try std.testing.expectEqual(@as(?u16, 3), tuning.choking.unchoke_slots_limit);
    try std.testing.expectEqual(@as(u16, 1), tuning.choking.optimistic_slots);
    try std.testing.expectEqual(@as(u32, 4000), tuning.choking.unchoke_interval_ms);
    try std.testing.expectEqual(@as(u32, 5000), tuning.request_queue_time_ms);
    try std.testing.expectEqual(@as(u32, 16), tuning.max_out_request_queue);
    try std.testing.expect(!tuning.send_redundant_have);
    try std.testing.expectEqual(@as(u8, 2), tuning.peers_max);
    try std.testing.expectEqual(@as(u32, 9000), engine.slots[0].options.peer_timeout_ms);
    const saved = try saved_settings(engine);
    try std.testing.expectEqual(@as(u32, 9), saved.swarm.peer_connect_timeout_s);
    try std.testing.expectEqual(@as(i32, 3), saved.swarm.unchoke_slots_limit);
}

test "engine settings: explicit per-torrent tuning overrides session swarm keys" {
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state("d8:settingsd20:peer_connect_timeouti9e18:request_queue_timei5eee");
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-override-output",
        .peer_timeout_ms = 1500,
        .swarm = .{ .request_queue_time_ms = 1000 },
    });
    defer engine.remove(handle) catch {};
    try std.testing.expectEqual(@as(u32, 1000), engine.slots[0].options.swarm_tuning
        .request_queue_time_ms);
    try std.testing.expectEqual(@as(u32, 1500), engine.slots[0].options.peer_timeout_ms);
}

test "engine settings: DHT storage keys restart the node with the new server limits" {
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state("d8:settingsd17:dht_item_lifetimei60e13:dht_max_peersi4e" ++
        "30:dht_sample_infohashes_intervali120eee");
    const node = engine.network.dht.node;
    try std.testing.expectEqual(@as(u64, 60_000), node.item_lifetime_ms());
    try std.testing.expectEqual(@as(u8, 4), node.peers_per_hash_limit());
    try std.testing.expectEqual(@as(u32, 120), node.sample_interval_s);
    const saved = try saved_settings(engine);
    try std.testing.expectEqualDeep(node, saved.dht.node);
}

test "engine settings: share_mode_target sets the ratio of share-mode torrents" {
    const engine = try open_engine();
    defer close_engine(engine);
    try std.testing.expectEqual(
        @import("share_mode.zig").ratio_target_default,
        network_settings.swarm_settings.share_mode_target_default,
    );
    try engine.load_state("d8:settingsd17:share_mode_targeti7eee");
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-share-output",
        .swarm = .{ .share_mode = .{} },
    });
    defer engine.remove(handle) catch {};
    const mode = engine.slots[0].options.swarm_tuning.share_mode.?;
    try std.testing.expectEqual(@as(u32, 7), mode.ratio_target);
}

test "engine settings: lease durations and gateway shape the port mapping request" {
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state("d8:settingsd13:enable_natpmpi1e14:natpmp_gateway9:127.0.0.1" ++
        "21:natpmp_lease_durationi900e19:upnp_lease_durationi1800eee");
    _ = try engine.listen_tcp(loopback);
    const desired = engine.port_mapping_auto orelse return error.TestExpectedPortMapping;
    try std.testing.expectEqual(@as(u32, 900), desired.lifetime_seconds);
    try std.testing.expectEqual(@as(u32, 1800), desired.upnp_lifetime_seconds);
    const gateway: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    try std.testing.expect(desired.gateway.?.eql(&gateway));
}

test "engine settings: session swarm changes reach running torrents through a live subscription" {
    const engine = try open_engine();
    defer close_engine(engine);
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-live-output",
        .swarm = .{ .request_queue_time_ms = 1000 },
    });
    defer engine.remove(handle) catch {};
    var subscription = engine.slots[0].options.swarm_tuning.settings_live.?;
    try std.testing.expect(subscription.fields.choking);
    try std.testing.expect(!subscription.fields.request_queue_time);
    try std.testing.expect(subscription.poll(testing_io) == null);
    try engine.load_state("d8:settingsd21:max_out_request_queuei12e" ++
        "19:unchoke_slots_limiti3eee");
    const values = subscription.poll(testing_io) orelse return error.TestExpectedLiveValues;
    try std.testing.expectEqual(@as(?u16, 3), values.choking.unchoke_slots_limit);
    try std.testing.expectEqual(@as(u32, 12), values.max_out_request_queue);
}

test "engine settings: uTP tracker webseed and upload queue keys apply to the session" {
    const engine = try open_engine();
    defer close_engine(engine);
    try engine.load_state("d8:settingsd28:max_allowed_in_request_queuei40e" ++
        "31:tracker_maximum_response_lengthi4096e15:urlseed_timeouti9e" ++
        "10:user_agent8:Agent/1.15:utp_num_resendsi3e16:utp_target_delayi75eee");
    const io = testing_io;
    try std.testing.expectEqual(@as(u32, 1), engine.utp_tuning.generation.load(.acquire));
    const tuning = engine.utp_tuning.read(io);
    try std.testing.expectEqual(@as(u8, 3), tuning.num_resends);
    try std.testing.expectEqual(@as(u32, 75_000), tuning.congestion.target_delay_us);
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-tuning-output",
    });
    defer engine.remove(handle) catch {};
    const slot = &engine.slots[0];
    try std.testing.expectEqual(@as(u32, 40), slot.options.swarm_tuning.upload_requests_max);
    try std.testing.expectEqual(&engine.utp_tuning, slot.options.utp_tuning.?);
    try std.testing.expect(!slot.webseeds_ready);
    try std.testing.expectEqual(@as(u32, 9000), engine.slot_webseeds(slot).timeout_ms);
    const limits = slot.tracker_policy.network.limits;
    try std.testing.expectEqualStrings("Agent/1.", limits.agent());
    try std.testing.expectEqual(@as(u32, 4096), limits.response_bytes_max);
    const saved = try saved_settings(engine);
    try std.testing.expectEqual(@as(u32, 3), saved.utp.utp_num_resends);
    try std.testing.expectEqualStrings("Agent/1.", saved.tracker.http.agent());
    try std.testing.expectError(
        error.InvalidSessionState,
        engine.load_state("d8:settingsd15:utp_syn_resendsi0eee"),
    );
}

fn load_policy(engine: *Engine, settings: *const network_settings.Settings) !void {
    const output = try std.testing.allocator.alloc(u8, network_settings.settings_bytes_max);
    defer std.testing.allocator.free(output);
    try engine.load_state(try network_settings.encode(settings, output));
}

fn policy_settings() !network_settings.Settings {
    var settings: network_settings.Settings = .{};
    settings.connections = .{
        .handshake_timeout_s = 7,
        .peer_timeout_s = 40,
        .request_timeout_s = 25,
        .piece_timeout_s = 15,
        .inactivity_timeout_s = 300,
        .max_peerlist_size = 60,
    };
    settings.sockets.peer_dscp = 0x2e;
    settings.sockets.send_socket_buffer_size = 65536;
    settings.tracker_client = .{
        .tracker_completion_timeout_s = 20,
        .tracker_receive_timeout_s = 5,
        .tracker_backoff_pct = 500,
        .udp_tracker_token_expiry_s = 90,
        .announce_port = 7003,
    };
    try settings.identity.set_fingerprint("-AG2000-");
    try settings.identity.set_client_version("Agent/2.0");
    settings.peer.max_web_seed_connections = 0;
    settings.peer.ban_web_seeds = false;
    return settings;
}

test "engine settings: peer, socket, tracker client and identity keys reach new torrents" {
    const engine = try open_engine();
    defer close_engine(engine);
    const settings = try policy_settings();
    try load_policy(engine, &settings);
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-policy-output",
    });
    defer engine.remove(handle) catch {};
    const slot = &engine.slots[0];
    const tuning = slot.options.swarm_tuning;
    try std.testing.expectEqual(@as(u32, 7000), tuning.timeouts.handshake_ms);
    try std.testing.expectEqual(@as(u32, 15000), tuning.timeouts.piece_ms);
    try std.testing.expectEqual(@as(u32, 300_000), tuning.timeouts.inactivity_ms);
    try std.testing.expectEqual(@as(u8, 60), tuning.peer_list_max);
    try std.testing.expectEqual(@as(u8, 0x2e), tuning.socket.dscp);
    try std.testing.expectEqual(@as(u32, 65536), tuning.socket.send_buffer_bytes);
    try std.testing.expectEqualStrings("Agent/2.0", tuning.client_version.text());
    try std.testing.expectEqualStrings("-AG2000-", slot.options.peer_fingerprint.text());
    const tracker = slot.options.tracker_tuning;
    try std.testing.expectEqual(@as(u32, 20_000), tracker.completion_timeout_ms);
    try std.testing.expectEqual(@as(u16, 7003), tracker.announce_port);
    try std.testing.expectEqual(@as(u32, 500), tracker.backoff_pct);
    try std.testing.expectEqual(@as(u32, 90_000), tracker.udp_timing.token_expiry_ms);
    try std.testing.expectEqual(@as(u32, 5000), tracker.udp_timing.retry_base_ms);
    const sources = engine.slot_webseeds(slot);
    try std.testing.expectEqual(@as(u32, 0), sources.connections_max);
    try std.testing.expect(!sources.catalog.ban_corrupt);
    const saved = try saved_settings(engine);
    try std.testing.expectEqualStrings("-AG2000-", saved.identity.fingerprint_text());
    try std.testing.expectEqual(@as(u32, 40), saved.connections.peer_timeout_s);
}

test "engine settings: explicit per-torrent peer budgets keep the session timeouts away" {
    const engine = try open_engine();
    defer close_engine(engine);
    const settings = try policy_settings();
    try load_policy(engine, &settings);
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-budget-output",
        .peer_timeout_ms = 900,
        .source_timeout_ms = 800,
    });
    defer engine.remove(handle) catch {};
    const slot = &engine.slots[0];
    try std.testing.expectEqual(@as(u32, 0), slot.options.swarm_tuning.timeouts.handshake_ms);
    try std.testing.expectEqual(@as(u32, 0), slot.options.tracker_tuning.completion_timeout_ms);
    try std.testing.expectEqual(@as(u32, 900), slot.options.peer_timeout_ms);
    try std.testing.expectEqual(@as(u8, 60), slot.options.swarm_tuning.peer_list_max);
}

test "engine settings: peer timeouts publish live and DHT policy keys reach the node" {
    const engine = try open_engine();
    defer close_engine(engine);
    const handle = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-timeouts-output",
    });
    defer engine.remove(handle) catch {};
    var subscription = engine.slots[0].options.swarm_tuning.settings_live.?;
    try std.testing.expect(subscription.fields.timeouts);
    var settings = try policy_settings();
    settings.dht.node.max_fail_count = 9;
    settings.dht.node.search_branching = 6;
    settings.dht.node.restrict_routing_ips = false;
    try load_policy(engine, &settings);
    const values = subscription.poll(testing_io) orelse return error.TestExpectedLiveValues;
    try std.testing.expectEqual(@as(u32, 40_000), values.timeouts.peer_ms);
    try std.testing.expectEqual(@as(u32, 25_000), values.timeouts.request_ms);
    try std.testing.expectEqual(@as(u32, 7000), engine.incoming_tcp.handshake_timeout_ms);
    try std.testing.expectEqual(@as(u8, 0x2e), engine.incoming_tcp.socket.dscp);
    const node = engine.network.dht.node;
    try std.testing.expectEqual(@as(u8, 9), node.routing_policy().fail_count_max);
    try std.testing.expect(!node.routing_policy().restrict_ips);
    try std.testing.expectEqual(@as(u8, 6), node.search_branching);
}

test "engine settings: SSRF switches and announce floor reach trackers and web seed catalogs" {
    const engine = try open_engine();
    defer close_engine(engine);
    const strict = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-ssrf-strict",
    });
    try std.testing.expect(engine.slots[0].options.announce.limits.ssrf_mitigation);
    try std.testing.expect(!engine.slot_webseeds(&engine.slots[0]).catalog.local_network_allowed);
    try std.testing.expect(!engine.slots[0].options.allow_local_web_seeds);
    try engine.remove(strict);
    try engine.load_state("d8:settingsd21:allow_local_web_seedsi1e" ++
        "21:min_announce_intervali600e15:ssrf_mitigationi0eee");
    const relaxed = try engine.start(.{
        .magnet = zero_magnet,
        .output_path = "unused-settings-ssrf-relaxed",
    });
    defer engine.remove(relaxed) catch {};
    const slot = &engine.slots[0];
    try std.testing.expect(!slot.options.announce.limits.ssrf_mitigation);
    try std.testing.expect(!slot.tracker_policy.network.limits.ssrf_mitigation);
    try std.testing.expect(engine.slot_webseeds(slot).catalog.local_network_allowed);
    try std.testing.expect(slot.options.allow_local_web_seeds);
    try std.testing.expectEqual(@as(u32, 600), slot.tracker_tuning.announce_interval_s_min);
    if (@hasField(@TypeOf(slot.tracker_policy), "announce_interval_s_min"))
        try std.testing.expectEqual(@as(u32, 600), slot.tracker_policy.announce_interval_s_min);
    const saved = try saved_settings(engine);
    try std.testing.expect(!saved.ssrf_mitigation and saved.allow_local_web_seeds);
}
