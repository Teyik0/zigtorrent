const std = @import("std");
const Io = std.Io;
const bencode = @import("bencode.zig");
const network_settings = @import("session/network_settings.zig");

const file_bytes_max = network_settings.settings_bytes_max;

var input_buffer: [file_bytes_max]u8 = undefined;
var output_buffer: [file_bytes_max]u8 = undefined;
var nodes: [network_settings.state_nodes_max]bencode.Node = undefined;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var buffer: [16384]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &buffer);
    const writer = &stdout.interface;
    if (args.len == 4 and std.mem.eql(u8, args[1], "roundtrip")) {
        const bytes = try read_all(init.io, args[2], &input_buffer);
        const settings = try network_settings.decode(bytes, &network_settings.Settings{});
        try write_state(init.io, &settings, args[3], writer);
    } else if (args.len == 3 and std.mem.eql(u8, args[1], "write")) {
        const settings = try custom_settings();
        try write_state(init.io, &settings, args[2], writer);
    } else return error.ExpectedRoundtripInputOutputOrWriteOutput;
    try writer.flush();
}

fn custom_settings() !network_settings.Settings {
    var settings: network_settings.Settings = .{};
    settings.rates = .{ .upload_rate_limit = 7000, .download_rate_limit = 9000 };
    settings.swarm = .{
        .unchoke_slots_limit = -1,
        .num_optimistic_unchoke_slots = 3,
        .unchoke_interval_s = 25,
        .optimistic_unchoke_interval_s = 50,
        .seeding_piece_quota = 9,
        .choking_algorithm = .rate_based,
        .seed_choking_algorithm = .fastest_upload,
        .request_queue_time_s = 6,
        .max_out_request_queue = 48,
        .send_redundant_have = false,
        .connections_limit = 25,
        .peer_connect_timeout_s = 20,
    };
    settings.transports = .{
        .enable_outgoing_utp = false,
        .enable_incoming_tcp = false,
        .enable_lsd = false,
    };
    settings.queue.auto_manage_prefer_seeds = true;
    settings.dht.node.item_lifetime_s = 0;
    settings.dht.node.sample_interval_s = 300;
    settings.dht.node.sample_count_max = 7;
    settings.dht.node.max_peers = 11;
    settings.natpmp_lease_duration_s = 300;
    settings.upnp_lease_duration_s = 7200;
    settings.natpmp_gateway = .{ .ip4 = .{ .bytes = .{ 10, 1, 2, 3 }, .port = 0 } };
    settings.apply_filter_to_dht = false;
    settings.swarm.share_mode_target = 4;
    settings.i2p.tunnel.inbound_length_variance = 1;
    settings.i2p.tunnel.outbound_length_variance = -1;
    settings.utp = .{
        .utp_target_delay_ms = 80,
        .utp_gain_factor = 2000,
        .utp_min_timeout_ms = 300,
        .utp_syn_resends = 4,
        .utp_fin_resends = 3,
        .utp_num_resends = 5,
        .utp_connect_timeout_ms = 2000,
        .utp_loss_multiplier_pct = 60,
        .utp_cwnd_reduce_timer_ms = 250,
    };
    settings.peer.max_allowed_in_request_queue = 300;
    settings.peer.urlseed_timeout_s = 15;
    settings.tracker.http.response_bytes_max = 32768;
    try settings.tracker.http.set_agent("ZigProbe/2");
    try set_policy(&settings);
    return settings;
}

fn set_policy(settings: *network_settings.Settings) !void {
    settings.connections = .{
        .handshake_timeout_s = 6,
        .peer_timeout_s = 50,
        .request_timeout_s = 35,
        .piece_timeout_s = 14,
        .inactivity_timeout_s = 1200,
        .max_peerlist_size = 90,
        .max_pex_peers = 20,
    };
    settings.sockets = .{
        .send_socket_buffer_size = 65536,
        .recv_socket_buffer_size = 98304,
        .send_not_sent_low_watermark = 4096,
        .peer_dscp = 0x0a,
    };
    settings.tracker_client = .{
        .tracker_completion_timeout_s = 18,
        .tracker_receive_timeout_s = 9,
        .tracker_backoff_pct = 400,
        .udp_tracker_token_expiry_s = 45,
        .announce_port = 7002,
        .auto_scrape_min_interval_s = 900,
    };
    try settings.identity.set_fingerprint("-ZP0002-");
    try settings.identity.set_client_version("ZigProbe/3");
    settings.dht.node.max_fail_count = 15;
    settings.dht.node.search_branching = 4;
    settings.dht.node.restrict_routing_ips = false;
    settings.dht.node.enforce_node_id = false;
    settings.peer.max_web_seed_connections = 0;
    settings.peer.urlseed_wait_retry_s = 75;
    settings.peer.ban_web_seeds = false;
    set_extended(settings);
}

fn set_extended(settings: *network_settings.Settings) void {
    settings.dialing = .{
        .max_failcount = 5,
        .min_reconnect_time_s = 20,
        .connection_speed = 12,
        .torrent_connect_boost = 4,
        .max_paused_peerlist_size = 80,
        .no_connect_privileged_ports = true,
        .local_service_announce_interval_s = 120,
    };
    settings.admission = .{
        .auto_manage_interval_s = 15,
        .active_dht_limit = 40,
        .active_tracker_limit = 300,
        .active_lsd_limit = -1,
    };
    settings.tracker_policy = .{
        .prefer_udp_trackers = false,
        .max_concurrent_http_announces = 9,
        .allow_idna = true,
    };
    settings.dht.node.block_timeout_s = 90;
    settings.dht.node.ignore_dark_internet = false;
    settings.dht.node.prefer_verified_node_ids = false;
    settings.peer.web_seed_name_lookup_retry_s = 600;
}

fn write_state(
    io: Io,
    settings: *const network_settings.Settings,
    path: []const u8,
    writer: *Io.Writer,
) !void {
    const encoded = try network_settings.encode(settings, &output_buffer);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = encoded });
    const tree = try bencode.parse_with_buffer(encoded, &nodes, .{});
    const dict = tree.get(tree.root_index, "settings") orelse return error.InvalidSessionState;
    const settings_node = tree.get_node(dict) orelse return error.InvalidSessionState;
    try writer.writeByte('{');
    var child = settings_node.first_child;
    var first = true;
    while (tree.get_node(child)) |entry| : (child = entry.next_sibling) {
        if (!first) try writer.writeByte(',');
        first = false;
        try json_text(writer, tree.bytes(entry.key) orelse return error.InvalidSessionState);
        try writer.writeByte(':');
        switch (entry.data) {
            .integer => |value| try writer.print("{d}", .{value}),
            .string => |span| try json_text(
                writer,
                tree.bytes(span) orelse return error.InvalidSessionState,
            ),
            else => return error.InvalidSessionState,
        }
    }
    try writer.writeAll("}\n");
}

fn json_text(writer: *Io.Writer, value: []const u8) !void {
    try writer.writeByte('"');
    for (value) |byte| {
        if (byte == '"' or byte == '\\') try writer.writeByte('\\');
        if (byte < 0x20) return error.InvalidSessionState;
        try writer.writeByte(byte);
    }
    try writer.writeByte('"');
}

fn read_all(io: Io, path: []const u8, output: []u8) ![]const u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const length = try reader.interface.readSliceShort(output);
    _ = reader.interface.takeByte() catch |err| {
        if (err == error.EndOfStream) return output[0..length];
        return err;
    };
    return error.FileTooLarge;
}
