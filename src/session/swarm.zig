const std = @import("std");
const testing_module = @import("../io/testing.zig");
const testing_io = testing_module.io();
const SlowClock = testing_module.SlowClock;
const in_place = @import("../io/in_place.zig");
const transport_attempt = @import("../net/transport_attempt.zig");
const transfer_rates = @import("transfer_rates.zig");
const upload_rates = @import("upload_rates.zig");
const utp_address = @import("../net/utp/address.zig");
const Io = std.Io;
const incoming_seed = @import("incoming_seed.zig");
const incoming_tcp = @import("incoming_tcp.zig");
const incoming_peers = @import("incoming_peers.zig");
const tcp = @import("../net/tcp.zig");
const tcp_deadline = @import("../net/tcp_deadline.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const mse = @import("../net/mse/root.zig");
const proxy = @import("../net/proxy/root.zig");
const ssl_torrents = @import("ssl_torrents.zig");
const ip_filter_module = @import("../net/ip_filter_controller.zig");
const utp = @import("../net/utp/stream.zig");
const wire = @import("../peer/message.zig");
const request_window = @import("../peer/request_window.zig");
const queue_demand = @import("../peer/queue_demand.zig");
const queue_latency = @import("../peer/queue_latency.zig");
const peer_module = @import("../peer/state.zig");
const piece_module = @import("../torrent/piece.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const selection = @import("../torrent/selection.zig");
const file_policy = @import("file_policy.zig");
const swarm_policy = @import("swarm_policy.zig");
const stream_plan_module = @import("stream_plan.zig");
const scheduler_module = @import("../torrent/scheduler.zig");
const resume_module = @import("../storage/resume.zig");
const files_module = @import("../storage/files.zig");
const verified_files = @import("../storage/verified_files.zig");
const progress_module = @import("progress.zig");
const stream_module = @import("stream.zig");
const piece_controls = @import("piece_controls.zig");
const bencode = @import("../bencode.zig");
const extension = @import("../peer/extension.zig");
const metadata_service = @import("../peer/metadata_service.zig");
const metadata_message = @import("../peer/metadata.zig");
const handshake = @import("../peer/handshake.zig");
const pex = @import("../peer/pex.zig");
const pex_publish = @import("../peer/pex_publish.zig");
const fast = @import("../peer/fast.zig");
const smart_ban = @import("../peer/smart_ban.zig");
const tracker_exchange = @import("../peer/tracker_exchange.zig");
const candidates = @import("peer_candidates.zig");
const dial_control = @import("dial_control.zig");
const known_retry_delay_ms = @import("discovery.zig").known_retry_delay_ms;
const availability = @import("availability.zig");
const upload = @import("upload.zig");
const network_monitor = @import("seed_monitor.zig");
const peer_failure = @import("../net/peer_failure.zig");
const stage_module = @import("../storage/piece_stage.zig");
const staged_download = @import("staged_download.zig");
const webseed = @import("../webseed/root.zig");
const transfer_deadline = @import("transfer_deadline.zig");
const choker_module = @import("choker.zig");
const swarm_settings = @import("swarm_settings.zig");
const socket_options = @import("../net/socket_options.zig");
const rate_meter = @import("../peer/rate_meter.zig");
const share_mode = @import("share_mode.zig");
const block_picker = @import("../torrent/block_picker.zig");
const class_rates = @import("class_rates.zig");
const peer_classes = @import("peer_classes.zig");
const utp_mux = @import("../net/utp/multiplexer.zig");
const holepunch_module = @import("../peer/holepunch/root.zig");
const holepunch_driver = holepunch_module.driver;
const peer_hooks = @import("peer_hooks.zig");
const alerts = @import("alerts.zig");
const peer_stats = @import("peer_stats.zig");
const seed_handoff = @import("seed_handoff.zig");
const active_pool = @import("active_pool.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const download_peers = @import("download_peers.zig");
const resume_controls = @import("resume_controls.zig");
const swarm_core = @import("swarm_core.zig");
const piece_blocks = @import("piece_blocks.zig");
const memory_relief = @import("memory_relief.zig");
const receive_pace = @import("receive_pace.zig");
const queue_yield = @import("queue_yield.zig");
const late_blocks = @import("late_blocks.zig");
const stack_trim = @import("../io/stack_trim.zig");
const piece_stream = @import("piece_stream.zig");
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const piece_view = @import("../torrent/piece_view.zig");
const file_parts = @import("../storage/file_parts.zig");
const brief_lock = @import("../io/brief_lock.zig");
const job_pool = @import("../io/job_pool.zig");
const verify_queue = @import("verify_queue.zig");

pub const peers_capacity = scheduler_module.swarm_peers_max;
pub const peers_default = 8;
pub const peers_inline_max = download_peers.peers_inline_max;
pub const workers_max = peers_capacity;
pub const utp_transports_max = 8;
pub const piece_slots_max = scheduler_module.swarm_slots_max;

comptime {
    std.debug.assert(piece_controls.restore_pieces_max <= piece_slots_max);
}

pub const UnfinishedPiece = struct {
    piece_index: u32,
    blocks_count: u16,
    mask: [piece_controls.queue_blocks_max / 8]u8,

    pub fn finished(self: *const UnfinishedPiece, block_index: usize) bool {
        const bit = @as(u8, 0x80) >> @intCast(block_index % 8);
        return self.mask[block_index / 8] & bit != 0;
    }

    pub fn restorable(self: *const UnfinishedPiece, blocks_count: u32) bool {
        var count: u32 = 0;
        for (0..blocks_count) |index| count += @intFromBool(self.finished(index));
        return count != 0 and count != blocks_count;
    }
};
pub const staged_slots_max = 2;
pub const arena_bytes = 8 * 1024 * 1024;
const memory_slots_min = 2;
pub const peers_max = 128;
const poll_ms = 25;
const assisted_poll_ms = 1;
const read_free_min = wire.block_bytes_max;
const signal_wait_ms_max = 250;
pub const haves_per_turn_max = 8;
const refill_fraction = 8;
const advertise_wait_ms_max = 100;
const maintenance_wait_ms_max = 10;
const owned_depth_min = request_window.queue_depth_initial;
pub const local_pex_id = 2;
pub const local_dont_have_id = 3;
pub const local_holepunch_id = 4;
pub const local_tex_id = 5;
pub const tex_urls_per_send_max = 8;
pub const extension_nodes_max = 2048;
pub const holepunch_actions_max = holepunch_driver.actions_max;
const pex_interval_ms = 60000;
const pex_publish_bytes_max = 2048;
const slot_blocks_max = stage_module.blocks_max;
const ban_blocks_max = tcp.piece_bytes_max / wire.block_bytes_max;
const staged_bans_max = swarm_core.staged_bans_max;
const Picker = block_picker.Picker(.{
    .downloading_max = piece_slots_max,
    .blocks_max = slot_blocks_max,
});
const Scheduler = scheduler_module.SwarmScheduler;
const Availability = availability.SwarmWorkspace;
const Publication = pex_publish.SwarmPublication;

comptime {
    std.debug.assert(workers_max == pex_publish.swarm_contacts_max);
    std.debug.assert(workers_max == availability.swarm_workers_max);
    std.debug.assert(workers_max <= block_picker.peers_max);
    std.debug.assert(workers_max <= holepunch_driver.peers_max);
    std.debug.assert(tcp.pieces_max == availability.pieces_max);
    std.debug.assert(arena_bytes >= tcp.piece_bytes_max);
}

const incoming_bytes_max = receive_pace.read_bytes_max;
const outgoing_bytes_max = @max(wire.block_bytes_max + 13, metadata_service.output_bytes_max + 6);
const local_metadata_id = metadata_service.local_id;

const PeerMask = enum { advertised, claimable, needed, suppressed };
const peer_masks_len = std.enums.values(PeerMask).len;

pub const PeerWorkspace = struct {
    available: [tcp.pieces_max / 8]u8,
    masks: [peer_masks_len * tcp.pieces_max / 8]u8,
    pending: [request_window.queue_depth_max]?peer_module.Pending,
    incoming: [incoming_bytes_max]u8,
    extension_nodes: [extension_nodes_max]bencode.Node,
    frame: [wire.block_bytes_max + 13]u8,
    outgoing: [outgoing_bytes_max]u8,
    upload_block: [wire.block_bytes_max]u8,
    metadata_output: [metadata_service.output_bytes_max]u8,
    encryption: mse.duplex.Duplex,
};

pub const PeerSlot = struct {
    space: PeerWorkspace,
    share_mask: [tcp.pieces_max / 8]u8,
};
const PeerLayout = download_peers.Layout(PeerSlot);

pub const Workspace = struct {
    candidates: candidates.Pool,
    live_deadlines: [block_picker.deadlines_max]block_picker.Deadline,
    upload: upload.Workspace,
    availability: Availability,
    peers: [peers_inline_max]PeerWorkspace,
    transports: [utp_transports_max]utp.Workspace,
    inbound: [workers_max]incoming_tcp.Accepted,
    arena: [arena_bytes]u8,
    blocks: piece_blocks.Blocks,
    streams: piece_stream.Streams,
    stages: [staged_slots_max]stage_module.Workspace,
    picker: Picker,
    contributors: [piece_slots_max][ban_blocks_max]?smart_ban.PeerKey,
    excluded: [tcp.pieces_max / 8]u8,
    suggested: [tcp.pieces_max / 8]u8,
    verified: [tcp.pieces_max / 8]u8,
    wanted: [tcp.pieces_max / 8]u8,
    required: [tcp.pieces_max / 8]u8,
    urgent: [tcp.pieces_max / 8]u8,
    priorities: [tcp.pieces_max]u8,
    storage: files_module.Workspace,
    trackers: TrackerExchange,
    smart_ban: smart_ban.SmartBan,
    trust: swarm_core.Trust,
    restored: piece_controls.RestoredBlocks,
    share_allowed: [tcp.pieces_max / 8]u8,
    share_masks: [peers_inline_max][tcp.pieces_max / 8]u8,
    holepunch: holepunch_driver.Driver,
    live_priorities: [tcp.pieces_max]u8,
    live_wanted: [tcp.pieces_max / 8]u8,
    live_queue: [piece_slots_max]piece_controls.QueueEntry,
    unfinished: [piece_slots_max]UnfinishedPiece,

    pub fn scratch_piece(self: *Workspace) []u8 {
        return self.arena[0..tcp.piece_bytes_max];
    }

    pub fn exchanged_trackers(self: *Workspace) *TrackerExchange {
        return &self.trackers;
    }
};

pub const TrackerExchange = struct {
    const LocalHosts = enum(u8) { inherited, refused, allowed, _ };

    mutex: Io.Mutex = .init,
    list: tracker_exchange.List = .{},
    local_hosts: std.atomic.Value(LocalHosts) = .init(.inherited),

    pub fn reset(self: *TrackerExchange) void {
        self.* = .{};
    }

    pub fn allow_local_hosts(self: *TrackerExchange, allowed: bool) void {
        self.local_hosts.store(if (allowed) .allowed else .refused, .release);
    }

    fn guarded(self: *TrackerExchange) *tracker_exchange.List {
        switch (self.local_hosts.load(.acquire)) {
            .refused => self.list.local_hosts_allowed = false,
            .allowed => self.list.local_hosts_allowed = true,
            else => {},
        }
        return &self.list;
    }

    pub fn record_contacted(self: *TrackerExchange, io: Io, url: []const u8) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const list = self.guarded();
        const index = try list.add_local(url);
        list.contacted.set(index);
    }

    pub fn snapshot(self: *TrackerExchange, io: Io, output: *tracker_exchange.List) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        output.* = self.guarded().*;
    }

    pub fn merge(
        self: *TrackerExchange,
        io: Io,
        urls: []const []const u8,
    ) !tracker_exchange.MergeResult {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        return self.guarded().merge(.{ .private_torrent = false }, urls);
    }

    fn collect(
        self: *TrackerExchange,
        io: Io,
        sent: *tracker_exchange.SentSet,
        output: [][]const u8,
        payload: []u8,
    ) ![]const u8 {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const urls = self.guarded().collect_sendable(sent, output);
        if (urls.len == 0) return payload[0..0];
        return tracker_exchange.encode(urls, payload);
    }
};

pub const Webseeds = struct {
    catalog: *webseed.catalog.Catalog,
    workspace: *webseed.Workspace,
    stage: *stage_module.Stage,
    addresses: []const Io.net.IpAddress,
    route: webseed.client.Route,
    metadata_authenticated: bool,
    tls_root_der: []const u8 = &.{},
    timeout_ms: u32 = 3000,
    connections_max: u32 = 1,
    owner: ?*@import("webseed_sources.zig").Sources = null,

    pub fn refresh(self: Webseeds, io: Io) bool {
        const owner = self.owner orelse return false;
        if (!owner.pending()) return false;
        const report = owner.sync(io) catch |err| {
            if (err == error.Canceled) io.recancel();
            return false;
        };
        return report.added != 0;
    }
};

pub const Options = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    encryption: mse.policy.Settings = .{},
    proxy: ?proxy.Config = null,
    priority_address: ?Io.net.IpAddress = null,
    tracker_exchange: ?*TrackerExchange = null,
    webseeds: ?Webseeds = null,
    incoming_seed: ?*incoming_seed.Manager = null,
    inbound: ?incoming_tcp.Inbound = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    policy: ?*file_policy.Controller = null,
    policy_timeout_ms: u32 = 30000,
    selected_files: ?u64 = null,
    selected_set: ?[]const u64 = null,
    storage: files_module.Storage,
    peers: []const Io.net.IpAddress,
    peer_id: [20]u8,
    deadline_ms: i64,
    peer_timeout_ms: u32,
    start_index: usize = 0,
    progress: ?*progress_module.Progress = null,
    live: ?*stream_module.Live = null,
    network: ?*network_monitor.Monitor = null,
    choking: choker_module.Config = .{},
    request_queue_time_ms: u32 = request_window.request_queue_time_ms_default,
    max_out_request_queue: u32 = request_window.queue_depth_default,
    send_redundant_have: bool = true,
    settings_live: ?swarm_settings.Subscription = null,
    timeouts: swarm_settings.PeerTimeouts = .{},
    peer_list_max: u8 = candidates.peers_max,
    pex_source_max: u8 = candidates.source_peers_max,
    client_version: extension.ClientVersion = .{},
    socket: socket_options.Options = .{},
    share_mode: ?ShareMode = null,
    peers_max: u8 = peers_default,
    class_limiter: ?*class_rates.Limiter = null,
    verified_pieces: ?[]const u8 = null,
    holepunch: ?Holepunch = null,
    pex: bool = true,
    piece_deadlines: []const block_picker.Deadline = &.{},
    sequential: bool = false,
    alert_sink: ?*const alerts.Sink = null,
    peer_stats: ?*peer_stats.Table = null,
    upload_mode: ?*const std.atomic.Value(bool) = null,
    allow_multiple_connections_per_ip: bool = true,
    handoff: ?*seed_handoff.Stash = null,
    return_when_whole: bool = false,
    ssl_route: ?ssl_torrents.PeerRoute = null,
    utp_relay: ?*utp_mux.Multiplexer = null,
    utp_tuning: ?*utp_mux.TuningSource = null,
    upload_requests_max: u32 = upload_rates.requests_max,
    peer_memory: ?download_peers.Arena = null,
    bans: ?*resume_controls.Bans = null,
    dialing: ?Dialing = null,
    jobs: ?*job_pool.Pool = null,
};

pub const Dialing = struct {
    control: *dial_control.Control,
    peer_list: ?candidates.Retained = null,
    connect_boost: u32 = 0,
};

pub fn require_utp_dial(proxy_config: ?proxy.Config, relay: ?*utp_mux.Multiplexer) !void {
    if (relay != null and proxy.exposure(proxy_config).relayed_utp) return;
    try tcp_peer.require_utp_route(proxy_config);
}

pub const Holepunch = struct {
    multiplexer: ?*utp_mux.Multiplexer = null,
    self_endpoints: []const Io.net.IpAddress = &.{},
    accept_unsolicited_connect: bool = true,
};

pub const ShareMode = struct { ratio_target: u32 = share_mode.ratio_target_default };

const Result = struct { worker: u8, failure: ?anyerror };
const Advertisement = swarm_core.Advertisement;
const Completion = union(enum) {
    worker: Result,
    pex: void,
    policy: void,
    expiry: void,
    peers: void,
    dial: void,
    inbound: void,
    tick: void,
};
const Parked = struct { accepted: incoming_tcp.Accepted, expires_ms: i64 };
const Identified = enum { keep, drop };
const Identity = struct { peer_id: [20]u8, address: Io.net.IpAddress };
const Epoch = enum { completed, policy };
const Select = Io.Select(Completion);
const Dial = struct { address: Io.net.IpAddress, deadline_ms: u64 };
const Writing = struct {
    slot: u8,
    block: block_picker.Block,
    piece_length_bytes: u32,
    worker: u8 = 0,
    stored_block: u16 = 0,
};
const VerifyQueue = verify_queue.Queue(Writing);
const PickRequest = struct {
    offered: []const u8,
    suggested: ?u32 = null,
    depth: usize = 0,
    reach: ?late_blocks.Reach = null,
    output: []block_picker.Block,
};
const Picked = struct { blocks: []const block_picker.Block, busy: bool };
const HolepunchAction = holepunch_driver.Action;

const Shared = struct {
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
    scheduler: Scheduler,
    mutex: Io.Mutex = .init,
    upload_mutex: Io.Mutex = .init,
    commit_mutex: Io.Mutex = .init,
    handover: piece_stream.Handover = .{},
    failure: ?anyerror = null,
    assigned: [workers_max]?u8 = @splat(null),
    boost: dial_control.Boost = .{},
    candidates_loaded: bool = false,
    completion_queue: ?*Io.Queue(Completion) = null,
    peer_revision: u64 = 0,
    block_received: bool = false,
    webseed_cursor: u32 = 0,
    active_webseed: u32 = 0,
    pex_notice_pending: bool = false,
    dial_notice_pending: bool = false,
    published: Publication.View = .{},
    published_ready: [workers_max]bool = @splat(true),
    published_listening: [workers_max]bool = @splat(true),
    published_generation: std.atomic.Value(u64) = .init(0),
    policy_state: swarm_policy.State = .{},
    streams: ?stream_plan_module.Plan = null,
    policy_interrupt: std.atomic.Value(bool) = .init(false),
    connected_addresses: [workers_max]?Io.net.IpAddress = @splat(null),
    evict: [workers_max]std.atomic.Value(bool) = @splat(.init(false)),
    budget_held: [workers_max]bool = @splat(false),
    core: swarm_core.SwarmCore = .{},
    external_learned: bool = false,
    choker: choker_module.Choker = choker_module.Choker.default,
    uploaded_bytes: u64 = 0,
    remote_seed: [workers_max]bool = @splat(false),
    unchoke_bypass: [workers_max]bool = @splat(false),
    share_random: u64 = 0x5eed,
    pe_support: tcp_peer.PeSupport = .{},
    slots_active: u8 = 1,
    queue_demand: queue_demand.Demand = .{},
    staged: bool = false,
    verifying: VerifyQueue = .{},
    mismatched: [workers_max]std.atomic.Value(bool) = @splat(.init(false)),
    unfinished_len: u8 = 0,
    peer_refused: bool = false,
    stages: [staged_slots_max]?stage_module.Stage = @splat(null),
    stage_mutex: [staged_slots_max]Io.Mutex = @splat(.init),
    utp_used: [peers_capacity]bool = @splat(false),
    worker_transport: [workers_max]?u8 = @splat(null),
    holepunch_enabled: bool = false,
    holepunch_queue: [holepunch_actions_max]HolepunchAction = undefined,
    holepunch_len: usize = 0,
    dials: [holepunch_driver.attempts_max]?Dial = @splat(null),
    dial_target: [workers_max]?Dial = @splat(null),
    rarity_published_ms: i64 = 0,
    inbound: ?incoming_tcp.Inbound = null,
    listen_port: ?u16 = null,
    inbound_waiting: std.StaticBitSet(workers_max) = .empty,
    parked: ?Parked = null,
    incoming_worker: [workers_max]bool = @splat(false),
    remote_ids: [workers_max]?[20]u8 = @splat(null),
    connecting_since_ms: [workers_max]?i64 = @splat(null),
    leaving: std.StaticBitSet(workers_max) = .empty,
    inbound_admitted: u64 = 0,
    inbound_refused: u64 = 0,
    duplicates_closed: u64 = 0,
    live_sync: piece_controls.Sync = .{},
    stream_revision: std.atomic.Value(u64) = .init(0),
    arrivals: late_blocks.Arrivals = .{},
    streamed_ms: std.atomic.Value(i64) = .init(std.math.minInt(i64)),
    base_wanted: ?[]const u8 = null,

    const ChokeInput = swarm_core.ChokeInput;

    fn claim_space(self: *Shared, index: u8) !*PeerWorkspace {
        const arena = self.options.peer_memory orelse return &self.workspace.peers[index];
        return &(try PeerLayout.claim_peer(arena, index)).space;
    }

    fn share_bits(self: *Shared, index: u8) *[tcp.pieces_max / 8]u8 {
        const arena = self.options.peer_memory orelse return &self.workspace.share_masks[index];
        return &PeerLayout.peer(arena, index).share_mask;
    }

    fn peer_bitmaps(self: *Shared) []availability.Bitmap {
        const arena = self.options.peer_memory orelse
            return &self.workspace.availability.inline_peers;
        return PeerLayout.bitmaps(arena);
    }

    fn reset_availability(self: *Shared) !void {
        try self.workspace.availability.reset_with(self.scheduler.piece_count, self.peer_bitmaps());
    }

    fn hooks(self: *const Shared) peer_hooks.Hooks {
        return .{
            .alert_sink = self.options.alert_sink,
            .peer_stats = self.options.peer_stats,
            .bans = self.options.bans,
        };
    }

    pub fn publish_rarity(self: *Shared) !void {
        if (self.options.peer_stats == null) return;
        const time_ms = now_ms(self.io);
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (time_ms - self.rarity_published_ms < peer_hooks.update_interval_ms) return;
        self.rarity_published_ms = time_ms;
        const length = self.torrent.piece_count() / 8 +
            @intFromBool(self.torrent.piece_count() % 8 != 0);
        self.hooks().publish_rarity(
            self.io,
            self.workspace.availability.rarity(),
            self.workspace.verified[0..length],
        );
    }

    fn rtc_bridge(self: *Shared, address: Io.net.IpAddress) bool {
        const table = self.options.peer_stats orelse return false;
        return table.relay_expected(self.io, address);
    }

    fn peer_encryption(self: *Shared, state: *mse.duplex.Duplex) ?tcp_peer.Encryption {
        return tcp_peer.encryption_for(
            self.options.encryption,
            self.torrent.info_hash,
            state,
            &self.pe_support,
        );
    }

    fn choke_decision(self: *Shared, worker: u8, input: ChokeInput) !bool {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        self.uploaded_bytes +|= input.uploaded_bytes;
        self.remote_seed[worker] = input.remote_seed;
        try self.apply_live();
        if (self.unchoke_bypass[worker]) return input.interested;
        const time_ms: u64 = @intCast(@max(now_ms(self.io), 0));
        return swarm_core.choke_round(&self.choker, worker, input, time_ms);
    }

    fn peers_allowed(self: *const Shared) u8 {
        const live = self.options.live orelse return self.options.peers_max;
        return live.limits.connections_allowed(self.options.peers_max);
    }

    fn apply_live(self: *Shared) !void {
        if (self.options.live) |live| self.choker.set_uploads_cap(live.limits.uploads_cap());
        const subscription = if (self.options.settings_live) |*live| live else return;
        const values = subscription.poll(self.io) orelse return;
        const fields = subscription.fields;
        const options = &self.options;
        if (fields.choking) try self.choker.reconfigure(values.choking);
        if (fields.request_queue_time) {
            const time_ms = values.request_queue_time_ms;
            @atomicStore(u32, &options.request_queue_time_ms, time_ms, .release);
        }
        if (fields.max_out_request_queue) {
            const depth = values.max_out_request_queue;
            @atomicStore(u32, &options.max_out_request_queue, depth, .release);
        }
        if (fields.send_redundant_have) {
            const redundant = values.send_redundant_have;
            @atomicStore(bool, &options.send_redundant_have, redundant, .release);
        }
        if (fields.timeouts) self.store_timeouts(values.timeouts);
    }

    fn store_timeouts(self: *Shared, timeouts: swarm_settings.PeerTimeouts) void {
        const stored = &self.options.timeouts;
        inline for (@typeInfo(swarm_settings.PeerTimeouts).@"struct".field_names) |name|
            @atomicStore(u32, &@field(stored, name), @field(timeouts, name), .release);
    }

    fn handshake_finish_ms(self: *const Shared, attempt_finish_ms: i64) i64 {
        const handshake_ms = @atomicLoad(u32, &self.options.timeouts.handshake_ms, .acquire);
        if (handshake_ms == 0) return attempt_finish_ms;
        const candidate = @as(i96, now_ms(self.io)) + handshake_ms;
        return @intCast(@min(self.options.deadline_ms, candidate));
    }

    fn timeout_ms(self: *const Shared, comptime name: []const u8) u32 {
        const selected = @atomicLoad(u32, &@field(self.options.timeouts, name), .acquire);
        if (comptime std.mem.eql(u8, name, "inactivity_ms")) return selected;
        return swarm_settings.PeerTimeouts.fallback(selected, self.options.peer_timeout_ms);
    }

    fn request_queue_time_ms(self: *const Shared) u32 {
        return @atomicLoad(u32, &self.options.request_queue_time_ms, .acquire);
    }

    fn out_request_queue(self: *const Shared) u32 {
        return @atomicLoad(u32, &self.options.max_out_request_queue, .acquire);
    }

    fn redundant_have(self: *const Shared) bool {
        return @atomicLoad(bool, &self.options.send_redundant_have, .acquire);
    }

    fn choke_disconnect(self: *Shared, worker: u8) void {
        if (!self.choker.connected(worker)) return;
        self.choker.disconnect(worker, .{
            .now_ms = @max(self.choker.clock_ms, @as(u64, @intCast(@max(now_ms(self.io), 0)))),
            .seeding = false,
        }) catch |err| {
            if (self.failure == null) self.failure = err;
        };
    }

    fn notify_peers(context: *anyopaque, io: Io) void {
        const self: *Shared = @ptrCast(@alignCast(context));
        if (self.completion_queue) |queue| queue.putOneUncancelable(io, .{ .peers = {} }) catch {};
    }

    fn take_peers(self: *Shared) !void {
        const live = self.options.live orelse return;
        var addresses: [@import("peer_inbox.zig").peers_max]Io.net.IpAddress = undefined;
        const changed = try live.peers.copy_since(self.io, &self.peer_revision, &addresses);
        if (changed.len == 0) return;
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        var updated = self.workspace.candidates;
        for (changed) |address| try updated.retry_direct(address);
        self.workspace.candidates = updated;
    }

    fn take_candidate(self: *Shared, worker: usize) !?candidates.Entry {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const clock_ms = now_ms(self.io);
        if (self.options.dialing) |dialing| {
            self.workspace.candidates.dial_policy = dialing.control.read(self.io);
            self.workspace.candidates.clock_ms = clock_ms;
        }
        for (0..peers_max) |_| {
            const entry = self.workspace.candidates.next() orelse return null;
            if (!self.claim_dial_memory(@intCast(worker))) {
                self.workspace.candidates.requeue(entry.index);
                self.peer_refused = true;
                return error.ConcurrencyUnavailable;
            }
            if (self.options.dialing) |dialing| {
                if (!self.boost.grant(dialing.control, self.io, clock_ms)) {
                    self.workspace.candidates.records[entry.index].status = .queued;
                    return error.ConnectionCapacityExceeded;
                }
            }
            const record = self.workspace.candidates.records[entry.index];
            if (!self.options.transport_fallback and
                !compatible_candidate(self.options.transport, record))
            {
                self.workspace.candidates.finish(entry.index);
                continue;
            }
            self.assigned[worker] = entry.index;
            return entry;
        }
        return null;
    }

    fn claim_dial_memory(self: *Shared, worker: u8) bool {
        _ = self.claim_space(worker) catch return false;
        if (self.options.transport != .utp or self.options.ssl_route != null) return true;
        _ = self.take_transport(worker) catch return false;
        return true;
    }

    fn finish_candidate(self: *Shared, worker: u8, failure: ?anyerror) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const index = self.assigned[worker] orelse return error.InvalidPeerIndex;
        self.workspace.candidates.finish(index);
        self.assigned[worker] = null;
        self.clear_mismatched(worker);
        if (self.options.dialing == null) return;
        if (self.options.proxy != null or self.options.utp_relay != null) return;
        const err = failure orelse return;
        if (!dial_control.counts_as_failure(err)) return;
        self.workspace.candidates.record_failure(index, now_ms(self.io));
    }

    fn load_candidates(self: *Shared) !void {
        const pool = &self.workspace.candidates;
        const retained = if (self.options.dialing) |dialing| dialing.peer_list else null;
        const kept = if (retained) |list| list.load() else null;
        if (kept) |list| {
            pool.* = list.*;
            try pool.refill(self.options.peers, self.options.start_index);
        } else pool.* = try candidates.Pool.init(self.options.peers, self.options.start_index);
        if (self.options.dialing) |dialing| self.boost.remaining = dialing.connect_boost;
        if (self.options.priority_address) |local| pool.prioritize(local);
        pool.bans = self.options.bans;
        pool.records_limit = self.options.peer_list_max;
        pool.source_limit = self.options.pex_source_max;
        self.candidates_loaded = true;
    }

    fn store_candidates(self: *Shared) void {
        if (!self.candidates_loaded) return;
        const dialing = self.options.dialing orelse return;
        const list = dialing.peer_list orelse return;
        var retained = self.workspace.candidates;
        retained.reset_epoch();
        retained.bans = null;
        retained.priority_local = null;
        list.store(&retained);
    }

    fn admit_pex(self: *Shared, worker: u8, message: pex.Message) !void {
        const notify = notice: {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            self.holepunch_pex(worker, message);
            const source = self.assigned[worker] orelse break :notice false;
            const changed = try self.workspace.candidates.apply(source, message);
            if (!changed or self.pex_notice_pending) break :notice false;
            self.pex_notice_pending = true;
            break :notice true;
        };
        if (notify) {
            const queue = self.completion_queue orelse return error.InvalidPeerIndex;
            queue.putOneUncancelable(self.io, .{ .pex = {} }) catch {};
        }
    }

    fn holepunch_pex(self: *Shared, worker: u8, message: pex.Message) void {
        if (!self.holepunch_enabled) return;
        const driver = &self.workspace.holepunch;
        for (message.added) |contacts| for (0..contacts.count()) |index| {
            const peer = contacts.get(index) catch continue;
            driver.on_pex_peer(worker, peer.address, peer.flags) catch {};
        };
        for (message.dropped) |contacts| for (0..contacts.count()) |index| {
            const peer = contacts.get(index) catch continue;
            driver.on_pex_dropped(worker, peer.address);
        };
    }

    fn consume_notice(self: *Shared) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        self.pex_notice_pending = false;
    }

    fn connected(
        self: *Shared,
        worker: u8,
        address: Io.net.IpAddress,
        transport: tcp.Transport,
    ) !void {
        return self.connected_link(worker, address, .{ .utp = transport == .utp }, false);
    }

    fn connected_link(
        self: *Shared,
        worker: u8,
        address: Io.net.IpAddress,
        link: pex_publish.Link,
        awaiting_extensions: bool,
    ) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        self.published_ready[worker] = !awaiting_extensions;
        self.published_listening[worker] = !self.incoming_worker[worker];
        self.connected_addresses[worker] = address;
        if (self.holepunch_enabled) {
            const driver = &self.workspace.holepunch;
            driver.on_peer_connected(worker, address) catch {};
        }
        _ = self.published_generation.fetchAdd(1, .release);
        if (self.torrent.private_torrent) return;
        self.published.entries[worker] = if (publication_address(address)) |canonical|
            .{ .address = canonical, .flags = pex_publish.link_flags(link) }
        else
            null;
    }

    fn publication(self: *Shared, recipient: u8) !Publication.View {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        var snapshot: Publication.View = .{};
        const destination = self.published.entries[recipient] orelse return snapshot;
        for (self.published.entries, 0..) |entry, worker| {
            if (worker == recipient or !self.published_ready[worker]) continue;
            if (!self.published_listening[worker]) continue;
            const contact = entry orelse continue;
            if (contact.address.eql(&destination.address)) continue;
            if (candidates.local_address(contact.address) and
                !candidates.local_address(destination.address)) continue;
            if (published_before(snapshot.entries[0..worker], contact.address)) continue;
            snapshot.entries[worker] = contact;
        }
        return snapshot;
    }

    fn published_before(entries: []const ?pex_publish.Contact, address: Io.net.IpAddress) bool {
        for (entries) |entry| {
            const contact = entry orelse continue;
            if (contact.address.eql(&address)) return true;
        }
        return false;
    }

    fn next_advertisement(self: *Shared, advertised: []const u8) !?Advertisement {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const count = (try tcp.layout_for(self.torrent)).bitfield_bytes_len();
        if (advertised.len < count) return error.BufferTooSmall;
        return swarm_core.next_advertisement(self.workspace.verified[0..count], advertised);
    }

    fn copy_needed(self: *Shared, output: []u8) ![]const u8 {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const length = (try tcp.layout_for(self.torrent)).bitfield_bytes_len();
        if (output.len < length or self.scheduler.verified.len < length)
            return error.BufferTooSmall;
        const needed = output[0..length];
        for (needed, self.scheduler.verified[0..length], 0..) |*bits, verified, index| {
            const wanted: u8 = if (self.scheduler.wanted) |mask| mask[index] else 0xff;
            bits.* = wanted & ~verified;
        }
        return needed;
    }

    fn piece_needed(self: *Shared, index: u32) !bool {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (index >= self.scheduler.piece_count) return error.InvalidPieceIndex;
        if (resume_module.has_piece(self.scheduler.verified, index)) return false;
        const wanted = self.scheduler.wanted orelse return true;
        return resume_module.has_piece(wanted, index);
    }

    fn tracker_book(self: *Shared) *TrackerExchange {
        return self.options.tracker_exchange orelse &self.workspace.trackers;
    }

    fn learn_external(self: *Shared, address: Io.net.IpAddress) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.external_learned) return;
        self.external_learned = true;
        self.workspace.candidates.prioritize(address);
    }

    fn consider_eviction(self: *Shared) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const local = self.workspace.candidates.priority_local orelse return;
        const candidate = self.workspace.candidates.peek() orelse return;
        const record = self.workspace.candidates.records[candidate.index];
        if (!self.options.transport_fallback and
            !compatible_candidate(self.options.transport, record)) return;
        const limit = self.options.peers_max;
        const worker = candidates.eviction_target(
            local,
            self.connected_addresses[0..limit],
            candidate.address,
        ) orelse return;
        self.evict[worker].store(true, .release);
    }

    fn hash_passed(self: *Shared, index: u32, bytes: piece_view.View) !void {
        var banned: [smart_ban.blocks_max]Io.net.IpAddress = undefined;
        var count: usize = 0;
        {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            var keys: [smart_ban.blocks_max]smart_ban.PeerKey = undefined;
            const culprits = try self.workspace.smart_ban.hash_passed(index, bytes, &keys);
            for (culprits) |key| {
                const candidate = self.workspace.candidates.key_index(key) orelse continue;
                banned[count] = try self.workspace.candidates.ban(candidate);
                self.evict_candidate(candidate, null);
                count += 1;
            }
        }
        for (banned[0..count]) |address| self.hooks().banned(self.io, address);
    }

    fn evict_candidate(self: *Shared, candidate: u8, keep: ?u8) void {
        for (self.assigned, 0..) |assigned, worker| {
            if (assigned != candidate) continue;
            if (keep) |kept| if (worker == kept) continue;
            self.evict[worker].store(true, .release);
        }
    }

    fn upload_block(
        self: *Shared,
        request: wire.Request,
        output: []u8,
        finish_ms: i64,
    ) ![]const u8 {
        const verified = check: {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            if (request.piece_index >= self.torrent.piece_count()) return error.InvalidPieceIndex;
            break :check resume_module.has_piece(&self.workspace.verified, request.piece_index);
        };
        try self.upload_mutex.lock(self.io);
        defer self.upload_mutex.unlock(self.io);
        return upload.read_block(self.io, self.options.storage, self.torrent, .{
            .request = request,
            .verified_piece = verified,
            .deadline_ms = finish_ms,
        }, output, &self.workspace.upload);
    }

    fn count_received(self: *Shared, message: wire.Message) !void {
        if (message != .piece) return;
        if (self.options.network) |monitor| {
            try monitor.received(self.io, message.piece.block.len);
        }
    }

    fn failed(self: *Shared, cause: anyerror) anyerror {
        if (worker_scope(cause) == .transfer) return self.record_failure(cause);
        const failure = self.peer_scoped(cause);
        const monitor = self.options.network orelse return failure;
        monitor.peer_failed(self.io) catch |err| return self.record_failure(err);
        return failure;
    }

    fn peer_scoped(self: *const Shared, cause: anyerror) anyerror {
        if (now_ms(self.io) >= self.options.deadline_ms) return cause;
        return peer_failure.peer_budget_failure(cause);
    }

    fn outcome(self: *const Shared, err: anyerror) anyerror {
        const recorded = self.failure orelse return err;
        return if (recorded == err) local_failure(err) else err;
    }

    fn record_failure(self: *Shared, failure: anyerror) anyerror {
        if (failure != error.Canceled) self.note_failure(failure);
        self.post_refused_file(failure);
        return failure;
    }

    fn post_refused_file(self: *Shared, failure: anyerror) void {
        if (failure != error.HardLinkUnsupported) return;
        const index = verified_files.take_refused(self.options.storage) orelse return;
        const sink = self.options.alert_sink orelse return;
        sink.post_error(self.io, .file_error, failure, .{ .file = index });
    }

    fn note_failure(self: *Shared, failure: anyerror) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.failure == null) self.failure = failure;
    }

    fn pick(self: *Shared, worker: u8, request: PickRequest) !Picked {
        try self.acquire();
        defer self.mutex.unlock(self.io);
        if (self.failure) |failure| return failure;
        const empty = request.output[0..0];
        if (self.policy_interrupt.load(.acquire)) return .{ .blocks = empty, .busy = true };
        if (self.upload_mode()) return .{ .blocks = empty, .busy = true };
        const room = memory_relief.room(self, now_ms(self.io));
        const output = request.output[0..@min(request.output.len, room)];
        if (output.len == 0) return .{ .blocks = empty, .busy = true };
        try self.sync_live(false);
        const available = try self.share_filter(worker, request.offered);
        var picked = try self.pick_urgent(worker, available, output);
        if (picked != 0) self.streamed_ms.store(now_ms(self.io), .monotonic);
        if (request.suggested) |index| {
            if (try self.start_suggested(available, index)) {
                const length = (self.scheduler.piece_count + 7) / 8;
                const single = self.workspace.suggested[0..length];
                single[index / 8] = piece_bit(index);
                defer single[index / 8] = 0;
                picked += try self.pick_partial(worker, single, output[picked..]);
            }
        }
        const owned = self.fills_pieces(request.depth);
        picked += try self.pick_preferred(worker, available, output[picked..], owned);
        if (owned) picked += try self.pick_whole(worker, available, output[picked..], true);
        picked += try self.pick_whole(worker, available, output[picked..], false);
        const current_ms = now_ms(self.io);
        if (picked != 0) self.arrivals.supplied(worker) else {
            const late = self.arrivals.duplicable(worker, current_ms, request.reach);
            picked = try self.pick_late(worker, available, output, late);
        }
        if (picked != 0) self.arrivals.requested(worker, current_ms);
        const busy = self.downloading_offered(available) or self.free_slot() == null or
            !memory_relief.piece_fits(self);
        return .{ .blocks = output[0..picked], .busy = picked == 0 and busy };
    }

    fn pick_late(
        self: *Shared,
        worker: u8,
        available: []const u8,
        output: []block_picker.Block,
        late: late_blocks.Late,
    ) !usize {
        if (output.len == 0 or late.peers == 0) return 0;
        const length = (self.scheduler.piece_count + 7) / 8;
        const picked = try self.workspace.picker.pick_duplicates(.{
            .peer = worker,
            .available = available,
            .have = self.workspace.excluded[0..length],
            .sequential = self.sequential(),
            .duplicable = late.peers,
            .duplicate_blocks_max = late.blocks_max,
            .output = output,
        });
        return picked.len;
    }

    fn fills_pieces(self: *const Shared, depth: usize) bool {
        const covered = self.torrent.piece_length_bytes / wire.block_bytes_max;
        return depth >= @min(covered, owned_depth_min) and !self.sequential();
    }

    fn pick_whole(
        self: *Shared,
        worker: u8,
        available: []const u8,
        output: []block_picker.Block,
        owned: bool,
    ) !usize {
        var picked = try self.pick_from(worker, available, output, owned);
        while (picked < output.len) {
            if (!try self.start_piece(worker, available)) break;
            const more = try self.pick_from(worker, available, output[picked..], owned);
            if (more == 0) break;
            picked += more;
        }
        return picked;
    }

    fn pick_preferred(
        self: *Shared,
        worker: u8,
        available: []const u8,
        output: []block_picker.Block,
        owned: bool,
    ) !usize {
        const priorities = self.scheduler.priorities orelse return 0;
        if (self.stream_window() != 0) return 0;
        if (!self.workspace.picker.free_below(priorities, self.scheduler.priority_top)) return 0;
        var picked: usize = 0;
        var started = false;
        while (true) {
            const fresh = self.scheduler.best_priority(available);
            const before = picked;
            const above: Level = .{ .priority_min = fresh + 1, .owned = owned };
            picked += try self.pick_level(worker, available, output[picked..], above);
            const shared: Level = .{ .priority_min = fresh + 1 };
            picked += try self.pick_level(worker, available, output[picked..], shared);
            if (fresh == 0) break;
            const same: Level = .{ .priority_min = fresh, .owned = owned };
            picked += try self.pick_level(worker, available, output[picked..], same);
            if (picked == output.len or (started and picked == before)) break;
            started = try self.start_preferred(worker, available, fresh);
            if (!started) break;
        }
        return picked;
    }

    const Level = struct { priority_min: u8, owned: bool = false };

    fn pick_level(
        self: *Shared,
        worker: u8,
        available: []const u8,
        output: []block_picker.Block,
        level: Level,
    ) !usize {
        if (output.len == 0) return 0;
        const length = (self.scheduler.piece_count + 7) / 8;
        const picked = try self.workspace.picker.pick(.{
            .peer = worker,
            .available = available,
            .have = self.workspace.excluded[0..length],
            .priorities = self.scheduler.priorities,
            .priority_min = level.priority_min,
            .fresh = false,
            .endgame = false,
            .owned = level.owned,
            .sequential = self.sequential(),
            .output = output,
        });
        return picked.len;
    }

    fn start_preferred(self: *Shared, worker: u8, available: []const u8, priority: u8) !bool {
        if (try self.start_piece(worker, available)) return true;
        const slot = self.untouched_below(priority) orelse return false;
        try self.discard_slot(slot, self.workspace.picker.slot_piece(slot).?);
        return self.start_piece(worker, available);
    }

    fn untouched_below(self: *const Shared, priority: u8) ?u8 {
        const priorities = self.scheduler.priorities orelse return null;
        for (0..self.slots_active) |position| {
            const slot: u8 = @intCast(position);
            const index = self.workspace.picker.slot_piece(slot) orelse continue;
            if (priorities[index] >= priority or !self.droppable(slot, index)) continue;
            if (self.workspace.picker.progress(index).?.finished == 0) return slot;
        }
        return null;
    }

    fn pick_partial(
        self: *Shared,
        worker: u8,
        available: []const u8,
        output: []block_picker.Block,
    ) !usize {
        return self.pick_from(worker, available, output, false);
    }

    fn pick_from(
        self: *Shared,
        worker: u8,
        available: []const u8,
        output: []block_picker.Block,
        owned: bool,
    ) !usize {
        if (output.len == 0) return 0;
        const length = (self.scheduler.piece_count + 7) / 8;
        const picked = try self.workspace.picker.pick(.{
            .peer = worker,
            .available = available,
            .have = self.workspace.excluded[0..length],
            .fresh = false,
            .endgame = false,
            .owned = owned,
            .sequential = self.sequential(),
            .output = output,
        });
        return picked.len;
    }

    fn pick_urgent(
        self: *Shared,
        worker: u8,
        available: []const u8,
        output: []block_picker.Block,
    ) !usize {
        var picked: usize = 0;
        const deadlines = self.deadline_entries();
        var order: block_picker.DeadlineOrder = .init(deadlines);
        while (order.next()) |position| {
            if (picked == output.len) return picked;
            const index = deadlines[position].piece_index;
            picked += try self.pick_single(worker, available, index, output[picked..]);
        }
        const masks = [_]?[]const u8{ self.scheduler.required, self.scheduler.urgent };
        for (masks) |optional| {
            const mask = optional orelse continue;
            var scanned: u32 = 0;
            var cursor: u32 = 0;
            while (picked < output.len and scanned < urgent_scan_max) : (scanned += 1) {
                const index = next_piece_in(mask, self.scheduler.piece_count, cursor) orelse
                    break;
                cursor = index + 1;
                picked += try self.pick_single(worker, available, index, output[picked..]);
            }
        }
        return picked;
    }

    fn queue_mode(self: *const Shared, current_ms: i64) queue_latency.Mode {
        const idle_ms = current_ms -| self.streamed_ms.load(.monotonic);
        return if (idle_ms < queue_latency.streaming_linger_ms) .streaming else .bulk;
    }

    fn urgent_revision(self: *const Shared) u64 {
        const live = self.options.live orelse return self.stream_revision.load(.acquire);
        return live.pieces.current_revision() +% self.stream_revision.load(.acquire);
    }

    const Deferral = struct {
        available: []const u8,
        pending: []const ?peer_module.Pending,
        arrival_ms: u64,
    };

    fn deferrable_requests(
        self: *Shared,
        deferral: Deferral,
        output: []wire.Request,
    ) ![]const wire.Request {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        try self.sync_live(false);
        const length = (self.scheduler.piece_count + 7) / 8;
        const demand: queue_yield.Demand = .{
            .deadlines = self.deadline_entries(),
            .masks = .{ self.scheduler.required, self.scheduler.urgent },
            .available = deferral.available,
            .excluded = self.workspace.excluded[0..length],
            .arrival_ms = deferral.arrival_ms,
        };
        if (!demand.waiting(&self.workspace.picker)) return output[0..0];
        return demand.deferrable(deferral.pending, output);
    }

    fn pick_single(
        self: *Shared,
        worker: u8,
        available: []const u8,
        index: u32,
        output: []block_picker.Block,
    ) !usize {
        if (output.len == 0 or index >= self.scheduler.piece_count) return 0;
        if (resume_module.has_piece(&self.workspace.excluded, index)) return 0;
        if (!resume_module.has_piece(available, index)) return 0;
        if (self.workspace.picker.slot_index(index) == null and
            !try self.start_suggested(available, index)) return 0;
        const length = (self.scheduler.piece_count + 7) / 8;
        const single = self.workspace.suggested[0..length];
        single[index / 8] = piece_bit(index);
        defer single[index / 8] = 0;
        return self.pick_partial(worker, single, output);
    }

    fn downloading_offered(self: *const Shared, available: []const u8) bool {
        for (self.scheduler.leases) |lease| {
            const index = lease orelse continue;
            if (resume_module.has_piece(available, index)) return true;
        }
        return false;
    }

    fn free_slot(self: *const Shared) ?u8 {
        for (0..self.slots_active) |slot| {
            if (self.scheduler.leases[slot] != null) continue;
            if (self.workspace.picker.slot_piece(slot) != null) continue;
            if (self.workspace.streams.busy.isSet(slot)) continue;
            return @intCast(slot);
        }
        return null;
    }

    fn observed(self: *Shared, worker: u8) !scheduler_module.Observed {
        return .{
            .counts = self.workspace.availability.rarity(),
            .generation = self.workspace.availability.generation,
            .uniform = try self.workspace.availability.uniform(worker),
        };
    }

    fn claim_next(self: *Shared, slot: u8, worker: u8, available: []const u8) !?u32 {
        const window = self.stream_window();
        if (self.sequential()) return self.scheduler.claim_ordered(slot, available, window);
        return self.scheduler.claim_observed(slot, available, window, try self.observed(worker));
    }

    fn stream_window(self: *const Shared) u64 {
        return if (self.options.live) |live| live.window.load(.acquire) else 0;
    }

    fn metadata_source(self: *const Shared) ?[]const u8 {
        if (self.torrent.private_torrent) return null;
        const source = self.torrent.info_bytes() catch return null;
        if (source.len == 0 or source.len > metadata_service.metadata_bytes_limit) return null;
        return source;
    }

    fn upload_mode(self: *const Shared) bool {
        const flag = self.options.upload_mode orelse return false;
        return flag.load(.acquire);
    }

    fn sequential(self: *const Shared) bool {
        const live = self.options.live orelse return self.options.sequential;
        return live.pieces.sequential_download();
    }

    fn deadline_entries(self: *const Shared) []const block_picker.Deadline {
        if (self.options.live == null) return self.options.piece_deadlines;
        return self.live_sync.deadline_entries();
    }

    fn sync_live(self: *Shared, force_publish: bool) !void {
        const live = self.options.live orelse return;
        const was_explicit = self.live_sync.explicit;
        const changed = try self.live_sync.load(
            self.io,
            &live.pieces,
            self.scheduler.piece_count,
            &self.workspace.live_priorities,
        );
        if (changed and (was_explicit or self.live_sync.explicit)) try self.retarget_live();
        if (self.live_sync.explicit) self.reap_unwanted();
        if (!self.live_sync.publish_due(now_ms(self.io), force_publish)) return;
        const queue = piece_controls.collect_queue(
            self,
            piece_slots_max,
            &self.workspace.live_queue,
        );
        try piece_controls.publish_progress(
            self.io,
            &live.pieces,
            self.workspace.availability.rarity(),
            queue,
        );
    }

    pub fn block_stored(self: *const Shared, slot: usize, block_index: usize) bool {
        return block_index < self.workspace.streams.next_blocks[slot];
    }

    fn retarget_live(self: *Shared) !void {
        if (self.options.policy != null) {
            var context = self.policy_context();
            context.retain_leases = true;
            try context.reselect();
        } else try self.retarget_plain();
        self.refresh_excluded();
    }

    fn refresh_excluded(self: *Shared) void {
        const length = (self.scheduler.piece_count + 7) / 8;
        const wanted = self.scheduler.wanted;
        for (self.workspace.excluded[0..length], self.scheduler.verified[0..length], 0..) |
            *excluded,
            verified,
            index,
        | {
            excluded.* = verified | ~(if (wanted) |mask| mask[index] else 0xff);
        }
    }

    fn retarget_plain(self: *Shared) !void {
        const count = self.scheduler.piece_count;
        const length = (count + 7) / 8;
        const wanted = self.workspace.live_wanted[0..length];
        if (self.base_wanted) |bits| @memcpy(wanted, bits[0..length]) else {
            @memset(wanted, 0xff);
            const tail: u3 = @intCast(count % 8);
            if (tail != 0) wanted[length - 1] = @as(u8, 0xff) << @intCast(8 - @as(u4, tail));
        }
        if (!self.live_sync.explicit) return self.scheduler.retarget(wanted);
        const priorities = self.workspace.live_priorities[0..count];
        for (priorities, 0..) |*priority, index| {
            const piece: u32 = @intCast(index);
            if (!resume_module.has_piece(wanted, piece)) priority.* = 0;
            if (priority.* == 0) wanted[index / 8] &= ~piece_bit(piece);
        }
        return self.scheduler.retarget_priorities(wanted, priorities);
    }

    fn reap_unwanted(self: *Shared) void {
        for (0..self.slots_active) |slot| {
            const index = self.workspace.picker.slot_piece(slot) orelse continue;
            if (!resume_module.has_piece(&self.workspace.excluded, index)) continue;
            if (resume_module.has_piece(self.scheduler.verified, index)) continue;
            if (!self.workspace.picker.idle(index)) continue;
            self.vacate_slot(@intCast(slot), index);
            if (self.scheduler.leases[slot] != index) continue;
            self.scheduler.release(@intCast(slot)) catch |err| {
                if (self.failure == null) self.failure = err;
            };
        }
    }

    fn load_live(self: *Shared) !void {
        const live = self.options.live orelse return;
        _ = try self.live_sync.load(
            self.io,
            &live.pieces,
            self.scheduler.piece_count,
            &self.workspace.live_priorities,
        );
    }

    fn sync_live_locked(self: *Shared, force_publish: bool) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        try self.sync_live(force_publish);
    }

    fn live_table(self: *const Shared) ?[]const u8 {
        if (self.options.live == null or !self.live_sync.explicit) return null;
        return self.workspace.live_priorities[0..self.scheduler.piece_count];
    }

    fn start_piece(self: *Shared, worker: u8, available: []const u8) !bool {
        if (!memory_relief.piece_fits(self)) return false;
        const slot = self.free_slot() orelse return false;
        const index = try self.claim_next(slot, worker, available) orelse return false;
        try self.open_slot(slot, index);
        return true;
    }

    fn start_suggested(self: *Shared, available: []const u8, index: u32) !bool {
        if (index >= self.scheduler.piece_count) return false;
        if (!resume_module.has_piece(available, index)) return false;
        return self.claim_piece(index);
    }

    fn claim_piece(self: *Shared, index: u32) !bool {
        if (self.workspace.picker.slot_index(index) != null) return false;
        if (!memory_relief.piece_fits(self)) return false;
        const slot = self.free_slot() orelse return false;
        const length = (self.scheduler.piece_count + 7) / 8;
        const mask = self.workspace.suggested[0..length];
        mask[index / 8] = piece_bit(index);
        defer mask[index / 8] = 0;
        const claimed = try self.scheduler.claim(slot, mask, self.stream_window()) orelse
            return false;
        try self.open_slot(slot, claimed);
        return true;
    }

    fn capture_unfinished(self: *Shared) !void {
        self.unfinished_len = 0;
        const live = self.options.live orelse return;
        const queue = live.pieces.copy_queue(self.io, &self.workspace.live_queue) catch |err| {
            if (err == error.BufferTooSmall) return;
            return err;
        } orelse return;
        for (queue) |*entry| {
            const target = &self.workspace.unfinished[self.unfinished_len];
            const mask = piece_controls.unfinished_bitmask(entry, &target.mask) catch continue;
            if (mask.len == 0) continue;
            target.piece_index = entry.piece_index;
            target.blocks_count = entry.blocks_count;
            self.unfinished_len += 1;
        }
    }

    fn restore_unfinished(self: *Shared) !void {
        defer self.unfinished_len = 0;
        for (self.workspace.unfinished[0..self.unfinished_len]) |*entry| {
            if (self.free_slot() == null) return;
            try self.restore_entry(entry);
        }
    }

    fn restore_entry(self: *Shared, entry: *const UnfinishedPiece) !void {
        const index = entry.piece_index;
        if (index >= self.scheduler.piece_count) return;
        if (resume_module.has_piece(self.scheduler.verified, index)) return;
        if (resume_module.has_piece(&self.workspace.excluded, index)) return;
        const blocks_count = self.workspace.picker.blocks_of(index);
        if ((blocks_count + 7) / 8 * 8 != entry.blocks_count) return;
        if (!entry.restorable(blocks_count)) return;
        if (!try self.claim_piece(index)) return;
        const slot: u8 = @intCast(self.workspace.picker.slot_index(index) orelse return);
        const info = try piece_module.info(self.torrent, index);
        for (0..blocks_count) |block_index| {
            if (!entry.finished(block_index)) continue;
            const begin_bytes: u32 = @intCast(block_index * wire.block_bytes_max);
            const length = @min(info.length_bytes - begin_bytes, wire.block_bytes_max);
            if (!try self.load_block(slot, info, begin_bytes, length)) continue;
            try self.workspace.picker.restore_finished(.{
                .piece_index = index,
                .block_index = @intCast(block_index),
            });
            self.record_contributor(slot, @intCast(block_index), null);
            self.workspace.restored.add(slot, block_index);
        }
    }

    fn load_block(
        self: *Shared,
        slot: u8,
        info: piece_module.Info,
        begin_bytes: u32,
        length: u32,
    ) !bool {
        const offset = @as(u64, info.index) * self.torrent.piece_length_bytes + begin_bytes;
        const output = if (self.staged) self.workspace.scratch_piece()[0..length] else output: {
            const index = begin_bytes / wire.block_bytes_max;
            const stored = self.claim_block(slot, index) catch return false;
            break :output self.block_bytes(stored)[0..length];
        };
        const read = self.options.storage.read(self.io, output, offset) catch |err|
            return swarm_core.unrestored(err);
        if (read != length) return false;
        if (!self.staged) return true;
        const stage = try self.slot_stage(slot);
        stage.write_block(.{
            .piece_index = info.index,
            .begin_bytes = begin_bytes,
            .length_bytes = length,
        }, output, self.options.deadline_ms) catch |err| return swarm_core.unrestored(err);
        return true;
    }

    fn open_slot(self: *Shared, slot: u8, index: u32) !void {
        errdefer self.scheduler.release(slot) catch {};
        if (self.staged) {
            const stage = try self.slot_stage(slot);
            const info = try piece_module.info(self.torrent, index);
            try stage.begin(.{
                .piece_index = index,
                .data_length_bytes = info.length_bytes,
                .sha1 = info.hash,
            });
        } else self.workspace.blocks.release(slot);
        self.begin_stream(slot, index);
        try self.workspace.picker.begin_piece(slot, index);
        self.core.reset_slot(&self.workspace.contributors[slot], slot);
        self.workspace.trust.clear_slot(slot);
        self.workspace.restored.clear_slot(slot);
    }

    fn begin_stream(self: *Shared, slot: u8, index: u32) void {
        self.workspace.streams.begin(slot);
        const offset = @as(u64, index) * self.torrent.piece_length_bytes;
        const left = self.torrent.length_bytes - offset;
        const range: files_module.ByteRange = .{
            .offset_bytes = offset,
            .length_bytes = @min(left, self.torrent.piece_length_bytes),
        };
        if (self.options.storage.holds_piece(range)) self.workspace.streams.keep_whole(slot);
    }

    fn abort_blocks(self: *Shared, worker: u8, blocks: []const block_picker.Block) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (blocks) |block| self.workspace.picker.abort(worker, block) catch {};
    }

    pub fn abort_request(self: *Shared, worker: u8, request: wire.Request) void {
        self.abort_blocks(worker, &.{block_of(request)});
    }

    pub fn abort_peer(self: *Shared, worker: u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.arrivals.released(worker);
        self.workspace.picker.abort_peer(worker) catch {};
    }

    fn acquire(self: *Shared) !void {
        return brief_lock.lock(&self.mutex, self.io);
    }

    fn begin_block(self: *Shared, worker: u8, block: wire.Piece) !?Writing {
        try self.acquire();
        defer self.mutex.unlock(self.io);
        if (self.failure) |failure| return failure;
        const slot = self.workspace.picker.slot_index(block.piece_index) orelse return null;
        if (block.begin_bytes % wire.block_bytes_max != 0) return error.InvalidBlock;
        const target: block_picker.Block = .{
            .piece_index = block.piece_index,
            .block_index = block.begin_bytes / wire.block_bytes_max,
        };
        const received = self.workspace.picker.mark_writing(worker, target) catch |err| {
            if (err == error.UnrequestedBlock) self.post_unwanted(worker, target);
            if (err == error.UnrequestedBlock or err == error.InvalidBlockIndex) return null;
            return err;
        };
        if (received.duplicate) return null;
        self.core.hint_cancels(received.cancel_peers);
        errdefer self.workspace.picker.write_failed(target) catch {};
        const info = try piece_module.info(self.torrent, block.piece_index);
        const stored_block = self.stored_place(@intCast(slot), target.block_index) orelse {
            try self.workspace.picker.write_failed(target);
            return null;
        };
        self.record_contributor(@intCast(slot), target.block_index, self.assigned[worker]);
        return .{
            .slot = @intCast(slot),
            .block = target,
            .piece_length_bytes = info.length_bytes,
            .worker = worker,
            .stored_block = stored_block,
        };
    }

    fn stored_place(self: *Shared, slot: u8, block_index: u32) ?u16 {
        if (self.staged) return 0;
        return self.claim_block(slot, block_index) catch null;
    }

    pub fn droppable(self: *const Shared, slot: u8, index: u32) bool {
        return self.workspace.picker.idle(index) and !self.workspace.streams.busy.isSet(slot);
    }

    pub fn drop_unfinished(self: *Shared, slot: u8, index: u32) void {
        self.discard_slot(slot, index) catch |err| {
            if (self.failure == null) self.failure = err;
        };
    }

    fn memory_limited(self: *Shared) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return !self.staged and self.workspace.blocks.limited;
    }

    fn claim_block(self: *Shared, slot: u8, block_index: u32) !u16 {
        return self.workspace.blocks.claim_in(self.block_memory(), slot, block_index);
    }

    pub fn block_memory(self: *Shared) piece_blocks.Memory {
        const bytes = self.piece_memory();
        const arena = self.options.peer_memory orelse return .{ .bytes = bytes };
        if (bytes.len == self.workspace.arena.len) return .{ .bytes = bytes };
        return arena.piece_memory(bytes);
    }

    fn record_contributor(self: *Shared, slot: u8, block_index: u32, candidate: ?u8) void {
        const key = swarm_core.contributor_key(&self.workspace.candidates, candidate);
        self.workspace.trust.contribute(slot, key);
        self.core.record_contributor(&self.workspace.contributors[slot], slot, block_index, key);
    }

    fn write_block(self: *Shared, writing: Writing, block: wire.Piece) !void {
        errdefer {
            self.mutex.lockUncancelable(self.io);
            self.workspace.picker.write_failed(writing.block) catch {};
            self.mutex.unlock(self.io);
        }
        if (self.staged) {
            const stage = try self.slot_stage(writing.slot);
            try self.stage_mutex[writing.slot].lock(self.io);
            defer self.stage_mutex[writing.slot].unlock(self.io);
            return stage.write_block(.{
                .piece_index = block.piece_index,
                .begin_bytes = block.begin_bytes,
                .length_bytes = @intCast(block.block.len),
            }, block.block, self.options.deadline_ms);
        }
        const expected = writing.piece_length_bytes - block.begin_bytes;
        if (block.block.len != @min(expected, wire.block_bytes_max)) return error.InvalidBlock;
        @memcpy(self.block_bytes(writing.stored_block)[0..block.block.len], block.block);
    }

    fn slot_stage(self: *Shared, slot: u8) !*stage_module.Stage {
        if (slot >= staged_slots_max) return error.StageClosed;
        if (self.stages[slot]) |*stage| return stage;
        return error.StageClosed;
    }

    fn piece_memory(self: *Shared) []u8 {
        const arena = self.options.peer_memory orelse return &self.workspace.arena;
        const region = PeerLayout.pieces(arena);
        return if (region.len > self.workspace.arena.len) region else &self.workspace.arena;
    }

    fn block_bytes(self: *Shared, stored_block: u16) *[wire.block_bytes_max]u8 {
        const offset = @as(usize, stored_block) * wire.block_bytes_max;
        return self.piece_memory()[offset..][0..wire.block_bytes_max];
    }

    fn slot_view(self: *Shared, slot: u8, length_bytes: u32) piece_view.View {
        return self.workspace.blocks.view(slot, self.piece_memory(), length_bytes);
    }

    fn vacate_slot(self: *Shared, slot: u8, index: u32) void {
        self.workspace.picker.drop(index);
        self.release_blocks(slot);
    }

    fn release_blocks(self: *Shared, slot: u8) void {
        if (self.staged or self.workspace.streams.doom(slot)) return;
        self.workspace.blocks.release(slot);
    }

    fn stop_stream(self: *Shared, slot: u8) void {
        if (self.workspace.streams.stop(slot)) self.workspace.blocks.release(slot);
    }

    fn post_unwanted(self: *Shared, worker: u8, target: block_picker.Block) void {
        const sink = self.options.alert_sink orelse return;
        const records = &self.workspace.candidates.records;
        const endpoint = if (self.assigned[worker]) |value| records[value].address else null;
        sink.post(self.io, .unwanted_block, .{ .block = .{
            .endpoint = endpoint,
            .piece = target.piece_index,
            .block = target.block_index,
        } });
    }

    fn finish_block(self: *Shared, writing: Writing, pace: piece_stream.Streams.Pace) !bool {
        try self.acquire();
        defer self.mutex.unlock(self.io);
        const completed = try self.workspace.picker.mark_finished(writing.block);
        self.block_received = true;
        if (self.staged) return completed;
        return self.start_stream(writing, pace);
    }

    fn start_stream(self: *Shared, writing: Writing, pace: piece_stream.Streams.Pace) bool {
        const index = writing.block.piece_index;
        if (self.workspace.picker.slot_piece(writing.slot) != index) return false;
        const progress = self.workspace.picker.progress(index) orelse return false;
        return self.workspace.streams.start(writing.slot, .{
            .states = progress.states,
            .finished = progress.finished,
        }, pace);
    }

    fn start_eager(self: *Shared, writing: Writing) !bool {
        try self.acquire();
        defer self.mutex.unlock(self.io);
        return !self.staged and self.start_stream(writing, .eager);
    }

    pub fn obsolete_requests(
        self: *Shared,
        pending: []const ?peer_module.Pending,
        output: []wire.Request,
    ) ![]const wire.Request {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        return swarm_core.obsolete_requests(&self.workspace.picker, pending, output);
    }

    fn finish_piece(self: *Shared, worker: u8, writing: Writing) !bool {
        const index = writing.block.piece_index;
        const info = try piece_module.info(self.torrent, index);
        if (self.staged) {
            const stage = try self.slot_stage(writing.slot);
            stage.verify(self.options.deadline_ms) catch |err| {
                if (err != error.HashMismatch) return err;
                return self.piece_failed(worker, writing.slot, index, null);
            };
            self.reward_staged(writing.slot);
            return self.commit_staged(writing.slot, info, stage) catch |err|
                return self.record_failure(err);
        }
        return self.stream_piece(worker, writing.slot, info);
    }

    fn stream_piece(self: *Shared, worker: u8, slot: u8, info: piece_module.Info) !bool {
        const advance = self.advance_piece(worker, slot, info) catch |err| {
            if (err != error.HashMismatch) self.abort_stream(slot);
            return err;
        };
        return switch (advance) {
            .settled => |completed| completed,
            .finished => |chunk| self.hand_over(slot, info.index, chunk),
        };
    }

    const Advance = union(enum) { settled: bool, finished: piece_stream.Chunk };

    fn advance_piece(self: *Shared, worker: u8, slot: u8, info: piece_module.Info) !Advance {
        var batch = self.open_batch(slot);
        while (true) {
            const next = try self.next_chunk(slot, info.index, batch.chunk.count);
            if (next) |chunk| {
                batch.add(chunk, self.slot_view(slot, info.length_bytes));
                if (chunk.last) {
                    const passed = std.mem.eql(u8, &batch.hasher.peek(), &info.hash);
                    const bytes = try self.judge_piece(slot, info, batch.chunk.first, passed);
                    if (passed) return .{ .finished = batch.chunk };
                    return .{ .settled = try self.piece_failed(worker, slot, info.index, bytes) };
                }
                if (self.workspace.streams.whole[slot]) continue;
                if (batch.full()) {
                    try self.commit_mutex.lock(self.io);
                } else if (!self.commit_mutex.tryLock()) continue;
            } else {
                if (batch.chunk.count == 0) return .{ .settled = false };
                try self.commit_mutex.lock(self.io);
            }
            const attempt = self.commit_batch(slot, info, batch);
            _ = try self.commit_waiting();
            const stored = attempt catch |err| return self.record_failure(err);
            if (!stored) return .{ .settled = try self.complete() };
            batch = self.open_batch(slot);
        }
    }

    fn hand_over(self: *Shared, slot: u8, index: u32, chunk: piece_stream.Chunk) !bool {
        self.mutex.lockUncancelable(self.io);
        self.handover.push(.{ .slot = slot, .piece_index = index, .chunk = chunk });
        self.mutex.unlock(self.io);
        return self.commit_waiting();
    }

    fn commit_waiting(self: *Shared) !bool {
        const previous = self.io.swapCancelProtection(.blocked);
        defer _ = self.io.swapCancelProtection(previous);
        var completed = false;
        while (self.finished_waiting() and self.commit_mutex.tryLock()) {
            defer self.commit_mutex.unlock(self.io);
            while (try self.next_finished()) |finished| {
                const published = self.commit_finished(finished) catch |err|
                    return self.record_failure(err);
                completed = completed or published;
            }
        }
        return completed;
    }

    fn finished_waiting(self: *Shared) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.handover.len != 0;
    }

    fn next_finished(self: *Shared) !?piece_stream.Finished {
        try self.acquire();
        defer self.mutex.unlock(self.io);
        return self.handover.pop();
    }

    fn commit_finished(self: *Shared, finished: piece_stream.Finished) !bool {
        const info = try piece_module.info(self.torrent, finished.piece_index);
        if (!try self.commit_required(finished.slot, info.index)) {
            self.abort_stream(finished.slot);
            return self.complete();
        }
        if (self.workspace.streams.whole[finished.slot]) try self.options.storage.compare_linked(
            self.io,
            self.slot_view(finished.slot, info.length_bytes),
            @as(u64, info.index) * self.torrent.piece_length_bytes,
        );
        try self.store_chunk(finished.slot, info, finished.chunk);
        self.share_files(info);
        return self.publish_commit(finished.slot, info);
    }

    const Batch = struct {
        chunk: piece_stream.Chunk,
        hasher: Sha1,

        fn full(self: *const Batch) bool {
            return self.chunk.count >= piece_stream.batch_blocks_max;
        }

        fn add(self: *Batch, chunk: piece_stream.Chunk, piece: piece_view.View) void {
            var runs = piece.section(chunk.first, chunk.count).runs();
            while (runs.next()) |run| self.hasher.update(run.bytes);
            self.chunk.count += chunk.count;
            self.chunk.last = chunk.last;
        }
    };

    fn open_batch(self: *const Shared, slot: u8) Batch {
        const streams = &self.workspace.streams;
        return .{
            .chunk = .{ .first = streams.next_blocks[slot], .count = 0, .last = false },
            .hasher = streams.hashers[slot],
        };
    }

    fn abort_stream(self: *Shared, slot: u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.stop_stream(slot);
    }

    fn next_chunk(self: *Shared, slot: u8, index: u32, hashed: u32) !?piece_stream.Chunk {
        try self.acquire();
        defer self.mutex.unlock(self.io);
        if (self.failure) |failure| return failure;
        const streams = &self.workspace.streams;
        if (!streams.doomed.isSet(slot)) if (self.workspace.picker.progress(index)) |progress| {
            const paused = self.policy_interrupt.load(.acquire) and
                progress.finished != progress.states.len;
            if (!paused) if (streams.chunk(slot, .{
                .states = progress.states,
                .finished = progress.finished,
                .hashed = hashed,
            })) |chunk| return chunk;
        };
        if (hashed == 0) self.stop_stream(slot);
        return null;
    }

    fn judge_piece(
        self: *Shared,
        slot: u8,
        info: piece_module.Info,
        stored_blocks: u32,
        passed: bool,
    ) !?piece_view.View {
        const traced = piece_module.block_count(info.length_bytes) <= ban_blocks_max;
        if (!traced) {
            if (passed) self.reward_staged(slot);
            return null;
        }
        if (passed and !self.piece_tracked(info.index)) return null;
        const bytes = self.read_back(slot, info, stored_blocks) catch |err| {
            if (err == error.Canceled) return err;
            return null;
        };
        if (passed) try self.hash_passed(info.index, bytes);
        return bytes;
    }

    fn piece_tracked(self: *Shared, index: u32) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.workspace.smart_ban.tracks(index);
    }

    fn read_back(
        self: *Shared,
        slot: u8,
        info: piece_module.Info,
        stored_blocks: u32,
    ) !piece_view.View {
        const bytes = self.slot_view(slot, info.length_bytes);
        if (stored_blocks == 0) return bytes;
        {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            for (0..stored_blocks) |block| _ = try self.claim_block(slot, @intCast(block));
        }
        const offset = @as(u64, info.index) * self.torrent.piece_length_bytes;
        for (0..stored_blocks) |block| {
            const output = self.block_bytes(bytes.blocks.?[block]);
            const position = offset + block * wire.block_bytes_max;
            if (try self.options.storage.read(self.io, output, position) != output.len)
                return error.EndOfStream;
        }
        return bytes;
    }

    fn run_verify(context: *anyopaque, writing: Writing) void {
        const self: *Shared = @ptrCast(@alignCast(context));
        _ = self.finish_piece(writing.worker, writing) catch |err| {
            if (err == error.HashMismatch) return;
            self.abandon_piece(writing);
            if (err != error.Canceled) self.note_failure(err);
        };
    }

    fn crowded(self: *const Shared, held_bytes_max: u64) bool {
        const held_bytes = @as(u64, self.workspace.blocks.held()) * wire.block_bytes_max;
        return !self.staged and held_bytes > held_bytes_max;
    }

    fn open_verifying(self: *Shared) void {
        self.verifying.open(.{
            .pool = if (self.staged) null else self.options.jobs,
            .runner = .{ .context = self, .run = run_verify },
            .jobs_limit = verify_queue.jobs_max,
        });
    }

    fn piece_failed(
        self: *Shared,
        worker: u8,
        slot: u8,
        index: u32,
        bytes: ?piece_view.View,
    ) !bool {
        var struck: StagedBans = .{};
        const banned = ban: {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            const own = self.assigned[worker];
            const culprit = try self.slot_culprit(slot, index, bytes);
            try self.workspace.picker.piece_failed(index);
            if (!self.staged) {
                _ = self.workspace.streams.stop(slot);
                self.workspace.blocks.release(slot);
            }
            self.begin_stream(slot, index);
            if (culprit == null and bytes == null) try self.strike_staged(slot, worker, &struck);
            self.core.reset_slot(&self.workspace.contributors[slot], slot);
            self.workspace.trust.clear_slot(slot);
            self.workspace.restored.clear_slot(slot);
            const key = culprit orelse break :ban null;
            const candidate = self.workspace.candidates.key_index(key) orelse break :ban null;
            self.evict_candidate(candidate, worker);
            const address = try self.workspace.candidates.ban(candidate);
            if (own == candidate) self.mark_mismatched(worker);
            break :ban BanResult{ .address = address, .own = own == candidate };
        };
        self.hooks().hash_failed(self.io, index);
        for (struck.addresses[0..struck.len]) |address| self.hooks().banned(self.io, address);
        const result = banned orelse return if (struck.own) error.HashMismatch else false;
        self.hooks().banned(self.io, result.address);
        if (result.own) return error.HashMismatch;
        return false;
    }

    const BanResult = struct { address: Io.net.IpAddress, own: bool };

    const StagedBans = struct {
        addresses: [staged_bans_max]Io.net.IpAddress = undefined,
        len: u8 = 0,
        own: bool = false,
    };

    fn strike_staged(self: *Shared, slot: u8, worker: u8, struck: *StagedBans) !void {
        const own = self.assigned[worker];
        var indexes: [staged_bans_max]u8 = undefined;
        const pool = &self.workspace.candidates;
        for (self.workspace.trust.strike(pool, slot, &indexes)) |candidate| {
            self.evict_candidate(candidate, worker);
            struck.addresses[struck.len] = try pool.ban(candidate);
            struck.len += 1;
            if (own == candidate) struck.own = true;
        }
        if (struck.own) self.mark_mismatched(worker);
    }

    fn mark_mismatched(self: *Shared, worker: u8) void {
        self.mismatched[worker].store(true, .release);
        self.evict[worker].store(true, .release);
    }

    fn clear_mismatched(self: *Shared, worker: u8) void {
        if (!self.mismatched[worker].swap(false, .acq_rel)) return;
        self.evict[worker].store(false, .release);
    }

    fn reward_staged(self: *Shared, slot: u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.workspace.trust.reward(slot);
    }

    fn slot_culprit(
        self: *Shared,
        slot: u8,
        index: u32,
        bytes: ?piece_view.View,
    ) !?smart_ban.PeerKey {
        const piece = bytes orelse return self.core.sole_contributor(slot);
        const count = piece.blocks_len();
        if (count > ban_blocks_max) return null;
        return self.workspace.smart_ban.hash_failed(
            index,
            piece,
            self.workspace.contributors[slot][0..count],
        );
    }

    fn hold_budget(self: *Shared, worker: u8) !void {
        if (self.budget_held[worker]) return;
        const monitor = self.options.network orelse return;
        try monitor.reserve_session();
        self.budget_held[worker] = true;
    }

    fn drop_budget(self: *Shared, worker: u8) void {
        if (!self.budget_held[worker]) return;
        self.budget_held[worker] = false;
        self.options.network.?.release_session();
    }

    fn release(self: *Shared, worker: u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.arrivals.released(worker);
        self.workspace.picker.abort_peer(worker) catch |err| {
            if (self.failure == null) self.failure = err;
        };
        self.workspace.availability.remove(worker) catch |err| {
            if (self.failure == null) self.failure = err;
        };
        self.reap_orphans();
        self.published.entries[worker] = null;
        self.published_ready[worker] = true;
        self.published_listening[worker] = true;
        _ = self.published_generation.fetchAdd(1, .release);
        self.connected_addresses[worker] = null;
        self.choke_disconnect(worker);
        self.unchoke_bypass[worker] = false;
        self.core.clear_cancel_hint(worker);
        if (self.worker_transport[worker]) |transport| self.utp_used[transport] = false;
        self.worker_transport[worker] = null;
        self.incoming_worker[worker] = false;
        self.remote_ids[worker] = null;
        self.connecting_since_ms[worker] = null;
        self.leaving.set(worker);
        if (self.holepunch_enabled) self.workspace.holepunch.on_peer_disconnected(worker);
        self.drop_holepunch_sends(worker);
    }

    fn reap_orphans(self: *Shared) void {
        const counts = self.workspace.availability.rarity();
        for (0..self.slots_active) |slot| {
            const index = self.workspace.picker.slot_piece(slot) orelse continue;
            if (index >= counts.len or counts[index] != 0) continue;
            if (!self.workspace.picker.idle(index)) continue;
            self.vacate_slot(@intCast(slot), index);
            self.scheduler.release(@intCast(slot)) catch |err| {
                if (self.failure == null) self.failure = err;
            };
        }
    }

    fn claim_transport(self: *Shared, index: usize) !*utp.Workspace {
        const arena = self.options.peer_memory orelse return &self.workspace.transports[index];
        return PeerLayout.claim_transport(arena, index);
    }

    fn transports_len(self: *const Shared) usize {
        const arena = self.options.peer_memory orelse return self.workspace.transports.len;
        return arena.peers_count;
    }

    fn acquire_transport(self: *Shared, worker: u8) !*utp.Workspace {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        return self.take_transport(worker);
    }

    fn take_transport(self: *Shared, worker: u8) !*utp.Workspace {
        if (self.worker_transport[worker]) |index| return self.claim_transport(index);
        for (self.utp_used[0..self.transports_len()], 0..) |*used, index| {
            if (used.*) continue;
            const transport = try self.claim_transport(index);
            used.* = true;
            self.worker_transport[worker] = @intCast(index);
            return transport;
        }
        return error.UtpTransportCapacity;
    }

    fn release_transport(self: *Shared, worker: u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.worker_transport[worker]) |transport| self.utp_used[transport] = false;
        self.worker_transport[worker] = null;
    }

    fn claim_webseed(self: *Shared, worker: u8, available: []const u8) !?WebseedClaim {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.failure) |failure| return failure;
        if (self.policy_interrupt.load(.acquire)) return .{ .slot = null, .index = null };
        if (self.upload_mode()) return .{ .slot = null, .index = null };
        try self.sync_live(false);
        const slot = self.free_slot() orelse return .{ .slot = null, .index = null };
        const index = try self.claim_next(slot, worker, available);
        if (index == null) {
            if (!self.downloading_offered(available)) return null;
            return .{ .slot = null, .index = null };
        }
        return .{ .slot = slot, .index = index };
    }

    const WebseedClaim = struct { slot: ?u8, index: ?u32 };

    fn release_slot(self: *Shared, slot: u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.workspace.picker.slot_piece(slot) != null) return;
        self.scheduler.release(slot) catch |err| {
            if (self.failure == null) self.failure = err;
        };
    }

    fn complete(self: *Shared) !bool {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.failure) |failure| return failure;
        return self.scheduler.complete();
    }

    fn whole(self: *Shared) bool {
        for (0..self.scheduler.piece_count) |index| {
            if (!resume_module.has_piece(self.scheduler.verified, @intCast(index))) return false;
        }
        return true;
    }

    fn discard_idle_memory(self: *Shared) void {
        lazy_memory.discard(&self.workspace.arena);
        self.workspace.blocks.committed_blocks = 0;
        const arena = self.options.peer_memory orelse return;
        var kept: active_pool.Kept = .{};
        if (self.handoff_stash()) |stash| stash.keep_memory(self.io, &kept);
        kept.empty_outside(arena.region());
    }

    fn handoff_stash(self: *const Shared) ?*seed_handoff.Stash {
        if (self.options.incoming_seed) |manager| return manager.handoff_stash();
        if (self.options.policy != null) return null;
        return self.options.handoff;
    }

    fn evict_connecting(self: *Shared) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.connecting_since_ms, 0..) |entry, worker| {
            if (entry != null) self.evict[worker].store(true, .release);
        }
    }

    fn commit_batch(self: *Shared, slot: u8, info: piece_module.Info, batch: Batch) !bool {
        defer self.commit_mutex.unlock(self.io);
        if (!try self.batch_required(slot, info.index)) return false;
        try self.store_chunk(slot, info, batch.chunk);
        try self.acquire();
        defer self.mutex.unlock(self.io);
        self.workspace.blocks.release_range(slot, batch.chunk.first, batch.chunk.count);
        self.workspace.streams.advance(slot, batch.chunk, batch.hasher);
        return true;
    }

    fn batch_required(self: *Shared, slot: u8, index: u32) !bool {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.failure) |failure| return failure;
        try self.io.checkCancel();
        if (try self.batch_wanted(slot, index)) return true;
        self.stop_stream(slot);
        return false;
    }

    fn batch_wanted(self: *Shared, slot: u8, index: u32) !bool {
        if (self.workspace.streams.doomed.isSet(slot)) return false;
        const progress = self.workspace.picker.progress(index) orelse return false;
        const filled = progress.finished == progress.states.len;
        if (!filled and self.policy_interrupt.load(.acquire)) return false;
        const wanted = self.scheduler.wanted;
        const refused = swarm_core.commit_refused(.{
            .verified = resume_module.has_piece(self.scheduler.verified, index),
            .wanted = if (wanted) |mask| resume_module.has_piece(mask, index) else true,
        });
        if (!refused) {
            if (self.scheduler.leases[slot] != index) return error.InvalidPieceLease;
            return true;
        }
        const copying = std.mem.findScalar(block_picker.BlockState, progress.states, .writing);
        if (copying == null) try self.discard_slot(slot, index);
        return false;
    }

    fn store_chunk(
        self: *Shared,
        slot: u8,
        info: piece_module.Info,
        chunk: piece_stream.Chunk,
    ) !void {
        const offset = @as(u64, info.index) * self.torrent.piece_length_bytes +
            @as(u64, chunk.first) * wire.block_bytes_max;
        const bytes = self.slot_view(slot, info.length_bytes);
        return self.store_piece(offset, bytes.section(chunk.first, chunk.count));
    }

    fn store_piece(self: *Shared, offset_bytes: u64, bytes: piece_view.View) !void {
        return self.options.storage.write_view(self.io, bytes, offset_bytes);
    }

    fn commit_staged(
        self: *Shared,
        slot: u8,
        info: piece_module.Info,
        stage: *stage_module.Stage,
    ) !bool {
        if (!stage.ready()) return error.StageNotVerified;
        try self.commit_mutex.lock(self.io);
        const attempt = self.commit_stage_locked(slot, info, stage);
        const drained = self.commit_waiting();
        return try attempt or try drained;
    }

    fn commit_stage_locked(
        self: *Shared,
        slot: u8,
        info: piece_module.Info,
        stage: *stage_module.Stage,
    ) !bool {
        defer self.commit_mutex.unlock(self.io);
        if (!try self.commit_required(slot, info.index)) return self.complete();
        try stage.commit(
            self.options.storage,
            @as(u64, info.index) * self.torrent.piece_length_bytes,
            self.options.deadline_ms,
        );
        self.share_files(info);
        return self.publish_commit(slot, info);
    }

    fn verified_view(self: *const Shared) verified_files.Verified {
        return .{
            .bits = self.scheduler.verified,
            .layout = .{ .v1 = self.torrent.piece_length_bytes },
        };
    }

    fn share_files(self: *Shared, info: piece_module.Info) void {
        var verified = self.verified_view();
        verified.publishing = info.index;
        verified_files.share(self.io, self.options.storage, .{
            .offset_bytes = @as(u64, info.index) * self.torrent.piece_length_bytes,
            .length_bytes = info.length_bytes,
        }, verified);
    }

    fn files_refused(self: *const Shared) bool {
        return verified_files.refused(self.io, self.options.storage);
    }

    fn settle_files(self: *Shared) !bool {
        const storage = self.options.storage;
        return verified_files.settle(self.io, storage, self.verified_view()) catch |err| {
            self.post_refused_file(err);
            return err;
        };
    }

    fn publish_commit(self: *Shared, slot: u8, info: piece_module.Info) !bool {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.failure) |failure| return failure;
        const completed = try self.scheduler.commit_retargeted(slot, info.index);
        if (self.workspace.picker.slot_piece(slot) == info.index) {
            try self.workspace.picker.piece_passed(info.index);
            if (!self.staged) {
                _ = self.workspace.streams.stop(slot);
                self.workspace.blocks.release(slot);
            }
        }
        self.workspace.excluded[info.index / 8] |= piece_bit(info.index);
        if (self.options.live) |live| try live.mark_downloaded(self.io, info.index);
        if (self.options.progress) |progress| progress.written(info.length_bytes);
        if (self.options.policy != null) try self.policy_context().count_piece(info.index);
        return completed;
    }

    fn commit_required(self: *Shared, slot: u8, index: u32) !bool {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.failure) |failure| return failure;
        try self.io.checkCancel();
        if (slot >= piece_slots_max) return error.InvalidWorkerIndex;
        if (index >= self.scheduler.piece_count) return error.InvalidPieceIndex;
        if (!self.staged and self.workspace.streams.doomed.isSet(slot)) return false;
        const wanted = self.scheduler.wanted;
        const refused = swarm_core.commit_refused(.{
            .verified = resume_module.has_piece(self.scheduler.verified, index),
            .wanted = if (wanted) |mask| resume_module.has_piece(mask, index) else true,
            .interrupted = self.staged and self.policy_interrupt.load(.acquire),
        });
        if (refused) {
            try self.discard_slot(slot, index);
            return false;
        }
        if (self.scheduler.leases[slot] != index) return error.InvalidPieceLease;
        return true;
    }

    fn abandon_piece(self: *Shared, writing: Writing) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const index = writing.block.piece_index;
        if (resume_module.has_piece(self.scheduler.verified, index)) return;
        if (self.workspace.picker.written_elsewhere(writing.block)) {
            self.workspace.picker.write_failed(writing.block) catch {};
            return;
        }
        self.discard_slot(writing.slot, index) catch |err| {
            if (self.failure == null) self.failure = err;
        };
    }

    fn discard_slot(self: *Shared, slot: u8, index: u32) !void {
        const discarded = self.core.discard_piece(&self.workspace.picker, slot, index);
        if (discarded) self.release_blocks(slot);
        if (self.scheduler.leases[slot] == index) try self.scheduler.release(slot);
    }

    fn piece_verified(self: *Shared, index: u32) !bool {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.failure) |failure| return failure;
        if (index >= self.scheduler.piece_count) return error.InvalidPieceIndex;
        return resume_module.has_piece(self.scheduler.verified, index);
    }

    fn observe(self: *Shared, worker: u8, message: wire.Message, available: []const u8) !void {
        switch (message) {
            .bitfield, .have, .have_all, .have_none => {},
            else => return,
        }
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        switch (message) {
            .bitfield => |bits| try self.workspace.availability.bitfield(worker, bits),
            .have => |index| try self.workspace.availability.have(worker, index),
            .have_all, .have_none => try self.workspace.availability.bitfield(worker, available),
            else => {},
        }
    }

    fn dont_have(self: *Shared, worker: u8, index: u32) !void {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        try self.workspace.availability.dont_have(worker, index);
        const active = self.workspace.picker.entry(index) orelse return;
        const block_count = active.block_count;
        for (0..block_count) |block| {
            try self.workspace.picker.abort(worker, .{
                .piece_index = index,
                .block_index = @intCast(block),
            });
        }
    }

    fn share_filter(self: *Shared, worker: u8, available: []const u8) ![]const u8 {
        const mode = self.options.share_mode orelse return available;
        const length = (self.scheduler.piece_count + 7) / 8;
        if (available.len < length) return error.BufferTooSmall;
        const mask = self.share_bits(worker)[0..length];
        if (self.share_mask(available, mask)) return mask;
        try self.admit_share_piece(mode, mask);
        _ = self.share_mask(available, mask);
        return mask;
    }

    fn share_mask(self: *Shared, available: []const u8, mask: []u8) bool {
        var any = false;
        const allowed = self.workspace.share_allowed[0..mask.len];
        for (mask, available[0..mask.len], allowed, self.scheduler.verified) |*out, a, b, v| {
            out.* = a & b & ~v;
            any = any or out.* != 0;
        }
        return any;
    }

    fn admit_share_piece(self: *Shared, mode: ShareMode, scratch: []u8) !void {
        const count = self.scheduler.piece_count;
        for (scratch, self.scheduler.verified, 0..) |*out, verified, index| {
            const wanted: u8 = if (self.scheduler.wanted) |bits| bits[index] else 0xff;
            out.* = verified | ~wanted;
        }
        var peers: u32 = 0;
        var seeds: u32 = 0;
        var downloaders: u32 = 0;
        for (0..workers_max) |worker| {
            if (!self.choker.connected(worker)) continue;
            peers += 1;
            seeds += @intFromBool(self.remote_seed[worker]);
            downloaders += @intFromBool(self.choker.is_interested(worker));
        }
        self.share_random +%= 0x9e3779b97f4a7c15;
        const decision = try share_mode.decide(.{
            .piece_count = count,
            .piece_length_bytes = self.torrent.piece_length_bytes,
            .have = scratch,
            .allowed = self.workspace.share_allowed[0..scratch.len],
            .counts = self.workspace.availability.rarity()[0..count],
            .peers = peers,
            .seeds = seeds,
            .downloaders = downloaders,
            .uploaded_bytes = self.uploaded_bytes,
            .ratio_target = mode.ratio_target,
            .random = self.share_random,
        });
        const index = decision.piece orelse return;
        self.workspace.share_allowed[index / 8] |= piece_bit(index);
    }

    fn policy_context(self: *Shared) swarm_policy.Context {
        return .{
            .io = self.io,
            .torrent = self.torrent,
            .controller = self.options.policy.?,
            .storage = self.options.storage,
            .live = self.options.live,
            .progress = self.options.progress,
            .verified = self.workspace.verified[0 .. (self.torrent.piece_count() + 7) / 8],
            .wanted = &self.workspace.wanted,
            .priorities = &self.workspace.priorities,
            .piece = self.workspace.scratch_piece(),
            .stage_workspace = &self.workspace.stages[0],
            .scheduler = &self.scheduler,
            .state = &self.policy_state,
            .deadline_ms = self.options.deadline_ms,
            .streams = if (self.streams) |*plan| plan else null,
            .live_priorities = self.live_table(),
        };
    }

    fn notify_policy(context: *anyopaque, io: Io) void {
        const self: *Shared = @ptrCast(@alignCast(context));
        self.policy_interrupt.store(true, .release);
        if (self.completion_queue) |queue|
            queue.putOneUncancelable(io, .{ .policy = {} }) catch {};
    }

    fn reset_epoch(self: *Shared) void {
        self.assigned = @splat(null);
        self.pex_notice_pending = false;
        self.dial_notice_pending = false;
        self.policy_interrupt.store(false, .release);
        self.workspace.candidates.reset_epoch();
    }

    fn configure(self: *Shared) !void {
        self.workspace.trust.reset();
        self.live_sync.attach(&self.workspace.live_deadlines);
        const piece_length = self.torrent.piece_length_bytes;
        self.staged = piece_length > self.piece_memory().len / memory_slots_min;
        if (self.staged) {
            self.slots_active = staged_slots_max;
        } else {
            const rounded = std.mem.alignForward(u64, @max(piece_length, 1), wire.block_bytes_max);
            const fitting = self.piece_memory().len / rounded;
            const target = download_peers.piece_slots_target(self.options.peer_memory);
            self.slots_active = @intCast(@max(@min(fitting, target, piece_slots_max), 1));
            self.reset_blocks();
        }
        const blocks_len = piece_length / wire.block_bytes_max +
            @intFromBool(piece_length % wire.block_bytes_max != 0);
        const capacity_blocks = blocks_len *| self.slots_active;
        self.queue_demand.capacity_blocks = std.math.lossyCast(u32, capacity_blocks);
        try self.workspace.picker.limit_slots(self.slots_active);
        try self.scheduler.limit_slots(self.slots_active);
        self.holepunch_enabled = self.holepunch_allowed();
        if (!self.holepunch_enabled) return;
        const settings = self.options.holepunch.?;
        self.workspace.holepunch.init(.{
            .self_endpoints = settings.self_endpoints,
            .accept_unsolicited_connect = settings.accept_unsolicited_connect and
                settings.multiplexer != null,
        });
    }

    fn reset_blocks(self: *Shared) void {
        self.workspace.streams.reset();
        self.handover = .{};
        if (!self.staged) self.workspace.blocks.reset(self.block_memory(), .{
            .piece_length_bytes = self.torrent.piece_length_bytes,
            .slots_len = self.slots_active,
        });
    }

    fn holepunch_allowed(self: *const Shared) bool {
        if (self.options.holepunch == null or self.options.ssl_route != null) return false;
        if (self.torrent.private_torrent or self.options.proxy != null) return false;
        return self.options.transport == .utp or self.options.transport_fallback;
    }

    fn open_stages(self: *Shared) !void {
        if (!self.staged) return;
        errdefer self.close_stages();
        for (&self.stages, &self.workspace.stages) |*stage, *workspace| {
            stage.* = try stage_module.Stage.open(self.io, workspace);
        }
    }

    fn close_stages(self: *Shared) void {
        for (&self.stages) |*stage| {
            if (stage.*) |*active| active.close();
            stage.* = null;
        }
    }

    fn untake_candidate(self: *Shared, worker: u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const index = self.assigned[worker] orelse return;
        self.workspace.candidates.records[index].status = .queued;
        self.assigned[worker] = null;
    }

    fn set_inbound(self: *Shared, inbound: ?incoming_tcp.Inbound) void {
        self.inbound = inbound;
        const route = inbound orelse {
            self.listen_port = null;
            return;
        };
        self.listen_port = if (route.listen_port == 0) null else route.listen_port;
    }

    fn notify_inbound(context: *anyopaque, io: Io) void {
        const self: *Shared = @ptrCast(@alignCast(context));
        if (self.completion_queue) |queue|
            queue.putOneUncancelable(io, .{ .inbound = {} }) catch {};
    }

    fn mark_connecting(self: *Shared, worker: u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.connecting_since_ms[worker] = now_ms(self.io);
        self.leaving.unset(worker);
    }

    fn mark_left(self: *Shared, worker: u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.connecting_since_ms[worker] = null;
        self.leaving.unset(worker);
        self.evict[worker].store(false, .release);
    }

    fn admit_incoming(self: *Shared, worker: u8, accepted: incoming_tcp.Accepted) !void {
        if (!proxy.exposure(self.options.proxy).incoming_peers) return error.ProxyExposureDenied;
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (self.connected_addresses[worker] != null) return error.InvalidPeerIndex;
        const origin = if (accepted.remote_override) |value| value.address else null;
        if (origin) |real| if (self.workspace.candidates.refused(real))
            return error.IpAddressBanned;
        const admission = try self.workspace.candidates.admit_incoming(
            accepted.stream.socket.address,
        );
        self.assigned[worker] = admission.index;
        self.incoming_worker[worker] = true;
        self.workspace.inbound[worker] = accepted;
        self.inbound_waiting.set(worker);
        self.inbound_admitted +|= 1;
        self.evict[worker].store(false, .release);
    }

    fn untake_incoming(self: *Shared, worker: u8) ?incoming_tcp.Accepted {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const accepted = self.pop_inbound(worker);
        self.incoming_worker[worker] = false;
        if (self.assigned[worker]) |index| self.workspace.candidates.finish(index);
        self.assigned[worker] = null;
        self.clear_mismatched(worker);
        return accepted;
    }

    fn take_incoming(self: *Shared, worker: u8) ?incoming_tcp.Accepted {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.pop_inbound(worker);
    }

    fn pop_inbound(self: *Shared, worker: u8) ?incoming_tcp.Accepted {
        if (!self.inbound_waiting.isSet(worker)) return null;
        self.inbound_waiting.unset(worker);
        return self.workspace.inbound[worker];
    }

    fn refuse_inbound(self: *Shared, accepted: incoming_tcp.Accepted) void {
        accepted.close(self.io);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.inbound_refused +|= 1;
    }

    fn request_room(self: *Shared, limit: usize) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.place_opening(limit)) return true;
        const victim = incoming_peers.replacement(.{
            .connecting_since_ms = self.connecting_since_ms[0..limit],
            .peers_max = @intCast(limit),
        }) orelse return false;
        self.evict[victim].store(true, .release);
        return true;
    }

    fn place_opening(self: *const Shared, limit: usize) bool {
        for (0..limit) |worker| {
            if (self.leaving.isSet(worker) or self.evict[worker].load(.acquire)) return true;
        }
        return false;
    }

    fn identified(self: *Shared, worker: u8, peer: Identity) Identified {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.connecting_since_ms[worker] = null;
        if (self.evict[worker].load(.acquire)) return .drop;
        const remote_id = peer.peer_id;
        const candidate = direction(self.incoming_worker[worker]);
        for (self.remote_ids, 0..) |entry, other| {
            const known = entry orelse continue;
            if (other == worker or !std.mem.eql(u8, &known, &remote_id)) continue;
            if (self.incoming_worker[other] == self.incoming_worker[worker]) continue;
            const address = self.connected_addresses[other] orelse continue;
            if (!candidates.same_ip(address, peer.address)) continue;
            const keep = incoming_peers.keep_candidate(.{
                .local_id = self.options.peer_id,
                .remote_id = remote_id,
                .candidate = candidate,
                .existing = direction(self.incoming_worker[other]),
            });
            self.duplicates_closed +|= 1;
            if (!keep) return .drop;
            self.evict[other].store(true, .release);
            self.remote_ids[other] = null;
        }
        if (!self.options.allow_multiple_connections_per_ip and
            !candidates.loopback(peer.address) and self.ip_connected(worker, peer.address))
        {
            self.duplicates_closed +|= 1;
            return .drop;
        }
        self.remote_ids[worker] = remote_id;
        return .keep;
    }

    fn ip_connected(self: *const Shared, worker: u8, address: Io.net.IpAddress) bool {
        for (self.connected_addresses, 0..) |entry, other| {
            if (other == worker) continue;
            const connected_address = entry orelse continue;
            if (self.evict[other].load(.acquire)) continue;
            if (candidates.same_ip(connected_address, address)) return true;
        }
        return false;
    }

    fn learn_listen_port(self: *Shared, worker: u8, port: ?u16) !void {
        const listen_port = port orelse return;
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        if (!self.incoming_worker[worker]) return;
        const index = self.assigned[worker] orelse return;
        const address = try self.workspace.candidates.learn_listen_port(index, listen_port) orelse
            return;
        if (self.torrent.private_torrent) return;
        const canonical = publication_address(address) orelse return;
        if (self.published.entries[worker]) |*published| published.address = canonical;
        self.published_listening[worker] = self.published.entries[worker] != null;
        _ = self.published_generation.fetchAdd(1, .release);
    }

    fn set_class(self: *Shared, worker: u8, bypass: bool) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.unchoke_bypass[worker] = bypass;
    }

    fn drop_pieces(self: *Shared) void {
        self.workspace.picker.reset();
        self.reset_blocks();
        for (0..piece_slots_max) |slot| self.scheduler.release(@intCast(slot)) catch {};
    }

    fn prepare_pieces(self: *Shared) void {
        self.drop_pieces();
        const length = (self.scheduler.piece_count + 7) / 8;
        for (self.workspace.excluded[0..length], self.scheduler.verified[0..length], 0..) |
            *excluded,
            verified,
            index,
        | {
            const wanted: u8 = if (self.scheduler.wanted) |mask| mask[index] else 0xff;
            excluded.* = verified | ~wanted;
        }
        @memset(self.workspace.contributors[0..self.slots_active], @splat(null));
        @memset(&self.workspace.suggested, 0);
        self.core.slot_sole = @splat(null);
        self.core.slot_mixed = @splat(false);
        self.workspace.trust.clear_staged();
        self.utp_used = @splat(false);
        self.worker_transport = @splat(null);
        self.unchoke_bypass = @splat(false);
        self.holepunch_len = 0;
        self.dials = @splat(null);
        self.dial_target = @splat(null);
        self.leaving = .empty;
    }

    fn copy_verified(self: *Shared, output: []u8) ![]const u8 {
        try self.mutex.lock(self.io);
        defer self.mutex.unlock(self.io);
        const layout = try tcp.layout_for(self.torrent);
        const length = layout.bitfield_bytes_len();
        if (output.len < length) return error.BufferTooSmall;
        @memcpy(output[0..length], self.workspace.verified[0..length]);
        return output[0..length];
    }

    fn holepunch_handshake(self: *Shared, worker: u8, extension_id: ?u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (extension_id) |value| pex_publish.set_flag(
            &self.published.entries[worker],
            pex_publish.flag_holepunch,
            value != 0,
        );
        self.published_ready[worker] = true;
        _ = self.published_generation.fetchAdd(1, .release);
        if (!self.holepunch_enabled) return;
        self.workspace.holepunch.on_extension_handshake(worker, extension_id) catch {};
    }

    fn holepunch_message(self: *Shared, worker: u8, payload: []const u8) void {
        if (!self.holepunch_enabled) return;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const time_ms: u64 = @intCast(@max(now_ms(self.io), 0));
        self.workspace.holepunch.on_extension_message(worker, payload, time_ms) catch {};
    }

    fn holepunch_connect_failed(self: *Shared, address: Io.net.IpAddress) void {
        if (!self.holepunch_enabled or self.holepunch_multiplexer() == null) return;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const time_ms: u64 = @intCast(@max(now_ms(self.io), 0));
        _ = self.workspace.holepunch.on_connect_failed(address, time_ms) catch {};
    }

    fn holepunch_dial_finished(self: *Shared, address: Io.net.IpAddress) void {
        if (!self.holepunch_enabled) return;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.workspace.holepunch.on_dial_finished(address);
    }

    fn holepunch_multiplexer(self: *const Shared) ?*utp_mux.Multiplexer {
        const settings = self.options.holepunch orelse return null;
        return settings.multiplexer;
    }

    fn holepunch_outbox(self: *Shared, worker: u8, output: []HolepunchAction) ![]HolepunchAction {
        if (!self.holepunch_enabled) return output[0..0];
        const sends = notice: {
            try self.mutex.lock(self.io);
            defer self.mutex.unlock(self.io);
            const driver = &self.workspace.holepunch;
            driver.tick(@intCast(@max(now_ms(self.io), 0)));
            const free = self.holepunch_queue[self.holepunch_len..];
            self.holepunch_len += driver.poll(free).len;
            const dialed = self.route_dials();
            const count = self.take_sends(worker, output);
            if (!dialed or self.dial_notice_pending) break :notice output[0..count];
            self.dial_notice_pending = true;
            if (self.completion_queue) |queue|
                queue.putOneUncancelable(self.io, .{ .dial = {} }) catch {};
            break :notice output[0..count];
        };
        return sends;
    }

    fn route_dials(self: *Shared) bool {
        var dialed = false;
        var kept: usize = 0;
        for (self.holepunch_queue[0..self.holepunch_len]) |action| {
            switch (action) {
                .send => {
                    self.holepunch_queue[kept] = action;
                    kept += 1;
                },
                .dial => |dial| dialed = self.queue_dial(dial) or dialed,
                .failed => {},
            }
        }
        self.holepunch_len = kept;
        return dialed;
    }

    fn queue_dial(self: *Shared, dial: HolepunchAction.Dial) bool {
        if (!self.dial_permitted(dial.endpoint)) {
            self.workspace.holepunch.on_dial_finished(dial.endpoint);
            return false;
        }
        for (&self.dials) |*slot| {
            if (slot.* != null) continue;
            slot.* = .{ .address = dial.endpoint, .deadline_ms = dial.deadline_ms };
            return true;
        }
        self.workspace.holepunch.on_dial_finished(dial.endpoint);
        return false;
    }

    fn dial_permitted(self: *Shared, address: Io.net.IpAddress) bool {
        if (self.holepunch_multiplexer() == null) return false;
        if (self.torrent.private_torrent or self.options.proxy != null) return false;
        if (self.options.peer_filter) |filter| {
            if (!filter.allows(self.io, address)) return false;
        }
        const pool = &self.workspace.candidates;
        if (pool.refused(address)) return false;
        for (pool.records[0..pool.len]) |record| {
            if (record.status == .banned and record.address.eql(&address)) return false;
        }
        for (self.connected_addresses) |connected_address| {
            const value = connected_address orelse continue;
            if (value.eql(&address)) return false;
        }
        return true;
    }

    fn take_sends(self: *Shared, worker: u8, output: []HolepunchAction) usize {
        var count: usize = 0;
        var kept: usize = 0;
        for (self.holepunch_queue[0..self.holepunch_len]) |action| {
            const mine = action == .send and action.send.peer_id == worker;
            if (mine and count < output.len) {
                output[count] = action;
                count += 1;
                continue;
            }
            self.holepunch_queue[kept] = action;
            kept += 1;
        }
        self.holepunch_len = kept;
        return count;
    }

    fn drop_holepunch_sends(self: *Shared, worker: u8) void {
        var kept: usize = 0;
        for (self.holepunch_queue[0..self.holepunch_len]) |action| {
            if (action == .send and action.send.peer_id == worker) continue;
            self.holepunch_queue[kept] = action;
            kept += 1;
        }
        self.holepunch_len = kept;
    }

    fn take_dial(self: *Shared) ?Dial {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.dial_notice_pending = false;
        for (&self.dials) |*slot| {
            const dial = slot.* orelse continue;
            slot.* = null;
            return dial;
        }
        return null;
    }
};

const urgent_scan_max = 16;
const evict_poll_ms = 5;

fn next_piece_in(mask: []const u8, piece_count: u32, first: u32) ?u32 {
    var index = first;
    while (index < piece_count) {
        const byte = mask[index / 8] & (@as(u8, 0xff) >> @intCast(index % 8));
        if (byte != 0) {
            const found = (index / 8) * 8 + @clz(byte);
            return if (found < piece_count) found else null;
        }
        index = (index / 8 + 1) * 8;
    }
    return null;
}

const block_of = swarm_core.block_of;

fn block_request(torrent: torrent_module.Torrent, block: block_picker.Block) !wire.Request {
    const info = try piece_module.info(torrent, block.piece_index);
    const begin = block.block_index * wire.block_bytes_max;
    if (begin >= info.length_bytes) return error.InvalidBlock;
    return .{
        .piece_index = block.piece_index,
        .begin_bytes = begin,
        .length_bytes = @min(wire.block_bytes_max, info.length_bytes - begin),
    };
}

pub fn transfer(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !void {
    const wanted = prepare_transfer(io, torrent, options, workspace) catch |err|
        return local_failure(err);
    if (options.handoff) |stash| stash.reset();
    errdefer if (options.handoff) |stash| stash.close_stored(io);
    workspace.upload.reset();
    defer workspace.upload.deinit();
    workspace.trackers.reset();
    in_place.assign_defaults(@TypeOf(workspace.smart_ban), &workspace.smart_ban);
    @memset(&workspace.share_allowed, 0);
    load_transfer(io, torrent, options, workspace, wanted) catch |err|
        return local_failure(err);
    var shared = Shared{
        .io = io,
        .torrent = torrent,
        .options = options,
        .workspace = workspace,
        .scheduler = Scheduler.init(torrent.piece_count(), &workspace.verified) catch |err|
            return local_failure(err),
        .choker = choker_module.Choker.init(options.choking, random_seed(io)) catch |err|
            return local_failure(err),
    };
    shared.configure() catch |err| return local_failure(err);
    shared.set_inbound(options.inbound);
    return run_transfer(&shared, wanted) catch |err| return shared.outcome(err);
}

fn prepare_transfer(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !?[]const u8 {
    _ = try tcp.layout_for(torrent);
    if (options.webseeds) |sources| {
        if (!sources.metadata_authenticated) return error.MetadataNotAuthenticated;
        if (sources.catalog.count > webseed.catalog.capacity or
            sources.addresses.len < sources.catalog.count) return error.InvalidWebseedCatalog;
        if (sources.timeout_ms == 0 or sources.timeout_ms > 60000) return error.InvalidTimeout;
        try webseed.client.validate_route(sources.route);
    }
    try validate_scheduling(options);
    if (options.start_index != 0 and options.start_index >= options.peers.len) {
        return error.InvalidPeerIndex;
    }
    if (options.verified_pieces) |bits| _ = try trusted_bitfield(torrent.piece_count(), bits);
    try validate_deadlines(options.piece_deadlines, torrent.piece_count());
    try prepare_stream_controller(io, torrent, options);
    if (options.progress) |progress| {
        progress.metadata(torrent.length_bytes, torrent.piece_count());
        progress.verifying();
    }
    return initial_wanted(torrent, options, workspace);
}

fn load_transfer(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
    wanted: ?[]const u8,
) !void {
    const layout = try tcp.layout_for(torrent);
    try load_verified(io, torrent, options, workspace, wanted);
    if (options.live) |live| {
        try live.publish_verified(workspace.verified[0..layout.bitfield_bytes_len()]);
    }
    if (options.progress) |progress| progress.verified(torrent, &workspace.verified);
    try workspace.picker.init_in_place(.{
        .piece_count = torrent.piece_count(),
        .piece_length_bytes = @intCast(torrent.piece_length_bytes),
        .last_piece_length_bytes = if (torrent.piece_count() == 0)
            0
        else
            (try piece_module.info(torrent, torrent.piece_count() - 1)).length_bytes,
    });
}

pub fn local_failure(err: anyerror) anyerror {
    if (err == error.Canceled or err == error.Timeout) return err;
    if (peer_failure.scope(@import("download.zig").Fatal, err) == .transfer) return err;
    return error.LocalTransferFailure;
}

fn run_transfer(shared: *Shared, wanted: ?[]const u8) !void {
    defer shared.store_candidates();
    const io = shared.io;
    const options = shared.options;
    if (options.policy != null) return run_controlled(shared);
    if (wanted) |bits| try shared.scheduler.select(bits);
    shared.base_wanted = wanted;
    try shared.reset_availability();
    try shared.capture_unfinished();
    try shared.sync_live_locked(true);
    if (shared.scheduler.complete()) {
        return tcp.finish_storage(io, options.storage, options.progress);
    }
    if (options.progress) |progress| progress.transferring();
    while (!try shared.settle_files()) {
        if (now_ms(io) >= options.deadline_ms) return error.Timeout;
        try verified_files.wait_readers(io);
    }
    try run_workers(shared);
    try tcp.finish_storage(io, options.storage, options.progress);
}

fn load_verified(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
    wanted: ?[]const u8,
) !void {
    if (options.verified_pieces) |bits| {
        const trusted = try trusted_bitfield(torrent.piece_count(), bits);
        @memset(&workspace.verified, 0);
        @memcpy(workspace.verified[0..trusted.len], trusted);
        return;
    }
    if (options.live) |live| live.begin_check();
    var publisher: ScanPublisher = .{ .live = options.live, .progress = options.progress };
    _ = try resume_module.scan_storage(io, options.storage, torrent, .{
        .piece = workspace.scratch_piece(),
        .deadline_ms = options.deadline_ms,
        .verified = &workspace.verified,
        .wanted = wanted,
        .observer = .{
            .context = &publisher,
            .piece_checked = ScanPublisher.piece_checked,
            .piece_verified = ScanPublisher.piece_verified,
        },
    });
}

const ScanPublisher = struct {
    live: ?*stream_module.Live,
    progress: ?*progress_module.Progress,

    fn piece_checked(context: *anyopaque) void {
        const self: *ScanPublisher = @ptrCast(@alignCast(context));
        if (self.live) |live| live.count_checked();
    }

    fn piece_verified(context: *anyopaque, index: u32, verified_bytes: u64) void {
        const self: *ScanPublisher = @ptrCast(@alignCast(context));
        if (self.live) |live| live.mark_verified(index) catch {};
        if (self.progress) |progress| progress.set_verified_bytes(verified_bytes);
    }
};

pub fn trusted_bitfield(piece_count: u32, bits: []const u8) ![]const u8 {
    if (piece_count > tcp.pieces_max) return error.InvalidResumeBitfield;
    const length_bytes = piece_count / 8 + @intFromBool(piece_count % 8 != 0);
    if (bits.len != length_bytes) return error.InvalidResumeBitfield;
    const spare_bits: u3 = @intCast((8 - piece_count % 8) % 8);
    if (spare_bits != 0) {
        const spare_mask = (@as(u8, 1) << spare_bits) - 1;
        if (bits[length_bytes - 1] & spare_mask != 0) return error.InvalidResumeBitfield;
    }
    return bits;
}

pub fn validate_deadlines(deadlines: []const block_picker.Deadline, piece_count: u32) !void {
    if (deadlines.len > block_picker.deadlines_max) return error.TooManyDeadlines;
    for (deadlines) |entry| {
        if (entry.piece_index >= piece_count) return error.InvalidPieceIndex;
    }
}

fn initial_wanted(
    torrent: torrent_module.Torrent,
    options: Options,
    workspace: *Workspace,
) !?[]const u8 {
    if (options.policy != null) return null;
    if (options.selected_set) |words| {
        return try selection.piece_mask_words(torrent, words, &workspace.wanted);
    }
    const bits = options.selected_files orelse return null;
    const files: selection.Files = .{ .bits = bits, .explicit = true };
    return try selection.piece_mask(torrent, files, &workspace.wanted);
}

fn validate_selection(torrent: torrent_module.Torrent, options: Options) !void {
    const words = options.selected_set orelse return;
    if (options.selected_files != null) return error.InvalidFileSelection;
    try selection.validate_words(torrent.files.len, words);
}

fn validate_scheduling(options: Options) !void {
    if (options.peers.len > peers_max) return error.TooManyPeers;
    try download_peers.validate_limit(.{
        .peers_max = options.peers_max,
        .arena = options.peer_memory,
    });
    if (options.peer_timeout_ms == 0 or options.peer_timeout_ms > 60000)
        return error.InvalidTimeout;
    _ = try request_window.queue_depth(.{
        .download_rate_bytes_s = null,
        .request_queue_time_ms = options.request_queue_time_ms,
        .depth_max = options.max_out_request_queue,
    });
    try options.choking.validate();
    if (options.share_mode) |mode| {
        if (mode.ratio_target == 0) return error.InvalidShareTarget;
    }
}

fn prepare_stream_controller(io: Io, torrent: torrent_module.Torrent, options: Options) !void {
    try validate_selection(torrent, options);
    const policy = options.policy orelse return;
    if (options.selected_set) |words| {
        try policy.configure_set(io, torrent.files.len, words);
        return policy.enable_streams(io, torrent.piece_count());
    }
    const mask = options.selected_files orelse
        @import("../torrent/file_policy.zig").file_mask(torrent.files.len);
    try policy.configure(io, torrent.files.len, mask);
    try policy.enable_streams(io, torrent.piece_count());
}

pub const WorkerFatal = peer_failure.Storage ||
    peer_failure.ErrorSetOf(network_monitor.Monitor.peer_failed) || error{
    InvalidPieceLease,
    PieceAlreadyVerified,
    InvalidWorkerIndex,
    InvalidPeerIndex,
    InvalidBlockState,
    PieceNotDownloading,
    PieceIncomplete,
    SlotBusy,
    InvalidSlotIndex,
    PieceAlreadyDownloading,
    InvalidTimeout,
    LocalTransferFailure,
    UploadIntegrityMismatch,
};

pub fn worker_scope(err: anyerror) peer_failure.Scope {
    return peer_failure.scope(WorkerFatal, err);
}

fn run_controlled(shared: *Shared) !void {
    const result = run_controlled_loop(shared);
    const incoming_result: anyerror!void = if (shared.options.incoming_seed) |incoming|
        if (result) incoming.hold_epoch(shared.io) else |_| incoming.stop_epoch(shared.io)
    else {};
    result catch |err| {
        if (err == error.Canceled) try incoming_result;
        return err;
    };
    try incoming_result;
}

fn run_controlled_loop(shared: *Shared) !void {
    const policy = shared.options.policy.?;
    if (shared.options.policy_timeout_ms == 0) return error.InvalidTimeout;
    const length = (shared.torrent.piece_count() + 7) / 8;
    shared.streams = try stream_plan_module.Plan.init(.{
        .piece_count = shared.torrent.piece_count(),
        .buffers = .{
            .wanted = shared.workspace.wanted[0..length],
            .required = shared.workspace.required[0..length],
            .urgent = shared.workspace.urgent[0..length],
            .verified = shared.workspace.verified[0..length],
        },
    });
    try shared.load_live();
    try shared.policy_context().initialize(shared.options.selected_files orelse
        @import("../torrent/file_policy.zig").file_mask(shared.torrent.files.len));
    try shared.load_candidates();
    while (true) {
        try shared.io.checkCancel();
        try stop_incoming(shared);
        if (policy.external_error(shared.io)) |failure| return failure;
        try apply_stream_work(shared);
        if (!try shared.settle_files()) {
            try wait_file_readers(shared);
            continue;
        }
        if (shared.options.incoming_seed) |incoming| try incoming.prepare_v1(
            shared.io,
            shared.torrent,
            shared.options.storage,
            shared.options.peer_id,
        );
        const state = policy.stream_state(shared.io);
        const finished = state.needs_flush or try shared.complete();
        if (!finished) try start_incoming(shared, false);
        if (finished) {
            if (try shared.complete())
                if (shared.options.incoming_seed) |incoming| incoming.publish_bound();
            try shared.policy_context().finish();
            const settled = policy.stream_state(shared.io);
            if (settled.requested_revision != settled.processed_revision) continue;
            if (try shared.complete()) {
                if (shared.options.return_when_whole and shared.whole()) return;
                try start_incoming(shared, true);
                shared.discard_idle_memory();
                try policy.wait_stream_change(shared.io, settled.requested_revision);
                continue;
            }
            try start_incoming(shared, false);
        }
        if (shared.options.progress) |progress| progress.transferring();
        _ = run_epoch_with(shared, Worker.run) catch |err| {
            shared.reset_epoch();
            if (err == error.WouldBlock and shared.files_refused()) {
                shared.failure = null;
                continue;
            }
            _ = try shared.complete();
            const pending = policy.stream_state(shared.io);
            if (worker_scope(err) == .peer and
                (pending.requested_revision != pending.processed_revision or pending.needs_flush))
                continue;
            return err;
        };
        shared.reset_epoch();
        _ = try shared.complete();
    }
}

fn wait_file_readers(shared: *Shared) !void {
    if (shared.options.progress) |progress| progress.transferring();
    try activate_stream_budget(shared, true);
    try verified_files.wait_readers(shared.io);
}

fn start_incoming(shared: *Shared, seeding: bool) !void {
    const incoming = shared.options.incoming_seed orelse return;
    if (seeding) return incoming.start_seeding_epoch(shared.io);
    const routed = try incoming.start_swarm_epoch(shared.io) orelse return;
    shared.set_inbound(routed);
}

fn stop_incoming(shared: *Shared) !void {
    shared.set_inbound(shared.options.inbound);
    const incoming = shared.options.incoming_seed orelse return;
    try incoming.stop_epoch(shared.io);
}

fn apply_stream_work(shared: *Shared) !void {
    const policy = shared.options.policy.?;
    const work = try policy.take_stream_work(shared.io, now_ms(shared.io)) orelse return;
    if (work.policy) |update| {
        apply_update(shared, update) catch |err| {
            shared.policy_context().fail_update(update.generation, err);
            try fail_stream_work(shared, work.stream.revision, err);
            return err;
        };
        if (policy.snapshot(shared.io).failure) |failure| {
            return fail_stream_work(shared, work.stream.revision, failure);
        }
    } else {
        activate_stream_budget(shared, false) catch |err| {
            try fail_stream_work(shared, work.stream.revision, err);
            return err;
        };
    }
    shared.policy_context().rebuild_streams(
        &work.stream.reservations,
        work.stream.revision,
    ) catch |err| {
        try fail_stream_work(shared, work.stream.revision, err);
        return err;
    };
    try policy.stream_applied(shared.io, work.stream.revision);
    try shared.policy_context().publish_stream_progress();
}

fn retarget_in_epoch(shared: *Shared) !bool {
    shared.policy_interrupt.store(false, .release);
    if (shared.options.policy) |policy| policy.acknowledge(shared.io);
    if (try retarget_stream_work(shared)) return true;
    shared.policy_interrupt.store(true, .release);
    return false;
}

fn retarget_stream_work(shared: *Shared) !bool {
    const policy = shared.options.policy orelse return false;
    if (policy.external_error(shared.io) != null) return false;
    if (policy.deadline_ms.load(.acquire) == 0) return false;
    try shared.mutex.lock(shared.io);
    defer shared.mutex.unlock(shared.io);
    const work = switch (try policy.take_retargetable_work(shared.io, now_ms(shared.io))) {
        .restart => return false,
        .idle => return true,
        .work => |value| value,
    };
    retarget_work(shared, work) catch |err| {
        if (err == error.Canceled) return err;
        if (work.policy) |update| shared.policy_context().fail_update(update.generation, err);
        try policy.stream_failed(shared.io, work.stream.revision, err);
        return false;
    };
    return !policy.stream_state(shared.io).needs_flush;
}

fn retarget_work(shared: *Shared, work: file_policy.WorkUpdate) !void {
    if (now_ms(shared.io) >= shared.options.deadline_ms) return error.Timeout;
    var context = shared.policy_context();
    context.retain_leases = true;
    if (work.policy) |update| try context.retarget(update);
    try context.rebuild_streams(&work.stream.reservations, work.stream.revision);
    shared.refresh_excluded();
    _ = shared.stream_revision.fetchAdd(1, .release);
    try shared.options.policy.?.stream_applied(shared.io, work.stream.revision);
    try context.publish_stream_progress();
}

fn fail_stream_work(shared: *Shared, revision: u64, failure: anyerror) !void {
    const policy = shared.options.policy.?;
    try policy.stream_failed(shared.io, revision, failure);
    const active = try policy.stream_view(shared.io);
    try shared.policy_context().rebuild_streams(&active, revision);
    try shared.policy_context().publish_stream_progress();
}

fn activate_stream_budget(shared: *Shared, force: bool) !void {
    const policy = shared.options.policy.?;
    if (force or policy.deadline_ms.load(.acquire) == 0) {
        shared.options.deadline_ms = try transfer_deadline.finish_ms(.{
            .now_ms = now_ms(shared.io),
            .timeout_ms = shared.options.policy_timeout_ms,
        });
        policy.deadline_ms.store(shared.options.deadline_ms, .release);
    }
    if (now_ms(shared.io) >= shared.options.deadline_ms) return error.Timeout;
}

fn apply_update(shared: *Shared, update: file_policy.Update) !void {
    try activate_stream_budget(shared, true);
    shared.workspace.upload.deinit();
    shared.workspace.upload.reset();
    try shared.policy_context().apply(update);
}

fn run_workers(shared: *Shared) !void {
    return run_workers_with(shared, Worker.run);
}

fn run_workers_with(shared: *Shared, comptime operation: anytype) !void {
    try shared.load_candidates();
    _ = try run_epoch_with(shared, operation);
}

fn run_epoch_with(shared: *Shared, comptime operation: anytype) !Epoch {
    try shared.reset_availability();
    shared.prepare_pieces();
    try shared.open_stages();
    defer shared.close_stages();
    try shared.restore_unfinished();
    shared.open_verifying();
    defer shared.sync_live_locked(true) catch {};
    defer shared.drop_pieces();
    const epoch = run_epoch_workers(shared, operation) catch |err| {
        shared.verifying.close(shared.io, false);
        return err;
    };
    shared.verifying.close(shared.io, true);
    return epoch;
}

fn run_epoch_workers(shared: *Shared, comptime operation: anytype) !Epoch {
    shared.webseed_cursor = 0;
    var completions: [workers_max + 8]Completion = undefined;
    var select = Select.init(shared.io, &completions);
    shared.completion_queue = &select.queue;
    defer {
        if (shared.options.policy) |policy| policy.detach(shared.io, shared);
        if (shared.options.live) |live| live.peers.detach(shared.io, shared);
        detach_inbound(shared);
        select.cancelDiscard();
        shared.completion_queue = null;
        close_inbound(shared);
    }
    try attach_signals(shared, &select);
    var state: EpochState = .{};
    stack_trim.release_unused();
    const limit = shared.options.peers_max;
    while (true) {
        try shared.take_peers();
        if (shared.policy_interrupt.load(.acquire) and !try retarget_in_epoch(shared))
            return .policy;
        if (try shared.complete()) {
            if (shared.handoff_stash() != null) try settle_workers(&select, shared, &state);
            select.cancelDiscard();
            _ = try shared.complete();
            return .completed;
        }
        const allowed = shared.peers_allowed();
        try admit_inbound(&select, shared, state.active[0..allowed]);
        const starved = try start_idle(&select, shared, state.active[0..allowed], operation);
        const idle = std.mem.allEqual(bool, state.active[0..limit], false);
        if (idle) {
            if (shared.verifying.assist(shared.io) or try shared.complete()) continue;
            if (!starved and shared.inbound == null) return exhausted_failure(
                state.last_error,
                now_ms(shared.io),
                shared.options.deadline_ms,
            );
            if (now_ms(shared.io) >= shared.options.deadline_ms) return error.Timeout;
            if (starved) {
                const wait_ms: i64 = if (shared.peer_refused) poll_ms else 1;
                try shared.io.sleep(.fromMilliseconds(wait_ms), .awake);
                continue;
            }
            try state.redial(shared);
        } else state.redial_due_ms = 0;
        if (idle or starved or shared.parked != null) try state.start_tick(&select, shared);
        if (std.mem.allEqual(bool, state.active[0..allowed], true))
            try shared.consider_eviction();
        if (try state.handle(shared, try select.await())) |epoch| return epoch;
    }
}

fn exhausted_failure(last_error: anyerror, current_ms: i64, deadline_ms: i64) anyerror {
    if (current_ms >= deadline_ms) return last_error;
    return peer_failure.peer_budget_failure(last_error);
}

test "swarm: exhausted peers that timed out before the deadline keep the transfer waiting" {
    const peer_wait = @import("peer_wait.zig");
    const exhausted = exhausted_failure(error.Timeout, 1000, 2000);
    try std.testing.expectEqual(error.PeerTimeout, exhausted);
    try std.testing.expect(peer_wait.awaiting(exhausted));
    try std.testing.expectEqual(error.Timeout, exhausted_failure(error.Timeout, 2000, 2000));
    try std.testing.expect(!peer_wait.awaiting(exhausted_failure(error.Timeout, 2001, 2000)));
    const refused = exhausted_failure(error.ConnectionRefused, 1000, 2000);
    try std.testing.expectEqual(error.ConnectionRefused, refused);
    try std.testing.expectEqual(error.NoPeers, exhausted_failure(error.NoPeers, 1000, 2000));
}

const EpochState = struct {
    active: [workers_max]bool = @splat(false),
    last_error: anyerror = error.NoPeers,
    ticking: bool = false,
    redial_due_ms: i64 = 0,
    redials: u8 = 0,

    fn redial(self: *EpochState, shared: *Shared) !void {
        const time_ms = now_ms(shared.io);
        try shared.mutex.lock(shared.io);
        defer shared.mutex.unlock(shared.io);
        if (shared.block_received) self.redials = 0;
        shared.block_received = false;
        if (self.redial_due_ms == 0) {
            self.redial_due_ms = time_ms + known_retry_delay_ms(self.redials);
            return;
        }
        if (time_ms < self.redial_due_ms) return;
        self.redial_due_ms = 0;
        self.redials +|= 1;
        shared.workspace.candidates.requeue_done();
    }

    fn start_tick(self: *EpochState, select: *Select, shared: *Shared) !void {
        if (self.ticking) return;
        select.concurrent(.tick, wait_tick, .{shared.io}) catch |err| {
            if (err != error.ConcurrencyUnavailable) return err;
            return shared.io.sleep(.fromMilliseconds(1), .awake);
        };
        self.ticking = true;
    }

    fn handle(self: *EpochState, shared: *Shared, completion: Completion) !?Epoch {
        switch (completion) {
            .pex => try shared.consume_notice(),
            .dial => {},
            .tick => self.ticking = false,
            .inbound => if (shared.inbound) |inbound| inbound.queue.acknowledge(shared.io),
            .peers => if (shared.options.live) |live|
                live.peers.acknowledge(shared.io, shared.peer_revision),
            .policy => if (!try retarget_in_epoch(shared)) return .policy,
            .expiry => return .policy,
            .worker => |result| {
                self.active[result.worker] = false;
                shared.mark_left(result.worker);
                if (shared.assigned[result.worker] != null)
                    try shared.finish_candidate(result.worker, result.failure);
                if (result.failure) |failure| {
                    if (worker_scope(failure) == .transfer) return failure;
                    self.last_error = failure;
                }
            },
        }
        return null;
    }
};

fn settle_workers(select: *Select, shared: *Shared, state: *EpochState) !void {
    const limit = shared.options.peers_max;
    shared.evict_connecting();
    const settle_ms = @min(shared.options.peer_timeout_ms, seed_handoff.settle_ms_max);
    const finish_ms = now_ms(shared.io) + settle_ms + poll_ms;
    while (!std.mem.allEqual(bool, state.active[0..limit], false)) {
        if (now_ms(shared.io) >= finish_ms) return;
        try state.start_tick(select, shared);
        switch (try select.await()) {
            .worker => |result| {
                state.active[result.worker] = false;
                shared.mark_left(result.worker);
                if (shared.assigned[result.worker] != null)
                    try shared.finish_candidate(result.worker, result.failure);
            },
            .tick => state.ticking = false,
            .inbound => if (shared.inbound) |inbound| inbound.queue.acknowledge(shared.io),
            .peers => if (shared.options.live) |live|
                live.peers.acknowledge(shared.io, shared.peer_revision),
            .pex => try shared.consume_notice(),
            .dial, .policy, .expiry => {},
        }
    }
}

fn wait_tick(io: Io) void {
    io.sleep(.fromMilliseconds(poll_ms), .awake) catch {};
}

fn detach_inbound(shared: *Shared) void {
    const inbound = shared.inbound orelse return;
    inbound.queue.detach(shared.io, shared);
}

fn drop_inbound(shared: *Shared) void {
    detach_inbound(shared);
    shared.inbound = null;
}

fn close_inbound(shared: *Shared) void {
    if (shared.parked) |parked| shared.refuse_inbound(parked.accepted);
    shared.parked = null;
    for (0..workers_max) |worker| {
        const pending = shared.untake_incoming(@intCast(worker)) orelse continue;
        pending.close(shared.io);
    }
}

fn admit_inbound(select: *Select, shared: *Shared, active: []bool) !void {
    if (!try admit_parked(select, shared, active)) return;
    while (shared.inbound) |inbound| {
        const accepted = inbound.queue.take(shared.io, inbound.ticket) catch |err| {
            if (err == error.Canceled) return err;
            drop_inbound(shared);
            return;
        } orelse return;
        if (!try place_inbound(select, shared, active, accepted)) return;
    }
}

fn admit_parked(select: *Select, shared: *Shared, active: []bool) !bool {
    const parked = shared.parked orelse return true;
    if (free_worker(active) != null) {
        shared.parked = null;
        return place_inbound(select, shared, active, parked.accepted);
    }
    if (now_ms(shared.io) < parked.expires_ms) {
        _ = shared.request_room(active.len);
        return false;
    }
    shared.parked = null;
    shared.refuse_inbound(parked.accepted);
    return true;
}

fn place_inbound(
    select: *Select,
    shared: *Shared,
    active: []bool,
    accepted: incoming_tcp.Accepted,
) !bool {
    const worker = free_worker(active) orelse {
        if (!shared.request_room(active.len)) {
            shared.refuse_inbound(accepted);
            return true;
        }
        shared.parked = .{
            .accepted = accepted,
            .expires_ms = now_ms(shared.io) + shared.options.peer_timeout_ms,
        };
        return false;
    };
    shared.admit_incoming(worker, accepted) catch |err| {
        shared.refuse_inbound(accepted);
        if (err == error.Canceled) return err;
        return true;
    };
    const address = accepted.stream.socket.address;
    start_worker(select, shared, worker, address, Worker.run_incoming) catch |err| {
        if (shared.untake_incoming(worker)) |pending| shared.refuse_inbound(pending);
        if (err == error.ConcurrencyUnavailable) return false;
        return err;
    };
    active[worker] = true;
    return true;
}

fn free_worker(active: []const bool) ?u8 {
    for (active, 0..) |running, worker| if (!running) return @intCast(worker);
    return null;
}

fn start_idle(
    select: *Select,
    shared: *Shared,
    active: []bool,
    comptime operation: anytype,
) !bool {
    shared.peer_refused = false;
    for (active, 0..) |*running, worker| {
        if (running.*) continue;
        running.* = start_available(select, shared, @intCast(worker), operation) catch |err| {
            if (err == error.ConnectionCapacityExceeded) return true;
            if (err != error.ConcurrencyUnavailable) return err;
            return true;
        };
    }
    return false;
}

fn start_available(
    select: *Select,
    shared: *Shared,
    worker: u8,
    comptime operation: anytype,
) !bool {
    shared.evict[worker].store(false, .release);
    shared.mismatched[worker].store(false, .release);
    if (worker == 0) if (shared.options.webseeds) |sources| if (sources.connections_max != 0) {
        if (sources.refresh(shared.io)) shared.webseed_cursor = 0;
        while (shared.webseed_cursor < sources.catalog.count) {
            const index = shared.webseed_cursor;
            shared.webseed_cursor += 1;
            if (sources.catalog.disabled[index]) continue;
            shared.active_webseed = index;
            const address = sources.addresses[index];
            start_worker(select, shared, worker, address, WebseedWorker.run) catch |err|
                {
                    shared.webseed_cursor -= 1;
                    return err;
                };
            return true;
        }
    };
    try shared.hold_budget(worker);
    const started = start_peer(select, shared, worker, operation) catch |err| {
        shared.drop_budget(worker);
        return err;
    };
    if (!started) shared.drop_budget(worker);
    return started;
}

fn start_peer(select: *Select, shared: *Shared, worker: u8, comptime operation: anytype) !bool {
    if (shared.holepunch_multiplexer() != null) if (shared.take_dial()) |dial| {
        shared.dial_target[worker] = dial;
        shared.mark_connecting(worker);
        start_worker(select, shared, worker, dial.address, Worker.run_dial) catch |err| {
            shared.mark_left(worker);
            shared.dial_target[worker] = null;
            shared.holepunch_dial_finished(dial.address);
            return err;
        };
        return true;
    };
    errdefer shared.release_transport(worker);
    const entry = try shared.take_candidate(worker) orelse {
        shared.release_transport(worker);
        return false;
    };
    shared.mark_connecting(worker);
    start_worker(select, shared, worker, entry.address, operation) catch |err| {
        shared.mark_left(worker);
        shared.untake_candidate(worker);
        return err;
    };
    return true;
}

const WebseedWorker = struct {
    const Fetched = enum { completed, committed, abandoned };

    fn run(shared: *Shared, worker: u8, address: Io.net.IpAddress) Result {
        defer shared.release(worker);
        download(shared, worker, address) catch |err| {
            const failure = if (webseed.adapter.source_failure(err))
                error.WebseedUnavailable
            else
                shared.failed(err);
            return .{ .worker = worker, .failure = failure };
        };
        return .{ .worker = worker, .failure = null };
    }

    fn download(shared: *Shared, worker: u8, address: Io.net.IpAddress) !void {
        const layout = try tcp.layout_for(shared.torrent);
        const workspace = try shared.claim_space(worker);
        const available = workspace.available[0..layout.bitfield_bytes_len()];
        @memset(available, 0xff);
        const tail: u3 = @intCast(shared.scheduler.piece_count % 8);
        if (tail != 0) available[available.len - 1] = @as(u8, 0xff) << @intCast(8 - @as(u4, tail));
        try shared.observe(worker, .{ .bitfield = available }, available);
        while (!try shared.complete()) {
            try shared.io.checkCancel();
            if (now_ms(shared.io) >= shared.options.deadline_ms) return error.Timeout;
            const claim = try shared.claim_webseed(worker, available) orelse return;
            const slot = claim.slot orelse {
                if (shared.policy_interrupt.load(.acquire)) return;
                try shared.io.sleep(.fromMilliseconds(poll_ms), .awake);
                continue;
            };
            const fetched = fetch(shared, address, slot, claim.index.?) catch |err| {
                post_url_seed(shared, err);
                shared.release_slot(slot);
                return err;
            };
            switch (fetched) {
                .completed => return,
                .committed => {},
                .abandoned => {
                    shared.release_slot(slot);
                    return;
                },
            }
        }
    }

    fn fetch(shared: *Shared, address: Io.net.IpAddress, slot: u8, index: u32) !Fetched {
        const sources = shared.options.webseeds orelse return error.InvalidWebseedCatalog;
        const finish_ms = try transfer_deadline.operation_finish_ms(.{
            .now_ms = now_ms(shared.io),
            .finish_ms = shared.options.deadline_ms,
            .timeout_ms = sources.timeout_ms,
        });
        try webseed.adapter.download_v1(
            shared.io,
            shared.torrent,
            sources.catalog,
            sources.stage,
            .{
                .source_index = shared.active_webseed,
                .piece_index = index,
                .options = .{
                    .address = address,
                    .route = sources.route,
                    .proxy = if (sources.route == .direct) shared.options.proxy else null,
                    .metadata_authenticated = sources.metadata_authenticated,
                    .tls_root_der = sources.tls_root_der,
                    .deadline = deadline(finish_ms).deadline,
                },
            },
            sources.workspace,
        );
        if (!sources.stage.ready()) return error.StageNotVerified;
        try shared.io.checkCancel();
        if (shared.policy_interrupt.load(.acquire)) return .abandoned;
        const info = try piece_module.info(shared.torrent, index);
        const completed = shared.commit_staged(slot, info, sources.stage) catch |err|
            return shared.record_failure(err);
        return if (completed) .completed else .committed;
    }
};

fn post_url_seed(shared: *Shared, failure: anyerror) void {
    if (failure == error.Canceled) return;
    const sink = shared.options.alert_sink orelse return;
    sink.post_error(shared.io, .url_seed, failure, .{ .file = shared.active_webseed });
}

fn attach_signals(shared: *Shared, select: *Select) !void {
    if (shared.options.policy) |policy| try policy.attach(shared.io, .{
        .context = shared,
        .notify = Shared.notify_policy,
    });
    if (shared.options.live) |live| try live.peers.attach(shared.io, .{
        .context = shared,
        .notify = Shared.notify_peers,
    });
    if (shared.inbound) |inbound| inbound.queue.attach(shared.io, inbound.ticket, .{
        .context = shared,
        .notify = Shared.notify_inbound,
    }) catch |err| {
        if (err == error.Canceled) return err;
        shared.inbound = null;
    };
    if (shared.streams != null) {
        const state = shared.options.policy.?.stream_state(shared.io);
        if (state.next_expiry_ms) |expires_ms| try select.concurrent(
            .expiry,
            wait_stream_expiry,
            .{ shared.io, @min(expires_ms, shared.options.deadline_ms) },
        );
    }
}

fn wait_stream_expiry(io: Io, expires_ms: i64) void {
    deadline(expires_ms).sleep(io) catch {};
}

fn start_worker(
    select: *Select,
    shared: *Shared,
    index: u8,
    address: Io.net.IpAddress,
    comptime operation: anytype,
) !void {
    if (now_ms(shared.io) >= shared.options.deadline_ms) return error.Timeout;
    _ = shared.claim_space(index) catch return error.ConcurrencyUnavailable;
    try select.concurrent(.worker, operation, .{ shared, index, address });
}

const Connect = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    encryption: ?tcp_peer.Encryption = null,
    proxy: ?proxy.Config = null,
    transport: tcp.Transport,
    address: Io.net.IpAddress,
    timeout_ms: u32,
    finish_ms: i64,
    global_finish_ms: i64,
    workspace: *utp.Workspace,
    multiplexer: ?*utp_mux.Multiplexer = null,
    utp_relay: ?*utp_mux.Multiplexer = null,
    utp_tuning: ?*utp_mux.TuningSource = null,
    ssl_route: ?ssl_torrents.PeerRoute = null,
    socket: socket_options.Options = .{},
};
const ChannelOptions = struct { frame: []u8, layout: wire.Layout, timeout: Io.Timeout };
const UtpPeer = struct {
    stream: utp.Stream,
    encryption: ?*mse.duplex.Duplex = null,
    settings: ?tcp_peer.Encryption = null,

    fn open(io: Io, options: Connect) !UtpPeer {
        if (options.peer_filter) |filter| try filter.require_peer(io, options.address);
        try require_utp_dial(options.proxy, options.utp_relay);
        var result: UtpPeer = .{
            .stream = try connect_utp(io, options),
            .settings = options.encryption,
        };
        const outcome = tcp_peer.secure_utp(io, &result.stream, .{
            .encryption = options.encryption,
            .address = options.address,
            .timeout = deadline(options.finish_ms),
        }) catch |err| {
            result.stream.abandon();
            return err;
        };
        switch (outcome) {
            .plaintext => {},
            .encrypted => |state| result.encryption = state,
            .retry_plaintext => {
                result.stream.abandon();
                result.stream = try connect_utp(io, options);
            },
        }
        return result;
    }

    fn secure_dialed(
        self: *UtpPeer,
        io: Io,
        encryption: ?tcp_peer.Encryption,
        finish_ms: i64,
    ) !void {
        self.settings = encryption;
        const outcome = try tcp_peer.secure_utp(io, &self.stream, .{
            .encryption = encryption,
            .address = self.stream.address,
            .timeout = deadline(finish_ms),
        });
        switch (outcome) {
            .plaintext => {},
            .encrypted => |state| self.encryption = state,
            .retry_plaintext => return error.InvalidHandshake,
        }
    }

    fn connect_utp(io: Io, options: Connect) !utp.Stream {
        if (options.utp_relay) |relay_mux| return connect_shared(io, relay_mux, options);
        if (options.multiplexer) |shared_mux| {
            if (connect_shared(io, shared_mux, options)) |stream| return stream else |err| {
                if (err != error.UtpMuxFull and err != error.UtpAddressFamilyMismatch)
                    return err;
            }
        }
        return utp.Stream.connect(io, .{
            .address = options.address,
            .timeout_ms = options.timeout_ms,
            .finish_us = try microseconds(options.finish_ms),
            .connection_finish_us = try microseconds(options.global_finish_ms),
            .tuning_source = options.utp_tuning,
        }, options.workspace);
    }

    fn connect_shared(io: Io, shared_mux: *utp_mux.Multiplexer, options: Connect) !utp.Stream {
        const lifetime_us = try microseconds(options.global_finish_ms);
        const remaining_ms = std.math.sub(i64, options.finish_ms, now_ms(io)) catch
            return error.TimerOverflow;
        if (remaining_ms <= 0) return error.Timeout;
        const connect_ms: u32 = @intCast(@min(remaining_ms, options.timeout_ms));
        const handle = try holepunch_module.transport.reserve(io, shared_mux, .{
            .endpoint = options.address,
            .finish_us = lifetime_us,
            .timeout_ms = connect_ms,
        });
        return utp.Stream.connect_multiplexer(io, handle, .{
            .timeout_ms = connect_ms,
            .finish_us = lifetime_us,
        }, options.workspace);
    }

    fn deinit(self: *UtpPeer) void {
        if (self.encryption) |state| state.clear();
        self.stream.deinit();
    }

    fn handshake_failed(self: *const UtpPeer, io: Io) void {
        const attempt: mse.policy.Attempt = if (self.encryption != null)
            .encrypted_handshake
        else
            .plaintext_handshake;
        tcp_peer.utp_handshake_failed(io, self.settings, self.stream.address, attempt);
    }
};

const PeerConnection = union(enum) {
    tcp: tcp_peer.Connection,
    utp: UtpPeer,
    incoming: incoming_tcp.Accepted,
    handed_off: void,

    fn open(io: Io, options: Connect) !PeerConnection {
        if (options.ssl_route) |route| return .{ .tcp = try route.connect(io, .{
            .address = options.address,
            .timeout = deadline(options.finish_ms),
            .peer_filter = options.peer_filter,
        }) };
        return switch (options.transport) {
            .tcp => .{ .tcp = try tcp_peer.Connection.open(io, .{
                .address = options.address,
                .timeout = deadline(options.finish_ms),
                .peer_filter = options.peer_filter,
                .encryption = options.encryption,
                .proxy = options.proxy,
                .socket = options.socket,
            }) },
            .utp => .{ .utp = try UtpPeer.open(io, options) },
        };
    }

    fn deinit(self: *PeerConnection, io: Io) void {
        switch (self.*) {
            .tcp => |*connection| connection.close(io),
            .utp => |*peer| peer.deinit(),
            .incoming => |accepted| accepted.close(io),
            .handed_off => {},
        }
    }

    fn take_link(self: *PeerConnection) ?seed_handoff.Link {
        const link: seed_handoff.Link = switch (self.*) {
            .tcp => |connection| .{ .tcp = connection },
            .incoming => |accepted| .{ .routed = accepted },
            .utp => |peer| .{ .utp = .{ .stream = peer.stream, .encryption = peer.encryption } },
            .handed_off => return null,
        };
        self.* = .handed_off;
        return link;
    }

    fn channel(self: *PeerConnection, io: Io, options: ChannelOptions) tcp.Channel {
        var result: tcp.Channel = .{ .frame = options.frame, .layout = options.layout };
        switch (self.*) {
            .tcp => |connection| {
                result.network = .{
                    .io = io,
                    .stream = connection.stream,
                    .timeout = options.timeout,
                };
                result.ip_filter_lease = connection.filter_lease;
                result.encryption = connection.channel_encryption();
            },
            .utp => |*peer| {
                result.utp = &peer.stream;
                result.encryption = peer.encryption;
            },
            .incoming => |*accepted| {
                result.network = .{
                    .io = io,
                    .stream = accepted.stream,
                    .timeout = options.timeout,
                };
                result.ip_filter_lease = accepted.filter_lease;
                result.encryption = accepted.channel_encryption();
                result.handshake_prefix = accepted.prefix;
            },
            .handed_off => {},
        }
        result.set_timeout(options.timeout);
        return result;
    }

    fn handshake_failed(self: *const PeerConnection, io: Io) void {
        switch (self.*) {
            .tcp => |*connection| connection.handshake_failed(io),
            .utp => |*peer| peer.handshake_failed(io),
            .incoming, .handed_off => {},
        }
    }

    fn encrypted(self: *const PeerConnection) bool {
        return switch (self.*) {
            .tcp => |*connection| connection.channel_encryption() != null,
            .utp => |*peer| peer.encryption != null,
            .incoming => |*accepted| accepted.encryption != null,
            .handed_off => false,
        };
    }

    fn rc4(self: *const PeerConnection) bool {
        const state = switch (self.*) {
            .tcp => |*connection| connection.channel_encryption(),
            .utp => |*peer| peer.encryption,
            .incoming => |*accepted| accepted.channel_encryption(),
            .handed_off => null,
        } orelse return false;
        return state.mode == .rc4;
    }
};

fn restore_link(link: seed_handoff.Link) PeerConnection {
    return switch (link) {
        .tcp => |connection| .{ .tcp = connection },
        .routed => |accepted| .{ .incoming = accepted },
        .utp => |peer| .{ .utp = .{ .stream = peer.stream, .encryption = peer.encryption } },
    };
}

fn direction(incoming: bool) incoming_peers.Direction {
    return if (incoming) .incoming else .outgoing;
}

fn microseconds(milliseconds: i64) !u64 {
    if (milliseconds < 0) return error.TimerOverflow;
    return std.math.mul(u64, @intCast(milliseconds), 1000) catch return error.TimerOverflow;
}

fn compatible_candidate(transport: tcp.Transport, record: candidates.Record) bool {
    if (transport == .tcp) return true;
    if (!utp_address.source_valid(record.address)) return false;
    return record.source == null or record.flags & 0x04 != 0;
}

const Worker = struct {
    poll_wait_ms: u32 = poll_ms,
    assisted: bool = false,
    uploads: upload_rates.Queue = .{},
    rate_gate: transfer_rates.Gate = .{},
    shared: *Shared,
    index: u8,
    workspace: *PeerWorkspace,
    channel: tcp.Channel,
    peer: peer_module.Peer,
    receiver: wire.Receiver,
    input_offset: usize = 0,
    input_length: usize = 0,
    input_filled: bool = false,
    pace: receive_pace.Pace = .{},
    urgent_revision: u64 = 0,
    deferred_blocks: u32 = 0,
    unhashed: ?Writing = null,
    transport_timeout_ms: u32 = transfer_deadline.operation_timeout_ms_max,
    waiting_lease: bool = false,
    upload_only: bool = false,
    deadline_ms: i64,
    remote_extensions: extension.State = .{},
    metadata_requests_remaining: u32 = 0,
    last_pex_ms: ?i64 = null,
    publisher: Publication.Publisher = .{},
    pex_quiet_generation: ?u64 = null,
    suggested: ?u32 = null,
    rejected_piece: ?u32 = null,
    tex_sent: tracker_exchange.SentSet = .empty,
    last_tex_ms: ?u64 = null,
    download_meter: rate_meter.Meter = .{},
    queue_wanted_blocks: u32 = 0,
    latency: queue_latency.Latency = .{},
    choke_uploaded_bytes: u64 = 0,
    choke_downloaded_bytes: u64 = 0,
    stats: peer_hooks.Peer = .{},
    remote_peer_id: [20]u8 = @splat(0),
    uploaded_total_bytes: u64 = 0,
    downloaded_total_bytes: u64 = 0,
    incoming: bool = false,
    connection: ?*PeerConnection = null,
    remote_address: ?Io.net.IpAddress = null,
    handed_off: bool = false,
    payload_ms: i64 = 0,
    advertised_ms: i64 = 0,
    maintained_ms: i64 = 0,

    fn run(shared: *Shared, index: u8, address: Io.net.IpAddress) Result {
        defer shared.drop_budget(index);
        defer shared.release(index);
        download(shared, index, address) catch |err| {
            return .{ .worker = index, .failure = shared.failed(err) };
        };
        return .{ .worker = index, .failure = null };
    }

    fn run_dial(shared: *Shared, index: u8, address: Io.net.IpAddress) Result {
        defer shared.drop_budget(index);
        defer shared.release(index);
        const dial = shared.dial_target[index] orelse
            return .{ .worker = index, .failure = error.InvalidPeerIndex };
        shared.dial_target[index] = null;
        download_dial(shared, index, dial) catch |err| {
            shared.holepunch_dial_finished(address);
            return .{ .worker = index, .failure = shared.failed(err) };
        };
        return .{ .worker = index, .failure = null };
    }

    fn run_incoming(shared: *Shared, index: u8, address: Io.net.IpAddress) Result {
        defer shared.release(index);
        const accepted = shared.take_incoming(index) orelse
            return .{ .worker = index, .failure = null };
        download_incoming(shared, index, address, accepted) catch |err| {
            return .{ .worker = index, .failure = shared.failed(err) };
        };
        return .{ .worker = index, .failure = null };
    }

    fn download_incoming(
        shared: *Shared,
        index: u8,
        address: Io.net.IpAddress,
        accepted: incoming_tcp.Accepted,
    ) !void {
        var connection: PeerConnection = .{ .incoming = accepted };
        defer connection.deinit(shared.io);
        const finish_ms = try transfer_deadline.operation_finish_ms(.{
            .now_ms = now_ms(shared.io),
            .finish_ms = shared.options.deadline_ms,
            .timeout_ms = shared.options.peer_timeout_ms,
        });
        const relayed_utp = if (accepted.remote_override) |origin|
            origin.transport == .utp
        else
            false;
        return session(shared, .{
            .index = index,
            .address = address,
            .transport = if (relayed_utp) .utp else .tcp,
            .finish_ms = finish_ms,
            .incoming = true,
        }, &connection);
    }

    fn download(shared: *Shared, index: u8, address: Io.net.IpAddress) !void {
        if (shared.options.ssl_route != null)
            return download_transport(shared, index, address, .tcp);
        download_transport(shared, index, address, shared.options.transport) catch |err| {
            if (!shared.options.transport_fallback or !peer_failure.transport_retryable(err))
                return err;
            const failure = shared.failed(err);
            if (worker_scope(failure) == .transfer) return failure;
            shared.release(index);
            if (try shared.complete()) return;
            const transport: tcp.Transport = if (shared.options.transport == .tcp) .utp else .tcp;
            return download_transport(shared, index, address, transport);
        };
    }

    fn attempt_finish_ms(shared: *Shared, transport: tcp.Transport) !i64 {
        const finish_ms = try transfer_deadline.operation_finish_ms(.{
            .now_ms = now_ms(shared.io),
            .finish_ms = shared.options.deadline_ms,
            .timeout_ms = shared.options.peer_timeout_ms,
        });
        if (!shared.options.transport_fallback) return finish_ms;
        const phase: transport_attempt.Phase = if (transport == shared.options.transport)
            .initial
        else
            .alternate;
        const bounded = try transport_attempt.timeout(shared.io, deadline(finish_ms), phase);
        return std.math.cast(i64, bounded.deadline.raw.toMilliseconds()) orelse error.TimerOverflow;
    }

    fn attempt_timeout_ms(shared: *Shared, finish_ms: i64) !u32 {
        if (!shared.options.transport_fallback) return transfer_deadline.operation_timeout_ms_max;
        return transfer_deadline.remaining_ms(.{
            .now_ms = now_ms(shared.io),
            .finish_ms = finish_ms,
        });
    }

    fn download_transport(
        shared: *Shared,
        index: u8,
        address: Io.net.IpAddress,
        transport: tcp.Transport,
    ) !void {
        const io = shared.io;
        const workspace = try shared.claim_space(index);
        if (now_ms(io) >= shared.options.deadline_ms) return error.Timeout;
        shared.mark_connecting(index);
        const transport_workspace = if (transport == .utp)
            try shared.acquire_transport(index)
        else
            &shared.workspace.transports[0];
        defer if (transport == .utp) shared.release_transport(index);
        const finish_ms = try attempt_finish_ms(shared, transport);
        const opened = open_evictable(shared, index, .{
            .peer_filter = shared.options.peer_filter,
            .encryption = if (shared.options.ssl_route == null and
                !shared.rtc_bridge(address))
                shared.peer_encryption(&workspace.encryption)
            else
                null,
            .proxy = shared.options.proxy,
            .ssl_route = shared.options.ssl_route,
            .transport = transport,
            .address = address,
            .timeout_ms = shared.options.peer_timeout_ms,
            .finish_ms = finish_ms,
            .global_finish_ms = shared.options.deadline_ms,
            .workspace = transport_workspace,
            .multiplexer = if (shared.holepunch_enabled) shared.holepunch_multiplexer() else null,
            .utp_relay = shared.options.utp_relay,
            .utp_tuning = shared.options.utp_tuning,
            .socket = shared.options.socket,
        }) catch |err| {
            shared.hooks().filtered(io, address, err);
            if (transport == .utp and worker_scope(err) == .peer)
                shared.holepunch_connect_failed(address);
            return err;
        };
        var connection = opened orelse return;
        defer connection.deinit(io);
        return session(shared, .{
            .index = index,
            .address = address,
            .transport = transport,
            .finish_ms = finish_ms,
        }, &connection);
    }

    const Attempt = Io.Future(anyerror!PeerConnection);

    fn open_evictable(shared: *Shared, index: u8, connect: Connect) !?PeerConnection {
        const io = shared.io;
        var opened: std.atomic.Value(u32) = .init(0);
        var attempt: Attempt = io.concurrent(open_connection, .{ io, connect, &opened }) catch
            return try PeerConnection.open(io, connect);
        while (opened.load(.acquire) == 0) {
            if (shared.evict[index].load(.acquire)) {
                abandon_attempt(io, &attempt);
                return null;
            }
            io.futexWaitTimeout(u32, &opened.raw, 0, .{ .duration = .{
                .raw = .fromMilliseconds(evict_poll_ms),
                .clock = .awake,
            } }) catch |err| {
                abandon_attempt(io, &attempt);
                return err;
            };
        }
        return try attempt.await(io);
    }

    fn open_connection(
        io: Io,
        connect: Connect,
        opened: *std.atomic.Value(u32),
    ) anyerror!PeerConnection {
        defer {
            opened.store(1, .release);
            io.futexWake(u32, &opened.raw, 1);
        }
        return PeerConnection.open(io, connect);
    }

    fn abandon_attempt(io: Io, attempt: *Attempt) void {
        var connection = attempt.cancel(io) catch return;
        connection.deinit(io);
    }

    fn download_dial(shared: *Shared, index: u8, dial: Dial) !void {
        const io = shared.io;
        const multiplexer = shared.holepunch_multiplexer() orelse return error.HolepunchUnavailable;
        shared.mark_connecting(index);
        const transport_workspace = try shared.acquire_transport(index);
        defer shared.release_transport(index);
        const plan = try holepunch_module.transport.plan(.{
            .endpoint = dial.address,
            .relay_id = 0,
            .deadline_ms = dial.deadline_ms,
            .role = .initiator,
        }, try holepunch_module.transport.awake_now_us(io));
        const dialed = try holepunch_module.transport.dial(
            io,
            multiplexer,
            plan,
            transport_workspace,
        );
        var connection: PeerConnection = .{ .utp = .{ .stream = dialed } };
        defer connection.deinit(io);
        const finish_ms = try attempt_finish_ms(shared, .utp);
        const workspace = try shared.claim_space(index);
        try connection.utp.secure_dialed(
            io,
            shared.peer_encryption(&workspace.encryption),
            finish_ms,
        );
        return session(shared, .{
            .index = index,
            .address = dial.address,
            .transport = .utp,
            .finish_ms = finish_ms,
            .holepunched = true,
        }, &connection);
    }

    const Session = struct {
        index: u8,
        address: Io.net.IpAddress,
        transport: tcp.Transport,
        finish_ms: i64,
        holepunched: bool = false,
        incoming: bool = false,
    };

    fn session(shared: *Shared, options: Session, connection: *PeerConnection) !void {
        const io = shared.io;
        const workspace = try shared.claim_space(options.index);
        const layout = try tcp.layout_for(shared.torrent);
        const finish_ms = shared.handshake_finish_ms(options.finish_ms);
        var worker = Worker{
            .uploads = upload_rates.Queue.bounded(
                io,
                rate_scope(shared),
                shared.options.upload_requests_max,
            ),
            .rate_gate = .{ .io = io, .scope = rate_scope(shared) },
            .shared = shared,
            .index = options.index,
            .workspace = workspace,
            .channel = connection.channel(io, .{
                .frame = &workspace.outgoing,
                .layout = layout,
                .timeout = deadline(finish_ms),
            }),
            .peer = try peer_module.Peer.init(
                layout,
                &workspace.available,
                workspace.pending[0..request_window.requests_max],
            ),
            .receiver = try wire.Receiver.init(&workspace.frame, layout),
            .deadline_ms = finish_ms,
            .transport_timeout_ms = try attempt_timeout_ms(shared, finish_ms),
            .incoming = options.incoming,
            .connection = connection,
            .remote_address = options.address,
        };
        worker.apply_class(options.address, options.transport);
        if (shared.metadata_source()) |source|
            worker.metadata_requests_remaining = metadata_service.requests_budget(source.len);
        defer worker.cancel_pending_best_effort();
        defer worker.publish_queue(0);
        worker.exchange_extensions() catch |err| {
            connection.handshake_failed(io);
            return err;
        };
        const identity: Identity = .{
            .peer_id = worker.remote_peer_id,
            .address = options.address,
        };
        if (shared.identified(options.index, identity) == .drop) return;
        worker.stats.connect(io, shared.hooks(), .{
            .endpoint = options.address,
            .utp = options.transport == .utp,
            .outgoing = !options.incoming,
            .encrypted = connection.encrypted(),
            .rc4 = connection.rc4(),
            .holepunched = options.holepunched,
        });
        worker.stats.identify(io, &worker.remote_peer_id, "");
        worker.connected(options, connection.encrypted()) catch |err| {
            worker.stats.disconnect(io, err);
            return err;
        };
        worker.stats.disconnect(io, null);
    }

    fn connected(self: *Worker, options: Session, encrypted: bool) !void {
        const shared = self.shared;
        const reserved = shared.budget_held[self.index];
        if (shared.options.network) |monitor| {
            if (reserved) try monitor.connected_reserved() else try monitor.connected();
        }
        defer if (shared.options.network) |monitor| {
            if (reserved) monitor.disconnected_reserved() else monitor.disconnected();
        };
        try shared.connected_link(options.index, options.address, .{
            .utp = options.transport == .utp,
            .encrypted = encrypted,
        }, self.peer.extensions_enabled);
        @memset(self.mask(.suppressed), 0);
        self.payload_ms = now_ms(shared.io);
        try self.send_availability(try shared.copy_verified(self.mask(.advertised)));
        try self.loop();
    }

    fn rate_scope(shared: *Shared) ?transfer_rates.Scope {
        const live = shared.options.live orelse return null;
        return live.rate_scope;
    }

    fn apply_class(self: *Worker, address: Io.net.IpAddress, transport: tcp.Transport) void {
        const limiter = self.shared.options.class_limiter orelse return;
        const class_transport: peer_classes.Transport = if (transport == .tcp) .tcp else .utp;
        const effective = limiter.resolve(self.shared.io, address, class_transport);
        const scope: class_rates.Scope = .{ .limiter = limiter, .mask = effective.mask };
        self.rate_gate.class = scope;
        self.rate_gate.io = self.shared.io;
        self.uploads.gate.class = scope;
        self.uploads.gate.io = self.shared.io;
        self.shared.set_class(self.index, effective.ignore_unchoke_slots);
    }

    fn send_availability(self: *Worker, bits: []const u8) !void {
        const empty = std.mem.indexOfNone(u8, bits, &.{0}) == null;
        if (!self.peer.fast_enabled) {
            if (!empty) try self.channel.send(.{ .bitfield = bits });
            return;
        }
        if (empty) return self.channel.send(.have_none);
        if (complete_bitfield(bits, self.peer.layout.piece_count))
            return self.channel.send(.have_all);
        try self.channel.send(.{ .bitfield = bits });
    }

    noinline fn exchange_extensions(self: *Worker) !void {
        const private_torrent = self.shared.torrent.private_torrent;
        const reserved = local_reserved(private_torrent);
        const local: handshake.Handshake = .{
            .reserved = reserved,
            .info_hash = self.shared.torrent.info_hash,
            .peer_id = self.shared.options.peer_id,
        };
        const remote = if (self.incoming)
            try self.channel.accept_handshake(local, null)
        else
            try self.channel.exchange_handshake_features(local);
        self.remote_peer_id = remote.peer_id;
        try self.peer.negotiate_fast(.{ .local = reserved, .remote = remote.reserved });
        self.channel.fast_enabled = self.peer.fast_enabled;
        self.receiver.fast_enabled = self.peer.fast_enabled;
        self.peer.extensions_enabled = !private_torrent and
            handshake.supports_extensions(remote.reserved);
        if (!self.peer.extensions_enabled) return;
        var output: [256]u8 = undefined;
        const hello = try self.extension_hello(&output);
        try self.channel.send(.{ .extended = .{ .id = 0, .payload = hello } });
    }

    fn extension_hello(self: *const Worker, output: []u8) ![]const u8 {
        const source = self.shared.metadata_source();
        return extension.encode_handshake(.{
            .request_queue_max = self.request_queue_max(),
            .metadata_id = if (source == null) 0 else local_metadata_id,
            .metadata_size = if (source) |bytes| @intCast(bytes.len) else null,
            .pex_id = if (self.shared.options.pex) local_pex_id else 0,
            .dont_have_id = local_dont_have_id,
            .tex_id = local_tex_id,
            .holepunch_id = if (self.shared.holepunch_enabled) local_holepunch_id else 0,
            .listen_port = self.shared.listen_port,
            .upload_only = self.shared.upload_mode(),
            .client_version = self.shared.options.client_version.text(),
        }, output);
    }

    fn request_queue_max(self: *const Worker) ?u16 {
        const limited: ?u16 = if (self.rate_gate.limited()) upload_rates.requests_max else null;
        if (!self.peer.fast_enabled) return limited;
        return @min(limited orelse fast.uploads_max, fast.uploads_max);
    }

    fn publish_tex(self: *Worker) !void {
        if (!self.peer.extensions_enabled or self.remote_extensions.tex_id == 0) return;
        const time_ms: u64 = @intCast(@max(now_ms(self.shared.io), 0));
        if (!tracker_exchange.send_due(.{ .now_ms = time_ms, .last_sent_ms = self.last_tex_ms }))
            return;
        var urls: [tex_urls_per_send_max][]const u8 = undefined;
        var payload: [tex_urls_per_send_max * (tracker_exchange.url_bytes_max + 8) + 16]u8 =
            undefined;
        const encoded = try self.shared.tracker_book().collect(
            self.shared.io,
            &self.tex_sent,
            &urls,
            &payload,
        );
        if (encoded.len == 0) return;
        try self.channel.send(.{ .extended = .{
            .id = self.remote_extensions.tex_id,
            .payload = encoded,
        } });
        self.last_tex_ms = time_ms;
    }

    fn receive_tex(self: *Worker, payload: []const u8) !void {
        var urls: [tracker_exchange.urls_per_message_max][]const u8 = undefined;
        const added = tracker_exchange.decode(payload, &self.workspace.extension_nodes, &urls) catch
            return error.TrackerExchangeInvalidMessage;
        _ = try self.shared.tracker_book().merge(self.shared.io, added);
    }

    fn receive_extension_handshake(self: *Worker, payload: []const u8) !void {
        self.remote_extensions.apply(payload, &self.workspace.extension_nodes) catch {
            return error.PexInvalidHandshake;
        };
        self.peer.remote_upload_only = self.remote_extensions.upload_only;
        try self.shared.learn_listen_port(self.index, self.remote_extensions.listen_port);
        const version = self.remote_extensions.client_version();
        if (version.len != 0) self.stats.identify(self.shared.io, &self.remote_peer_id, version);
        if (external_address(payload, &self.workspace.extension_nodes)) |address|
            try self.shared.learn_external(address);
        self.shared.holepunch_handshake(self.index, self.remote_extensions.holepunch_id);
        try self.refresh_interest();
    }

    fn set_interest(self: *Worker, interested: bool) !void {
        if (self.peer.local_interested == interested) return;
        try self.channel.send(if (interested) .interested else .not_interested);
        self.peer.local_interested = interested;
    }

    fn refresh_interest(self: *Worker) !void {
        const needed = try self.shared.copy_needed(self.mask(.needed));
        const decision = try self.peer.interest(.{
            .local_upload_only = self.shared.upload_mode(),
            .wanted = needed,
        });
        try self.set_interest(decision == .interested);
    }

    fn sync_upload_mode(self: *Worker) !void {
        const upload_only = self.shared.upload_mode();
        if (upload_only == self.upload_only) return;
        self.upload_only = upload_only;
        try self.refresh_interest();
    }

    fn track(self: *Worker, message: wire.Message) !void {
        switch (message) {
            .bitfield, .have_all, .have_none => try self.refresh_interest(),
            .have => |index| if (!self.peer.local_interested and !self.shared.upload_mode() and
                try self.shared.piece_needed(index)) try self.set_interest(true),
            .suggest_piece => |index| self.suggested = index,
            .unchoke => self.rejected_piece = null,
            else => {},
        }
    }

    fn rejected(self: *Worker, request: wire.Request) !void {
        const shared = self.shared;
        const canceled = self.peer.was_canceled(request);
        const piece = try swarm_core.receive_reject(shared, self.index, &self.peer, request);
        if (!canceled) self.rejected_piece = piece;
        self.refresh_deadline();
    }

    fn send_dont_have(self: *Worker, index: u32) !void {
        if (!self.peer.extensions_enabled or self.remote_extensions.dont_have_id == 0) return;
        var payload: [4]u8 = undefined;
        std.mem.writeInt(u32, &payload, index, .big);
        try self.channel.send(.{ .extended = .{
            .id = self.remote_extensions.dont_have_id,
            .payload = &payload,
        } });
    }

    fn publish_pex(self: *Worker) !void {
        if (!self.peer.extensions_enabled or self.remote_extensions.pex_id == 0) return;
        if (!self.shared.options.pex) return;
        const current_ms = now_ms(self.shared.io);
        if (!try self.publisher.due(current_ms)) return;
        const generation = self.shared.published_generation.load(.acquire);
        if (self.pex_quiet_generation == generation) return;
        return self.send_pex(current_ms, generation);
    }

    noinline fn send_pex(self: *Worker, current_ms: i64, generation: u64) !void {
        var output: [pex_publish_bytes_max]u8 = undefined;
        const prepared = try self.publisher.prepare(
            try self.shared.publication(self.index),
            current_ms,
            &output,
        ) orelse {
            self.pex_quiet_generation = generation;
            return;
        };
        try self.channel.send(.{ .extended = .{
            .id = self.remote_extensions.pex_id,
            .payload = prepared.payload,
        } });
        self.publisher = try prepared.sent(now_ms(self.shared.io));
        self.pex_quiet_generation = null;
    }

    fn flush_holepunch(self: *Worker) !void {
        if (!self.shared.holepunch_enabled or !self.peer.extensions_enabled) return;
        var actions: [4]HolepunchAction = undefined;
        for (try self.shared.holepunch_outbox(self.index, &actions)) |action| {
            if (action.send.extension_id == 0) continue;
            var payload: [32]u8 = undefined;
            const encoded = try holepunch_module.message.encode(action.send.message, &payload);
            try self.channel.send(.{ .extended = .{
                .id = action.send.extension_id,
                .payload = encoded,
            } });
        }
    }

    fn receive_extension(self: *Worker, message: wire.Extended) !void {
        if (message.id == 0) return self.receive_extension_handshake(message.payload);
        if (message.id == local_dont_have_id) {
            if (message.payload.len != 4) return error.InvalidMessageLength;
            const index = std.mem.readInt(u32, message.payload[0..4], .big);
            try self.shared.dont_have(self.index, index);
            try self.peer.dont_have(index);
            self.reveal_suppressed(index);
            return self.refresh_interest();
        }
        if (message.id == local_tex_id) return self.receive_tex(message.payload);
        if (message.id == local_metadata_id) return self.serve_metadata(message.payload);
        if (message.id == local_holepunch_id) {
            return self.shared.holepunch_message(self.index, message.payload);
        }
        if (message.id != local_pex_id or !self.shared.options.pex) return;
        if (self.remote_extensions.pex_id == 0) return error.PexNotNegotiated;
        const time_ms = now_ms(self.shared.io);
        if (self.last_pex_ms) |last| {
            if (time_ms - last < pex_interval_ms) return error.PexRateLimited;
        }
        const message_pex = pex.decode(message.payload, &self.workspace.extension_nodes, .{
            .initial = self.last_pex_ms == null,
        }) catch return error.PexInvalidMessage;
        try self.shared.admit_pex(self.index, message_pex);
        self.last_pex_ms = time_ms;
    }

    fn serve_metadata(self: *Worker, payload: []const u8) !void {
        const source = self.shared.metadata_source() orelse return;
        const response = try metadata_service.answer(.{
            .source = source,
            .remote_id = self.remote_extensions.metadata_id,
            .payload = payload,
            .requests_remaining = &self.metadata_requests_remaining,
        }, .{
            .nodes = &self.workspace.extension_nodes,
            .output = &self.workspace.metadata_output,
        }) orelse return;
        try self.channel.send(.{ .extended = response });
    }

    fn advertise_verified(self: *Worker) !void {
        const current_ms = now_ms(self.shared.io);
        const due = current_ms -| self.advertised_ms >= advertise_wait_ms_max;
        if (!due and !self.input_drained()) return;
        self.advertised_ms = current_ms;
        _ = try self.advertise_turn();
    }

    fn advertise_turn(self: *Worker) !bool {
        for (0..haves_per_turn_max) |_| {
            const change = try self.shared.next_advertisement(self.mask(.advertised)) orelse
                return false;
            switch (change) {
                .have => |index| {
                    if (!self.shared.redundant_have() and self.peer.has_piece(index)) {
                        self.mask(.suppressed)[index / 8] |= piece_bit(index);
                    } else try self.channel.send(.{ .have = index });
                    self.mask(.advertised)[index / 8] |= piece_bit(index);
                },
                .lost => |index| {
                    if (self.mask(.suppressed)[index / 8] & piece_bit(index) == 0)
                        try self.send_dont_have(index);
                    self.mask(.suppressed)[index / 8] &= ~piece_bit(index);
                    self.mask(.advertised)[index / 8] &= ~piece_bit(index);
                },
            }
        }
        return true;
    }

    fn reveal_suppressed(self: *Worker, index: u32) void {
        const bit = piece_bit(index);
        if (self.mask(.suppressed)[index / 8] & bit == 0) return;
        self.mask(.suppressed)[index / 8] &= ~bit;
        self.mask(.advertised)[index / 8] &= ~bit;
    }

    fn update_choke(self: *Worker) !void {
        const unchoked = try self.shared.choke_decision(self.index, .{
            .interested = self.peer.remote_interested,
            .uploaded_bytes = self.choke_uploaded_bytes,
            .downloaded_bytes = self.choke_downloaded_bytes,
            .remote_seed = self.peer.is_seed(),
        });
        self.choke_uploaded_bytes = 0;
        self.choke_downloaded_bytes = 0;
        const choking = !unchoked;
        if (choking == self.peer.local_choking) return;
        try self.channel.send(if (choking) .choke else .unchoke);
        if (!choking) {
            self.peer.local_choking = false;
            return;
        }
        self.peer.upload_choke();
        try self.peer.send_upload_rejects(self.channel);
    }

    fn serve_block(self: *Worker, request: wire.Request) !void {
        const block = self.shared.upload_block(
            request,
            &self.workspace.upload_block,
            self.pending_finish_ms(),
        ) catch |err| {
            if (err != error.UploadPieceUnavailable or !self.peer.fast_enabled) return err;
            var ledger = self.peer.upload_ledger();
            ledger.cancel(request);
            return self.peer.send_upload_rejects(self.channel);
        };
        try self.peer.send_upload_response(self.channel, .{ .piece = .{
            .piece_index = request.piece_index,
            .begin_bytes = request.begin_bytes,
            .block = block,
        } });
        self.choke_uploaded_bytes +|= request.length_bytes;
        self.uploaded_total_bytes +|= request.length_bytes;
        self.payload_ms = now_ms(self.shared.io);
        if (self.shared.options.network) |monitor| {
            try monitor.sent(self.shared.io, request.length_bytes);
        }
    }

    fn loop(self: *Worker) !void {
        while (true) {
            if (self.shared.evict[self.index].load(.acquire)) return self.evicted();
            if (self.index >= self.shared.peers_allowed()) return;
            const maintained = self.maintenance_due();
            if (maintained and try self.shared.complete()) return self.complete_handoff();
            try self.cancel_obsolete();
            if (maintained) try self.maintain();
            try self.prepare_request();
            if (maintained) try self.flush_uploads();
            if (self.assist_verifying()) continue;
            const message = try self.receive() orelse continue;
            try self.shared.count_received(message);
            if (!try self.handle(message)) continue;
            if (try self.shared.complete()) return self.complete_handoff();
            return;
        }
    }

    fn maintenance_due(self: *Worker) bool {
        const current_ms = now_ms(self.shared.io);
        const elapsed_ms = current_ms -| self.maintained_ms;
        if (!self.input_drained() and elapsed_ms < maintenance_wait_ms_max) return false;
        self.maintained_ms = current_ms;
        return true;
    }

    fn maintain(self: *Worker) !void {
        try self.check_inactivity();
        const current_ms = now_ms(self.shared.io);
        if (current_ms >= self.pending_finish_ms()) return error.Timeout;
        if (!self.input_drained()) try self.expire_requests(current_ms);
        if (self.idle_relay()) self.update_network_timeout();
        try self.publish_pex();
        try self.publish_tex();
        try self.flush_holepunch();
        try self.advertise_verified();
        try self.update_choke();
        try self.report_stats();
    }

    fn evicted(self: *Worker) !void {
        if (self.shared.mismatched[self.index].swap(false, .acq_rel)) return error.HashMismatch;
    }

    fn assist_verifying(self: *Worker) bool {
        const idle = self.input_drained() and self.peer.pending_live == 0;
        if (!idle and !self.shared.crowded(self.pace.held_bytes())) return false;
        if (idle and self.assisted) {
            self.assisted = false;
            self.poll_wait_ms = assisted_poll_ms;
            return false;
        }
        const started_ms = now_ms(self.shared.io);
        self.shared.arrivals.working(self.index);
        self.assisted = self.shared.verifying.assist(self.shared.io);
        self.shared.arrivals.worked(self.index, started_ms, now_ms(self.shared.io));
        self.exclude_verifying(started_ms);
        return self.assisted;
    }

    fn exclude_verifying(self: *Worker, started_ms: i64) void {
        const elapsed_ms = now_ms(self.shared.io) -| started_ms;
        if (elapsed_ms <= 0) return;
        self.peer.extend_deadlines(@intCast(elapsed_ms));
        self.deadline_ms = @min(self.shared.options.deadline_ms, self.deadline_ms +| elapsed_ms);
        self.update_network_timeout();
    }

    fn complete_handoff(self: *Worker) !void {
        const stash = self.shared.handoff_stash() orelse return;
        try self.advertise_all();
        if (self.peer.is_seed() or self.peer.remote_upload_only) return;
        try self.set_interest(false);
        if (!try self.settle_handoff()) return;
        const connection = self.connection orelse return;
        const address = self.remote_address orelse return;
        const link = connection.take_link() orelse return;
        if (link == .utp and self.shared.options.incoming_seed != null) {
            connection.* = restore_link(link);
            return;
        }
        var peer = self.peer;
        peer.adopt_pending(self.workspace.pending[0..0]);
        stash.put(self.shared.io, .{
            .link = link,
            .address = address,
            .outgoing = !self.incoming,
            .remote_info_hash = self.shared.torrent.info_hash,
            .remote_peer_id = self.remote_peer_id,
            .remote = self.remote_extensions,
            .peer = peer,
            .uploads = self.uploads,
            .stats = self.stats,
            .uploaded_total_bytes = self.uploaded_total_bytes,
            .downloaded_total_bytes = self.downloaded_total_bytes,
        }) catch |err| {
            connection.* = restore_link(link);
            if (err == error.HandoffFull or err == error.HandoffUnavailable) return;
            return err;
        };
        self.stats = .{};
        self.handed_off = true;
    }

    fn advertise_all(self: *Worker) !void {
        const rounds = self.peer.layout.piece_count / haves_per_turn_max + 2;
        for (0..rounds) |_| {
            if (!try self.advertise_turn()) return;
        }
    }

    fn settle_handoff(self: *Worker) !bool {
        for (self.peer.pending) |*slot| {
            const pending = slot.* orelse continue;
            if (!self.peer.fast_enabled) self.peer.clear_request(slot);
            try self.channel.send(.{ .cancel = pending.request });
        }
        const settle_ms = @min(self.shared.options.peer_timeout_ms, seed_handoff.settle_ms_max);
        const finish_ms = now_ms(self.shared.io) + settle_ms;
        while (!self.settled()) {
            if (now_ms(self.shared.io) >= finish_ms) return false;
            const message = try self.receive() orelse continue;
            try self.shared.count_received(message);
            try self.settle_message(message);
        }
        return true;
    }

    fn settled(self: *Worker) bool {
        if (self.peer.pending_live != 0) return false;
        const unread = self.input_length - @min(self.input_offset, self.input_length);
        return seed_handoff.settled_receiver(&self.receiver, unread);
    }

    fn settle_message(self: *Worker, message: wire.Message) !void {
        const event = try self.peer.receive(message);
        switch (event) {
            .block => |block| try self.count_download(block.block.len),
            .extended => |extended| try self.receive_extension(extended),
            .upload_request => |request| try self.uploads.push(self.channel.layout, request),
            .upload_cancel => |request| _ = self.uploads.cancel(request),
            else => {},
        }
        try self.peer.send_upload_rejects(self.channel);
    }

    fn handle(self: *Worker, message: wire.Message) !bool {
        if (message == .reject_request) {
            try self.rejected(message.reject_request);
            return false;
        }
        const rate_idle = self.rate_gate.idle(self.peer.pending);
        const event = try self.peer.receive(message);
        try self.shared.observe(self.index, message, self.peer.available);
        if (message == .interested or message == .not_interested) try self.update_choke();
        try self.track(message);
        switch (event) {
            .choked => {
                self.publish_queue(0);
                self.latency.interrupted();
                self.rate_gate.waiting = false;
                swarm_core.choked(self.shared, self.index, &self.peer);
                if (rate_idle) self.refresh_deadline();
            },
            .block => |block| {
                const current_ms = now_ms(self.shared.io);
                try self.record_download(current_ms, block.block.len);
                self.measure_latency(block, current_ms);
                return self.accept(block, current_ms);
            },
            .late_block => |due_ms| {
                const current_ms: u64 = @intCast(@max(now_ms(self.shared.io), 0));
                if (current_ms >= due_ms) return false;
                try self.extend_queued(current_ms);
                self.refresh_deadline();
            },
            .extended => |message_extension| try self.receive_extension(message_extension),
            .upload_request => |request| {
                if (self.uploads.gate.limited()) {
                    try self.uploads.push(self.channel.layout, request);
                } else try self.serve_block(request);
            },
            .upload_cancel => |request| {
                _ = self.uploads.cancel(request);
                try self.peer.send_upload_rejects(self.channel);
            },
            .upload_reject => try self.peer.send_upload_rejects(self.channel),
            else => {},
        }
        return false;
    }

    fn yield_queue(self: *Worker) !bool {
        const revision = self.shared.urgent_revision();
        if (self.urgent_revision == revision or !self.peer.fast_enabled) return false;
        const current_ms = now_ms(self.shared.io);
        const queued_bytes = @as(u64, self.peer.pending_live) * wire.block_bytes_max;
        const wait_ms = self.pace.transfer_ms(queued_bytes);
        self.urgent_revision = revision;
        if (wait_ms < queue_yield.queue_wait_ms_min) return false;
        var requests: [request_window.queue_depth_max]wire.Request = undefined;
        const deferred = try self.shared.deferrable_requests(.{
            .available = self.peer.available,
            .pending = self.peer.pending,
            .arrival_ms = @as(u64, @intCast(@max(current_ms, 0))) +| wait_ms,
        }, &requests);
        if (deferred.len == 0) return false;
        try swarm_core.cancel_all(&self.peer, self.channel, deferred);
        self.deferred_blocks = @intCast(deferred.len);
        return true;
    }

    fn prepare_request(self: *Worker) !void {
        try self.sync_upload_mode();
        const yielded = try self.yield_queue();
        const drained = self.input_drained();
        const refillable = self.peer.pending_live != 0 and self.refill_due();
        if (!drained and !yielded and !refillable) return;
        const current_ms = now_ms(self.shared.io);
        if (drained) {
            if (self.rate_gate.idle(self.peer.pending)) self.refresh_deadline();
            try self.expire_requests(current_ms);
        }
        if (!yielded and !self.refill_due()) return;
        if (!swarm_core.can_request_now(&self.peer)) {
            if (self.waiting_lease) self.refresh_deadline();
            self.waiting_lease = false;
            return;
        }
        try self.resize_queue(current_ms);
        const free = self.free_pending();
        if (free == 0) {
            if (self.peer.pending.len >= self.shared.out_request_queue())
                self.stats.request_limit(self.shared.io, self.shared.hooks());
            return;
        }
        var blocks: [request_window.queue_depth_max]block_picker.Block = undefined;
        const picked = try self.shared.pick(self.index, .{
            .offered = self.claim_mask(),
            .suggested = self.take_suggested(),
            .depth = self.peer.pending.len,
            .reach = try self.duplicate_reach(current_ms),
            .output = blocks[0..free],
        });
        if (picked.blocks.len == 0) return self.wait_for_blocks(picked.busy);
        if (self.waiting_lease or self.peer.pending.len == free) self.refresh_request_deadline();
        self.waiting_lease = false;
        self.set_interest(true) catch |err| {
            self.shared.abort_blocks(self.index, picked.blocks);
            return err;
        };
        try self.send_blocks(picked.blocks, current_ms);
    }

    fn duplicate_reach(self: *Worker, current_ms: i64) !?late_blocks.Reach {
        const time_ms: u64 = @intCast(@max(current_ms, 0));
        return .measured(.{
            .now_ms = current_ms,
            .blocks = self.peer.pending_live,
            .rate_bytes_s = try self.download_meter.estimated_bytes_s(time_ms),
        }, self.latency.round_trip_ms());
    }

    fn input_drained(self: *const Worker) bool {
        if (self.input_offset < self.input_length) return false;
        return self.receiver.ready or self.receiver.buffered_bytes == 0;
    }

    fn refill_due(self: *const Worker) bool {
        const depth = self.peer.pending.len;
        return self.free_pending() >= @max(depth / refill_fraction, 1);
    }

    fn wait_for_blocks(self: *Worker, busy: bool) !void {
        if (self.peer.pending_live != 0) return;
        if (busy) {
            self.deadline_ms = self.shared.options.deadline_ms;
        } else if (self.waiting_lease) self.refresh_deadline();
        self.waiting_lease = busy;
        self.update_network_timeout();
        if (!busy) try self.refresh_interest();
    }

    fn take_suggested(self: *Worker) ?u32 {
        const index = self.suggested orelse return null;
        self.suggested = null;
        if (!self.peer.can_request_piece(index) or self.rejected_piece == index) return null;
        return index;
    }

    fn send_blocks(self: *Worker, blocks: []const block_picker.Block, current_ms: i64) !void {
        var requests: [request_window.requests_per_send_max]wire.Request = undefined;
        var count: usize = 0;
        var next: usize = 0;
        errdefer self.shared.abort_blocks(self.index, blocks[next..]);
        const timing: peer_module.Timing = .{
            .now_ms = @intCast(@max(current_ms, 0)),
            .timeout_ms = self.request_timeout_ms(),
        };
        const duplicates = request_window.duplicates_of(self.peer.pending, blocks);
        const ahead_blocks = self.peer.pending_live;
        while (next < blocks.len) {
            if (duplicates.isSet(next)) {
                next += 1;
                continue;
            }
            const request = try block_request(self.shared.torrent, blocks[next]);
            const gate = &self.rate_gate;
            if (!try request_window.start_distinct_limited(&self.peer, request, timing, gate))
                break;
            self.latency.sent(.{
                .request = request,
                .sent_ms = timing.now_ms,
                .ahead_blocks = ahead_blocks,
                .depth_blocks = @intCast(self.peer.pending.len),
            });
            requests[count] = request;
            self.post_block(.block_downloading, request.piece_index, request.begin_bytes);
            count += 1;
            next += 1;
            if (count == requests.len) {
                self.update_network_timeout();
                try self.channel.send_requests(requests[0..count]);
                count = 0;
            }
        }
        if (next < blocks.len) self.shared.abort_blocks(self.index, blocks[next..]);
        next = blocks.len;
        self.update_network_timeout();
        if (count != 0) try self.channel.send_requests(requests[0..count]);
    }

    fn cancel_obsolete(self: *Worker) !void {
        const shared = self.shared;
        if (try swarm_core.cancel_obsolete(shared, self.index, &self.peer, self.channel))
            self.refresh_deadline();
    }

    fn resize_queue(self: *Worker, current_ms: i64) !void {
        const rated = try swarm_core.queue_wanted(&self.download_meter, current_ms, .{
            .request_queue_time_ms = self.shared.request_queue_time_ms(),
            .depth_max = self.shared.out_request_queue(),
            .remote_limit = self.remote_extensions.request_queue_max,
        });
        const wanted = self.latency.bound(rated, self.shared.queue_mode(current_ms));
        self.publish_queue(wanted);
        if (self.deferred_blocks != 0) self.deferred_blocks = self.peer.canceled_count();
        const shared_depth = self.shared.queue_demand.share(wanted);
        const depth = @min(shared_depth + self.deferred_blocks, request_window.queue_depth_max);
        const pending = &self.workspace.pending;
        const current_len = self.peer.pending.len;
        if (depth == current_len) return;
        const resized = try request_window.resize_pending(pending, current_len, depth);
        self.peer.reorder_pending(resized);
    }

    fn measure_latency(self: *Worker, block: wire.Piece, current_ms: i64) void {
        self.latency.received(.{
            .piece_index = block.piece_index,
            .begin_bytes = block.begin_bytes,
            .length_bytes = @intCast(block.block.len),
        }, @intCast(@max(current_ms, 0)));
    }

    fn free_pending(self: *const Worker) usize {
        return self.peer.pending.len -| self.peer.pending_live;
    }

    fn publish_queue(self: *Worker, wanted_blocks: u32) void {
        self.shared.queue_demand.publish(&self.queue_wanted_blocks, wanted_blocks);
    }

    fn count_download(self: *Worker, bytes_len: usize) !void {
        return self.record_download(now_ms(self.shared.io), bytes_len);
    }

    fn record_download(self: *Worker, current_ms: i64, bytes_len: usize) !void {
        const time_ms: u64 = @intCast(@max(current_ms, 0));
        try self.download_meter.record(time_ms, bytes_len);
        self.choke_downloaded_bytes +|= bytes_len;
        self.downloaded_total_bytes +|= bytes_len;
        self.payload_ms = @intCast(time_ms);
    }

    fn check_inactivity(self: *const Worker) !void {
        const limit_ms = self.shared.timeout_ms("inactivity_ms");
        if (limit_ms == 0) return;
        if (self.peer.local_interested or self.peer.remote_interested) return;
        if (now_ms(self.shared.io) - self.payload_ms >= limit_ms) return error.Timeout;
    }

    fn report_stats(self: *Worker) !void {
        try swarm_core.report_stats(self.shared, &self.stats, self.shared.io, &self.peer, .{
            .uploaded_bytes = self.uploaded_total_bytes,
            .downloaded_bytes = self.downloaded_total_bytes,
        });
    }

    fn mask(self: *Worker, kind: PeerMask) []u8 {
        const length = self.peer.available.len;
        return self.workspace.masks[@backingInt(kind) * length ..][0..length];
    }

    fn claim_mask(self: *Worker) []const u8 {
        return swarm_core.claim_mask(&self.peer, self.mask(.claimable), self.rejected_piece);
    }

    fn flush_uploads(self: *Worker) !void {
        if (self.input_offset < self.input_length) return;
        if (!self.receiver.ready and self.receiver.buffered_bytes != 0) return;
        if (!self.peer.remote_interested or self.peer.local_choking) self.uploads.clear();
        for (0..upload_rates.requests_max) |_| {
            const request = try self.uploads.take() orelse return;
            try self.serve_block(request);
        }
    }

    fn post_block(self: *Worker, kind: alerts.Kind, piece: u32, begin_bytes: u32) void {
        const sink = self.shared.options.alert_sink orelse return;
        if (!sink.wants(kind)) return;
        sink.post(self.shared.io, kind, .{ .block = .{
            .endpoint = self.remote_address,
            .piece = piece,
            .block = begin_bytes / wire.block_bytes_max,
        } });
    }

    fn expire_requests(self: *Worker, current_ms: i64) !void {
        self.post_timeouts(current_ms);
        if (try self.peer.expire(@intCast(@max(current_ms, 0))) != 0) return error.Timeout;
    }

    fn post_timeouts(self: *Worker, current_ms: i64) void {
        const sink = self.shared.options.alert_sink orelse return;
        if (!sink.wants(.block_timeout)) return;
        const clock_ms: u64 = @intCast(@max(current_ms, 0));
        for (self.peer.pending) |slot| {
            const entry = slot orelse continue;
            if (clock_ms < entry.deadline_ms) continue;
            self.post_block(.block_timeout, entry.request.piece_index, entry.request.begin_bytes);
        }
    }

    fn extend_queued(self: *Worker, time_ms: u64) !void {
        const timeout_ms = self.request_timeout_ms();
        const rate_bytes_s = try self.download_meter.rate_bytes_s(time_ms);
        self.peer.extend_queued(.{
            .now_ms = time_ms,
            .timeout_ms = timeout_ms,
            .blocks_max = request_window.drainable_blocks(rate_bytes_s, timeout_ms),
        });
    }

    fn accept(self: *Worker, block: wire.Piece, started_ms: i64) !bool {
        const time_ms: u64 = @intCast(@max(started_ms, 0));
        try self.extend_queued(time_ms);
        self.shared.arrivals.received(self.index, .{
            .now_ms = started_ms,
            .blocks = self.peer.pending_live,
            .rate_bytes_s = try self.download_meter.estimated_bytes_s(time_ms),
            .backlogged = self.input_filled,
        });
        self.shared.arrivals.working(self.index);
        defer self.shared.arrivals.worked(self.index, started_ms, now_ms(self.shared.io));
        const writing = try self.shared.begin_block(self.index, block) orelse {
            if (self.shared.memory_limited()) self.exclude_local_work(started_ms);
            return false;
        };
        const finished = self.store(writing, block) catch |err| {
            if (err != error.HashMismatch) self.shared.abandon_piece(writing);
            return err;
        };
        self.exclude_local_work(started_ms);
        return finished;
    }

    fn exclude_local_work(self: *Worker, started_ms: i64) void {
        const current_ms = now_ms(self.shared.io);
        const elapsed_ms = current_ms -| started_ms;
        if (elapsed_ms > 0) self.peer.extend_deadlines(@intCast(elapsed_ms));
        self.refresh_deadline_at(current_ms, self.block_timeout_ms());
    }

    fn store(self: *Worker, writing: Writing, block: wire.Piece) !bool {
        try self.shared.write_block(writing, block);
        self.post_block(.block_finished, block.piece_index, block.begin_bytes);
        const relaxed = self.pace.relaxed();
        const urgent = relaxed and self.shared.crowded(self.pace.held_bytes());
        const pace: piece_stream.Streams.Pace = if (urgent) .eager else .full_chunks;
        const ready = try self.shared.finish_block(writing, pace);
        self.unhashed = if (ready) null else writing;
        if (!ready) return false;
        if (!relaxed and self.shared.verifying.push(self.shared.io, writing)) return false;
        return self.shared.finish_piece(self.index, writing);
    }

    fn cancel_pending(self: *Worker) !void {
        for (self.peer.pending) |*slot| {
            const pending = slot.* orelse continue;
            if (!self.peer.fast_enabled) self.peer.clear_request(slot);
            try self.channel.send(.{ .cancel = pending.request });
        }
    }

    fn cancel_pending_best_effort(self: *Worker) void {
        if (self.handed_off) return;
        const io = self.shared.io;
        const previous = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(previous);
        const finish_ms = @min(self.shared.options.deadline_ms, now_ms(io) + poll_ms);
        const timeout = deadline(finish_ms);
        self.channel.set_timeout(if (self.channel.utp != null)
            deadline(@max(now_ms(io), finish_ms - 5))
        else
            timeout);
        self.cancel_pending() catch {};
        self.channel.finish_or_abort(timeout) catch {};
    }

    fn block_timeout_ms(self: *const Worker) u32 {
        return self.silence_timeout_ms(self.peer.pending_live != 0);
    }

    fn silence_timeout_ms(self: *const Worker, waiting: bool) u32 {
        const configured = if (waiting)
            self.shared.timeout_ms("piece_ms")
        else
            self.shared.timeout_ms("peer_ms");
        const selected = if (self.shared.staged) @max(configured, 3000) else configured;
        return @min(selected, self.transport_timeout_ms);
    }

    fn refresh_deadline(self: *Worker) void {
        self.refresh_deadline_after(self.block_timeout_ms());
    }

    fn refresh_request_deadline(self: *Worker) void {
        self.refresh_deadline_after(self.silence_timeout_ms(true));
    }

    fn refresh_deadline_after(self: *Worker, timeout_ms: u32) void {
        self.refresh_deadline_at(now_ms(self.shared.io), timeout_ms);
    }

    fn refresh_deadline_at(self: *Worker, current_ms: i64, timeout_ms: u32) void {
        const candidate = @as(i96, current_ms) + timeout_ms;
        self.deadline_ms = @intCast(@min(self.shared.options.deadline_ms, candidate));
        self.update_network_timeout();
    }

    fn request_timeout_ms(self: *const Worker) u32 {
        const selected = self.shared.timeout_ms("request_ms");
        const staged = if (self.shared.staged) @max(selected, 3000) else selected;
        return @min(staged, self.transport_timeout_ms);
    }

    fn pending_finish_ms(self: *const Worker) i64 {
        if (self.rate_gate.idle(self.peer.pending)) return self.shared.options.deadline_ms;
        if (self.idle_relay()) return self.shared.options.deadline_ms;
        var finish: i96 = self.deadline_ms;
        if (self.shared.staged) for (self.peer.pending) |entry| {
            if (entry) |pending| finish = @min(finish, pending.deadline_ms);
        };
        return @intCast(finish);
    }

    fn idle_relay(self: *const Worker) bool {
        if (!self.shared.holepunch_enabled or self.remote_extensions.holepunch_id == 0)
            return false;
        if (self.peer.local_interested) return false;
        return self.peer.pending_live == 0;
    }

    fn update_network_timeout(self: *Worker) void {
        self.channel.set_timeout(deadline(self.pending_finish_ms()));
    }

    fn pace_idle(self: *Worker) void {
        const quiet = self.peer.pending_live == 0 and
            self.uploads.count == 0 and !self.uploads.gate.waiting and
            (self.peer.remote_choking or !self.peer.local_interested);
        self.poll_wait_ms = if (quiet) signal_wait_ms_max else poll_ms;
    }

    fn receive(self: *Worker) !?wire.Message {
        if (self.receiver.ready) self.receiver.release();
        while (true) {
            if (self.input_offset < self.input_length) {
                const source = self.workspace.incoming[self.input_offset..self.input_length];
                const direct = self.receiver.buffered_bytes == 0;
                const result = if (direct)
                    self.receiver.borrow(source)
                else
                    self.receiver.feed(source);
                const fed = result catch |err| {
                    return if (err == error.BufferTooSmall) error.MessageTooLarge else err;
                };
                self.input_offset += fed.consumed_bytes;
                if (fed.message) |message| return message;
                if (fed.consumed_bytes != 0) continue;
            }
            if (try self.hash_early()) return null;
            if (!try self.read_input()) return null;
        }
    }

    fn hash_early(self: *Worker) !bool {
        const writing = self.unhashed orelse return false;
        if (self.input_filled) return false;
        self.unhashed = null;
        if (!try self.shared.start_eager(writing)) return false;
        const started_ms = now_ms(self.shared.io);
        const completed = self.shared.finish_piece(self.index, writing) catch |err| {
            if (err != error.HashMismatch) self.shared.abandon_piece(writing);
            return err;
        };
        self.exclude_verifying(started_ms);
        if (completed) self.maintained_ms = 0;
        return completed;
    }

    fn read_input(self: *Worker) !bool {
        const kept = self.input_length - self.input_offset;
        const incoming = &self.workspace.incoming;
        if (self.input_offset != 0)
            @memmove(incoming[0..kept], incoming[self.input_offset..self.input_length]);
        self.input_offset = 0;
        self.input_length = kept;
        const end = @max(self.pace.read_bytes(), @min(kept + read_free_min, incoming.len));
        const partial = kept != 0 or self.receiver.buffered_bytes != 0;
        const current_ms = now_ms(self.shared.io);
        const active_finish = self.pending_finish_ms();
        if (current_ms >= active_finish) return error.Timeout;
        const finish_ms = @min(active_finish, current_ms + self.poll_wait_ms);
        const count = self.channel.read_some(incoming[kept..end], deadline(finish_ms)) catch |err| {
            if (err != error.Timeout) return peer_failure.read_error(err, partial);
            self.pace_idle();
            return false;
        };
        self.poll_wait_ms = poll_ms;
        if (count == 0) return if (partial) error.TruncatedFrame else error.EndOfStream;
        self.input_length = kept + count;
        self.input_filled = self.input_length == end;
        self.pace.record(current_ms, count);
        return true;
    }
};

fn local_reserved(private_torrent: bool) [8]u8 {
    var reserved: [8]u8 = @splat(0);
    if (!private_torrent) reserved[5] = 0x10;
    reserved[7] |= 0x04;
    return reserved;
}

fn piece_bit(index: u32) u8 {
    return @as(u8, 0x80) >> @intCast(index % 8);
}

fn complete_bitfield(bits: []const u8, piece_count: u32) bool {
    const full_bytes_len = piece_count / 8;
    if (bits.len < (piece_count + 7) / 8) return false;
    for (bits[0..full_bytes_len]) |byte| if (byte != 0xff) return false;
    const remainder: u3 = @intCast(piece_count % 8);
    if (remainder == 0) return true;
    const mask = ~(@as(u8, 0xff) >> remainder);
    return bits[full_bytes_len] & mask == mask;
}

fn external_address(payload: []const u8, nodes: []bencode.Node) ?Io.net.IpAddress {
    const tree = bencode.parse_with_buffer(payload, nodes, .{}) catch return null;
    const index = tree.get(tree.root_index, "yourip") orelse return null;
    const node = tree.get_node(index) orelse return null;
    if (node.data != .string) return null;
    const bytes = tree.bytes(node.data.string) orelse return null;
    if (bytes.len == 4) return .{ .ip4 = .{ .bytes = bytes[0..4].*, .port = 0 } };
    if (bytes.len == 16) return .{ .ip6 = .{ .bytes = bytes[0..16].*, .port = 0 } };
    return null;
}

fn publication_address(address: Io.net.IpAddress) ?Io.net.IpAddress {
    var canonical = address;
    if (address == .ip6) {
        const value = address.ip6;
        if (std.mem.allEqual(u8, value.bytes[0..10], 0) and
            value.bytes[10] == 255 and value.bytes[11] == 255)
        {
            canonical = .{ .ip4 = .{ .bytes = value.bytes[12..16].*, .port = value.port } };
        }
    }
    pex.validate_address(canonical) catch return null;
    return canonical;
}

fn random_seed(io: Io) u64 {
    var bytes: [8]u8 = undefined;
    io.random(&bytes);
    return std.mem.readInt(u64, &bytes, .little);
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn deadline(milliseconds: i64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, milliseconds) * std.time.ns_per_ms),
    } };
}

const TestJoinFailure = struct {
    var ready: Io.Event = .unset;
    var blocked: Io.Event = .unset;

    fn run(shared: *Shared, index: u8, _: Io.net.IpAddress) Result {
        if (index == 0) {
            ready.set(shared.io);
            blocked.wait(shared.io) catch {};
            shared.mutex.lockUncancelable(shared.io);
            shared.failure = error.NoSpaceLeft;
            shared.mutex.unlock(shared.io);
            return .{ .worker = index, .failure = error.NoSpaceLeft };
        }
        ready.wait(shared.io) catch |err| return .{ .worker = index, .failure = err };
        shared.mutex.lockUncancelable(shared.io);
        defer shared.mutex.unlock(shared.io);
        const piece = shared.scheduler.claim(index, &.{0x80}, 0) catch |err|
            return .{ .worker = index, .failure = err };
        _ = shared.scheduler.commit(index, piece orelse
            return .{ .worker = index, .failure = error.InvalidPieceLease }) catch |err|
            return .{ .worker = index, .failure = err };
        return .{ .worker = index, .failure = null };
    }
};

test "swarm: late disk failure during final join prevents successful completion" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    var shared = Shared{
        .io = testing_io,
        .torrent = undefined,
        .workspace = workspace,
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &.{ .{ .ip4 = .loopback(1) }, .{ .ip4 = .loopback(2) } },
            .peer_id = @splat(0),
            .deadline_ms = now_ms(testing_io) + 1000,
            .peer_timeout_ms = 1000,
        },
        .scheduler = try Scheduler.init(1, &workspace.verified),
    };
    TestJoinFailure.ready = .unset;
    TestJoinFailure.blocked = .unset;
    shared.torrent.piece_length_bytes = 3;
    try std.testing.expectError(error.NoSpaceLeft, run_workers_with(&shared, TestJoinFailure.run));
    try std.testing.expect(shared.scheduler.complete());
}

const TestLateVerification = struct {
    var finishing: ?Io.Future(void) = null;

    fn run(shared: *Shared, index: u8, _: Io.net.IpAddress) Result {
        const exhausted: Result = .{ .worker = index, .failure = error.EndOfStream };
        if (finishing != null) return exhausted;
        shared.verifying.running = 1;
        finishing = shared.io.concurrent(finish, .{ shared, index }) catch |err| {
            shared.verifying.running = 0;
            return .{ .worker = index, .failure = err };
        };
        return exhausted;
    }

    fn finish(shared: *Shared, index: u8) void {
        shared.io.sleep(.fromMilliseconds(30), .awake) catch {};
        commit(shared, index) catch |err| shared.note_failure(err);
        shared.verifying.mutex.lockUncancelable(shared.io);
        defer shared.verifying.mutex.unlock(shared.io);
        shared.verifying.running = 0;
    }

    fn commit(shared: *Shared, index: u8) !void {
        shared.mutex.lockUncancelable(shared.io);
        defer shared.mutex.unlock(shared.io);
        const piece = try shared.scheduler.claim(index, &.{0x80}, 0);
        _ = try shared.scheduler.commit(index, piece orelse return error.InvalidPieceLease);
    }
};

test "swarm: exhausted peers wait for the piece still being verified" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    var shared = Shared{
        .io = testing_io,
        .torrent = undefined,
        .workspace = workspace,
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &.{.{ .ip4 = .loopback(1) }},
            .peer_id = @splat(0),
            .deadline_ms = now_ms(testing_io) + 5000,
            .peer_timeout_ms = 1000,
        },
        .scheduler = try Scheduler.init(1, &workspace.verified),
    };
    shared.torrent.piece_length_bytes = 3;
    TestLateVerification.finishing = null;
    const outcome = run_workers_with(&shared, TestLateVerification.run);
    if (TestLateVerification.finishing) |*finishing| finishing.await(testing_io);
    try outcome;
    try std.testing.expect(shared.scheduler.complete());
}

test "swarm: a staged commit also stores the piece handed over while it held the lock" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(test_pieces[0..2], &.{});
    defer fixture.deinit();
    try fixture.with_storage();
    const file = fixture.file.?;
    const shared = &fixture.shared;
    const stage_workspace = try std.testing.allocator.create(stage_module.Workspace);
    defer std.testing.allocator.destroy(stage_workspace);
    var stage = try stage_module.Stage.open(io, stage_workspace);
    defer stage.close();
    const info = try piece_module.info(shared.torrent, 0);
    try stage.begin(.{
        .piece_index = 0,
        .data_length_bytes = 3,
        .sha1 = info.hash,
        .sha1_length_bytes = 3,
    });
    const request: wire.Request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    try stage.write_block(request, "abc", shared.options.deadline_ms);
    try stage.verify(shared.options.deadline_ms);
    _ = try shared.scheduler.claim(0, &.{0x80}, 0);
    _ = try shared.scheduler.claim(1, &.{0x40}, 0);
    const stored = shared.workspace.blocks.claim(1, 0);
    @memcpy(shared.block_bytes(stored)[0..3], "def");
    const chunk: piece_stream.Chunk = .{ .first = 0, .count = 1, .last = true };
    shared.handover.push(.{ .slot = 1, .piece_index = 1, .chunk = chunk });
    try std.testing.expect(try shared.commit_staged(0, info, &stage));
    var output: [6]u8 = undefined;
    try std.testing.expectEqual(output.len, try file.readPositionalAll(io, &output, 0));
    try std.testing.expectEqualStrings("abcdef", &output);
    try std.testing.expect(shared.scheduler.complete());
}

test "swarm: coalesced PEX wakeup leaves room for every worker completion" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    const peers = [_]Io.net.IpAddress{ .{ .ip4 = .loopback(1) }, .{ .ip4 = .loopback(2) } };
    workspace.candidates = try candidates.Pool.init(&peers, 0);
    var events: [5]Completion = undefined;
    var queue = Io.Queue(Completion).init(&events);
    var shared = Shared{
        .io = io,
        .torrent = undefined,
        .workspace = workspace,
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &peers,
            .peer_id = @splat(0),
            .deadline_ms = now_ms(io) + 1000,
            .peer_timeout_ms = 1000,
        },
        .scheduler = try Scheduler.init(1, &workspace.verified),
        .completion_queue = &queue,
    };
    _ = try shared.take_candidate(0);
    _ = try shared.take_candidate(1);
    const additions = [_][6]u8{ .{ 127, 0, 0, 2, 0, 1 }, .{ 127, 0, 0, 3, 0, 1 } };
    for (additions, 0..) |address, worker| {
        try shared.admit_pex(@intCast(worker), .{
            .added = .{ .{ .bytes = &address }, .{ .ipv6 = true } },
        });
    }
    Shared.notify_policy(&shared, io);
    try queue.putOneUncancelable(io, .{ .expiry = {} });
    try queue.putOneUncancelable(io, .{ .worker = .{ .worker = 0, .failure = error.Canceled } });
    try queue.putOneUncancelable(io, .{ .worker = .{ .worker = 1, .failure = error.Canceled } });
    var received: [5]Completion = undefined;
    try std.testing.expectEqual(received.len, try queue.get(io, &received, 0));
    try std.testing.expect(received[0] == .pex);
    try std.testing.expect(received[1] == .policy);
    try std.testing.expect(received[2] == .expiry);
    try std.testing.expect(received[3] == .worker and received[4] == .worker);
    try std.testing.expect(shared.policy_interrupt.load(.acquire));
    try shared.consume_notice();
    try std.testing.expect(!shared.pex_notice_pending);
    try std.testing.expectEqual(@as(usize, 0), try queue.get(io, &received, 0));
}

test "swarm: PEX publication exposes only other connected peers in permitted scope" {
    const io = testing_io;
    var nodes: [32]bencode.Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try torrent_module.parse_info(
        "d6:lengthi0e4:name1:x12:piece lengthi1e6:pieces0:e",
        .{ .nodes = &nodes, .files = &files, .path_components = &paths },
    );
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    var shared = Shared{
        .io = io,
        .torrent = torrent,
        .workspace = workspace,
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = now_ms(io) + 1000,
            .peer_timeout_ms = 1000,
        },
        .scheduler = try Scheduler.init(1, &workspace.verified),
    };
    try workspace.availability.reset(1);
    const public = try Io.net.IpAddress.parseLiteral("1.1.1.1:6881");
    const other = try Io.net.IpAddress.parseLiteral("[2606:4700::1111]:6881");
    const local: Io.net.IpAddress = .{ .ip4 = .loopback(6881) };
    try std.testing.expect(!(try shared.publication(0)).contains(public));
    try shared.connected(0, public, shared.options.transport);
    try shared.connected(1, local, shared.options.transport);
    const public_view = try shared.publication(0);
    try std.testing.expect(!public_view.contains(local));
    try std.testing.expect(!public_view.contains(public));
    try std.testing.expect((try shared.publication(1)).contains(public));
    try shared.connected(1, other, shared.options.transport);
    try std.testing.expect((try shared.publication(0)).contains(other));
    shared.release(1);
    try std.testing.expect(!(try shared.publication(0)).contains(other));
    const mapped_local = try Io.net.IpAddress.parseLiteral("[::ffff:127.0.0.1]:6881");
    try shared.connected(1, mapped_local, shared.options.transport);
    try std.testing.expect(shared.published.entries[1].?.address.eql(&local));
    try std.testing.expect(!(try shared.publication(0)).contains(local));
    const mapped_public = try Io.net.IpAddress.parseLiteral("[::ffff:1.1.1.1]:6881");
    try shared.connected(1, mapped_public, shared.options.transport);
    try std.testing.expect((try shared.publication(0)).entries[1] == null);
    const invalid = try Io.net.IpAddress.parseLiteral("0.0.0.0:6881");
    try shared.connected(1, invalid, shared.options.transport);
    try std.testing.expect(shared.published.entries[1] == null);
    shared.published = .{};
    shared.torrent.private_torrent = true;
    try shared.connected(0, public, shared.options.transport);
    try shared.connected(1, local, shared.options.transport);
    for (shared.published.entries) |entry| try std.testing.expect(entry == null);
}

test "swarm: endgame winner writes and counts once while a completed duplicate is discarded" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "endgame", .{ .read = true });
    defer file.close(io);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    var progress: progress_module.Progress = .{};
    progress.metadata(3, 1);
    var shared = Shared{
        .io = io,
        .torrent = undefined,
        .workspace = workspace,
        .options = .{
            .storage = .{ .single = file },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = now_ms(io) + 1000,
            .peer_timeout_ms = 1000,
            .progress = &progress,
        },
        .scheduler = try Scheduler.init(1, &workspace.verified),
    };
    shared.torrent.piece_length_bytes = 3;
    shared.torrent.length_bytes = 3;
    shared.torrent.source = &@as([20]u8, @splat(0));
    shared.torrent.pieces = .{ .start = 0, .end = 20 };
    workspace.streams.reset();
    workspace.blocks.reset(.{ .bytes = &.{} }, .{ .piece_length_bytes = 3, .slots_len = 2 });
    for ([_][]const u8{ "abc", "bad" }, 0..) |bytes, slot| {
        const stored = workspace.blocks.claim(@intCast(slot), 0);
        @memcpy(shared.block_bytes(stored)[0..3], bytes);
    }
    const chunk: piece_stream.Chunk = .{ .first = 0, .count = 1, .last = true };
    const unleased = shared.hand_over(0, 0, chunk);
    try std.testing.expectError(error.InvalidPieceLease, unleased);
    shared.failure = null;
    _ = try shared.scheduler.claim(0, &.{0x80}, 0);
    _ = try shared.scheduler.claim_endgame(1, &.{0x80}, 0);
    try std.testing.expect(try shared.hand_over(0, 0, chunk));
    try std.testing.expect(try shared.hand_over(1, 0, chunk));
    var output: [3]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(io, &output, 0));
    try std.testing.expectEqualStrings("abc", &output);
    try std.testing.expectEqual(@as(u64, 3), progress.snapshot().written_bytes);
    try std.testing.expectEqual(@as(u64, 3), progress.snapshot().verified_bytes);
}

test "swarm: completed endgame duplicate releases its lease before another piece claim" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    workspace.streams.reset();
    @memset(&workspace.verified, 0);
    var shared = Shared{
        .io = testing_io,
        .torrent = undefined,
        .workspace = workspace,
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = 0,
            .peer_timeout_ms = 1000,
        },
        .scheduler = try Scheduler.init(2, &workspace.verified),
    };
    _ = try shared.scheduler.claim(0, &.{0x80}, 0);
    _ = try shared.scheduler.claim_endgame(1, &.{0x80}, 0);
    try std.testing.expect(!try shared.scheduler.commit(0, 0));
    try std.testing.expect(!try shared.commit_required(1, 0));
    try std.testing.expect(shared.scheduler.leases[1] == null);
    try std.testing.expectEqual(@as(?u32, 1), try shared.scheduler.claim(1, &.{0x40}, 0));
}

test "swarm: decoded payload accounting includes losing data and excludes control messages" {
    var monitor: network_monitor.Monitor = .{};
    var shared: Shared = .{
        .io = testing_io,
        .torrent = undefined,
        .workspace = undefined,
        .scheduler = undefined,
        .options = .{
            .network = &monitor,
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = 0,
            .peer_timeout_ms = 1000,
        },
    };
    try shared.count_received(.keepalive);
    try shared.count_received(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = "abc",
    } });
    try shared.count_received(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = "bad",
    } });
    try std.testing.expectEqual(@as(u64, 6), monitor.received_bytes.load(.acquire));
}

test "swarm uTP: candidates preserve provenance flags across unscoped address families" {
    var record: candidates.Record = .{ .address = .{ .ip4 = .loopback(1) } };
    try std.testing.expect(compatible_candidate(.tcp, record));
    try std.testing.expect(compatible_candidate(.utp, record));
    record.source = 0;
    try std.testing.expect(compatible_candidate(.tcp, record));
    try std.testing.expect(!compatible_candidate(.utp, record));
    record.flags = 0x04;
    try std.testing.expect(compatible_candidate(.utp, record));
    record.address = .{ .ip6 = .loopback(1) };
    try std.testing.expect(compatible_candidate(.utp, record));
    try std.testing.expect(compatible_candidate(.tcp, record));
    record.source = null;
    try std.testing.expect(compatible_candidate(.utp, record));
    record.address = try Io.net.IpAddress.parseLiteral("[fe80::1]:1");
    try std.testing.expect(!compatible_candidate(.utp, record));
}

test "swarm uTP: skipped candidates advance without assignment or peer failure" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    workspace.candidates = .{};
    workspace.candidates.len = 4;
    workspace.candidates.records[0] = .{
        .address = try Io.net.IpAddress.parseLiteral("[fe80::1]:1"),
    };
    workspace.candidates.records[1] = .{
        .address = .{ .ip4 = .loopback(2) },
        .source = 0,
    };
    workspace.candidates.records[2] = .{ .address = .{ .ip4 = .loopback(3) } };
    workspace.candidates.records[3] = .{
        .address = .{ .ip4 = .loopback(4) },
        .source = 0,
        .flags = 0x04,
    };
    var monitor: network_monitor.Monitor = .{};
    var shared: Shared = .{
        .io = testing_io,
        .torrent = undefined,
        .workspace = workspace,
        .scheduler = undefined,
        .options = .{
            .transport = .utp,
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = 0,
            .peer_timeout_ms = 1000,
            .network = &monitor,
        },
    };
    const first = (try shared.take_candidate(0)) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u8, 2), first.index);
    try std.testing.expectEqual(candidates.Status.done, workspace.candidates.records[0].status);
    try std.testing.expectEqual(candidates.Status.done, workspace.candidates.records[1].status);
    try shared.finish_candidate(0, null);
    const next = (try shared.take_candidate(1)) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u8, 3), next.index);
    try shared.finish_candidate(1, null);
    try std.testing.expect((try shared.take_candidate(0)) == null);
    try std.testing.expectEqual(@as(u32, 0), monitor.snapshot().peer_errors);
    try std.testing.expect(shared.failure == null);
}

test "swarm: remote peer errors end one worker while local faults end the transfer" {
    try peer_failure.expect_scopes(WorkerFatal, &peer_failure.remote_samples);
    try peer_failure.expect_scopes(WorkerFatal, &.{
        error.HashMismatch,
        error.PexForbiddenAddress,
        error.ConnectionCapacityExceeded,
        error.WebseedUnavailable,
        error.HeaderTooLarge,
        error.UnsupportedMessageType,
    });
    try std.testing.expectEqual(
        peer_failure.Scope.transfer,
        worker_scope(error.UploadIntegrityMismatch),
    );
    var monitor: network_monitor.Monitor = .{};
    var shared: Shared = .{
        .io = testing_io,
        .torrent = undefined,
        .workspace = undefined,
        .scheduler = undefined,
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = 0,
            .peer_timeout_ms = 1000,
            .network = &monitor,
        },
    };
    for (peer_failure.remote_samples) |err| try std.testing.expectEqual(err, shared.failed(err));
    const counted: u32 = peer_failure.remote_samples.len;
    try std.testing.expectEqual(counted, monitor.snapshot().peer_errors);
    try std.testing.expect(shared.failure == null);
    try std.testing.expectEqual(error.Canceled, shared.failed(error.Canceled));
    try std.testing.expect(shared.failure == null);
    try std.testing.expectEqual(error.InvalidPieceLease, shared.failed(error.InvalidPieceLease));
    try std.testing.expectEqual(error.InvalidPieceLease, shared.failure.?);
    try std.testing.expectEqual(error.NoSpaceLeft, shared.failed(error.NoSpaceLeft));
    try std.testing.expectEqual(error.InvalidPieceLease, shared.failure.?);
    try std.testing.expectEqual(counted, monitor.snapshot().peer_errors);
}

test "swarm: a peer budget expiry before the transfer deadline is PeerTimeout" {
    var shared: Shared = .{
        .io = testing_io,
        .torrent = undefined,
        .workspace = undefined,
        .scheduler = undefined,
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = std.math.maxInt(i64),
            .peer_timeout_ms = 1000,
        },
    };
    try std.testing.expectEqual(error.PeerTimeout, shared.failed(error.Timeout));
    try std.testing.expectEqual(error.EndOfStream, shared.failed(error.EndOfStream));
    try std.testing.expectEqual(peer_failure.Scope.peer, worker_scope(error.PeerTimeout));
    try std.testing.expect(@import("peer_wait.zig").awaiting(error.PeerTimeout));
    shared.options.deadline_ms = 0;
    try std.testing.expectEqual(error.Timeout, shared.failed(error.Timeout));
    try std.testing.expect(shared.failure == null);
}

test "swarm: a local commit failure ends the transfer whatever its error name" {
    const peer_wait = @import("peer_wait.zig");
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    const stored = fixture.workspace.blocks.claim(0, 0);
    @memcpy(fixture.shared.block_bytes(stored)[0..3], test_pieces[0]);
    const writing: Writing = .{
        .slot = 0,
        .block = .{ .piece_index = 0, .block_index = 0 },
        .piece_length_bytes = 3,
    };
    try fixture.workspace.picker.begin_piece(0, 0);
    fixture.workspace.streams.begin(0);
    _ = try fixture.workspace.picker.mark_writing(0, writing.block);
    try std.testing.expect(try fixture.shared.finish_block(writing, .full_chunks));
    fixture.shared.scheduler.piece_count = 0;
    try std.testing.expectError(error.InvalidPieceIndex, fixture.shared.finish_piece(0, writing));
    try std.testing.expectEqual(peer_failure.Scope.peer, worker_scope(error.InvalidPieceIndex));
    try std.testing.expectEqual(error.InvalidPieceIndex, fixture.shared.failure.?);
    try std.testing.expectError(error.InvalidPieceIndex, fixture.shared.complete());
    const reported = fixture.shared.outcome(error.InvalidPieceIndex);
    try std.testing.expectEqual(error.LocalTransferFailure, reported);
    try std.testing.expect(!peer_wait.awaiting(reported));
    try std.testing.expectEqual(error.NoPeers, fixture.shared.outcome(error.NoPeers));
}

test "swarm: setup failures stay local even when their name reads as a peer error" {
    const peer_wait = @import("peer_wait.zig");
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var options = fixture.shared.options;
    options.piece_deadlines = &.{.{ .piece_index = 99, .deadline_ms = 0 }};
    const io = testing_io;
    const torrent = fixture.shared.torrent;
    const failure = transfer(io, torrent, options, fixture.workspace);
    try std.testing.expectError(error.LocalTransferFailure, failure);
    try std.testing.expect(peer_wait.awaiting(error.InvalidPieceIndex));
    try std.testing.expect(!peer_wait.awaiting(error.LocalTransferFailure));
    options.piece_deadlines = &.{};
    options.verified_pieces = &.{ 0xff, 0xff };
    const resumed = transfer(io, torrent, options, fixture.workspace);
    try std.testing.expectError(error.InvalidResumeBitfield, resumed);
    try std.testing.expectEqual(error.Canceled, local_failure(error.Canceled));
    try std.testing.expectEqual(error.Timeout, local_failure(error.Timeout));
}

fn startup_failures(comptime function: anytype) []const [:0]const u8 {
    const returned = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
    return @typeInfo(@typeInfo(returned).error_union.error_set).error_set.error_names.?;
}

test "swarm: every startup failure ends the transfer as a local fault" {
    const peer_wait = @import("peer_wait.zig");
    const download = @import("download.zig");
    const sets = comptime .{
        startup_failures(prepare_transfer),
        startup_failures(load_transfer),
        startup_failures(Shared.configure),
        startup_failures(Scheduler.init),
        startup_failures(choker_module.Choker.init),
    };
    var checked_count: u32 = 0;
    inline for (sets) |names| {
        inline for (names) |name| {
            const err = @field(anyerror, name);
            const mapped = local_failure(err);
            if (err != error.Canceled and err != error.Timeout) {
                try std.testing.expectEqual(peer_failure.Scope.transfer, download.scope(mapped));
                try std.testing.expect(!peer_wait.awaiting(mapped));
                checked_count += 1;
            }
        }
    }
    try std.testing.expect(checked_count > 0);
}

test "swarm uTP: outgoing PEX flags describe the actual connected transport" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    var shared: Shared = .{
        .io = testing_io,
        .torrent = undefined,
        .workspace = workspace,
        .scheduler = undefined,
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = 0,
            .peer_timeout_ms = 1000,
        },
    };
    shared.torrent.private_torrent = false;
    const first = try Io.net.IpAddress.parseLiteral("1.1.1.1:6881");
    const second = try Io.net.IpAddress.parseLiteral("8.8.8.8:6882");
    for ([_]tcp.Transport{ .tcp, .utp }) |transport| {
        shared.options.transport = if (transport == .tcp) .utp else .tcp;
        try shared.connected(0, first, transport);
        try shared.connected(1, second, transport);
        const snapshot = try shared.publication(0);
        var publisher: Publication.Publisher = .{};
        var output: [256]u8 = undefined;
        const prepared = (try publisher.prepare(snapshot, 0, &output)) orelse
            return error.TestUnexpectedResult;
        var nodes: [32]bencode.Node = undefined;
        const message = try pex.decode(prepared.payload, &nodes, .{});
        const peer = try message.added[0].get(0);
        try std.testing.expect(peer.address.eql(&second));
        const expected: u8 = if (transport == .utp) 0x14 else 0x10;
        try std.testing.expectEqual(expected, peer.flags);
    }
}

test "swarm BEP 55: PEX publishes holepunch encryption and uTP flags like libtorrent ut_pex" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    fixture.shared.options.transport = .utp;
    try fixture.shared.configure();
    try std.testing.expect(!fixture.shared.holepunch_enabled);
    var first = try fixture.worker(0, false);
    var second = try fixture.worker(1, false);
    const first_address = try Io.net.IpAddress.parseLiteral("1.1.1.1:6881");
    const second_address = try Io.net.IpAddress.parseLiteral("8.8.8.8:6882");
    try fixture.shared.connected_link(0, first_address, .{ .utp = true }, true);
    try fixture.shared.connected_link(1, second_address, .{
        .utp = true,
        .encrypted = true,
    }, true);
    try std.testing.expect((try fixture.shared.publication(0)).entries[1] == null);
    _ = try first.handle(.{ .extended = .{ .id = 0, .payload = "d1:md6:ut_pexi1eee" } });
    _ = try second.handle(.{ .extended = .{ .id = 0, .payload = "d1:md12:ut_holepunchi9eee" } });
    const to_first = try fixture.shared.publication(0);
    try std.testing.expectEqual(@as(u8, 0x1d), to_first.entries[1].?.flags);
    const to_second = try fixture.shared.publication(1);
    try std.testing.expectEqual(@as(u8, 0x14), to_second.entries[0].?.flags);
    _ = try second.handle(.{ .extended = .{ .id = 0, .payload = "d1:md12:ut_holepunchi0eee" } });
    const withdrawn = try fixture.shared.publication(0);
    try std.testing.expectEqual(@as(u8, 0x15), withdrawn.entries[1].?.flags);
}

test "swarm uTP: lifetime conversion rejects overflow before UDP access" {
    const workspace = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectError(error.TimerOverflow, PeerConnection.open(testing_io, .{
        .transport = .utp,
        .address = .{ .ip4 = .loopback(1) },
        .timeout_ms = 1000,
        .finish_ms = 1000,
        .global_finish_ms = std.math.maxInt(i64),
        .workspace = workspace,
    }));
    try std.testing.expectError(error.TimerOverflow, microseconds(-1));
}

fn test_prepare_picker(shared: *Shared, piece_count: u32) !void {
    try shared.workspace.picker.init_in_place(.{
        .piece_count = piece_count,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 3,
    });
    try shared.configure();
    shared.prepare_pieces();
}

test "swarm: buffered choke transitions precede new block requests" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    @memset(&workspace.verified, 0);
    try workspace.availability.reset(1);
    try workspace.availability.bitfield(0, &.{0x80});
    const hash: [20]u8 = @splat(0);
    var shared: Shared = .{
        .io = io,
        .torrent = .{
            .source = &hash,
            .files = &.{},
            .path_components = &.{},
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = 0, .end = 20 },
            .length_bytes = 3,
            .piece_length_bytes = 3,
            .info_hash = @splat(0),
        },
        .workspace = workspace,
        .scheduler = try Scheduler.init(1, &workspace.verified),
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = now_ms(io) + 1000,
            .peer_timeout_ms = 1000,
        },
    };
    try test_prepare_picker(&shared, 1);
    const layout: wire.Layout = .{
        .piece_count = 1,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 3,
    };
    var output: [64]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const peer = &workspace.peers[0];
    const control = "\x00\x00\x00\x01\x01\x00\x00\x00\x01\x00" ++
        "\x00\x00\x00\x01\x01";
    @memcpy(peer.incoming[0..control.len], control);
    var worker: Worker = .{
        .shared = &shared,
        .index = 0,
        .workspace = peer,
        .channel = .{ .writer = &writer, .frame = &peer.outgoing, .layout = layout },
        .peer = try peer_module.Peer.init(layout, &peer.available, &peer.pending),
        .receiver = try wire.Receiver.init(&peer.frame, layout),
        .input_length = control.len,
        .deadline_ms = shared.options.deadline_ms,
    };
    _ = try worker.peer.receive(.{ .bitfield = "\x80" });
    worker.peer.local_interested = true;
    _ = try worker.peer.receive(.unchoke);
    _ = try worker.receiver.feed(control[0..3]);
    worker.input_offset = 3;
    worker.input_length = 3;
    try worker.prepare_request();
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    worker.input_length = control.len;
    for (0..3) |_| {
        try worker.prepare_request();
        _ = try worker.peer.receive((try worker.receive()).?);
    }
    try worker.prepare_request();
    try std.testing.expectEqual(@as(usize, 17), writer.buffered().len);
    try std.testing.expectEqual(@as(u8, 6), writer.buffered()[4]);
}

test "swarm: waiting for another lease renews the configured transport deadline" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    try workspace.availability.reset(3);
    try workspace.availability.bitfield(0, &.{0x80});
    try workspace.availability.bitfield(1, &.{0x80});
    const finish_ms = now_ms(io) + 10000;
    var shared: Shared = .{
        .io = io,
        .torrent = undefined,
        .workspace = workspace,
        .scheduler = try Scheduler.init(3, &workspace.verified),
        .options = .{
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = finish_ms,
            .peer_timeout_ms = 1000,
        },
    };
    shared.torrent.piece_length_bytes = 3;
    shared.torrent.private_torrent = false;
    try test_prepare_picker(&shared, 3);
    _ = try shared.scheduler.claim(0, &.{0x80}, 0);
    const layout: wire.Layout = .{
        .piece_count = 3,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 3,
    };
    var worker: Worker = .{
        .shared = &shared,
        .index = 1,
        .workspace = &workspace.peers[1],
        .channel = .{
            .network = .{ .io = io, .stream = undefined, .timeout = deadline(finish_ms - 9000) },
            .frame = &workspace.peers[1].outgoing,
            .layout = layout,
        },
        .peer = try peer_module.Peer.init(
            layout,
            &workspace.peers[1].available,
            &workspace.peers[1].pending,
        ),
        .receiver = try wire.Receiver.init(&workspace.peers[1].frame, layout),
        .deadline_ms = finish_ms - 9000,
    };
    _ = try worker.peer.receive(.{ .bitfield = "\x80" });
    _ = try worker.peer.receive(.unchoke);
    try worker.prepare_request();
    try std.testing.expect(worker.waiting_lease);
    try std.testing.expectEqual(finish_ms, worker.deadline_ms);
    const timeout = worker.channel.network.?.timeout.toTimestamp(io) orelse
        return error.TestUnexpectedResult;
    try std.testing.expectEqual(finish_ms, timeout.raw.toMilliseconds());
}

fn wait_policy_idle(policy: *file_policy.Controller, generation: u64) !void {
    const io = testing_io;
    for (0..1000) |_| {
        policy.mutex.lockUncancelable(io);
        const waiting = policy.waiting;
        policy.mutex.unlock(io);
        const snapshot = policy.snapshot(io);
        if (waiting and snapshot.completed_generation == generation) return;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.TestPolicyNotIdle;
}

test "swarm policy: idle survives its work deadline and reopens an empty file before cancellation" {
    const io = testing_io;
    var nodes: [32]bencode.Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]bencode.Span = undefined;
    const torrent = try torrent_module.parse_info(
        "d6:lengthi0e4:name1:x12:piece lengthi1e6:pieces0:e",
        .{ .nodes = &nodes, .files = &files, .path_components = &paths },
    );
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    var parent: [4096]u8 = undefined;
    var path: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    const storage = try files_module.open(io, torrent, .{
        .path = try std.fmt.bufPrint(&path, "{s}/x", .{parent[0..length]}),
        .dynamic_selection = true,
        .selected_files = 0,
    }, &workspace.storage);
    defer storage.close(io);
    var policy_streams: file_policy.StreamStorage = undefined;
    var policy: file_policy.Controller = .{ .streams_storage = &policy_streams };
    const options: Options = .{
        .policy = &policy,
        .policy_timeout_ms = 100,
        .selected_files = 0,
        .storage = storage,
        .peers = &.{},
        .peer_id = @splat(0),
        .deadline_ms = now_ms(io) + 100,
        .peer_timeout_ms = 50,
    };
    var future = try io.concurrent(transfer, .{ io, torrent, options, workspace });
    defer future.cancel(io) catch {};
    try wait_policy_idle(&policy, 1);
    try std.testing.expectEqual(@as(i64, 0), policy.deadline_ms.load(.acquire));
    try io.sleep(.fromMilliseconds(120), .awake);
    const generation = try policy.request(io, &.{7}, true);
    try wait_policy_idle(&policy, generation);
    try std.testing.expect(file_policy.is_complete(policy.snapshot(io)));
    try std.testing.expectEqual(@as(u64, 1), policy.snapshot(io).created_files);
    const file = try temporary.dir.openFile(io, "x", .{});
    defer file.close(io);
    try std.testing.expectEqual(@as(u64, 0), (try file.stat(io)).size);
    try std.testing.expectError(error.Canceled, future.cancel(io));
    try std.testing.expect(!policy.waiting);
}

const TestPolicyBarrier = struct {
    var ready: [workers_max]Io.Event = @splat(.unset);

    fn run(shared: *Shared, index: u8, _: Io.net.IpAddress) Result {
        defer shared.release(index);
        shared.mutex.lockUncancelable(shared.io);
        _ = shared.scheduler.claim(index, &.{0xc0}, 0) catch |err| {
            shared.mutex.unlock(shared.io);
            return .{ .worker = index, .failure = err };
        };
        shared.mutex.unlock(shared.io);
        ready[index].set(shared.io);
        if (index == 0) {
            ready[1].wait(shared.io) catch |err|
                return .{ .worker = index, .failure = err };
            _ = shared.options.policy.?.request(shared.io, &.{0}, false) catch |err|
                return .{ .worker = index, .failure = err };
        }
        shared.io.sleep(.fromSeconds(5), .awake) catch |err|
            return .{ .worker = index, .failure = err };
        return .{ .worker = index, .failure = error.TestCancellationMissing };
    }
};

test "swarm policy: a requested update joins both leased workers before scheduler mutation" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    var policy_streams: file_policy.StreamStorage = undefined;
    var policy: file_policy.Controller = .{ .streams_storage = &policy_streams };
    try policy.configure(io, 1, 1);
    const peers = [_]Io.net.IpAddress{ .{ .ip4 = .loopback(1) }, .{ .ip4 = .loopback(2) } };
    workspace.candidates = try candidates.Pool.init(&peers, 0);
    var shared: Shared = .{
        .io = io,
        .torrent = undefined,
        .workspace = workspace,
        .options = .{
            .policy = &policy,
            .storage = .{ .single = .stdin() },
            .peers = &peers,
            .peer_id = @splat(0),
            .deadline_ms = now_ms(io) + 1000,
            .peer_timeout_ms = 1000,
        },
        .scheduler = try Scheduler.init(2, &workspace.verified),
    };
    TestPolicyBarrier.ready = @splat(.unset);
    shared.torrent.piece_length_bytes = 3;
    try std.testing.expectEqual(Epoch.policy, try run_epoch_with(&shared, TestPolicyBarrier.run));
    for (shared.scheduler.leases) |lease| try std.testing.expect(lease == null);
    try std.testing.expect(shared.completion_queue == null);
    try std.testing.expect(policy.signal == null);
    try std.testing.expect(policy.snapshot(io).pending);
    shared.reset_epoch();
    for (shared.assigned) |assigned| try std.testing.expect(assigned == null);
    try shared.scheduler.select(&.{0});
    try std.testing.expect(shared.scheduler.complete());
}

const TestExpiryWorker = struct {
    var started: std.atomic.Value(bool) = .init(false);
    var canceled: std.atomic.Value(bool) = .init(false);

    fn initialize_plan(shared: *Shared, work: file_policy.WorkUpdate) !void {
        const plan = if (shared.streams) |*value| value else return error.TestMissingStreamPlan;
        try plan.rebuild(&work.stream.reservations, work.stream.revision);
        shared.workspace.priorities[0] = 0;
        try shared.scheduler.select_streams(.{
            .wanted = plan.buffers.wanted,
            .required = plan.buffers.required,
            .urgent = plan.buffers.urgent,
            .priorities = shared.workspace.priorities[0..1],
        });
    }

    fn run(shared: *Shared, index: u8, _: Io.net.IpAddress) Result {
        defer shared.release(index);
        shared.mutex.lockUncancelable(shared.io);
        _ = shared.scheduler.claim(index, &.{0x80}, 0) catch |err| {
            shared.mutex.unlock(shared.io);
            return .{ .worker = index, .failure = err };
        };
        shared.mutex.unlock(shared.io);
        started.store(true, .release);
        shared.io.sleep(.fromSeconds(5), .awake) catch |err| {
            canceled.store(err == error.Canceled, .release);
            return .{ .worker = index, .failure = err };
        };
        return .{ .worker = index, .failure = error.TestExpectedCancellation };
    }
};

test "swarm streams: one expiry timer cancels and joins a blocked leased worker" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    @memset(&workspace.wanted, 0);
    var policy_streams: file_policy.StreamStorage = undefined;
    var policy: file_policy.Controller = .{ .streams_storage = &policy_streams };
    try policy.configure(io, 1, 0);
    try policy.enable_streams(io, 1);
    const reserved_ms = now_ms(io);
    const owner = try policy.reserve_range(io, .{
        .geometry = .{
            .file_index = 0,
            .piece_count = 1,
            .offset_bytes = 0,
            .length_bytes = 1,
            .required_first_piece = 0,
            .required_end_piece = 1,
            .urgent_first_piece = 0,
            .urgent_end_piece = 1,
        },
        .now_ms = reserved_ms,
        .ttl_ms = 200,
    });
    const work = (try policy.take_stream_work(io, now_ms(io))).?;
    try policy.stream_applied(io, work.stream.revision);
    const peers = [_]Io.net.IpAddress{.{ .ip4 = .loopback(1) }};
    workspace.candidates = try candidates.Pool.init(&peers, 0);
    var shared: Shared = .{
        .io = io,
        .torrent = undefined,
        .workspace = workspace,
        .options = .{
            .policy = &policy,
            .storage = .{ .single = .stdin() },
            .peers = &peers,
            .peer_id = @splat(0),
            .deadline_ms = now_ms(io) + 2000,
            .peer_timeout_ms = 1000,
        },
        .scheduler = try Scheduler.init(1, &workspace.verified),
        .streams = try stream_plan_module.Plan.init(.{
            .piece_count = 1,
            .buffers = .{
                .wanted = workspace.wanted[0..1],
                .required = workspace.required[0..1],
                .urgent = workspace.urgent[0..1],
                .verified = workspace.verified[0..1],
            },
        }),
    };
    try TestExpiryWorker.initialize_plan(&shared, work);
    TestExpiryWorker.started.store(false, .release);
    TestExpiryWorker.canceled.store(false, .release);
    shared.torrent.piece_length_bytes = 3;
    try std.testing.expectEqual(Epoch.policy, try run_epoch_with(&shared, TestExpiryWorker.run));
    try std.testing.expect(TestExpiryWorker.started.load(.acquire));
    try std.testing.expect(TestExpiryWorker.canceled.load(.acquire));
    try std.testing.expect(shared.scheduler.leases[0] == null);
    try std.testing.expect(shared.completion_queue == null);
    const observed_ms = @max(now_ms(io), reserved_ms + 200);
    const expired = try policy.reservation_snapshot(io, owner.token, observed_ms);
    try std.testing.expectEqual(@import("stream_reservations.zig").Status.expired, expired.status);
}

const TestStreamCatalogue = struct {
    source: [42]u8 = undefined,
    files: [2]torrent_module.File = .{
        .{ .length_bytes = 2, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 3, .path_components_start = 1, .path_components_count = 1 },
    },
    paths: [2]bencode.Span = .{
        .{ .start = 40, .end = 41 }, .{ .start = 41, .end = 42 },
    },

    fn catalogue(self: *TestStreamCatalogue) torrent_module.Torrent {
        std.crypto.hash.Sha1.hash("abc", self.source[0..20], .{});
        std.crypto.hash.Sha1.hash("de", self.source[20..40], .{});
        @memcpy(self.source[40..], "ac");
        return .{
            .source = &self.source,
            .files = &self.files,
            .path_components = &self.paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = 0, .end = 40 },
            .length_bytes = 5,
            .piece_length_bytes = 3,
            .info_hash = @splat(0),
            .multi_file = true,
        };
    }
};

fn test_reserve_piece(policy: *file_policy.Controller, index: u8) !u64 {
    const io = testing_io;
    const admitted = try policy.reserve_range(io, .{
        .geometry = .{
            .file_index = index,
            .piece_count = 2,
            .offset_bytes = 0,
            .length_bytes = 1,
            .required_first_piece = index,
            .required_end_piece = index + 1,
            .urgent_first_piece = index,
            .urgent_end_piece = index + 1,
        },
        .now_ms = now_ms(io),
    });
    return admitted.token;
}

test "swarm streams: failed work settles pending owners and preserves older active ranges" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    @memset(&workspace.wanted, 0);
    var policy_streams: file_policy.StreamStorage = undefined;
    var policy: file_policy.Controller = .{ .streams_storage = &policy_streams };
    try policy.configure(io, 2, 0);
    try policy.enable_streams(io, 2);
    const old_owner = try test_reserve_piece(&policy, 0);
    const first = (try policy.take_stream_work(io, now_ms(io))).?;
    try policy.stream_applied(io, first.stream.revision);
    const new_owner = try test_reserve_piece(&policy, 1);
    const pending = (try policy.take_stream_work(io, now_ms(io))).?;
    var catalogue: TestStreamCatalogue = .{};
    var shared: Shared = .{
        .io = io,
        .torrent = catalogue.catalogue(),
        .workspace = workspace,
        .options = .{
            .policy = &policy,
            .storage = .{ .single = .stdin() },
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = now_ms(io) + 1000,
            .peer_timeout_ms = 1000,
        },
        .policy_state = .{ .generation = 1 },
        .scheduler = try Scheduler.init(2, &workspace.verified),
        .streams = try stream_plan_module.Plan.init(.{
            .piece_count = 2,
            .buffers = .{
                .wanted = workspace.wanted[0..1],
                .required = workspace.required[0..1],
                .urgent = workspace.urgent[0..1],
                .verified = workspace.verified[0..1],
            },
        }),
    };
    try fail_stream_work(&shared, pending.stream.revision, error.AccessDenied);
    const reservations = @import("stream_reservations.zig");
    const active = try policy.reservation_snapshot(io, old_owner, now_ms(io));
    const failed = try policy.reservation_snapshot(io, new_owner, now_ms(io));
    try std.testing.expectEqual(reservations.Status.active, active.status);
    try std.testing.expectEqual(reservations.Status.failed, failed.status);
    try std.testing.expectEqual(error.AccessDenied, failed.failure.?);
    const settled = policy.stream_state(io);
    try std.testing.expectEqual(settled.requested_revision, settled.processed_revision);
    try std.testing.expectEqual(@as(u32, 1), settled.remaining_pieces);
    try std.testing.expectEqual(@as(u8, 0x80), workspace.wanted[0]);
    try std.testing.expectEqual(@as(u64, 0), policy.snapshot(io).selected_files);
}

test "webseed scheduler commit gate rejects policy interruption before storage" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.picker.reset();
    @memset(&workspace.verified, 0);
    var shared: Shared = .{
        .io = testing_io,
        .torrent = undefined,
        .workspace = workspace,
        .options = .{
            .storage = undefined,
            .peers = &.{},
            .peer_id = @splat(0),
            .deadline_ms = now_ms(testing_io) + 1000,
            .peer_timeout_ms = 1000,
        },
        .scheduler = try Scheduler.init(1, &workspace.verified),
        .staged = true,
    };
    _ = try shared.scheduler.claim(0, &.{0x80}, 0);
    shared.policy_interrupt.store(true, .release);
    try std.testing.expect(!try shared.commit_required(0, 0));
    try std.testing.expect(shared.scheduler.leases[0] == null);
    shared.policy_interrupt.store(false, .release);
    try std.testing.expectEqual(@as(?u32, 0), try shared.scheduler.claim(0, &.{0x80}, 0));
    try std.testing.expect(try shared.commit_required(0, 0));
    try std.testing.expectError(error.InvalidPieceIndex, shared.commit_required(0, 1));
    try std.testing.expect(!webseed.adapter.source_failure(error.NoSpaceLeft));
    try std.testing.expect(!webseed.adapter.source_failure(error.Canceled));
    try std.testing.expect(webseed.adapter.source_failure(error.RedirectRejected));
}

const test_piece_bytes_len = 3;
const test_pieces_max = 4;

const TestSwarm = struct {
    workspace: *Workspace,
    nodes: [32]bencode.Node = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,
    info: [256]u8 = undefined,
    shared: Shared = undefined,
    output: [4096]u8 = undefined,
    writer: Io.Writer = undefined,
    sent_offset: usize = 0,
    temporary: ?std.testing.TmpDir = null,
    file: ?Io.File = null,
    progress: progress_module.Progress = .{},

    fn init(self: *TestSwarm, pieces: []const []const u8, peers: []const Io.net.IpAddress) !void {
        return self.init_sized(pieces, peers, test_piece_bytes_len);
    }

    fn init_sized(
        self: *TestSwarm,
        pieces: []const []const u8,
        peers: []const Io.net.IpAddress,
        piece_bytes_len: usize,
    ) !void {
        std.debug.assert(pieces.len <= test_pieces_max);
        self.workspace = try std.testing.allocator.create(Workspace);
        self.workspace.picker.reset();
        @memset(&self.workspace.verified, 0);
        @memset(&self.workspace.share_allowed, 0);
        in_place.assign_defaults(@TypeOf(self.workspace.smart_ban), &self.workspace.smart_ban);
        self.workspace.trackers.reset();
        var hashes: [test_pieces_max * 20]u8 = undefined;
        for (pieces, 0..) |piece, index| {
            std.crypto.hash.Sha1.hash(piece, hashes[index * 20 ..][0..20], .{});
        }
        const info = try std.fmt.bufPrint(
            &self.info,
            "d6:lengthi{d}e4:name1:x12:piece lengthi{d}e6:pieces{d}:{s}e",
            .{
                pieces.len * piece_bytes_len,
                piece_bytes_len,
                pieces.len * 20,
                hashes[0 .. pieces.len * 20],
            },
        );
        const torrent = try torrent_module.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
        self.shared = .{
            .io = testing_io,
            .torrent = torrent,
            .workspace = self.workspace,
            .options = .{
                .storage = .{ .single = .stdin() },
                .peers = peers,
                .peer_id = @splat(0),
                .deadline_ms = now_ms(testing_io) + 5000,
                .peer_timeout_ms = 1000,
            },
            .scheduler = try Scheduler.init(
                @intCast(pieces.len),
                &self.workspace.verified,
            ),
        };
        self.workspace.upload.reset();
        try self.workspace.availability.reset(@intCast(pieces.len));
        self.workspace.candidates = try candidates.Pool.init(peers, 0);
        self.writer = .fixed(&self.output);
        try self.workspace.picker.init_in_place(.{
            .piece_count = @intCast(pieces.len),
            .piece_length_bytes = @intCast(piece_bytes_len),
            .last_piece_length_bytes = @intCast(piece_bytes_len),
        });
        try self.shared.configure();
        self.shared.prepare_pieces();
    }

    fn with_storage(self: *TestSwarm) !void {
        self.temporary = std.testing.tmpDir(.{});
        const file = try self.temporary.?.dir.createFile(testing_io, "data", .{ .read = true });
        self.file = file;
        self.shared.options.storage = .{ .single = file };
        self.progress.metadata(self.shared.torrent.length_bytes, self.shared.torrent.piece_count());
        self.shared.options.progress = &self.progress;
    }

    fn deinit(self: *TestSwarm) void {
        if (self.file) |file| file.close(testing_io);
        if (self.temporary) |*temporary| temporary.cleanup();
        std.testing.allocator.destroy(self.workspace);
    }

    fn worker(self: *TestSwarm, index: u8, fast_enabled: bool) !Worker {
        const layout = try tcp.layout_for(self.shared.torrent);
        const peer = &self.workspace.peers[index];
        var result: Worker = .{
            .shared = &self.shared,
            .index = index,
            .workspace = peer,
            .channel = .{ .writer = &self.writer, .frame = &peer.outgoing, .layout = layout },
            .peer = try peer_module.Peer.init(layout, &peer.available, &peer.pending),
            .receiver = try wire.Receiver.init(&peer.frame, layout),
            .deadline_ms = self.shared.options.deadline_ms,
        };
        @memset(&peer.masks, 0);
        const reserved = local_reserved(false);
        var remote = reserved;
        if (!fast_enabled) remote[7] = 0;
        try result.peer.negotiate_fast(.{ .local = reserved, .remote = remote });
        result.receiver.fast_enabled = result.peer.fast_enabled;
        result.peer.extensions_enabled = true;
        return result;
    }

    fn sent(self: *TestSwarm, output: []wire.Message) ![]wire.Message {
        const bytes = self.writer.buffered();
        const layout = try tcp.layout_for(self.shared.torrent);
        var count: usize = 0;
        while (self.sent_offset < bytes.len) : (count += 1) {
            if (count == output.len) return error.TestUnexpectedResult;
            const decoded = try wire.decode_with_options(bytes[self.sent_offset..], layout, .{
                .fast_enabled = true,
            });
            output[count] = decoded.message;
            self.sent_offset += decoded.consumed_bytes;
        }
        return output[0..count];
    }
};

const test_pieces = [_][]const u8{ "abc", "def", "ghi", "jkl" };

test "swarm fast: have_all and allowed_fast let a choked worker request only allowed pieces" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, true);
    var messages: [8]wire.Message = undefined;
    try std.testing.expect(!try worker.handle(.have_all));
    try std.testing.expect(worker.peer.is_seed());
    try std.testing.expectEqual(@as(u16, 1), fixture.workspace.availability.rarity()[3]);
    const first = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), first.len);
    try std.testing.expect(first[0] == .interested);
    try worker.prepare_request();
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    _ = try worker.handle(.{ .allowed_fast = 2 });
    try worker.prepare_request();
    const requests = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), requests.len);
    try std.testing.expectEqual(@as(u32, 2), requests[0].request.piece_index);
    try std.testing.expectEqual(@as(?u32, 2), fixture.shared.scheduler.leases[0]);
}

test "swarm fast: reject_request reopens the block and suggest_piece steers the next claim" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, true);
    var messages: [8]wire.Message = undefined;
    _ = try worker.handle(.have_all);
    _ = try worker.handle(.{ .allowed_fast = 1 });
    try worker.prepare_request();
    const request = (try fixture.sent(&messages))[1].request;
    try std.testing.expectEqual(@as(u32, 1), request.piece_index);
    _ = try worker.handle(.{ .reject_request = request });
    const block = block_of(request);
    const state = fixture.workspace.picker.block_state(block);
    try std.testing.expectEqual(block_picker.BlockState.none, state);
    try std.testing.expectEqual(@as(?u32, 1), worker.rejected_piece);
    try worker.prepare_request();
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    _ = try worker.handle(.{ .suggest_piece = 3 });
    _ = try worker.handle(.unchoke);
    try std.testing.expect(worker.rejected_piece == null);
    try worker.prepare_request();
    const suggested = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 4), suggested.len);
    try std.testing.expectEqual(@as(u32, 3), suggested[0].request.piece_index);
    try std.testing.expectEqual(@as(usize, 1), count_piece_requests(suggested, 1));
    const unknown: wire.Request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 2 };
    try std.testing.expectError(
        error.UnexpectedReject,
        worker.handle(.{ .reject_request = unknown }),
    );
}

fn count_piece_requests(messages: []const wire.Message, piece_index: u32) usize {
    var count: usize = 0;
    for (messages) |message| {
        if (message != .request) continue;
        count += @intFromBool(message.request.piece_index == piece_index);
    }
    return count;
}

test "swarm fast: uploads while choking or for missing pieces are rejected explicitly" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, true);
    var messages: [8]wire.Message = undefined;
    _ = try worker.handle(.have_none);
    const request: wire.Request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    _ = try worker.handle(.{ .request = request });
    const choked = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), choked.len);
    try std.testing.expectEqualDeep(request, choked[0].reject_request);
    _ = try worker.handle(.interested);
    _ = try worker.handle(.{ .request = request });
    const missing = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 2), missing.len);
    try std.testing.expect(missing[0] == .unchoke);
    try std.testing.expectEqualDeep(request, missing[1].reject_request);
    _ = try worker.handle(.{ .request = request });
    _ = try worker.handle(.not_interested);
    const rejected = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 2), rejected.len);
    try std.testing.expect(rejected[0] == .reject_request and rejected[1] == .choke);
    for (worker.peer.upload_pending) |slot| try std.testing.expect(slot == null);
}

test "swarm fast: availability opens with have_none or have_all and plain bitfield otherwise" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var messages: [8]wire.Message = undefined;
    var fast_worker = try fixture.worker(0, true);
    try fast_worker.send_availability(&.{0x00});
    try fast_worker.send_availability(&.{0xf0});
    try fast_worker.send_availability(&.{0x80});
    var plain_worker = try fixture.worker(1, false);
    try plain_worker.send_availability(&.{0x00});
    try plain_worker.send_availability(&.{0x80});
    const sent = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 4), sent.len);
    try std.testing.expect(sent[0] == .have_none);
    try std.testing.expect(sent[1] == .have_all);
    try std.testing.expectEqualSlices(u8, &.{0x80}, sent[2].bitfield);
    try std.testing.expectEqualSlices(u8, &.{0x80}, sent[3].bitfield);
    const reserved = local_reserved(false);
    try std.testing.expectEqual(@as(u8, 0x04), reserved[7]);
    try std.testing.expectEqual(@as(u8, 0x10), reserved[5]);
    try std.testing.expectEqual(@as(u8, 0), local_reserved(true)[5]);
    try std.testing.expect(!plain_worker.peer.fast_enabled);
}

test "swarm BEP 21: interest follows needed pieces and records remote upload_only" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, false);
    var messages: [8]wire.Message = undefined;
    _ = try worker.handle(.{ .extended = .{ .id = 0, .payload = "d11:upload_onlyi1ee" } });
    try std.testing.expect(worker.peer.remote_upload_only);
    _ = try worker.handle(.{ .bitfield = &.{0x00} });
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    try std.testing.expect(!worker.peer.local_interested);
    _ = try worker.handle(.{ .have = 1 });
    const interested = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), interested.len);
    try std.testing.expect(interested[0] == .interested);
    fixture.workspace.verified[0] = 0x40;
    try worker.refresh_interest();
    const lost = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), lost.len);
    try std.testing.expect(lost[0] == .not_interested);
    _ = try worker.handle(.{ .have = 1 });
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
}

test "swarm upload mode: requests stop, interest drops and returns when toggled off" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var upload_mode: std.atomic.Value(bool) = .init(false);
    fixture.shared.options.upload_mode = &upload_mode;
    var worker = try fixture.worker(0, false);
    var messages: [8]wire.Message = undefined;
    _ = try worker.handle(.{ .bitfield = &.{0xf0} });
    try std.testing.expect((try fixture.sent(&messages))[0] == .interested);
    upload_mode.store(true, .release);
    try worker.sync_upload_mode();
    const dropped = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), dropped.len);
    try std.testing.expect(dropped[0] == .not_interested);
    var output: [4]block_picker.Block = undefined;
    const idle = try fixture.shared.pick(0, .{ .offered = &.{0xf0}, .output = &output });
    try std.testing.expectEqual(@as(usize, 0), idle.blocks.len);
    try std.testing.expect(idle.busy);
    _ = try worker.handle(.{ .have = 1 });
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    var hello: [256]u8 = undefined;
    const encoded = try worker.extension_hello(&hello);
    try std.testing.expect(std.mem.indexOf(u8, encoded, "11:upload_onlyi1e") != null);
    upload_mode.store(false, .release);
    try worker.sync_upload_mode();
    try std.testing.expect((try fixture.sent(&messages))[0] == .interested);
    try std.testing.expectEqual(@as(usize, 2), (try fixture.shared.pick(0, .{
        .offered = &.{0xf0},
        .output = output[0..2],
    })).blocks.len);
}

test "swarm connections per IP: a second peer from one IP is refused unless allowed" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    const shared = &fixture.shared;
    const host: [4]u8 = .{ 198, 51, 100, 4 };
    shared.connected_addresses[1] = .{ .ip4 = .{ .bytes = host, .port = 6881 } };
    const identity: Identity = .{
        .peer_id = @splat(5),
        .address = .{ .ip4 = .{ .bytes = host, .port = 6882 } },
    };
    try std.testing.expectEqual(Identified.keep, shared.identified(0, identity));
    shared.remote_ids[0] = null;
    shared.options.allow_multiple_connections_per_ip = false;
    try std.testing.expectEqual(Identified.drop, shared.identified(0, identity));
    const other: Identity = .{
        .peer_id = @splat(6),
        .address = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 5 }, .port = 6881 } },
    };
    try std.testing.expectEqual(Identified.keep, shared.identified(0, other));
    shared.evict[1].store(true, .release);
    shared.remote_ids[0] = null;
    try std.testing.expectEqual(Identified.keep, shared.identified(0, identity));
}

test "swarm PEX: two connections to one listening peer publish one contact" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    const shared = &fixture.shared;
    const recipient: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 8 }, .port = 1 } };
    const twice: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 9 }, .port = 2 } };
    for ([_]Io.net.IpAddress{ recipient, twice, twice }, 0..) |address, worker| {
        shared.published.entries[worker] = .{ .address = address };
        shared.published_ready[worker] = true;
        shared.published_listening[worker] = true;
    }
    const view = try shared.publication(0);
    var count: usize = 0;
    for (view.entries) |entry| count += @intFromBool(entry != null);
    try std.testing.expectEqual(@as(usize, 1), count);
}

test "swarm connections per IP: loopback peers are distinct local clients" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    const shared = &fixture.shared;
    shared.options.allow_multiple_connections_per_ip = false;
    const remote: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 198, 51, 100, 7 }, .port = 6881 } };
    shared.connected_addresses[1] = .{ .ip4 = .loopback(6881) };
    shared.connected_addresses[2] = remote;
    const local: Identity = .{ .peer_id = @splat(5), .address = .{ .ip4 = .loopback(6882) } };
    try std.testing.expectEqual(Identified.keep, shared.identified(0, local));
    shared.remote_ids[0] = null;
    var public_peer = remote;
    public_peer.setPort(6882);
    const public: Identity = .{ .peer_id = @splat(6), .address = public_peer };
    try std.testing.expectEqual(Identified.drop, shared.identified(0, public));
}

test "swarm BEP 28: the local tracker opt-in is per transfer and guards every merge" {
    const io = testing_io;
    const book = try std.testing.allocator.create(TrackerExchange);
    defer std.testing.allocator.destroy(book);
    @memset(std.mem.asBytes(book), 0xff);
    book.local_hosts.store(.allowed, .release);
    book.reset();
    const local = [_][]const u8{"http://127.0.0.1:6969/announce"};
    try std.testing.expectEqual(@as(u32, 1), (try book.merge(io, &local)).rejected);
    book.allow_local_hosts(true);
    try std.testing.expectEqual(@as(u32, 1), (try book.merge(io, &local)).added);
    const copy = try std.testing.allocator.create(tracker_exchange.List);
    defer std.testing.allocator.destroy(copy);
    try book.snapshot(io, copy);
    try std.testing.expect(copy.local_hosts_allowed);
    book.reset();
    try std.testing.expectEqual(@as(u32, 1), (try book.merge(io, &local)).rejected);
    book.allow_local_hosts(true);
    book.allow_local_hosts(false);
    try std.testing.expectEqual(@as(u32, 1), (try book.merge(io, &.{
        "http://127.0.0.2:6969/announce",
    })).rejected);
    book.* = .{ .list = .{ .local_hosts_allowed = true } };
    try std.testing.expectEqual(@as(u32, 1), (try book.merge(io, &local)).added);
}

test "swarm BEP 28: lt_tex merges received trackers and shares contacted ones" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, false);
    var messages: [8]wire.Message = undefined;
    try worker.publish_tex();
    _ = try worker.handle(.{ .extended = .{ .id = 0, .payload = "d1:md6:lt_texi9eee" } });
    try std.testing.expectEqual(@as(u8, 9), worker.remote_extensions.tex_id);
    _ = try worker.handle(.{ .extended = .{
        .id = local_tex_id,
        .payload = "d5:addedl22:udp://t.example.com:69ee",
    } });
    const book = fixture.workspace.exchanged_trackers();
    try std.testing.expectEqual(@as(u32, 1), book.list.len);
    try std.testing.expectEqual(tracker_exchange.Source.exchanged, book.list.sources[0]);
    try worker.publish_tex();
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    try book.record_contacted(testing_io, "http://a.example/announce");
    try worker.publish_tex();
    const shared_trackers = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), shared_trackers.len);
    try std.testing.expectEqual(@as(u8, 9), shared_trackers[0].extended.id);
    try std.testing.expectEqualStrings(
        "d5:addedl25:http://a.example/announceee",
        shared_trackers[0].extended.payload,
    );
    try book.record_contacted(testing_io, "udp://t.example.com:69");
    try worker.publish_tex();
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    try std.testing.expectError(error.TrackerExchangeInvalidMessage, worker.handle(.{
        .extended = .{ .id = local_tex_id, .payload = "d5:addedi1ee" },
    }));
    var copy: tracker_exchange.List = .{};
    try book.snapshot(testing_io, &copy);
    try std.testing.expectEqual(@as(u32, 2), copy.len);
}

test "swarm BEP 9: a downloading worker serves verified metadata to an incoming peer" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, false);
    const source = try fixture.shared.torrent.info_bytes();
    worker.metadata_requests_remaining = metadata_service.requests_budget(source.len);
    var hello_bytes: [256]u8 = undefined;
    var advertised: extension.State = .{};
    try advertised.apply(try worker.extension_hello(&hello_bytes), &fixture.nodes);
    try std.testing.expectEqual(@as(u8, local_metadata_id), advertised.metadata_id);
    try std.testing.expectEqual(@as(?u32, @intCast(source.len)), advertised.metadata_size);
    const request = wire.Message{ .extended = .{
        .id = local_metadata_id,
        .payload = "d8:msg_typei0e5:piecei0ee",
    } };
    try std.testing.expectError(error.MetadataNotNegotiated, worker.handle(request));
    _ = try worker.handle(.{ .extended = .{ .id = 0, .payload = "d1:md11:ut_metadatai7eee" } });
    var messages: [8]wire.Message = undefined;
    for (0..metadata_service.responses_factor) |_| {
        _ = try worker.handle(request);
        const sent = try fixture.sent(&messages);
        try std.testing.expectEqual(@as(usize, 1), sent.len);
        try std.testing.expectEqual(@as(u8, 7), sent[0].extended.id);
        const decoded = try metadata_message.decode(sent[0].extended.payload, &fixture.nodes);
        try std.testing.expectEqualSlices(u8, source, decoded.data.block);
    }
    _ = try worker.handle(request);
    const exhausted = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), exhausted.len);
    try std.testing.expect(
        (try metadata_message.decode(exhausted[0].extended.payload, &fixture.nodes)) == .reject,
    );
    fixture.shared.torrent.private_torrent = true;
    try advertised.apply(try worker.extension_hello(&hello_bytes), &fixture.nodes);
    try std.testing.expectEqual(@as(u8, 0), advertised.metadata_id);
}

test "swarm BEP 54: an advertised piece that is no longer verified sends lt_donthave" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, false);
    var messages: [8]wire.Message = undefined;
    fixture.workspace.verified[0] = 0x40;
    @memset(worker.mask(.advertised), 0);
    try worker.advertise_verified();
    _ = try worker.handle(.{ .extended = .{ .id = 0, .payload = "d1:md11:lt_donthavei7eee" } });
    fixture.workspace.verified[0] = 0x00;
    try worker.advertise_verified();
    try std.testing.expectEqual(@as(u8, 0), worker.mask(.advertised)[0]);
    const sent = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 2), sent.len);
    try std.testing.expectEqual(@as(u32, 1), sent[0].have);
    try std.testing.expectEqual(@as(u8, 7), sent[1].extended.id);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 1 }, sent[1].extended.payload);
}

test "swarm smart ban: corrupt sole contributor and mismatched block owners are banned" {
    const peers = [_]Io.net.IpAddress{
        try Io.net.IpAddress.parseLiteral("10.0.0.1:6881"),
        try Io.net.IpAddress.parseLiteral("10.0.0.2:6881"),
    };
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &peers);
    defer fixture.deinit();
    const filter = try std.testing.allocator.create(ip_filter_module.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    fixture.shared.options.peer_filter = filter;
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    fixture.shared.options.bans = &bans;
    _ = try fixture.shared.take_candidate(0);
    var worker = try fixture.worker(0, false);
    _ = try worker.handle(.{ .bitfield = &.{0xf0} });
    _ = try worker.handle(.unchoke);
    try worker.prepare_request();
    var messages: [8]wire.Message = undefined;
    const sent = try fixture.sent(&messages);
    const index = sent[sent.len - 1].request.piece_index;
    try std.testing.expectError(error.HashMismatch, worker.handle(.{ .piece = .{
        .piece_index = index,
        .begin_bytes = 0,
        .block = "zzz",
    } }));
    const records = &fixture.workspace.candidates.records;
    try std.testing.expectEqual(candidates.Status.banned, records[0].status);
    try std.testing.expect(bans.banned(peers[0]) and !bans.banned(peers[1]));
    var bad: [smart_ban.block_bytes_len + 3]u8 = @splat('a');
    var good = bad;
    bad[smart_ban.block_bytes_len] = 'b';
    const pool = &fixture.workspace.candidates;
    const contributors = [_]?smart_ban.PeerKey{ pool.peer_key(0), pool.peer_key(1) };
    _ = try fixture.workspace.smart_ban.hash_failed(9, .contiguous(&bad), &contributors);
    try fixture.shared.hash_passed(9, .contiguous(&good));
    try std.testing.expectEqual(candidates.Status.banned, records[1].status);
    try std.testing.expect(bans.banned(peers[1]));
    try expect_filter_untouched(filter, &peers);
}

test "swarm smart ban: a sole contributor ban stays inside its torrent" {
    const peers = [_]Io.net.IpAddress{
        try Io.net.IpAddress.parseLiteral("10.0.0.1:6881"),
        try Io.net.IpAddress.parseLiteral("10.0.0.2:6881"),
    };
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &peers);
    defer fixture.deinit();
    const filter = try std.testing.allocator.create(ip_filter_module.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    fixture.shared.options.peer_filter = filter;
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    fixture.shared.options.bans = &bans;
    const shared = &fixture.shared;
    const corrupt = (try shared.take_candidate(0)).?.index;
    try std.testing.expect(try shared.claim_piece(1));
    const slot: u8 = @intCast(fixture.workspace.picker.slot_index(1).?);
    shared.record_contributor(slot, 0, corrupt);
    shared.record_contributor(slot, 1, corrupt);
    try std.testing.expectError(error.HashMismatch, shared.piece_failed(0, slot, 1, null));
    try std.testing.expect(shared.mismatched[0].load(.acquire));
    try shared.finish_candidate(0, null);
    try std.testing.expect(!shared.mismatched[0].load(.acquire));
    try std.testing.expect(!shared.evict[0].load(.acquire));
    try std.testing.expect(bans.banned(peers[0]) and !bans.banned(peers[1]));
    try expect_filter_untouched(filter, &peers);
    const same_ip = try Io.net.IpAddress.parseLiteral("10.0.0.1:7000");
    const pool = &fixture.workspace.candidates;
    pool.bans = &bans;
    try std.testing.expectError(error.IpAddressBanned, pool.admit_incoming(same_ip));
    var other_records: resume_controls.BanRecords = .{};
    var other_bans: resume_controls.Bans = .{ .records = &other_records };
    var other_pool: candidates.Pool = .{ .bans = &other_bans };
    _ = try other_pool.admit_incoming(same_ip);
    try std.testing.expect(!other_pool.refused(peers[0]));
    try std.testing.expectEqual(candidates.Status.queued, other_pool.records[
        try other_pool.admit_direct(peers[0])
    ].status);
}

fn expect_filter_untouched(
    filter: *ip_filter_module.Controller,
    peers: []const Io.net.IpAddress,
) !void {
    for (peers) |peer| try std.testing.expect(filter.allows(testing_io, peer));
    try std.testing.expectEqual(@as(u64, 0), filter.snapshot(testing_io).revision);
}

test "swarm BEP 40: yourip enables candidate priority and evicts a lower-priority peer" {
    const local = try Io.net.IpAddress.parseLiteral("123.213.32.10:0");
    const near = try Io.net.IpAddress.parseLiteral("123.213.32.234:2");
    const far = try Io.net.IpAddress.parseLiteral("98.76.54.32:1");
    const high = if (try @import("../peer/peer_priority.zig").priority(local, near) >
        try @import("../peer/peer_priority.zig").priority(local, far)) near else far;
    const low = if (high.eql(&near)) far else near;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{ low, high });
    defer fixture.deinit();
    var worker = try fixture.worker(0, false);
    _ = try worker.handle(.{ .extended = .{ .id = 0, .payload = "d6:youripi0ee" } });
    try std.testing.expect(fixture.workspace.candidates.priority_local == null);
    _ = try worker.handle(.{ .extended = .{
        .id = 0,
        .payload = "d6:yourip4:\x7b\xd5\x20\x0ae",
    } });
    try std.testing.expect(fixture.workspace.candidates.priority_local.?.eql(&local));
    const entry = (try fixture.shared.take_candidate(1)).?;
    try std.testing.expect(entry.address.eql(&high));
    fixture.workspace.candidates.records[entry.index].status = .queued;
    fixture.shared.assigned[1] = null;
    try fixture.shared.connected(1, low, .tcp);
    try fixture.shared.consider_eviction();
    try std.testing.expect(fixture.shared.evict[1].load(.acquire));
    try std.testing.expect(!fixture.shared.evict[0].load(.acquire));
    fixture.shared.evict[1].store(false, .release);
    try fixture.shared.connected(1, high, .tcp);
    fixture.workspace.candidates.records[entry.index].status = .done;
    try fixture.shared.consider_eviction();
    try std.testing.expect(!fixture.shared.evict[1].load(.acquire));
}

const FastSeedPeer = struct {
    server: *Io.net.Server,
    info_hash: [20]u8,
    saw_fast: bool = false,
    saw_tex: bool = false,
    saw_have_none: bool = false,

    fn run(self: *FastSeedPeer, io: Io) !void {
        const socket = try self.server.accept(io);
        defer socket.close(io);
        var frame: [512]u8 = undefined;
        var channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = socket, .timeout = .{ .duration = .{
                .clock = .awake,
                .raw = .fromSeconds(3),
            } } },
            .frame = &frame,
            .layout = .{ .piece_count = 1, .piece_length_bytes = 3, .last_piece_length_bytes = 3 },
        };
        const remote = try channel.exchange_handshake_features(.{
            .reserved = local_reserved(false),
            .info_hash = self.info_hash,
            .peer_id = @splat(9),
        });
        self.saw_fast = remote.reserved[7] & 0x04 != 0;
        channel.fast_enabled = true;
        const hello = try channel.receive();
        if (hello != .extended) return error.TestUnexpectedResult;
        self.saw_tex = std.mem.indexOf(u8, hello.extended.payload, "6:lt_tex") != null;
        self.saw_have_none = (try channel.receive()) == .have_none;
        try channel.send(.have_all);
        if ((try channel.receive()) != .interested) return error.TestUnexpectedResult;
        try channel.send(.unchoke);
        const request = try channel.receive();
        if (request != .request) return error.TestUnexpectedResult;
        try channel.send(.{ .piece = .{ .piece_index = 0, .begin_bytes = 0, .block = "abc" } });
        while (true) _ = channel.receive() catch return;
    }
};

test "swarm fast loopback: negotiates Fast, opens with have_none and downloads from have_all" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&.{"abc"}, &.{});
    defer fixture.deinit();
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var remote: FastSeedPeer = .{
        .server = &server,
        .info_hash = fixture.shared.torrent.info_hash,
    };
    var task = try io.concurrent(FastSeedPeer.run, .{ &remote, io });
    defer _ = task.cancel(io) catch {};
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "zzz");
    try transfer(io, fixture.shared.torrent, .{
        .storage = .{ .single = file },
        .peers = &.{server.socket.address},
        .peer_id = @splat(1),
        .deadline_ms = now_ms(io) + 5000,
        .peer_timeout_ms = 3000,
    }, fixture.workspace);
    try task.await(io);
    try std.testing.expect(remote.saw_fast);
    try std.testing.expect(remote.saw_tex);
    try std.testing.expect(remote.saw_have_none);
    var actual: [3]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(io, &actual, 0));
    try std.testing.expectEqualStrings("abc", &actual);
}

test "swarm HAVE: pieces the peer already has are suppressed until it withdraws them" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    fixture.shared.options.send_redundant_have = false;
    var worker = try fixture.worker(0, false);
    var messages: [8]wire.Message = undefined;
    _ = try worker.handle(.{ .extended = .{ .id = 0, .payload = "d1:md11:lt_donthavei7eee" } });
    _ = try worker.handle(.{ .bitfield = &.{0x60} });
    _ = try fixture.sent(&messages);
    @memset(worker.mask(.advertised), 0);
    fixture.workspace.verified[0] = 0xe0;
    try worker.advertise_verified();
    const first = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), first.len);
    try std.testing.expectEqual(@as(u32, 0), first[0].have);
    try std.testing.expectEqual(@as(u8, 0xe0), worker.mask(.advertised)[0]);
    const withdrawal: wire.Message = .{ .extended = .{
        .id = local_dont_have_id,
        .payload = "\x00\x00\x00\x01",
    } };
    _ = try worker.handle(withdrawal);
    const interest = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), interest.len);
    try std.testing.expect(interest[0] == .not_interested);
    try worker.advertise_verified();
    const revealed = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), revealed.len);
    try std.testing.expectEqual(@as(u32, 1), revealed[0].have);
    fixture.workspace.verified[0] = 0x00;
    try worker.advertise_verified();
    const lost = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 2), lost.len);
    for (lost) |message| try std.testing.expectEqual(@as(u8, 7), message.extended.id);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, lost[0].extended.payload);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 1 }, lost[1].extended.payload);
    try std.testing.expectEqual(@as(u8, 0), worker.mask(.advertised)[0]);
}

test "swarm HAVE: redundant announcements are sent by default" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, false);
    var messages: [8]wire.Message = undefined;
    _ = try worker.handle(.{ .bitfield = &.{0x40} });
    _ = try fixture.sent(&messages);
    @memset(worker.mask(.advertised), 0);
    fixture.workspace.verified[0] = 0x40;
    try worker.advertise_verified();
    const sent = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), sent.len);
    try std.testing.expectEqual(@as(u32, 1), sent[0].have);
}

test "swarm request queue: depth starts at its initial value then follows the measured rate" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, false);
    const current_ms = now_ms(testing_io);
    try worker.resize_queue(current_ms);
    const initial: usize = request_window.queue_depth_initial;
    try std.testing.expectEqual(initial, worker.peer.pending.len);
    fixture.shared.options.max_out_request_queue = 12;
    const start_ms: u64 = @intCast(current_ms - 1500);
    worker.download_meter = .{};
    try worker.download_meter.record(start_ms, 1 << 30);
    try worker.resize_queue(current_ms);
    try std.testing.expectEqual(@as(usize, 12), worker.peer.pending.len);
    fixture.shared.options.max_out_request_queue = request_window.queue_depth_max;
    worker.download_meter = .{};
    try worker.download_meter.record(start_ms, 1);
    try worker.resize_queue(current_ms);
    const depth_min: usize = request_window.queue_depth_min;
    try std.testing.expectEqual(depth_min, worker.peer.pending.len);
}

test "swarm request queue: a fast peer goes deep, shares on contention, yields on choke" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    const demand = &fixture.shared.queue_demand;
    fixture.shared.options.max_out_request_queue = request_window.queue_depth_max;
    demand.capacity_blocks = request_window.queue_depth_max;
    var worker = try fixture.worker(0, false);
    const current_ms = now_ms(testing_io);
    try worker.download_meter.record(@intCast(current_ms - 1500), 1 << 30);
    try worker.resize_queue(current_ms);
    const unannounced: usize = request_window.queue_depth_unannounced_max;
    try std.testing.expectEqual(unannounced, worker.peer.pending.len);
    worker.remote_extensions.request_queue_max = std.math.maxInt(u16);
    try worker.resize_queue(current_ms);
    const full: usize = request_window.queue_depth_max;
    try std.testing.expectEqual(full, worker.peer.pending.len);
    var other_blocks: u32 = 0;
    demand.publish(&other_blocks, request_window.queue_depth_max);
    try worker.resize_queue(current_ms);
    try std.testing.expectEqual(full / 2, worker.peer.pending.len);
    _ = try worker.handle(.choke);
    try std.testing.expectEqual(other_blocks, demand.wanted_blocks.load(.monotonic));
    demand.publish(&other_blocks, 0);
    try std.testing.expectEqual(@as(u32, 0), demand.wanted_blocks.load(.monotonic));
}

test "swarm verification: an idle peer reads its socket between two helping turns" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var worker = try fixture.worker(0, false);
    try std.testing.expect(!worker.assist_verifying());
    fixture.shared.verifying.running = 1;
    for (0..2) |_| {
        worker.poll_wait_ms = poll_ms;
        try std.testing.expect(worker.assist_verifying());
        try std.testing.expect(!worker.assist_verifying());
        try std.testing.expectEqual(@as(u32, assisted_poll_ms), worker.poll_wait_ms);
    }
    fixture.shared.verifying.running = 0;
    worker.poll_wait_ms = poll_ms;
    try std.testing.expect(!worker.assist_verifying());
    try std.testing.expectEqual(@as(u32, poll_ms), worker.poll_wait_ms);
}

test "swarm request queue: a deadline takes back queued requests and asks for its piece" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    fixture.shared.options.max_out_request_queue = 2;
    var worker = try fixture.worker(0, true);
    var messages: [16]wire.Message = undefined;
    _ = try worker.handle(.have_all);
    _ = try worker.handle(.unchoke);
    try worker.prepare_request();
    try std.testing.expectEqual(@as(u32, 2), worker.peer.pending_live);
    try std.testing.expectEqual(.bulk, fixture.shared.queue_mode(now_ms(testing_io)));
    _ = try fixture.sent(&messages);
    const late = for (0..test_pieces.len) |index| {
        if (!queued_piece(&worker, @intCast(index))) break @as(u32, @intCast(index));
    } else return error.TestUnexpectedResult;
    fixture.shared.options.piece_deadlines = &.{.{ .piece_index = late, .deadline_ms = 0 }};
    _ = fixture.shared.stream_revision.fetchAdd(1, .release);
    try worker.prepare_request();
    const sent = try fixture.sent(&messages);
    try std.testing.expect(sent.len >= 3);
    try std.testing.expect(sent[0] == .cancel and sent[1] == .cancel);
    try std.testing.expectEqual(late, sent[2].request.piece_index);
    try std.testing.expectEqual(.streaming, fixture.shared.queue_mode(now_ms(testing_io)));
    _ = try worker.handle(.{ .reject_request = sent[0].cancel });
    try std.testing.expect(worker.rejected_piece == null);
}

fn queued_piece(worker: *const Worker, index: u32) bool {
    for (worker.peer.pending) |slot| {
        const entry = slot orelse continue;
        if (entry.request.piece_index == index) return true;
    }
    return false;
}

test "swarm request queue: a slow steady peer keeps the requests queued behind its blocks" {
    var source = try SharedPieces.init();
    defer source.deinit();
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init_sized(&source.pieces, &.{}, shared_piece_bytes_len);
    defer fixture.deinit();
    try fixture.with_storage();
    fixture.shared.options.max_out_request_queue = 4;
    var worker = try fixture.worker(0, false);
    _ = try worker.handle(.{ .bitfield = &.{0x80} });
    _ = try worker.handle(.unchoke);
    try worker.prepare_request();
    try std.testing.expectEqual(@as(u32, 4), worker.peer.pending_live);
    const first = worker.peer.pending[0].?.request;
    const sent_ms = worker.peer.clock_ms;
    const wait_ms = worker.request_timeout_ms();
    for (worker.peer.pending) |*slot| slot.*.?.deadline_ms = sent_ms + 1;
    const block = first.begin_bytes / wire.block_bytes_max;
    _ = try worker.handle(.{ .piece = shared_block(source.pieces[0], block) });
    try std.testing.expectEqual(@as(u32, 3), worker.peer.pending_live);
    for (worker.peer.pending) |slot| {
        const entry = slot orelse continue;
        try std.testing.expect(entry.deadline_ms >= sent_ms + wait_ms);
    }
}

test "swarm request queue: a canceled block that still arrives keeps the queue alive once" {
    var source = try SharedPieces.init();
    defer source.deinit();
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init_sized(&source.pieces, &.{}, shared_piece_bytes_len);
    defer fixture.deinit();
    try fixture.with_storage();
    fixture.shared.options.max_out_request_queue = 4;
    var worker = try fixture.worker(0, false);
    _ = try worker.handle(.{ .bitfield = &.{0x80} });
    _ = try worker.handle(.unchoke);
    try worker.prepare_request();
    const first = worker.peer.pending[0].?.request;
    const sent_ms = worker.peer.clock_ms;
    const wait_ms = worker.request_timeout_ms();
    try std.testing.expect(worker.peer.cancel_request(first));
    const late: wire.Message = .{
        .piece = shared_block(source.pieces[0], first.begin_bytes / wire.block_bytes_max),
    };
    for ([_]bool{ true, false }) |alive| {
        for (worker.peer.pending[1..]) |*slot| slot.*.?.deadline_ms = sent_ms + 1;
        worker.peer.progress_scan_ms = 0;
        worker.deadline_ms = 0;
        _ = try worker.handle(late);
        try std.testing.expectEqual(alive, worker.deadline_ms != 0);
        for (worker.peer.pending[1..]) |slot|
            try std.testing.expectEqual(alive, slot.?.deadline_ms >= sent_ms + wait_ms);
    }
}

test "swarm choker: configured slot limits keep an interested peer choked" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    fixture.shared.choker = try choker_module.Choker.init(.{ .unchoke_slots_limit = 0 }, 1);
    var worker = try fixture.worker(0, false);
    var messages: [8]wire.Message = undefined;
    _ = try worker.handle(.{ .bitfield = &.{0x00} });
    _ = try worker.handle(.interested);
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    try std.testing.expect(worker.peer.local_choking);
    fixture.shared.choker = try choker_module.Choker.init(.{}, 1);
    try worker.update_choke();
    const unchoked = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), unchoked.len);
    try std.testing.expect(unchoked[0] == .unchoke);
    fixture.shared.release(0);
    try std.testing.expect(!fixture.shared.choker.connected(0));
}

test "swarm settings live: session changes reach the running choker and request queue" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var live: swarm_settings.Live = .{};
    fixture.shared.choker = try choker_module.Choker.init(.{ .unchoke_slots_limit = 0 }, 1);
    fixture.shared.options.settings_live = live.subscribe(.{
        .choking = true,
        .max_out_request_queue = true,
        .send_redundant_have = true,
    });
    var worker = try fixture.worker(0, false);
    var messages: [8]wire.Message = undefined;
    _ = try worker.handle(.{ .bitfield = &.{0x00} });
    _ = try worker.handle(.interested);
    try std.testing.expect(worker.peer.local_choking);
    const session: swarm_settings.Swarm = .{
        .max_out_request_queue = 12,
        .send_redundant_have = false,
    };
    live.publish(testing_io, session.live_values());
    try worker.update_choke();
    const unchoked = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), unchoked.len);
    try std.testing.expect(unchoked[0] == .unchoke);
    try std.testing.expectEqual(@as(u32, 12), fixture.shared.out_request_queue());
    try std.testing.expect(!fixture.shared.redundant_have());
    try std.testing.expectEqual(
        request_window.request_queue_time_ms_default,
        fixture.shared.request_queue_time_ms(),
    );
    fixture.shared.release(0);
}

test "swarm settings live: per-phase peer timeouts replace the single budget" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var live: swarm_settings.Live = .{};
    fixture.shared.options.settings_live = live.subscribe(.{ .timeouts = true });
    var worker = try fixture.worker(0, false);
    const budget_ms = fixture.shared.options.peer_timeout_ms;
    try std.testing.expectEqual(budget_ms, worker.silence_timeout_ms(true));
    try std.testing.expectEqual(@as(u32, 0), fixture.shared.timeout_ms("inactivity_ms"));
    live.publish(testing_io, .{ .timeouts = .{
        .handshake_ms = 900,
        .request_ms = 700,
        .piece_ms = 500,
        .peer_ms = 400,
        .inactivity_ms = 1,
    } });
    try fixture.shared.apply_live();
    try std.testing.expectEqual(@as(u32, 500), worker.silence_timeout_ms(true));
    try std.testing.expectEqual(@as(u32, 400), worker.silence_timeout_ms(false));
    try std.testing.expectEqual(@as(u32, 700), worker.request_timeout_ms());
    const handshake_finish = fixture.shared.handshake_finish_ms(0);
    try std.testing.expect(handshake_finish >= now_ms(testing_io) + 800);
    worker.payload_ms = now_ms(testing_io) - 5;
    try std.testing.expectError(error.Timeout, worker.check_inactivity());
    worker.peer.remote_interested = true;
    try worker.check_inactivity();
    fixture.shared.release(0);
}

test "swarm share mode: only rare profitable pieces are admitted as uploads repay them" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    const shared = &fixture.shared;
    shared.options.share_mode = .{ .ratio_target = 1 };
    _ = try shared.choke_decision(0, .{
        .interested = false,
        .uploaded_bytes = 0,
        .downloaded_bytes = 0,
        .remote_seed = true,
    });
    _ = try shared.choke_decision(1, .{
        .interested = true,
        .uploaded_bytes = 0,
        .downloaded_bytes = 0,
    });
    try fixture.workspace.availability.bitfield(0, &.{0xf0});
    var blocks: [8]block_picker.Block = undefined;
    const initial = try shared.pick(0, .{ .offered = &.{0xf0}, .output = &blocks });
    try std.testing.expectEqual(@as(usize, 1), initial.blocks.len);
    const first = initial.blocks[0].piece_index;
    var admitted: u32 = 0;
    for (fixture.workspace.share_allowed[0..1]) |byte| admitted += @popCount(byte);
    try std.testing.expectEqual(@as(u32, 1), admitted);
    const slot = fixture.workspace.picker.slot_index(first).?;
    _ = try shared.scheduler.commit(@intCast(slot), first);
    fixture.workspace.picker.drop(first);
    const idle = try shared.pick(0, .{ .offered = &.{0xf0}, .output = &blocks });
    try std.testing.expectEqual(@as(usize, 0), idle.blocks.len);
    _ = try shared.choke_decision(1, .{
        .interested = true,
        .uploaded_bytes = test_piece_bytes_len,
        .downloaded_bytes = 0,
    });
    const next = try shared.pick(0, .{ .offered = &.{0xf0}, .output = &blocks });
    try std.testing.expectEqual(@as(usize, 1), next.blocks.len);
    const second = next.blocks[0].piece_index;
    try std.testing.expect(second != first);
    const available = try shared.share_filter(0, &.{0xf0});
    try std.testing.expect(!try shared.start_suggested(available, (second + 1) % 4));
}

const shared_piece_blocks = 16;
const shared_piece_bytes_len = shared_piece_blocks * wire.block_bytes_max;

fn count_requests(messages: []const wire.Message, first_block: u32, end_block: u32) usize {
    var count: usize = 0;
    for (messages) |message| {
        if (message != .request) continue;
        const block = message.request.begin_bytes / wire.block_bytes_max;
        count += @intFromBool(block >= first_block and block < end_block);
    }
    return count;
}

fn shared_block(source: []const u8, block: u32) wire.Piece {
    return .{
        .piece_index = 0,
        .begin_bytes = block * wire.block_bytes_max,
        .block = source[block * wire.block_bytes_max ..][0..wire.block_bytes_max],
    };
}

const SharedPieces = struct {
    data: []u8,
    pieces: [4][]const u8 = undefined,

    fn init() !SharedPieces {
        const data = try std.testing.allocator.alloc(u8, shared_piece_bytes_len * 4);
        for (data, 0..) |*byte, index| byte.* = @truncate(index *% 31);
        var result: SharedPieces = .{ .data = data };
        for (&result.pieces, 0..) |*piece, index| {
            piece.* = data[index * shared_piece_bytes_len ..][0..shared_piece_bytes_len];
        }
        return result;
    }

    fn deinit(self: *SharedPieces) void {
        std.testing.allocator.free(self.data);
    }
};

fn request_owner_and_helper(
    fixture: *TestSwarm,
    owner: *Worker,
    helper: *Worker,
    messages: []wire.Message,
) !void {
    fixture.shared.options.max_out_request_queue = 8;
    try owner.prepare_request();
    const owned = try fixture.sent(messages);
    try std.testing.expectEqual(@as(usize, 8), count_requests(owned, 0, 8));
    try std.testing.expectEqual(@as(usize, 8), count_piece_requests(owned, 0));
    if (!helper.peer.received_message) {
        _ = try helper.handle(.{ .bitfield = &.{0x80} });
        _ = try helper.handle(.unchoke);
        _ = try fixture.sent(messages);
    }
    try helper.prepare_request();
    const helped = try fixture.sent(messages);
    try std.testing.expectEqual(@as(usize, 8), count_requests(helped, 8, 16));
    try std.testing.expectEqual(@as(usize, 8), count_piece_requests(helped, 0));
}

test "swarm: a piece finished during a policy interrupt is still committed" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    try fixture.with_storage();
    var worker = try fixture.worker(0, false);
    _ = try worker.handle(.{ .bitfield = &.{0xc0} });
    const shared = &fixture.shared;
    var output: [1]block_picker.Block = undefined;
    for ([_]bool{ true, false }, 0..) |interrupted, position| {
        const index: u32 = @intCast(position);
        const block: wire.Piece = .{
            .piece_index = index,
            .begin_bytes = 0,
            .block = test_pieces[index],
        };
        shared.policy_interrupt.store(false, .release);
        const picked = try shared.pick(0, .{ .offered = &.{piece_bit(index)}, .output = &output });
        try std.testing.expectEqual(@as(usize, 1), picked.blocks.len);
        shared.policy_interrupt.store(interrupted, .release);
        const writing = (try shared.begin_block(0, block)).?;
        try shared.write_block(writing, block);
        try std.testing.expect(try shared.finish_block(writing, .full_chunks));
        try std.testing.expect(!try shared.finish_piece(0, writing));
        try std.testing.expect(shared.workspace.picker.slot_index(index) == null);
        try std.testing.expect(shared.scheduler.leases[writing.slot] == null);
        try std.testing.expect(resume_module.has_piece(&fixture.workspace.verified, index));
    }
}

const SlowDisk = struct {
    const write_ms = 5000;
    var elapsed_ms: i64 = 0;

    fn now(userdata: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
        const actual = testing_io.vtable.now(userdata, clock);
        return .{ .nanoseconds = actual.nanoseconds + elapsed_ms * std.time.ns_per_ms };
    }

    fn write(
        userdata: ?*anyopaque,
        file: Io.File,
        header: []const u8,
        data: []const []const u8,
        splat: usize,
        offset: u64,
    ) Io.File.WritePositionalError!usize {
        elapsed_ms += write_ms;
        return testing_io.vtable.fileWritePositional(userdata, file, header, data, splat, offset);
    }
};

test "swarm: a slow piece write does not expire the requests still in flight" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    try fixture.with_storage();
    SlowDisk.elapsed_ms = 0;
    var vtable = testing_io.vtable.*;
    vtable.now = SlowDisk.now;
    vtable.fileWritePositional = SlowDisk.write;
    fixture.shared.io = .{ .userdata = testing_io.userdata, .vtable = &vtable };
    fixture.shared.options.deadline_ms = now_ms(testing_io) + 60000;
    var messages: [64]wire.Message = undefined;
    var worker = try fixture.worker(0, false);
    _ = try worker.handle(.{ .bitfield = &.{0xf0} });
    _ = try worker.handle(.unchoke);
    try worker.prepare_request();
    const requested = worker.free_pending();
    const first = (try fixture.sent(&messages))[1].request;
    try std.testing.expect(requested + 2 <= worker.peer.pending.len);
    try std.testing.expect(!try worker.handle(.{ .piece = .{
        .piece_index = first.piece_index,
        .begin_bytes = 0,
        .block = test_pieces[first.piece_index],
    } }));
    try std.testing.expectEqual(@as(i64, SlowDisk.write_ms), SlowDisk.elapsed_ms);
    const current_ms = now_ms(fixture.shared.io);
    try std.testing.expect(worker.pending_finish_ms() > current_ms);
    try std.testing.expectEqual(requested + 1, worker.free_pending());
    try worker.prepare_request();
    SlowDisk.elapsed_ms += SlowDisk.write_ms;
    try std.testing.expectError(error.Timeout, worker.prepare_request());
}

test "swarm: a piece whose storage write fails is abandoned and ends the transfer" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    try fixture.with_storage();
    fixture.file.?.close(io);
    fixture.file = try fixture.temporary.?.dir.openFile(io, "data", .{});
    fixture.shared.options.storage = .{ .single = fixture.file.? };
    var worker = try fixture.worker(0, false);
    _ = try worker.handle(.{ .bitfield = &.{0x80} });
    const block: wire.Piece = .{ .piece_index = 0, .begin_bytes = 0, .block = test_pieces[0] };
    var output: [1]block_picker.Block = undefined;
    const request: PickRequest = .{ .offered = &.{0x80}, .output = &output };
    const picked = try fixture.shared.pick(0, request);
    try std.testing.expectEqual(@as(usize, 1), picked.blocks.len);
    if (worker.accept(block, now_ms(testing_io))) |_| return error.TestUnexpectedResult else |_| {}
    try std.testing.expect(fixture.workspace.picker.slot_index(0) == null);
    try std.testing.expect(fixture.shared.scheduler.leases[0] == null);
    try std.testing.expectEqual(@as(u8, 0), fixture.workspace.verified[0]);
    const recorded = fixture.shared.failure orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(peer_failure.Scope.transfer, worker_scope(recorded));
    try std.testing.expectError(recorded, fixture.shared.pick(0, request));
}

test "swarm block picker: two peers fill distinct blocks of one piece and write exact bytes" {
    var source = try SharedPieces.init();
    defer source.deinit();
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init_sized(&source.pieces, &.{}, shared_piece_bytes_len);
    defer fixture.deinit();
    try fixture.with_storage();
    var messages: [64]wire.Message = undefined;
    var owner = try fixture.worker(0, false);
    var helper = try fixture.worker(1, false);
    _ = try owner.handle(.{ .bitfield = &.{0xf0} });
    _ = try owner.handle(.unchoke);
    _ = try fixture.sent(&messages);
    try request_owner_and_helper(&fixture, &owner, &helper, &messages);
    for (0..16) |block| {
        const worker = if (block < 8) &owner else &helper;
        try std.testing.expect(!try worker.handle(.{
            .piece = shared_block(source.pieces[0], @intCast(block)),
        }));
    }
    try std.testing.expectEqual(@as(u8, 0x80), fixture.workspace.verified[0]);
    try std.testing.expect(fixture.workspace.picker.slot_index(0) == null);
    const written = try std.testing.allocator.alloc(u8, shared_piece_bytes_len);
    defer std.testing.allocator.free(written);
    const file = fixture.file.?;
    const read_len = try file.readPositionalAll(testing_io, written, 0);
    try std.testing.expectEqual(written.len, read_len);
    try std.testing.expectEqualSlices(u8, source.pieces[0], written);
    const written_bytes = fixture.progress.snapshot().written_bytes;
    try std.testing.expectEqual(@as(u64, shared_piece_bytes_len), written_bytes);
}

test "swarm smart ban: excluding a corrupt peer keeps a block another peer is writing" {
    var source = try SharedPieces.init();
    defer source.deinit();
    const peers = [_]Io.net.IpAddress{
        try Io.net.IpAddress.parseLiteral("10.0.0.1:6881"),
        try Io.net.IpAddress.parseLiteral("10.0.0.2:6881"),
    };
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init_sized(&source.pieces, &peers, shared_piece_bytes_len);
    defer fixture.deinit();
    fixture.shared.options.max_out_request_queue = request_window.requests_max;
    var messages: [64]wire.Message = undefined;
    var owner = try fixture.worker(0, false);
    var helper = try fixture.worker(1, false);
    _ = try owner.handle(.{ .bitfield = &.{0xf0} });
    _ = try owner.handle(.unchoke);
    _ = try fixture.sent(&messages);
    try request_owner_and_helper(&fixture, &owner, &helper, &messages);
    const shared = &fixture.shared;
    const first = (try shared.begin_block(0, shared_block(source.pieces[0], 0))).?;
    const second = (try shared.begin_block(1, shared_block(source.pieces[0], 8))).?;
    shared.abandon_piece(first);
    try std.testing.expectEqual(null, shared.failure);
    const picker = &fixture.workspace.picker;
    try std.testing.expectEqual(block_picker.BlockState.none, picker.block_state(first.block));
    try std.testing.expect(!try shared.finish_block(second, .full_chunks));
    try std.testing.expectEqual(second.slot, picker.slot_index(0).?);
    const last = (try shared.begin_block(1, shared_block(source.pieces[0], 9))).?;
    shared.abandon_piece(last);
    try std.testing.expect(picker.slot_index(0) == null);
}

test "swarm smart ban: two contributors to one piece ban only the corrupt block owner" {
    var source = try SharedPieces.init();
    defer source.deinit();
    const peers = [_]Io.net.IpAddress{
        try Io.net.IpAddress.parseLiteral("10.0.0.1:6881"),
        try Io.net.IpAddress.parseLiteral("10.0.0.2:6881"),
    };
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init_sized(&source.pieces, &peers, shared_piece_bytes_len);
    defer fixture.deinit();
    try fixture.with_storage();
    const filter = try std.testing.allocator.create(ip_filter_module.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    fixture.shared.options.peer_filter = filter;
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    fixture.shared.options.bans = &bans;
    _ = try fixture.shared.take_candidate(0);
    _ = try fixture.shared.take_candidate(1);
    fixture.shared.options.max_out_request_queue = request_window.requests_max;
    var messages: [64]wire.Message = undefined;
    var owner = try fixture.worker(0, false);
    var helper = try fixture.worker(1, false);
    _ = try owner.handle(.{ .bitfield = &.{0xf0} });
    _ = try owner.handle(.unchoke);
    _ = try fixture.sent(&messages);
    var corrupt: [wire.block_bytes_max]u8 = undefined;
    @memcpy(&corrupt, shared_block(source.pieces[0], 9).block);
    corrupt[7] ^= 0xff;
    for (0..2) |round| {
        try request_owner_and_helper(&fixture, &owner, &helper, &messages);
        for (0..16) |block| {
            const worker = if (block < 8) &owner else &helper;
            var delivered = shared_block(source.pieces[0], @intCast(block));
            if (round == 0 and block == 9) delivered.block = &corrupt;
            try std.testing.expect(!try worker.handle(.{ .piece = delivered }));
        }
        const verified = fixture.workspace.verified[0] & 0x80 != 0;
        try std.testing.expectEqual(round == 1, verified);
        try std.testing.expect(!fixture.shared.evict[0].load(.acquire));
        try std.testing.expectEqual(round == 1, fixture.shared.evict[1].load(.acquire));
    }
    const records = &fixture.workspace.candidates.records;
    try std.testing.expectEqual(candidates.Status.active, records[0].status);
    try std.testing.expectEqual(candidates.Status.banned, records[1].status);
    try std.testing.expect(!bans.banned(peers[0]) and bans.banned(peers[1]));
    try expect_filter_untouched(filter, &peers);
}

const streamed_blocks_len = 2 * piece_stream.chunk_blocks_max + 8;
const streamed_bytes_len = streamed_blocks_len * wire.block_bytes_max;

const TestStream = struct {
    bytes: []u8,
    swarm: TestSwarm,

    fn init(self: *TestStream, peers: []const Io.net.IpAddress) !void {
        self.bytes = try std.testing.allocator.alloc(u8, streamed_bytes_len);
        for (self.bytes, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% index / 16384);
        self.swarm = .{ .workspace = undefined };
        try self.swarm.init_sized(&.{self.bytes}, peers, streamed_bytes_len);
        try self.swarm.with_storage();
        for (0..peers.len) |worker| _ = try self.swarm.shared.take_candidate(@intCast(worker));
        try std.testing.expect(try self.swarm.shared.claim_piece(0));
    }

    fn deinit(self: *TestStream) void {
        self.swarm.deinit();
        std.testing.allocator.free(self.bytes);
    }

    fn receive(self: *TestStream, worker: u8, block: u32, corrupt: bool) !?Writing {
        const shared = &self.swarm.shared;
        const begin = block * wire.block_bytes_max;
        const bytes = self.bytes[begin..][0..wire.block_bytes_max];
        if (corrupt) bytes[7] ^= 0xff;
        defer if (corrupt) {
            bytes[7] ^= 0xff;
        };
        const message: wire.Piece = .{ .piece_index = 0, .begin_bytes = begin, .block = bytes };
        const writing = (try shared.begin_block(worker, message)).?;
        try shared.write_block(writing, message);
        return if (try shared.finish_block(writing, .full_chunks)) writing else null;
    }

    fn block_message(self: *const TestStream, block: u32) wire.Piece {
        const begin = block * wire.block_bytes_max;
        const bytes = self.bytes[begin..][0..wire.block_bytes_max];
        return .{ .piece_index = 0, .begin_bytes = begin, .block = bytes };
    }

    fn receive_first_chunk(self: *TestStream) !Writing {
        for (0..piece_stream.chunk_blocks_max - 1) |block|
            try std.testing.expect(try self.receive(0, @intCast(block), false) == null);
        return (try self.receive(0, piece_stream.chunk_blocks_max - 1, false)).?;
    }

    fn deliver(self: *TestStream, worker: u8, block: u32, corrupt: bool) !bool {
        const writing = try self.receive(worker, block, corrupt) orelse return false;
        return self.swarm.shared.finish_piece(worker, writing);
    }

    fn expect_stored(self: *TestStream) !void {
        const output = try std.testing.allocator.alloc(u8, streamed_bytes_len);
        defer std.testing.allocator.free(output);
        const length = try self.swarm.file.?.readPositionalAll(testing_io, output, 0);
        try std.testing.expectEqual(output.len, length);
        try std.testing.expect(std.mem.eql(u8, self.bytes, output));
    }
};

test "swarm stream: a corrupt block already on disk bans only the peer that sent it" {
    const peers = [_]Io.net.IpAddress{
        try Io.net.IpAddress.parseLiteral("10.0.0.1:6881"),
        try Io.net.IpAddress.parseLiteral("10.0.0.2:6881"),
    };
    var stream: TestStream = undefined;
    try stream.init(&peers);
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    const records = &shared.workspace.candidates.records;
    for (0..2) |round| {
        for (0..streamed_blocks_len) |index| {
            const block: u32 = @intCast(index);
            const suspect = block == 2;
            const failing = suspect and round == 0;
            const completed = try stream.deliver(@intFromBool(suspect), block, failing);
            try std.testing.expectEqual(round == 1 and block + 1 == streamed_blocks_len, completed);
            const held = (index + 1) % piece_stream.chunk_blocks_max;
            if (block + 1 < streamed_blocks_len)
                try std.testing.expectEqual(held, shared.workspace.blocks.held());
        }
        try std.testing.expectEqual(@as(u32, 0), shared.workspace.blocks.held());
        try std.testing.expectEqual(round == 1, records[1].status == .banned);
        try std.testing.expect(records[0].status != .banned);
    }
    try stream.expect_stored();
}

test "swarm stream: a piece kept whole reaches the disk only after its hash is right" {
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    const slot = shared.workspace.picker.slot_index(0).?;
    for (0..2) |round| {
        shared.workspace.streams.keep_whole(@intCast(slot));
        for (0..streamed_blocks_len) |index| {
            const block: u32 = @intCast(index);
            const completed = try stream.deliver(0, block, round == 0 and block == 2);
            const finished = round == 1 and block + 1 == streamed_blocks_len;
            try std.testing.expectEqual(finished, completed);
            const stored = (try stream.swarm.file.?.stat(testing_io)).size;
            try std.testing.expectEqual(finished, stored != 0);
        }
        try std.testing.expectEqual(@as(u32, 0), shared.workspace.blocks.held());
    }
    try stream.expect_stored();
}

test "swarm stream: a wrong block for a piece shared with a linked file blames its peer" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const peers = [_]Io.net.IpAddress{
        try Io.net.IpAddress.parseLiteral("10.0.0.1:6881"),
        try Io.net.IpAddress.parseLiteral("10.0.0.2:6881"),
    };
    var stream: TestStream = undefined;
    try stream.init(&peers);
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    const directory = stream.swarm.temporary.?.dir;
    const linked_bytes = 5 * wire.block_bytes_max + 100;
    try directory.createDir(testing_io, "out", .default_dir);
    try directory.writeFile(testing_io, .{
        .sub_path = "library",
        .data = stream.bytes[0..linked_bytes],
    });
    try directory.hardLink("library", directory, "out/a", testing_io, .{});
    var torrent = shared.torrent;
    torrent.source = "ab";
    torrent.multi_file = true;
    torrent.path_components = &.{ .{ .start = 0, .end = 1 }, .{ .start = 1, .end = 2 } };
    torrent.files = &.{
        .{ .length_bytes = linked_bytes, .path_components_start = 0, .path_components_count = 1 },
        .{
            .length_bytes = streamed_bytes_len - linked_bytes,
            .path_components_start = 1,
            .path_components_count = 1,
        },
    };
    var path: [files_module.path_bytes_max]u8 = undefined;
    const length = try directory.realPath(testing_io, &path);
    @memcpy(path[length..][0..4], "/out");
    const files_workspace = try std.testing.allocator.create(files_module.Workspace);
    defer std.testing.allocator.destroy(files_workspace);
    files_workspace.* = .{};
    const storage = try files_module.open(testing_io, torrent, .{
        .path = path[0 .. length + 4],
        .resume_existing = true,
    }, files_workspace);
    defer storage.close(testing_io);
    shared.options.storage = storage;
    try std.testing.expect(try shared.settle_files());
    shared.begin_stream(@intCast(shared.workspace.picker.slot_index(0).?), 0);
    for (0..2) |round| {
        for (0..streamed_blocks_len) |index| {
            const block: u32 = @intCast(index);
            const wrong = block == 2 and round == 0;
            const completed = try stream.deliver(@intFromBool(wrong), block, wrong);
            try std.testing.expectEqual(round == 1 and block + 1 == streamed_blocks_len, completed);
            try std.testing.expect(shared.workspace.blocks.held() <= streamed_blocks_len);
        }
        try std.testing.expectEqual(@as(?anyerror, null), shared.failure);
        try std.testing.expectEqual(@as(u32, 0), shared.workspace.blocks.held());
    }
    const output = try std.testing.allocator.alloc(u8, streamed_bytes_len);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqual(output.len, try storage.read(testing_io, output, 0));
    try std.testing.expect(std.mem.eql(u8, stream.bytes, output));
}

test "swarm stream: a slot dropped while its chunk is hashed writes nothing and frees up" {
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    var started: ?Writing = null;
    for (0..piece_stream.chunk_blocks_max) |block| {
        try std.testing.expect(started == null);
        started = try stream.receive(0, @intCast(block), false);
    }
    const writing = started.?;
    shared.vacate_slot(writing.slot, 0);
    try shared.scheduler.release(writing.slot);
    try std.testing.expect(shared.free_slot().? != writing.slot);
    try std.testing.expect(!try shared.finish_piece(0, writing));
    try std.testing.expectEqual(writing.slot, shared.free_slot().?);
    try std.testing.expectEqual(@as(u32, 0), shared.workspace.blocks.held());
    try std.testing.expectEqual(@as(u64, 0), (try stream.swarm.file.?.stat(testing_io)).size);
}

test "swarm stream: a policy interrupt pauses a partial piece without losing its blocks" {
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    for (0..streamed_blocks_len) |index| {
        const block: u32 = @intCast(streamed_blocks_len - 1 - index);
        shared.policy_interrupt.store(block + 1 != 1, .release);
        const completed = try stream.deliver(0, block, false);
        try std.testing.expectEqual(block == 0, completed);
    }
    try stream.expect_stored();
}

test "swarm stream: a piece no longer wanted keeps the block another peer is copying" {
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    const owner = try stream.receive_first_chunk();
    const message = stream.block_message(streamed_blocks_len - 1);
    const copying = (try shared.begin_block(1, message)).?;
    shared.scheduler.wanted = &.{0};
    shared.refresh_excluded();
    try std.testing.expect(!try shared.finish_piece(0, owner));
    try std.testing.expectEqual(@as(?u32, 0), shared.workspace.picker.slot_piece(copying.slot));
    try std.testing.expect(shared.workspace.blocks.held() > 0);
    try shared.write_block(copying, message);
    try std.testing.expect(try shared.finish_block(copying, .immediate));
    try std.testing.expect(!try shared.finish_piece(1, copying));
    try std.testing.expect(shared.workspace.picker.slot_piece(copying.slot) == null);
    try std.testing.expectEqual(@as(u32, 0), shared.workspace.blocks.held());
    try std.testing.expectEqual(@as(?anyerror, null), shared.failure);
    try std.testing.expectEqual(@as(u64, 0), (try stream.swarm.file.?.stat(testing_io)).size);
}

test "swarm stream: a policy interrupt never strands a piece whose last blocks just arrived" {
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    const owner = try stream.receive_first_chunk();
    const info = try piece_module.info(shared.torrent, 0);
    var batch = shared.open_batch(owner.slot);
    const chunk = (try shared.next_chunk(owner.slot, 0, 0)).?;
    batch.add(chunk, shared.slot_view(owner.slot, info.length_bytes));
    for (piece_stream.chunk_blocks_max..streamed_blocks_len) |block|
        try std.testing.expect(try stream.receive(0, @intCast(block), false) == null);
    shared.policy_interrupt.store(true, .release);
    try shared.commit_mutex.lock(testing_io);
    try std.testing.expect(try shared.commit_batch(owner.slot, info, batch));
    try std.testing.expect(try shared.finish_piece(0, owner));
    try stream.expect_stored();
}

test "swarm stream: a policy interrupt leaves a partial piece ready for its next block" {
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    const owner = try stream.receive_first_chunk();
    const info = try piece_module.info(shared.torrent, 0);
    var batch = shared.open_batch(owner.slot);
    const chunk = (try shared.next_chunk(owner.slot, 0, 0)).?;
    batch.add(chunk, shared.slot_view(owner.slot, info.length_bytes));
    shared.policy_interrupt.store(true, .release);
    try shared.commit_mutex.lock(testing_io);
    try std.testing.expect(!try shared.commit_batch(owner.slot, info, batch));
    shared.policy_interrupt.store(false, .release);
    for (piece_stream.chunk_blocks_max..streamed_blocks_len) |index| {
        const block: u32 = @intCast(index);
        const completed = try stream.deliver(0, block, false);
        try std.testing.expectEqual(block + 1 == streamed_blocks_len, completed);
    }
    try stream.expect_stored();
}

test "swarm stream: hashing and writing here is never charged to the peer" {
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    var worker = try stream.swarm.worker(0, false);
    const start_ms = now_ms(testing_io);
    shared.options.deadline_ms = start_ms + 600_000;
    worker.deadline_ms = start_ms + 1000;
    worker.peer.pending[0] = .{ .request = .{
        .piece_index = 0,
        .begin_bytes = 20 * wire.block_bytes_max,
        .length_bytes = wire.block_bytes_max,
    }, .deadline_ms = @intCast(start_ms + 1000) };
    worker.peer.pending_live = 1;
    const eager_blocks = @backingInt(piece_stream.Streams.Pace.eager);
    for (0..eager_blocks) |block| {
        const message = stream.block_message(@intCast(block));
        const writing = (try shared.begin_block(0, message)).?;
        try std.testing.expect(!try worker.store(writing, message));
    }
    shared.io = SlowClock.io();
    try std.testing.expect(!try worker.hash_early());
    shared.io = testing_io;
    const shifted_ms = start_ms + 1000 + SlowClock.step_ms;
    try std.testing.expect(worker.deadline_ms >= shifted_ms);
    try std.testing.expect(worker.peer.pending[0].?.deadline_ms >= shifted_ms);
}

test "swarm stream: blocks held above the limit are written four at a time" {
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    var worker = try stream.swarm.worker(0, false);
    const held_blocks = worker.pace.held_bytes() / wire.block_bytes_max + 1;
    const run_blocks = 4;
    for (run_blocks + 1..run_blocks + 1 + held_blocks) |block|
        try std.testing.expect(try stream.receive(1, @intCast(block), false) == null);
    try std.testing.expect(worker.pace.relaxed());
    try std.testing.expect(shared.crowded(worker.pace.held_bytes()));
    for (0..run_blocks) |block| {
        const message = stream.block_message(@intCast(block));
        const writing = (try shared.begin_block(0, message)).?;
        const written = &shared.workspace.streams.next_blocks[writing.slot];
        try std.testing.expectEqual(@as(u32, 0), written.*);
        try std.testing.expect(!try worker.store(writing, message));
        const expected: u32 = if (block + 1 == run_blocks) run_blocks else 0;
        try std.testing.expectEqual(expected, written.*);
    }
}

fn help_verifying(shared: *Shared) Io.Cancelable!void {
    _ = shared.verifying.assist(shared.io);
    try shared.io.checkCancel();
}

fn unlock_later(shared: *Shared) void {
    shared.io.sleep(.fromMilliseconds(100), .awake) catch {};
    shared.commit_mutex.unlock(shared.io);
}

test "swarm stream: a stop order given while a peer verifies still stops the peer" {
    const io = testing_io;
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    shared.open_verifying();
    defer shared.verifying.close(io, false);
    shared.verifying.jobs_limit = 1;
    for (&shared.verifying.helpers) |*helper| helper.phase = .running;
    const writing = try stream.receive_first_chunk();
    try std.testing.expect(shared.verifying.push(io, writing));
    shared.commit_mutex.lockUncancelable(io);
    var helping = try io.concurrent(help_verifying, .{shared});
    while (shared.commit_mutex.state.load(.acquire) != .contended)
        try io.sleep(.fromMilliseconds(1), .awake);
    var unlocking = try io.concurrent(unlock_later, .{shared});
    defer unlocking.await(io);
    try std.testing.expectError(error.Canceled, helping.cancel(io));
    try std.testing.expectEqual(@as(?anyerror, null), shared.failure);
    const chunk_bytes = piece_stream.chunk_blocks_max * wire.block_bytes_max;
    try std.testing.expectEqual(chunk_bytes, (try stream.swarm.file.?.stat(io)).size);
}

const CanceledRead = struct {
    fn read(
        _: ?*anyopaque,
        _: Io.File,
        _: []const []u8,
        _: u64,
    ) Io.File.ReadPositionalError!usize {
        return error.Canceled;
    }

    fn io() Io {
        const Held = struct {
            var vtable: Io.VTable = undefined;
        };
        Held.vtable = testing_io.vtable.*;
        Held.vtable.fileReadPositional = read;
        return .{ .userdata = testing_io.userdata, .vtable = &Held.vtable };
    }
};

test "swarm resume: a stop order while a stored block is read is not taken for a missing block" {
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    const slot: u8 = @intCast(shared.workspace.picker.slot_index(0).?);
    const info = try piece_module.info(shared.torrent, 0);
    shared.io = CanceledRead.io();
    defer shared.io = testing_io;
    try std.testing.expectError(
        error.Canceled,
        shared.load_block(slot, info, 0, wire.block_bytes_max),
    );
}

test "swarm stream: helping verification is never charged to the peer" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    const shared = &fixture.shared;
    const start_ms = now_ms(testing_io);
    shared.options.deadline_ms = start_ms + 600_000;
    var worker = try fixture.worker(0, false);
    worker.deadline_ms = start_ms + 1000;
    shared.verifying.running = 1;
    defer shared.verifying.running = 0;
    shared.io = SlowClock.io();
    try std.testing.expect(worker.assist_verifying());
    shared.io = testing_io;
    try std.testing.expect(worker.deadline_ms >= start_ms + 1000 + SlowClock.step_ms);
}

test "swarm smart ban: staged pieces strike every contributor and ban repeat offenders" {
    const peers = [_]Io.net.IpAddress{
        try Io.net.IpAddress.parseLiteral("10.0.0.1:6881"),
        try Io.net.IpAddress.parseLiteral("10.0.0.2:6881"),
    };
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &peers);
    defer fixture.deinit();
    const filter = try std.testing.allocator.create(ip_filter_module.Controller);
    defer std.testing.allocator.destroy(filter);
    in_place.assign_defaults(@TypeOf(filter.*), filter);
    fixture.shared.options.peer_filter = filter;
    var ban_records: resume_controls.BanRecords = .{};
    var bans: resume_controls.Bans = .{ .records = &ban_records };
    fixture.shared.options.bans = &bans;
    const shared = &fixture.shared;
    const corrupt = (try shared.take_candidate(0)).?.index;
    const honest = (try shared.take_candidate(1)).?.index;
    try std.testing.expect(try shared.claim_piece(1));
    const slot: u8 = @intCast(fixture.workspace.picker.slot_index(1).?);
    for (0..3) |_| {
        shared.record_contributor(slot, 0, corrupt);
        shared.record_contributor(slot, 1, honest);
        try std.testing.expect(!try shared.piece_failed(2, slot, 1, null));
    }
    const records = &fixture.workspace.candidates.records;
    try std.testing.expectEqual(candidates.Status.active, records[corrupt].status);
    shared.record_contributor(slot, 0, honest);
    shared.reward_staged(slot);
    shared.reward_staged(slot);
    shared.record_contributor(slot, 0, corrupt);
    shared.record_contributor(slot, 1, honest);
    try std.testing.expectError(error.HashMismatch, shared.piece_failed(0, slot, 1, null));
    try std.testing.expectEqual(candidates.Status.banned, records[corrupt].status);
    try std.testing.expectEqual(candidates.Status.active, records[honest].status);
    try std.testing.expect(bans.banned(peers[0]) and !bans.banned(peers[1]));
    try expect_filter_untouched(filter, &peers);
    try std.testing.expect(!shared.evict[1].load(.acquire));
}

test "swarm smart ban: a recycled candidate slot is never banned for an old contribution" {
    const peers = [_]Io.net.IpAddress{
        try Io.net.IpAddress.parseLiteral("10.0.0.1:6881"),
        try Io.net.IpAddress.parseLiteral("10.0.0.2:6881"),
    };
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &peers);
    defer fixture.deinit();
    const shared = &fixture.shared;
    const pool = &fixture.workspace.candidates;
    const previous = (try shared.take_candidate(0)).?.index;
    try std.testing.expect(try shared.claim_piece(1));
    const slot: u8 = @intCast(fixture.workspace.picker.slot_index(1).?);
    shared.record_contributor(slot, 0, previous);
    shared.record_contributor(slot, 1, previous);
    const stale = pool.peer_key(previous);
    pool.generations[previous] +%= 1;
    try std.testing.expect(!try shared.piece_failed(1, slot, 1, null));
    try std.testing.expectEqual(candidates.Status.active, pool.records[previous].status);
    try std.testing.expect(!shared.evict[0].load(.acquire));
    var bad: [smart_ban.block_bytes_len + 3]u8 = @splat('a');
    const good = bad;
    bad[smart_ban.block_bytes_len] = 'b';
    _ = try fixture.workspace.smart_ban.hash_failed(9, .contiguous(&bad), &.{ stale, stale });
    try shared.hash_passed(9, .contiguous(&good));
    try std.testing.expectEqual(candidates.Status.active, pool.records[previous].status);
}

test "swarm endgame: a duplicate block hints cancels before its piece completes" {
    var source = try SharedPieces.init();
    defer source.deinit();
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init_sized(&source.pieces, &.{}, shared_piece_bytes_len);
    defer fixture.deinit();
    try std.testing.expect(try fixture.shared.claim_piece(0));
    const slot = fixture.workspace.picker.slot_index(0).?;
    const active = fixture.workspace.picker.slot_cells(slot);
    active.states[0] = .requested;
    active.requesters[0] = 0b110;
    const received = try fixture.shared.begin_block(1, shared_block(source.pieces[0], 0));
    try std.testing.expect(received != null);
    try std.testing.expect(fixture.shared.core.cancel_hint[2].load(.acquire));
    try std.testing.expect(!fixture.shared.core.cancel_hint[1].load(.acquire));
}

test "swarm endgame: duplicate requests are canceled once another peer delivers the block" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    try fixture.with_storage();
    var messages: [16]wire.Message = undefined;
    var first = try fixture.worker(0, false);
    var second = try fixture.worker(1, false);
    for ([_]*Worker{ &first, &second }) |worker| {
        _ = try worker.handle(.{ .bitfield = &.{0xf0} });
        _ = try worker.handle(.unchoke);
    }
    _ = try fixture.sent(&messages);
    try first.prepare_request();
    try std.testing.expectEqual(@as(usize, 4), count_requests(try fixture.sent(&messages), 0, 1));
    try second.prepare_request();
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    fixture.shared.arrivals.received(0, .{
        .now_ms = now_ms(testing_io),
        .blocks = 4,
        .rate_bytes_s = 1024,
    });
    try second.prepare_request();
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    _ = fixture.shared.arrivals.dry_since_ms[1].fetchSub(late_blocks.dry_ms_min, .monotonic);
    try second.prepare_request();
    const duplicates = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), count_requests(duplicates, 0, 1));
    const index = duplicates[duplicates.len - 1].request.piece_index;
    try second.prepare_request();
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    const delivered: wire.Piece = .{
        .piece_index = index,
        .begin_bytes = 0,
        .block = test_pieces[index],
    };
    try std.testing.expect(!try first.handle(.{ .piece = delivered }));
    try std.testing.expect(fixture.shared.core.cancel_hint[1].load(.acquire));
    try second.cancel_obsolete();
    const canceled = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), canceled.len);
    try std.testing.expectEqual(index, canceled[0].cancel.piece_index);
    try std.testing.expect(!try second.handle(.{ .piece = delivered }));
    try second.cancel_obsolete();
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    try std.testing.expectEqual(@as(u64, 3), fixture.progress.snapshot().written_bytes);
    try std.testing.expectEqual(piece_bit(index), fixture.workspace.verified[0]);
    try std.testing.expectEqual(
        @as(u32, 3),
        fixture.workspace.picker.downloading_count(),
    );
}

test "swarm reqq: the remote request queue limit caps outstanding requests" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var messages: [16]wire.Message = undefined;
    var worker = try fixture.worker(0, false);
    _ = try worker.handle(.{ .extended = .{ .id = 0, .payload = "d4:reqqi1ee" } });
    try std.testing.expectEqual(@as(?u16, 1), worker.remote_extensions.request_queue_max);
    _ = try worker.handle(.{ .bitfield = &.{0xf0} });
    _ = try worker.handle(.unchoke);
    try worker.prepare_request();
    try std.testing.expectEqual(@as(usize, 1), count_requests(try fixture.sent(&messages), 0, 1));
    try std.testing.expectEqual(@as(usize, 1), worker.peer.pending.len);
    try worker.prepare_request();
    try std.testing.expectEqual(@as(usize, 0), (try fixture.sent(&messages)).len);
    try std.testing.expectError(
        error.PexInvalidHandshake,
        worker.handle(.{ .extended = .{ .id = 0, .payload = "d4:reqqi0ee" } }),
    );
}

fn holepunch_payload(
    kind: holepunch_module.message.Kind,
    endpoint: Io.net.IpAddress,
    output: []u8,
) ![]const u8 {
    return holepunch_module.message.encode(.{ .kind = kind, .endpoint = endpoint }, output);
}

test "swarm BEP 55: ut_holepunch is advertised and relays rendezvous between peers" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    fixture.shared.options.transport = .utp;
    fixture.shared.options.holepunch = .{};
    try fixture.shared.configure();
    try std.testing.expect(fixture.shared.holepunch_enabled);
    var messages: [8]wire.Message = undefined;
    var first = try fixture.worker(0, false);
    var second = try fixture.worker(1, false);
    var hello_bytes: [256]u8 = undefined;
    const hello = try first.extension_hello(&hello_bytes);
    try std.testing.expect(std.mem.indexOf(u8, hello, "12:ut_holepunchi4e") != null);
    try std.testing.expect(std.mem.indexOf(u8, hello, "6:lt_texi5e") != null);
    const first_address = try Io.net.IpAddress.parseLiteral("1.1.1.1:6881");
    const second_address = try Io.net.IpAddress.parseLiteral("8.8.8.8:6882");
    try fixture.shared.connected(0, first_address, .utp);
    try fixture.shared.connected(1, second_address, .utp);
    _ = try first.handle(.{ .extended = .{ .id = 0, .payload = "d1:md12:ut_holepunchi7eee" } });
    _ = try second.handle(.{ .extended = .{ .id = 0, .payload = "d1:md12:ut_holepunchi9eee" } });
    _ = try fixture.sent(&messages);
    var payload: [32]u8 = undefined;
    _ = try first.handle(.{ .extended = .{
        .id = local_holepunch_id,
        .payload = try holepunch_payload(.rendezvous, second_address, &payload),
    } });
    try first.flush_holepunch();
    try second.flush_holepunch();
    const sent = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 2), sent.len);
    try std.testing.expectEqual(@as(u8, 7), sent[0].extended.id);
    try std.testing.expectEqual(@as(u8, 9), sent[1].extended.id);
    const to_first = try holepunch_module.message.decode(sent[0].extended.payload);
    const to_second = try holepunch_module.message.decode(sent[1].extended.payload);
    try std.testing.expectEqual(holepunch_module.message.Kind.connect, to_first.kind);
    try std.testing.expect(to_first.endpoint.eql(&second_address));
    try std.testing.expect(to_second.endpoint.eql(&first_address));
    _ = try first.handle(.{ .extended = .{ .id = local_holepunch_id, .payload = "\xff" } });
    fixture.shared.torrent.private_torrent = true;
    try fixture.shared.configure();
    try std.testing.expect(!fixture.shared.holepunch_enabled);
}

test "swarm peer classes: a zero tcp class holds requests and local peers bypass unchoke slots" {
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var registry: peer_classes.Registry = .{};
    _ = try registry.set(testing_io, .tcp, .{ .download_limit_bytes_s = 0 });
    var limiter = class_rates.Limiter.init(&registry);
    fixture.shared.options.class_limiter = &limiter;
    fixture.shared.choker = try choker_module.Choker.init(.{ .unchoke_slots_limit = 0 }, 1);
    var messages: [8]wire.Message = undefined;
    var remote = try fixture.worker(0, false);
    remote.apply_class(try Io.net.IpAddress.parseLiteral("1.1.1.1:6881"), .tcp);
    _ = try remote.handle(.{ .bitfield = &.{0xf0} });
    _ = try remote.handle(.unchoke);
    try remote.prepare_request();
    const held = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), held.len);
    try std.testing.expect(held[0] == .interested);
    try std.testing.expect(remote.rate_gate.waiting);
    for (0..4) |piece| {
        const block: block_picker.Block = .{ .piece_index = @intCast(piece), .block_index = 0 };
        try std.testing.expect(fixture.workspace.picker.requesters(block) == 0);
    }
    _ = try remote.handle(.interested);
    try std.testing.expect(remote.peer.local_choking);
    var local = try fixture.worker(1, false);
    local.apply_class(.{ .ip4 = .loopback(6881) }, .tcp);
    _ = try local.handle(.{ .bitfield = &.{0x00} });
    _ = try local.handle(.interested);
    const unchoked = try fixture.sent(&messages);
    try std.testing.expectEqual(@as(usize, 1), unchoked.len);
    try std.testing.expect(unchoked[0] == .unchoke);
    try std.testing.expect(!fixture.shared.choker.connected(1));
}

const MultiSeed = struct {
    server: Io.net.Server,
    index: u8,
    info_hash: [20]u8,
    data: []const u8,
    ready: *std.atomic.Value(u32),
    served_blocks: u32 = 0,

    const seeds_len = 8;
    const piece_count = 32;

    fn run(self: *MultiSeed, io: Io) anyerror!void {
        const socket = try self.server.accept(io);
        defer socket.close(io);
        var frame: [wire.block_bytes_max + 13]u8 = undefined;
        var channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = socket, .timeout = .{ .duration = .{
                .clock = .awake,
                .raw = .fromSeconds(10),
            } } },
            .frame = &frame,
            .layout = .{
                .piece_count = piece_count,
                .piece_length_bytes = wire.block_bytes_max,
                .last_piece_length_bytes = wire.block_bytes_max,
            },
        };
        _ = try channel.exchange_handshake_features(.{
            .reserved = @splat(0),
            .info_hash = self.info_hash,
            .peer_id = @splat(self.index + 1),
        });
        _ = self.ready.fetchAdd(1, .acq_rel);
        for (0..5000) |_| {
            if (self.ready.load(.acquire) == seeds_len) break;
            try io.sleep(.fromMilliseconds(1), .awake);
        } else return error.TestSeedsNotConcurrent;
        var bits: [piece_count / 8]u8 = @splat(0);
        for (0..piece_count) |piece| {
            if (piece % seeds_len == self.index) bits[piece / 8] |= piece_bit(@intCast(piece));
        }
        try channel.send(.{ .bitfield = &bits });
        try self.serve(&channel);
    }

    fn serve(self: *MultiSeed, channel: *tcp.Channel) !void {
        while (true) {
            const message = channel.receive() catch return;
            switch (message) {
                .interested => try channel.send(.unchoke),
                .request => |request| {
                    if (request.piece_index % seeds_len != self.index)
                        return error.TestUnexpectedResult;
                    const offset = request.piece_index * wire.block_bytes_max + request.begin_bytes;
                    try channel.send(.{ .piece = .{
                        .piece_index = request.piece_index,
                        .begin_bytes = request.begin_bytes,
                        .block = self.data[offset..][0..request.length_bytes],
                    } });
                    self.served_blocks += 1;
                },
                else => {},
            }
        }
    }
};

const MultiTorrent = struct {
    nodes: [32]bencode.Node = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [1]bencode.Span = undefined,
    info: [MultiSeed.piece_count * 20 + 128]u8 = undefined,

    fn parse(self: *MultiTorrent, data: []const u8) !torrent_module.Torrent {
        var hashes: [MultiSeed.piece_count * 20]u8 = undefined;
        for (0..MultiSeed.piece_count) |piece| {
            const bytes = data[piece * wire.block_bytes_max ..][0..wire.block_bytes_max];
            std.crypto.hash.Sha1.hash(bytes, hashes[piece * 20 ..][0..20], .{});
        }
        const info = try std.fmt.bufPrint(
            &self.info,
            "d6:lengthi{d}e4:name1:x12:piece lengthi{d}e6:pieces{d}:{s}e",
            .{ data.len, wire.block_bytes_max, hashes.len, &hashes },
        );
        return torrent_module.parse_info(info, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

test "swarm N peers: eight concurrent seeds each serve their share of exact bytes" {
    const io = testing_io;
    const data = try std.testing.allocator.alloc(u8, MultiSeed.piece_count * wire.block_bytes_max);
    defer std.testing.allocator.free(data);
    for (data, 0..) |*byte, index| byte.* = @truncate((index *% 131) ^ (index >> 9));
    var metadata: MultiTorrent = .{};
    const torrent = try metadata.parse(data);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var ready: std.atomic.Value(u32) = .init(0);
    var seeds: [MultiSeed.seeds_len]MultiSeed = undefined;
    var addresses: [MultiSeed.seeds_len]Io.net.IpAddress = undefined;
    for (&seeds, &addresses, 0..) |*seed, *address, index| {
        seed.* = .{
            .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}),
            .index = @intCast(index),
            .info_hash = torrent.info_hash,
            .data = data,
            .ready = &ready,
        };
        address.* = seed.server.socket.address;
    }
    defer for (&seeds) |*seed| seed.server.deinit(io);
    var tasks: [MultiSeed.seeds_len]Io.Future(anyerror!void) = undefined;
    var started: usize = 0;
    defer for (tasks[0..started]) |*task| task.cancel(io) catch {};
    for (&tasks, &seeds) |*task, *seed| {
        task.* = try io.concurrent(MultiSeed.run, .{ seed, io });
        started += 1;
    }
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try transfer(io, torrent, .{
        .storage = .{ .single = file },
        .peers = &addresses,
        .peers_max = MultiSeed.seeds_len,
        .peer_id = @splat(1),
        .deadline_ms = now_ms(io) + 20000,
        .peer_timeout_ms = 10000,
    }, workspace);
    const written = try std.testing.allocator.alloc(u8, data.len);
    defer std.testing.allocator.free(written);
    try std.testing.expectEqual(data.len, try file.readPositionalAll(io, written, 0));
    try std.testing.expectEqualSlices(u8, data, written);
    for (tasks[0..started]) |*task| task.cancel(io) catch {};
    started = 0;
    for (seeds) |seed| try std.testing.expect(seed.served_blocks >= 4);
}

const EvictionAttempt = struct {
    fn run(shared: *Shared, address: Io.net.IpAddress) anyerror!void {
        return Worker.download_transport(shared, 0, address, .utp);
    }
};

test "swarm inbound room: an evicted half-open outbound attempt is cancelled immediately" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&.{"abc"}, &.{});
    defer fixture.deinit();
    const silent_address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const silent = try silent_address.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer silent.close(io);
    fixture.shared.options.peer_timeout_ms = 20000;
    fixture.shared.options.deadline_ms = now_ms(io) + 30000;
    const started_ms = now_ms(io);
    var attempt = try io.concurrent(EvictionAttempt.run, .{ &fixture.shared, silent.address });
    defer attempt.cancel(io) catch {};
    for (0..2000) |_| {
        if (fixture.shared.connecting_since_ms[0] != null) break;
        try io.sleep(.fromMilliseconds(1), .awake);
    }
    try io.sleep(.fromMilliseconds(50), .awake);
    fixture.shared.connecting_since_ms[1] = now_ms(io);
    try std.testing.expect(fixture.shared.request_room(fixture.shared.options.peers_max));
    try std.testing.expect(fixture.shared.evict[0].load(.acquire));
    try attempt.await(io);
    try std.testing.expect(now_ms(io) - started_ms < 5000);
    try std.testing.expect(!fixture.shared.utp_used[0]);
}

test "swarm inbound room: a worker that starts or ends leaves room for an inbound peer" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&.{"abc"}, &.{.{ .ip4 = .loopback(1) }});
    defer fixture.deinit();
    const shared = &fixture.shared;
    try std.testing.expect(!shared.request_room(1));
    var completions: [workers_max + 8]Completion = undefined;
    var select = Select.init(io, &completions);
    defer select.cancelDiscard();
    var state: EpochState = .{};
    state.active[0] = try start_peer(&select, shared, 0, SilentWorker.run);
    try std.testing.expect(state.active[0]);
    try std.testing.expect(shared.request_room(1));
    try std.testing.expect(shared.evict[0].load(.acquire));
    const ended = try select.await();
    try std.testing.expectEqual(@as(?i64, null), shared.connecting_since_ms[0]);
    try std.testing.expect(state.active[0]);
    try std.testing.expect(shared.request_room(1));
    try std.testing.expect(!shared.request_room(0));
    try std.testing.expectEqual(@as(?Epoch, null), try state.handle(shared, ended));
    try std.testing.expect(!state.active[0]);
    try std.testing.expect(!shared.request_room(1));
}

pub const TestInbound = struct {
    shared: *Shared,

    pub fn of(io: Io, inbound: incoming_tcp.Inbound) !?TestInbound {
        try inbound.queue.mutex.lock(io);
        defer inbound.queue.mutex.unlock(io);
        const signal = inbound.queue.signal orelse return null;
        return .{ .shared = @ptrCast(@alignCast(signal.context)) };
    }

    pub fn connected(self: TestInbound) bool {
        self.shared.mutex.lockUncancelable(self.shared.io);
        defer self.shared.mutex.unlock(self.shared.io);
        return self.shared.remote_ids[0] != null;
    }

    pub fn hold_place(self: TestInbound) void {
        self.shared.mutex.lockUncancelable(self.shared.io);
        defer self.shared.mutex.unlock(self.shared.io);
        self.shared.leaving.set(0);
    }

    pub fn refused(self: TestInbound) u64 {
        self.shared.mutex.lockUncancelable(self.shared.io);
        defer self.shared.mutex.unlock(self.shared.io);
        return self.shared.inbound_refused;
    }

    pub fn admitted(self: TestInbound) u64 {
        self.shared.mutex.lockUncancelable(self.shared.io);
        defer self.shared.mutex.unlock(self.shared.io);
        return self.shared.inbound_admitted;
    }
};

const WaitingPeers = struct {
    queue: incoming_tcp.Queue = .{},
    pairs: [2]incoming_tcp.TestPair = undefined,
    pairs_len: usize = 0,

    fn init(self: *WaitingPeers, shared: *Shared, count: usize) !void {
        const io = testing_io;
        try self.queue.activate(io, incoming_tcp.test_ticket);
        errdefer self.deinit();
        for (self.pairs[0..count]) |*pair| {
            pair.* = try .init(io);
            self.pairs_len += 1;
            errdefer pair.accepted.close(io);
            pair.accepted.prefix[pair.accepted.prefix.len - 20 ..].* = shared.torrent.info_hash;
            try self.queue.offer(io, incoming_tcp.test_ticket, pair.accepted);
        }
        shared.inbound = .{ .queue = &self.queue, .ticket = incoming_tcp.test_ticket };
        shared.options.peers_max = 1;
    }

    fn deinit(self: *WaitingPeers) void {
        self.queue.retire(testing_io, incoming_tcp.test_ticket);
        for (self.pairs[0..self.pairs_len]) |pair| pair.client.close(testing_io);
    }
};

test "swarm inbound room: two waiting peers do not count on the same place" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&.{"abc"}, &.{});
    defer fixture.deinit();
    const shared = &fixture.shared;
    var waiting: WaitingPeers = .{};
    try waiting.init(shared, 2);
    defer waiting.deinit();
    var completions: [workers_max + 8]Completion = undefined;
    var select = Select.init(io, &completions);
    defer close_inbound(shared);
    defer select.cancelDiscard();
    var active = [_]bool{true};
    shared.release(0);
    for (0..2) |_| {
        try admit_inbound(&select, shared, &active);
        try std.testing.expect(shared.parked != null);
        try std.testing.expectEqual(@as(usize, 1), waiting.queue.length);
        try std.testing.expectEqual(@as(u64, 0), shared.inbound_refused);
    }
    active[0] = false;
    shared.mark_left(0);
    try admit_inbound(&select, shared, &active);
    try std.testing.expect(active[0]);
    try std.testing.expect(shared.parked == null);
    try std.testing.expectEqual(@as(u64, 1), shared.inbound_admitted);
    try std.testing.expectEqual(@as(u64, 1), shared.inbound_refused);
    try incoming_tcp.expect_closed(io, waiting.pairs[1].client);
}

test "swarm inbound room: a waiting peer is refused after its time limit and when the swarm ends" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&.{"abc"}, &.{});
    defer fixture.deinit();
    const shared = &fixture.shared;
    var waiting: WaitingPeers = .{};
    try waiting.init(shared, 2);
    defer waiting.deinit();
    var completions: [workers_max + 8]Completion = undefined;
    var select = Select.init(io, &completions);
    defer select.cancelDiscard();
    var active = [_]bool{true};
    shared.release(0);
    try admit_inbound(&select, shared, &active);
    const limit_ms = shared.parked.?.expires_ms;
    try std.testing.expect(limit_ms <= now_ms(io) + shared.options.peer_timeout_ms);
    shared.parked.?.expires_ms = now_ms(io);
    try admit_inbound(&select, shared, &active);
    try incoming_tcp.expect_closed(io, waiting.pairs[0].client);
    try std.testing.expectEqual(@as(u64, 1), shared.inbound_refused);
    try std.testing.expect(shared.parked != null);
    close_inbound(shared);
    try incoming_tcp.expect_closed(io, waiting.pairs[1].client);
    try std.testing.expectEqual(@as(u64, 2), shared.inbound_refused);
    try std.testing.expectEqual(@as(u64, 0), shared.inbound_admitted);
}

test "swarm inbound room: one waiting peer costs one outgoing attempt" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&.{"abc"}, &.{});
    defer fixture.deinit();
    const shared = &fixture.shared;
    var waiting: WaitingPeers = .{};
    try waiting.init(shared, 1);
    defer waiting.deinit();
    shared.options.peers_max = 3;
    var completions: [workers_max + 8]Completion = undefined;
    var select = Select.init(io, &completions);
    defer close_inbound(shared);
    defer select.cancelDiscard();
    var active: [3]bool = @splat(true);
    shared.connecting_since_ms[0..3].* = .{ 20, 10, 30 };
    try expect_single_victim(&select, shared, &active);
    const identity: Identity = .{ .peer_id = @splat(1), .address = .{ .ip4 = .loopback(1) } };
    try std.testing.expectEqual(Identified.drop, shared.identified(1, identity));
    try expect_single_victim(&select, shared, &active);
    shared.release(1);
    try expect_single_victim(&select, shared, &active);
    shared.mark_left(1);
    active[1] = false;
    try admit_inbound(&select, shared, &active);
    try std.testing.expect(active[1]);
    try std.testing.expect(shared.parked == null);
    try std.testing.expectEqual(@as(u64, 1), shared.inbound_admitted);
    try std.testing.expectEqual(@as(u64, 0), shared.inbound_refused);
    for (shared.evict[0..3]) |*evict| try std.testing.expect(!evict.load(.acquire));
}

fn expect_single_victim(select: *Select, shared: *Shared, active: []bool) !void {
    for (0..3) |_| {
        try admit_inbound(select, shared, active);
        try std.testing.expect(shared.parked != null);
        for (shared.evict[0..3], 0..) |*evict, worker|
            try std.testing.expectEqual(worker == 1, evict.load(.acquire));
    }
}

test "swarm inbound room: a new worker does not inherit the eviction of the last one" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&.{"abc"}, &.{.{ .ip4 = .loopback(1) }});
    defer fixture.deinit();
    const shared = &fixture.shared;
    var completions: [workers_max + 8]Completion = undefined;
    var select = Select.init(io, &completions);
    defer select.cancelDiscard();
    const multiplexer = try std.testing.allocator.create(utp_mux.Multiplexer);
    defer std.testing.allocator.destroy(multiplexer);
    const catalog = try std.testing.allocator.create(webseed.catalog.Catalog);
    defer std.testing.allocator.destroy(catalog);
    catalog.count = 1;
    catalog.disabled[0] = false;
    shared.options.deadline_ms = now_ms(io);
    for ([_]enum { candidate, dial, webseed }{ .candidate, .dial, .webseed }) |kind| {
        switch (kind) {
            .candidate => {},
            .dial => {
                shared.options.holepunch = .{ .multiplexer = multiplexer };
                shared.dials[0] = .{ .address = .{ .ip4 = .loopback(2) }, .deadline_ms = 0 };
            },
            .webseed => shared.options.webseeds = .{
                .catalog = catalog,
                .workspace = undefined,
                .stage = undefined,
                .addresses = &.{.{ .ip4 = .loopback(3) }},
                .route = undefined,
                .metadata_authenticated = true,
            },
        }
        shared.mark_mismatched(0);
        const started = start_available(&select, shared, 0, SilentWorker.run);
        try std.testing.expectError(error.Timeout, started);
        try std.testing.expect(!shared.evict[0].load(.acquire));
        try std.testing.expect(!shared.mismatched[0].load(.acquire));
        try std.testing.expect(!shared.request_room(1));
    }
}

const SilentWorker = struct {
    fn run(shared: *Shared, index: u8, _: Io.net.IpAddress) Result {
        defer shared.release(index);
        while (!shared.evict[index].load(.acquire)) {
            shared.io.sleep(.fromMilliseconds(1), .awake) catch |err|
                return .{ .worker = index, .failure = err };
        }
        return .{ .worker = index, .failure = null };
    }
};

const LiveSeed = struct {
    server: Io.net.Server,
    info_hash: [20]u8,
    data: []const u8,
    requested: [MultiSeed.piece_count]bool = @splat(false),

    fn run(self: *LiveSeed, io: Io) anyerror!void {
        const socket = try self.server.accept(io);
        defer socket.close(io);
        var frame: [wire.block_bytes_max + 13]u8 = undefined;
        var channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = socket, .timeout = .{ .duration = .{
                .clock = .awake,
                .raw = .fromSeconds(10),
            } } },
            .frame = &frame,
            .layout = .{
                .piece_count = MultiSeed.piece_count,
                .piece_length_bytes = wire.block_bytes_max,
                .last_piece_length_bytes = wire.block_bytes_max,
            },
        };
        _ = try channel.exchange_handshake_features(.{
            .reserved = @splat(0),
            .info_hash = self.info_hash,
            .peer_id = @splat(9),
        });
        const bits: [MultiSeed.piece_count / 8]u8 = @splat(0xff);
        try channel.send(.{ .bitfield = &bits });
        while (true) {
            const message = channel.receive() catch return;
            switch (message) {
                .interested => try channel.send(.unchoke),
                .request => |request| {
                    self.requested[request.piece_index] = true;
                    const offset = request.piece_index * wire.block_bytes_max + request.begin_bytes;
                    try channel.send(.{ .piece = .{
                        .piece_index = request.piece_index,
                        .begin_bytes = request.begin_bytes,
                        .block = self.data[offset..][0..request.length_bytes],
                    } });
                },
                else => {},
            }
        }
    }
};

test "swarm live pieces loopback: priority zero pieces are neither requested nor written" {
    const io = testing_io;
    const data = try std.testing.allocator.alloc(u8, MultiSeed.piece_count * wire.block_bytes_max);
    defer std.testing.allocator.free(data);
    for (data, 0..) |*byte, index| byte.* = @as(u8, @truncate((index *% 131) ^ (index >> 9))) | 1;
    var metadata: MultiTorrent = .{};
    const torrent = try metadata.parse(data);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const live = try TestLive.create();
    defer live.destroy();
    var priorities: [MultiSeed.piece_count]u8 = @splat(4);
    priorities[3] = 0;
    priorities[17] = 0;
    priorities[31] = 0;
    try live.live.pieces.set_priorities(io, &priorities);
    var seed: LiveSeed = .{
        .server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{}),
        .info_hash = torrent.info_hash,
        .data = data,
    };
    defer seed.server.deinit(io);
    var task = try io.concurrent(LiveSeed.run, .{ &seed, io });
    defer task.cancel(io) catch {};
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try transfer(io, torrent, .{
        .storage = .{ .single = file },
        .peers = &.{seed.server.socket.address},
        .peer_id = @splat(1),
        .deadline_ms = now_ms(io) + 20000,
        .peer_timeout_ms = 10000,
        .live = &live.live,
    }, workspace);
    task.cancel(io) catch {};
    const written = try std.testing.allocator.alloc(u8, data.len);
    defer std.testing.allocator.free(written);
    const length = try file.readPositionalAll(io, written, 0);
    @memset(written[length..], 0);
    for (0..MultiSeed.piece_count) |piece| {
        const range = written[piece * wire.block_bytes_max ..][0..wire.block_bytes_max];
        const expected = data[piece * wire.block_bytes_max ..][0..wire.block_bytes_max];
        const wanted = priorities[piece] != 0;
        try std.testing.expectEqual(wanted, seed.requested[piece]);
        try std.testing.expectEqual(wanted, piece_controls.has_verified(
            &live.live.verified,
            @intCast(piece),
        ));
        if (wanted) try std.testing.expectEqualSlices(u8, expected, range) else {
            try std.testing.expect(std.mem.allEqual(u8, range, 0));
        }
    }
}

test "swarm options: peer limits and trusted resume bitfields are validated" {
    try std.testing.expectError(error.InvalidPeerLimit, validate_scheduling(.{
        .storage = .{ .single = .stdin() },
        .peers = &.{},
        .peer_id = @splat(0),
        .deadline_ms = 0,
        .peer_timeout_ms = 1000,
        .peers_max = peers_inline_max + 1,
    }));
    try std.testing.expectError(error.InvalidPeerLimit, validate_scheduling(.{
        .storage = .{ .single = .stdin() },
        .peers = &.{},
        .peer_id = @splat(0),
        .deadline_ms = 0,
        .peer_timeout_ms = 1000,
        .peers_max = 0,
    }));
    try std.testing.expectEqualSlices(u8, &.{0xe0}, try trusted_bitfield(3, &.{0xe0}));
    try std.testing.expectError(error.InvalidResumeBitfield, trusted_bitfield(3, &.{0xf0}));
    try std.testing.expectError(error.InvalidResumeBitfield, trusted_bitfield(9, &.{0xff}));
    try std.testing.expectEqual(@as(usize, 0), (try trusted_bitfield(0, &.{})).len);
}

test "swarm resume: trusted verified pieces skip the storage rescan" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "zzzzzzzzzzzz");
    var progress: progress_module.Progress = .{};
    try transfer(io, fixture.shared.torrent, .{
        .storage = .{ .single = file },
        .peers = &.{},
        .peer_id = @splat(1),
        .deadline_ms = now_ms(io) + 1000,
        .peer_timeout_ms = 1000,
        .progress = &progress,
        .verified_pieces = &.{0xf0},
    }, fixture.workspace);
    try std.testing.expectEqual(@as(u8, 0xf0), fixture.workspace.verified[0]);
    try std.testing.expectEqual(@as(u64, 12), progress.snapshot().verified_bytes);
    try std.testing.expectError(error.InvalidResumeBitfield, transfer(io, fixture.shared.torrent, .{
        .storage = .{ .single = file },
        .peers = &.{},
        .peer_id = @splat(1),
        .deadline_ms = now_ms(io) + 1000,
        .peer_timeout_ms = 1000,
        .verified_pieces = &.{ 0xf0, 0 },
    }, fixture.workspace));
}

test {
    _ = incoming_peers;
    _ = @import("incoming_swarm_test.zig");
    _ = @import("dynamic_handover_test.zig");
    _ = choker_module;
    _ = rate_meter;
    _ = share_mode;
    _ = holepunch_module;
    _ = class_rates;
    _ = block_picker;
}

fn test_ordering_shared(workspace: *Workspace, options: Options) !Shared {
    @memset(&workspace.verified, 0);
    try workspace.availability.reset(8);
    try workspace.availability.bitfield(0, &.{0xff});
    try workspace.availability.bitfield(1, &.{0xf0});
    try workspace.picker.init_in_place(.{
        .piece_count = 8,
        .piece_length_bytes = 32768,
        .last_piece_length_bytes = 32768,
    });
    return .{
        .io = testing_io,
        .torrent = .{
            .source = &test_ordering_hashes,
            .files = &.{},
            .path_components = &.{},
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = 0, .end = test_ordering_hashes.len },
            .length_bytes = 8 * 32768,
            .piece_length_bytes = 32768,
            .info_hash = @splat(0),
        },
        .workspace = workspace,
        .scheduler = try Scheduler.init(8, &workspace.verified),
        .options = options,
    };
}

const test_ordering_hashes: [160]u8 = @splat(0);

fn test_ordering_options(io: Io) Options {
    return .{
        .storage = .{ .single = .stdin() },
        .peers = &.{},
        .peer_id = @splat(0),
        .deadline_ms = now_ms(io) + 1000,
        .peer_timeout_ms = 1000,
    };
}

test "swarm slots: a startup arena above 32 peers opens every slot its piece memory can hold" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    var shared = try test_ordering_shared(workspace, test_ordering_options(io));
    try shared.configure();
    try std.testing.expectEqual(@as(u8, download_peers.piece_slots_default), shared.slots_active);
    var arena = try download_peers.Arena.init(allocator, 96);
    defer arena.deinit(allocator);
    var options = test_ordering_options(io);
    options.peer_memory = arena;
    shared = try test_ordering_shared(workspace, options);
    try shared.configure();
    try std.testing.expectEqual(@as(u8, piece_slots_max), shared.slots_active);
    try std.testing.expectEqual(@as(usize, piece_slots_max), shared.scheduler.slots_len);
    try std.testing.expectEqual(@as(usize, 96), shared.transports_len());
    const picker = &shared.workspace.picker;
    try picker.begin_piece(piece_slots_max - 1, 3);
    try std.testing.expectError(error.InvalidSlotIndex, picker.begin_piece(piece_slots_max, 4));
    const memory = shared.piece_memory();
    try std.testing.expect(memory.len >= piece_slots_max * shared.torrent.piece_length_bytes);
    try std.testing.expect(@intFromPtr(memory.ptr) >= @intFromPtr(arena.bytes.ptr));
}

test "swarm picker: deadlines then stream urgency outrank partial pieces" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var options = test_ordering_options(io);
    options.piece_deadlines = &.{.{ .piece_index = 6, .deadline_ms = 5 }};
    var shared = try test_ordering_shared(workspace, options);
    try shared.configure();
    shared.prepare_pieces();
    var output: [2]block_picker.Block = undefined;
    const first = try shared.pick(0, .{ .offered = &.{0xff}, .output = &output });
    try std.testing.expectEqual(@as(usize, 2), first.blocks.len);
    for (first.blocks) |block| try std.testing.expectEqual(@as(u32, 6), block.piece_index);
    shared.options.piece_deadlines = &.{};
    var one: [1]block_picker.Block = undefined;
    const partial = try shared.pick(0, .{ .offered = &.{0xff}, .output = &one });
    try std.testing.expectEqual(@as(usize, 1), partial.blocks.len);
    const required = [_]u8{0x01};
    const urgent = [_]u8{0x00};
    shared.scheduler.required = &required;
    shared.scheduler.urgent = &urgent;
    var next: [1]block_picker.Block = undefined;
    const ranked = try shared.pick(1, .{ .offered = &.{0xff}, .output = &next });
    try std.testing.expectEqual(@as(u32, 7), ranked.blocks[0].piece_index);
    try std.testing.expect(partial.blocks[0].piece_index != 7);
}

test "swarm picker: sequential download claims the first missing piece despite rarity" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var options = test_ordering_options(io);
    options.sequential = true;
    var shared = try test_ordering_shared(workspace, options);
    try shared.configure();
    shared.prepare_pieces();
    var output: [4]block_picker.Block = undefined;
    const picked = try shared.pick(0, .{ .offered = &.{0xff}, .output = &output });
    try std.testing.expectEqual(@as(usize, 4), picked.blocks.len);
    try std.testing.expectEqual(@as(u32, 0), picked.blocks[0].piece_index);
    try std.testing.expectEqual(@as(u32, 1), picked.blocks[2].piece_index);
    try std.testing.expectError(error.TooManyDeadlines, validate_deadlines(
        &@as([block_picker.deadlines_max + 1]block_picker.Deadline, @splat(.{
            .piece_index = 0,
            .deadline_ms = 0,
        })),
        8,
    ));
    try std.testing.expectError(error.InvalidPieceIndex, validate_deadlines(
        &.{.{ .piece_index = 8, .deadline_ms = 0 }},
        8,
    ));
}

const TestLive = struct {
    live: stream_module.Live,
    priorities: [64]u8,
    availability: [64]u8,
    queue: [piece_slots_max]piece_controls.QueueEntry,
    deadlines: [8]piece_controls.Deadline,
    deadline_alerts: [8]bool,
    deadline_snapshot: [8]piece_controls.Deadline,

    fn create() !*TestLive {
        const self = try std.testing.allocator.create(TestLive);
        in_place.assign_defaults(stream_module.Live, &self.live);
        self.live.pieces.attach(.{
            .priorities = &self.priorities,
            .availability = &self.availability,
            .queue = &self.queue,
            .deadlines = &self.deadlines,
            .deadline_alerts = &self.deadline_alerts,
            .deadline_snapshot = &self.deadline_snapshot,
        });
        return self;
    }

    fn destroy(self: *TestLive) void {
        std.testing.allocator.destroy(self);
    }
};

fn test_live_shared(workspace: *Workspace, live: *TestLive) !Shared {
    var options = test_ordering_options(testing_io);
    options.live = &live.live;
    var shared = try test_ordering_shared(workspace, options);
    try shared.configure();
    shared.prepare_pieces();
    return shared;
}

fn test_pick_piece(shared: *Shared, worker: u8) !u32 {
    var output: [2]block_picker.Block = undefined;
    const picked = try shared.pick(worker, .{ .offered = &.{0xff}, .output = &output });
    try std.testing.expectEqual(@as(usize, 2), picked.blocks.len);
    try std.testing.expectEqual(picked.blocks[0].piece_index, picked.blocks[1].piece_index);
    return picked.blocks[0].piece_index;
}

test "swarm live pieces: priority zero pieces are never claimed and idle partials are reaped" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const live = try TestLive.create();
    defer live.destroy();
    var shared = try test_live_shared(workspace, live);
    const rare = try test_pick_piece(&shared, 0);
    try std.testing.expect(rare >= 4);
    try live.live.pieces.set_priorities(io, &.{ 4, 4, 4, 4, 0, 0, 0, 0 });
    for (0..2) |block| try shared.workspace.picker.abort(0, .{
        .piece_index = rare,
        .block_index = @intCast(block),
    });
    for (0..4) |_| try std.testing.expect(try test_pick_piece(&shared, 0) < 4);
    try std.testing.expectEqual(@as(u32, 4), shared.scheduler.target_count);
    try std.testing.expect(shared.workspace.picker.slot_index(rare) == null);
    var output: [2]block_picker.Block = undefined;
    const exhausted = try shared.pick(0, .{ .offered = &.{0x0f}, .output = &output });
    try std.testing.expectEqual(@as(usize, 0), exhausted.blocks.len);
    try live.live.pieces.reset_priorities(io);
    try std.testing.expect(try test_pick_piece(&shared, 0) >= 4);
    try std.testing.expectEqual(@as(u32, 8), shared.scheduler.target_count);
}

test "swarm resume: storage rescan publishes each verified piece before it returns" {
    const io = testing_io;
    var fixture: TestSwarm = .{ .workspace = undefined };
    try fixture.init(&test_pieces, &.{});
    defer fixture.deinit();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "data", .{ .read = true });
    defer file.close(io);
    try file.writeStreamingAll(io, "abcXXXghijkl");
    const live = try TestLive.create();
    defer live.destroy();
    var progress: progress_module.Progress = .{};
    const torrent = fixture.shared.torrent;
    progress.metadata(torrent.length_bytes, torrent.piece_count());
    try load_verified(io, torrent, .{
        .storage = .{ .single = file },
        .peers = &.{},
        .peer_id = @splat(1),
        .deadline_ms = now_ms(io) + 1000,
        .peer_timeout_ms = 1000,
        .progress = &progress,
        .live = &live.live,
    }, fixture.workspace, null);
    try std.testing.expectEqual(@as(u8, 0xb0), fixture.workspace.verified[0]);
    try std.testing.expectEqual(@as(u64, 9), progress.snapshot().verified_bytes);
    try std.testing.expectEqual(@as(u8, 0xb0), live.live.verified[0].load(.acquire));
}

test "swarm resume: unfinished blocks load from storage and are never requested again" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "partial", .{ .read = true });
    defer file.close(io);
    const block: [wire.block_bytes_max]u8 = @splat(0x5a);
    try file.writePositionalAll(io, &block, 3 * 32768 + wire.block_bytes_max);
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const live = try TestLive.create();
    defer live.destroy();
    try live.live.pieces.restore_unfinished(io, &.{
        .{ .piece = 3, .bitmask = "\x40" },
        .{ .piece = 5, .bitmask = "\xc0" },
        .{ .piece = 9, .bitmask = "\x80" },
    });
    var shared = try test_live_shared(workspace, live);
    shared.options.storage = .{ .single = file };
    try shared.capture_unfinished();
    try std.testing.expectEqual(@as(u8, 3), shared.unfinished_len);
    try shared.restore_unfinished();
    try std.testing.expectEqual(@as(u8, 0), shared.unfinished_len);
    try std.testing.expect(shared.workspace.picker.slot_index(5) == null);
    const slot: u8 = @intCast(shared.workspace.picker.slot_index(3).?);
    try std.testing.expectEqual(block_picker.BlockState.finished, shared.workspace.picker
        .block_state(.{ .piece_index = 3, .block_index = 1 }));
    try std.testing.expectEqualSlices(u8, &block, shared.slot_view(slot, 32768).block(1));
    try shared.sync_live(true);
    var queue: [piece_slots_max]piece_controls.QueueEntry = undefined;
    const entries = (try live.live.pieces.copy_queue(io, &queue)).?;
    try std.testing.expectEqual(@as(usize, 1), entries.len);
    var mask: [1]u8 = undefined;
    const exported = try piece_controls.unfinished_bitmask(&entries[0], &mask);
    try std.testing.expectEqualSlices(u8, "\x40", exported);
    var output: [4]block_picker.Block = undefined;
    const picked = try shared.pick(0, .{ .offered = &.{0x10}, .output = &output });
    try std.testing.expectEqual(@as(usize, 1), picked.blocks.len);
    try std.testing.expectEqual(@as(u32, 3), picked.blocks[0].piece_index);
    try std.testing.expectEqual(@as(u32, 0), picked.blocks[0].block_index);
}

test "swarm resume: only the blocks already in the file are exported and restored" {
    const io = testing_io;
    var stream: TestStream = undefined;
    try stream.init(&.{});
    defer stream.deinit();
    const shared = &stream.swarm.shared;
    const live = try TestLive.create();
    defer live.destroy();
    shared.options.live = &live.live;
    for (0..piece_stream.chunk_blocks_max + 4) |block|
        try std.testing.expect(!try stream.deliver(0, @intCast(block), false));
    var expected: [streamed_blocks_len / 8]u8 = @splat(0);
    @memset(expected[0 .. piece_stream.chunk_blocks_max / 8], 0xff);
    for (0..2) |_| {
        try shared.sync_live(true);
        var queue: [piece_slots_max]piece_controls.QueueEntry = undefined;
        const entries = (try live.live.pieces.copy_queue(io, &queue)).?;
        try std.testing.expectEqual(@as(usize, 1), entries.len);
        var mask: [streamed_blocks_len / 8]u8 = undefined;
        const exported = try piece_controls.unfinished_bitmask(&entries[0], &mask);
        try std.testing.expectEqualSlices(u8, &expected, exported);
        try shared.capture_unfinished();
        shared.prepare_pieces();
        try shared.restore_unfinished();
    }
    for (piece_stream.chunk_blocks_max..streamed_blocks_len) |index| {
        const block: u32 = @intCast(index);
        const completed = try stream.deliver(0, block, false);
        try std.testing.expectEqual(block + 1 == streamed_blocks_len, completed);
    }
    try stream.expect_stored();
}

test "swarm live pieces: sequential download toggles while pieces are in flight" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const live = try TestLive.create();
    defer live.destroy();
    var shared = try test_live_shared(workspace, live);
    shared.options.sequential = true;
    try std.testing.expect(try test_pick_piece(&shared, 0) >= 4);
    live.live.pieces.set_sequential(true);
    try std.testing.expectEqual(@as(u32, 0), try test_pick_piece(&shared, 0));
    try std.testing.expectEqual(@as(u32, 1), try test_pick_piece(&shared, 1));
    live.live.pieces.set_sequential(false);
    try std.testing.expect(try test_pick_piece(&shared, 0) >= 4);
}

test "swarm live pieces: a raised file comes first in a sequential download" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const live = try TestLive.create();
    defer live.destroy();
    var shared = try test_live_shared(workspace, live);
    live.live.pieces.set_sequential(true);
    try std.testing.expectEqual(@as(u32, 0), try test_pick_piece(&shared, 0));
    try live.live.pieces.set_priorities(io, &.{ 4, 4, 4, 4, 4, 7, 7, 4 });
    for ([_]u32{ 5, 6, 1, 2 }) |expected|
        try std.testing.expectEqual(expected, try test_pick_piece(&shared, 0));
}

test "swarm live pieces: pieces already started give way to a raised file" {
    const io = testing_io;
    for ([_]bool{ true, false }) |sequential| {
        const workspace = try std.testing.allocator.create(Workspace);
        defer std.testing.allocator.destroy(workspace);
        const live = try TestLive.create();
        defer live.destroy();
        var shared = try test_live_shared(workspace, live);
        live.live.pieces.set_sequential(sequential);
        try live.live.pieces.set_priorities(io, &.{ 4, 4, 4, 4, 4, 1, 1, 1 });
        var output: [10]block_picker.Block = undefined;
        const all = try shared.pick(0, .{ .offered = &.{0xff}, .output = &output });
        try std.testing.expectEqual(@as(usize, 10), all.blocks.len);
        for (all.blocks) |block| try std.testing.expect(block.piece_index < 5);
        shared.abort_blocks(0, all.blocks);
        try live.live.pieces.set_priorities(io, &.{ 4, 4, 4, 7, 4, 4, 7, 4 });
        const first = try test_pick_piece(&shared, 0);
        const second = try test_pick_piece(&shared, 0);
        try std.testing.expectEqual(@as(u32, 3), @min(first, second));
        try std.testing.expectEqual(@as(u32, 6), @max(first, second));
        const lowest = try test_pick_piece(&shared, 0);
        if (sequential) try std.testing.expectEqual(@as(u32, 0), lowest);
        try std.testing.expectEqual(@as(u32, 6), shared.workspace.picker.downloading_count());
    }
}

test "swarm live pieces: a raised file takes the place of a piece nobody has touched" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const live = try TestLive.create();
    defer live.destroy();
    var shared = try test_live_shared(workspace, live);
    shared.slots_active = 2;
    live.live.pieces.set_sequential(true);
    var output: [4]block_picker.Block = undefined;
    const all = try shared.pick(0, .{ .offered = &.{0xff}, .output = &output });
    try std.testing.expectEqual(@as(usize, 4), all.blocks.len);
    shared.abort_blocks(0, all.blocks[1..]);
    try live.live.pieces.set_priorities(io, &.{ 4, 4, 4, 4, 4, 4, 7, 4 });
    try std.testing.expectEqual(@as(u32, 6), try test_pick_piece(&shared, 0));
    try std.testing.expect(shared.workspace.picker.slot_index(0) != null);
    try std.testing.expect(shared.workspace.picker.slot_index(1) == null);
}

test "swarm live pieces: a deadline set mid-download is honored without restarting" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const live = try TestLive.create();
    defer live.destroy();
    var shared = try test_live_shared(workspace, live);
    shared.options.piece_deadlines = &.{.{ .piece_index = 5, .deadline_ms = 1 }};
    try std.testing.expect(try test_pick_piece(&shared, 0) != 5);
    try live.live.pieces.set_deadline(io, .{ .piece_index = 2, .deadline_ms = 5 }, false);
    try std.testing.expectEqual(@as(u32, 2), try test_pick_piece(&shared, 0));
    try live.live.pieces.set_deadline(io, .{ .piece_index = 1, .deadline_ms = 1 }, false);
    try std.testing.expectEqual(@as(u32, 1), try test_pick_piece(&shared, 1));
}

test "swarm live pieces: availability and the download queue are published at most each second" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    const live = try TestLive.create();
    defer live.destroy();
    var shared = try test_live_shared(workspace, live);
    const first = try test_pick_piece(&shared, 0);
    var counts: [64]u8 = undefined;
    const published = (try live.live.pieces.copy_availability(io, &counts)).?;
    try std.testing.expectEqualSlices(u8, &.{ 2, 2, 2, 2, 1, 1, 1, 1 }, published);
    var queue: [piece_slots_max]piece_controls.QueueEntry = undefined;
    const initial = (try live.live.pieces.copy_queue(io, &queue)).?;
    try std.testing.expectEqual(@as(usize, 0), initial.len);
    const second = try test_pick_piece(&shared, 1);
    try std.testing.expectEqual(@as(usize, 0), (try live.live.pieces.copy_queue(io, &queue)).?.len);
    try shared.sync_live_locked(true);
    const entries = (try live.live.pieces.copy_queue(io, &queue)).?;
    try std.testing.expectEqual(@as(usize, 2), entries.len);
    try std.testing.expectEqual(first, entries[0].piece_index);
    try std.testing.expectEqual(second, entries[1].piece_index);
    const states = [_]piece_controls.BlockState{ .requested, .requested };
    try std.testing.expectEqualSlices(piece_controls.BlockState, &states, entries[0].blocks());
    var mask: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try piece_controls.unfinished_bitmask(
        &entries[0],
        &mask,
    )).len);
}

fn test_many_files_torrent(
    files: []torrent_module.File,
    source: []const u8,
) torrent_module.Torrent {
    for (files, 0..) |*file, index| file.* = .{
        .length_bytes = 4,
        .path_components_start = @intCast(index),
        .path_components_count = 1,
    };
    return .{
        .source = source,
        .files = files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = @intCast(files.len * 20) },
        .length_bytes = files.len * 4,
        .piece_length_bytes = 4,
        .info_hash = @splat(0),
        .multi_file = true,
    };
}

test "swarm: an initial word set selects files past sixty four with and without a policy" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var files: [130]torrent_module.File = undefined;
    const source = try allocator.alloc(u8, files.len * 20);
    defer allocator.free(source);
    @memset(source, 0);
    const torrent = test_many_files_torrent(&files, source);
    const words = [_]u64{ 0, 1 << 6, 1 << 1 };
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    var options: Options = .{
        .selected_set = &words,
        .storage = .{ .single = .stdin() },
        .peers = &.{},
        .peer_id = @splat(0),
        .deadline_ms = 0,
        .peer_timeout_ms = 1000,
    };
    try validate_selection(torrent, options);
    const wanted = (try initial_wanted(torrent, options, workspace)).?;
    for (0..files.len) |piece| {
        const expected = piece == 70 or piece == 129;
        const bit = wanted[piece / 8] & (@as(u8, 0x80) >> @intCast(piece % 8)) != 0;
        try std.testing.expectEqual(expected, bit);
    }
    var memory = try file_policy.FilePolicyMemory.init(allocator, 256);
    defer memory.deinit(allocator);
    var policy = try file_policy.Controller.init_with_memory(memory);
    var policy_streams: file_policy.StreamStorage = undefined;
    policy.attach_streams(&policy_streams);
    options.policy = &policy;
    try prepare_stream_controller(io, torrent, options);
    try std.testing.expect(try initial_wanted(torrent, options, workspace) == null);
    try std.testing.expectEqual(@as(u32, 2), policy.snapshot(io).selected_count);
    var selected: [3]u64 = undefined;
    try std.testing.expectEqualSlices(u64, &words, try policy.copy_selected(io, &selected));
    options.policy = null;
    options.selected_files = 1;
    try std.testing.expectError(error.InvalidFileSelection, validate_selection(torrent, options));
    options.selected_files = null;
    options.selected_set = &.{ 0, 0, 1 << 2 };
    try std.testing.expectError(error.InvalidFileIndex, validate_selection(torrent, options));
    options.selected_set = &.{ 0, 1 };
    try std.testing.expectError(error.InvalidFileIndex, validate_selection(torrent, options));
}
