const std = @import("std");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const mse_policy = @import("../net/mse/policy.zig");
const proxy = @import("../net/proxy/root.zig");
const sam = @import("../net/i2p/sam.zig");
const ssl_peer = @import("../net/ssl_peer.zig");
const check_queue = @import("check_queue.zig");
const alerts = @import("alerts.zig");
const queue = @import("queue.zig");
const dht_node = @import("../dht/node.zig");
const files = @import("../storage/files.zig");
pub const dht_settings = @import("dht_settings.zig");
pub const swarm_settings = @import("swarm_settings.zig");
pub const tuning_settings = @import("tuning_settings.zig");
pub const peer_settings = @import("peer_settings.zig");
pub const tracker_settings = @import("tracker_settings.zig");
pub const identity_settings = @import("identity_settings.zig");
const http_client = @import("../tracker/http_client.zig");
const choker = @import("choker.zig");
const peer_metadata = @import("../peer/metadata.zig");
pub const max_metadata_size_default: u32 = peer_metadata.metadata_bytes_default;
pub const max_metadata_size_min: u32 = peer_metadata.block_bytes;
pub const max_metadata_size_max: u32 = peer_metadata.metadata_bytes_limit;

pub const credential_bytes_max = 255;
pub const settings_bytes_max = 16384;
const dht_state_key = "9:dht state";
pub const session_state = @import("session_state.zig");
pub const state_bytes_max = settings_bytes_max + dht_state_key.len + dht_node.state_bytes_max +
    session_state.bytes_max;
pub const state_nodes_max = 512;
pub const i2p_port_default: u16 = 7656;
pub const lease_duration_s_default: u32 = 3600;

pub const I2p = struct {
    bridge: ?Io.net.IpAddress = null,
    allow_mixed: bool = false,
    tunnel: sam.TunnelOptions = .{},
};

pub const Proxy = struct {
    kind: proxy.policy.Kind = .none,
    address: Io.net.IpAddress = .{ .ip4 = .{ .bytes = @splat(0), .port = 0 } },
    hostnames: bool = true,
    peers: bool = true,
    trackers: bool = true,
    webseeds: bool = true,
    dht: bool = false,
    udp_associate: bool = false,
    require: bool = true,
    username: [credential_bytes_max]u8 = undefined,
    username_len: u8 = 0,
    password: [credential_bytes_max]u8 = undefined,
    password_len: u8 = 0,
    host: [proxy.host.host_bytes_max]u8 = undefined,
    host_len: u8 = 0,

    pub fn hostname(self: *const Proxy) ?[]const u8 {
        if (self.host_len == 0) return null;
        return self.host[0..self.host_len];
    }
};

pub const StorageMode = files.Allocation;

pub const auto_scrape_interval_s_min: u32 = 60;
pub const auto_scrape_interval_s_default: u32 = 1800;
pub const min_announce_interval_s_default: u32 = 300;
pub const num_want_max: i32 = 1000;
pub const stop_tracker_timeout_s_max: u32 = 60;
pub const min_announce_interval_s_max: u32 = 86400;

pub const Tracker = struct {
    announce_to_all_tiers: bool = false,
    announce_to_all_trackers: bool = false,
    auto_scrape_interval_s: u32 = auto_scrape_interval_s_default,
    num_want: i32 = 200,
    min_announce_interval_s: u32 = min_announce_interval_s_default,
    stop_tracker_timeout_s: u32 = 1,
    announce_ip: ?Io.net.IpAddress = null,
    local_tracker_discovery: bool = false,
    local_tracker_dns: ?Io.net.IpAddress = null,
    http: http_client.Limits = .{},

    pub fn validate(self: *const Tracker) !void {
        if (self.http.response_bytes_max == 0 or
            self.http.response_bytes_max > std.math.maxInt(i32))
            return error.InvalidTrackerSettings;
        if (self.auto_scrape_interval_s != 0 and
            self.auto_scrape_interval_s < auto_scrape_interval_s_min)
            return error.InvalidTrackerSettings;
        if (self.auto_scrape_interval_s > std.math.maxInt(u32) / std.time.ms_per_s)
            return error.InvalidTrackerSettings;
        if (self.num_want < 0 or self.num_want > num_want_max)
            return error.InvalidTrackerSettings;
        if (self.stop_tracker_timeout_s > stop_tracker_timeout_s_max)
            return error.InvalidTrackerSettings;
        if (self.min_announce_interval_s > min_announce_interval_s_max)
            return error.InvalidTrackerSettings;
        if (self.local_tracker_dns) |server| if (server.getPort() == 0)
            return error.InvalidTrackerSettings;
    }

    pub fn scrape_interval_ms(self: *const Tracker) u32 {
        return self.auto_scrape_interval_s * std.time.ms_per_s;
    }

    pub fn stop_timeout_ms(self: *const Tracker) u32 {
        return self.stop_tracker_timeout_s * std.time.ms_per_s;
    }

    pub fn address_parameters(self: *const Tracker) @import("../tracker/http_url.zig")
        .AddressParameters {
        const address = self.announce_ip orelse return .{};
        return switch (address) {
            .ip4 => |ip4| .{ .ipv4 = ip4.bytes },
            .ip6 => |ip6| .{ .ipv6 = ip6.bytes },
        };
    }
};

pub const Storage = struct {
    files_capacity: u32 = files.files_capacity_default,
    file_pool_size: u32 = files.file_pool_size_default,
    storage_mode: StorageMode = .sparse,
    use_part_file: bool = false,

    pub fn validate(self: *const Storage) !void {
        if (self.files_capacity == 0 or self.files_capacity > files.files_capacity_max)
            return error.InvalidStorageSettings;
        if (self.file_pool_size == 0 or self.file_pool_size > files.file_pool_size_max)
            return error.InvalidStorageSettings;
    }
};

fn storage_mode_code(mode: StorageMode) i64 {
    return switch (mode) {
        .allocate => 0,
        .sparse => 1,
    };
}

fn storage_mode_from(value: i64) !StorageMode {
    return switch (value) {
        0 => .allocate,
        1 => .sparse,
        else => error.InvalidSessionState,
    };
}

pub const Settings = struct {
    storage: Storage = .{},
    encryption: mse_policy.Settings = mse_policy.libtorrent_defaults,
    proxy: Proxy = .{},
    i2p: I2p = .{},
    ssl_listen_port: u16 = ssl_peer.ssl_listen_port_default,
    active_checking: u8 = check_queue.active_checking_default,
    queue: queue.Settings = .{},
    alert_queue_size: u32 = alerts.queue_size_default,
    alert_mask: u32 = alerts.mask_default,
    dht: dht_settings.Dht = .{},
    tracker: Tracker = .{},
    max_metadata_size: u32 = max_metadata_size_default,
    allow_multiple_connections_per_ip: bool = false,
    apply_ip_filter_to_trackers: bool = true,
    ssrf_mitigation: bool = true,
    allow_local_web_seeds: bool = false,
    enable_natpmp: bool = false,
    enable_upnp: bool = false,
    enable_pcp: bool = false,
    port_mapping_ipv6: bool = true,
    natpmp_lease_duration_s: u32 = lease_duration_s_default,
    upnp_lease_duration_s: u32 = lease_duration_s_default,
    natpmp_gateway: ?Io.net.IpAddress = null,
    apply_filter_to_dht: bool = true,
    swarm: swarm_settings.Swarm = .{},
    rates: swarm_settings.Rates = .{},
    transports: swarm_settings.Transports = .{},
    utp: tuning_settings.Utp = .{},
    peer: tuning_settings.Peer = .{},
    connections: peer_settings.Connections = .{},
    sockets: peer_settings.Sockets = .{},
    tracker_client: tracker_settings.TrackerClient = .{},
    identity: identity_settings.Identity = .{},
    dialing: peer_settings.Dialing = .{},
    admission: queue.Admission = .{},
    tracker_policy: tracker_settings.TrackerPolicy = .{},

    pub fn port_mapping_enabled(self: *const Settings) bool {
        return self.enable_natpmp or self.enable_upnp or self.enable_pcp;
    }

    pub fn proxy_config(self: *const Settings) ?proxy.Config {
        const active = self.proxy;
        if (active.kind == .none) return null;
        return .{
            .address = active.address,
            .policy = .{
                .kind = active.kind,
                .dns = if (active.hostnames) .proxy else .local,
                .require_proxy = active.require,
                .peers = active.peers,
                .trackers = active.trackers,
                .webseeds = active.webseeds,
                .discovery = active.dht,
                .udp_associate = active.udp_associate,
            },
            .credentials = self.credentials(),
        };
    }

    fn credentials(self: *const Settings) ?proxy.socks5.Credentials {
        if (self.proxy.username_len == 0) return null;
        return .{
            .username = self.proxy.username[0..self.proxy.username_len],
            .password = self.proxy.password[0..self.proxy.password_len],
        };
    }

    pub fn exposure(self: *const Settings) proxy.Exposure {
        return proxy.exposure(self.proxy_config());
    }

    pub fn validate(self: *const Settings) !void {
        if (self.active_checking == 0 or self.active_checking > check_queue.entries_max)
            return error.InvalidCheckQueueLimit;
        if (self.ssl_listen_port == 0) return error.InvalidPort;
        if (self.proxy.kind != .none and self.proxy.address.getPort() == 0)
            return error.InvalidProxyAddress;
        if (self.proxy.kind == .socks4 and self.proxy.hostnames)
            return error.InvalidProxyAddress;
        if (self.i2p.bridge) |bridge| if (bridge.getPort() == 0) return error.InvalidPort;
        try validate_tunnel(self.i2p.tunnel);
        try self.queue.validate();
        if (self.alert_queue_size == 0 or self.alert_queue_size > alerts.capacity_max)
            return error.InvalidAlertQueueSize;
        if (self.alert_mask & ~alerts.mask_all != 0) return error.InvalidSessionState;
        try self.dht.validate();
        try self.storage.validate();
        try self.tracker.validate();
        if (self.max_metadata_size < max_metadata_size_min or
            self.max_metadata_size > max_metadata_size_max)
            return error.InvalidSessionState;
        try self.swarm.validate();
        try self.rates.validate();
        try tuning_settings.validate_ranges(&self.utp);
        try tuning_settings.validate_ranges(&self.peer);
        try tuning_settings.validate_ranges(&self.connections);
        try tuning_settings.validate_ranges(&self.sockets);
        try tuning_settings.validate_ranges(&self.tracker_client);
        inline for (policy_groups) |name| try tuning_settings.validate_ranges(&@field(self, name));
        if (self.natpmp_lease_duration_s == 0 or self.upnp_lease_duration_s == 0)
            return error.InvalidPortMappingSettings;
    }
};

const policy_groups = .{ "dialing", "admission", "tracker_policy" };

pub fn same_proxy(a: *const Proxy, b: *const Proxy) bool {
    if (a.kind != b.kind or a.hostnames != b.hostnames or a.peers != b.peers) return false;
    if (a.trackers != b.trackers or a.webseeds != b.webseeds or a.dht != b.dht) return false;
    if (a.udp_associate != b.udp_associate or a.require != b.require) return false;
    if (!a.address.eql(&b.address)) return false;
    if (!std.mem.eql(u8, a.host[0..a.host_len], b.host[0..b.host_len])) return false;
    if (!std.mem.eql(u8, a.username[0..a.username_len], b.username[0..b.username_len]))
        return false;
    return std.mem.eql(u8, a.password[0..a.password_len], b.password[0..b.password_len]);
}

fn validate_tunnel(tunnel: sam.TunnelOptions) !void {
    if (tunnel.inbound_quantity == 0 or tunnel.inbound_quantity > 16 or
        tunnel.outbound_quantity == 0 or tunnel.outbound_quantity > 16 or
        tunnel.inbound_length > 7 or tunnel.outbound_length > 7) return error.InvalidSessionState;
    for ([_]i8{ tunnel.inbound_length_variance, tunnel.outbound_length_variance }) |variance| {
        if (variance < -7 or variance > 7) return error.InvalidSessionState;
    }
}

pub const Transfer = struct {
    transport_tcp: bool = false,
    transport_utp: bool,
    dht: bool,
    incoming: bool = false,
};

fn incoming_allowed(transports: swarm_settings.Transports, transfer: Transfer) bool {
    const utp_only = transfer.transport_utp and !transfer.transport_tcp;
    if (utp_only) return transports.enable_incoming_utp;
    return transports.enable_incoming_tcp;
}

pub fn validate_transfer(settings: *const Settings, transfer: Transfer) !void {
    const transports = settings.transports;
    if (transfer.transport_utp and !transports.enable_outgoing_utp)
        return error.TransportDisabled;
    if (transfer.transport_tcp and !transports.enable_outgoing_tcp)
        return error.TransportDisabled;
    if (transfer.incoming and !incoming_allowed(transports, transfer))
        return error.TransportDisabled;
    const open = settings.exposure();
    if (transfer.transport_utp and !open.outgoing_utp) return error.ProxyExposureDenied;
    if (transfer.dht and !open.dht) return error.ProxyExposureDenied;
    if (transfer.incoming and !open.incoming_peers) return error.ProxyExposureDenied;
}

fn policy_code(value: mse_policy.Policy) i64 {
    return switch (value) {
        .forced => 0,
        .enabled => 1,
        .disabled => 2,
    };
}

fn policy_from(value: i64) !mse_policy.Policy {
    return switch (value) {
        0 => .forced,
        1 => .enabled,
        2 => .disabled,
        else => error.InvalidSessionState,
    };
}

fn proxy_type_code(value: Proxy) i64 {
    const authenticated = value.username_len != 0;
    return switch (value.kind) {
        .none => 0,
        .socks4, .socks4a => 1,
        .socks5 => if (authenticated) 3 else 2,
        .http_connect => if (authenticated) 5 else 4,
    };
}

fn proxy_kind_from(value: i64, hostnames: bool) !proxy.policy.Kind {
    return switch (value) {
        0 => .none,
        1 => if (hostnames) .socks4a else .socks4,
        2, 3 => .socks5,
        4, 5 => .http_connect,
        else => error.ProxyTypeUnsupported,
    };
}

pub fn encode(settings: *const Settings, output: []u8) ![]const u8 {
    return encode_state(settings, "", output);
}

pub fn encode_state(settings: *const Settings, dht_state: []const u8, output: []u8) ![]const u8 {
    return encode_session(settings, .{ .dht_state = dht_state }, output);
}

pub const Session = struct {
    dht_state: []const u8 = "",
    extras: ?session_state.Extras = null,
};

pub fn encode_session(settings: *const Settings, session: Session, output: []u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    encode_document(settings, session, &writer) catch |err| switch (err) {
        error.WriteFailed => return error.BufferTooSmall,
        else => return err,
    };
    return writer.buffered();
}

pub fn decode_extras(
    source: []const u8,
    buffers: session_state.Buffers,
) !session_state.Decoded {
    if (source.len > state_bytes_max) return error.InputTooLarge;
    var nodes: [state_nodes_max]bencode.Node = undefined;
    const tree = bencode.parse_with_buffer(source, &nodes, .{}) catch
        return error.InvalidSessionState;
    const root = tree.root() orelse return error.InvalidSessionState;
    if (root.data != .dict) return error.InvalidSessionState;
    return session_state.decode(tree, tree.root_index, buffers);
}

fn encode_document(settings: *const Settings, session: Session, writer: *Io.Writer) !void {
    try writer.writeByte('d');
    if (session.dht_state.len != 0) {
        try writer.writeAll(dht_state_key);
        try writer.writeAll(session.dht_state);
    }
    if (session.extras) |extras| try session_state.encode(writer, extras);
    try encode_fields(settings, writer);
    try writer.writeByte('e');
}

const entries_max = 256;

const Value = union(enum) { integer: i64, text: []const u8 };
const Entry = struct { name: []const u8, value: Value };

const Entries = struct {
    items: [entries_max]Entry = undefined,
    len: usize = 0,

    fn int(self: *Entries, name: []const u8, value: i64) void {
        self.push(.{ .name = name, .value = .{ .integer = value } });
    }

    fn flag(self: *Entries, name: []const u8, value: bool) void {
        self.int(name, @intFromBool(value));
    }

    fn text(self: *Entries, name: []const u8, value: []const u8) void {
        self.push(.{ .name = name, .value = .{ .text = value } });
    }

    fn push(self: *Entries, entry: Entry) void {
        std.debug.assert(self.len < entries_max);
        self.items[self.len] = entry;
        self.len += 1;
    }

    fn sorted(self: *Entries) []const Entry {
        const slice = self.items[0..self.len];
        std.mem.sort(Entry, slice, {}, entry_before);
        for (slice[1..], slice[0 .. slice.len - 1]) |next, previous|
            std.debug.assert(std.mem.order(u8, previous.name, next.name) == .lt);
        return slice;
    }
};

fn entry_before(_: void, left: Entry, right: Entry) bool {
    return std.mem.order(u8, left.name, right.name) == .lt;
}

const Texts = struct {
    announce_ip: [64]u8 = undefined,
    i2p_hostname: [64]u8 = undefined,
    proxy_hostname: [64]u8 = undefined,
    local_tracker_dns: [80]u8 = undefined,
    natpmp_gateway: [64]u8 = undefined,
};

fn encode_fields(settings: *const Settings, writer: *Io.Writer) !void {
    var entries: Entries = .{};
    var texts: Texts = .{};
    try collect_core(&entries, settings, &texts);
    collect_queue(&entries, &settings.queue);
    collect_dht(&entries, &settings.dht);
    try collect_tracker(&entries, &settings.tracker, &texts);
    try collect_proxy(&entries, &settings.proxy, &texts);
    collect_swarm(&entries, &settings.swarm);
    collect_transports(&entries, settings);
    collect_group(&entries, &settings.utp);
    collect_group(&entries, &settings.peer);
    collect_group(&entries, &settings.connections);
    collect_group(&entries, &settings.sockets);
    collect_group(&entries, &settings.tracker_client);
    inline for (policy_groups) |name| collect_group(&entries, &@field(settings, name));
    entries.text("peer_fingerprint", settings.identity.fingerprint_text());
    entries.text("handshake_client_version", settings.identity.client_version.text());
    try writer.writeAll("8:settingsd");
    for (entries.sorted()) |entry| {
        try key(writer, entry.name);
        switch (entry.value) {
            .integer => |value| try writer.print("i{d}e", .{value}),
            .text => |value| try writer.print("{d}:{s}", .{ value.len, value }),
        }
    }
    try writer.writeByte('e');
}

fn collect_core(entries: *Entries, settings: *const Settings, texts: *Texts) !void {
    const encryption = settings.encryption;
    const tunnel = settings.i2p.tunnel;
    entries.int("active_checking", settings.active_checking);
    entries.int("alert_mask", settings.alert_mask);
    entries.int("alert_queue_size", settings.alert_queue_size);
    entries.flag("allow_i2p_mixed", settings.i2p.allow_mixed);
    entries.flag("allow_local_web_seeds", settings.allow_local_web_seeds);
    entries.flag("allow_multiple_connections_per_ip", settings.allow_multiple_connections_per_ip);
    entries.int("allowed_enc_level", @backingInt(encryption.allowed_level));
    entries.flag("apply_ip_filter_to_trackers", settings.apply_ip_filter_to_trackers);
    entries.flag("enable_natpmp", settings.enable_natpmp);
    entries.flag("enable_upnp", settings.enable_upnp);
    entries.int("file_pool_size", settings.storage.file_pool_size);
    entries.int("files_capacity", settings.storage.files_capacity);
    entries.text("i2p_hostname", try optional_host(settings.i2p.bridge, &texts.i2p_hostname));
    entries.int("i2p_inbound_length", tunnel.inbound_length);
    entries.int("i2p_inbound_length_variance", tunnel.inbound_length_variance);
    entries.int("i2p_outbound_length_variance", tunnel.outbound_length_variance);
    entries.int("i2p_inbound_quantity", tunnel.inbound_quantity);
    entries.int("i2p_outbound_length", tunnel.outbound_length);
    entries.int("i2p_outbound_quantity", tunnel.outbound_quantity);
    const i2p_port = if (settings.i2p.bridge) |bridge| bridge.getPort() else i2p_port_default;
    entries.int("i2p_port", i2p_port);
    entries.int("in_enc_policy", policy_code(encryption.in_policy));
    entries.int("max_metadata_size", settings.max_metadata_size);
    entries.int("out_enc_policy", policy_code(encryption.out_policy));
    entries.flag("prefer_rc4", encryption.prefer_rc4);
    entries.flag("ssrf_mitigation", settings.ssrf_mitigation);
    entries.int("ssl_listen", settings.ssl_listen_port);
    entries.int("storage_mode", storage_mode_code(settings.storage.storage_mode));
    entries.flag("use_part_file", settings.storage.use_part_file);
    entries.flag("zt_enable_pcp", settings.enable_pcp);
    entries.flag("zt_port_mapping_ipv6", settings.port_mapping_ipv6);
    entries.int("natpmp_lease_duration", settings.natpmp_lease_duration_s);
    entries.int("upnp_lease_duration", settings.upnp_lease_duration_s);
    const gateway = try optional_host(settings.natpmp_gateway, &texts.natpmp_gateway);
    entries.text("natpmp_gateway", gateway);
    entries.flag("apply_filter_to_dht", settings.apply_filter_to_dht);
    entries.int("upload_rate_limit", settings.rates.upload_rate_limit);
    entries.int("download_rate_limit", settings.rates.download_rate_limit);
}

fn collect_queue(entries: *Entries, limits: *const queue.Settings) void {
    entries.int("active_downloads", limits.active_downloads);
    entries.int("active_limit", limits.active_limit);
    entries.int("active_seeds", limits.active_seeds);
    entries.int("auto_manage_startup", limits.auto_manage_startup);
    entries.flag("auto_manage_prefer_seeds", limits.auto_manage_prefer_seeds);
    entries.flag("dont_count_slow_torrents", limits.dont_count_slow_torrents);
    entries.int("inactive_down_rate", limits.inactive_down_rate);
    entries.int("inactive_up_rate", limits.inactive_up_rate);
    entries.int("seed_time_limit", limits.seed_time_limit);
    entries.int("seed_time_ratio_limit", limits.seed_time_ratio_limit);
    entries.int("share_ratio_limit", limits.share_ratio_limit);
}

fn collect_dht(entries: *Entries, dht: *const dht_settings.Dht) void {
    const node = dht.node;
    entries.flag("enable_dht", dht.enabled);
    entries.int("dht_announce_interval", node.announce_interval_ms / std.time.ms_per_s);
    entries.int("dht_block_ratelimit", node.block_ratelimit);
    entries.flag("dht_enforce_node_id", node.enforce_node_id);
    entries.int("dht_max_fail_count", node.max_fail_count);
    entries.flag("dht_restrict_routing_ips", node.restrict_routing_ips);
    entries.int("dht_block_timeout", node.block_timeout_s);
    entries.flag("dht_ignore_dark_internet", node.ignore_dark_internet);
    entries.flag("dht_prefer_verified_node_ids", node.prefer_verified_node_ids);
    entries.int("dht_search_branching", node.search_branching);
    entries.text("dht_bootstrap_nodes", dht.bootstrap_text());
    entries.int("dht_item_lifetime", node.item_lifetime_s);
    entries.int("dht_max_dht_items", node.max_dht_items);
    entries.int("dht_max_infohashes_sample_count", node.sample_count_max);
    entries.int("dht_max_peers", node.max_peers);
    entries.int("dht_max_peers_reply", node.max_peers_reply);
    entries.int("dht_max_torrents", node.max_torrents);
    entries.flag("dht_read_only", dht.read_only);
    entries.int("dht_sample_infohashes_interval", node.sample_interval_s);
    entries.int("dht_upload_rate_limit", node.upload_rate_limit);
}

fn collect_tracker(entries: *Entries, tracker: *const Tracker, texts: *Texts) !void {
    entries.text("announce_ip", try optional_host(tracker.announce_ip, &texts.announce_ip));
    entries.flag("announce_to_all_tiers", tracker.announce_to_all_tiers);
    entries.flag("announce_to_all_trackers", tracker.announce_to_all_trackers);
    entries.int("auto_scrape_interval", tracker.auto_scrape_interval_s);
    entries.int("min_announce_interval", tracker.min_announce_interval_s);
    entries.int("num_want", tracker.num_want);
    entries.int("stop_tracker_timeout", tracker.stop_tracker_timeout_s);
    entries.flag("zt_local_tracker_discovery", tracker.local_tracker_discovery);
    entries.int("tracker_maximum_response_length", tracker.http.response_bytes_max);
    entries.text("user_agent", tracker.http.agent());
    var dns: Io.Writer = .fixed(&texts.local_tracker_dns);
    if (tracker.local_tracker_dns) |value|
        dns.print("{f}", .{value}) catch return error.BufferTooSmall;
    entries.text("zt_local_tracker_dns", dns.buffered());
}

fn collect_proxy(entries: *Entries, active: *const Proxy, texts: *Texts) !void {
    const proxy_address: ?Io.net.IpAddress = if (active.kind == .none) null else active.address;
    entries.text("proxy_hostname", active.hostname() orelse
        try optional_host(proxy_address, &texts.proxy_hostname));
    entries.flag("proxy_hostnames", active.hostnames);
    entries.text("proxy_password", active.password[0..active.password_len]);
    entries.flag("proxy_peer_connections", active.peers);
    entries.int("proxy_port", if (proxy_address) |value| value.getPort() else 0);
    entries.flag("proxy_tracker_connections", active.trackers);
    entries.int("proxy_type", proxy_type_code(active.*));
    entries.text("proxy_username", active.username[0..active.username_len]);
    entries.flag("zt_proxy_dht", active.dht);
    entries.flag("zt_proxy_require", active.require);
    entries.flag("zt_proxy_udp_associate", active.udp_associate);
    entries.flag("zt_proxy_webseeds", active.webseeds);
}

fn collect_swarm(entries: *Entries, swarm: *const swarm_settings.Swarm) void {
    entries.int("choking_algorithm", choking_code(swarm.choking_algorithm));
    entries.int("connections_limit", swarm.connections_limit);
    entries.int("max_out_request_queue", swarm.max_out_request_queue);
    entries.int("num_optimistic_unchoke_slots", swarm.num_optimistic_unchoke_slots);
    entries.int("optimistic_unchoke_interval", swarm.optimistic_unchoke_interval_s);
    entries.int("peer_connect_timeout", swarm.peer_connect_timeout_s);
    entries.int("request_queue_time", swarm.request_queue_time_s);
    entries.int("seed_choking_algorithm", @backingInt(swarm.seed_choking_algorithm));
    entries.int("seeding_piece_quota", swarm.seeding_piece_quota);
    entries.int("share_mode_target", swarm.share_mode_target);
    entries.flag("send_redundant_have", swarm.send_redundant_have);
    entries.int("unchoke_interval", swarm.unchoke_interval_s);
    entries.int("unchoke_slots_limit", swarm.unchoke_slots_limit);
}

fn collect_group(entries: *Entries, group: anytype) void {
    const info = @typeInfo(@TypeOf(group.*)).@"struct";
    inline for (info.field_names, info.field_types) |field_name, FieldType| {
        const name = comptime tuning_settings.key_name(field_name);
        const value = @field(group.*, field_name);
        if (FieldType == bool) entries.flag(name, value) else entries.int(name, value);
    }
}

fn decode_group(fields: Fields, group: anytype) !void {
    const info = @typeInfo(@TypeOf(group.*)).@"struct";
    inline for (info.field_names, info.field_types) |field_name, FieldType| {
        const name = comptime tuning_settings.key_name(field_name);
        if (FieldType == bool) {
            if (try fields.flag(name)) |value| @field(group.*, field_name) = value;
        } else if (try fields.ranged(FieldType, name)) |value| @field(group.*, field_name) = value;
    }
}

fn collect_transports(entries: *Entries, settings: *const Settings) void {
    const transports = settings.transports;
    entries.flag("enable_incoming_tcp", transports.enable_incoming_tcp);
    entries.flag("enable_incoming_utp", transports.enable_incoming_utp);
    entries.flag("enable_lsd", transports.enable_lsd);
    entries.flag("enable_outgoing_tcp", transports.enable_outgoing_tcp);
    entries.flag("enable_outgoing_utp", transports.enable_outgoing_utp);
}

fn choking_code(algorithm: choker.Algorithm) i64 {
    return switch (algorithm) {
        .fixed_slots => 0,
        .rate_based => 2,
    };
}

fn choking_from(value: i64) !choker.Algorithm {
    return switch (value) {
        0 => .fixed_slots,
        2 => .rate_based,
        else => error.InvalidSessionState,
    };
}

fn seed_choking_from(value: i64) !choker.SeedAlgorithm {
    return switch (value) {
        0 => .round_robin,
        1 => .fastest_upload,
        2 => .anti_leech,
        else => error.InvalidSessionState,
    };
}

fn key(writer: *Io.Writer, name: []const u8) !void {
    try writer.print("{d}:{s}", .{ name.len, name });
}

fn optional_host(address: ?Io.net.IpAddress, buffer: []u8) ![]const u8 {
    const value = address orelse return "";
    return host_text(value, buffer);
}

pub fn host_text(address: Io.net.IpAddress, output: []u8) ![]const u8 {
    var text: Io.Writer = .fixed(output);
    switch (address) {
        .ip4 => |ip4| text.print("{d}.{d}.{d}.{d}", .{
            ip4.bytes[0], ip4.bytes[1], ip4.bytes[2], ip4.bytes[3],
        }) catch return error.BufferTooSmall,
        .ip6 => |ip6| ip6_text(&text, ip6.bytes) catch return error.BufferTooSmall,
    }
    return text.buffered();
}

fn ip6_text(writer: *Io.Writer, bytes: [16]u8) !void {
    for (0..8) |group| {
        if (group != 0) try writer.writeByte(':');
        const word = std.mem.readInt(u16, bytes[group * 2 ..][0..2], .big);
        try writer.print("{x}", .{word});
    }
}

const Fields = struct {
    tree: bencode.Tree,
    dict: bencode.NodeIndex,

    fn int(self: Fields, name: []const u8) !?i64 {
        const index = self.tree.get(self.dict, name) orelse return null;
        const node = self.tree.get_node(index) orelse return error.InvalidSessionState;
        if (node.data != .integer) return error.InvalidSessionState;
        return node.data.integer;
    }

    fn ranged(self: Fields, comptime T: type, name: []const u8) !?T {
        const value = try self.int(name) orelse return null;
        if (value < std.math.minInt(T) or value > std.math.maxInt(T))
            return error.InvalidSessionState;
        return @intCast(value);
    }

    fn flag(self: Fields, name: []const u8) !?bool {
        const value = try self.int(name) orelse return null;
        if (value != 0 and value != 1) return error.InvalidSessionState;
        return value == 1;
    }

    fn text(self: Fields, name: []const u8) !?[]const u8 {
        const index = self.tree.get(self.dict, name) orelse return null;
        const node = self.tree.get_node(index) orelse return error.InvalidSessionState;
        if (node.data != .string) return error.InvalidSessionState;
        return self.tree.bytes(node.data.string) orelse error.InvalidSessionState;
    }
};

pub fn decode(source: []const u8, current: *const Settings) !Settings {
    if (source.len > state_bytes_max) return error.InputTooLarge;
    var nodes: [state_nodes_max]bencode.Node = undefined;
    const tree = bencode.parse_with_buffer(source, &nodes, .{}) catch
        return error.InvalidSessionState;
    const root = tree.root() orelse return error.InvalidSessionState;
    if (root.data != .dict) return error.InvalidSessionState;
    const dict = tree.get(tree.root_index, "settings") orelse tree.root_index;
    const node = tree.get_node(dict) orelse return error.InvalidSessionState;
    if (node.data != .dict) return error.InvalidSessionState;
    const fields: Fields = .{ .tree = tree, .dict = dict };
    var result = current.*;
    try decode_encryption(fields, &result.encryption);
    try decode_proxy(fields, &result.proxy);
    try decode_i2p(fields, &result.i2p);
    if (try fields.ranged(u16, "ssl_listen")) |port| result.ssl_listen_port = port;
    if (try fields.ranged(u8, "active_checking")) |limit| result.active_checking = limit;
    try decode_queue(fields, &result.queue);
    if (try fields.ranged(u32, "alert_queue_size")) |size| result.alert_queue_size = size;
    if (try fields.ranged(u32, "alert_mask")) |mask| result.alert_mask = mask;
    if (try fields.ranged(u32, "max_metadata_size")) |size| result.max_metadata_size = size;
    if (try fields.flag("allow_multiple_connections_per_ip")) |value|
        result.allow_multiple_connections_per_ip = value;
    if (try fields.flag("apply_ip_filter_to_trackers")) |value|
        result.apply_ip_filter_to_trackers = value;
    if (try fields.flag("ssrf_mitigation")) |value| result.ssrf_mitigation = value;
    if (try fields.flag("allow_local_web_seeds")) |value| result.allow_local_web_seeds = value;
    try decode_port_mapping(fields, &result);
    try decode_dht(fields, &result.dht);
    try decode_storage(fields, &result.storage);
    try decode_tracker(fields, &result.tracker);
    try decode_swarm(fields, &result.swarm);
    try decode_rates_and_transports(fields, &result);
    try decode_group(fields, &result.utp);
    try decode_group(fields, &result.peer);
    try decode_group(fields, &result.connections);
    try decode_group(fields, &result.sockets);
    try decode_group(fields, &result.tracker_client);
    inline for (policy_groups) |name| try decode_group(fields, &@field(result, name));
    if (try fields.text("peer_fingerprint")) |text| try result.identity.set_fingerprint(text);
    if (try fields.text("handshake_client_version")) |text|
        try result.identity.set_client_version(text);
    try result.validate();
    return result;
}

pub fn requested_flag(source: []const u8, name: []const u8) !?bool {
    if (source.len > state_bytes_max) return error.InputTooLarge;
    var nodes: [state_nodes_max]bencode.Node = undefined;
    const tree = bencode.parse_with_buffer(source, &nodes, .{}) catch
        return error.InvalidSessionState;
    const root = tree.root() orelse return error.InvalidSessionState;
    if (root.data != .dict) return error.InvalidSessionState;
    const dict = tree.get(tree.root_index, "settings") orelse tree.root_index;
    const node = tree.get_node(dict) orelse return error.InvalidSessionState;
    if (node.data != .dict) return error.InvalidSessionState;
    const fields: Fields = .{ .tree = tree, .dict = dict };
    return fields.flag(name);
}

pub fn decode_dht_state(source: []const u8) !?[]const u8 {
    if (source.len > state_bytes_max) return error.InputTooLarge;
    var nodes: [state_nodes_max]bencode.Node = undefined;
    const tree = bencode.parse_with_buffer(source, &nodes, .{}) catch
        return error.InvalidSessionState;
    const root = tree.root() orelse return error.InvalidSessionState;
    if (root.data != .dict) return error.InvalidSessionState;
    const index = tree.get(tree.root_index, "dht state") orelse return null;
    const node = tree.get_node(index) orelse return error.InvalidSessionState;
    if (node.data != .dict) return error.InvalidDhtState;
    const bytes = tree.bytes(node.raw) orelse return error.InvalidSessionState;
    try dht_node.validate_state(bytes);
    return bytes;
}

fn decode_port_mapping(fields: Fields, result: *Settings) !void {
    if (try fields.flag("enable_natpmp")) |value| result.enable_natpmp = value;
    if (try fields.flag("enable_upnp")) |value| result.enable_upnp = value;
    if (try fields.flag("zt_enable_pcp")) |value| result.enable_pcp = value;
    if (try fields.flag("zt_port_mapping_ipv6")) |value| result.port_mapping_ipv6 = value;
    if (try fields.ranged(u32, "natpmp_lease_duration")) |value|
        result.natpmp_lease_duration_s = value;
    if (try fields.ranged(u32, "upnp_lease_duration")) |value| result.upnp_lease_duration_s = value;
    if (try fields.flag("apply_filter_to_dht")) |value| result.apply_filter_to_dht = value;
    if (try fields.text("natpmp_gateway")) |host| {
        result.natpmp_gateway = if (host.len == 0)
            null
        else
            Io.net.IpAddress.parse(host, 0) catch return error.InvalidPortMappingSettings;
    }
}

fn decode_dht(fields: Fields, dht: *dht_settings.Dht) !void {
    if (try fields.flag("enable_dht")) |value| dht.enabled = value;
    if (try fields.flag("dht_read_only")) |value| dht.read_only = value;
    if (try fields.text("dht_bootstrap_nodes")) |value| try dht.set_bootstrap_text(value);
    const node = &dht.node;
    if (try fields.ranged(u32, "dht_upload_rate_limit")) |value| node.upload_rate_limit = value;
    if (try fields.ranged(u16, "dht_max_peers_reply")) |value| node.max_peers_reply = value;
    if (try fields.ranged(u16, "dht_max_torrents")) |value| node.max_torrents = value;
    if (try fields.ranged(u16, "dht_max_dht_items")) |value| node.max_dht_items = value;
    if (try fields.ranged(u32, "dht_block_ratelimit")) |value| node.block_ratelimit = value;
    if (try fields.ranged(u8, "dht_max_fail_count")) |value| node.max_fail_count = value;
    if (try fields.ranged(u8, "dht_search_branching")) |value| node.search_branching = value;
    if (try fields.flag("dht_restrict_routing_ips")) |value| node.restrict_routing_ips = value;
    if (try fields.flag("dht_enforce_node_id")) |value| node.enforce_node_id = value;
    if (try fields.ranged(u32, "dht_block_timeout")) |value| node.block_timeout_s = value;
    if (try fields.flag("dht_ignore_dark_internet")) |value| node.ignore_dark_internet = value;
    if (try fields.flag("dht_prefer_verified_node_ids")) |value|
        node.prefer_verified_node_ids = value;
    try decode_dht_storage(fields, node);
    if (try fields.ranged(u32, "dht_announce_interval")) |seconds| {
        if (seconds == 0 or seconds > dht_settings.announce_interval_s_max)
            return error.InvalidSessionState;
        node.announce_interval_ms = seconds * std.time.ms_per_s;
    }
}

fn decode_dht_storage(fields: Fields, node: *dht_node.Settings) !void {
    if (try fields.ranged(u32, "dht_item_lifetime")) |value| node.item_lifetime_s = value;
    if (try fields.ranged(u32, "dht_sample_infohashes_interval")) |value|
        node.sample_interval_s = value;
    if (try fields.ranged(u32, "dht_max_infohashes_sample_count")) |value|
        node.sample_count_max = value;
    if (try fields.ranged(u32, "dht_max_peers")) |value| node.max_peers = value;
}

fn decode_swarm(fields: Fields, swarm: *swarm_settings.Swarm) !void {
    if (try fields.ranged(i32, "unchoke_slots_limit")) |value| swarm.unchoke_slots_limit = value;
    if (try fields.ranged(u32, "num_optimistic_unchoke_slots")) |value|
        swarm.num_optimistic_unchoke_slots = value;
    if (try fields.ranged(u32, "unchoke_interval")) |value| swarm.unchoke_interval_s = value;
    if (try fields.ranged(u32, "optimistic_unchoke_interval")) |value|
        swarm.optimistic_unchoke_interval_s = value;
    if (try fields.ranged(u32, "seeding_piece_quota")) |value| swarm.seeding_piece_quota = value;
    if (try fields.ranged(u32, "share_mode_target")) |value| swarm.share_mode_target = value;
    if (try fields.int("choking_algorithm")) |value|
        swarm.choking_algorithm = try choking_from(value);
    if (try fields.int("seed_choking_algorithm")) |value|
        swarm.seed_choking_algorithm = try seed_choking_from(value);
    if (try fields.ranged(u32, "request_queue_time")) |value| swarm.request_queue_time_s = value;
    if (try fields.ranged(u32, "max_out_request_queue")) |value|
        swarm.max_out_request_queue = value;
    if (try fields.flag("send_redundant_have")) |value| swarm.send_redundant_have = value;
    if (try fields.ranged(u32, "connections_limit")) |value| swarm.connections_limit = value;
    if (try fields.ranged(u32, "peer_connect_timeout")) |value|
        swarm.peer_connect_timeout_s = value;
}

fn decode_rates_and_transports(fields: Fields, result: *Settings) !void {
    if (try fields.ranged(i32, "upload_rate_limit")) |value| result.rates.upload_rate_limit = value;
    if (try fields.ranged(i32, "download_rate_limit")) |value|
        result.rates.download_rate_limit = value;
    if (try fields.flag("auto_manage_prefer_seeds")) |value|
        result.queue.auto_manage_prefer_seeds = value;
    const transports = &result.transports;
    if (try fields.flag("enable_outgoing_utp")) |value| transports.enable_outgoing_utp = value;
    if (try fields.flag("enable_incoming_utp")) |value| transports.enable_incoming_utp = value;
    if (try fields.flag("enable_outgoing_tcp")) |value| transports.enable_outgoing_tcp = value;
    if (try fields.flag("enable_incoming_tcp")) |value| transports.enable_incoming_tcp = value;
    if (try fields.flag("enable_lsd")) |value| transports.enable_lsd = value;
}

fn decode_tracker(fields: Fields, tracker: *Tracker) !void {
    if (try fields.flag("announce_to_all_tiers")) |value| tracker.announce_to_all_tiers = value;
    if (try fields.flag("announce_to_all_trackers")) |value|
        tracker.announce_to_all_trackers = value;
    if (try fields.ranged(u32, "auto_scrape_interval")) |value|
        tracker.auto_scrape_interval_s = value;
    if (try fields.ranged(i32, "num_want")) |value| tracker.num_want = value;
    if (try fields.ranged(u32, "min_announce_interval")) |value|
        tracker.min_announce_interval_s = value;
    if (try fields.ranged(u32, "stop_tracker_timeout")) |value|
        tracker.stop_tracker_timeout_s = value;
    if (try fields.flag("zt_local_tracker_discovery")) |value|
        tracker.local_tracker_discovery = value;
    if (try fields.ranged(u32, "tracker_maximum_response_length")) |value|
        tracker.http.response_bytes_max = value;
    if (try fields.text("user_agent")) |text|
        tracker.http.set_agent(text) catch return error.InvalidTrackerSettings;
    if (try fields.text("zt_local_tracker_dns")) |text| {
        tracker.local_tracker_dns = if (text.len == 0)
            null
        else
            Io.net.IpAddress.parseLiteral(text) catch return error.InvalidTrackerSettings;
    }
    if (try fields.text("announce_ip")) |host| {
        tracker.announce_ip = if (host.len == 0)
            null
        else
            Io.net.IpAddress.parse(host, 0) catch return error.InvalidTrackerSettings;
    }
}

fn decode_storage(fields: Fields, storage: *Storage) !void {
    if (try fields.ranged(u32, "files_capacity")) |value| storage.files_capacity = value;
    if (try fields.ranged(u32, "file_pool_size")) |value| storage.file_pool_size = value;
    if (try fields.int("storage_mode")) |value| storage.storage_mode = try storage_mode_from(value);
    if (try fields.flag("use_part_file")) |value| storage.use_part_file = value;
}

fn decode_queue(fields: Fields, limits: *queue.Settings) !void {
    if (try fields.ranged(i32, "active_downloads")) |value| limits.active_downloads = value;
    if (try fields.ranged(i32, "active_seeds")) |value| limits.active_seeds = value;
    if (try fields.ranged(i32, "active_limit")) |value| limits.active_limit = value;
    if (try fields.flag("dont_count_slow_torrents")) |value|
        limits.dont_count_slow_torrents = value;
    if (try fields.ranged(i32, "inactive_down_rate")) |value| limits.inactive_down_rate = value;
    if (try fields.ranged(i32, "inactive_up_rate")) |value| limits.inactive_up_rate = value;
    if (try fields.ranged(i32, "auto_manage_startup")) |value| limits.auto_manage_startup = value;
    if (try fields.ranged(i32, "share_ratio_limit")) |value| limits.share_ratio_limit = value;
    if (try fields.ranged(i32, "seed_time_ratio_limit")) |value|
        limits.seed_time_ratio_limit = value;
    if (try fields.ranged(i32, "seed_time_limit")) |value| limits.seed_time_limit = value;
}

fn decode_encryption(fields: Fields, encryption: *mse_policy.Settings) !void {
    if (try fields.int("out_enc_policy")) |value| encryption.out_policy = try policy_from(value);
    if (try fields.int("in_enc_policy")) |value| encryption.in_policy = try policy_from(value);
    if (try fields.int("allowed_enc_level")) |value| {
        if (value < 1 or value > 3) return error.InvalidSessionState;
        encryption.allowed_level = @fromBackingInt(@intCast(value));
    }
    if (try fields.flag("prefer_rc4")) |value| encryption.prefer_rc4 = value;
}

fn decode_proxy(fields: Fields, active: *Proxy) !void {
    if (try fields.flag("proxy_hostnames")) |value| active.hostnames = value;
    if (try fields.flag("proxy_peer_connections")) |value| active.peers = value;
    if (try fields.flag("proxy_tracker_connections")) |value| active.trackers = value;
    if (try fields.flag("zt_proxy_webseeds")) |value| active.webseeds = value;
    if (try fields.flag("zt_proxy_dht")) |value| active.dht = value;
    if (try fields.flag("zt_proxy_udp_associate")) |value| active.udp_associate = value;
    if (try fields.flag("zt_proxy_require")) |value| active.require = value;
    if (try fields.int("proxy_type")) |value|
        active.kind = try proxy_kind_from(value, active.hostnames);
    if (active.kind == .socks4a and !active.hostnames) active.kind = .socks4;
    if (active.kind == .socks4 and active.hostnames) active.kind = .socks4a;
    const port = try fields.ranged(u16, "proxy_port") orelse active.address.getPort();
    if (try fields.text("proxy_hostname")) |host| {
        try decode_proxy_host(active, host, port);
    } else active.address.setPort(port);
    if (try fields.text("proxy_username")) |value|
        active.username_len = try copy_credential(&active.username, value);
    if (try fields.text("proxy_password")) |value|
        active.password_len = try copy_credential(&active.password, value);
}

fn decode_proxy_host(active: *Proxy, host: []const u8, port: u16) !void {
    const unset: Io.net.IpAddress = .{ .ip4 = .{ .bytes = @splat(0), .port = port } };
    active.host_len = 0;
    active.address = unset;
    if (host.len == 0) return;
    if (parse_host(host, port)) |address| {
        active.address = address;
        return;
    } else |_| {}
    proxy.socks5.validate_hostname(host) catch return error.ProxyHostnameUnsupported;
    @memcpy(active.host[0..host.len], host);
    active.host_len = @intCast(host.len);
}

fn copy_credential(output: *[credential_bytes_max]u8, value: []const u8) !u8 {
    if (value.len > credential_bytes_max) return error.InvalidSessionState;
    @memcpy(output[0..value.len], value);
    return @intCast(value.len);
}

fn parse_host(host: []const u8, port: u16) !Io.net.IpAddress {
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return .{ .ip4 = .loopback(port) };
    return Io.net.IpAddress.parse(host, port) catch error.ProxyHostnameUnsupported;
}

fn decode_i2p(fields: Fields, i2p: *I2p) !void {
    if (try fields.flag("allow_i2p_mixed")) |value| i2p.allow_mixed = value;
    const tunnel = &i2p.tunnel;
    if (try fields.ranged(u8, "i2p_inbound_quantity")) |value| tunnel.inbound_quantity = value;
    if (try fields.ranged(u8, "i2p_outbound_quantity")) |value| tunnel.outbound_quantity = value;
    if (try fields.ranged(u8, "i2p_inbound_length")) |value| tunnel.inbound_length = value;
    if (try fields.ranged(u8, "i2p_outbound_length")) |value| tunnel.outbound_length = value;
    if (try fields.ranged(i8, "i2p_inbound_length_variance")) |value|
        tunnel.inbound_length_variance = value;
    if (try fields.ranged(i8, "i2p_outbound_length_variance")) |value|
        tunnel.outbound_length_variance = value;
    const current_port = if (i2p.bridge) |bridge| bridge.getPort() else i2p_port_default;
    const port = try fields.ranged(u16, "i2p_port") orelse current_port;
    if (try fields.text("i2p_hostname")) |host| {
        i2p.bridge = if (host.len == 0) null else try parse_host(host, port);
    } else if (i2p.bridge) |*bridge| bridge.setPort(port);
}

test "network settings: defaults match libtorrent 2.x encryption and checking defaults" {
    const settings: Settings = .{};
    try std.testing.expectEqual(mse_policy.Policy.enabled, settings.encryption.out_policy);
    try std.testing.expectEqual(mse_policy.Policy.enabled, settings.encryption.in_policy);
    try std.testing.expectEqual(mse_policy.Level.both, settings.encryption.allowed_level);
    try std.testing.expect(!settings.encryption.prefer_rc4);
    try std.testing.expect(settings.proxy_config() == null);
    try std.testing.expect(settings.exposure().dht);
    try std.testing.expectEqual(@as(u16, 4433), settings.ssl_listen_port);
    try std.testing.expect(!settings.i2p.allow_mixed);
    try settings.validate();
}

test "network settings: state round-trips through sorted libtorrent-named bencode" {
    var settings: Settings = .{};
    const state = "d8:settingsd15:active_checkingi2e15:allow_i2p_mixedi1e" ++
        "17:allowed_enc_leveli2e12:i2p_hostname9:localhost8:i2p_porti7657e" ++
        "13:in_enc_policyi2e14:out_enc_policyi0e10:prefer_rc4i1e" ++
        "14:proxy_hostname9:127.0.0.114:proxy_password6:secret10:proxy_porti1080e" ++
        "10:proxy_typei3e14:proxy_username5:alice10:ssl_listeni4434e7:unknowni5eee";
    settings = try decode(state, &settings);
    try std.testing.expectEqual(mse_policy.Policy.forced, settings.encryption.out_policy);
    try std.testing.expectEqual(mse_policy.Policy.disabled, settings.encryption.in_policy);
    try std.testing.expectEqual(mse_policy.Level.rc4, settings.encryption.allowed_level);
    const config = settings.proxy_config().?;
    try std.testing.expectEqual(proxy.policy.Kind.socks5, config.policy.kind);
    try std.testing.expectEqual(@as(u16, 1080), config.address.getPort());
    try std.testing.expectEqualStrings("alice", config.credentials.?.username);
    try std.testing.expect(!settings.exposure().dht);
    try std.testing.expect(!settings.exposure().incoming_peers);
    try std.testing.expectEqual(@as(u16, 7657), settings.i2p.bridge.?.getPort());
    try std.testing.expectEqual(@as(u8, 2), settings.active_checking);
    var output: [settings_bytes_max]u8 = undefined;
    const encoded = try encode(&settings, &output);
    var nodes: [state_nodes_max]bencode.Node = undefined;
    _ = try bencode.parse_with_buffer(encoded, &nodes, .{});
    const restored = try decode(encoded, &Settings{});
    try std.testing.expectEqualDeep(settings.encryption, restored.encryption);
    try std.testing.expectEqual(settings.proxy.kind, restored.proxy.kind);
    try std.testing.expectEqualStrings("secret", restored.proxy_config().?.credentials.?.password);
    try std.testing.expectEqual(settings.i2p.allow_mixed, restored.i2p.allow_mixed);
    try std.testing.expect(restored.i2p.bridge.?.eql(&settings.i2p.bridge.?));
    try std.testing.expectEqual(@as(u16, 4434), restored.ssl_listen_port);
    try std.testing.expectEqual(@as(u8, 2), restored.active_checking);
}

test "network settings: queue and alert settings round-trip under libtorrent names" {
    var settings: Settings = .{};
    try std.testing.expectEqual(@as(i32, 3), settings.queue.active_downloads);
    try std.testing.expectEqual(@as(i32, 200), settings.queue.share_ratio_limit);
    try std.testing.expectEqual(alerts.mask_default, settings.alert_mask);
    const state = "d8:settingsd16:active_downloadsi1e12:active_limiti-1e12:active_seedsi0e" ++
        "10:alert_maski33550207e16:alert_queue_sizei8e24:dont_count_slow_torrentsi0e" ++
        "15:seed_time_limiti60e21:seed_time_ratio_limiti-1e17:share_ratio_limiti150eee";
    settings = try decode(state, &settings);
    try std.testing.expectEqual(@as(i32, 1), settings.queue.active_downloads);
    try std.testing.expectEqual(queue.unlimited, settings.queue.active_limit);
    try std.testing.expect(!settings.queue.dont_count_slow_torrents);
    try std.testing.expectEqual(@as(u32, 8), settings.alert_queue_size);
    var output: [settings_bytes_max]u8 = undefined;
    const restored = try decode(try encode(&settings, &output), &Settings{});
    try std.testing.expectEqualDeep(settings.queue, restored.queue);
    try std.testing.expectEqual(settings.alert_mask, restored.alert_mask);
    try std.testing.expectEqual(settings.alert_queue_size, restored.alert_queue_size);
    const current: Settings = .{};
    try std.testing.expectError(error.InvalidQueueSettings, decode(
        "d12:active_seedsi-2ee",
        &current,
    ));
    try std.testing.expectError(error.InvalidAlertQueueSize, decode(
        "d16:alert_queue_sizei0ee",
        &current,
    ));
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d10:alert_maski4294967295ee",
        &current,
    ));
}

test "network settings: storage settings round-trip under libtorrent names" {
    var settings: Settings = .{};
    try std.testing.expectEqual(files.file_pool_size_default, settings.storage.file_pool_size);
    try std.testing.expectEqual(StorageMode.sparse, settings.storage.storage_mode);
    const state = "d8:settingsd14:file_pool_sizei8e14:files_capacityi2048e" ++
        "12:storage_modei0e13:use_part_filei1eee";
    settings = try decode(state, &settings);
    try std.testing.expectEqual(@as(u32, 8), settings.storage.file_pool_size);
    try std.testing.expectEqual(@as(u32, 2048), settings.storage.files_capacity);
    try std.testing.expectEqual(StorageMode.allocate, settings.storage.storage_mode);
    try std.testing.expect(settings.storage.use_part_file);
    var output: [settings_bytes_max]u8 = undefined;
    const restored = try decode(try encode(&settings, &output), &Settings{});
    try std.testing.expectEqualDeep(settings.storage, restored.storage);
    const current: Settings = .{};
    try std.testing.expectError(error.InvalidStorageSettings, decode(
        "d14:file_pool_sizei0ee",
        &current,
    ));
    try std.testing.expectError(error.InvalidStorageSettings, decode(
        "d14:files_capacityi0ee",
        &current,
    ));
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d12:storage_modei2ee",
        &current,
    ));
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d13:use_part_filei2ee",
        &current,
    ));
}

test "network settings: untrusted state is rejected with explicit errors" {
    const current: Settings = .{};
    try std.testing.expectError(error.InvalidSessionState, decode("i1e", &current));
    const bad_policy = "d14:out_enc_policyi9ee";
    try std.testing.expectError(error.InvalidSessionState, decode(bad_policy, &current));
    try std.testing.expectError(error.InvalidSessionState, decode("d10:prefer_rc4i2ee", &current));
    try std.testing.expectError(error.InvalidSessionState, decode("d10:ssl_listen1:xe", &current));
    try std.testing.expectError(error.ProxyTypeUnsupported, decode("d10:proxy_typei6ee", &current));
    try std.testing.expectError(
        error.ProxyHostnameUnsupported,
        decode("d14:proxy_hostname5:a_com10:proxy_porti1e10:proxy_typei2ee", &current),
    );
    try std.testing.expectError(error.InvalidProxyAddress, decode("d10:proxy_typei2ee", &current));
    try std.testing.expectError(error.InvalidCheckQueueLimit, decode(
        "d15:active_checkingi0ee",
        &current,
    ));
    try std.testing.expectError(error.InvalidSessionState, decode("d8:settingsi1ee", &current));
    var long_name: [22 + 256 + 1]u8 = undefined;
    @memcpy(long_name[0..22], "d14:proxy_username256:");
    @memset(long_name[22..278], 'u');
    long_name[278] = 'e';
    try std.testing.expectError(error.InvalidSessionState, decode(&long_name, &current));
    try std.testing.expectError(error.InvalidSessionState, decode("d", &current));
}

test "network settings: DHT settings and dht state round-trip under libtorrent names" {
    var settings: Settings = .{};
    try std.testing.expect(settings.dht.enabled);
    try std.testing.expectEqual(@as(u32, 8000), settings.dht.node.upload_rate_limit);
    const state = "d8:settingsd21:dht_announce_intervali60e19:dht_block_ratelimiti9e" ++
        "19:dht_bootstrap_nodes14:127.0.0.1:700017:dht_max_dht_itemsi7e" ++
        "19:dht_max_peers_replyi50e16:dht_max_torrentsi9e13:dht_read_onlyi1e" ++
        "21:dht_upload_rate_limiti0e10:enable_dhti0eee";
    settings = try decode(state, &settings);
    try std.testing.expect(!settings.dht.enabled and settings.dht.read_only);
    try std.testing.expectEqual(@as(u32, 60000), settings.dht.node.announce_interval_ms);
    try std.testing.expectEqualStrings("127.0.0.1:7000", settings.dht.bootstrap_text());
    const output = try std.testing.allocator.alloc(u8, state_bytes_max);
    defer std.testing.allocator.free(output);
    const dht_state = "d7:node-id20:aaaaaaaaaaaaaaaaaaaae";
    const encoded = try encode_state(&settings, dht_state, output);
    try std.testing.expect(std.mem.startsWith(u8, encoded, "d9:dht stated7:node-id20:"));
    const restored = try decode(encoded, &Settings{});
    try std.testing.expectEqualDeep(settings.dht, restored.dht);
    try std.testing.expectEqualStrings(dht_state, (try decode_dht_state(encoded)).?);
    try std.testing.expect(try decode_dht_state(state) == null);
    const current: Settings = .{};
    try std.testing.expectError(error.InvalidDhtState, decode_dht_state("d9:dht statei1ee"));
    const short_id = "d9:dht stated7:node-id1:xee";
    try std.testing.expectError(error.InvalidDhtState, decode_dht_state(short_id));
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d21:dht_announce_intervali0ee",
        &current,
    ));
    try std.testing.expectError(error.InvalidDhtSettings, decode(
        "d16:dht_max_torrentsi4096ee",
        &current,
    ));
    try std.testing.expectError(error.InvalidDhtRouter, decode(
        "d19:dht_bootstrap_nodes3:abce",
        &current,
    ));
}

test "network settings: fail-closed transfer exposure under a required proxy" {
    var settings: Settings = .{};
    settings.proxy.kind = .socks5;
    settings.proxy.address = .{ .ip4 = .loopback(1080) };
    try std.testing.expectError(error.ProxyExposureDenied, validate_transfer(&settings, .{
        .transport_utp = true,
        .dht = false,
    }));
    try std.testing.expectError(error.ProxyExposureDenied, validate_transfer(&settings, .{
        .transport_utp = false,
        .dht = true,
    }));
    try std.testing.expectError(error.ProxyExposureDenied, validate_transfer(&settings, .{
        .transport_utp = false,
        .dht = false,
        .incoming = true,
    }));
    try validate_transfer(&settings, .{ .transport_utp = false, .dht = false });
    settings.encryption.out_policy = .forced;
    settings.proxy.kind = .none;
    try validate_transfer(&settings, .{ .transport_utp = true, .dht = false });
}

test "network settings: tracker settings round-trip under libtorrent names" {
    var settings: Settings = .{};
    try std.testing.expectEqual(@as(i32, 200), settings.tracker.num_want);
    try std.testing.expectEqual(@as(u32, 1000), settings.tracker.stop_timeout_ms());
    try std.testing.expect(!settings.tracker.local_tracker_discovery);
    try std.testing.expectEqual(@as(u32, 1800000), settings.tracker.scrape_interval_ms());
    try std.testing.expectEqual(@as(u32, 300), settings.tracker.min_announce_interval_s);
    const disabled = try decode(
        "d8:settingsd20:auto_scrape_intervali0e21:min_announce_intervali0eee",
        &settings,
    );
    try std.testing.expectEqual(@as(u32, 0), disabled.tracker.scrape_interval_ms());
    try std.testing.expectEqual(@as(u32, 0), disabled.tracker.min_announce_interval_s);
    const state = "d8:settingsd11:announce_ip8:10.0.0.721:announce_to_all_tiersi1e" ++
        "24:announce_to_all_trackersi1e20:auto_scrape_intervali120e" ++
        "21:min_announce_intervali30e8:num_wanti50e20:stop_tracker_timeouti3e" ++
        "26:zt_local_tracker_discoveryi1eee";
    settings = try decode(state, &settings);
    try std.testing.expect(settings.tracker.announce_to_all_tiers);
    try std.testing.expect(settings.tracker.announce_to_all_trackers);
    try std.testing.expectEqual(@as(u32, 120000), settings.tracker.scrape_interval_ms());
    try std.testing.expectEqual(@as(i32, 50), settings.tracker.num_want);
    try std.testing.expectEqual(@as(u32, 3000), settings.tracker.stop_timeout_ms());
    try std.testing.expect(settings.tracker.local_tracker_discovery);
    const parameters = settings.tracker.address_parameters();
    try std.testing.expectEqualSlices(u8, &.{ 10, 0, 0, 7 }, &parameters.ipv4.?);
    var output: [settings_bytes_max]u8 = undefined;
    const restored = try decode(try encode(&settings, &output), &Settings{});
    try std.testing.expectEqualDeep(settings.tracker, restored.tracker);
    const current: Settings = .{};
    for ([_][]const u8{
        "d20:auto_scrape_intervali59ee",
        "d8:num_wanti-1ee",
        "d20:stop_tracker_timeouti61ee",
        "d11:announce_ip4:hoste",
    }) |invalid| try std.testing.expectError(error.InvalidTrackerSettings, decode(
        invalid,
        &current,
    ));
}

test "network settings: max_metadata_size and local tracker DNS round-trip and bound" {
    var settings: Settings = .{};
    try std.testing.expectEqual(max_metadata_size_default, settings.max_metadata_size);
    const state = "d8:settingsd17:max_metadata_sizei2097152e" ++
        "20:zt_local_tracker_dns14:127.0.0.1:5353ee";
    settings = try decode(state, &settings);
    try std.testing.expectEqual(@as(u32, 2 * 1024 * 1024), settings.max_metadata_size);
    try std.testing.expectEqual(@as(u16, 5353), settings.tracker.local_tracker_dns.?.getPort());
    var output: [settings_bytes_max]u8 = undefined;
    const restored = try decode(try encode(&settings, &output), &Settings{});
    try std.testing.expectEqual(settings.max_metadata_size, restored.max_metadata_size);
    const dns = settings.tracker.local_tracker_dns.?;
    try std.testing.expect(restored.tracker.local_tracker_dns.?.eql(&dns));
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d17:max_metadata_sizei33554433ee",
        &Settings{},
    ));
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d17:max_metadata_sizei1ee",
        &Settings{},
    ));
    try std.testing.expectError(error.InvalidTrackerSettings, decode(
        "d20:zt_local_tracker_dns11:127.0.0.1:0e",
        &Settings{},
    ));
}

test "network settings: peer address and tracker filter flags round-trip with libtorrent defaults" {
    const defaults: Settings = .{};
    try std.testing.expect(!defaults.allow_multiple_connections_per_ip);
    try std.testing.expect(defaults.apply_ip_filter_to_trackers);
    const state = "d8:settingsd33:allow_multiple_connections_per_ipi1e" ++
        "27:apply_ip_filter_to_trackersi0eee";
    const decoded = try decode(state, &defaults);
    try std.testing.expect(decoded.allow_multiple_connections_per_ip);
    try std.testing.expect(!decoded.apply_ip_filter_to_trackers);
    var output: [settings_bytes_max]u8 = undefined;
    const encoded = try encode(&decoded, &output);
    const needle = "33:allow_multiple_connections_per_ipi1e";
    try std.testing.expect(std.mem.indexOf(u8, encoded, needle) != null);
    const restored = try decode(encoded, &defaults);
    try std.testing.expect(restored.allow_multiple_connections_per_ip);
    try std.testing.expect(!restored.apply_ip_filter_to_trackers);
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d8:settingsd27:apply_ip_filter_to_trackersi2eee",
        &defaults,
    ));
}

test "network settings: SSRF switches keep libtorrent defaults and round-trip by name" {
    const defaults: Settings = .{};
    try std.testing.expect(defaults.ssrf_mitigation);
    try std.testing.expect(!defaults.allow_local_web_seeds);
    var output: [settings_bytes_max]u8 = undefined;
    const default_encoded = try encode(&defaults, &output);
    for ([_][]const u8{ "15:ssrf_mitigationi1e", "21:allow_local_web_seedsi0e" }) |needle|
        try std.testing.expect(std.mem.indexOf(u8, default_encoded, needle) != null);
    const state = "d8:settingsd21:allow_local_web_seedsi1e15:ssrf_mitigationi0eee";
    const decoded = try decode(state, &defaults);
    try std.testing.expect(!decoded.ssrf_mitigation and decoded.allow_local_web_seeds);
    const restored = try decode(try encode(&decoded, &output), &defaults);
    try std.testing.expect(!restored.ssrf_mitigation and restored.allow_local_web_seeds);
    const unchanged = try decode("d8:settingsd8:num_wanti10eee", &decoded);
    try std.testing.expect(!unchanged.ssrf_mitigation and unchanged.allow_local_web_seeds);
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d8:settingsd15:ssrf_mitigationi2eee",
        &defaults,
    ));
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d8:settingsd21:allow_local_web_seeds1:1ee",
        &defaults,
    ));
}

test "network settings: port mapping switches default off and round-trip by name" {
    const defaults: Settings = .{};
    try std.testing.expect(!defaults.port_mapping_enabled());
    try std.testing.expect(defaults.port_mapping_ipv6);
    const state = "d8:settingsd13:enable_natpmpi1e11:enable_upnpi1e" ++
        "13:zt_enable_pcpi1e20:zt_port_mapping_ipv6i0eee";
    const decoded = try decode(state, &defaults);
    try std.testing.expect(decoded.enable_natpmp and decoded.enable_upnp and decoded.enable_pcp);
    try std.testing.expect(!decoded.port_mapping_ipv6);
    var output: [settings_bytes_max]u8 = undefined;
    const encoded = try encode(&decoded, &output);
    var nodes: [state_nodes_max]bencode.Node = undefined;
    _ = try bencode.parse_with_buffer(encoded, &nodes, .{});
    const restored = try decode(encoded, &defaults);
    try std.testing.expect(restored.enable_natpmp and restored.enable_upnp);
    try std.testing.expect(restored.enable_pcp and !restored.port_mapping_ipv6);
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d8:settingsd13:enable_natpmpi2eee",
        &defaults,
    ));
}

test "network settings: proxy hostnames persist unresolved until the engine resolves them" {
    const current: Settings = .{};
    const named = try decode(
        "d14:proxy_hostname13:proxy.example10:proxy_porti1080e10:proxy_typei2ee",
        &current,
    );
    try std.testing.expectEqualStrings("proxy.example", named.proxy.hostname().?);
    try std.testing.expectEqual(@as(u16, 1080), named.proxy.address.getPort());
    var output: [settings_bytes_max]u8 = undefined;
    const encoded = try encode(&named, &output);
    const field = "14:proxy_hostname13:proxy.example";
    try std.testing.expect(std.mem.indexOf(u8, encoded, field) != null);
    const restored = try decode(encoded, &current);
    try std.testing.expect(same_proxy(&named.proxy, &restored.proxy));
    const literal = try decode("d14:proxy_hostname9:127.0.0.1e", &named);
    try std.testing.expect(literal.proxy.hostname() == null);
    try std.testing.expect(!same_proxy(&named.proxy, &literal.proxy));
    const port_only = try decode("d10:proxy_porti9050ee", &named);
    try std.testing.expectEqualStrings("proxy.example", port_only.proxy.hostname().?);
    try std.testing.expectEqual(@as(u16, 9050), port_only.proxy.address.getPort());
}

test "network settings: swarm rate transport and DHT storage keys round-trip by libtorrent name" {
    const state = "d8:settingsd24:auto_manage_prefer_seedsi1e17:choking_algorithmi2e" ++
        "17:connections_limiti40e17:dht_item_lifetimei0e31:dht_max_infohashes_sample_counti5e" ++
        "13:dht_max_peersi9e30:dht_sample_infohashes_intervali600e" ++
        "19:download_rate_limiti50000e19:enable_incoming_tcpi0e10:enable_lsdi0e" ++
        "19:enable_outgoing_utpi0e21:max_out_request_queuei32e" ++
        "28:num_optimistic_unchoke_slotsi2e27:optimistic_unchoke_intervali45e" ++
        "20:peer_connect_timeouti12e18:request_queue_timei4e22:seed_choking_algorithmi2e" ++
        "19:seeding_piece_quotai6e19:send_redundant_havei0e16:unchoke_intervali20e" ++
        "19:unchoke_slots_limiti-1e17:upload_rate_limiti20000eee";
    const settings = try decode(state, &Settings{});
    try std.testing.expect(settings.queue.auto_manage_prefer_seeds);
    try std.testing.expectEqual(choker.Algorithm.rate_based, settings.swarm.choking_algorithm);
    try std.testing.expectEqual(
        choker.SeedAlgorithm.anti_leech,
        settings.swarm.seed_choking_algorithm,
    );
    try std.testing.expectEqual(@as(i32, -1), settings.swarm.unchoke_slots_limit);
    try std.testing.expectEqual(@as(u32, 12), settings.swarm.peer_connect_timeout_s);
    try std.testing.expectEqual(@as(i32, 20000), settings.rates.upload_rate_limit);
    try std.testing.expect(!settings.transports.enable_incoming_tcp);
    try std.testing.expect(!settings.transports.enable_lsd);
    try std.testing.expect(settings.transports.enable_incoming_utp);
    const forever: u64 = std.math.maxInt(u64);
    try std.testing.expectEqual(forever, settings.dht.node.item_lifetime_ms());
    try std.testing.expectEqual(@as(u8, 5), settings.dht.node.samples_limit());
    try std.testing.expectEqual(@as(u8, 9), settings.dht.node.peers_per_hash_limit());
    var output: [settings_bytes_max]u8 = undefined;
    const encoded = try encode(&settings, &output);
    var nodes: [state_nodes_max]bencode.Node = undefined;
    _ = try bencode.parse_with_buffer(encoded, &nodes, .{});
    const restored = try decode(encoded, &Settings{});
    try std.testing.expectEqualDeep(settings.swarm, restored.swarm);
    try std.testing.expectEqualDeep(settings.rates, restored.rates);
    try std.testing.expectEqualDeep(settings.transports, restored.transports);
    try std.testing.expectEqualDeep(settings.dht.node, restored.dht.node);
    try std.testing.expectEqualDeep(settings.queue, restored.queue);
}

test "network settings: hostile swarm rate and DHT values are rejected explicitly" {
    const current: Settings = .{};
    for ([_][]const u8{
        "d17:choking_algorithmi1ee",
        "d22:seed_choking_algorithmi3ee",
        "d19:send_redundant_havei2ee",
    }) |state| try std.testing.expectError(error.InvalidSessionState, decode(state, &current));
    for ([_][]const u8{
        "d20:peer_connect_timeouti61ee",
        "d19:unchoke_slots_limiti-2ee",
        "d16:unchoke_intervali0ee",
        "d17:connections_limiti0ee",
    }) |state| try std.testing.expectError(error.InvalidSwarmSettings, decode(state, &current));
    try std.testing.expectError(
        error.InvalidRateLimit,
        decode("d17:upload_rate_limiti-1ee", &current),
    );
    try std.testing.expectError(
        error.InvalidDhtSettings,
        decode("d30:dht_sample_infohashes_intervali21601ee", &current),
    );
}

test "network settings: every default key fits the bounded settings document" {
    var output: [settings_bytes_max]u8 = undefined;
    const encoded = try encode(&Settings{}, &output);
    var nodes: [state_nodes_max]bencode.Node = undefined;
    const tree = try bencode.parse_with_buffer(encoded, &nodes, .{});
    const dict = tree.get(tree.root_index, "settings").?;
    try std.testing.expect(tree.get_node(dict).?.child_count < entries_max);
    const defaults: Settings = .{};
    const restored = try decode(encoded, &defaults);
    try std.testing.expectEqualDeep(defaults.swarm, restored.swarm);
    try std.testing.expectEqualDeep(defaults.rates, restored.rates);
    try std.testing.expectEqualDeep(defaults.transports, restored.transports);
    try std.testing.expectEqualDeep(defaults.queue, restored.queue);
    try std.testing.expectEqualDeep(defaults.dht.node, restored.dht.node);
}

test "network settings: disabled transports refuse matching transfers" {
    var settings: Settings = .{};
    try validate_transfer(&settings, .{
        .transport_tcp = true,
        .transport_utp = true,
        .dht = false,
    });
    settings.transports.enable_outgoing_utp = false;
    try std.testing.expectError(error.TransportDisabled, validate_transfer(&settings, .{
        .transport_utp = true,
        .dht = false,
    }));
    settings.transports = .{ .enable_outgoing_tcp = false };
    try std.testing.expectError(error.TransportDisabled, validate_transfer(&settings, .{
        .transport_tcp = true,
        .transport_utp = false,
        .dht = false,
    }));
    settings.transports = .{ .enable_incoming_tcp = false };
    try std.testing.expectError(error.TransportDisabled, validate_transfer(&settings, .{
        .transport_tcp = true,
        .transport_utp = false,
        .dht = false,
        .incoming = true,
    }));
    try validate_transfer(&settings, .{ .transport_utp = true, .dht = false, .incoming = true });
}

test "network settings: port mapping lease, gateway, DHT filter and I2P variance keys round-trip" {
    const state = "d8:settingsd19:apply_filter_to_dhti0e27:i2p_inbound_length_variancei-2e" ++
        "28:i2p_outbound_length_variancei3e14:natpmp_gateway10:10.0.0.138" ++
        "21:natpmp_lease_durationi600e17:share_mode_targeti5e" ++
        "19:upnp_lease_durationi1200eee";
    const settings = try decode(state, &Settings{});
    try std.testing.expect(!settings.apply_filter_to_dht);
    try std.testing.expectEqual(@as(i8, -2), settings.i2p.tunnel.inbound_length_variance);
    try std.testing.expectEqual(@as(i8, 3), settings.i2p.tunnel.outbound_length_variance);
    try std.testing.expectEqual(@as(u32, 600), settings.natpmp_lease_duration_s);
    try std.testing.expectEqual(@as(u32, 1200), settings.upnp_lease_duration_s);
    try std.testing.expectEqual(@as(u32, 5), settings.swarm.share_mode_target);
    const gateway: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 138 }, .port = 0 } };
    try std.testing.expect(settings.natpmp_gateway.?.eql(&gateway));
    var output: [settings_bytes_max]u8 = undefined;
    const restored = try decode(try encode(&settings, &output), &Settings{});
    try std.testing.expect(restored.natpmp_gateway.?.eql(&gateway));
    try std.testing.expectEqual(settings.upnp_lease_duration_s, restored.upnp_lease_duration_s);
    try std.testing.expectEqualDeep(settings.i2p.tunnel, restored.i2p.tunnel);
    const current: Settings = .{};
    try std.testing.expectError(error.InvalidPortMappingSettings, decode(
        "d14:natpmp_gateway7:gatewaye",
        &current,
    ));
    try std.testing.expectError(error.InvalidPortMappingSettings, decode(
        "d21:natpmp_lease_durationi0ee",
        &current,
    ));
    try std.testing.expectError(error.InvalidSessionState, decode(
        "d27:i2p_inbound_length_variancei8ee",
        &current,
    ));
}
