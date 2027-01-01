const std = @import("std");
const job_pool = @import("../io/job_pool.zig");
const builtin = @import("builtin");
const testing_module = @import("../io/testing.zig");
const testing_io = testing_module.io();
const SlowClock = testing_module.SlowClock;
const file_selection = @import("../torrent/selection.zig");
const in_place = @import("../io/in_place.zig");
const transport_attempt = @import("../net/transport_attempt.zig");
const transfer_rates = @import("transfer_rates.zig");
const upload_rates = @import("upload_rates.zig");
const seed_receive = @import("seed_receive.zig");
const seed_handoff = @import("seed_handoff.zig");
const download_peers = @import("download_peers.zig");
const piece_blocks = @import("piece_blocks.zig");
const bencode = @import("../bencode.zig");
const pex_module = @import("v2_pex.zig");
const pex_publish = @import("v2_pex_publish.zig");
const candidates_module = @import("peer_candidates.zig");
const utp_address = @import("../net/utp/address.zig");
const Io = std.Io;
const peer_hooks = @import("peer_hooks.zig");
const holepunch_hub = @import("holepunch_hub.zig");
const holepunch_module = @import("../peer/holepunch/root.zig");
const extension_module = @import("../peer/extension.zig");
const incoming_seed = @import("incoming_seed.zig");
const webseed = @import("../webseed/root.zig");
const transfer_deadline = @import("transfer_deadline.zig");
const torrent_module = @import("../torrent/metainfo_v2.zig");
const layout_module = @import("../torrent/v2_layout.zig");
const storage_module = @import("../storage/v2.zig");
const verified_files = @import("../storage/verified_files.zig");
const verified_storage = @import("../storage/v2_verified.zig");
const v2_piece = @import("../storage/v2_piece.zig");
const piece_stage = @import("../storage/piece_stage.zig");
const request_window = @import("../peer/request_window.zig");
const queue_latency = @import("../peer/queue_latency.zig");
const late_blocks = @import("late_blocks.zig");
const receive_pace = @import("receive_pace.zig");
const swarm_settings = @import("swarm_settings.zig");
const merkle = @import("../torrent/merkle.zig");
const files = @import("../storage/files.zig");
const tcp = @import("../net/tcp.zig");
const connect = @import("../net/tcp_deadline.zig");
const tcp_peer = @import("../net/tcp_peer.zig");
const mse = @import("../net/mse/root.zig");
const proxy = @import("../net/proxy/root.zig");
const ip_filter_module = @import("../net/ip_filter_controller.zig");
const utp = @import("../net/utp/stream.zig");
const wire = @import("../peer/message.zig");
const handshake = @import("../peer/handshake.zig");
const hash_wire = @import("../peer/hash.zig");
const hash_service = @import("../peer/hash_service.zig");
const metadata_service = @import("../peer/metadata_service.zig");
const state = @import("../peer/state.zig");
const peer_failure = @import("../net/peer_failure.zig");
const dial_control = @import("dial_control.zig");
const progress_module = @import("progress.zig");
const network_module = @import("seed_monitor.zig");
const stream_module = @import("stream.zig");
const v2_stream = @import("v2_stream.zig");
const v2_selection = @import("../torrent/v2_selection.zig");
const file_policy = @import("file_policy.zig");
const policy_module = @import("v2_policy.zig");
const discovery_work = @import("v2_discovery_work.zig");
const stream_plan = @import("stream_plan.zig");
const v2_swarm = @import("v2_swarm.zig");
const swarm_core = @import("swarm_core.zig");
const block_picker = @import("../torrent/block_picker.zig");
const class_rates = @import("class_rates.zig");
const peer_classes = @import("peer_classes.zig");
const choker_module = @import("choker.zig");
const rate_meter = @import("../peer/rate_meter.zig");
const incoming_tcp = @import("incoming_tcp.zig");
const tracker_exchange = @import("../peer/tracker_exchange.zig");
const TrackerExchange = @import("swarm.zig").TrackerExchange;
const local_failure = @import("swarm.zig").local_failure;

const refill_fraction = 8;
const refill_retry_ms = 5;
const queue_depth_cautious = 8;
const queue_depth_nearby = 128;
const nearby_ms_max = 5;
const held_bytes_nearby = 5 * 1024 * 1024;
const assisted_poll_ms = 1;
const engaged_poll_us = 100;
const pending_scan_interval_ms = 250;
const maintenance_wait_ms_max = 10;
const pending_close_ms = 1000;
pub const upload_requests_max = 64;
pub const upload_window_ms = 1000;
pub const hash_window_ms = 1000;
pub const peers_capacity = v2_swarm.peers_capacity;
pub const peers_default = v2_swarm.peers_default;
pub const peers_inline_max = download_peers.peers_inline_max;
pub const utp_transports_max = 8;
pub const haves_per_turn_max = 8;
pub const local_dont_have_id: u8 = 3;
pub const local_tex_id: u8 = 5;
const extended_header_bytes = 6;
const metadata_nodes_max = 32;
pub const tex_urls_per_send_max = 8;
const useful_timeout_ms_min = 3000;
pub const packets_max = 8388608;

comptime {
    std.debug.assert(utp_transports_max <= peers_capacity);
    std.debug.assert(peers_capacity < pex_publish.connections_max);
}

pub const PeerWorkspace = struct {
    available: [tcp.pieces_max / 8]u8,
    advertised: [tcp.pieces_max / 8]u8,
    claimable: [tcp.pieces_max / 8]u8,
    pending: [request_window.queue_depth_max]?state.Pending,
    incoming: [receive_pace.read_bytes_max]u8,
    outgoing: [hash_wire.frame_bytes_max]u8,
    read: [wire.block_bytes_max]u8,
    encryption: mse.duplex.Duplex,
};

pub const PeerSlot = struct {
    space: PeerWorkspace,
    connection: Connection,
};
const PeerLayout = download_peers.Layout(PeerSlot);

pub const Workspace = struct {
    candidates: candidates_module.Pool = .{},
    verified: [tcp.pieces_max / 8]u8,
    wanted: [tcp.pieces_max / 8]u8,
    required: [tcp.pieces_max / 8]u8,
    urgent: [tcp.pieces_max / 8]u8,
    priorities: [tcp.pieces_max]u8,
    live_priorities: [tcp.pieces_max]u8,
    live_explicit: bool = false,
    storage: storage_module.Workspace,
    proofs: hash_service.NativeWorkspace,
    peers: [peers_inline_max]PeerWorkspace,
    transports: [utp_transports_max]utp.Workspace,
    swarm: v2_swarm.Workspace,
    pe_support: tcp_peer.PeSupport = .{},
    holepunch: holepunch_hub.Hub = .{},
    pex: pex_publish.Registry = .{},

    pub fn scratch_piece(self: *Workspace) *[tcp.piece_bytes_max]u8 {
        return self.swarm.scratch_piece();
    }
};

pub const Options = struct {
    peer_filter: ?*ip_filter_module.Controller = null,
    encryption: mse.policy.Settings = .{},
    proxy: ?proxy.Config = null,
    webseeds: ?@import("swarm.zig").Webseeds = null,
    file_paths: ?*const @import("../storage/file_paths.zig").Mapping = null,

    pex_nodes: ?[]@import("../bencode.zig").Node = null,
    incoming_seed: ?*incoming_seed.Manager = null,
    discovery_info_hash: ?[20]u8 = null,
    policy: ?*file_policy.Controller = null,
    policy_timeout_ms: ?u32 = null,
    global_progress: ?*progress_module.Progress = null,
    work: ?*discovery_work.Work = null,
    transport: tcp.Transport = .tcp,
    transport_fallback: bool = false,
    address: Io.net.IpAddress,
    output_path: []const u8,
    timeout_ms: u32 = 30000,
    resume_existing: bool = false,
    progress: ?*progress_module.Progress = null,
    network: ?*network_module.Monitor = null,
    live: ?*stream_module.Live = null,
    peer_timeout_ms: ?u32 = null,
    peer_id: ?[20]u8 = null,
    selected_files: ?u64 = null,
    selected_set: ?[]const u64 = null,
    verified_pieces: ?[]const u8 = null,
    peers_max: u8 = peers_default,
    class_limiter: ?*class_rates.Limiter = null,
    choking: choker_module.Config = .{},
    piece_deadlines: []const block_picker.Deadline = &.{},
    sequential: bool = false,
    send_redundant_have: bool = true,
    request_queue_time_ms: u32 = request_window.request_queue_time_ms_default,
    max_out_request_queue: u32 = request_window.queue_depth_default,
    settings_live: ?swarm_settings.Subscription = null,
    client_version: extension_module.ClientVersion = .{},
    peer_pieces_max: u8 = v2_swarm.piece_slots_max,
    holepunch: ?@import("swarm.zig").Holepunch = null,
    utp_relay: ?*@import("../net/utp/multiplexer.zig").Multiplexer = null,
    utp_tuning: ?*@import("../net/utp/multiplexer.zig").TuningSource = null,
    alert_sink: ?*const @import("alerts.zig").Sink = null,
    peer_stats: ?*@import("peer_stats.zig").Table = null,
    storage: files.Tuning = .{},
    tracker_exchange: ?*TrackerExchange = null,
    priority_address: ?Io.net.IpAddress = null,
    share_mode: ?v2_swarm.ShareMode = null,
    pex: bool = true,
    upload_mode: ?*const std.atomic.Value(bool) = null,
    inbound: ?incoming_tcp.Inbound = null,
    allow_multiple_connections_per_ip: bool = true,
    handoff: ?*seed_handoff.Stash = null,
    ssl_route: ?@import("ssl_torrents.zig").PeerRoute = null,
    peer_memory: ?download_peers.Arena = null,
    jobs: ?*job_pool.Pool = null,
    bans: ?*@import("resume_controls.zig").Bans = null,
    dialing: ?dial_control.Dialing = null,
};

pub fn fetch(io: Io, torrent: torrent_module.Torrent, options: Options, scratch: *Workspace) !void {
    if (options.policy != null) return fetch_controlled(io, torrent, options, scratch);
    try validate_all(torrent, options, scratch);
    const selected_files = uncontrolled_bits(torrent, options) catch |err|
        return local_failure(err);
    const plan = v2_selection.Plan.init_native(torrent, .{
        .bits = selected_files orelse 0,
        .explicit = selected_files != null,
    }) catch |err| return local_failure(err);
    storage_module.validate_native(torrent) catch |err| return local_failure(err);
    const layout = layout_module.layout_for_native(torrent) catch |err|
        return local_failure(err);
    if (options.live) |live| live.publish_metadata_v2_selected(torrent, plan.files);
    const finish_ms = try transfer_deadline.finish_ms(.{
        .now_ms = now_ms(io),
        .timeout_ms = options.timeout_ms,
    });
    if (options.progress) |progress| progress.metadata(plan.length_bytes, plan.piece_count);
    if (options.live) |live| try live.wait_for_admission(io, finish_ms);
    const storage = storage_module.open_native(io, torrent, options.storage.apply(false, .{
        .path = options.output_path,
        .file_paths = options.file_paths,
        .resume_existing = options.resume_existing,
        .selected_files = selected_files,
        .output_opened = if (options.progress) |progress| &progress.output_opened else null,
    }), &scratch.storage) catch |err| return local_failure(err);
    defer if (options.live == null) storage.close(io);
    if (options.live) |live| live.publish_storage(storage);
    if (options.handoff) |stash| stash.reset();
    errdefer if (options.handoff) |stash| stash.close_stored(io);
    @memset(&scratch.verified, 0);
    const scope: ScanSelection = .{ .mask = plan.files };
    resume_scan(io, torrent, storage, options, scratch, finish_ms, scope) catch |err|
        return local_failure(err);
    if (try complete(torrent, scratch, plan.files)) {
        return finish_storage(io, .{
            .torrent = torrent,
            .storage = storage,
            .workspace = &scratch.storage,
            .finish_ms = finish_ms,
            .progress = options.progress,
        });
    }
    if (options.progress) |progress| progress.transferring();
    while (!try verified_files.settle(io, storage, verified_view(torrent, scratch))) {
        try check_deadline(io, finish_ms);
        try verified_files.wait_readers(io);
    }
    if (options.work) |work| try work.start(io, finish_ms);
    var peer_id: [20]u8 = undefined;
    if (options.peer_id) |provided| peer_id = provided else io.random(&peer_id);
    var connection: Connection = .{
        .io = io,
        .torrent = torrent,
        .options = options,
        .scratch = scratch,
        .finish_ms = finish_ms,
        .peer_id = peer_id,
        .layout = layout,
    };
    try connection.download(storage, plan.files);
    try finish_storage(io, .{
        .torrent = torrent,
        .storage = storage,
        .workspace = &scratch.storage,
        .finish_ms = finish_ms,
        .progress = options.progress,
    });
}

const WorkerResult = struct { failure: ?anyerror = null };
const PolicyEvent = union(enum) { done: WorkerResult, policy: void, expiry: void };
const PolicySelect = Io.Select(PolicyEvent);
const Controlled = struct {
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    scratch: *Workspace,
    storage: files.Storage,
    finish_ms: i64,
    peer_id: [20]u8,
    policy_state: policy_module.State = .{},
    streams: ?stream_plan.Plan = null,
    queue: ?*Io.Queue(PolicyEvent) = null,
    routed_inbound: ?incoming_tcp.Inbound = null,

    fn context(self: *Controlled) policy_module.Context {
        return .{
            .io = self.io,
            .torrent = self.torrent,
            .policy = self.options.policy.?,
            .storage = self.storage,
            .live = self.options.live,
            .progress = self.options.progress,
            .global_progress = self.options.global_progress,
            .verified = self.scratch.verified[0 .. (self.torrent.piece_count + 7) / 8],
            .wanted = &self.scratch.wanted,
            .priorities = &self.scratch.priorities,
            .piece = self.scratch.scratch_piece(),
            .state = &self.policy_state,
            .deadline_ms = self.finish_ms,
            .streams = if (self.streams) |*plan| plan else null,
            .attributes = &self.scratch.storage,
            .live_scratch = &self.scratch.live_priorities,
        };
    }

    fn notify(pointer: *anyopaque, io: Io) void {
        const self: *Controlled = @ptrCast(@alignCast(pointer));
        if (self.queue) |queue| queue.putOneUncancelable(io, .{ .policy = {} }) catch {};
    }

    fn worker(self: *Controlled) WorkerResult {
        self.transfer() catch |err| return .{ .failure = err };
        return .{};
    }

    fn transfer(self: *Controlled) !void {
        var connection: Connection = .{
            .io = self.io,
            .torrent = self.torrent,
            .options = self.options,
            .scratch = self.scratch,
            .finish_ms = self.finish_ms,
            .peer_id = self.peer_id,
            .layout = try layout_module.layout_for_native(self.torrent),
            .policy_context = self.context(),
        };
        const selected = if (self.torrent.files.len > file_selection.files_max)
            file_selection.all_selected
        else
            self.options.policy.?.snapshot(self.io).selected_files;
        try connection.download(self.storage, selected);
    }

    fn epoch(self: *Controlled) !void {
        try check_deadline(self.io, self.finish_ms);
        var events: [3]PolicyEvent = undefined;
        var select = PolicySelect.init(self.io, &events);
        self.queue = &select.queue;
        const policy = self.options.policy.?;
        defer {
            policy.detach(self.io, self);
            select.cancelDiscard();
            self.queue = null;
        }
        try policy.attach(self.io, .{ .context = self, .notify = notify });
        if (policy.external_error(self.io)) |failure| return failure;
        if (policy.snapshot(self.io).pending) return;
        const status = policy.stream_state(self.io);
        if (status.requested_revision != status.processed_revision or status.needs_flush) return;
        if (status.next_expiry_ms) |expires_ms| try select.concurrent(
            .expiry,
            wait_stream_expiry,
            .{ self.io, @min(expires_ms, self.finish_ms) },
        );
        try select.concurrent(.done, worker, .{self});
        switch (try select.await()) {
            .policy, .expiry => {},
            .done => |result| {
                const current = policy.stream_state(self.io);
                if (!policy.snapshot(self.io).pending and
                    current.requested_revision == current.processed_revision and
                    !current.needs_flush)
                {
                    if (result.failure) |failure| return failure;
                }
            },
        }
    }

    fn apply_work(self: *Controlled) !void {
        const policy = self.options.policy.?;
        const work = try policy.take_stream_work(self.io, now_ms(self.io)) orelse return;
        self.finish_ms = try transfer_deadline.finish_ms(.{
            .now_ms = now_ms(self.io),
            .timeout_ms = self.options.policy_timeout_ms orelse self.options.timeout_ms,
        });
        policy.deadline_ms.store(self.finish_ms, .release);
        self.context().apply_work(work) catch |err| {
            const status = policy.stream_state(self.io);
            if (status.processed_revision < work.stream.revision)
                try self.context().fail_work(work, err);
            return err;
        };
    }

    fn run(self: *Controlled) !void {
        const result = self.run_loop();
        const incoming_result: anyerror!void = if (self.options.incoming_seed) |incoming|
            incoming.stop_epoch(self.io)
        else {};
        result catch |err| {
            if (err == error.Canceled) try incoming_result;
            return err;
        };
        try incoming_result;
    }

    fn start_incoming(self: *Controlled, seeding: bool) !void {
        const incoming = self.options.incoming_seed orelse return;
        if (seeding) return incoming.start_epoch(self.io);
        const routed = try incoming.start_swarm_epoch(self.io) orelse return;
        self.options.inbound = routed;
    }

    fn stop_incoming(self: *Controlled) !void {
        self.options.inbound = self.routed_inbound;
        const incoming = self.options.incoming_seed orelse return;
        try incoming.stop_epoch(self.io);
    }

    fn run_loop(self: *Controlled) !void {
        const policy = self.options.policy.?;
        while (true) {
            try self.io.checkCancel();
            try self.stop_incoming();
            if (policy.external_error(self.io)) |failure| return failure;
            try self.apply_work();
            if (!try self.settle_files()) {
                try self.wait_file_readers();
                continue;
            }
            if (self.options.incoming_seed) |incoming| {
                try incoming.prepare_v2(
                    self.io,
                    self.torrent,
                    self.storage,
                    self.peer_id,
                    self.options.discovery_info_hash orelse self.torrent.info_hash[0..20].*,
                );
            }
            try self.context().refresh_live();
            const status = policy.stream_state(self.io);
            const finished = status.needs_flush or try self.context().remaining() == 0;
            try self.start_incoming(finished);
            if (finished) {
                if (self.options.work) |work| try work.maintain();
                try self.context().finish();
                const settled = policy.stream_state(self.io);
                if (settled.requested_revision != settled.processed_revision) continue;
                if (try self.context().remaining() == 0) {
                    try policy.wait_stream_change(self.io, settled.requested_revision);
                    continue;
                }
                try self.stop_incoming();
                try self.start_incoming(false);
            }
            if (self.options.progress) |progress| progress.transferring();
            if (self.options.global_progress) |progress| progress.transferring();
            if (self.options.work) |work| try work.start(self.io, self.finish_ms);
            self.epoch() catch |err| {
                if (err == error.WouldBlock and verified_files.refused(self.io, self.storage))
                    continue;
                return err;
            };
        }
    }

    fn settle_files(self: *Controlled) !bool {
        const verified = verified_view(self.torrent, self.scratch);
        return verified_files.settle(self.io, self.storage, verified);
    }

    fn wait_file_readers(self: *Controlled) !void {
        if (self.options.progress) |progress| progress.transferring();
        if (self.options.global_progress) |progress| progress.transferring();
        self.finish_ms = try transfer_deadline.finish_ms(.{
            .now_ms = now_ms(self.io),
            .timeout_ms = self.options.policy_timeout_ms orelse self.options.timeout_ms,
        });
        self.options.policy.?.deadline_ms.store(self.finish_ms, .release);
        try verified_files.wait_readers(self.io);
    }
};

fn verified_view(
    torrent: torrent_module.Torrent,
    scratch: *const Workspace,
) verified_files.Verified {
    return .{
        .bits = scratch.verified[0 .. (torrent.piece_count + 7) / 8],
        .layout = .{ .v2 = torrent.files },
    };
}

fn wait_stream_expiry(io: Io, expires_ms: i64) void {
    deadline(expires_ms).sleep(io) catch {};
}

fn fetch_controlled(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    scratch: *Workspace,
) !void {
    try validate_all(torrent, options, scratch);
    storage_module.validate_native(torrent) catch |err| return local_failure(err);
    const policy = options.policy.?;
    const selected = configure_controlled(io, torrent, options, policy) catch |err|
        return local_failure(err);
    if (options.live) |live| live.publish_metadata_v2_selected(torrent, selected);
    const admission_finish_ms = try transfer_deadline.finish_ms(.{
        .now_ms = now_ms(io),
        .timeout_ms = options.timeout_ms,
    });
    if (options.live) |live| try live.wait_for_admission(io, admission_finish_ms);
    const selected_set = storage_words(io, torrent, policy) catch |err|
        return local_failure(err);
    const storage = storage_module.open_native(io, torrent, options.storage.apply(false, .{
        .path = options.output_path,
        .file_paths = options.file_paths,
        .resume_existing = options.resume_existing,
        .dynamic_selection = true,
        .selected_files = if (torrent.files.len > file_selection.files_max) null else selected,
        .selected_set = selected_set,
        .output_opened = if (options.progress) |progress| &progress.output_opened else null,
    }), &scratch.storage) catch |err| return local_failure(err);
    defer if (options.live == null) storage.close(io);
    if (options.live) |live| live.publish_storage(storage);
    var controlled: Controlled = .{
        .io = io,
        .torrent = torrent,
        .options = options,
        .scratch = scratch,
        .storage = storage,
        .finish_ms = admission_finish_ms,
        .peer_id = options.peer_id orelse undefined,
        .routed_inbound = options.inbound,
    };
    if (options.peer_id == null) io.random(&controlled.peer_id);
    policy.deadline_ms.store(controlled.finish_ms, .release);
    @memset(&scratch.verified, 0);
    var scan = options;
    scan.resume_existing = true;
    scan.progress = null;
    resume_scan(
        io,
        torrent,
        storage,
        scan,
        scratch,
        controlled.finish_ms,
        .materialized,
    ) catch |err| return local_failure(err);
    const bitmap_length = (torrent.piece_count + 7) / 8;
    controlled.streams = try stream_plan.Plan.init(.{
        .piece_count = torrent.piece_count,
        .buffers = .{
            .wanted = scratch.wanted[0..bitmap_length],
            .required = scratch.required[0..bitmap_length],
            .urgent = scratch.urgent[0..bitmap_length],
            .verified = scratch.verified[0..bitmap_length],
        },
    });
    try controlled.context().initialize(selected);
    try controlled.run();
}

fn uncontrolled_bits(torrent: torrent_module.Torrent, options: Options) !?u64 {
    const words = options.selected_set orelse return options.selected_files;
    if (options.selected_files != null) return error.InvalidFileSelection;
    try file_selection.validate_words(torrent.files.len, words);
    if (torrent.files.len > file_selection.files_max) return error.FilePolicyRequired;
    return words[0];
}

fn configure_controlled(
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    policy: *file_policy.Controller,
) !u64 {
    if (options.selected_set) |words| {
        if (options.selected_files != null) return error.InvalidFileSelection;
        try file_selection.validate_words(torrent.files.len, words);
        try policy.configure_set(io, torrent.files.len, words);
    } else {
        const plan = try v2_selection.Plan.init_native(torrent, .{
            .bits = options.selected_files orelse 0,
            .explicit = options.selected_files != null,
        });
        try policy.configure(io, torrent.files.len, plan.files);
    }
    try policy.enable_streams(io, torrent.piece_count);
    return policy.snapshot(io).selected_files;
}

fn storage_words(
    io: Io,
    torrent: torrent_module.Torrent,
    policy: *file_policy.Controller,
) !?[]const u64 {
    if (torrent.files.len <= file_selection.files_max) return null;
    return try policy.copy_selected(io, policy.scratch_set());
}

fn validate_options(options: Options) !void {
    if (options.timeout_ms == 0) return error.InvalidTimeout;
    try download_peers.validate_limit(.{
        .peers_max = options.peers_max,
        .arena = options.peer_memory,
    });
    if (options.peer_pieces_max == 0 or options.peer_pieces_max > v2_swarm.piece_slots_max)
        return error.InvalidPeerLimit;
    _ = try request_window.queue_depth(.{
        .download_rate_bytes_s = null,
        .request_queue_time_ms = options.request_queue_time_ms,
        .depth_max = options.max_out_request_queue,
    });
    try options.choking.validate();
    if (options.piece_deadlines.len > block_picker.deadlines_max)
        return error.TooManyDeadlines;
    if (options.peer_timeout_ms) |value| {
        if (value == 0 or value > 60000) return error.InvalidTimeout;
    }
    if (options.webseeds) |sources| {
        if (!sources.metadata_authenticated) return error.MetadataNotAuthenticated;
        if (sources.catalog.count > webseed.catalog.capacity or
            sources.addresses.len < sources.catalog.count) return error.InvalidWebseedCatalog;
        if (sources.timeout_ms == 0 or sources.timeout_ms > 60000) return error.InvalidTimeout;
        try webseed.client.validate_route(sources.route);
    }
    if (options.address.getPort() == 0) {
        if (options.work == null and options.webseeds == null and options.inbound == null)
            return error.InvalidPort;
    } else if (options.transport == .utp) try utp_address.validate_peer(options.address);
    if (options.share_mode) |mode| {
        if (mode.ratio_target == 0) return error.InvalidShareTarget;
    }
}

fn validate_resume_bitfield(torrent: torrent_module.Torrent, options: Options) !void {
    const bits = options.verified_pieces orelse return;
    if (!options.resume_existing) return error.ResumeBitfieldRequiresResume;
    _ = try @import("seed.zig").trusted_bitfield(torrent.piece_count, bits);
}

fn validate_pex_buffers(
    torrent: torrent_module.Torrent,
    options: Options,
    scratch: *Workspace,
) !void {
    const nodes = options.pex_nodes orelse return;
    if (nodes.len < pex_module.nodes_min) return error.BufferTooSmall;
    const bytes = std.mem.sliceAsBytes(nodes[0..pex_module.nodes_min]);
    const sources = [_][]const u8{
        torrent.source,                                std.mem.sliceAsBytes(torrent.files),
        std.mem.sliceAsBytes(torrent.path_components), std.mem.asBytes(scratch),
    };
    for (sources) |source| if (buffers_overlap(bytes, source)) return error.OverlappingBuffers;
    if (options.work) |work| {
        if (buffers_overlap(bytes, std.mem.asBytes(work.source.workspace)))
            return error.OverlappingBuffers;
    }
}

fn reset_peers(scratch: *Workspace, options: Options) void {
    scratch.candidates = .{ .bans = options.bans };
    if (options.priority_address) |local| scratch.candidates.prioritize(local);
    scratch.pe_support = .{};
}

fn validate_all(torrent: torrent_module.Torrent, options: Options, scratch: *Workspace) !void {
    try validate_options(options);
    if (options.piece_deadlines.len != 0)
        try v2_swarm.validate_deadlines(options.piece_deadlines, torrent.piece_count);
    try validate_resume_bitfield(torrent, options);
    try validate_pex_buffers(torrent, options, scratch);
    reset_peers(scratch, options);
}

fn buffers_overlap(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const a = @intFromPtr(left.ptr);
    const b = @intFromPtr(right.ptr);
    return if (a <= b) b - a < left.len else a - b < right.len;
}

const Established = struct {
    remote_handshake: ?handshake.Handshake = null,
    local_reserved: [8]u8 = @splat(0),
    extensions_enabled: bool = false,
    transport: union(tcp.Transport) { tcp: tcp_peer.Connection, utp: UtpLink },
    protocol_v2: bool = true,
    inbound: ?incoming_tcp.Accepted = null,
    handed_off: bool = false,

    fn handoff_link(self: *const Established) ?seed_handoff.Link {
        if (self.inbound) |accepted| return .{ .routed = accepted };
        return switch (self.transport) {
            .tcp => |connection| .{ .tcp = connection },
            .utp => |utp_link| .{ .utp = .{
                .stream = utp_link.stream,
                .encryption = utp_link.encryption,
            } },
        };
    }

    fn channel(
        self: *Established,
        io: Io,
        timeout: Io.Timeout,
        idle_timeout_ms: ?u32,
        frame: []u8,
        layout: wire.Layout,
    ) tcp.Channel {
        var result: tcp.Channel = .{ .frame = frame, .layout = layout };
        switch (self.transport) {
            .tcp => |connection| {
                result.network = .{ .io = io, .stream = connection.stream, .timeout = timeout };
                result.ip_filter_lease = connection.filter_lease;
                result.encryption = connection.channel_encryption();
            },
            .utp => |*link| {
                result.utp = &link.stream;
                result.encryption = link.encryption;
            },
        }
        result.set_timeout(timeout);
        result.set_idle_timeout_ms(idle_timeout_ms);
        return result;
    }

    fn close(self: *Established, io: Io) void {
        if (self.handed_off) return;
        switch (self.transport) {
            .tcp => |*connection| connection.close(io),
            .utp => |*link| link.close(),
        }
    }

    fn abandon(self: *Established, io: Io) void {
        if (self.handed_off) return;
        switch (self.transport) {
            .tcp => |*connection| connection.close(io),
            .utp => |*link| link.abandon(),
        }
    }

    fn duplex(self: *const Established) ?*mse.duplex.Duplex {
        return switch (self.transport) {
            .tcp => |*connection| connection.channel_encryption(),
            .utp => |*link| link.encryption,
        };
    }

    fn encrypted(self: *const Established) bool {
        return self.duplex() != null;
    }

    fn handshake_failed(self: *const Established, io: Io, encryption: ?tcp_peer.Encryption) void {
        switch (self.transport) {
            .tcp => |*connection| connection.handshake_failed(io),
            .utp => |*link| tcp_peer.utp_handshake_failed(
                io,
                encryption,
                link.stream.address,
                if (link.encryption != null) .encrypted_handshake else .plaintext_handshake,
            ),
        }
    }
};

const UtpLink = struct {
    stream: utp.Stream,
    encryption: ?*mse.duplex.Duplex = null,

    fn close(self: *UtpLink) void {
        if (self.encryption) |duplex| duplex.clear();
        self.stream.deinit();
    }

    fn abandon(self: *UtpLink) void {
        if (self.encryption) |duplex| duplex.clear();
        self.stream.abandon();
    }
};

const Connection = struct {
    peer_finish_ms: ?i64 = null,
    unlimited_idle: bool = false,
    peer_revision: u64 = 0,
    current_candidate: ?u8 = null,
    protocol_ready: bool = false,
    established_transport: tcp.Transport = .tcp,
    policy_context: ?policy_module.Context = null,
    io: Io,
    torrent: torrent_module.Torrent,
    options: Options,
    scratch: *Workspace,
    finish_ms: i64,
    peer_id: [20]u8,
    layout: wire.Layout,
    worker: u8 = 0,
    shared: ?*v2_swarm.Shared = null,
    holepunched: bool = false,
    dial: ?holepunch_hub.Dial = null,
    holepunch_enabled: bool = false,

    fn hooks(self: Connection) peer_hooks.Hooks {
        return .{
            .alert_sink = self.options.alert_sink,
            .peer_stats = self.options.peer_stats,
            .bans = self.options.bans,
        };
    }

    fn handoff_stash(self: Connection) ?*seed_handoff.Stash {
        if (self.options.incoming_seed) |manager| return manager.handoff_stash();
        if (self.policy_context != null) return null;
        return self.options.handoff;
    }

    fn publication(self: Connection) ?*pex_publish.Registry {
        if (self.torrent.private_torrent) return null;
        if (self.worker == 0) if (self.options.incoming_seed) |incoming|
            if (incoming.pex) |registry| return registry;
        return &self.scratch.pex;
    }

    fn pex_registration(
        self: Connection,
        established: *const Established,
    ) ?pex_publish.Registration {
        const remote = established.remote_handshake orelse return null;
        return .{
            .address = self.options.address,
            .info_hash = remote.info_hash,
            .peer_id = remote.peer_id,
            .local_peer_id = self.peer_id,
            .private_torrent = self.torrent.private_torrent,
            .transport = std.meta.activeTag(established.transport),
            .outgoing = true,
            .encrypted = established.encrypted(),
        };
    }

    fn publication_index(self: Connection) u8 {
        if (self.worker == 0 and self.options.incoming_seed != null)
            return pex_publish.outgoing_index;
        return self.worker;
    }

    fn space(self: Connection) *PeerWorkspace {
        const arena = self.options.peer_memory orelse return &self.scratch.peers[self.worker];
        return &PeerLayout.peer(arena, self.worker).space;
    }

    fn claim_space(self: Connection) !void {
        const arena = self.options.peer_memory orelse return;
        _ = try PeerLayout.claim_peer(arena, self.worker);
    }

    fn claim_memory(self: Connection) bool {
        self.claim_space() catch return false;
        if (self.options.transport != .utp) return true;
        _ = self.claim_transport() catch return false;
        return true;
    }

    fn peer_bitmaps(self: Connection) ?[]@import("availability.zig").Bitmap {
        const arena = self.options.peer_memory orelse return null;
        return PeerLayout.bitmaps(arena);
    }

    fn piece_memory(self: Connection) piece_blocks.Memory {
        const arena = self.options.peer_memory orelse return .{ .bytes = &.{} };
        return arena.piece_memory(PeerLayout.pieces(arena));
    }

    fn claim_transport(self: Connection) !*utp.Workspace {
        const arena = self.options.peer_memory orelse
            return &self.scratch.transports[self.worker % utp_transports_max];
        return PeerLayout.claim_transport(arena, self.worker);
    }

    fn transports_len(self: Connection) u8 {
        const arena = self.options.peer_memory orelse return utp_transports_max;
        return arena.peers_count;
    }

    fn lock_pool(self: Connection) !void {
        if (self.shared) |shared| try shared.lock();
    }

    fn unlock_pool(self: Connection) void {
        if (self.shared) |shared| shared.unlock();
    }

    fn exchange_book(self: Connection) ?*TrackerExchange {
        if (self.torrent.private_torrent) return null;
        return self.options.tracker_exchange;
    }

    fn request_values(self: Connection) swarm_settings.LiveValues {
        const base: swarm_settings.LiveValues = .{
            .choking = self.options.choking,
            .request_queue_time_ms = self.options.request_queue_time_ms,
            .max_out_request_queue = self.options.max_out_request_queue,
            .send_redundant_have = self.options.send_redundant_have,
        };
        const subscription = self.options.settings_live orelse return base;
        return subscription.current(self.io, base);
    }

    fn create_transfer(
        self: Connection,
        storage: files.Storage,
        selected_files: u64,
        established: *Established,
    ) !Transfer {
        const requests = self.request_values();
        return .{
            .uploads = upload_rates.Queue.init(
                self.io,
                if (self.options.live) |live| live.rate_scope else null,
            ),
            .rate_gate = .{
                .io = self.io,
                .scope = if (self.options.live) |live| live.rate_scope else null,
            },
            .policy_context = self.policy_context,
            .network = self.options.network,
            .protocol_v2 = established.protocol_v2,
            .extensions_enabled = established.extensions_enabled,
            .publication = self.publication(),
            .publication_index = self.publication_index(),
            .publication_registration = self.pex_registration(established),
            .pex_nodes = self.options.pex_nodes,
            .pex_enabled = self.options.pex,
            .tracker_exchange = self.exchange_book(),
            .shared = self.shared,
            .worker = self.worker,
            .space = self.space(),
            .send_redundant_have = requests.send_redundant_have,
            .request_queue_time_ms = requests.request_queue_time_ms,
            .max_out_request_queue = requests.max_out_request_queue,
            .candidate_index = self.current_candidate,
            .peer_revision = self.peer_revision,
            .strict_utp = self.options.transport == .utp and !self.options.transport_fallback,
            .selected_files = selected_files,
            .packet_limit = try packet_limit(self.torrent, selected_files),
            .io = self.io,
            .torrent = self.torrent,
            .storage = storage,
            .scratch = self.scratch,
            .finish_ms = self.finish_ms,
            .unlimited_idle = self.unlimited_idle,
            .initial_finish_ms = try self.initial_data_finish_ms(
                std.meta.activeTag(established.transport),
            ),
            .progress = self.options.progress,
            .live = self.options.live,
            .channel = established.channel(
                self.io,
                deadline(self.finish_ms),
                self.options.peer_timeout_ms,
                &self.space().outgoing,
                self.layout,
            ),
            .peer = try state.Peer.init(
                self.layout,
                &self.space().available,
                self.space().pending[0..request_window.queue_depth_initial],
            ),
            .handoff = self.handoff_stash(),
            .established = established,
            .address = self.options.address,
        };
    }

    fn download(self: *Connection, storage: files.Storage, selected: u64) !void {
        while (true) {
            self.download_epoch(storage, selected) catch |err| {
                if (err == error.WebseedsChanged) continue;
                return err;
            };
            return;
        }
    }

    fn piece_wanted(self: *const Connection, index: u32, selected: u64) !bool {
        if (self.scratch.live_explicit and index < self.torrent.piece_count and
            self.scratch.live_priorities[index] == 0) return false;
        if (self.policy_context != null and self.torrent.files.len > file_selection.files_max) {
            if (index >= self.torrent.piece_count) return error.InvalidPieceIndex;
            return self.scratch.priorities[index] != 0;
        }
        return v2_selection.piece_wanted_validated(self.torrent, index, selected);
    }

    fn complete_selected(self: *const Connection, selected: u64) !bool {
        for (0..self.torrent.piece_count) |index| {
            if (!try self.piece_wanted(@intCast(index), selected)) continue;
            if (!has(&self.scratch.verified, @intCast(index))) return false;
        }
        return true;
    }

    fn webseeds_changed(self: *const Connection) bool {
        const sources = self.options.webseeds orelse return false;
        const owner = sources.owner orelse return false;
        return owner.pending();
    }

    fn download_epoch(self: *Connection, storage: files.Storage, selected: u64) !void {
        if (self.options.webseeds) |sources| {
            _ = sources.refresh(self.io);
            try self.download_webseeds(storage, selected);
            if (try self.complete_selected(selected)) return;
            if (self.options.address.getPort() == 0 and self.options.work == null)
                return error.WebseedUnavailable;
        }
        try self.scratch.candidates.restart();
        self.scratch.pex = .{};
        self.reset_holepunch();
        var shared = try self.create_shared(storage, selected);
        if (self.options.dialing) |dialing| shared.boost.remaining = dialing.connect_boost;
        try shared.open_stages();
        defer shared.close_stages();
        try shared.restore_unfinished();
        defer shared.publish_live();
        self.shared = &shared;
        defer self.shared = null;
        if (try shared.complete()) return;
        shared.open_verifying(self.options.jobs);
        defer shared.close_verifying();
        var swarm: SwarmRun = .{ .primary = self };
        return swarm.run(storage, selected);
    }

    fn holepunch_allowed(self: Connection) bool {
        const settings = self.options.holepunch orelse return false;
        if (settings.multiplexer == null and settings.self_endpoints.len == 0) return false;
        if (self.torrent.private_torrent or self.options.proxy != null) return false;
        if (self.options.pex_nodes == null or self.options.ssl_route != null) return false;
        return self.options.transport == .utp or self.options.transport_fallback;
    }

    fn reset_holepunch(self: *Connection) void {
        const enabled = self.holepunch_allowed();
        self.holepunch_enabled = enabled;
        const settings = self.options.holepunch orelse @import("swarm.zig").Holepunch{};
        self.scratch.holepunch.reset(enabled, .{
            .self_endpoints = settings.self_endpoints,
            .accept_unsolicited_connect = settings.accept_unsolicited_connect and
                settings.multiplexer != null,
        });
    }

    fn holepunch_multiplexer(self: Connection) ?*@import("../net/utp/multiplexer.zig").Multiplexer {
        if (!self.holepunch_enabled) return null;
        const settings = self.options.holepunch orelse return null;
        return settings.multiplexer;
    }

    fn take_dial(self: *Connection) !bool {
        if (self.holepunch_multiplexer() == null) return false;
        const dial = self.scratch.holepunch.take_dial(self.io) orelse return false;
        const claimed = self.claim_dial(dial.address) catch |err| {
            self.scratch.holepunch.dial_finished(self.io, dial.address);
            return err;
        };
        if (!claimed) {
            self.scratch.holepunch.dial_finished(self.io, dial.address);
            return false;
        }
        self.options.address = dial.address;
        self.dial = dial;
        self.holepunched = true;
        if (self.shared) |shared| _ = shared.active_sessions.fetchAdd(1, .acq_rel);
        return true;
    }

    fn claim_dial(self: *Connection, address: Io.net.IpAddress) !bool {
        if (self.options.peer_filter) |filter| if (!filter.allows(self.io, address)) return false;
        try self.lock_pool();
        defer self.unlock_pool();
        const pool = &self.scratch.candidates;
        const index = try admit_discovered(pool, address) orelse return false;
        const status = pool.records[index].status;
        if (status == .banned or status == .active) return false;
        try pool.activate(index);
        self.current_candidate = index;
        return true;
    }

    fn finish_dial(self: *Connection) void {
        const dial = self.dial orelse return;
        self.scratch.holepunch.dial_finished(self.io, dial.address);
        self.dial = null;
        self.holepunched = false;
    }

    fn create_shared(self: *Connection, storage: files.Storage, selected: u64) !v2_swarm.Shared {
        const count = self.torrent.piece_count;
        if (self.policy_context == null) try fill_priorities(self.torrent, self.scratch, selected);
        const streams = if (self.policy_context) |context| context.streams else null;
        return v2_swarm.Shared.init(.{
            .io = self.io,
            .torrent = self.torrent,
            .storage = storage,
            .workspace = &self.scratch.swarm,
            .peer_bitmaps = self.peer_bitmaps(),
            .piece_memory = self.piece_memory(),
            .piece_slots_target = download_peers.piece_slots_target(self.options.peer_memory),
            .candidates = &self.scratch.candidates,
            .verified = self.scratch.verified[0..v2_swarm.bitmap_length(count)],
            .priorities = self.scratch.priorities[0..count],
            .finish_ms = self.finish_ms,
            .seed = random_seed(self.io),
            .config = .{
                .peers_max = self.effective_peers_max(),
                .sequential = self.options.sequential,
                .peer_pieces_max = self.options.peer_pieces_max,
                .piece_deadlines = self.options.piece_deadlines,
                .choking = self.options.choking,
                .send_redundant_have = self.options.send_redundant_have,
                .settings_live = self.options.settings_live,
                .live = self.options.live,
                .progress = self.options.progress,
                .policy_context = self.policy_context,
                .required = if (streams) |plan| plan.buffers.required else null,
                .urgent = if (streams) |plan| plan.buffers.urgent else null,
                .hooks = self.hooks(),
                .share_mode = self.options.share_mode,
                .upload_mode = self.options.upload_mode,
                .local_peer_id = self.peer_id,
                .allow_multiple_connections_per_ip = self.options.allow_multiple_connections_per_ip,
            },
        });
    }

    fn effective_peers_max(self: Connection) u8 {
        const limit = self.options.peers_max;
        if (self.options.transport == .utp or self.options.transport_fallback)
            return @min(limit, self.transports_len());
        return limit;
    }

    fn download_primary(self: *Connection, storage: files.Storage, selected: u64) !void {
        var failure: ?anyerror = null;
        while (true) {
            self.protocol_ready = false;
            self.download_peer(storage, selected) catch |err| {
                self.finish_candidate();
                if (session_scope(err) == .transfer) return err;
                failure = preferred_peer_failure(failure, .{
                    .failure = err,
                    .protocol_ready = self.protocol_ready,
                });
                if (try self.shared.?.complete()) return;
                if (!try self.next_peer()) return failure orelse err;
                continue;
            };
            self.finish_candidate();
            return;
        }
    }

    fn expired_failure(failure: anyerror) anyerror {
        return if (failure == error.PeerTimeout) error.Timeout else failure;
    }

    fn exhausted_failure(self: *const Connection, failure: anyerror) anyerror {
        if (now_ms(self.io) >= self.finish_ms) return failure;
        return peer_failure.peer_budget_failure(failure);
    }

    fn helper(self: Connection, worker: u8) Connection {
        var result = self;
        result.worker = worker;
        result.current_candidate = null;
        result.peer_finish_ms = null;
        result.protocol_ready = false;
        result.unlimited_idle = false;
        return result;
    }

    fn helper_loop(self: *Connection, swarm: *SwarmRun) !void {
        const shared = self.shared orelse return error.InvalidSwarmState;
        const storage = swarm.storage;
        const selected = swarm.selected;
        while (!try shared.complete()) {
            if (try self.take_inbound()) |accepted| {
                swarm.engage(shared);
                defer swarm.rest();
                try self.inbound_session(shared, storage, selected, accepted);
                continue;
            }
            if (try self.take_dial()) {
                swarm.engage(shared);
                defer swarm.rest();
                defer self.finish_dial();
                try self.helper_session(shared, storage, selected);
                continue;
            }
            switch (try self.next_queued(true)) {
                .taken => {
                    swarm.engage(shared);
                    defer swarm.rest();
                    try self.helper_session(shared, storage, selected);
                    continue;
                },
                .limited => {},
                .empty => if (try self.discover_candidate(shared)) continue,
            }
            const current_ms = now_ms(self.io);
            if (current_ms >= self.finish_ms) return;
            const wait_ms = @min(self.finish_ms - current_ms, swarm.idle_poll_ms());
            try self.io.sleep(.fromMilliseconds(wait_ms), .awake);
        }
    }

    fn helper_session(
        self: *Connection,
        shared: *v2_swarm.Shared,
        storage: files.Storage,
        selected: u64,
    ) !void {
        defer _ = shared.active_sessions.fetchSub(1, .acq_rel);
        self.protocol_ready = false;
        self.download_peer(storage, selected) catch |err| {
            self.finish_candidate();
            if (session_scope(err) == .transfer) return err;
            return;
        };
        self.finish_candidate();
    }

    fn discover_candidate(self: *Connection, shared: *v2_swarm.Shared) !bool {
        if (shared.work_exhausted.load(.acquire)) return false;
        _ = shared.active_sessions.fetchAdd(1, .acq_rel);
        defer _ = shared.active_sessions.fetchSub(1, .acq_rel);
        switch (try self.next_discovered()) {
            .address => |address| try self.admit_address(address),
            .waiting => return self.requeue_known(),
            .exhausted => return false,
        }
        return true;
    }

    fn next_discovered(self: *Connection) !discovery_work.Next {
        const work = self.options.work orelse {
            const live = self.options.live orelse return .exhausted;
            return if (live.keep_discovering) .waiting else .exhausted;
        };
        const shared = self.shared orelse return work.next_address(self.io, self.finish_ms);
        if (!shared.work_mutex.tryLock()) return .waiting;
        defer shared.work_mutex.unlock(self.io);
        if (shared.work_exhausted.load(.acquire)) return .exhausted;
        if (self.worker != 0) shared.helper_asks_since_ms.store(now_ms(self.io), .release);
        defer shared.helper_asks_since_ms.store(std.math.maxInt(i64), .release);
        const next = try work.next_address(self.io, self.finish_ms);
        if (next == .exhausted) shared.work_exhausted.store(true, .release);
        return next;
    }

    fn admit_address(self: *Connection, address: Io.net.IpAddress) !void {
        try self.lock_pool();
        defer self.unlock_pool();
        _ = try admit_discovered(&self.scratch.candidates, address);
    }

    fn next_queued(self: *Connection, session: bool) !Queued {
        try self.lock_pool();
        defer self.unlock_pool();
        const filter: IpFilter = .{ .shared = self.shared, .worker = self.worker };
        while (self.scratch.candidates.next_allowed(filter)) |entry| {
            const record = self.scratch.candidates.records[entry.index];
            if (self.options.transport == .utp and !self.options.transport_fallback and
                record.source != null and
                record.flags & 0x04 == 0)
            {
                self.scratch.candidates.skip_transport(entry.index);
                continue;
            }
            if (!self.claim_memory()) {
                self.scratch.candidates.requeue(entry.index);
                return .empty;
            }
            if (!self.dial_granted()) {
                self.scratch.candidates.requeue(entry.index);
                return .limited;
            }
            self.current_candidate = entry.index;
            self.options.address = entry.address;
            if (session) {
                if (self.shared) |shared| _ = shared.active_sessions.fetchAdd(1, .acq_rel);
            }
            return .taken;
        }
        return .empty;
    }

    fn dial_granted(self: *Connection) bool {
        const dialing = self.options.dialing orelse return true;
        const clock_ms = now_ms(self.io);
        const shared = self.shared orelse return dialing.control.take(self.io, clock_ms);
        return shared.boost.grant(dialing.control, self.io, clock_ms);
    }

    fn download_webseeds(self: *Connection, storage: files.Storage, selected: u64) !void {
        const sources = self.options.webseeds orelse return;
        if (sources.connections_max == 0) return;
        _ = sources.refresh(self.io);
        try self.load_live_table();
        defer self.scratch.live_explicit = false;
        for (0..sources.catalog.count) |source_index| {
            if (sources.catalog.disabled[source_index]) continue;
            self.download_webseed(storage, selected, @intCast(source_index)) catch |err| {
                if (!webseed.adapter.source_failure(err)) return err;
                continue;
            };
            if (try self.complete_selected(selected)) return;
        }
    }

    fn load_live_table(self: *Connection) !void {
        self.scratch.live_explicit = false;
        const live = self.options.live orelse return;
        const table = try live.pieces.explicit_priorities(self.io, &self.scratch.live_priorities);
        self.scratch.live_explicit = table.len == self.torrent.piece_count and table.len != 0;
    }

    fn download_webseed(
        self: *Connection,
        storage: files.Storage,
        selected: u64,
        source_index: u32,
    ) !void {
        const sources = self.options.webseeds orelse return;
        for (0..self.torrent.piece_count) |piece_index| {
            const index: u32 = @intCast(piece_index);
            if (has(&self.scratch.verified, index) or
                !try self.piece_wanted(index, selected)) continue;
            try self.check_webseed_policy();
            const finish_ms = try transfer_deadline.operation_finish_ms(.{
                .now_ms = now_ms(self.io),
                .finish_ms = self.finish_ms,
                .timeout_ms = sources.timeout_ms,
            });
            try webseed.adapter.download_v2(
                self.io,
                self.torrent,
                sources.catalog,
                sources.stage,
                .{
                    .source_index = source_index,
                    .piece_index = index,
                    .options = .{
                        .address = sources.addresses[source_index],
                        .route = sources.route,
                        .proxy = if (sources.route == .direct) self.options.proxy else null,
                        .metadata_authenticated = sources.metadata_authenticated,
                        .tls_root_der = sources.tls_root_der,
                        .deadline = deadline(finish_ms).deadline,
                    },
                },
                sources.workspace,
            );
            if (!sources.stage.ready()) return error.StageNotVerified;
            try self.check_webseed_policy();
            if (has(&self.scratch.verified, index)) continue;
            const info = try layout_module.info_native(self.torrent, index);
            try sources.stage.commit(storage, info.storage_offset_bytes, self.finish_ms);
            var stored = verified_view(self.torrent, self.scratch);
            stored.publishing = index;
            verified_files.share(self.io, storage, .{
                .offset_bytes = info.storage_offset_bytes,
                .length_bytes = info.length_bytes,
            }, stored);
            mark(&self.scratch.verified, index);
            if (self.options.live) |live| try live.mark_downloaded(self.io, index);
            if (self.policy_context) |context| {
                try context.count_piece(index);
            } else if (self.options.progress) |progress| progress.written(info.length_bytes);
        }
    }

    fn check_webseed_policy(self: *Connection) !void {
        try check_deadline(self.io, self.finish_ms);
        if (self.options.policy) |policy| {
            if (policy.external_error(self.io)) |failure| return failure;
            if (policy.snapshot(self.io).pending) return error.Canceled;
            const status = policy.stream_state(self.io);
            if (status.requested_revision != status.processed_revision or status.needs_flush)
                return error.Canceled;
        }
    }

    fn finish_candidate(self: *Connection) void {
        if (self.shared) |shared| shared.lock_uncancelable();
        defer if (self.shared) |shared| shared.unlock();
        if (self.current_candidate) |index| {
            self.scratch.candidates.record_failure(index, now_ms(self.io));
            self.scratch.candidates.finish(index);
        }
        self.current_candidate = null;
    }

    fn download_peer(self: *Connection, storage: files.Storage, selected: u64) !void {
        try self.select_peer();
        const configured = self.options.peer_timeout_ms;
        defer self.options.peer_timeout_ms = configured;
        try self.configure_peer_budget(configured);
        self.download_peer_transport(storage, selected) catch |err| {
            if (!self.options.transport_fallback or !self.protocol_ready or
                self.established_transport != self.options.transport or
                !peer_failure.transport_retryable(err))
                return err;
            try check_deadline(self.io, self.finish_ms);
            try self.configure_alternate_budget(configured);
            var fallback = self.alternate_transport();
            defer self.peer_revision = fallback.peer_revision;
            return fallback.download_peer_transport(storage, selected);
        };
    }

    fn download_peer_transport(self: *Connection, storage: files.Storage, selected: u64) !void {
        if (self.shared) |shared| shared.mark_connecting(self.worker);
        defer if (self.shared) |shared| shared.clear_connecting(self.worker);
        var established = self.open() catch |err| {
            self.hooks().filtered(self.io, self.options.address, err);
            if (self.holepunch_enabled and self.dial == null and
                self.options.transport == .utp and session_scope(err) == .peer)
                self.scratch.holepunch.connect_failed(self.io, self.options.address);
            return err;
        };
        self.established_transport = std.meta.activeTag(established.transport);
        self.protocol_ready = true;
        defer established.close(self.io);
        defer if (self.options.network) |monitor| monitor.disconnected();
        if (self.worker == 0) if (self.options.work) |work| {
            work.preferred = self.options.address;
        };
        try self.run_established(storage, selected, &established, .outgoing);
    }

    fn take_inbound(self: *Connection) !?incoming_tcp.Accepted {
        const inbound = self.options.inbound orelse return null;
        return inbound.queue.take(self.io, inbound.ticket) catch |err| {
            if (err == error.Canceled) return err;
            return null;
        };
    }

    fn inbound_session(
        self: *Connection,
        shared: *v2_swarm.Shared,
        storage: files.Storage,
        selected: u64,
        accepted: incoming_tcp.Accepted,
    ) !void {
        _ = shared.active_sessions.fetchAdd(1, .acq_rel);
        defer _ = shared.active_sessions.fetchSub(1, .acq_rel);
        self.protocol_ready = false;
        self.download_inbound(storage, selected, accepted) catch |err| {
            self.finish_candidate();
            if (session_scope(err) == .transfer) return err;
            return;
        };
        self.finish_candidate();
    }

    fn download_inbound(
        self: *Connection,
        storage: files.Storage,
        selected: u64,
        accepted: incoming_tcp.Accepted,
    ) !void {
        var handed_off = false;
        defer if (!handed_off) accepted.close(self.io);
        if (!proxy.exposure(self.options.proxy).incoming_peers) return error.ProxyExposureDenied;
        const address = accepted.stream.socket.address;
        const origin = if (accepted.remote_override) |value| value.address else null;
        if (origin) |real| if (self.scratch.candidates.refused(real)) return error.IpAddressBanned;
        try self.admit_inbound(address);
        self.options.address = address;
        const configured = self.options.peer_timeout_ms;
        defer self.options.peer_timeout_ms = configured;
        try self.configure_peer_budget(configured);
        var established = try self.accept_inbound(accepted);
        established.inbound = accepted;
        self.established_transport = .tcp;
        self.protocol_ready = true;
        if (self.options.network) |monitor| try monitor.connected();
        defer if (self.options.network) |monitor| monitor.disconnected();
        defer handed_off = established.handed_off;
        try self.run_established(storage, selected, &established, .incoming);
    }

    fn admit_inbound(self: *Connection, address: Io.net.IpAddress) !void {
        try self.lock_pool();
        defer self.unlock_pool();
        const admission = try self.scratch.candidates.admit_incoming(address);
        self.current_candidate = admission.index;
    }

    fn accept_inbound(self: *Connection, accepted: incoming_tcp.Accepted) !Established {
        try self.claim_space();
        var established: Established = .{ .transport = .{ .tcp = .{
            .stream = accepted.stream,
            .filter_lease = accepted.filter_lease,
            .encryption = accepted.channel_encryption(),
        } } };
        const timeout = try self.handshake_timeout(self.options.peer_timeout_ms);
        var channel = established.channel(
            self.io,
            timeout,
            self.options.peer_timeout_ms,
            &self.space().outgoing,
            self.layout,
        );
        channel.handshake_prefix = accepted.prefix;
        var reserved: [8]u8 = @splat(0);
        reserved[7] = 0x04;
        const enabled = self.options.pex_nodes != null and !self.torrent.private_torrent;
        if (enabled) reserved[5] = 0x10;
        const truncated = self.torrent.info_hash[0..20].*;
        const remote = try channel.accept_handshake(.{
            .reserved = reserved,
            .info_hash = truncated,
            .peer_id = self.peer_id,
        }, if (self.torrent.hybrid) |hybrid| hybrid.info_hash else null);
        if (std.mem.eql(u8, &remote.peer_id, &self.peer_id)) return error.PeerIdMismatch;
        established.remote_handshake = remote;
        established.local_reserved = reserved;
        established.protocol_v2 = std.mem.eql(u8, &remote.info_hash, &truncated);
        established.extensions_enabled = enabled and
            handshake.supports_extensions(remote.reserved);
        if (established.extensions_enabled) {
            var output: [256]u8 = undefined;
            const hello = try connection_hello(self.*, &output);
            try channel.send(.{ .extended = .{ .id = 0, .payload = hello } });
        }
        return established;
    }

    fn run_established(
        self: *Connection,
        storage: files.Storage,
        selected: u64,
        established: *Established,
        direction: v2_swarm.Direction,
    ) !void {
        var active = try self.create_transfer(storage, selected, established);
        active.incoming = direction == .incoming;
        if (active.publication_registration) |*registration|
            registration.outgoing = direction == .outgoing;
        try self.configure_transfer(&active, established);
        defer if (self.shared) |shared| shared.release_worker(self.worker);
        defer self.finish_transfer(&active);
        defer active.cleanup();
        if (self.shared) |shared| if (established.remote_handshake) |remote| {
            if (!try shared.identified_at(
                self.worker,
                remote.peer_id,
                direction,
                self.options.address,
            )) return error.DuplicateConnection;
        };
        self.connect_stats(&active, established, direction);
        if (established.extensions_enabled) active.hub = self.shared_hub();
        if (active.hub) |hub| hub.connected(self.io, self.worker, self.options.address);
        defer if (active.hub) |hub| hub.disconnected(self.io, self.worker);
        active.download() catch |err| {
            const failure = active.session_failure(err);
            active.stats.disconnect(self.io, failure);
            return failure;
        };
        active.stats.disconnect(self.io, null);
    }

    fn shared_hub(self: Connection) ?*holepunch_hub.Hub {
        if (!self.holepunch_enabled) return null;
        return &self.scratch.holepunch;
    }

    fn connect_stats(
        self: Connection,
        active: *Transfer,
        established: *const Established,
        direction: v2_swarm.Direction,
    ) void {
        const encryption = established.duplex();
        active.hooks = self.hooks();
        active.stats.connect(self.io, active.hooks, .{
            .endpoint = self.options.address,
            .utp = established.transport == .utp,
            .outgoing = direction == .outgoing,
            .encrypted = encryption != null,
            .rc4 = if (encryption) |duplex| duplex.mode == .rc4 else false,
            .holepunched = self.holepunched,
        });
        const remote = established.remote_handshake orelse return;
        active.stats.identify(self.io, &remote.peer_id, "");
    }

    fn configure_transfer(self: Connection, active: *Transfer, established: *Established) !void {
        if (established.remote_handshake) |remote| {
            try active.peer.negotiate_fast(.{
                .local = established.local_reserved,
                .remote = remote.reserved,
            });
        }
        active.channel.fast_enabled = active.peer.fast_enabled;
        if (self.shared) |shared| try shared.connect_worker(self.worker, self.current_candidate);
        const limiter = self.options.class_limiter orelse return;
        const transport: peer_classes.Transport = switch (established.transport) {
            .tcp => .tcp,
            .utp => .utp,
        };
        const effective = limiter.resolve(self.io, self.options.address, transport);
        const scope: class_rates.Scope = .{ .limiter = limiter, .mask = effective.mask };
        active.rate_gate.class = scope;
        active.rate_gate.io = self.io;
        active.uploads.gate.class = scope;
        active.uploads.gate.io = self.io;
        if (self.shared) |shared| shared.set_bypass(self.worker, effective.ignore_unchoke_slots);
    }

    fn finish_transfer(self: *Connection, active: *const Transfer) void {
        self.peer_revision = active.peer_revision;
        if (active.downloaded_total_bytes != 0) self.forget_failures();
        if (active.initial_finish_ms == null or self.peer_finish_ms == null)
            self.peer_finish_ms = active.initial_finish_ms;
    }

    fn forget_failures(self: *Connection) void {
        const index = self.current_candidate orelse return;
        if (self.shared) |shared| shared.lock_uncancelable();
        defer if (self.shared) |shared| shared.unlock();
        self.scratch.candidates.records[index].fail_count = 0;
    }

    fn configure_alternate_budget(self: *Connection, configured_ms: ?u32) !void {
        const previous = self.peer_finish_ms;
        try self.configure_peer_budget(configured_ms);
        if (previous) |finish|
            self.peer_finish_ms = @min(finish, self.peer_finish_ms orelse finish);
    }

    fn configure_peer_budget(self: *Connection, configured_ms: ?u32) !void {
        self.peer_finish_ms = null;
        self.unlimited_idle = configured_ms == null;
        self.options.peer_timeout_ms = configured_ms;
        const pending = if (self.options.work) |work| work.pending_addresses() else &.{};
        const alternatives = count: {
            try self.lock_pool();
            defer self.unlock_pool();
            break :count try self.scratch.candidates.pending_count(.{
                .direct = pending,
                .utp_only = self.options.transport == .utp and !self.options.transport_fallback,
            });
        };
        if (alternatives == 0) return;
        const current_ms = now_ms(self.io);
        const finish = try transfer_deadline.candidate_finish_ms(.{
            .now_ms = current_ms,
            .finish_ms = self.finish_ms,
            .timeout_ms = @max(configured_ms orelse 60000, useful_timeout_ms_min),
            .alternatives = alternatives,
        });
        self.peer_finish_ms = finish;
        const budget_ms = try transfer_deadline.remaining_ms(.{
            .now_ms = current_ms,
            .finish_ms = finish,
        });
        self.options.peer_timeout_ms = @min(configured_ms orelse 60000, budget_ms);
    }

    fn initial_data_finish_ms(self: Connection, transport: tcp.Transport) !?i64 {
        const finish = self.peer_finish_ms orelse return null;
        if (!self.options.transport_fallback or transport != self.options.transport) return finish;
        const initial = try transport_attempt.timeout(self.io, deadline(finish), .initial);
        return std.math.cast(i64, initial.deadline.raw.toMilliseconds()) orelse error.TimerOverflow;
    }

    fn receive_live_peers(self: *Connection) !void {
        try receive_live_candidates(.{
            .io = self.io,
            .live = self.options.live,
            .revision = &self.peer_revision,
            .candidates = &self.scratch.candidates,
            .shared = self.shared,
        });
    }

    fn next_peer(self: *Connection) !bool {
        if (self.worker == 0) if (self.options.work) |work| {
            work.preferred = null;
        };
        while (true) {
            if (!try self.wait_allowed()) return false;
            try self.receive_live_peers();
            switch (try self.next_queued(false)) {
                .taken => return true,
                .limited => {
                    try self.wait_peers();
                    continue;
                },
                .empty => {},
            }
            switch (try self.next_discovered()) {
                .address => |address| try self.admit_address(address),
                .waiting => if (!try self.requeue_known()) try self.wait_peers(),
                .exhausted => return false,
            }
        }
    }

    fn wait_peers(self: *Connection) !void {
        const current_ms = now_ms(self.io);
        if (current_ms >= self.finish_ms) return error.Timeout;
        try self.io.sleep(.fromMilliseconds(@min(self.finish_ms - current_ms, 25)), .awake);
    }

    fn requeue_known(self: *Connection) !bool {
        try self.lock_pool();
        defer self.unlock_pool();
        return self.scratch.candidates.requeue_due(now_ms(self.io));
    }

    fn wait_allowed(self: *Connection) !bool {
        const shared = self.shared orelse return true;
        while (self.worker >= shared.peers_allowed()) {
            if (try shared.complete()) return false;
            const current_ms = now_ms(self.io);
            if (current_ms >= self.finish_ms) return error.Timeout;
            try self.io.sleep(.fromMilliseconds(@min(self.finish_ms - current_ms, 25)), .awake);
        }
        return true;
    }

    fn open(self: *Connection) !Established {
        try self.select_peer();
        if (self.options.live == null) return self.open_current();
        return self.open_live();
    }

    fn open_live(self: *Connection) !Established {
        var opening: Opening = .{ .connection = self.* };
        var future = try self.io.concurrent(Opening.run, .{&opening});
        var handed_out = false;
        defer if (!handed_out) opening.discard(&future);
        const configured_ms = if (self.unlimited_idle) null else self.options.peer_timeout_ms;
        while (!opening.done.isSet()) {
            try check_deadline(self.io, self.finish_ms);
            if (self.shared) |shared| if (shared.evicted(self.worker)) return error.PeerEvicted;
            const revision = self.peer_revision;
            try self.receive_live_peers();
            if (revision != self.peer_revision) {
                try self.configure_alternate_budget(configured_ms);
            }
            const current_ms = now_ms(self.io);
            const finish_ms = @min(self.finish_ms, self.peer_finish_ms orelse self.finish_ms);
            if (current_ms >= finish_ms) {
                const established = future.cancel(self.io) catch |err|
                    return if (err == error.Canceled) error.Timeout else err;
                handed_out = true;
                return established;
            }
            opening.done.waitTimeout(self.io, deadline(@min(
                finish_ms,
                current_ms +| seed_receive.poll_ms,
            ))) catch |err| {
                if (err != error.Timeout) return err;
            };
        }
        const established = try future.await(self.io);
        handed_out = true;
        return established;
    }

    fn select_peer(self: *Connection) !void {
        if (self.options.address.getPort() == 0) {
            if (self.options.work) |work| {
                if (work.preferred) |address| self.options.address = address;
            }
        }
        try self.claim_direct();
        if (self.current_candidate == null and !try self.next_peer()) return error.NoPeers;
    }

    fn claim_direct(self: *Connection) !void {
        if (self.current_candidate != null or self.options.address.getPort() == 0) return;
        try self.lock_pool();
        defer self.unlock_pool();
        const pool = &self.scratch.candidates;
        const index = try admit_discovered(pool, self.options.address) orelse return;
        const status = pool.records[index].status;
        if (status == .banned or status == .active) return;
        if (!self.dial_granted()) {
            pool.records[index].status = .queued;
            return;
        }
        try pool.activate(index);
        self.current_candidate = index;
    }

    fn open_current(self: Connection) !Established {
        return self.open_transport() catch |err| {
            if (!self.options.transport_fallback or self.options.ssl_route != null) return err;
            if (!peer_failure.transport_retryable(err)) return err;
            try check_deadline(self.io, self.finish_ms);
            const fallback = self.alternate_transport();
            return fallback.open_transport();
        };
    }

    fn alternate_transport(self: Connection) Connection {
        var fallback = self;
        fallback.options.transport = if (self.options.transport == .tcp) .utp else .tcp;
        fallback.options.transport_fallback = false;
        fallback.options.peer_timeout_ms = self.options.peer_timeout_ms orelse 3000;
        return fallback;
    }

    fn open_transport(self: Connection) !Established {
        return self.attempt(self.torrent.info_hash[0..20].*, false) catch |err| {
            const hybrid = self.torrent.hybrid orelse return err;
            if (!handshake_fallback(err)) return err;
            try check_deadline(self.io, self.finish_ms);
            return self.attempt(hybrid.info_hash, true);
        };
    }

    fn attempt(self: Connection, info_hash: [20]u8, upgrade: bool) !Established {
        return self.attempt_inner(info_hash, upgrade) catch |err| {
            if (self.options.network) |monitor| {
                if (session_scope(err) == .peer) monitor.peer_failed(self.io) catch {};
            }
            return err;
        };
    }

    fn attempt_inner(self: Connection, info_hash: [20]u8, upgrade: bool) !Established {
        try self.claim_space();
        try check_deadline(self.io, self.finish_ms);
        if (self.options.transport == .utp) if (self.options.peer_filter) |filter|
            try filter.require_peer(self.io, self.options.address);
        if (self.options.transport == .utp)
            try @import("swarm.zig").require_utp_dial(self.options.proxy, self.options.utp_relay);
        const handshake_ms: ?u32 = if (self.options.transport_fallback)
            self.options.peer_timeout_ms orelse 3000
        else if (self.options.transport == .utp)
            self.options.peer_timeout_ms orelse 60000
        else
            self.options.peer_timeout_ms;
        const timeout = try self.handshake_timeout(handshake_ms);
        if (self.options.ssl_route) |route| return self.attempt_ssl(route, .{
            .info_hash = info_hash,
            .upgrade = upgrade,
            .timeout = timeout,
        });
        if (self.options.network) |monitor| try monitor.connected();
        errdefer if (self.options.network) |monitor| monitor.disconnected();
        const encryption = tcp_peer.encryption_for(
            self.options.encryption,
            info_hash,
            &self.space().encryption,
            &self.scratch.pe_support,
        );
        var established: Established = .{ .transport = switch (self.options.transport) {
            .tcp => .{ .tcp = try tcp_peer.Connection.open(self.io, .{
                .address = self.options.address,
                .timeout = timeout,
                .peer_filter = self.options.peer_filter,
                .encryption = encryption,
                .proxy = self.options.proxy,
            }) },
            .utp => .{ .utp = try self.open_utp(timeout, encryption) },
        } };
        errdefer established.abandon(self.io);
        const channel = established.channel(
            self.io,
            timeout,
            self.options.peer_timeout_ms,
            &self.space().outgoing,
            self.layout,
        );
        errdefer finish_best_effort(self.io, channel, self.finish_ms);
        const remote = self.exchange_features(channel, info_hash, upgrade) catch |err| {
            established.handshake_failed(self.io, encryption);
            return err;
        };
        established.remote_handshake = remote.handshake;
        established.local_reserved = remote.local_reserved;
        established.protocol_v2 = remote.protocol_v2;
        established.extensions_enabled = remote.extensions_enabled;
        return established;
    }

    const SslAttempt = struct { info_hash: [20]u8, upgrade: bool, timeout: Io.Timeout };

    fn attempt_ssl(
        self: Connection,
        route: @import("ssl_torrents.zig").PeerRoute,
        ssl: SslAttempt,
    ) !Established {
        var established: Established = .{ .transport = .{ .tcp = try route.connect(self.io, .{
            .address = self.options.address,
            .timeout = ssl.timeout,
            .peer_filter = self.options.peer_filter,
        }) } };
        errdefer established.close(self.io);
        if (self.options.network) |monitor| try monitor.connected();
        errdefer if (self.options.network) |monitor| monitor.disconnected();
        const channel = established.channel(
            self.io,
            ssl.timeout,
            self.options.peer_timeout_ms,
            &self.space().outgoing,
            self.layout,
        );
        errdefer finish_best_effort(self.io, channel, self.finish_ms);
        const remote = try self.exchange_features(channel, ssl.info_hash, ssl.upgrade);
        established.remote_handshake = remote.handshake;
        established.local_reserved = remote.local_reserved;
        established.protocol_v2 = remote.protocol_v2;
        established.extensions_enabled = remote.extensions_enabled;
        return established;
    }

    fn handshake_timeout(self: Connection, limit_ms: ?u32) !Io.Timeout {
        const finish = self.peer_finish_ms orelse self.finish_ms;
        const bounded = tcp.bounded_timeout(self.io, deadline(finish), limit_ms);
        if (self.peer_finish_ms != null and self.options.transport_fallback)
            return transport_attempt.timeout(self.io, bounded, .initial);
        return bounded;
    }

    fn open_utp(self: Connection, timeout: Io.Timeout, encryption: ?tcp_peer.Encryption) !UtpLink {
        var link: UtpLink = .{ .stream = try self.connect_utp(timeout) };
        const outcome = tcp_peer.secure_utp(self.io, &link.stream, .{
            .encryption = encryption,
            .address = self.options.address,
            .timeout = timeout,
        }) catch |err| {
            link.stream.abandon();
            return err;
        };
        switch (outcome) {
            .plaintext => {},
            .encrypted => |duplex| link.encryption = duplex,
            .retry_plaintext => {
                link.stream.abandon();
                link.stream = try self.connect_utp(timeout);
            },
        }
        return link;
    }

    fn connect_utp(self: Connection, timeout: Io.Timeout) !utp.Stream {
        const bounded = tcp.bounded_timeout(self.io, timeout, 60000);
        const initial_ns = (try utp.timeout_finish_ns(self.io, bounded)) orelse
            return error.InvalidTimeout;
        const global_ns = @as(i96, self.finish_ms) * std.time.ns_per_ms;
        if (initial_ns < 0 or global_ns < 0) return error.Timeout;
        const global_us = std.math.cast(u64, @divTrunc(global_ns, 1000)) orelse
            return error.TimerOverflow;
        const initial_us = std.math.cast(u64, @divTrunc(initial_ns, 1000)) orelse
            return error.TimerOverflow;
        const transport = try self.claim_transport();
        if (self.options.utp_relay) |relay| {
            return self.connect_shared(relay, initial_us, global_us, transport);
        }
        if (self.holepunch_multiplexer()) |multiplexer| {
            if (self.dial) |dial| return self.dial_utp(multiplexer, dial, transport);
            if (self.connect_shared(multiplexer, initial_us, global_us, transport)) |stream| {
                return stream;
            } else |err| {
                if (err != error.UtpMuxFull and err != error.UtpAddressFamilyMismatch) return err;
            }
        }
        return utp.Stream.connect(self.io, .{
            .address = self.options.address,
            .timeout_ms = self.options.peer_timeout_ms orelse 60000,
            .finish_us = initial_us,
            .connection_finish_us = global_us,
            .tuning_source = self.options.utp_tuning,
        }, transport);
    }

    fn connect_shared(
        self: Connection,
        multiplexer: *@import("../net/utp/multiplexer.zig").Multiplexer,
        initial_us: u64,
        global_us: u64,
        transport: *utp.Workspace,
    ) !utp.Stream {
        const now_us = try holepunch_module.transport.awake_now_us(self.io);
        if (initial_us <= now_us) return error.Timeout;
        const connect_ms: u32 = @intCast(@min((initial_us - now_us) / 1000 + 1, 60000));
        const handle = try holepunch_module.transport.reserve(self.io, multiplexer, .{
            .endpoint = self.options.address,
            .finish_us = global_us,
            .timeout_ms = connect_ms,
        });
        return utp.Stream.connect_multiplexer(self.io, handle, .{
            .timeout_ms = connect_ms,
            .finish_us = global_us,
        }, transport);
    }

    fn dial_utp(
        self: Connection,
        multiplexer: *@import("../net/utp/multiplexer.zig").Multiplexer,
        dial: holepunch_hub.Dial,
        transport: *utp.Workspace,
    ) !utp.Stream {
        const plan = try holepunch_module.transport.plan(.{
            .endpoint = dial.address,
            .relay_id = 0,
            .deadline_ms = dial.deadline_ms,
            .role = dial.role,
        }, try holepunch_module.transport.awake_now_us(self.io));
        return holepunch_module.transport.dial(self.io, multiplexer, plan, transport);
    }

    fn exchange(self: Connection, channel: tcp.Channel, info_hash: [20]u8, upgrade: bool) !bool {
        return (try self.exchange_features(channel, info_hash, upgrade)).protocol_v2;
    }

    fn exchange_features(
        self: Connection,
        channel: tcp.Channel,
        info_hash: [20]u8,
        upgrade: bool,
    ) !struct {
        protocol_v2: bool,
        extensions_enabled: bool,
        handshake: handshake.Handshake,
        local_reserved: [8]u8,
    } {
        var reserved: [8]u8 = @splat(0);
        if (upgrade) reserved[7] = 0x10;
        reserved[7] |= 0x04;
        const enabled = self.options.pex_nodes != null and !self.torrent.private_torrent;
        if (enabled) reserved[5] = 0x10;
        var bytes: [handshake.handshake_bytes_len]u8 = undefined;
        try channel.write_all(try handshake.encode_handshake(.{
            .reserved = reserved,
            .info_hash = info_hash,
            .peer_id = self.peer_id,
        }, &bytes));
        try channel.read_all(&bytes);
        const remote = try handshake.decode_handshake_either(
            &bytes,
            .{ .info_hash = info_hash },
            if (upgrade) self.torrent.info_hash[0..20].* else null,
        );
        const extensions_enabled = enabled and
            handshake.supports_extensions(remote.handshake.reserved);
        if (extensions_enabled) {
            var output: [256]u8 = undefined;
            const hello = try connection_hello(self, &output);
            try channel.send(.{ .extended = .{ .id = 0, .payload = hello } });
        }
        return .{
            .handshake = remote.handshake,
            .protocol_v2 = !upgrade or std.mem.eql(
                u8,
                &remote.handshake.info_hash,
                self.torrent.info_hash[0..20],
            ),
            .extensions_enabled = extensions_enabled,
            .local_reserved = reserved,
        };
    }
};

fn connection_hello(self: Connection, output: []u8) ![]const u8 {
    const source = metadata_source(self.torrent);
    return extension_module.encode_handshake(.{
        .metadata_id = if (source == null) 0 else metadata_service.local_id,
        .metadata_size = if (source) |bytes| @intCast(bytes.len) else null,
        .listen_port = if (self.options.incoming_seed) |incoming|
            incoming.tcp_listen_port()
        else
            null,
        .pex_id = if (self.options.pex) pex_module.local_id else 0,
        .dont_have_id = local_dont_have_id,
        .tex_id = if (self.options.tracker_exchange != null) local_tex_id else 0,
        .holepunch_id = if (self.holepunch_enabled) holepunch_hub.local_id else 0,
        .request_queue_max = if (self.options.live != null) upload_rates.requests_max else null,
        .upload_only = if (self.options.upload_mode) |flag| flag.load(.acquire) else false,
        .client_version = self.options.client_version.text(),
    }, output);
}

fn metadata_source(torrent: torrent_module.Torrent) ?[]const u8 {
    if (torrent.private_torrent) return null;
    const info = torrent.info;
    if (info.start >= info.end or info.end > torrent.source.len) return null;
    const source = torrent.source[info.start..info.end];
    return if (source.len > metadata_service.metadata_bytes_limit) null else source;
}

const Queued = enum { taken, limited, empty };

const IpFilter = struct {
    shared: ?*v2_swarm.Shared,
    worker: u8,

    pub fn allows(self: IpFilter, address: Io.net.IpAddress) bool {
        const shared = self.shared orelse return true;
        return !shared.ip_busy(self.worker, address);
    }
};

const reserve_poll_ms = 5;
const asking_helper_ms = 250;

const SwarmRun = struct {
    primary: *Connection,
    template: Connection = undefined,
    storage: files.Storage = undefined,
    selected: u64 = 0,
    next_helper: u8 = 1,
    helpers_idle: std.atomic.Value(u32) = .init(0),
    helpers: [peers_inline_max]Connection = undefined,
    workers: Io.Group = .init,
    primary_done: Io.Event = .unset,
    primary_failure: ?anyerror = null,
    running: std.atomic.Value(u32) = .init(0),

    fn run(self: *SwarmRun, storage: files.Storage, selected: u64) !void {
        const io = self.primary.io;
        const shared = self.primary.shared orelse return error.InvalidSwarmState;
        defer self.stop();
        try self.primary.claim_direct();
        self.template = self.primary.*;
        self.storage = storage;
        self.selected = selected;
        _ = self.running.fetchAdd(1, .acq_rel);
        self.workers.concurrent(io, run_primary, .{ self, storage, selected }) catch |err| {
            _ = self.running.fetchSub(1, .acq_rel);
            return err;
        };
        try self.wait(shared);
        if (self.primary.handoff_stash() != null) return self.settle();
        try self.finish_engaged(shared);
    }

    fn helper_wanted(self: *const SwarmRun, shared: *const v2_swarm.Shared) bool {
        if (self.next_helper >= shared.config.peers_max) return false;
        const asks_since_ms = shared.helper_asks_since_ms.load(.acquire);
        const asking = now_ms(self.primary.io) -| asks_since_ms >= asking_helper_ms;
        return self.helpers_idle.load(.acquire) -| @intFromBool(asking) == 0;
    }

    fn start_wanted(self: *SwarmRun, shared: *v2_swarm.Shared) !bool {
        while (self.helper_wanted(shared)) : (self.next_helper += 1) {
            if (!try self.start_helper(self.next_helper)) return false;
        }
        return true;
    }

    fn helper_slot(self: *SwarmRun, index: u8) !*Connection {
        const arena = self.primary.options.peer_memory orelse return &self.helpers[index];
        return PeerLayout.claim_field(arena, index, .connection);
    }

    fn start_helper(self: *SwarmRun, index: u8) !bool {
        const connection = self.helper_slot(index) catch return false;
        connection.* = self.template.helper(index);
        _ = self.running.fetchAdd(1, .acq_rel);
        _ = self.helpers_idle.fetchAdd(1, .acq_rel);
        self.workers.concurrent(self.primary.io, run_helper, .{ self, connection }) catch |err| {
            _ = self.helpers_idle.fetchSub(1, .acq_rel);
            _ = self.running.fetchSub(1, .acq_rel);
            if (err == error.ConcurrencyUnavailable) return false;
            return err;
        };
        return true;
    }

    fn engage(self: *SwarmRun, shared: *v2_swarm.Shared) void {
        if (self.helpers_idle.fetchSub(1, .acq_rel) == 1) shared.settled.set(self.primary.io);
    }

    fn rest(self: *SwarmRun) void {
        _ = self.helpers_idle.fetchAdd(1, .acq_rel);
    }

    fn idle_poll_ms(self: *const SwarmRun) i64 {
        const alone = self.helpers_idle.load(.acquire) <= 1;
        return if (alone) reserve_poll_ms else seed_receive.poll_ms;
    }

    fn settle(self: *SwarmRun) !void {
        const io = self.primary.io;
        const finish_ms = now_ms(io) + seed_handoff.settle_ms_max + seed_receive.poll_ms;
        while (self.running.load(.acquire) != 0) {
            const current_ms = now_ms(io);
            if (current_ms >= finish_ms) return;
            try io.sleep(.fromMilliseconds(@min(finish_ms - current_ms, 5)), .awake);
        }
    }

    fn finish_engaged(self: *SwarmRun, shared: *v2_swarm.Shared) !void {
        const io = self.primary.io;
        const finish_ms = now_ms(io) + seed_receive.poll_ms;
        while (shared.engaged_peers.load(.acquire) != 0) {
            if (now_ms(io) >= finish_ms) return;
            try io.sleep(.fromMicroseconds(engaged_poll_us), .awake);
        }
    }

    fn run_primary(self: *SwarmRun, storage: files.Storage, selected: u64) void {
        defer _ = self.running.fetchSub(1, .acq_rel);
        defer self.primary_done.set(self.primary.io);
        self.primary.download_primary(storage, selected) catch |err| {
            self.primary_failure = self.primary.exhausted_failure(err);
        };
    }

    fn run_helper(self: *SwarmRun, connection: *Connection) void {
        defer _ = self.running.fetchSub(1, .acq_rel);
        connection.helper_loop(self) catch |err| {
            if (err == error.Canceled) return;
            if (connection.shared) |shared| shared.fail(err);
        };
    }

    fn wait(self: *SwarmRun, shared: *v2_swarm.Shared) !void {
        const io = self.primary.io;
        while (true) {
            if (try shared.complete()) return;
            const staffed = try self.start_wanted(shared);
            if (self.primary.webseeds_changed()) return error.WebseedsChanged;
            try self.make_inbound_room(shared);
            if (self.primary_done.isSet()) {
                if (self.primary_failure) |failure| {
                    if (session_scope(failure) == .transfer) return failure;
                    if (!try self.helpers_busy(shared) and !shared.verify_jobs.busy(io)) {
                        if (try shared.complete()) return;
                        return failure;
                    }
                }
            }
            const current_ms = now_ms(io);
            if (current_ms >= self.primary.finish_ms) {
                if (self.primary_done.isSet()) if (self.primary_failure) |failure|
                    return Connection.expired_failure(failure);
                return error.Timeout;
            }
            try self.wait_settled(shared, current_ms, staffed);
        }
    }

    fn wait_settled(
        self: *SwarmRun,
        shared: *v2_swarm.Shared,
        current_ms: i64,
        staffed: bool,
    ) !void {
        const wait_ms = @min(self.primary.finish_ms - current_ms, seed_receive.poll_ms);
        const io = self.primary.io;
        if (shared.settled.isSet()) shared.settled.reset();
        if (try shared.complete()) return;
        if (staffed and self.helper_wanted(shared)) return;
        shared.settled.waitTimeout(io, .{ .duration = .{
            .raw = .fromMilliseconds(wait_ms),
            .clock = .awake,
        } }) catch |err| {
            if (err != error.Timeout) return err;
        };
    }

    fn make_inbound_room(self: *SwarmRun, shared: *v2_swarm.Shared) !void {
        const inbound = self.primary.options.inbound orelse return;
        const limit = shared.config.peers_max;
        if (limit < 2 or shared.active_sessions.load(.acquire) < limit - 1) return;
        const waiting = inbound.queue.pending_len(self.primary.io, inbound.ticket) catch |err| {
            if (err == error.Canceled) return err;
            return;
        };
        if (waiting == 0) return;
        _ = shared.request_room();
    }

    fn helpers_busy(self: *SwarmRun, shared: *v2_swarm.Shared) !bool {
        if (shared.config.peers_max == 1) return false;
        if (self.primary.options.inbound != null) return true;
        try shared.lock();
        defer shared.unlock();
        if (shared.active_sessions.load(.acquire) != 0) return true;
        const options = self.primary.options;
        const queued = try self.primary.scratch.candidates.pending_count(.{
            .utp_only = options.transport == .utp and !options.transport_fallback,
        });
        return queued != 0;
    }

    fn stop(self: *SwarmRun) void {
        self.workers.cancel(self.primary.io);
    }
};

fn admit_discovered(pool: *candidates_module.Pool, address: Io.net.IpAddress) !?u8 {
    return pool.admit_direct(address) catch |err| switch (err) {
        error.TooManyPeers => null,
        else => err,
    };
}

fn fill_priorities(torrent: torrent_module.Torrent, scratch: *Workspace, selected: u64) !void {
    try v2_selection.validate_native(torrent, selected);
    for (torrent.files, 0..) |file, file_index| {
        const wanted = file_selection.mask_selects(selected, file_index);
        const priority: u8 = if (wanted) block_picker.priority_default else 0;
        @memset(scratch.priorities[file.piece_start..][0..file.piece_count], priority);
    }
}

fn random_seed(io: Io) u64 {
    var bytes: [8]u8 = undefined;
    io.random(&bytes);
    return std.mem.readInt(u64, &bytes, .little);
}

fn preferred_peer_failure(
    previous: ?anyerror,
    current: struct { failure: anyerror, protocol_ready: bool },
) anyerror {
    if (current.protocol_ready) return current.failure;
    return previous orelse current.failure;
}

const Opening = struct {
    connection: Connection,
    done: Io.Event = .unset,

    fn run(self: *Opening) anyerror!Established {
        defer self.done.set(self.connection.io);
        return self.connection.open_current();
    }

    fn discard(self: *Opening, future: *Io.Future(anyerror!Established)) void {
        var established = future.cancel(self.connection.io) catch return;
        var frame: [1]u8 = undefined;
        const channel = established.channel(
            self.connection.io,
            deadline(self.connection.finish_ms),
            self.connection.options.peer_timeout_ms,
            &frame,
            self.connection.layout,
        );
        finish_best_effort(self.connection.io, channel, self.connection.finish_ms);
        established.close(self.connection.io);
        if (self.connection.options.network) |monitor| monitor.disconnected();
    }
};

fn finish_best_effort(io: Io, channel: tcp.Channel, finish_ms: i64) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    channel.finish_or_abort(deadline(@min(finish_ms, now_ms(io) + 25))) catch {};
}

fn handshake_fallback(err: anyerror) bool {
    return switch (err) {
        error.EndOfStream,
        error.ConnectionResetByPeer,
        error.ConnectionReset,
        error.ConnectionClosed,
        error.ConnectionAborted,
        error.BrokenPipe,
        error.SocketUnconnected,
        error.ConnectionTimedOut,
        error.Timeout,
        error.PeerTimeout,
        error.InfoHashMismatch,
        error.InvalidProtocol,
        error.UnexpectedEof,
        error.TruncatedFrame,
        => true,
        else => false,
    };
}

fn resume_scan(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files.Storage,
    options: Options,
    scratch: *Workspace,
    finish_ms: i64,
    selection: ScanSelection,
) !void {
    if (!options.resume_existing) return;
    if (options.progress) |progress| progress.verifying();
    if (options.live) |live| live.begin_check();
    try storage.validate_lengths(io);
    var verified_bytes: u64 = 0;
    for (torrent.files, 0..) |file, file_index| {
        if (!try scan_wants(torrent, storage, selection, file_index)) continue;
        const first = file.piece_start;
        for (first..first + file.piece_count) |index| verified_bytes += try resume_piece(
            io,
            torrent,
            storage,
            options,
            scratch,
            .{ .index = @intCast(index), .finish_ms = finish_ms, .verified_bytes = verified_bytes },
        );
    }
}

const ScanSelection = union(enum) { mask: u64, materialized };

fn scan_wants(
    torrent: torrent_module.Torrent,
    storage: files.Storage,
    selection: ScanSelection,
    file_index: usize,
) !bool {
    switch (selection) {
        .mask => |mask| {
            if (file_index == 0 and torrent.piece_count != 0)
                _ = try v2_selection.piece_wanted_native(torrent, 0, mask);
            return file_selection.mask_selects(mask, file_index);
        },
        .materialized => {
            if (storage != .multi) return true;
            const entries = storage.multi.active_entries();
            if (file_index >= entries.len) return error.InvalidStorage;
            return entries[file_index].materialized;
        },
    }
}

const PieceScan = struct { index: u32, finish_ms: i64, verified_bytes: u64 };

fn resume_piece(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files.Storage,
    options: Options,
    scratch: *Workspace,
    scan: PieceScan,
) !u64 {
    const index = scan.index;
    const finish_ms = scan.finish_ms;
    const info = try layout_module.info_native(torrent, @intCast(index));
    const resumed = if (options.verified_pieces) |bits|
        has(bits, @intCast(index))
    else checked: {
        const matches = try rehash_piece(io, torrent, storage, scratch, .{
            .info = info,
            .finish_ms = finish_ms,
        });
        if (options.live) |live| live.count_checked();
        break :checked matches;
    };
    if (!resumed) return 0;
    mark(&scratch.verified, @intCast(index));
    if (options.live) |live| try live.mark_verified(@intCast(index));
    const total = scan.verified_bytes + info.length_bytes;
    if (options.progress) |progress| progress.set_verified_bytes(total);
    return info.length_bytes;
}

fn rehash_piece(
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files.Storage,
    scratch: *Workspace,
    options: struct { info: layout_module.Piece, finish_ms: i64 },
) !bool {
    try check_deadline(io, options.finish_ms);
    const info = options.info;
    if (torrent.piece_length_bytes > tcp.piece_bytes_max) {
        v2_piece.verify_storage(
            io,
            storage,
            torrent,
            info.index,
            scratch.scratch_piece()[0..16384],
            options.finish_ms,
        ) catch |err| {
            if (err == error.HashMismatch or err == error.FileLengthMismatch) return false;
            return err;
        };
        return true;
    }
    const bytes = scratch.scratch_piece()[0..info.length_bytes];
    if (try storage.read(io, bytes, info.storage_offset_bytes) != bytes.len) return false;
    layout_module.verify(torrent, info, bytes) catch |err| {
        if (err == error.HashMismatch) return false;
        return err;
    };
    return true;
}

const LiveCandidates = struct {
    io: Io,
    live: ?*stream_module.Live,
    revision: *u64,
    candidates: *candidates_module.Pool,
    shared: ?*v2_swarm.Shared = null,
};

fn receive_live_candidates(options: LiveCandidates) !void {
    const active = options.live orelse return;
    var addresses: [@import("peer_inbox.zig").peers_max]Io.net.IpAddress = undefined;
    var next_revision = options.revision.*;
    const changed = try active.peers.copy_since(options.io, &next_revision, &addresses);
    if (changed.len == 0) return;
    if (options.shared) |shared| try shared.lock();
    defer if (options.shared) |shared| shared.unlock();
    var updated = options.candidates.*;
    for (changed) |address| try updated.retry_direct(address);
    options.candidates.* = updated;
    options.revision.* = next_revision;
}

fn assisted_wake_ns(io: Io) i96 {
    return Io.Clock.awake.now(io).nanoseconds + assisted_poll_ms * std.time.ns_per_ms;
}

const ShortRefill = struct {
    live_blocks: usize,
    started_ms: i64,

    fn elapsed(self: ShortRefill, live_blocks: usize, current_ms: i64) bool {
        const answered_blocks = self.live_blocks -| live_blocks;
        if (answered_blocks >= @max(self.live_blocks / refill_fraction, 1)) return true;
        return current_ms -| self.started_ms >= refill_retry_ms;
    }
};

test "v2 download: a refill cut short waits for an eighth of its queue or a short delay" {
    const short: ShortRefill = .{ .live_blocks = 64, .started_ms = 100 };
    try std.testing.expect(!short.elapsed(64, 100));
    try std.testing.expect(!short.elapsed(57, 104));
    try std.testing.expect(short.elapsed(56, 100));
    try std.testing.expect(short.elapsed(64, 105));
    const nearly_idle: ShortRefill = .{ .live_blocks = 1, .started_ms = 100 };
    try std.testing.expect(!nearly_idle.elapsed(1, 100));
    try std.testing.expect(nearly_idle.elapsed(0, 100));
    const idle: ShortRefill = .{ .live_blocks = 0, .started_ms = 100 };
    try std.testing.expect(!idle.elapsed(0, 100));
    try std.testing.expect(idle.elapsed(0, 105));
}

const Transfer = struct {
    initial_finish_ms: ?i64 = null,
    initial_budget_released: bool = false,
    budgeted_candidates: usize = 0,
    candidate_idle_ms: ?u32 = null,
    next_candidate_scan_ms: i64 = 0,
    peer_revision: u64 = 0,
    strict_utp: bool = false,
    unlimited_idle: bool = false,
    publication: ?*pex_publish.Registry = null,
    publication_index: u8 = pex_publish.outgoing_index,
    publication_registration: ?pex_publish.Registration = null,
    publisher: pex_publish.Publisher = .{},
    uploads: upload_rates.Queue = .{},
    rate_gate: transfer_rates.Gate = .{},
    rate_receiver: ?seed_receive.Receiver = null,
    short_refill: ?ShortRefill = null,
    extensions_enabled: bool = false,
    pex_nodes: ?[]bencode.Node = null,
    pex_enabled: bool = true,
    candidate_index: ?u8 = null,
    pex_state: pex_module.State = .{},
    policy_context: ?policy_module.Context = null,
    shared: ?*v2_swarm.Shared = null,
    worker: u8 = 0,
    lease_waiting: bool = false,
    rejected_piece: ?u32 = null,
    download_meter: rate_meter.Meter = .{},
    latency: queue_latency.Latency = .{},
    queue_wanted_blocks: u32 = 0,
    pending_finish_ms: i64 = std.math.maxInt(i64),
    maintained_ms: i64 = 0,
    assisted: bool = false,
    engaged: bool = false,
    pending_scan_ms: i64 = 0,
    choke_uploaded_bytes: u64 = 0,
    choke_downloaded_bytes: u64 = 0,
    send_redundant_have: bool = true,
    request_queue_time_ms: u32 = request_window.request_queue_time_ms_default,
    max_out_request_queue: u32 = request_window.queue_depth_default,
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files.Storage,
    scratch: *Workspace,
    space: *PeerWorkspace,
    finish_ms: i64,
    useful_finish_ms: ?i64 = null,
    channel: tcp.Channel,
    peer: state.Peer,
    packets: u32 = 0,
    packet_limit: u32 = packets_max,
    hash_requests: u32 = 0,
    hash_window_start_ms: i64 = 0,
    metadata_requests_remaining: ?u32 = null,
    upload_requests: u16 = 0,
    upload_window_start_ms: i64 = 0,
    advertised_generation: ?u64 = null,
    protocol_v2: bool = true,
    selected_files: u64 = std.math.maxInt(u64),
    progress: ?*progress_module.Progress = null,
    network: ?*network_module.Monitor = null,
    live: ?*stream_module.Live = null,
    hooks: peer_hooks.Hooks = .{},
    stats: peer_hooks.Peer = .{},
    hub: ?*holepunch_hub.Hub = null,
    uploaded_total_bytes: u64 = 0,
    downloaded_total_bytes: u64 = 0,
    tracker_exchange: ?*TrackerExchange = null,
    tex_sent: tracker_exchange.SentSet = .empty,
    last_tex_ms: ?u64 = null,
    incoming: bool = false,
    handoff: ?*seed_handoff.Stash = null,
    established: ?*Established = null,
    address: ?Io.net.IpAddress = null,

    fn report_stats(self: *Transfer, shared: *v2_swarm.Shared) !void {
        try swarm_core.report_stats(shared, &self.stats, self.io, &self.peer, .{
            .uploaded_bytes = self.uploaded_total_bytes,
            .downloaded_bytes = self.downloaded_total_bytes,
        });
    }

    fn cleanup(self: *Transfer) void {
        if (self.established) |established| if (established.handed_off) return;
        const protection = self.io.swapCancelProtection(.blocked);
        defer _ = self.io.swapCancelProtection(protection);
        const end_ms = @min(self.finish_ms, now_ms(self.io) + 25);
        self.channel.set_timeout(deadline(@max(now_ms(self.io), end_ms - 5)));
        self.publish_queue(0);
        self.advertise_final();
        for (self.peer.pending) |*entry| {
            const pending = entry.* orelse continue;
            self.peer.clear_request(entry);
            self.channel.send(.{ .cancel = pending.request }) catch break;
        }
        self.channel.finish_or_abort(deadline(end_ms)) catch {};
    }

    fn download(self: *Transfer) !void {
        self.download_inner() catch |err| {
            if (self.network) |monitor| {
                if (session_scope(err) == .peer) monitor.peer_failed(self.io) catch {};
            }
            return err;
        };
    }

    fn download_inner(self: *Transfer) !void {
        if (self.publication) |registry| {
            if (self.publication_registration) |registration| {
                try registry.connected(self.io, self.publication_index, registration);
                if (self.incoming) try registry.listen_port(
                    self.io,
                    self.publication_index,
                    self.pex_state.remote.listen_port,
                );
            }
        }
        defer if (self.publication_registration != null) {
            if (self.publication) |registry|
                registry.disconnected(self.io, self.publication_index);
        };
        try self.arm_useful_deadline(now_ms(self.io));
        try self.send_availability();
        try self.sync_interest();
        try self.run();
    }

    fn sync_interest(self: *Transfer) !void {
        const interested = if (self.shared) |shared| !shared.upload_mode() else true;
        if (interested == self.peer.local_interested) return;
        try self.channel.send(if (interested) .interested else .not_interested);
        self.peer.local_interested = interested;
    }

    fn send_dont_have(self: *Transfer, index: u32) !void {
        const remote_id = self.pex_state.remote.dont_have_id;
        if (!self.extensions_enabled or self.torrent.private_torrent or remote_id == 0) return;
        var payload: [4]u8 = undefined;
        std.mem.writeInt(u32, &payload, index, .big);
        try self.channel.send(.{ .extended = .{ .id = remote_id, .payload = &payload } });
    }

    fn receive_dont_have(self: *Transfer, payload: []const u8) !void {
        if (payload.len != 4) return error.InvalidDontHave;
        const index = std.mem.readInt(u32, payload[0..4], .big);
        if (index >= self.torrent.piece_count) return error.InvalidDontHave;
        if (self.shared) |shared| {
            for (self.peer.pending) |slot| {
                const entry = slot orelse continue;
                if (entry.request.piece_index != index or self.peer.fast_enabled) continue;
                shared.abort_request(self.worker, entry.request);
            }
            try shared.dont_have(self.worker, index);
        }
        try self.peer.dont_have(index);
        self.update_channel_timeout();
    }

    fn publish_tex(self: *Transfer) !void {
        const book = self.tracker_exchange orelse return;
        const remote_id = self.pex_state.remote.tex_id;
        if (!self.extensions_enabled or self.torrent.private_torrent or remote_id == 0) return;
        const time_ms: u64 = @intCast(@max(now_ms(self.io), 0));
        if (!tracker_exchange.send_due(.{ .now_ms = time_ms, .last_sent_ms = self.last_tex_ms }))
            return;
        var urls: [tex_urls_per_send_max][]const u8 = undefined;
        var payload: [tex_urls_per_send_max * (tracker_exchange.url_bytes_max + 8) + 16]u8 =
            undefined;
        const encoded = try collect_tex(self.io, book, &self.tex_sent, &urls, &payload);
        if (encoded.len == 0) return;
        try self.channel.send(.{ .extended = .{ .id = remote_id, .payload = encoded } });
        self.last_tex_ms = time_ms;
    }

    fn receive_tex(self: *Transfer, payload: []const u8) !void {
        const book = self.tracker_exchange orelse return;
        const nodes = self.pex_nodes orelse return error.InvalidBuffers;
        try self.lock_pool();
        defer self.unlock_pool();
        var urls: [tracker_exchange.urls_per_message_max][]const u8 = undefined;
        const added = tracker_exchange.decode(payload, nodes, &urls) catch
            return error.TrackerExchangeInvalidMessage;
        _ = try book.merge(self.io, added);
    }

    fn send_availability(self: *Transfer) !void {
        const length = self.peer.layout.bitfield_bytes_len();
        const bits = if (self.shared) |shared|
            try shared.copy_verified(&self.space.advertised)
        else copy: {
            @memcpy(self.space.advertised[0..length], self.scratch.verified[0..length]);
            break :copy self.space.advertised[0..length];
        };
        try self.channel.send(.{ .bitfield = bits });
    }

    fn run(self: *Transfer) !void {
        const shared = self.shared orelse return error.InvalidSwarmState;
        self.engage(shared, true);
        defer self.engage(shared, false);
        while (true) {
            if (shared.take_mismatch(self.worker)) return error.HashMismatch;
            if (shared.evicted(self.worker)) return error.PeerBanned;
            if (self.worker >= shared.peers_allowed()) return error.PeerEvicted;
            const maintained = self.maintenance_due();
            try self.cancel_obsolete();
            if (maintained) {
                try self.check_policy();
                try self.advertise_verified();
                if (try shared.complete()) return self.complete_handoff(shared);
                try self.maintain(shared);
            }
            if (maintained or self.refill_due()) try self.request_blocks();
            if (self.assist_verifying(shared)) continue;
            if (self.resting(shared)) self.engage(shared, false);
            const received = try self.receive();
            self.engage(shared, true);
            const message = received orelse continue;
            if (message == .piece) {
                try self.accept(message.piece);
            } else try self.control(message);
        }
    }

    fn engage(self: *Transfer, shared: *v2_swarm.Shared, engaged: bool) void {
        if (self.engaged == engaged) return;
        self.engaged = engaged;
        if (engaged) {
            _ = shared.engaged_peers.fetchAdd(1, .acq_rel);
        } else _ = shared.engaged_peers.fetchSub(1, .acq_rel);
    }

    fn resting(self: *const Transfer, shared: *v2_swarm.Shared) bool {
        if (!self.input_drained()) return false;
        return self.peer.pending_live != 0 or !shared.verify_jobs.busy(self.io);
    }

    fn input_drained(self: *const Transfer) bool {
        const receiver = if (self.rate_receiver) |*active| active else return true;
        return !receiver.frame_buffered();
    }

    fn maintenance_due(self: *Transfer) bool {
        const current_ms = now_ms(self.io);
        const elapsed_ms = current_ms -| self.maintained_ms;
        if (!self.input_drained() and elapsed_ms < maintenance_wait_ms_max) return false;
        self.maintained_ms = current_ms;
        return true;
    }

    fn maintain(self: *Transfer, shared: *v2_swarm.Shared) !void {
        try self.sync_interest();
        try self.update_choke();
        try self.report_stats(shared);
        try self.flush_holepunch();
        try self.send_query();
    }

    fn complete_handoff(self: *Transfer, shared: *v2_swarm.Shared) !void {
        try self.advertise_all();
        const stash = self.handoff orelse return;
        const established = self.established orelse return;
        const address = self.address orelse return;
        const remote = established.remote_handshake orelse return;
        const remote_upload_only = self.pex_state.remote.upload_only;
        if (self.peer.is_seed() or self.peer.remote_upload_only or remote_upload_only) return;
        if (self.peer.local_interested) {
            try self.channel.send(.not_interested);
            self.peer.local_interested = false;
        }
        if (!try self.settle_handoff(shared)) return;
        const link = established.handoff_link() orelse return;
        if (link == .utp and self.policy_context != null) return;
        var peer = self.peer;
        peer.adopt_pending(self.space.pending[0..0]);
        stash.put(self.io, .{
            .link = link,
            .address = address,
            .outgoing = !self.incoming,
            .remote_info_hash = remote.info_hash,
            .remote_peer_id = remote.peer_id,
            .remote = self.pex_state.remote,
            .peer = peer,
            .uploads = self.uploads,
            .stats = self.stats,
            .uploaded_total_bytes = self.uploaded_total_bytes,
            .downloaded_total_bytes = self.downloaded_total_bytes,
            .protocol_v2 = self.protocol_v2,
        }) catch |err| {
            if (err == error.HandoffFull or err == error.HandoffUnavailable) return;
            return err;
        };
        established.handed_off = true;
        self.stats = .{};
    }

    fn advertise_all(self: *Transfer) !void {
        const rounds = self.peer.layout.piece_count / haves_per_turn_max + 2;
        for (0..rounds) |_| {
            if (!try self.advertise_turn()) return;
        }
    }

    fn advertise_final(self: *Transfer) void {
        const shared = self.shared orelse return;
        if (self.advertised_generation == null) return;
        if (shared.complete() catch false) self.advertise_all() catch {};
    }

    fn settle_handoff(self: *Transfer, shared: *v2_swarm.Shared) !bool {
        for (self.peer.pending) |*entry| {
            const pending = entry.* orelse continue;
            if (!self.peer.fast_enabled) self.peer.clear_request(entry);
            try self.channel.send(.{ .cancel = pending.request });
        }
        const finish_ms = @min(self.finish_ms, now_ms(self.io) + seed_handoff.settle_ms_max);
        while (!try self.settled(shared)) {
            if (now_ms(self.io) >= finish_ms) return false;
            const message = try self.receive() orelse continue;
            if (message == .piece) {
                _ = try self.peer.receive(message);
                self.downloaded_total_bytes +|= message.piece.block.len;
            } else try self.control(message);
        }
        return true;
    }

    fn settled(self: *Transfer, shared: *v2_swarm.Shared) !bool {
        if (self.free_pending() != self.peer.pending.len) return false;
        if (try shared.queries_outstanding(self.worker)) return false;
        const receiver = if (self.rate_receiver) |*active| active else return true;
        if (receiver.ready) receiver.release();
        return receiver.buffered_bytes == 0;
    }

    fn check_policy(self: *Transfer) !void {
        const context = self.policy_context orelse return;
        const current = context.policy.stream_state(self.io);
        if (context.policy.snapshot(self.io).pending or current.needs_flush or
            current.requested_revision != current.processed_revision) return error.Canceled;
    }

    fn verified_piece(self: *Transfer, index: u32) !bool {
        if (index >= self.torrent.piece_count) return false;
        if (self.shared) |shared| return shared.piece_verified(index);
        return has(&self.scratch.verified, index);
    }

    fn advertise_verified(self: *Transfer) !void {
        _ = try self.advertise_turn();
    }

    fn advertise_turn(self: *Transfer) !bool {
        const shared = self.shared orelse return false;
        const generation = shared.verified_generation.load(.acquire);
        if (self.advertised_generation == generation) return false;
        for (0..haves_per_turn_max) |_| {
            const change = try shared.next_advertisement(&self.space.advertised) orelse {
                self.advertised_generation = generation;
                return false;
            };
            switch (change) {
                .have => |index| {
                    if (self.send_redundant_have or !self.peer.has_piece(index))
                        try self.channel.send(.{ .have = index });
                    mark(&self.space.advertised, index);
                },
                .lost => |index| {
                    const bit = @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
                    self.space.advertised[index / 8] &= ~bit;
                    try self.send_dont_have(index);
                },
            }
        }
        return true;
    }

    fn update_choke(self: *Transfer) !void {
        const unchoked = if (self.shared) |shared| try shared.choke_decision(self.worker, .{
            .interested = self.peer.remote_interested,
            .uploaded_bytes = self.choke_uploaded_bytes,
            .downloaded_bytes = self.choke_downloaded_bytes,
            .remote_seed = self.peer.is_seed(),
        }) else true;
        self.choke_uploaded_bytes = 0;
        self.choke_downloaded_bytes = 0;
        const choking = !(unchoked and self.peer.remote_interested);
        if (choking == self.peer.local_choking) return;
        try self.channel.send(if (choking) .choke else .unchoke);
        self.peer.local_choking = choking;
    }

    fn send_query(self: *Transfer) !void {
        if (!self.protocol_v2) return;
        const shared = self.shared orelse return;
        const request = try shared.take_query(self.worker) orelse return;
        var output: [hash_wire.header_bytes]u8 = undefined;
        try write_raw(self.channel, try hash_wire.encode(.{ .request = request }, &output));
    }

    fn cancel_obsolete(self: *Transfer) !void {
        const shared = self.shared orelse return;
        if (try swarm_core.cancel_obsolete(shared, self.worker, &self.peer, self.channel))
            self.update_channel_timeout();
    }

    fn request_blocks(self: *Transfer) !void {
        try self.flush_uploads();
        if (self.rate_gate.idle(self.peer.pending)) {
            self.release_initial_budget();
            try self.arm_useful_deadline(now_ms(self.io));
        }
        const current_ms = now_ms(self.io);
        try self.check_activity(current_ms);
        if (!swarm_core.can_request_now(&self.peer)) return;
        const shared = self.shared orelse return error.InvalidSwarmState;
        if (self.peer.pending_live != 0 and !self.refill_due()) return;
        try self.resize_queue(current_ms);
        const free = self.free_pending();
        if (free == 0) {
            if (self.peer.pending.len >= self.max_out_request_queue)
                self.stats.request_limit(self.io, self.hooks);
            return;
        }
        var blocks: [request_window.queue_depth_max]block_picker.Block = undefined;
        const held_bytes_max: u64 = if (self.nearby()) held_bytes_nearby else std.math.maxInt(u64);
        const picked = try shared.pick_within(
            self.worker,
            self.claim_mask(),
            blocks[0..free],
            .{
                .held_bytes_max = held_bytes_max,
                .reach = try self.duplicate_reach(current_ms),
            },
        );
        defer self.short_refill = if (picked.len == free) null else .{
            .live_blocks = self.peer.pending_live,
            .started_ms = current_ms,
        };
        if (picked.len == 0) return self.wait_for_blocks(shared);
        if (self.lease_waiting) {
            self.lease_waiting = false;
            try self.arm_useful_deadline(current_ms);
        }
        try self.send_blocks(shared, picked, current_ms);
    }

    fn duplicate_reach(self: *Transfer, current_ms: i64) !?late_blocks.Reach {
        const time_ms: u64 = @intCast(@max(current_ms, 0));
        return .measured(.{
            .now_ms = current_ms,
            .blocks = self.peer.pending_live,
            .rate_bytes_s = try self.download_meter.estimated_bytes_s(time_ms),
        }, self.latency.round_trip_ms());
    }

    fn refill_due(self: *const Transfer) bool {
        if (self.free_pending() < @max(self.peer.pending.len / refill_fraction, 1)) return false;
        const short = self.short_refill orelse return true;
        return short.elapsed(self.peer.pending_live, now_ms(self.io));
    }

    fn wait_for_blocks(self: *Transfer, shared: *v2_swarm.Shared) !void {
        const idle = self.free_pending() == self.peer.pending.len;
        const waiting = idle and try shared.offers_needed(self.claim_mask());
        if (waiting == self.lease_waiting) return;
        self.lease_waiting = waiting;
        self.update_channel_timeout();
    }

    fn send_blocks(
        self: *Transfer,
        shared: *v2_swarm.Shared,
        blocks: []const block_picker.Block,
        current_ms: i64,
    ) !void {
        var requests: [request_window.requests_per_send_max]wire.Request = undefined;
        var count: usize = 0;
        var next: usize = 0;
        defer if (next < blocks.len) shared.abort(self.worker, blocks[next..]);
        const ahead_blocks = self.peer.pending_live;
        const timing: state.Timing = .{
            .now_ms = @intCast(@max(current_ms, 0)),
            .timeout_ms = try self.request_timeout_ms(current_ms, ahead_blocks + blocks.len),
        };
        const duplicates = request_window.duplicates_of(self.peer.pending, blocks);
        const gate = &self.rate_gate;
        while (next < blocks.len) {
            if (duplicates.isSet(next)) {
                next += 1;
                continue;
            }
            const request = try v2_swarm.block_request(self.torrent, blocks[next]);
            if (!try request_window.start_distinct_limited(&self.peer, request, timing, gate))
                break;
            self.latency.sent(.{
                .request = request,
                .sent_ms = timing.now_ms,
                .ahead_blocks = ahead_blocks,
                .depth_blocks = @intCast(self.peer.pending.len),
            });
            self.track_pending(current_ms +| timing.timeout_ms);
            requests[count] = request;
            count += 1;
            next += 1;
            if (count == requests.len) {
                self.update_channel_timeout();
                try self.channel.send_requests(requests[0..count]);
                count = 0;
            }
        }
        self.update_channel_timeout();
        if (count != 0) try self.channel.send_requests(requests[0..count]);
    }

    fn request_timeout_ms(self: *Transfer, current_ms: i64, queued_blocks: usize) !u32 {
        const useful_ms = self.useful_timeout_ms() orelse 60000;
        const time_ms: u64 = @intCast(@max(current_ms, 0));
        const rate_bytes_s = try self.download_meter.rate_bytes_s(time_ms) orelse return useful_ms;
        const queued_bytes = queued_blocks * wire.block_bytes_max;
        const wait_ms = queued_bytes * std.time.ms_per_s / @max(rate_bytes_s, 1);
        return useful_ms +| @as(u32, @intCast(@min(wait_ms, self.request_queue_time_ms)));
    }

    fn resize_queue(self: *Transfer, current_ms: i64) !void {
        const shared = self.shared orelse return error.InvalidSwarmState;
        const rated = try swarm_core.queue_wanted(&self.download_meter, current_ms, .{
            .request_queue_time_ms = self.request_queue_time_ms,
            .depth_max = self.max_out_request_queue,
            .depth_initial = self.initial_depth(),
            .remote_limit = self.pex_state.remote.request_queue_max,
        });
        const bounded = self.latency.bound(rated, shared.queue_mode(current_ms));
        const close = self.nearby();
        const wanted = if (close) @min(bounded, queue_depth_nearby) else bounded;
        self.publish_queue(wanted);
        const limit: u32 = if (close) queue_depth_nearby else std.math.maxInt(u32);
        const depth = shared.queue_demand.share_within(wanted, limit);
        const current_len = self.peer.pending.len;
        if (depth == current_len) return;
        const pending = &self.space.pending;
        const resized = try request_window.resize_pending(pending, current_len, depth);
        self.peer.reorder_pending(resized);
    }

    fn nearby(self: *const Transfer) bool {
        return self.latency.fastest_ms <= nearby_ms_max;
    }

    fn assist_verifying(self: *Transfer, shared: *v2_swarm.Shared) bool {
        if (self.peer.pending_live != 0 or !self.input_drained()) return false;
        if (self.assisted) {
            self.assisted = false;
            if (self.rate_receiver) |*receiver| receiver.schedule(assisted_wake_ns(self.io));
            return false;
        }
        const started_ms = now_ms(self.io);
        self.assisted = shared.verify_jobs.assist(self.io);
        self.exclude_local_work(now_ms(self.io) -| started_ms);
        return self.assisted;
    }

    fn initial_depth(self: *const Transfer) u32 {
        if (self.candidate_idle_ms != null) return queue_depth_cautious;
        return request_window.queue_depth_initial;
    }

    fn publish_queue(self: *Transfer, wanted_blocks: u32) void {
        const shared = self.shared orelse return;
        shared.queue_demand.publish(&self.queue_wanted_blocks, wanted_blocks);
    }

    fn measure_latency(self: *Transfer, block: wire.Piece, current_ms: i64) void {
        if (self.shared == null) return;
        self.latency.received(.{
            .piece_index = block.piece_index,
            .begin_bytes = block.begin_bytes,
            .length_bytes = @intCast(block.block.len),
        }, @intCast(@max(current_ms, 0)));
    }

    fn claim_mask(self: *Transfer) []const u8 {
        return swarm_core.claim_mask(&self.peer, &self.space.claimable, self.rejected_piece);
    }

    fn release_initial_budget(self: *Transfer) void {
        self.initial_budget_released = true;
        self.initial_finish_ms = null;
        if (self.unlimited_idle) self.channel.set_idle_timeout_ms(null);
    }

    fn peer_timeout_ms(self: *const Transfer) ?u32 {
        if (self.channel.network) |network| return network.idle_timeout_ms;
        return self.channel.utp_idle_timeout_ms;
    }

    fn useful_timeout_ms(self: *const Transfer) ?u32 {
        const idle_ms = self.peer_timeout_ms() orelse return null;
        const useful_ms = @max(idle_ms, useful_timeout_ms_min);
        return @min(useful_ms, self.candidate_idle_ms orelse useful_ms);
    }

    fn idle_relay(self: *const Transfer) bool {
        if (self.hub == null or self.pex_state.remote.holepunch_id == 0) return false;
        return self.peer.pending_live == 0;
    }

    fn track_pending(self: *Transfer, finish_ms: i64) void {
        self.pending_finish_ms = @min(self.pending_finish_ms, finish_ms);
    }

    fn scan_pending(self: *Transfer, current_ms: i64) void {
        const fresh = current_ms < self.pending_scan_ms;
        if (fresh and self.pending_finish_ms -| current_ms > pending_close_ms) return;
        self.pending_scan_ms = current_ms +| pending_scan_interval_ms;
        self.pending_finish_ms = std.math.maxInt(i64);
        for (self.peer.pending) |entry| {
            const pending = entry orelse continue;
            self.track_pending(std.math.lossyCast(i64, pending.deadline_ms));
        }
    }

    fn active_finish_ms(self: *Transfer) i64 {
        return self.active_finish_at(now_ms(self.io));
    }

    fn active_finish_at(self: *Transfer, current_ms: i64) i64 {
        if (self.rate_gate.idle(self.peer.pending) or self.lease_waiting) return self.finish_ms;
        if (self.idle_relay()) return self.finish_ms;
        var finish: i96 = self.finish_ms;
        if (self.initial_finish_ms) |initial| finish = @min(finish, initial);
        if (self.peer_timeout_ms() == null) return @intCast(finish);
        if (self.useful_finish_ms) |useful| finish = @min(finish, useful);
        if (self.peer.pending_live == 0) return @intCast(finish);
        self.scan_pending(current_ms);
        return @intCast(@min(finish, self.pending_finish_ms));
    }

    fn update_channel_timeout(self: *Transfer) void {
        self.update_channel_timeout_at(now_ms(self.io));
    }

    fn update_channel_timeout_at(self: *Transfer, current_ms: i64) void {
        self.channel.set_timeout(deadline(self.active_finish_at(current_ms)));
    }

    fn arm_useful_deadline(self: *Transfer, current_ms: i64) !void {
        if (self.useful_timeout_ms()) |peer_ms| {
            self.useful_finish_ms = try transfer_deadline.operation_finish_ms(.{
                .now_ms = current_ms,
                .finish_ms = self.finish_ms,
                .timeout_ms = peer_ms,
            });
        }
        self.update_channel_timeout_at(current_ms);
    }

    fn lock_pool(self: *Transfer) !void {
        if (self.shared) |shared| try shared.lock();
    }

    fn unlock_pool(self: *Transfer) void {
        if (self.shared) |shared| shared.unlock();
    }

    fn scan_candidates(self: *Transfer, current_ms: i64) !void {
        if (self.candidate_index == null or current_ms < self.next_candidate_scan_ms) return;
        self.next_candidate_scan_ms = current_ms +| seed_receive.poll_ms;
        try receive_live_candidates(.{
            .io = self.io,
            .live = self.live,
            .revision = &self.peer_revision,
            .candidates = &self.scratch.candidates,
            .shared = self.shared,
        });
        try self.reserve_pending_candidates(current_ms);
    }

    fn reserve_pending_candidates(self: *Transfer, current_ms: i64) !void {
        if (self.candidate_index == null or self.rate_gate.idle(self.peer.pending)) return;
        const count = count: {
            try self.lock_pool();
            defer self.unlock_pool();
            break :count try self.scratch.candidates.pending_count(.{
                .utp_only = self.strict_utp,
            });
        };
        if (count == 0) {
            self.budgeted_candidates = 0;
            return;
        }
        if (count <= self.budgeted_candidates) return;
        self.budgeted_candidates = count;
        if (self.initial_budget_released and self.peer_timeout_ms() == null) return;
        const finish = try transfer_deadline.candidate_finish_ms(.{
            .now_ms = current_ms,
            .finish_ms = self.finish_ms,
            .timeout_ms = self.useful_timeout_ms() orelse 60000,
            .alternatives = count,
        });
        if (!self.initial_budget_released)
            self.initial_finish_ms = @min(self.initial_finish_ms orelse finish, finish);
        try self.limit_candidate_inactivity(current_ms, finish);
    }

    fn limit_candidate_inactivity(self: *Transfer, current_ms: i64, finish_ms: i64) !void {
        const budget_ms = try transfer_deadline.remaining_ms(.{
            .now_ms = current_ms,
            .finish_ms = finish_ms,
        });
        const request_finish_ms = std.math.cast(u64, finish_ms) orelse return error.InvalidTimeout;
        self.candidate_idle_ms = @min(self.candidate_idle_ms orelse budget_ms, budget_ms);
        self.useful_finish_ms = @min(self.useful_finish_ms orelse finish_ms, finish_ms);
        self.channel.set_idle_timeout_ms(@min(self.peer_timeout_ms() orelse budget_ms, budget_ms));
        for (self.peer.pending) |*entry| {
            if (entry.*) |*pending| pending.deadline_ms = @min(
                pending.deadline_ms,
                request_finish_ms,
            );
        }
        self.track_pending(finish_ms);
    }

    fn check_activity(self: *Transfer, current_ms: i64) !void {
        try self.io.checkCancel();
        if (current_ms >= self.finish_ms) return error.Timeout;
        try self.scan_candidates(current_ms);
        self.scan_pending(current_ms);
        if (self.peer_timeout_ms() != null and current_ms >= self.pending_finish_ms) {
            const expired = try self.peer.expire(@intCast(@max(current_ms, 0)));
            if (expired != 0) return error.PeerTimeout;
        }
        const finish_ms = self.active_finish_at(current_ms);
        if (current_ms >= finish_ms) return error.PeerTimeout;
        self.channel.set_timeout(deadline(finish_ms));
    }

    fn session_failure(self: *const Transfer, err: anyerror) anyerror {
        if (now_ms(self.io) >= self.finish_ms) return err;
        return peer_failure.peer_budget_failure(err);
    }

    fn free_pending(self: *const Transfer) usize {
        return self.peer.pending.len -| self.peer.pending_live;
    }

    fn accept(self: *Transfer, block: wire.Piece) !void {
        const started_ms = now_ms(self.io);
        try self.accept_at(block, started_ms);
        self.exclude_local_work(now_ms(self.io) -| started_ms);
    }

    fn exclude_local_work(self: *Transfer, elapsed_ms: i64) void {
        if (elapsed_ms <= 0) return;
        self.peer.extend_deadlines(@intCast(elapsed_ms));
        if (self.useful_finish_ms) |*useful|
            useful.* = @min(useful.* +| elapsed_ms, self.finish_ms);
        self.update_channel_timeout();
    }

    fn extend_queued(self: *Transfer, accepted_ms: i64) !void {
        const useful_ms = self.useful_timeout_ms() orelse return;
        const time_ms: u64 = @intCast(@max(accepted_ms, 0));
        const rate_bytes_s = try self.download_meter.rate_bytes_s(time_ms);
        self.peer.extend_queued(.{
            .now_ms = time_ms,
            .timeout_ms = useful_ms,
            .blocks_max = request_window.drainable_blocks(rate_bytes_s, useful_ms),
        });
    }

    fn accept_at(self: *Transfer, block: wire.Piece, accepted_ms: i64) !void {
        try self.check_activity(accepted_ms);
        if (block.piece_index >= self.torrent.piece_count or
            block.begin_bytes % wire.block_bytes_max != 0) return error.UnsolicitedBlock;
        const piece_bytes = try layout_module.piece_length_native(self.torrent, block.piece_index);
        if (block.begin_bytes >= piece_bytes) return error.InvalidBlock;
        const length = @min(wire.block_bytes_max, piece_bytes - block.begin_bytes);
        if (block.block.len != length) return error.InvalidBlock;
        switch (try self.peer.receive(.{ .piece = block })) {
            .block => {},
            .late_block => |due_ms| {
                if (accepted_ms >= due_ms) return;
                try self.extend_queued(accepted_ms);
                return self.arm_useful_deadline(accepted_ms);
            },
            else => return,
        }
        const shared = self.shared orelse return error.InvalidSwarmState;
        self.measure_latency(block, accepted_ms);
        shared.arrivals.working(self.worker);
        const started_ms = now_ms(self.io);
        defer shared.arrivals.worked(self.worker, started_ms, now_ms(self.io));
        const received = try shared.accept(self.worker, block);
        try self.download_meter.record(@intCast(@max(accepted_ms, 0)), block.block.len);
        self.choke_downloaded_bytes +|= block.block.len;
        self.downloaded_total_bytes +|= block.block.len;
        if (received == .failed or received == .banned_self)
            self.hooks.hash_failed(self.io, block.piece_index);
        shared.arrivals.received(self.worker, .{
            .now_ms = accepted_ms,
            .blocks = self.peer.pending_live,
            .rate_bytes_s = try self.download_meter.estimated_bytes_s(@max(accepted_ms, 0)),
            .backlogged = if (self.rate_receiver) |receiver| receiver.filled else false,
        });
        self.release_initial_budget();
        try self.extend_queued(accepted_ms);
        try self.arm_useful_deadline(accepted_ms);
        if (received == .banned_self) return error.HashMismatch;
    }

    fn control(self: *Transfer, message: wire.Message) !void {
        if (message == .request) return self.upload_block(message.request);
        if (message == .cancel) {
            self.peer.received_message = true;
            _ = self.uploads.cancel(message.cancel);
            return;
        }
        if (message == .choke) {
            self.publish_queue(0);
            self.latency.interrupted();
            const rate_idle = self.rate_gate.idle(self.peer.pending);
            self.rate_gate.waiting = false;
            _ = try self.peer.receive(message);
            if (self.shared) |shared| swarm_core.choked(shared, self.worker, &self.peer);
            self.update_channel_timeout();
            if (rate_idle) try self.arm_useful_deadline(now_ms(self.io));
            return;
        }
        _ = try self.peer.receive(message);
        self.short_refill = null;
        if (message == .unchoke) self.rejected_piece = null;
        if (self.shared) |shared| try shared.observe(self.worker, message, self.peer.available);
        if (message == .not_interested or message == .interested) try self.update_choke();
    }

    fn upload_layout(self: *const Transfer) !wire.Layout {
        var layout = self.channel.layout;
        if (self.torrent.hybrid != null and self.torrent.piece_count != 0) {
            const last = try layout_module.info_native(self.torrent, self.torrent.piece_count - 1);
            layout.last_piece_length_bytes = try layout_module.upload_length_native(
                self.torrent,
                last,
            );
        }
        return layout;
    }

    fn upload_valid(self: *const Transfer, request: wire.Request) !bool {
        _ = wire.validated_length(.{ .request = request }, try self.upload_layout()) catch
            return false;
        const piece = try layout_module.info_native(self.torrent, request.piece_index);
        const length = try layout_module.upload_length_native(self.torrent, piece);
        const begin = request.begin_bytes;
        return begin <= length and request.length_bytes <= length - begin;
    }

    fn upload_block(self: *Transfer, request: wire.Request) !void {
        if (!self.uploads.gate.limited()) return self.serve_upload(request);
        self.peer.received_message = true;
        if (!try self.upload_admissible(request)) return self.refuse_upload(request);
        self.uploads.push(try self.upload_layout(), request) catch |err| switch (err) {
            error.UploadRequestsFull => return self.refuse_upload(request),
            else => return err,
        };
    }

    fn upload_admissible(self: *Transfer, request: wire.Request) !bool {
        return !self.peer.local_choking and self.peer.remote_interested and
            self.upload_quota_open(now_ms(self.io)) and
            try self.upload_valid(request) and try self.verified_piece(request.piece_index);
    }

    fn upload_quota_open(self: *const Transfer, current_ms: i64) bool {
        if (current_ms -| self.upload_window_start_ms >= upload_window_ms) return true;
        return self.upload_requests < upload_requests_max;
    }

    fn consume_upload_quota(self: *Transfer, current_ms: i64) void {
        if (current_ms -| self.upload_window_start_ms >= upload_window_ms) {
            self.upload_window_start_ms = current_ms;
            self.upload_requests = 0;
        }
        self.upload_requests += 1;
    }

    fn flush_uploads(self: *Transfer) !void {
        if (!self.peer.remote_interested or self.peer.local_choking) self.uploads.clear();
        for (0..upload_rates.requests_max) |_| {
            const request = try self.uploads.take() orelse return;
            try self.serve_upload(request);
        }
    }

    fn serve_upload(self: *Transfer, request: wire.Request) !void {
        self.peer.received_message = true;
        const current_ms = now_ms(self.io);
        if (self.peer.local_choking or !self.peer.remote_interested or
            !self.upload_quota_open(current_ms)) return self.refuse_upload(request);
        if (!try self.upload_valid(request) or !try self.verified_piece(request.piece_index))
            return self.refuse_upload(request);
        self.consume_upload_quota(current_ms);
        const bytes = try self.upload_bytes(request);
        const output = &self.space.outgoing;
        std.mem.writeInt(u32, output[0..4], @intCast(9 + bytes.len), .big);
        output[4] = 7;
        std.mem.writeInt(u32, output[5..9], request.piece_index, .big);
        std.mem.writeInt(u32, output[9..13], request.begin_bytes, .big);
        try write_raw(self.channel, output[0 .. 13 + bytes.len]);
        self.choke_uploaded_bytes +|= bytes.len;
        self.uploaded_total_bytes +|= bytes.len;
        if (self.network) |monitor| try monitor.sent(self.io, bytes.len);
    }

    fn upload_bytes(self: *Transfer, request: wire.Request) ![]const u8 {
        const range: verified_storage.Request = .{
            .begin_bytes = request.begin_bytes,
            .length_bytes = request.length_bytes,
        };
        const shared = self.shared orelse return self.upload_bytes_checked(request, range);
        if (try shared.upload_checked(request.piece_index)) return verified_storage.read_trusted(
            self.io,
            self.storage,
            self.torrent,
            request.piece_index,
            range,
            self.space.outgoing[13..],
            self.active_finish_ms(),
        );
        const bytes = try self.upload_bytes_checked(request, range);
        try shared.mark_upload_checked(request.piece_index);
        return bytes;
    }

    fn upload_bytes_checked(
        self: *Transfer,
        request: wire.Request,
        range: verified_storage.Request,
    ) ![]const u8 {
        if (self.torrent.piece_length_bytes > tcp.piece_bytes_max) {
            return verified_storage.read_block_native(
                self.io,
                self.storage,
                self.torrent,
                request.piece_index,
                range,
                self.space.outgoing[13..],
                &self.space.read,
                self.active_finish_ms(),
            );
        }
        return verified_storage.read_block(
            self.io,
            self.storage,
            self.torrent,
            request.piece_index,
            range,
            self.space.outgoing[13..],
            self.active_finish_ms(),
        );
    }

    fn refuse_upload(self: *Transfer, request: wire.Request) !void {
        if (!self.protocol_v2) {
            if (!self.peer.local_choking) {
                try self.channel.send(.choke);
                self.peer.local_choking = true;
            }
            return;
        }
        const output = &self.space.outgoing;
        std.mem.writeInt(u32, output[0..4], 13, .big);
        output[4] = 16;
        std.mem.writeInt(u32, output[5..9], request.piece_index, .big);
        std.mem.writeInt(u32, output[9..13], request.begin_bytes, .big);
        std.mem.writeInt(u32, output[13..17], request.length_bytes, .big);
        try write_raw(self.channel, output[0..17]);
    }

    pub fn file_available(self: *const Transfer, file_index: usize) !bool {
        if (file_index >= self.torrent.files.len) return error.InvalidFileIndex;
        if (self.policy_context != null and self.storage == .multi)
            return self.storage.multi.active_entries()[file_index].materialized;
        return file_selection.mask_selects(self.selected_files, file_index);
    }

    pub fn read_piece_hashes(
        self: *Transfer,
        file_index: usize,
        local_index: u32,
        leaves: []merkle.Hash,
    ) !usize {
        if (file_index >= self.torrent.files.len) return error.InvalidPieceIndex;
        const target = self.torrent.files[file_index];
        if (local_index >= target.piece_count) return error.InvalidPieceIndex;
        const root = try self.file_root(target);
        if (try self.hashes_from_file(file_index, local_index, leaves)) |count| return count;
        for (self.torrent.files, 0..) |file, index| {
            if (index == file_index or file.length_bytes != target.length_bytes or
                file.piece_count != target.piece_count) continue;
            const candidate = try self.file_root(file);
            if (!std.mem.eql(u8, &root, &candidate)) continue;
            if (try self.hashes_from_file(index, local_index, leaves)) |count| return count;
        }
        return error.HashUnavailable;
    }

    fn file_root(self: *const Transfer, file: torrent_module.File) !merkle.Hash {
        const root = file.pieces_root orelse return error.InvalidPiecesRoot;
        if (root.start > root.end or root.end > self.torrent.source.len or
            root.end - root.start != 32) return error.InvalidPiecesRoot;
        return self.torrent.source[root.start..root.end][0..32].*;
    }

    fn hashes_from_file(
        self: *Transfer,
        file_index: usize,
        local_index: u32,
        leaves: []merkle.Hash,
    ) !?usize {
        if (!try self.file_available(file_index)) return null;
        const file = self.torrent.files[file_index];
        const index = std.math.add(u32, file.piece_start, local_index) catch
            return error.InvalidPieceIndex;
        if (index >= self.torrent.piece_count) return error.InvalidPieceIndex;
        if (!try self.verified_piece(index)) return null;
        if (self.torrent.piece_length_bytes > tcp.piece_bytes_max) {
            return try verified_storage.read_hashes_native(
                self.io,
                self.storage,
                self.torrent,
                index,
                leaves,
                &self.space.read,
                self.active_finish_ms(),
            );
        }
        return try verified_storage.read_hashes(
            self.io,
            self.storage,
            self.torrent,
            index,
            leaves,
            self.active_finish_ms(),
        );
    }

    fn receive(self: *Transfer) !?wire.Message {
        if (self.input_drained()) {
            try self.publish_pex();
            try self.publish_tex();
            try self.check_activity(now_ms(self.io));
        }
        if (self.packets == self.packet_limit) return error.TooManyPackets;
        var input = self.channel;
        input.frame = &self.space.incoming;
        const polled = self.shared != null or self.rate_gate.limited() or
            self.publication != null or self.live != null;
        const frame = if (polled)
            (try self.receive_rate_frame(input)) orelse return null
        else
            try input.receive_frame();
        self.packets += 1;
        if (frame.len > 4 and frame[4] == 7) {
            const message = (try wire.decode(frame, self.channel.layout)).message;
            if (self.network) |monitor| try monitor.received(self.io, message.piece.block.len);
            return message;
        }
        try self.check_activity(now_ms(self.io));
        if (frame.len > 4 and frame[4] == 20) {
            const message = (try wire.decode(frame, self.channel.layout)).message;
            try self.receive_extension(message.extended);
            return null;
        }
        if (frame.len > 4) switch (frame[4]) {
            16 => return self.reject(frame),
            21 => return self.receive_hash_request(frame),
            22, 23 => return self.receive_hashes(frame),
            else => {},
        };
        if (frame.len > 4 and (frame[4] == 6 or frame[4] == 8)) {
            if (frame.len != 17) return error.InvalidMessageLength;
            const request: wire.Request = .{
                .piece_index = std.mem.readInt(u32, frame[5..9], .big),
                .begin_bytes = std.mem.readInt(u32, frame[9..13], .big),
                .length_bytes = std.mem.readInt(u32, frame[13..17], .big),
            };
            return if (frame[4] == 6) .{ .request = request } else .{ .cancel = request };
        }
        return (try wire.decode_with_options(frame, self.channel.layout, .{
            .fast_enabled = self.peer.fast_enabled,
        })).message;
    }

    fn receive_hash_request(self: *Transfer, frame: []const u8) !?wire.Message {
        self.peer.received_message = true;
        const request = switch (try hash_wire.decode(frame)) {
            .request => |value| value,
            else => return error.InvalidHashRequest,
        };
        if (!self.take_hash_quota(now_ms(self.io))) return error.TooManyPackets;
        const response = try self.hash_response(request);
        try self.check_activity(now_ms(self.io));
        try write_raw(self.channel, response);
        return null;
    }

    fn take_hash_quota(self: *Transfer, current_ms: i64) bool {
        if (current_ms -| self.hash_window_start_ms >= hash_window_ms) {
            self.hash_window_start_ms = current_ms;
            self.hash_requests = 0;
        }
        if (self.hash_requests >= hash_service.requests_max) return false;
        self.hash_requests += 1;
        return true;
    }

    fn receive_hashes(self: *Transfer, frame: []const u8) !?wire.Message {
        const shared = self.shared orelse return error.UnexpectedHashResponse;
        switch (try hash_wire.decode(frame)) {
            .hashes => |response| {
                const resolved = try shared.resolve_query(self.worker, response);
                if (!resolved.matched) return error.UnexpectedHashResponse;
                if (resolved.banned_self) return error.HashMismatch;
            },
            .reject => |request| {
                if (!try shared.reject_query(self.worker, request))
                    return error.UnexpectedHashResponse;
            },
            .request => return error.UnexpectedHashResponse,
        }
        return null;
    }

    fn receive_rate_frame(self: *Transfer, input: tcp.Channel) !?[]const u8 {
        if (self.rate_receiver == null) self.rate_receiver = try seed_receive.Receiver.init(
            self.io,
            input.layout,
            input.frame,
            .{ .timeout_ms = 60000 },
        );
        const receiver = &self.rate_receiver.?;
        if (receiver.ready) receiver.release();
        var channel = input;
        if (self.rate_gate.idle(self.peer.pending) or self.lease_waiting or self.idle_relay()) {
            channel.set_idle_timeout_ms(null);
            if (receiver.buffered_bytes == 0)
                receiver.last_receive_ns = Io.Clock.awake.now(self.io).nanoseconds;
        }
        return receiver.poll_frame(self.io, channel);
    }

    fn publish_pex(self: *Transfer) !void {
        if (!self.extensions_enabled or self.torrent.private_torrent or !self.pex_enabled) return;
        const registry = self.publication orelse return;
        try self.publisher.send(
            self.io,
            self.channel,
            .{
                .registry = registry,
                .index = self.publication_index,
                .remote_id = self.pex_state.remote.pex_id,
            },
        );
    }

    fn extension_handshake_received_locked(self: *Transfer) !void {
        const remote = &self.pex_state.remote;
        self.stats.identify_version(self.io, remote.client_version());
        if (self.incoming) try self.learn_listen_port_locked(remote.listen_port);
        if (self.hub) |hub| hub.handshake(self.io, self.worker, remote.holepunch_id);
        const registry = self.publication orelse return;
        if (self.publication_registration == null) return;
        try registry.set_holepunch(self.io, self.publication_index, remote.holepunch_id != 0);
    }

    fn learn_external(self: *Transfer, payload: []const u8, nodes: []bencode.Node) void {
        const shared = self.shared orelse return;
        const address = candidates_module.external_address(payload, nodes) orelse return;
        shared.learn_external_locked(address);
        shared.consider_eviction_locked(self.strict_utp);
    }

    fn learn_listen_port_locked(self: *Transfer, port: ?u16) !void {
        const listen_port = port orelse return;
        if (self.publication) |registry| if (self.publication_registration != null)
            try registry.listen_port(self.io, self.publication_index, listen_port);
        const index = self.candidate_index orelse return;
        _ = try self.scratch.candidates.learn_listen_port(index, listen_port);
    }

    fn flush_holepunch(self: *Transfer) !void {
        const hub = self.hub orelse return;
        var actions: [holepunch_hub.sends_per_flush_max]holepunch_hub.Action = undefined;
        for (hub.take_sends(self.io, self.worker, &actions)) |action| {
            if (action.send.extension_id == 0) continue;
            var payload: [holepunch_module.message.payload_bytes_max]u8 = undefined;
            const encoded = try holepunch_module.message.encode(action.send.message, &payload);
            try self.channel.send(.{ .extended = .{
                .id = action.send.extension_id,
                .payload = encoded,
            } });
        }
    }

    fn receive_extension(self: *Transfer, message: wire.Extended) !void {
        if (!self.extensions_enabled or self.torrent.private_torrent) return;
        if (message.id == holepunch_hub.local_id) {
            if (self.hub) |hub| hub.message(self.io, self.worker, message.payload);
            return;
        }
        if (message.id == local_dont_have_id) return self.receive_dont_have(message.payload);
        if (message.id == local_tex_id) return self.receive_tex(message.payload);
        if (message.id == metadata_service.local_id) return self.serve_metadata(message.payload);
        if (message.id != 0 and !self.pex_enabled) return;
        const nodes = self.pex_nodes orelse return error.InvalidBuffers;
        const time_ms = now_ms(self.io);
        {
            try self.lock_pool();
            defer self.unlock_pool();
            const decoded = try self.pex_state.receive(message, nodes, .{
                .private_torrent = false,
                .now_ms = time_ms,
            }) orelse {
                if (message.id == 0) try self.extension_handshake_received_locked();
                if (message.id == 0) self.learn_external(message.payload, nodes);
                return;
            };
            const index = self.candidate_index orelse return error.InvalidPeerIndex;
            _ = try self.scratch.candidates.apply(index, decoded);
            if (self.hub) |hub| hub.exchange(self.io, self.worker, decoded);
            if (self.shared) |shared| shared.consider_eviction_locked(self.strict_utp);
        }
        try self.pex_state.commit(time_ms);
        try self.reserve_pending_candidates(time_ms);
        self.update_channel_timeout();
    }

    fn serve_metadata(self: *Transfer, payload: []const u8) !void {
        comptime std.debug.assert(hash_wire.frame_bytes_max >=
            extended_header_bytes + metadata_service.output_bytes_max);
        const source = metadata_source(self.torrent) orelse return;
        var remaining = self.metadata_requests_remaining orelse
            metadata_service.requests_budget(source.len);
        var nodes: [metadata_nodes_max]bencode.Node = undefined;
        const output = &self.space.outgoing;
        const response = try metadata_service.answer(.{
            .source = source,
            .remote_id = self.pex_state.remote.metadata_id,
            .payload = payload,
            .requests_remaining = &remaining,
        }, .{ .nodes = &nodes, .output = output[extended_header_bytes..] }) orelse return;
        self.metadata_requests_remaining = remaining;
        std.mem.writeInt(u32, output[0..4], @intCast(2 + response.payload.len), .big);
        output[4] = 20;
        output[5] = response.id;
        try write_raw(self.channel, output[0 .. extended_header_bytes + response.payload.len]);
    }

    fn hash_response(self: *Transfer, request: hash_wire.Request) ![]const u8 {
        if (self.torrent.piece_length_bytes > tcp.piece_bytes_max) {
            const shared = self.shared;
            if (shared) |active| try active.proof_mutex.lock(self.io);
            defer if (shared) |active| active.proof_mutex.unlock(self.io);
            return hash_service.respond_native_with_reader(
                self.torrent,
                request,
                &self.space.outgoing,
                self,
                &self.scratch.proofs,
            );
        }
        return hash_service.respond_with_reader(
            self.torrent,
            request,
            &self.space.outgoing,
            self,
        );
    }

    fn reject(self: *Transfer, frame: []const u8) !?wire.Message {
        if (frame.len != 17) return error.InvalidMessageLength;
        const request: wire.Request = .{
            .piece_index = std.mem.readInt(u32, frame[5..9], .big),
            .begin_bytes = std.mem.readInt(u32, frame[9..13], .big),
            .length_bytes = std.mem.readInt(u32, frame[13..17], .big),
        };
        const shared = self.shared orelse return error.InvalidSwarmState;
        const piece = try swarm_core.receive_reject(shared, self.worker, &self.peer, request);
        self.rejected_piece = piece;
        self.update_channel_timeout();
        return null;
    }
};

fn collect_tex(
    io: Io,
    book: *TrackerExchange,
    sent: *tracker_exchange.SentSet,
    output: [][]const u8,
    payload: []u8,
) ![]const u8 {
    try book.mutex.lock(io);
    defer book.mutex.unlock(io);
    const urls = book.list.collect_sendable(sent, output);
    if (urls.len == 0) return payload[0..0];
    return tracker_exchange.encode(urls, payload);
}

fn write_raw(channel: tcp.Channel, bytes: []const u8) !void {
    return channel.write_all(bytes);
}

pub const SessionFatal = peer_failure.Storage ||
    peer_failure.ErrorSetOf(network_module.Monitor.peer_failed) || error{
    InvalidSwarmState,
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
    HybridInconsistent,
};

pub fn session_scope(err: anyerror) peer_failure.Scope {
    return peer_failure.scope(SessionFatal, err);
}

test "v2 download: remote peer errors end one session while local faults end the swarm" {
    try peer_failure.expect_scopes(SessionFatal, &peer_failure.remote_samples);
    try peer_failure.expect_scopes(SessionFatal, &.{
        error.UploadRequestsFull,
        error.TooManyPeers,
        error.TooManyPexPeers,
        error.InvalidDontHave,
        error.HashMismatch,
        error.MerkleRootMismatch,
        error.IpAddressBlocked,
        error.ConnectionCapacityExceeded,
        error.PeerEvicted,
        error.NoPeers,
    });
    try std.testing.expectEqual(peer_failure.Scope.transfer, session_scope(error.NoSpaceLeft));
    try std.testing.expectEqual(
        peer_failure.Scope.transfer,
        session_scope(error.HybridInconsistent),
    );
    try std.testing.expectEqual(peer_failure.Scope.transfer, session_scope(error.Canceled));
}

fn has(bits: []const u8, index: u32) bool {
    return bits[index / 8] & (@as(u8, 0x80) >> @as(u3, @intCast(index % 8))) != 0;
}

fn mark(bits: []u8, index: u32) void {
    bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
}

fn complete(torrent: torrent_module.Torrent, scratch: *Workspace, selected_files: u64) !bool {
    try v2_selection.validate_native(torrent, selected_files);
    for (torrent.files, 0..) |file, file_index| {
        if (!file_selection.mask_selects(selected_files, file_index)) continue;
        for (file.piece_start..file.piece_start + file.piece_count) |index| {
            if (!has(&scratch.verified, @intCast(index))) return false;
        }
    }
    return true;
}

fn packet_limit(torrent: torrent_module.Torrent, selected_files: u64) !u32 {
    const plan = try v2_selection.Plan.init_native(torrent, .{
        .bits = selected_files,
        .explicit = true,
    });
    var count: u64 = packets_max;
    for (torrent.files, 0..) |file, index| {
        if (!file_selection.mask_selects(plan.files, index)) continue;
        const blocks = file.length_bytes / wire.block_bytes_max +
            @intFromBool(file.length_bytes % wire.block_bytes_max != 0);
        count = std.math.add(u64, count, blocks) catch return error.TooManyPackets;
    }
    return std.math.cast(u32, count) orelse error.TooManyPackets;
}

test {
    _ = @import("v2_swarm.zig");
    _ = @import("v2_swarm_test.zig");
}

test "v2 download: packet budget admits two hundred GiB without unbounded control slack" {
    const length_bytes: u64 = 200 * 1024 * 1024 * 1024;
    const piece_bytes = layout_module.native_piece_bytes_max;
    var entry: [1]torrent_module.File = .{.{
        .length_bytes = length_bytes,
        .piece_start = 0,
        .piece_count = @intCast(length_bytes / piece_bytes),
        .path_components_start = 0,
        .path_components_count = 1,
        .pieces_root = .{ .start = 0, .end = 32 },
    }};
    var torrent: torrent_module.Torrent = .{
        .source = &@as([32]u8, @splat(0)),
        .info = .{},
        .name = .{},
        .announce = .{},
        .files = &entry,
        .path_components = &.{},
        .info_hash = @splat(0),
        .piece_length_bytes = piece_bytes,
        .length_bytes = length_bytes,
        .aligned_length_bytes = length_bytes,
        .piece_count = entry[0].piece_count,
        .private_torrent = false,
    };
    const blocks = length_bytes / wire.block_bytes_max;
    try std.testing.expect(blocks > packets_max);
    try std.testing.expectEqual(packets_max + blocks, try packet_limit(torrent, 1));
    try std.testing.expectEqual(packets_max, try packet_limit(torrent, 0));
    entry[0].length_bytes = @as(u64, tcp.pieces_max) * piece_bytes;
    entry[0].piece_count = tcp.pieces_max;
    torrent.length_bytes = entry[0].length_bytes;
    torrent.aligned_length_bytes = torrent.length_bytes;
    torrent.piece_count = tcp.pieces_max;
    const maximum = packets_max + @as(u64, tcp.pieces_max) * (piece_bytes / wire.block_bytes_max);
    try std.testing.expectEqual(maximum, try packet_limit(torrent, 1));
    try std.testing.expectError(error.InvalidFileIndex, packet_limit(torrent, 2));
    entry[0].piece_count += 1;
    try std.testing.expectError(error.InvalidMetadata, packet_limit(torrent, 1));
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn check_deadline(io: Io, finish_ms: i64) !void {
    try io.checkCancel();
    if (now_ms(io) >= finish_ms) return error.Timeout;
}

fn deadline(finish_ms: i64) Io.Timeout {
    return .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
}

const Completion = struct {
    torrent: torrent_module.Torrent,
    storage: files.Storage,
    workspace: *storage_module.Workspace,
    finish_ms: i64,
    progress: ?*progress_module.Progress,
};

fn finish_storage(io: Io, completion: Completion) !void {
    if (completion.progress) |value| value.flushing();
    try check_deadline(io, completion.finish_ms);
    try completion.storage.sync(io);
    files.share_all(io, completion.storage);
    _ = try storage_module.apply_attributes(
        io,
        completion.torrent,
        completion.storage,
        completion.workspace,
    );
    try check_deadline(io, completion.finish_ms);
    if (completion.progress) |value| value.completed();
}

test "v2 download: invalid options fail before torrent storage or transport access" {
    for ([_]u32{ 0, 60001 }) |peer_timeout_ms| {
        try std.testing.expectError(error.InvalidTimeout, fetch(testing_io, undefined, .{
            .address = .{ .ip4 = .loopback(1) },
            .output_path = "unused-v2-download",
            .timeout_ms = std.math.maxInt(u32),
            .peer_timeout_ms = peer_timeout_ms,
        }, undefined));
    }
    try std.testing.expectError(error.InvalidTimeout, fetch(testing_io, undefined, .{
        .address = .{ .ip4 = .loopback(1) },
        .output_path = "unused-v2-download",
        .timeout_ms = 0,
    }, undefined));
    try std.testing.expectError(error.InvalidPort, fetch(testing_io, undefined, .{
        .address = .{ .ip4 = .loopback(0) },
        .output_path = "unused-v2-download",
    }, undefined));
}

const test_requests_max = 8;

const TestSwarm = struct {
    source: [256]u8 = undefined,
    nodes: [32]bencode.Node = undefined,
    files: [1]torrent_module.File = undefined,
    paths: [2]bencode.Span = undefined,
    shared: v2_swarm.Shared = undefined,
};

var test_swarm: TestSwarm = .{};

fn test_swarm_torrent() !torrent_module.Torrent {
    var writer: Io.Writer = .fixed(&test_swarm.source);
    try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi1048576e11:pieces root32:");
    try writer.writeAll(&@as(merkle.Hash, @splat(0x11)));
    try writer.writeAll("eee12:meta versioni2e4:name1:t12:piece lengthi1048576e");
    try writer.writeAll("e12:piece layersdee");
    return torrent_module.parse(writer.buffered(), .{
        .nodes = &test_swarm.nodes,
        .files = &test_swarm.files,
        .path_components = &test_swarm.paths,
    });
}

fn test_transfer(scratch: *Workspace, writer: *Io.Writer) !Transfer {
    const torrent = try test_swarm_torrent();
    const layout = try layout_module.layout_for_native(torrent);
    @memset(&scratch.verified, 0);
    scratch.priorities[0] = block_picker.priority_default;
    test_swarm.shared = try v2_swarm.Shared.init(.{
        .io = testing_io,
        .torrent = torrent,
        .storage = undefined,
        .workspace = &scratch.swarm,
        .candidates = &scratch.candidates,
        .verified = scratch.verified[0..1],
        .priorities = scratch.priorities[0..1],
        .finish_ms = now_ms(testing_io) + 3000,
        .seed = 1,
    });
    const space = &scratch.peers[0];
    var result: Transfer = .{
        .io = testing_io,
        .torrent = torrent,
        .storage = undefined,
        .scratch = scratch,
        .space = space,
        .shared = &test_swarm.shared,
        .finish_ms = now_ms(testing_io) + 3000,
        .channel = .{ .writer = writer, .frame = &space.outgoing, .layout = layout },
        .peer = try state.Peer.init(layout, &space.available, space.pending[0..test_requests_max]),
        .max_out_request_queue = test_requests_max,
    };
    _ = try result.peer.receive(.{ .bitfield = "\x80" });
    _ = try result.peer.receive(.unchoke);
    result.peer.local_interested = true;
    return result;
}

fn test_reserve_blocks(count: usize) !void {
    var blocks: [test_requests_max]block_picker.Block = undefined;
    const picked = try test_swarm.shared.pick(0, "\x80", blocks[0..count]);
    try std.testing.expectEqual(count, picked.len);
}

test "v2 download: pipeline bounds out of order blocks and rejects unsolicited duplicates" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    try transfer.request_blocks();
    try std.testing.expectEqual(@as(usize, 8 * 17), writer.buffered().len);
    try std.testing.expectEqual(@as(usize, 0), transfer.free_pending());
    var block: [16384]u8 = @splat(0xaa);
    try transfer.accept(.{
        .piece_index = 0,
        .begin_bytes = 16384,
        .block = &block,
    });
    try std.testing.expectEqualSlices(u8, &block, scratch.swarm.arena[16384..32768]);
    try std.testing.expectEqual(@as(usize, 1), transfer.free_pending());
    try transfer.accept(.{ .piece_index = 0, .begin_bytes = 16384, .block = &block });
    try std.testing.expectEqual(@as(usize, 1), transfer.free_pending());
    transfer.peer.fast_enabled = true;
    try std.testing.expectError(error.UnexpectedPiece, transfer.accept(.{
        .piece_index = 0,
        .begin_bytes = 16384,
        .block = &block,
    }));
    transfer.peer.fast_enabled = false;
    try std.testing.expectError(error.InvalidBlock, transfer.accept(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = block[0..1],
    }));
    try transfer.request_blocks();
    try std.testing.expectEqual(@as(usize, 9 * 17), writer.buffered().len);
    try std.testing.expectEqual(@as(usize, 0), transfer.free_pending());
}

test "v2 download: choke discards requests of a peer without the fast extension" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    try transfer.request_blocks();
    try std.testing.expectEqual(@as(usize, 0), transfer.free_pending());
    try transfer.control(.choke);
    try std.testing.expectEqual(@as(usize, 8), transfer.free_pending());
    const picker = &test_swarm.shared.workspace.picker;
    for (0..8) |index| try std.testing.expectEqual(
        block_picker.BlockState.none,
        picker.block_state(.{ .piece_index = 0, .block_index = @intCast(index) }),
    );
    var block: [16384]u8 = @splat(0xaa);
    try transfer.accept(.{ .piece_index = 0, .begin_bytes = 16384, .block = &block });
    try std.testing.expectEqual(@as(usize, 8), transfer.free_pending());
    try std.testing.expectEqual(
        block_picker.BlockState.none,
        picker.block_state(.{ .piece_index = 0, .block_index = 1 }),
    );
}

test "v2 download: choke retains fast extension requests until explicit matching reject" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    transfer.peer.fast_enabled = true;
    try transfer.request_blocks();
    try transfer.control(.choke);
    try std.testing.expectEqual(@as(usize, 0), transfer.free_pending());
    try transfer.request_blocks();
    try std.testing.expectEqual(@as(usize, 8 * 17), writer.buffered().len);
    var rejected: [17]u8 = @splat(0);
    std.mem.writeInt(u32, rejected[0..4], 13, .big);
    rejected[4] = 16;
    std.mem.writeInt(u32, rejected[13..17], 16384, .big);
    try std.testing.expect(try transfer.reject(&rejected) == null);
    try std.testing.expectEqual(@as(usize, 1), transfer.free_pending());
    try std.testing.expectError(error.UnexpectedReject, transfer.reject(&rejected));
    const previous_length = writer.buffered().len;
    try transfer.control(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 16384,
    } });
    try std.testing.expectEqual(previous_length + 17, writer.buffered().len);
    try std.testing.expectEqual(@as(u8, 16), writer.buffered()[previous_length + 4]);
}

fn reject_frame(request: wire.Request) [17]u8 {
    var frame: [17]u8 = undefined;
    std.mem.writeInt(u32, frame[0..4], 13, .big);
    frame[4] = 16;
    std.mem.writeInt(u32, frame[5..9], request.piece_index, .big);
    std.mem.writeInt(u32, frame[9..13], request.begin_bytes, .big);
    std.mem.writeInt(u32, frame[13..17], request.length_bytes, .big);
    return frame;
}

test "v2 download: a fast reject keeps its piece out of claims until the next unchoke" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    transfer.peer.fast_enabled = true;
    try transfer.request_blocks();
    const request = transfer.peer.pending[0].?.request;
    var frame = reject_frame(request);
    try std.testing.expect(try transfer.reject(&frame) == null);
    try std.testing.expectEqual(@as(?u32, 0), transfer.rejected_piece);
    try std.testing.expectEqual(@as(u8, 0), transfer.claim_mask()[0]);
    const before = writer.buffered().len;
    try transfer.request_blocks();
    try std.testing.expectEqual(before, writer.buffered().len);
    try transfer.control(.unchoke);
    try std.testing.expectEqual(@as(?u32, null), transfer.rejected_piece);
    try std.testing.expectEqual(@as(u8, 0x80), transfer.claim_mask()[0]);
    try transfer.request_blocks();
    try std.testing.expectEqual(before + 17, writer.buffered().len);
}

test "v2 download: a reject from a peer without the fast extension ends only that peer" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    try transfer.request_blocks();
    const request = transfer.peer.pending[0].?.request;
    var frame = reject_frame(request);
    try std.testing.expectError(error.RequestRejected, transfer.reject(&frame));
    try std.testing.expectEqual(peer_failure.Scope.peer, session_scope(error.RequestRejected));
    const picker = &test_swarm.shared.workspace.picker;
    try std.testing.expectEqual(block_picker.BlockState.none, picker.block_state(.{
        .piece_index = request.piece_index,
        .block_index = request.begin_bytes / wire.block_bytes_max,
    }));
}

const FallbackCase = enum { hybrid, bad_sha1, pure_v2 };
const fallback_payloads = [_][]const u8{ "abc", "de" };

fn fallback_torrent(
    source: []u8,
    buffers: torrent_module.Buffers,
    scenario: FallbackCase,
) !torrent_module.Torrent {
    var writer: Io.Writer = .fixed(source);
    try writer.writeAll("d4:infod9:file treed");
    for (fallback_payloads, 0..) |payload, index| {
        try writer.print("1:{c}d0:d6:lengthi{d}e11:pieces root32:", .{
            @as(u8, 'a') + @as(u8, @intCast(index)), payload.len,
        });
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(payload, &hash, .{});
        try writer.writeAll(&hash);
        try writer.writeAll("ee");
    }
    try writer.writeAll("e");
    if (scenario != .pure_v2) {
        try writer.writeAll("5:filesld6:lengthi3e4:pathl1:aee" ++
            "d4:attr1:p6:lengthi16381e4:pathl4:.pad5:16381ee" ++
            "d6:lengthi2e4:pathl1:beee");
    }
    try writer.writeAll("12:meta versioni2e4:name1:t12:piece lengthi16384e");
    if (scenario != .pure_v2) {
        try writer.writeAll("6:pieces40:");
        var digest = std.crypto.hash.Sha1.init(.{});
        digest.update("abc");
        const padding: [16381]u8 = @splat(0);
        digest.update(&padding);
        var hash: [20]u8 = undefined;
        digest.final(&hash);
        if (scenario == .bad_sha1) hash[0] ^= 1;
        try writer.writeAll(&hash);
        std.crypto.hash.Sha1.hash("de", &hash, .{});
        try writer.writeAll(&hash);
    }
    try writer.writeAll("e12:piece layersdee");
    return torrent_module.parse(writer.buffered(), buffers);
}

const FallbackPeer = struct {
    io: Io,
    server: *Io.net.Server,
    torrent: torrent_module.Torrent,
    scenario: FallbackCase,
    accepted: u8 = 0,
    requests: u8 = 0,
    selected_files: u64 = std.math.maxInt(u64),

    fn run(self: *FallbackPeer) !void {
        const count: u8 = if (self.scenario == .pure_v2) 1 else 2;
        var identity: [20]u8 = undefined;
        for (0..count) |index| {
            const stream = try connect.accept(self.io, self.server, timeout_ms(3000));
            defer stream.close(self.io);
            self.accepted += 1;
            var frame: [256]u8 = undefined;
            const channel: tcp.Channel = .{
                .network = .{ .io = self.io, .stream = stream, .timeout = timeout_ms(3000) },
                .frame = &frame,
                .layout = try layout_module.layout_for(self.torrent),
            };
            const hash = if (index == 0)
                self.torrent.info_hash[0..20].*
            else
                self.torrent.hybrid.?.info_hash;
            const incoming = try fallback_handshake(channel, hash);
            if (index == 0) {
                identity = incoming.peer_id;
                continue;
            }
            try std.testing.expectEqualSlices(u8, &identity, &incoming.peer_id);
            var encoded: [68]u8 = undefined;
            try write_raw(channel, try handshake.encode_handshake(.{
                .info_hash = hash,
                .peer_id = @splat(0x19),
            }, &encoded));
            try self.transfer(channel);
            if (self.scenario == .bad_sha1) drain(channel);
        }
    }

    fn drain(channel: tcp.Channel) void {
        while (true) _ = channel.receive() catch return;
    }

    fn transfer(self: *FallbackPeer, channel: tcp.Channel) !void {
        try channel.send(.{ .bitfield = "\xc0" });
        try channel.send(.unchoke);
        const initial = try channel.receive();
        if (initial != .bitfield) return error.TestUnexpectedResult;
        try std.testing.expectEqualSlices(u8, "\x00", initial.bitfield);
        try std.testing.expect((try channel.receive()) == .interested);
        const count: u32 = if (self.scenario == .bad_sha1) 1 else fallback_payloads.len;
        var wanted: u8 = 0;
        for (0..count) |index| {
            if (self.selected_files & (@as(u64, 1) << @as(u6, @intCast(index))) != 0)
                wanted |= @as(u8, 1) << @intCast(index);
        }
        var served: u8 = 0;
        var haves: u8 = 0;
        while (served != wanted or (self.scenario != .bad_sha1 and haves != wanted)) {
            switch (try channel.receive()) {
                .request => |request| {
                    if (request.piece_index >= count) continue;
                    const bit = @as(u8, 1) << @intCast(request.piece_index);
                    try std.testing.expect(wanted & bit != 0 and served & bit == 0);
                    const payload = fallback_payloads[request.piece_index];
                    try std.testing.expectEqual(@as(u32, 0), request.begin_bytes);
                    const length: u32 = @intCast(payload.len);
                    try std.testing.expectEqual(length, request.length_bytes);
                    self.requests += 1;
                    served |= bit;
                    try channel.send(.{ .piece = .{
                        .piece_index = request.piece_index,
                        .begin_bytes = request.begin_bytes,
                        .block = payload,
                    } });
                },
                .have => |index| {
                    try std.testing.expect(index < count);
                    haves |= @as(u8, 1) << @intCast(index);
                },
                else => return error.TestUnexpectedResult,
            }
        }
    }
};

fn timeout_ms(value: u32) Io.Timeout {
    return .{ .duration = .{ .clock = .awake, .raw = .fromMilliseconds(value) } };
}

fn fallback_handshake(channel: tcp.Channel, hash: [20]u8) !handshake.Handshake {
    const network = channel.network orelse return error.NoTransport;
    var bytes: [68]u8 = undefined;
    var offset: usize = 0;
    while (offset < bytes.len) {
        var slices = [_][]u8{bytes[offset..]};
        const result = try network.io.operateTimeout(.{ .net_read = .{
            .socket_handle = network.stream.socket.handle,
            .data = &slices,
        } }, network.operation_timeout());
        const count = (try result.net_read).data_len;
        if (count == 0) return error.EndOfStream;
        offset += count;
    }
    return (try handshake.decode_handshake(&bytes, .{
        .info_hash = hash,
        .peer_id = @splat(0x71),
    })).handshake;
}

fn test_fallback(scenario: FallbackCase) !void {
    return test_fallback_transport(scenario, false);
}

fn test_fallback_transport(scenario: FallbackCase, fallback: bool) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var source: [1024]u8 = undefined;
    var nodes: [128]@import("../bencode.zig").Node = undefined;
    var entries: [4]torrent_module.File = undefined;
    var paths: [8]@import("../bencode.zig").Span = undefined;
    const torrent = try fallback_torrent(&source, .{
        .nodes = &nodes,
        .files = &entries,
        .path_components = &paths,
    }, scenario);
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var peer: FallbackPeer = .{
        .io = io,
        .server = &server,
        .torrent = torrent,
        .scenario = scenario,
    };
    var future = try io.concurrent(FallbackPeer.run, .{&peer});
    defer future.cancel(io) catch {};
    var parent: [4096]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    var progress: progress_module.Progress = .{};
    var monitor: network_module.Monitor = .{};
    const result = fetch(io, torrent, .{
        .transport = if (fallback) .utp else .tcp,
        .transport_fallback = fallback,
        .address = server.socket.address,
        .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..parent_len]}),
        .timeout_ms = std.math.maxInt(u32),
        .peer_timeout_ms = 500,
        .peer_id = @splat(0x71),
        .progress = &progress,
        .network = &monitor,
    }, scratch);
    if (scenario == .hybrid) try result else if (scenario == .bad_sha1) {
        try std.testing.expectError(error.HybridInconsistent, result);
    } else try std.testing.expectError(error.EndOfStream, result);
    try future.await(io);
    try std.testing.expectEqual(@as(u8, if (scenario == .pure_v2) 1 else 2), peer.accepted);
    try std.testing.expectEqual(@as(u8, switch (scenario) {
        .hybrid => 2,
        .bad_sha1 => 1,
        .pure_v2 => 0,
    }), peer.requests);
    try std.testing.expectEqual(
        @as(u64, if (scenario == .hybrid) 5 else 0),
        progress.written_bytes.load(.acquire),
    );
    try std.testing.expectEqual(@as(u32, 0), monitor.active_connections.load(.acquire));
    if (scenario == .hybrid) try expect_fallback_files(io, temporary.dir);
}

fn expect_fallback_files(io: Io, directory: Io.Dir) !void {
    for (fallback_payloads, 0..) |payload, index| {
        var path: [16]u8 = undefined;
        const name = try std.fmt.bufPrint(&path, "out/{c}", .{
            @as(u8, 'a') + @as(u8, @intCast(index)),
        });
        const file = try directory.openFile(io, name, .{});
        defer file.close(io);
        var bytes: [3]u8 = undefined;
        const count = try file.readPositionalAll(io, &bytes, 0);
        try std.testing.expectEqualStrings(payload, bytes[0..count]);
    }
}

test "v2 download: hybrid retries v1 handshake with stable identity and no padding requests" {
    try test_fallback(.hybrid);
}

test "v2 download: v1 fallback still rejects incorrect SHA1 before storage writes" {
    try test_fallback(.bad_sha1);
}

test "v2 download: pure v2 never retries with a v1 identity" {
    try test_fallback(.pure_v2);
}

test "v2 download: handshake fallback excludes integrity storage and resource errors" {
    for ([_]anyerror{ error.EndOfStream, error.InfoHashMismatch, error.Timeout }) |err| {
        try std.testing.expect(handshake_fallback(err));
    }
    for ([_]anyerror{
        error.HashMismatch, error.InvalidMerkleLayer, error.AccessDenied,
        error.NoSpaceLeft,  error.Canceled,           error.SystemResources,
    }) |err| try std.testing.expect(!handshake_fallback(err));
}

const UploadFixture = struct {
    temporary: std.testing.TmpDir = undefined,
    scratch: *Workspace = undefined,
    source: [1024]u8 = undefined,
    nodes: [128]@import("../bencode.zig").Node = undefined,
    entries: [4]torrent_module.File = undefined,
    paths: [8]@import("../bencode.zig").Span = undefined,
    torrent: torrent_module.Torrent = undefined,
    storage: files.Storage = undefined,
    output: [65536]u8 = undefined,
    writer: Io.Writer = undefined,
    monitor: network_module.Monitor = .{},
    progress: progress_module.Progress = .{},
    transfer: Transfer = undefined,
    shared: v2_swarm.Shared = undefined,

    fn init(self: *UploadFixture, scenario: FallbackCase) !void {
        in_place.assign_defaults(@TypeOf(self.*), self);
        const io = testing_io;
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.scratch = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.scratch);
        self.torrent = try fallback_torrent(&self.source, .{
            .nodes = &self.nodes,
            .files = &self.entries,
            .path_components = &self.paths,
        }, scenario);
        var parent: [4096]u8 = undefined;
        const parent_len = try self.temporary.dir.realPath(io, &parent);
        var path: [4096]u8 = undefined;
        self.storage = try storage_module.open(io, self.torrent, .{
            .path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..parent_len]}),
        }, &self.scratch.storage);
        errdefer self.storage.close(io);
        try self.storage.write(io, "abcde", 0);
        @memset(&self.scratch.verified, 0);
        @memset(self.scratch.scratch_piece(), 0x5a);
        self.writer = .fixed(&self.output);
        const layout = try layout_module.layout_for(self.torrent);
        self.transfer = .{
            .io = io,
            .torrent = self.torrent,
            .storage = self.storage,
            .scratch = self.scratch,
            .space = &self.scratch.peers[0],
            .finish_ms = now_ms(io) + 3000,
            .channel = .{
                .writer = &self.writer,
                .frame = &self.scratch.peers[0].outgoing,
                .layout = layout,
            },
            .peer = try state.Peer.init(
                layout,
                &self.scratch.peers[0].available,
                self.scratch.peers[0].pending[0..test_requests_max],
            ),
            .network = &self.monitor,
            .progress = &self.progress,
        };
    }

    fn attach_shared(self: *UploadFixture) !void {
        const plan = try v2_selection.Plan.init_native(self.torrent, .{
            .bits = 0,
            .explicit = false,
        });
        try fill_priorities(self.torrent, self.scratch, plan.files);
        self.scratch.candidates = .{};
        const candidate = try self.scratch.candidates.admit_direct(.{ .ip4 = .loopback(7) });
        try self.scratch.candidates.activate(candidate);
        self.shared = try v2_swarm.Shared.init(.{
            .io = testing_io,
            .torrent = self.torrent,
            .storage = self.storage,
            .workspace = &self.scratch.swarm,
            .candidates = &self.scratch.candidates,
            .verified = self.scratch.verified[0..v2_swarm.bitmap_length(self.torrent.piece_count)],
            .priorities = self.scratch.priorities[0..self.torrent.piece_count],
            .finish_ms = self.transfer.finish_ms,
            .seed = 1,
            .config = .{ .progress = &self.progress },
        });
        self.transfer.shared = &self.shared;
        try self.shared.connect_worker(0, candidate);
    }

    fn deinit(self: *UploadFixture) void {
        self.storage.close(testing_io);
        std.testing.allocator.destroy(self.scratch);
        self.temporary.cleanup();
    }

    fn reset_output(self: *UploadFixture) void {
        self.writer = .fixed(&self.output);
    }

    fn interested(self: *UploadFixture) !void {
        self.reset_output();
        try self.transfer.control(.interested);
        try std.testing.expect(!self.transfer.peer.local_choking);
        try std.testing.expectEqual(@as(u8, 1), self.writer.buffered()[4]);
        self.reset_output();
    }
};

const upload_first: wire.Request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };

fn expect_upload_reject(fixture: *UploadFixture, request: wire.Request) !void {
    fixture.reset_output();
    try fixture.transfer.control(.{ .request = request });
    const encoded = fixture.writer.buffered();
    try std.testing.expectEqual(@as(usize, 17), encoded.len);
    try std.testing.expectEqual(@as(u8, 16), encoded[4]);
    try std.testing.expectEqual(request.piece_index, std.mem.readInt(u32, encoded[5..9], .big));
    try std.testing.expectEqual(request.begin_bytes, std.mem.readInt(u32, encoded[9..13], .big));
    try std.testing.expectEqual(request.length_bytes, std.mem.readInt(u32, encoded[13..17], .big));
}

test "v2 download: uploads require verified pieces interest and bounded quota" {
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.hybrid);
    defer fixture.deinit();
    mark(&fixture.scratch.verified, 0);
    try expect_upload_reject(&fixture, upload_first);
    try fixture.interested();
    try expect_upload_reject(&fixture, .{
        .piece_index = 1,
        .begin_bytes = 0,
        .length_bytes = 2,
    });
    try std.testing.expectEqual(@as(u16, 0), fixture.transfer.upload_requests);
    fixture.transfer.upload_requests = upload_requests_max;
    fixture.transfer.upload_window_start_ms = now_ms(testing_io);
    try expect_upload_reject(&fixture, upload_first);
    try std.testing.expectEqual(@as(u64, 0), fixture.monitor.uploaded_bytes.load(.acquire));
    fixture.transfer.protocol_v2 = false;
    fixture.reset_output();
    try fixture.transfer.control(.{ .request = upload_first });
    try std.testing.expectEqual(@as(usize, 5), fixture.writer.buffered().len);
    try std.testing.expectEqual(@as(u8, 0), fixture.writer.buffered()[4]);
    try std.testing.expect(fixture.transfer.peer.local_choking);
    fixture.reset_output();
    try fixture.transfer.control(.{ .request = upload_first });
    try std.testing.expectEqual(@as(usize, 0), fixture.writer.buffered().len);
}

test "v2 download: the upload quota is a window that reopens instead of a lifetime cap" {
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.hybrid);
    defer fixture.deinit();
    mark(&fixture.scratch.verified, 0);
    try fixture.interested();
    const current_ms = now_ms(testing_io);
    fixture.transfer.upload_requests = upload_requests_max;
    fixture.transfer.upload_window_start_ms = current_ms;
    try expect_upload_reject(&fixture, upload_first);
    fixture.transfer.upload_window_start_ms = current_ms - upload_window_ms;
    fixture.reset_output();
    try fixture.transfer.control(.{ .request = upload_first });
    const encoded = fixture.writer.buffered();
    const message = (try wire.decode(encoded, try fixture.transfer.upload_layout())).message;
    if (message != .piece) return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("abc", message.piece.block);
    try std.testing.expectEqual(@as(u16, 1), fixture.transfer.upload_requests);
}

test "v2 download: a full rate limited upload queue refuses the request and keeps the peer" {
    const io = testing_io;
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.hybrid);
    defer fixture.deinit();
    mark(&fixture.scratch.verified, 0);
    var controller: transfer_rates.Controller = .{};
    try controller.configure(io, 1, .{ .upload_limit_bytes_s = 0 });
    fixture.transfer.uploads = upload_rates.Queue.bounded(io, .{
        .controller = &controller,
        .index = 1,
    }, 1);
    try fixture.interested();
    try fixture.transfer.control(.{ .request = upload_first });
    try std.testing.expectEqual(@as(usize, 0), fixture.writer.buffered().len);
    try std.testing.expectEqual(@as(u16, 1), fixture.transfer.uploads.count);
    try expect_upload_reject(&fixture, .{ .piece_index = 0, .begin_bytes = 1, .length_bytes = 2 });
    try std.testing.expectEqual(@as(u16, 1), fixture.transfer.uploads.count);
}

test "v2 download: a piece checked once in the swarm is later served by a trusted read" {
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.hybrid);
    defer fixture.deinit();
    mark(&fixture.scratch.verified, 0);
    try fixture.attach_shared();
    try fixture.interested();
    try std.testing.expect(!try fixture.shared.upload_checked(0));
    try fixture.transfer.control(.{ .request = upload_first });
    try std.testing.expect(try fixture.shared.upload_checked(0));
    try fixture.storage.write(testing_io, "X", 0);
    fixture.reset_output();
    try fixture.transfer.control(.{ .request = upload_first });
    const encoded = fixture.writer.buffered();
    const message = (try wire.decode(encoded, try fixture.transfer.upload_layout())).message;
    if (message != .piece) return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("Xbc", message.piece.block);
}

test "v2 download: the hash request budget is a window that reopens instead of a lifetime cap" {
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.pure_v2);
    defer fixture.deinit();
    const root = fixture.torrent.source[fixture.torrent.files[0].pieces_root.?.start..][0..32];
    const request: hash_wire.Request = .{
        .root = root.*,
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 0,
    };
    var frame: [hash_wire.header_bytes]u8 = undefined;
    const encoded = try hash_wire.encode(.{ .request = request }, &frame);
    fixture.transfer.hash_requests = hash_service.requests_max;
    fixture.transfer.hash_window_start_ms = now_ms(testing_io);
    try std.testing.expectError(
        error.TooManyPackets,
        fixture.transfer.receive_hash_request(encoded),
    );
    try std.testing.expectEqual(@as(usize, 0), fixture.writer.buffered().len);
    fixture.transfer.hash_window_start_ms -= hash_window_ms;
    try std.testing.expect(try fixture.transfer.receive_hash_request(encoded) == null);
    const reply = try hash_wire.decode(fixture.writer.buffered());
    if (reply == .request) return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u32, 1), fixture.transfer.hash_requests);
}

test "v2 download: discovered addresses beyond a full candidate pool are dropped not fatal" {
    var pool: candidates_module.Pool = .{};
    for (0..candidates_module.peers_max) |index| {
        const address: Io.net.IpAddress = .{ .ip4 = .{
            .bytes = .{ 10, 0, @intCast(index / 250), @intCast(index % 250 + 1) },
            .port = 6881,
        } };
        _ = try pool.admit_direct(address);
    }
    const extra: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 9, 9, 9 }, .port = 6881 } };
    try std.testing.expectError(error.TooManyPeers, pool.admit_direct(extra));
    try std.testing.expectEqual(@as(?u8, null), try admit_discovered(&pool, extra));
    const known: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 0, 0, 1 }, .port = 6881 } };
    try std.testing.expectEqual(@as(?u8, 0), try admit_discovered(&pool, known));
    const portless: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 10, 9, 9, 9 }, .port = 0 } };
    try std.testing.expectError(error.InvalidPort, admit_discovered(&pool, portless));
}

test "v2 download: captured uploads include virtual padding and preserve partial download bytes" {
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.hybrid);
    defer fixture.deinit();
    mark(&fixture.scratch.verified, 0);
    try fixture.interested();
    try fixture.transfer.control(.{ .request = .{
        .piece_index = 0,
        .begin_bytes = 2,
        .length_bytes = 4,
    } });
    const encoded = fixture.writer.buffered();
    const message = (try wire.decode(encoded, try fixture.transfer.upload_layout())).message;
    if (message != .piece) return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("c\x00\x00\x00", message.piece.block);
    try std.testing.expectEqual(@as(u64, 4), fixture.monitor.uploaded_bytes.load(.acquire));
    try std.testing.expect(std.mem.allEqual(u8, fixture.scratch.scratch_piece(), 0x5a));
    var leaves: [64]merkle.Hash = undefined;
    try std.testing.expectEqual(
        @as(usize, 1),
        try fixture.transfer.read_piece_hashes(0, 0, &leaves),
    );
    var expected: merkle.Hash = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &expected, .{});
    try std.testing.expectEqualSlices(u8, &expected, &leaves[0]);
    try std.testing.expectError(
        error.HashUnavailable,
        fixture.transfer.read_piece_hashes(1, 0, &leaves),
    );
    try std.testing.expect(std.mem.allEqual(u8, fixture.scratch.scratch_piece(), 0x5a));
    fixture.reset_output();
    try fixture.transfer.control(.{ .cancel = upload_first });
    try std.testing.expectEqual(@as(usize, 0), fixture.writer.buffered().len);
}

test "v2 download: upload revalidation rejects SHA1 mismatch corruption and expired reads" {
    for ([_]FallbackCase{ .hybrid, .bad_sha1 }) |scenario| {
        var fixture: UploadFixture = undefined;
        in_place.assign_defaults(UploadFixture, &fixture);
        try fixture.init(scenario);
        defer fixture.deinit();
        mark(&fixture.scratch.verified, 0);
        try fixture.interested();
        if (scenario == .hybrid) try fixture.storage.write(testing_io, "X", 0);
        try std.testing.expectError(
            error.HashMismatch,
            fixture.transfer.control(.{ .request = upload_first }),
        );
        try std.testing.expectEqual(@as(usize, 0), fixture.writer.buffered().len);
        try std.testing.expectEqual(@as(u64, 0), fixture.monitor.uploaded_bytes.load(.acquire));
        try std.testing.expect(std.mem.allEqual(u8, fixture.scratch.scratch_piece(), 0x5a));
    }
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.hybrid);
    defer fixture.deinit();
    mark(&fixture.scratch.verified, 0);
    try fixture.interested();
    fixture.transfer.finish_ms = now_ms(testing_io) - 1;
    try std.testing.expectError(
        error.Timeout,
        fixture.transfer.control(.{ .request = upload_first }),
    );
    try std.testing.expectEqual(@as(usize, 0), fixture.writer.buffered().len);
}

fn have_order(scenario: FallbackCase) !void {
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(scenario);
    defer fixture.deinit();
    try fixture.storage.write(testing_io, "zzz", 0);
    var frame: [32]u8 = undefined;
    const bytes = try wire.encode(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = "abc",
    } }, fixture.transfer.channel.layout, &frame);
    var reader: Io.Reader = .fixed(bytes);
    fixture.transfer.channel.reader = &reader;
    _ = try fixture.transfer.peer.receive(.{ .bitfield = "\x80" });
    _ = try fixture.transfer.peer.receive(.unchoke);
    fixture.transfer.peer.local_interested = true;
    try fixture.attach_shared();
    @memset(&fixture.scratch.peers[0].advertised, 0);
    try fixture.transfer.request_blocks();
    const message = try fixture.transfer.channel.receive();
    const result = deliver: {
        fixture.transfer.accept(message.piece) catch |err| break :deliver err;
        break :deliver fixture.transfer.advertise_verified();
    };
    if (scenario == .bad_sha1) {
        try std.testing.expectError(error.HybridInconsistent, result);
        try std.testing.expectEqual(@as(usize, 17), fixture.writer.buffered().len);
        try std.testing.expect(!has(&fixture.scratch.verified, 0));
    } else {
        try result;
        const encoded = fixture.writer.buffered();
        try std.testing.expectEqual(@as(usize, 26), encoded.len);
        const have = (try wire.decode(encoded[17..], fixture.transfer.channel.layout)).message;
        if (have != .have) return error.TestUnexpectedResult;
        try std.testing.expectEqual(@as(u32, 0), have.have);
        try std.testing.expect(has(&fixture.scratch.verified, 0));
    }
    var actual: [3]u8 = undefined;
    try std.testing.expectEqual(
        @as(usize, 3),
        try fixture.storage.read(testing_io, &actual, 0),
    );
    try std.testing.expectEqualStrings(if (scenario == .bad_sha1) "zzz" else "abc", &actual);
}

test "v2 download: HAVE follows verified writes and never follows failed integrity" {
    try have_order(.hybrid);
    try have_order(.bad_sha1);
}

test "v2 download: initial bitfield precedes interest and advertises only verified pieces" {
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.hybrid);
    defer fixture.deinit();
    mark(&fixture.scratch.verified, 0);
    mark(&fixture.scratch.verified, 1);
    try fixture.attach_shared();
    try fixture.transfer.download_inner();
    const bytes = fixture.writer.buffered();
    try std.testing.expectEqual(@as(usize, 11), bytes.len);
    const first = (try wire.decode(bytes[0..6], fixture.transfer.channel.layout)).message;
    if (first != .bitfield) return error.TestUnexpectedResult;
    try std.testing.expectEqualSlices(u8, "\xc0", first.bitfield);
    const second = (try wire.decode(bytes[6..], fixture.transfer.channel.layout)).message;
    try std.testing.expect(second == .interested);
}

test "v2 download: invalid upload ranges reject without weakening received block validation" {
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.pure_v2);
    defer fixture.deinit();
    mark(&fixture.scratch.verified, 0);
    try fixture.interested();
    try expect_upload_reject(&fixture, .{
        .piece_index = 0,
        .begin_bytes = 3,
        .length_bytes = 1,
    });
    try expect_upload_reject(&fixture, .{
        .piece_index = std.math.maxInt(u32),
        .begin_bytes = 0,
        .length_bytes = 1,
    });
    try expect_upload_reject(&fixture, .{
        .piece_index = 0,
        .begin_bytes = std.math.maxInt(u32),
        .length_bytes = 16384,
    });
    try std.testing.expectEqual(@as(u16, 0), fixture.transfer.upload_requests);
    try std.testing.expectEqual(@as(u64, 0), fixture.monitor.uploaded_bytes.load(.acquire));
    try std.testing.expect(std.mem.allEqual(u8, fixture.scratch.scratch_piece(), 0x5a));
}

const SelectionFixture = struct {
    temporary: std.testing.TmpDir = undefined,
    scratch: *Workspace = undefined,
    source: [1024]u8 = undefined,
    nodes: [128]@import("../bencode.zig").Node = undefined,
    files: [4]torrent_module.File = undefined,
    paths: [8]@import("../bencode.zig").Span = undefined,
    torrent: torrent_module.Torrent = undefined,

    fn init(self: *SelectionFixture, empty: bool) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.scratch = try std.testing.allocator.create(Workspace);
        errdefer std.testing.allocator.destroy(self.scratch);
        const buffers: torrent_module.Buffers = .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        };
        self.torrent = if (empty) try torrent_module.parse(
            "d4:infod9:file treed1:ad0:d6:lengthi0eeee" ++
                "12:meta versioni2e4:name1:t12:piece lengthi16384ee12:piece layersdee",
            buffers,
        ) else try fallback_torrent(&self.source, buffers, .hybrid);
    }

    fn deinit(self: *SelectionFixture) void {
        std.testing.allocator.destroy(self.scratch);
        self.temporary.cleanup();
    }

    fn output_path(self: *SelectionFixture, output: []u8) ![]const u8 {
        var parent: [4096]u8 = undefined;
        const length = try self.temporary.dir.realPath(testing_io, &parent);
        return std.fmt.bufPrint(output, "{s}/selected", .{parent[0..length]});
    }
};

const LateVerification = struct {
    shared: *v2_swarm.Shared,

    fn run(self: LateVerification) !void {
        try testing_io.sleep(.fromMilliseconds(2 * seed_receive.poll_ms), .awake);
        try self.shared.lock();
        defer self.shared.unlock();
        self.shared.remaining = 0;
        self.shared.verify_jobs.running = 0;
        self.shared.settled.set(testing_io);
    }
};

fn wait_after_disconnect(verified_late: bool) !void {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const transfer = try test_transfer(scratch, &writer);
    const shared = &test_swarm.shared;
    shared.config.peers_max = 1;
    var connection: Connection = .{
        .io = testing_io,
        .torrent = transfer.torrent,
        .scratch = scratch,
        .finish_ms = transfer.finish_ms,
        .peer_id = @splat(3),
        .layout = transfer.channel.layout,
        .options = .{ .address = .{ .ip4 = .loopback(1) }, .output_path = "unused-wait" },
        .shared = shared,
    };
    var swarm: SwarmRun = .{ .primary = &connection, .primary_failure = error.EndOfStream };
    swarm.primary_done.set(testing_io);
    if (!verified_late) return swarm.wait(shared);
    shared.verify_jobs.running = 1;
    const late: LateVerification = .{ .shared = shared };
    var future = try testing_io.concurrent(LateVerification.run, .{late});
    defer future.cancel(testing_io) catch {};
    try swarm.wait(shared);
}

test "v2 download: a peer that leaves while its last piece is verified does not fail" {
    try wait_after_disconnect(true);
    try std.testing.expectError(error.EndOfStream, wait_after_disconnect(false));
}

fn wait_running(swarm: *const SwarmRun, count: u32) !void {
    for (0..1000) |_| {
        if (swarm.running.load(.acquire) == count) return;
        try testing_io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

fn expect_settled(swarm: *const SwarmRun, count: u32) !void {
    try testing_io.sleep(.fromMilliseconds(4 * seed_receive.poll_ms), .awake);
    try std.testing.expectEqual(count, swarm.running.load(.acquire));
}

test "v2 download: a helper starts only when every other one has a peer" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const transfer = try test_transfer(scratch, &writer);
    scratch.candidates = .{};
    const shared = &test_swarm.shared;
    shared.config.peers_max = 3;
    var connection: Connection = .{
        .io = testing_io,
        .torrent = transfer.torrent,
        .scratch = scratch,
        .finish_ms = transfer.finish_ms,
        .peer_id = @splat(3),
        .layout = transfer.channel.layout,
        .options = .{ .address = .{ .ip4 = .loopback(1) }, .output_path = "unused-helpers" },
        .shared = shared,
    };
    var swarm: SwarmRun = .{ .primary = &connection, .template = connection };
    defer swarm.stop();
    var waiting = try testing_io.concurrent(SwarmRun.wait, .{ &swarm, shared });
    defer waiting.cancel(testing_io) catch {};
    try wait_running(&swarm, 1);
    try expect_settled(&swarm, 1);
    swarm.engage(shared);
    try wait_running(&swarm, 2);
    swarm.rest();
    swarm.engage(shared);
    try expect_settled(&swarm, 2);
    swarm.engage(shared);
    try expect_settled(&swarm, 2);
    try (LateVerification{ .shared = shared }).run();
    try waiting.await(testing_io);
}

fn wait_released(
    start: *Io.Event,
    swarm: *SwarmRun,
    shared: *v2_swarm.Shared,
) anyerror!void {
    try start.wait(testing_io);
    return swarm.wait(shared);
}

test "v2 download: helpers without memory start once memory is back" {
    if (comptime @import("builtin").os.tag != .windows) return error.SkipZigTest;
    const CommitLimit = @import("engine_commit_limit_test.zig").CommitLimit;
    const allocator = std.heap.page_allocator;
    const limit: CommitLimit = try .init();
    defer limit.deinit();
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    scratch.candidates = .{};
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const transfer = try test_transfer(scratch, &writer);
    const shared = &test_swarm.shared;
    shared.config.peers_max = 3;
    var arena = try download_peers.Arena.init(allocator, 3);
    defer arena.deinit(allocator);
    try arena.region().commit_base();
    var connection: Connection = .{
        .io = testing_io,
        .torrent = transfer.torrent,
        .scratch = scratch,
        .finish_ms = transfer.finish_ms,
        .peer_id = @splat(3),
        .layout = transfer.channel.layout,
        .options = .{
            .address = .{ .ip4 = .loopback(1) },
            .output_path = "unused-helpers",
            .peer_memory = arena,
        },
        .shared = shared,
    };
    var swarm: SwarmRun = .{ .primary = &connection, .template = connection };
    defer swarm.stop();
    var start: Io.Event = .unset;
    var waiting = try testing_io.concurrent(wait_released, .{ &start, &swarm, shared });
    defer waiting.cancel(testing_io) catch {};
    try limit.allow(0);
    start.set(testing_io);
    try expect_settled(&swarm, 0);
    try limit.lift();
    try wait_running(&swarm, 1);
    swarm.engage(shared);
    try wait_running(&swarm, 2);
    try (LateVerification{ .shared = shared }).run();
    try waiting.await(testing_io);
}

test "v2 download: selection requests only wanted pieces omits files and resumes offline" {
    const io = testing_io;
    var fixture: SelectionFixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var peer: FallbackPeer = .{
        .io = io,
        .server = &server,
        .torrent = fixture.torrent,
        .scenario = .hybrid,
        .selected_files = 2,
    };
    var future = try io.concurrent(FallbackPeer.run, .{&peer});
    defer future.cancel(io) catch {};
    var path: [4096]u8 = undefined;
    var progress: progress_module.Progress = .{};
    var options: Options = .{
        .address = server.socket.address,
        .output_path = try fixture.output_path(&path),
        .selected_files = 2,
        .peer_id = @splat(0x71),
        .progress = &progress,
    };
    try fetch(io, fixture.torrent, options, fixture.scratch);
    try future.await(io);
    try std.testing.expectEqual(@as(u8, 1), peer.requests);
    try std.testing.expectEqual(@as(u8, 0x40), fixture.scratch.verified[0]);
    try std.testing.expectEqual(@as(u64, 2), progress.total_bytes.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), progress.piece_count.load(.acquire));
    try std.testing.expectEqual(@as(u64, 2), progress.written_bytes.load(.acquire));
    try std.testing.expectError(
        error.FileNotFound,
        fixture.temporary.dir.openFile(io, "selected/a", .{}),
    );
    var bytes: [4]u8 = undefined;
    try std.testing.expectEqualStrings(
        "de",
        try fixture.temporary.dir.readFile(io, "selected/b", &bytes),
    );
    options.resume_existing = true;
    options.address = .{ .ip4 = .loopback(1) };
    progress.reset();
    try fetch(io, fixture.torrent, options, fixture.scratch);
    try std.testing.expectEqual(@as(u64, 2), progress.verified_bytes.load(.acquire));
    try std.testing.expectEqual(@as(u64, 0), progress.written_bytes.load(.acquire));
    try std.testing.expectEqual(@as(u8, 0x40), fixture.scratch.verified[0]);
}

test "v2 download: zero selection and selected empty files flush without a peer or fake bits" {
    const io = testing_io;
    for ([_]bool{ false, true }) |empty| {
        var fixture: SelectionFixture = undefined;
        try fixture.init(empty);
        defer fixture.deinit();
        var path: [4096]u8 = undefined;
        var progress: progress_module.Progress = .{};
        var live: stream_module.Live = .{};
        defer live.close(io);
        const mask: u64 = if (empty) 1 else 0;
        try fetch(io, fixture.torrent, .{
            .address = .{ .ip4 = .loopback(1) },
            .output_path = try fixture.output_path(&path),
            .selected_files = mask,
            .progress = &progress,
            .live = &live,
        }, fixture.scratch);
        try std.testing.expectEqual(progress_module.Phase.completed, progress.phase.load(.acquire));
        try std.testing.expectEqual(@as(u64, 0), progress.total_bytes.load(.acquire));
        try std.testing.expectEqual(@as(u32, 0), progress.piece_count.load(.acquire));
        try std.testing.expect(std.mem.allEqual(u8, &fixture.scratch.verified, 0));
        try std.testing.expectEqual(mask, live.selected_files.load(.acquire));
        try std.testing.expectEqual(fixture.torrent.files.len, (try live.metadata_v2()).files.len);
        if (!empty) try std.testing.expectError(
            error.FileNotSelected,
            v2_stream.prioritize(&live, fixture.torrent, 0, 0, 1),
        );
    }
}

fn trusted_resume_options(fixture: *SelectionFixture, path: []u8) !Options {
    try fixture.temporary.dir.createDir(testing_io, "selected", .default_dir);
    try fixture.temporary.dir.writeFile(testing_io, .{
        .sub_path = "selected/b",
        .data = "XY",
    });
    return .{
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.output_path(path),
        .selected_files = 2,
        .resume_existing = true,
        .peer_id = @splat(0x72),
    };
}

test "v2 download: trusted resume bits skip rehash and publish verified progress" {
    const io = testing_io;
    var fixture: SelectionFixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    try std.testing.expectEqual(@as(u32, 2), fixture.torrent.piece_count);
    var path: [4096]u8 = undefined;
    var progress: progress_module.Progress = .{};
    var live: stream_module.Live = .{};
    defer live.close(io);
    var options = try trusted_resume_options(&fixture, &path);
    options.progress = &progress;
    options.live = &live;
    options.verified_pieces = &.{0xc0};
    try fetch(io, fixture.torrent, options, fixture.scratch);
    try std.testing.expectEqual(@as(u8, 0x40), fixture.scratch.verified[0]);
    try std.testing.expectEqual(@as(u8, 0x40), live.verified[0].load(.acquire));
    try std.testing.expectEqual(@as(u64, 2), progress.verified_bytes.load(.acquire));
    try std.testing.expectEqual(progress_module.Phase.completed, progress.phase.load(.acquire));
    var bytes: [4]u8 = undefined;
    try std.testing.expectEqualStrings(
        "XY",
        try fixture.temporary.dir.readFile(io, "selected/b", &bytes),
    );
}

test "v2 download: invalid trusted resume bits fail before storage access" {
    const io = testing_io;
    var fixture: SelectionFixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    var path: [4096]u8 = undefined;
    var options: Options = .{
        .address = .{ .ip4 = .loopback(1) },
        .output_path = try fixture.output_path(&path),
        .resume_existing = true,
    };
    for ([_][]const u8{ &.{ 0x40, 0 }, &.{0x41}, "" }) |bits| {
        options.verified_pieces = bits;
        const result = fetch(io, fixture.torrent, options, fixture.scratch);
        try std.testing.expectError(error.InvalidResumeBitfield, result);
    }
    options.verified_pieces = &.{0x40};
    options.resume_existing = false;
    const fresh = fetch(io, fixture.torrent, options, fixture.scratch);
    try std.testing.expectError(error.ResumeBitfieldRequiresResume, fresh);
    try std.testing.expectError(
        error.FileNotFound,
        fixture.temporary.dir.openFile(io, "selected", .{}),
    );
}

fn duplicate_torrent(source: []u8, buffers: torrent_module.Buffers) !torrent_module.Torrent {
    var writer: Io.Writer = .fixed(source);
    try writer.writeAll("d4:infod9:file treed");
    var hash: merkle.Hash = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &hash, .{});
    for ([_]u8{ 'a', 'b' }) |name| {
        try writer.print("1:{c}d0:d6:lengthi3e11:pieces root32:", .{name});
        try writer.writeAll(&hash);
        try writer.writeAll("ee");
    }
    try writer.writeAll("e12:meta versioni2e4:name1:t12:piece lengthi16384ee12:piece layersdee");
    return torrent_module.parse(writer.buffered(), buffers);
}

test "v2 download: duplicate roots use a selected verified copy without reading omitted files" {
    const io = testing_io;
    var fixture: SelectionFixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    fixture.torrent = try duplicate_torrent(&fixture.source, .{
        .nodes = &fixture.nodes,
        .files = &fixture.files,
        .path_components = &fixture.paths,
    });
    var path: [4096]u8 = undefined;
    const storage = try storage_module.open(io, fixture.torrent, .{
        .path = try fixture.output_path(&path),
        .selected_files = 2,
    }, &fixture.scratch.storage);
    defer storage.close(io);
    try storage.write(io, "abc", 3);
    @memset(&fixture.scratch.verified, 0);
    mark(&fixture.scratch.verified, 1);
    @memset(fixture.scratch.scratch_piece(), 0x5a);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const layout = try layout_module.layout_for(fixture.torrent);
    var transfer: Transfer = .{
        .io = io,
        .torrent = fixture.torrent,
        .storage = storage,
        .scratch = fixture.scratch,
        .space = &fixture.scratch.peers[0],
        .finish_ms = now_ms(io) + 3000,
        .channel = .{
            .writer = &writer,
            .frame = &fixture.scratch.peers[0].outgoing,
            .layout = layout,
        },
        .peer = try state.Peer.init(
            layout,
            &fixture.scratch.peers[0].available,
            fixture.scratch.peers[0].pending[0..test_requests_max],
        ),
        .selected_files = 2,
    };
    try std.testing.expect(!try transfer.file_available(0));
    try std.testing.expect(try transfer.file_available(1));
    var leaves: [64]merkle.Hash = undefined;
    try std.testing.expectEqual(@as(usize, 1), try transfer.read_piece_hashes(0, 0, &leaves));
    var expected: merkle.Hash = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &expected, .{});
    try std.testing.expectEqualSlices(u8, &expected, &leaves[0]);
    transfer.selected_files = 3;
    try std.testing.expectEqual(@as(usize, 1), try transfer.read_piece_hashes(0, 0, &leaves));
    try std.testing.expectEqualSlices(u8, &expected, &leaves[0]);
    try std.testing.expectError(
        error.FileNotFound,
        fixture.temporary.dir.openFile(io, "selected/a", .{}),
    );
    try std.testing.expect(std.mem.allEqual(u8, fixture.scratch.scratch_piece(), 0x5a));
}

const SlowHandshake = struct {
    io: Io,
    server: *Io.net.Server,
    sent_bytes: usize = 0,

    fn run(self: *SlowHandshake) !void {
        const stream = try connect.accept(self.io, self.server, timeout_ms(2000));
        defer stream.close(self.io);
        var bytes: [handshake.handshake_bytes_len]u8 = undefined;
        _ = try handshake.encode_handshake(.{
            .info_hash = @splat(0x31),
            .peer_id = @splat(0x32),
        }, &bytes);
        for (bytes) |byte| {
            const result = try self.io.operateTimeout(.{ .net_write = .{
                .socket_handle = stream.socket.handle,
                .data = &.{&.{byte}},
            } }, timeout_ms(2000));
            const count = try result.net_write;
            if (count != 1) return error.EndOfStream;
            self.sent_bytes += 1;
            try self.io.sleep(.fromMilliseconds(20), .awake);
        }
    }
};

test "v2 download: handshake deadline cannot be extended by trickled bytes" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var peer: SlowHandshake = .{ .io = io, .server = &server };
    var future = try io.concurrent(SlowHandshake.run, .{&peer});
    defer future.cancel(io) catch {};
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    const start_ms = now_ms(io);
    const connection: Connection = .{
        .io = io,
        .torrent = undefined,
        .options = .{
            .address = server.socket.address,
            .output_path = "unused-slow-header",
            .timeout_ms = std.math.maxInt(u32),
            .peer_timeout_ms = 200,
        },
        .scratch = scratch,
        .finish_ms = try transfer_deadline.finish_ms(.{
            .now_ms = start_ms,
            .timeout_ms = std.math.maxInt(u32),
        }),
        .peer_id = @splat(0x33),
        .layout = .{
            .piece_count = 1,
            .piece_length_bytes = 16384,
            .last_piece_length_bytes = 1,
        },
    };
    try std.testing.expectError(error.Timeout, connection.attempt_inner(@splat(0x31), false));
    try std.testing.expect(now_ms(io) - start_ms < 1000);
    future.cancel(io) catch {};
    try std.testing.expect(peer.sent_bytes >= 2);
    try std.testing.expect(peer.sent_bytes < handshake.handshake_bytes_len);
}

const ActivityTest = struct {
    peer_timeout_ms: ?u32 = 3000,
    global_finish_ms: i64 = 10000,
    now_ms: i64 = 0,
};

fn activity_transfer(scratch: *Workspace, writer: *Io.Writer, options: ActivityTest) !Transfer {
    var transfer = try test_transfer(scratch, writer);
    transfer.finish_ms = options.global_finish_ms;
    transfer.channel.network = .{
        .io = testing_io,
        .stream = undefined,
        .timeout = deadline(options.global_finish_ms),
        .idle_timeout_ms = options.peer_timeout_ms,
    };
    try transfer.arm_useful_deadline(options.now_ms);
    return transfer;
}

test "v2 download: exhausted peers wait while the deadline and local faults stay final" {
    const awaiting = @import("peer_wait.zig").awaiting;
    var connection: Connection = undefined;
    connection.io = testing_io;
    connection.finish_ms = std.math.maxInt(i64);
    try std.testing.expectEqual(error.PeerTimeout, connection.exhausted_failure(error.Timeout));
    try std.testing.expect(awaiting(connection.exhausted_failure(error.Timeout)));
    for ([_]anyerror{
        error.NoSpaceLeft, error.AccessDenied, error.InputOutput, error.Canceled,
    }) |failure| {
        try std.testing.expectEqual(failure, connection.exhausted_failure(failure));
        try std.testing.expect(!awaiting(connection.exhausted_failure(failure)));
    }
    connection.finish_ms = 0;
    try std.testing.expectEqual(error.Timeout, connection.exhausted_failure(error.Timeout));
    try std.testing.expect(!awaiting(connection.exhausted_failure(error.Timeout)));
    try std.testing.expectEqual(error.Timeout, Connection.expired_failure(error.PeerTimeout));
    try std.testing.expectEqual(error.NoPeers, Connection.expired_failure(error.NoPeers));
}

test "v2 download: a peer budget expiry is PeerTimeout and only the deadline is Timeout" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{ .now_ms = 1000 });
    try transfer.check_activity(3999);
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(4000));
    try std.testing.expectEqual(peer_failure.Scope.peer, session_scope(error.PeerTimeout));
    try std.testing.expectError(error.Timeout, transfer.check_activity(transfer.finish_ms));
    transfer.finish_ms = std.math.maxInt(i64);
    try std.testing.expectEqual(error.PeerTimeout, transfer.session_failure(error.Timeout));
    try std.testing.expectEqual(error.EndOfStream, transfer.session_failure(error.EndOfStream));
    transfer.finish_ms = 0;
    try std.testing.expectEqual(error.Timeout, transfer.session_failure(error.Timeout));
}

test "v2 download: oldest pending expires despite another requested block making progress" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{ .now_ms = 1000 });
    const first: wire.Request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = wire.block_bytes_max,
    };
    var second = first;
    second.begin_bytes = wire.block_bytes_max;
    try test_reserve_blocks(2);
    try transfer.peer.start_request(first, .{ .now_ms = 1000, .timeout_ms = 3000 });
    try transfer.peer.start_request(second, .{ .now_ms = 2000, .timeout_ms = 3000 });
    const block: [wire.block_bytes_max]u8 = @splat(0x31);
    try transfer.accept_at(.{
        .piece_index = 0,
        .begin_bytes = second.begin_bytes,
        .block = &block,
    }, 3000);
    try std.testing.expectEqual(@as(?i64, 6000), transfer.useful_finish_ms);
    try std.testing.expectEqual(@as(i64, 4000), transfer.active_finish_ms());
    const picker = &scratch.swarm.picker;
    try std.testing.expectEqual(
        block_picker.BlockState.finished,
        picker.block_state(.{ .piece_index = 0, .block_index = 1 }),
    );
    try std.testing.expectEqual(
        block_picker.BlockState.requested,
        picker.block_state(.{ .piece_index = 0, .block_index = 0 }),
    );
    try transfer.check_activity(3999);
    try std.testing.expectError(error.PeerTimeout, transfer.accept_at(.{
        .piece_index = 0,
        .begin_bytes = first.begin_bytes,
        .block = &block,
    }, 4000));
    try std.testing.expectEqual(
        block_picker.BlockState.requested,
        picker.block_state(.{ .piece_index = 0, .block_index = 0 }),
    );
    try std.testing.expectEqual(@as(usize, test_requests_max), transfer.free_pending());
}

test "v2 download: slow local work does not expire the requests still in flight" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const start_ms = now_ms(testing_io);
    var transfer = try activity_transfer(scratch, &writer, .{
        .now_ms = start_ms,
        .global_finish_ms = start_ms + 60000,
    });
    try test_reserve_blocks(2);
    for (0..2) |index| try transfer.peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = @intCast(index * wire.block_bytes_max),
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = @intCast(start_ms), .timeout_ms = 3000 });
    const block: [wire.block_bytes_max]u8 = @splat(0x31);
    transfer.io = SlowClock.io();
    try transfer.accept(.{ .piece_index = 0, .begin_bytes = 0, .block = &block });
    transfer.io = testing_io;
    try std.testing.expect(SlowClock.elapsed_ms >= 2 * SlowClock.step_ms);
    try transfer.check_activity(start_ms + SlowClock.step_ms + 2999);
    try std.testing.expectError(
        error.PeerTimeout,
        transfer.check_activity(start_ms + SlowClock.elapsed_ms + 3000),
    );
    transfer.exclude_local_work(std.math.maxInt(i64));
    try std.testing.expectEqual(transfer.finish_ms, transfer.useful_finish_ms.?);
}

test "v2 download: helping verification is never charged to the peer" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const start_ms = now_ms(testing_io);
    var transfer = try activity_transfer(scratch, &writer, .{
        .now_ms = start_ms,
        .global_finish_ms = start_ms + 60000,
    });
    const shared = transfer.shared.?;
    shared.verify_jobs.running = 1;
    defer shared.verify_jobs.running = 0;
    transfer.io = SlowClock.io();
    try std.testing.expect(transfer.assist_verifying(shared));
    transfer.io = testing_io;
    const shifted_ms = start_ms + 3000 + SlowClock.step_ms;
    try std.testing.expect(transfer.useful_finish_ms.? >= shifted_ms);
}

test "v2 download: keepalive availability and choke never renew useful data deadline" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{});
    for (0..10) |_| {
        try transfer.control(.keepalive);
        try transfer.control(.{ .have = 0 });
        try transfer.control(.choke);
    }
    try transfer.check_activity(2999);
    try std.testing.expectEqual(@as(?i64, 3000), transfer.useful_finish_ms);
    try std.testing.expectEqual(@as(i64, 3000), transfer.active_finish_ms());
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(3000));
}

test "v2 download: nullable peer timeout preserves the legacy overall and pending contracts" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = null,
        .global_finish_ms = std.math.maxInt(u32),
    });
    try transfer.peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = 0, .timeout_ms = 60000 });
    try transfer.check_activity(60001);
    try std.testing.expectEqual(@as(?i64, null), transfer.useful_finish_ms);
    try std.testing.expectEqual(@as(usize, test_requests_max - 1), transfer.free_pending());
    try std.testing.expectEqual(@as(i64, std.math.maxInt(u32)), transfer.active_finish_ms());
}

test "v2 download: deadline recomposition handles wide pending clocks and global ceiling" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .global_finish_ms = std.math.maxInt(i64),
        .now_ms = std.math.maxInt(i64) - 2,
    });
    try transfer.peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = std.math.maxInt(i64) - 2, .timeout_ms = 3000 });
    try std.testing.expectEqual(std.math.maxInt(i64), transfer.active_finish_ms());
    try transfer.check_activity(std.math.maxInt(i64) - 1);
    try std.testing.expectError(error.Timeout, transfer.check_activity(std.math.maxInt(i64)));
}

test "v2 download: short idle timeout retains a separate three second useful and request budget" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 100,
        .now_ms = 1000,
    });
    try std.testing.expectEqual(@as(?u32, 100), transfer.channel.network.?.idle_timeout_ms);
    try std.testing.expectEqual(@as(?u32, 3000), transfer.useful_timeout_ms());
    try std.testing.expectEqual(@as(?i64, 4000), transfer.useful_finish_ms);
    try transfer.peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = 1000, .timeout_ms = transfer.useful_timeout_ms().? });
    try std.testing.expectEqual(@as(u64, 4000), scratch.peers[0].pending[0].?.deadline_ms);
    try transfer.check_activity(3999);
    try std.testing.expectEqual(@as(?u32, 100), transfer.channel.network.?.idle_timeout_ms);
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(4000));
}

const UtpCase = enum {
    pure,
    hybrid_v1,
    hybrid_upgrade,
    bad_sha1,
    bad_sha256,
    bad_hash,
    stall,
    proof,
};

fn utp_test_torrent(fixture: *SelectionFixture, scenario: UtpCase) !torrent_module.Torrent {
    const buffers: torrent_module.Buffers = .{
        .nodes = &fixture.nodes,
        .files = &fixture.files,
        .path_components = &fixture.paths,
    };
    if (scenario != .proof) return fallback_torrent(&fixture.source, buffers, switch (scenario) {
        .hybrid_v1, .hybrid_upgrade => .hybrid,
        .bad_sha1 => .bad_sha1,
        else => .pure_v2,
    });
    var block: [wire.block_bytes_max]u8 = undefined;
    var leaves: [2]merkle.Hash = undefined;
    for (&leaves, 0..) |*leaf, index| {
        @memset(&block, @as(u8, 'a') + @as(u8, @intCast(index)));
        std.crypto.hash.sha2.Sha256.hash(&block, leaf, .{});
    }
    var root: merkle.Hash = undefined;
    std.crypto.hash.sha2.Sha256.hash(std.mem.asBytes(&leaves), &root, .{});
    var writer: Io.Writer = .fixed(&fixture.source);
    try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi32768e11:pieces root32:");
    try writer.writeAll(&root);
    try writer.writeAll("ee1:bd0:d6:lengthi2e11:pieces root32:");
    std.crypto.hash.sha2.Sha256.hash("de", &root, .{});
    try writer.writeAll(&root);
    try writer.writeAll("eee12:meta versioni2e4:name1:t12:piece lengthi32768ee12:piece layersdee");
    return torrent_module.parse(writer.buffered(), buffers);
}

const UtpPeer = struct {
    io: Io,
    multiplexer: *@import("../net/utp/multiplexer.zig").Multiplexer,
    workspace: *utp.Workspace,
    torrent: torrent_module.Torrent,
    scenario: UtpCase,
    accepted: u8 = 0,
    requests: u8 = 0,
    proof_replies: u8 = 0,
    identity: [20]u8 = undefined,

    fn run(self: *UtpPeer) !void {
        const fallback = self.scenario == .hybrid_v1 or self.scenario == .hybrid_upgrade or
            self.scenario == .bad_sha1;
        for (0..@as(usize, if (fallback) 2 else 1)) |attempt| {
            const accept_ms: u32 = 2000 + refused_dial_ms;
            const finish_us = try utp.execution_finish(self.io, accept_ms);
            const handle = try self.multiplexer.accept(self.io, finish_us);
            var transport = try utp.Stream.from_multiplexer(self.io, handle, .{
                .timeout_ms = 1000,
                .finish_us = finish_us,
            }, self.workspace);
            defer transport.deinit();
            self.accepted += 1;
            var frame: [hash_wire.frame_bytes_max]u8 = undefined;
            const channel: tcp.Channel = .{
                .utp = &transport,
                .frame = &frame,
                .layout = try layout_module.layout_for(self.torrent),
            };
            try self.handshake_peer(channel, attempt);
            if (fallback and attempt == 0) {
                try transport.abort_until(try utp.execution_finish(self.io, 25));
                continue;
            }
            if (self.scenario != .bad_hash) try self.transfer_peer(channel);
            finish_best_effort(self.io, channel, now_ms(self.io) + 25);
        }
    }

    fn handshake_peer(self: *UtpPeer, channel: tcp.Channel, attempt: usize) !void {
        var bytes: [68]u8 = undefined;
        try channel.read_all(&bytes);
        const expected = if (attempt == 0)
            self.torrent.info_hash[0..20].*
        else
            self.torrent.hybrid.?.info_hash;
        const decoded = try handshake.decode_handshake(&bytes, .{ .info_hash = expected });
        const incoming = decoded.handshake;
        const reserved: u8 = if (attempt == 0) 0x04 else 0x14;
        try std.testing.expectEqual(reserved, incoming.reserved[7]);
        if (attempt == 0) {
            self.identity = incoming.peer_id;
        } else try std.testing.expectEqualSlices(u8, &self.identity, &incoming.peer_id);
        var response = incoming;
        response.peer_id = @splat(0x19);
        if (self.scenario == .hybrid_upgrade and attempt == 1)
            response.info_hash = self.torrent.info_hash[0..20].*;
        if (self.scenario == .bad_hash) response.info_hash = @splat(0x4b);
        if (attempt == 0 and self.torrent.hybrid != null) return;
        try channel.write_all(try handshake.encode_handshake(response, &bytes));
    }

    fn transfer_peer(self: *UtpPeer, channel: tcp.Channel) !void {
        try channel.send(.{ .bitfield = "\xc0" });
        try channel.send(.unchoke);
        try std.testing.expect((try channel.receive()) == .bitfield);
        try std.testing.expect((try channel.receive()) == .interested);
        const single = self.scenario == .bad_sha1 or self.scenario == .bad_sha256 or
            self.scenario == .stall;
        var progress: UtpProgress = .{ .pieces = if (single) 1 else 2 };
        while (!progress.done(self.scenario)) {
            if (self.scenario == .proof and progress.haves & 1 != 0 and !progress.proved) {
                progress.proved = true;
                try self.request_proof(channel, &progress);
                if (progress.deferred) |request| try self.send_block(channel, request);
                progress.deferred = null;
                continue;
            }
            switch (try channel.receive()) {
                .request => |request| try self.answer(channel, request, &progress),
                .have => |index| progress.haves |= @as(u8, 1) << @intCast(index),
                .cancel => {},
                else => return error.TestUnexpectedMessage,
            }
        }
    }

    fn answer(
        self: *UtpPeer,
        channel: tcp.Channel,
        request: wire.Request,
        progress: *UtpProgress,
    ) !void {
        if (request.piece_index >= progress.pieces) return;
        if (self.scenario == .stall) {
            progress.stalled = true;
            return self.io.sleep(.fromMilliseconds(200), .awake);
        }
        if (self.scenario == .proof and request.piece_index == 1 and !progress.proved) {
            progress.deferred = request;
            return;
        }
        try self.send_block(channel, request);
        if (self.scenario == .bad_sha1 or self.scenario == .bad_sha256) progress.stalled = true;
    }

    fn send_block(self: *UtpPeer, channel: tcp.Channel, request: wire.Request) !void {
        if (request.piece_index >= 2) return error.TestUnexpectedPiece;
        var block: [wire.block_bytes_max]u8 = undefined;
        const large_piece = self.scenario == .proof and request.piece_index == 0;
        const payload: []const u8 = if (large_piece) value: {
            if (request.length_bytes != block.len or request.begin_bytes > block.len)
                return error.TestUnexpectedRange;
            @memset(&block, if (request.begin_bytes == 0) 'a' else 'b');
            break :value &block;
        } else if (self.scenario == .bad_sha256) "zzz" else fallback_payloads[request.piece_index];
        try std.testing.expectEqual(request.length_bytes, payload.len);
        self.requests += 1;
        try channel.send(.{ .piece = .{
            .piece_index = request.piece_index,
            .begin_bytes = request.begin_bytes,
            .block = payload,
        } });
    }

    fn request_proof(self: *UtpPeer, channel: tcp.Channel, progress: *UtpProgress) !void {
        const file = self.torrent.files[0];
        const root = file.pieces_root orelse return error.TestRootMissing;
        const request: hash_wire.Request = .{
            .root = self.torrent.source[root.start..root.end][0..32].*,
            .base_layer = 0,
            .index = 0,
            .length = 2,
            .proof_layers = 0,
        };
        var encoded: [hash_wire.frame_bytes_max]u8 = undefined;
        try channel.write_all(try hash_wire.encode(.{ .request = request }, &encoded));
        for (0..6) |_| {
            const frame = try channel.receive_frame();
            if (frame.len < 5) return error.TestProofMissing;
            if (frame[4] == 6 or frame[4] == 4) {
                const message = (try wire.decode(frame, channel.layout)).message;
                switch (message) {
                    .request => |value| progress.deferred = value,
                    .have => |index| progress.haves |= @as(u8, 1) << @intCast(index),
                    else => {},
                }
                continue;
            }
            const hashes = switch (try hash_wire.decode(frame)) {
                .hashes => |value| value,
                else => return error.TestProofMissing,
            };
            try std.testing.expectEqualSlices(u8, &request.root, &hashes.request.root);
            try std.testing.expectEqual(@as(usize, 64), hashes.hashes.len);
            var block: [wire.block_bytes_max]u8 = undefined;
            for (0..2) |index| {
                @memset(&block, @as(u8, 'a') + @as(u8, @intCast(index)));
                var expected: merkle.Hash = undefined;
                std.crypto.hash.sha2.Sha256.hash(&block, &expected, .{});
                try std.testing.expectEqualSlices(
                    u8,
                    &expected,
                    hashes.hashes[index * 32 ..][0..32],
                );
            }
            self.proof_replies += 1;
            return;
        }
        return error.TestProofMissing;
    }
};

const UtpProgress = struct {
    pieces: u32,
    haves: u8 = 0,
    proved: bool = false,
    stalled: bool = false,
    deferred: ?wire.Request = null,

    fn done(self: *const UtpProgress, scenario: UtpCase) bool {
        if (self.stalled) return true;
        const full = (@as(u8, 1) << @intCast(self.pieces)) - 1;
        return self.haves == full and (scenario != .proof or self.proved);
    }
};

fn run_utp_case(scenario: UtpCase, ipv6: bool) !void {
    return run_utp_transport_case(scenario, ipv6, false);
}

const refused_dial_ms: u32 = if (builtin.os.tag == .windows) 2000 else 0;

fn run_utp_transport_case(scenario: UtpCase, ipv6: bool, fallback: bool) !void {
    const Runtime = @import("../io/runtime.zig").Runtime;
    const Multiplexer = @import("../net/utp/multiplexer.zig").Multiplexer;
    const runtime = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    const multiplexer = try std.testing.allocator.create(Multiplexer);
    defer std.testing.allocator.destroy(multiplexer);
    in_place.assign_defaults(@TypeOf(multiplexer.*), multiplexer);
    const address: Io.net.IpAddress = if (ipv6)
        .{ .ip6 = .loopback(0) }
    else
        .{ .ip4 = .loopback(0) };
    try multiplexer.start(io, .{ .address = address });
    defer multiplexer.stop(io) catch {};
    const transport = try std.testing.allocator.create(utp.Workspace);
    defer std.testing.allocator.destroy(transport);
    var fixture: SelectionFixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    fixture.torrent = try utp_test_torrent(&fixture, scenario);
    var peer: UtpPeer = .{
        .io = io,
        .multiplexer = multiplexer,
        .workspace = transport,
        .torrent = fixture.torrent,
        .scenario = scenario,
    };
    var future = try io.concurrent(UtpPeer.run, .{&peer});
    defer future.cancel(io) catch {};
    var path: [4096]u8 = undefined;
    var progress: progress_module.Progress = .{};
    var monitor: network_module.Monitor = .{};
    const started_ms = now_ms(io);
    const result = fetch(io, fixture.torrent, .{
        .transport = if (fallback) .tcp else .utp,
        .transport_fallback = fallback,
        .address = try multiplexer.address(io),
        .output_path = try fixture.output_path(&path),
        .timeout_ms = 3000 + refused_dial_ms * 3,
        .peer_timeout_ms = if (scenario == .stall) 50 else 1000,
        .peer_id = @splat(0x71),
        .progress = &progress,
        .network = &monitor,
    }, fixture.scratch);
    switch (scenario) {
        .bad_sha1 => try std.testing.expectError(error.HybridInconsistent, result),
        .bad_sha256 => try std.testing.expectError(error.HashMismatch, result),
        .bad_hash => try std.testing.expectError(error.InfoHashMismatch, result),
        .stall => {
            try std.testing.expectError(error.PeerTimeout, result);
            try std.testing.expect(now_ms(io) - started_ms < 500 + refused_dial_ms);
        },
        else => try result,
    }
    try future.await(io);
    try std.testing.expectEqual(@as(u32, 0), monitor.active_connections.load(.acquire));
    if (scenario == .proof) {
        try std.testing.expectEqual(@as(u8, 1), peer.proof_replies);
        try std.testing.expectEqual(@as(u64, 32770), progress.written_bytes.load(.acquire));
    } else if (scenario == .pure or scenario == .hybrid_v1 or scenario == .hybrid_upgrade) {
        try std.testing.expectEqual(@as(u64, 5), progress.written_bytes.load(.acquire));
    } else try std.testing.expectEqual(@as(u64, 0), progress.written_bytes.load(.acquire));
}

test "v2 download: real uTP pure and hybrid handshakes retain both hash authentications" {
    for ([_]UtpCase{ .pure, .hybrid_v1, .hybrid_upgrade }) |scenario|
        try run_utp_case(scenario, false);
}

test "v2 download: real uTP rejects wrong identity SHA1 SHA256 and expired operations" {
    for ([_]UtpCase{ .bad_hash, .bad_sha1, .bad_sha256, .stall }) |scenario|
        try run_utp_case(scenario, false);
}

test "v2 download: real uTP returns authenticated leaf proofs after verified data" {
    try run_utp_case(.proof, false);
}

test "v2 download: uTP channel preserves useful and oldest pending deadlines" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{ .now_ms = 1000 });
    var transport: utp.Stream = .{
        .io = testing_io,
        .socket = undefined,
        .address = .{ .ip4 = .loopback(1) },
        .finish_us = 10000000,
        .connection = undefined,
        .workspace = &scratch.transports[0],
    };
    transfer.channel.network = null;
    transfer.channel.utp = &transport;
    transfer.channel.set_idle_timeout_ms(100);
    try transfer.arm_useful_deadline(1000);
    try transfer.peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = 1000, .timeout_ms = transfer.useful_timeout_ms().? });
    try transfer.check_activity(3999);
    try std.testing.expectEqual(@as(?u32, 100), transfer.peer_timeout_ms());
    try std.testing.expectEqual(@as(i64, 4000), transfer.active_finish_ms());
    const timeout = transfer.channel.utp_timeout orelse return error.TestDeadlineMissing;
    try std.testing.expectEqual(@as(i64, 4000), timeout.deadline.raw.toMilliseconds());
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(4000));
    try std.testing.expectEqual(@as(usize, test_requests_max), transfer.free_pending());
}

test "v2 download: uTP rejects scoped address before storage and transport access" {
    try std.testing.expectError(error.ScopedAddressUnsupported, fetch(testing_io, undefined, .{
        .transport = .utp,
        .address = try Io.net.IpAddress.parseLiteral("[fe80::1]:1"),
        .output_path = "unused-v2-utp-ipv6",
    }, undefined));
}

test "v2 download: IPv6 uTP transfers pure hybrid namespaces and authenticated leaf proofs" {
    for ([_]UtpCase{ .pure, .hybrid_v1, .hybrid_upgrade, .proof }) |scenario|
        try run_utp_case(scenario, true);
}

test "v2 download streams: a captured range mutation renews an active operation budget only once" {
    const io = testing_io;
    var fixture: SelectionFixture = undefined;
    try fixture.init(false);
    defer fixture.deinit();
    var path: [4096]u8 = undefined;
    var policy_streams: file_policy.StreamStorage = undefined;
    var policy: file_policy.Controller = .{ .streams_storage = &policy_streams };
    const storage = try storage_module.open_native(io, fixture.torrent, .{
        .path = try fixture.output_path(&path),
        .dynamic_selection = true,
        .selected_files = 0,
    }, &fixture.scratch.storage);
    defer storage.close(io);
    var controlled: Controlled = .{
        .io = io,
        .torrent = fixture.torrent,
        .scratch = fixture.scratch,
        .storage = storage,
        .finish_ms = 1,
        .peer_id = @splat(7),
        .options = .{
            .address = .{ .ip4 = .loopback(1) },
            .output_path = "",
            .policy = &policy,
            .policy_timeout_ms = 5000,
        },
    };
    @memset(&fixture.scratch.verified, 0);
    const length = (fixture.torrent.piece_count + 7) / 8;
    controlled.streams = try stream_plan.Plan.init(.{
        .piece_count = fixture.torrent.piece_count,
        .buffers = .{
            .wanted = fixture.scratch.wanted[0..length],
            .required = fixture.scratch.required[0..length],
            .urgent = fixture.scratch.urgent[0..length],
            .verified = fixture.scratch.verified[0..length],
        },
    });
    try controlled.context().initialize(0);
    policy.deadline_ms.store(1, .release);
    const owner = try policy.reserve_range(io, .{
        .geometry = .{
            .file_index = 1,
            .piece_count = fixture.torrent.piece_count,
            .offset_bytes = 0,
            .length_bytes = 1,
            .required_first_piece = 1,
            .required_end_piece = 2,
            .urgent_first_piece = 1,
            .urgent_end_piece = 2,
        },
        .now_ms = now_ms(io),
    });
    try controlled.apply_work();
    try std.testing.expect(controlled.finish_ms > 1);
    try std.testing.expectEqual(controlled.finish_ms, policy.deadline_ms.load(.acquire));
    const renewed = controlled.finish_ms;
    try controlled.apply_work();
    try std.testing.expectEqual(renewed, controlled.finish_ms);
    try std.testing.expectEqual(
        @import("stream_reservations.zig").Status.active,
        (try policy.reservation_snapshot(io, owner.token, now_ms(io))).status,
    );
}

test "v2 download: discovery fallback never revisits the initial data peer" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(@import("discovery.zig").Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.peers[0] = .{ .ip4 = .loopback(1) };
    workspace.peers[1] = .{ .ip4 = .loopback(1234) };
    var source: @import("discovery.zig").Source = .{
        .workspace = workspace,
        .peers_len = 2,
    };
    const finish_ms = now_ms(io) + 1000;
    var work: discovery_work.Work = .{
        .source = &source,
        .tracker_mask = 0,
        .replay_required = false,
        .context = .{
            .info_hash = @splat(1),
            .peer_id = @splat(2),
            .key = 3,
            .deadline_ms = finish_ms,
            .operation_timeout_ms = 1000,
        },
    };
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    scratch.candidates = try candidates_module.Pool.init(workspace.peers[0..2], 0);
    try scratch.candidates.activate(1);
    scratch.candidates.finish(1);
    var connection: Connection = .{
        .io = io,
        .torrent = undefined,
        .scratch = scratch,
        .finish_ms = finish_ms,
        .peer_id = @splat(2),
        .layout = undefined,
        .options = .{
            .address = workspace.peers[1],
            .output_path = "unused-fallback",
            .work = &work,
        },
    };
    try std.testing.expect(try connection.next_peer());
    try std.testing.expectEqual(@as(u16, 1), connection.options.address.getPort());
    connection.finish_candidate();
    try std.testing.expect(!try connection.next_peer());
    try std.testing.expectEqual(@as(usize, 2), work.peer_cursor);
}

fn refresh_nothing() void {}

const KnownPeer = struct { refreshes_dht: bool, banned: bool = false };

fn expect_known_peer(options: KnownPeer) !void {
    const io = testing_io;
    const discovery = @import("discovery.zig");
    const workspace = try std.testing.allocator.create(discovery.Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.peers[0] = .{ .ip4 = .loopback(1) };
    var inbox: @import("peer_inbox.zig").Inbox = .{};
    var source: discovery.Source = .{
        .workspace = workspace,
        .peers_len = 1,
        .peer_inbox = &inbox,
        .wait_for_peers = true,
    };
    if (options.refreshes_dht) source.dht_refresh = try io.concurrent(refresh_nothing, .{});
    defer if (source.dht_refresh) |*future| future.await(io);
    const finish_ms = now_ms(io) + @as(i64, if (options.banned) 1500 else 5000);
    var work: discovery_work.Work = .{
        .source = &source,
        .tracker_mask = 0,
        .replay_required = false,
        .context = .{
            .info_hash = @splat(1),
            .peer_id = @splat(2),
            .key = 3,
            .deadline_ms = finish_ms,
            .operation_timeout_ms = 1000,
        },
    };
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    scratch.candidates = .{};
    var connection: Connection = .{
        .io = io,
        .torrent = undefined,
        .scratch = scratch,
        .finish_ms = finish_ms,
        .peer_id = @splat(2),
        .layout = undefined,
        .options = .{
            .address = .{ .ip4 = .loopback(0) },
            .output_path = "unused-known",
            .work = &work,
        },
    };
    try std.testing.expect(try connection.next_peer());
    if (options.banned) _ = try scratch.candidates.ban(connection.current_candidate.?);
    connection.finish_candidate();
    if (options.banned) return std.testing.expectError(error.Timeout, connection.next_peer());
    try std.testing.expect(try connection.next_peer());
    try std.testing.expectEqual(@as(u16, 1), connection.options.address.getPort());
}

test "v2 download: a banned peer is not dialed again when discovery still lists it" {
    try expect_known_peer(.{ .refreshes_dht = false, .banned = true });
    try expect_known_peer(.{ .refreshes_dht = true, .banned = true });
}

test "v2 download: a lost peer known from a tracker is dialed again without a new announce" {
    try expect_known_peer(.{ .refreshes_dht = false });
}

test "v2 download: a lost peer known from the DHT is dialed again without a new lookup" {
    try expect_known_peer(.{ .refreshes_dht = true });
}

test "v2 download: established data failure survives connection failures of fallback peers" {
    try std.testing.expectEqual(error.Timeout, preferred_peer_failure(error.Timeout, .{
        .failure = error.ConnectionRefused,
        .protocol_ready = false,
    }));
    const established = preferred_peer_failure(error.Timeout, .{
        .failure = error.ConnectionResetByPeer,
        .protocol_ready = true,
    });
    try std.testing.expectEqual(error.ConnectionResetByPeer, established);
    try std.testing.expectEqual(error.ConnectionRefused, preferred_peer_failure(null, .{
        .failure = error.ConnectionRefused,
        .protocol_ready = false,
    }));
}

const PexHandshakeTest = struct {
    private_torrent: bool = false,
    transport: tcp.Transport = .tcp,
    listener: bool = false,
};

fn check_pex_handshake(options: PexHandshakeTest) !void {
    const io = testing_io;
    var monitor: network_module.Monitor = .{};
    var incoming = try incoming_seed.Manager.init(.{
        .transport = options.transport,
        .live = undefined,
        .controller = undefined,
        .monitor = &monitor,
        .workspace = undefined,
    });
    defer if (incoming.server) |*server| server.stop(io) catch {};
    const address = if (options.listener) try incoming.ensure_bound(io) else null;
    var nodes: [2048]bencode.Node = undefined;
    const identity: [20]u8 = @splat(1);
    var remote_bytes: [68]u8 = undefined;
    _ = try handshake.encode_handshake(.{
        .info_hash = identity,
        .peer_id = @splat(2),
        .reserved = .{ 0, 0, 0, 0, 0, 0x10, 0, 0 },
    }, &remote_bytes);
    var reader: Io.Reader = .fixed(&remote_bytes);
    var output: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var frame: [256]u8 = undefined;
    var torrent: torrent_module.Torrent = undefined;
    torrent.private_torrent = options.private_torrent;
    torrent.info_hash = @splat(1);
    torrent.source = "de";
    torrent.info = .{ .start = 0, .end = 2 };
    const layout: wire.Layout = .{
        .piece_count = 1,
        .piece_length_bytes = 16384,
        .last_piece_length_bytes = 16384,
    };
    const connection: Connection = .{
        .io = io,
        .torrent = torrent,
        .scratch = undefined,
        .finish_ms = now_ms(io) + 1000,
        .peer_id = @splat(3),
        .layout = layout,
        .options = .{
            .address = .{ .ip4 = .loopback(1) },
            .output_path = "unused-pex-hello",
            .pex_nodes = &nodes,
            .incoming_seed = &incoming,
        },
    };
    _ = try connection.exchange(.{
        .reader = &reader,
        .writer = &writer,
        .frame = &frame,
        .layout = layout,
    }, identity, false);
    const port = if (address != null and options.transport == .tcp) address.?.getPort() else null;
    try check_sent_pex_handshake(writer.buffered(), options.private_torrent, port);
}

fn check_sent_pex_handshake(bytes: []const u8, private_torrent: bool, port: ?u16) !void {
    const sent = try handshake.decode_handshake(bytes[0..68], .{ .info_hash = @splat(1) });
    try std.testing.expectEqual(
        !private_torrent,
        handshake.supports_extensions(sent.handshake.reserved),
    );
    if (private_torrent) return std.testing.expectEqual(@as(usize, 68), bytes.len);
    const message = (try wire.decode(bytes[68..], .{
        .piece_count = 1,
        .piece_length_bytes = 16384,
        .last_piece_length_bytes = 16384,
    })).message;
    try std.testing.expect(message == .extended and message.extended.id == 0);
    var nodes: [32]bencode.Node = undefined;
    var remote: @import("../peer/extension.zig").State = .{};
    try remote.apply(message.extended.payload, &nodes);
    try std.testing.expectEqual(port, remote.listen_port);
    try std.testing.expectEqual(pex_module.local_id, remote.pex_id);
    try std.testing.expectEqual(metadata_service.local_id, remote.metadata_id);
    try std.testing.expectEqual(@as(?u32, 2), remote.metadata_size);
}

test "v2 download: typed PEX handshake is public only and private sends no extension offer" {
    try check_pex_handshake(.{});
    try check_pex_handshake(.{ .private_torrent = true });
}

test "v2 download: TCP listen port advertises an actual bound listener and never a UDP port" {
    try check_pex_handshake(.{ .listener = true });
    try check_pex_handshake(.{ .listener = true, .private_torrent = true });
    try check_pex_handshake(.{ .listener = true, .transport = .utp });
    try check_pex_handshake(.{ .transport = .utp });
}

const PexRelayPeer = struct {
    server: *Io.net.Server,
    torrent: torrent_module.Torrent,
    target: ?Io.net.IpAddress = null,
    requests: u8 = 0,
    offered_pex: bool = false,

    fn run(self: *PexRelayPeer, io: Io) anyerror!void {
        const socket = try connect.accept(io, self.server, timeout_ms(3000));
        defer socket.close(io);
        var frame: [512]u8 = undefined;
        const channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = socket, .timeout = timeout_ms(3000) },
            .frame = &frame,
            .layout = try layout_module.layout_for_native(self.torrent),
        };
        const hash = self.torrent.info_hash[0..20].*;
        const hello = try fallback_handshake(channel, hash);
        try std.testing.expect(handshake.supports_extensions(hello.reserved));
        var reserved: [8]u8 = @splat(0);
        reserved[5] = 0x10;
        var bytes: [68]u8 = undefined;
        try channel.write_all(try handshake.encode_handshake(.{
            .info_hash = hash,
            .peer_id = @splat(7),
            .reserved = reserved,
        }, &bytes));
        const local = try channel.receive();
        try std.testing.expect(local == .extended and local.extended.id == 0);
        self.offered_pex = std.mem.indexOf(u8, local.extended.payload, "ut_pex") != null;
        try channel.send(.{ .extended = .{ .id = 0, .payload = "d1:md6:ut_pexi7eee" } });
        try std.testing.expect((try channel.receive()) == .bitfield);
        try std.testing.expect((try channel.receive()) == .interested);
        if (self.target) |target| {
            var output: [128]u8 = undefined;
            const added = [_]@import("../peer/pex.zig").Peer{.{ .address = target, .flags = 0x10 }};
            const payload = try @import("../peer/pex.zig").encode(.{ .added = &added }, &output);
            try channel.send(.{ .extended = .{ .id = pex_module.local_id, .payload = payload } });
            return;
        }
        try channel.send(.{ .bitfield = "\xc0" });
        try channel.send(.unchoke);
        var haves: usize = 0;
        while (self.requests < fallback_payloads.len or haves < fallback_payloads.len) {
            switch (try channel.receive()) {
                .request => |request| {
                    if (request.piece_index >= fallback_payloads.len)
                        return error.TestUnexpectedResult;
                    self.requests += 1;
                    try channel.send(.{ .piece = .{
                        .piece_index = request.piece_index,
                        .begin_bytes = 0,
                        .block = fallback_payloads[request.piece_index],
                    } });
                },
                .have => haves += 1,
                else => return error.TestUnexpectedResult,
            }
        }
    }
};

const MetadataPeer = struct {
    server: *Io.net.Server,
    torrent: torrent_module.Torrent,
    offered_bytes: ?u32 = null,
    received_bytes: usize = 0,

    fn run(self: *MetadataPeer, io: Io) anyerror!void {
        const extension = @import("../peer/extension.zig");
        const socket = try connect.accept(io, self.server, timeout_ms(3000));
        defer socket.close(io);
        var frame: [1024]u8 = undefined;
        const channel: tcp.Channel = .{
            .network = .{ .io = io, .stream = socket, .timeout = timeout_ms(1000) },
            .frame = &frame,
            .layout = try layout_module.layout_for_native(self.torrent),
        };
        const hash = self.torrent.info_hash[0..20].*;
        _ = try fallback_handshake(channel, hash);
        var bytes: [68]u8 = undefined;
        try channel.write_all(try handshake.encode_handshake(.{
            .info_hash = hash,
            .peer_id = @splat(7),
            .reserved = .{ 0, 0, 0, 0, 0, 0x10, 0, 0 },
        }, &bytes));
        const hello = try channel.receive();
        try std.testing.expect(hello == .extended and hello.extended.id == 0);
        var nodes: [32]bencode.Node = undefined;
        var remote: extension.State = .{};
        try remote.apply(hello.extended.payload, &nodes);
        self.offered_bytes = remote.metadata_size;
        if (remote.metadata_id == 0) return;
        try channel.send(.{ .extended = .{ .id = 0, .payload = "d1:md11:ut_metadatai3eee" } });
        const request = "d8:msg_typei0e5:piecei0ee";
        const info = self.torrent.source[self.torrent.info.start..self.torrent.info.end];
        for (0..metadata_service.responses_factor) |_| {
            try channel.send(.{ .extended = .{ .id = remote.metadata_id, .payload = request } });
            const answer = try receive_metadata(channel);
            try std.testing.expect(std.mem.startsWith(u8, answer, "d8:msg_typei1e"));
            try std.testing.expect(std.mem.endsWith(u8, answer, info));
            self.received_bytes += info.len;
        }
        try channel.send(.{ .extended = .{ .id = remote.metadata_id, .payload = request } });
        const refusal = try receive_metadata(channel);
        try std.testing.expectEqualStrings("d8:msg_typei2e5:piecei0ee", refusal);
    }

    fn receive_metadata(channel: tcp.Channel) ![]const u8 {
        for (0..8) |_| {
            const message = try channel.receive();
            if (message == .extended and message.extended.id == 3) return message.extended.payload;
        }
        return error.TestUnexpectedResult;
    }
};

fn expect_metadata_served(scenario: FallbackCase) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var source: [1024]u8 = undefined;
    var nodes: [2048]bencode.Node = undefined;
    var entries: [4]torrent_module.File = undefined;
    var paths: [8]bencode.Span = undefined;
    const torrent = try fallback_torrent(&source, .{
        .nodes = &nodes,
        .files = &entries,
        .path_components = &paths,
    }, scenario);
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var peer: MetadataPeer = .{ .server = &server, .torrent = torrent };
    var task = try io.concurrent(MetadataPeer.run, .{ &peer, io });
    defer _ = task.cancel(io) catch {};
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    if (fetch(io, torrent, .{
        .address = server.socket.address,
        .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..length]}),
        .pex_nodes = &nodes,
        .peer_id = @splat(0x71),
        .timeout_ms = 4000,
    }, scratch)) |_| return error.TestUnexpectedResult else |_| {}
    try task.await(io);
    const info = torrent.source[torrent.info.start..torrent.info.end];
    try std.testing.expectEqual(@as(?u32, @intCast(info.len)), peer.offered_bytes);
    try std.testing.expectEqual(metadata_service.responses_factor * info.len, peer.received_bytes);
}

test "v2 download: a peer that only has the magnet gets the metadata during our download" {
    try expect_metadata_served(.pure_v2);
    try expect_metadata_served(.hybrid);
}

test "v2 download: a data relay supplies the sole useful PEX peer then disconnects" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var source: [1024]u8 = undefined;
    var nodes: [2048]bencode.Node = undefined;
    var entries: [4]torrent_module.File = undefined;
    var paths: [8]bencode.Span = undefined;
    const torrent = try fallback_torrent(&source, .{
        .nodes = &nodes,
        .files = &entries,
        .path_components = &paths,
    }, .pure_v2);
    var healthy_server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer healthy_server.deinit(io);
    var relay_server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer relay_server.deinit(io);
    var healthy: PexRelayPeer = .{ .server = &healthy_server, .torrent = torrent };
    var relay: PexRelayPeer = .{
        .server = &relay_server,
        .torrent = torrent,
        .target = healthy_server.socket.address,
    };
    var healthy_task = try io.concurrent(PexRelayPeer.run, .{ &healthy, io });
    defer _ = healthy_task.cancel(io) catch {};
    var relay_task = try io.concurrent(PexRelayPeer.run, .{ &relay, io });
    defer _ = relay_task.cancel(io) catch {};
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    var progress: progress_module.Progress = .{};
    const result = fetch(io, torrent, .{
        .address = relay_server.socket.address,
        .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..length]}),
        .pex_nodes = &nodes,
        .peer_id = @splat(0x71),
        .progress = &progress,
    }, scratch);
    try result;
    try relay_task.await(io);
    try healthy_task.await(io);
    try std.testing.expectEqual(@as(u8, 0), relay.requests);
    try std.testing.expectEqual(@as(u8, 2), healthy.requests);
    try std.testing.expectEqual(@as(u64, 5), progress.written_bytes.load(.acquire));
    try std.testing.expectEqual(@as(u8, 2), scratch.candidates.len);
    try std.testing.expectEqual(@as(?u8, 0), scratch.candidates.records[1].source);
    try expect_fallback_files(io, temporary.dir);
}

const RelayOutcome = struct { relay: PexRelayPeer, healthy: PexRelayPeer, candidates: u8 };

fn relay_outcome(options: struct {
    pex: bool,
    relay_address: Io.net.IpAddress,
    bans: ?*@import("resume_controls.zig").Bans = null,
}) !RelayOutcome {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var source: [1024]u8 = undefined;
    var nodes: [2048]bencode.Node = undefined;
    var entries: [4]torrent_module.File = undefined;
    var paths: [8]bencode.Span = undefined;
    const torrent = try fallback_torrent(&source, .{
        .nodes = &nodes,
        .files = &entries,
        .path_components = &paths,
    }, .pure_v2);
    var healthy_server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer healthy_server.deinit(io);
    var relay_server = try options.relay_address.listen(io, .{});
    defer relay_server.deinit(io);
    var outcome: RelayOutcome = .{
        .healthy = .{ .server = &healthy_server, .torrent = torrent },
        .relay = .{
            .server = &relay_server,
            .torrent = torrent,
            .target = healthy_server.socket.address,
        },
        .candidates = 0,
    };
    var healthy_task = try io.concurrent(PexRelayPeer.run, .{ &outcome.healthy, io });
    defer _ = healthy_task.cancel(io) catch {};
    var relay_task = try io.concurrent(PexRelayPeer.run, .{ &outcome.relay, io });
    defer _ = relay_task.cancel(io) catch {};
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    var progress: progress_module.Progress = .{};
    const result = fetch(io, torrent, .{
        .address = relay_server.socket.address,
        .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..length]}),
        .pex_nodes = &nodes,
        .peer_id = @splat(0x71),
        .progress = &progress,
        .pex = options.pex,
        .bans = options.bans,
        .timeout_ms = 4000,
    }, scratch);
    if (result) |_| return error.TestUnexpectedResult else |_| {}
    try relay_task.await(io);
    outcome.candidates = scratch.candidates.len;
    try std.testing.expectEqual(@as(u64, 0), progress.written_bytes.load(.acquire));
    return outcome;
}

test "v2 download: disable_pex withholds ut_pex and ignores PEX peers from the swarm" {
    const outcome = try relay_outcome(.{ .pex = false, .relay_address = .{ .ip4 = .loopback(0) } });
    try std.testing.expect(!outcome.relay.offered_pex);
    try std.testing.expectEqual(@as(u8, 0), outcome.healthy.requests);
    try std.testing.expectEqual(@as(u8, 1), outcome.candidates);
}

test "v2 download: banned peers learned through PEX are never admitted or dialed" {
    var ban_records: @import("resume_controls.zig").BanRecords = .{};
    var bans: @import("resume_controls.zig").Bans = .{ .records = &ban_records };
    _ = try bans.ban(testing_io, .{ .ip4 = .loopback(1) });
    const outcome = try relay_outcome(.{
        .pex = true,
        .relay_address = .{ .ip6 = .loopback(0) },
        .bans = &bans,
    });
    try std.testing.expect(outcome.relay.offered_pex);
    try std.testing.expectEqual(@as(u8, 0), outcome.healthy.requests);
    try std.testing.expectEqual(@as(u8, 1), outcome.candidates);
}

test "v2 download: a banned direct peer is refused before any connection" {
    const io = testing_io;
    var ban_records: @import("resume_controls.zig").BanRecords = .{};
    var bans: @import("resume_controls.zig").Bans = .{ .records = &ban_records };
    _ = try bans.ban(io, .{ .ip4 = .loopback(1) });
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var source: [1024]u8 = undefined;
    var nodes: [2048]bencode.Node = undefined;
    var entries: [4]torrent_module.File = undefined;
    var paths: [8]bencode.Span = undefined;
    const torrent = try fallback_torrent(&source, .{
        .nodes = &nodes,
        .files = &entries,
        .path_components = &paths,
    }, .pure_v2);
    var parent: [4096]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent);
    var path: [4096]u8 = undefined;
    const result = fetch(io, torrent, .{
        .address = server.socket.address,
        .output_path = try std.fmt.bufPrint(&path, "{s}/out", .{parent[0..length]}),
        .peer_id = @splat(0x71),
        .bans = &bans,
        .timeout_ms = 4000,
    }, scratch);
    if (result) |_| return error.TestUnexpectedResult else |_| {}
    try std.testing.expectEqual(@as(u8, 1), scratch.candidates.len);
    try std.testing.expect(scratch.candidates.records[0].status == .banned);
}

test "v2 download: a preferred peer a helper already claimed is skipped not a swarm failure" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    const preferred: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const queued: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{ preferred, queued }, 0);
    const helper_claim = scratch.candidates.next() orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u8, 0), helper_claim.index);
    var primary: Connection = .{
        .io = testing_io,
        .torrent = undefined,
        .scratch = scratch,
        .options = .{ .address = preferred, .output_path = "unused" },
        .finish_ms = now_ms(testing_io) + 10000,
        .peer_id = @splat(0),
        .layout = undefined,
    };
    try std.testing.expect(session_scope(error.InvalidPeerIndex) == .transfer);
    try primary.claim_direct();
    try std.testing.expectEqual(@as(?u8, null), primary.current_candidate);
    try primary.select_peer();
    try std.testing.expectEqual(@as(?u8, 1), primary.current_candidate);
    try std.testing.expect(std.meta.eql(queued, primary.options.address));
    try std.testing.expect(scratch.candidates.records[0].status == .active);
    try std.testing.expect(scratch.candidates.records[1].status == .active);
    primary.current_candidate = null;
    primary.options.address = preferred;
    try std.testing.expectError(error.NoPeers, primary.select_peer());
    try std.testing.expect(session_scope(error.NoPeers) == .peer);
    try std.testing.expect(scratch.candidates.records[0].status == .active);
}

test "v2 download: PEX node capacity and source aliases reject before storage or sockets" {
    var short: [pex_module.nodes_min - 1]bencode.Node = undefined;
    try std.testing.expectError(error.BufferTooSmall, fetch(testing_io, undefined, .{
        .address = .{ .ip4 = .loopback(1) },
        .output_path = "unused-pex-invalid-buffers",
        .pex_nodes = &short,
    }, undefined));
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var nodes: [pex_module.nodes_min]bencode.Node = undefined;
    var torrent: torrent_module.Torrent = undefined;
    torrent.source = std.mem.sliceAsBytes(&nodes);
    torrent.files = &.{};
    torrent.path_components = &.{};
    try std.testing.expectError(error.OverlappingBuffers, fetch(testing_io, torrent, .{
        .address = .{ .ip4 = .loopback(1) },
        .output_path = "unused-pex-invalid-buffers",
        .pex_nodes = &nodes,
    }, scratch));
    const access = Io.Dir.cwd().access(testing_io, "unused-pex-invalid-buffers", .{});
    try std.testing.expectError(error.FileNotFound, access);
}

test "v2 download: independent direct source promotes a transport filtered PEX candidate" {
    const io = testing_io;
    const source_workspace = try std.testing.allocator.create(@import("discovery.zig").Workspace);
    defer std.testing.allocator.destroy(source_workspace);
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    const relay: Io.net.IpAddress = .{ .ip4 = .loopback(1234) };
    const target: Io.net.IpAddress = .{ .ip4 = .loopback(1235) };
    scratch.candidates = try candidates_module.Pool.init(&.{relay}, 0);
    const owner = scratch.candidates.next().?;
    var compact: [6]u8 = .{ 127, 0, 0, 1, 0, 0 };
    std.mem.writeInt(u16, compact[4..6], target.getPort(), .big);
    _ = try scratch.candidates.apply(owner.index, .{
        .added = .{ .{ .bytes = &compact }, .{ .ipv6 = true } },
    });
    scratch.candidates.finish(owner.index);
    source_workspace.peers[0] = target;
    var source: @import("discovery.zig").Source = .{
        .workspace = source_workspace,
        .peers_len = 1,
    };
    const finish_ms = now_ms(io) + 1000;
    var work: discovery_work.Work = .{
        .source = &source,
        .tracker_mask = 0,
        .replay_required = false,
        .context = .{
            .info_hash = @splat(1),
            .peer_id = @splat(2),
            .key = 3,
            .deadline_ms = finish_ms,
            .operation_timeout_ms = 1000,
        },
    };
    var connection: Connection = .{
        .io = io,
        .torrent = undefined,
        .scratch = scratch,
        .finish_ms = finish_ms,
        .peer_id = @splat(2),
        .layout = undefined,
        .options = .{
            .transport = .utp,
            .address = relay,
            .output_path = "unused-promoted-pex",
            .work = &work,
        },
    };
    try std.testing.expect(try connection.next_peer());
    try std.testing.expect(connection.options.address.eql(&target));
    try std.testing.expectEqual(@as(?u8, 1), connection.current_candidate);
    try std.testing.expect(scratch.candidates.records[1].source == null);
    try std.testing.expectEqual(@as(u8, 1), scratch.candidates.pex_len);
    try std.testing.expectEqual(@as(u8, 1), scratch.candidates.records[0].source_count);
    connection.finish_candidate();
    try std.testing.expect(!try connection.next_peer());
}

test "v2 rate wait: local credit stalls spare only unrequested useful deadlines" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{ .now_ms = 1000 });
    transfer.rate_gate.waiting = true;
    try std.testing.expectEqual(transfer.finish_ms, transfer.active_finish_ms());
    try transfer.check_activity(5000);
    try transfer.peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = 5000, .timeout_ms = 3000 });
    try std.testing.expect(transfer.active_finish_ms() <= 8000);
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(8000));
    try std.testing.expectError(error.Timeout, transfer.check_activity(10000));
}

test "v2 rate wait: remote choke clears stale local credit waiting" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    transfer.rate_gate.waiting = true;
    try transfer.control(.choke);
    try std.testing.expect(!transfer.rate_gate.waiting);
    try std.testing.expect(transfer.peer.remote_choking);
}

test "v2 upload rates: pending cancellation preserves payload credit and verified uploads" {
    var fixture: UploadFixture = undefined;
    try fixture.init(.hybrid);
    defer fixture.deinit();
    const io = testing_io;
    var controller: transfer_rates.Controller = .{};
    try controller.configure(io, 0, .{ .upload_limit_bytes_s = 0 });
    fixture.transfer.uploads = upload_rates.Queue.init(
        io,
        .{ .controller = &controller, .index = 1 },
    );
    try fixture.interested();
    fixture.scratch.verified[0] = 0x80;
    try fixture.transfer.control(.{ .request = upload_first });
    try fixture.transfer.flush_uploads();
    try std.testing.expect(fixture.transfer.uploads.gate.waiting);
    try std.testing.expectEqual(@as(usize, 0), fixture.writer.buffered().len);
    try fixture.transfer.control(.keepalive);
    try fixture.transfer.control(.{ .cancel = upload_first });
    try controller.configure(io, 0, .{ .upload_limit_bytes_s = 3 });
    try fixture.transfer.flush_uploads();
    try std.testing.expectEqual(@as(usize, 0), fixture.writer.buffered().len);
    try fixture.transfer.control(.{ .request = upload_first });
    try fixture.transfer.flush_uploads();
    try std.testing.expectEqual(@as(usize, 16), fixture.writer.buffered().len);
    try std.testing.expectEqualStrings("abc", fixture.writer.buffered()[13..]);
    try std.testing.expectEqual(@as(u64, 3), fixture.monitor.snapshot().uploaded_bytes);
}

test "v2 upload rates: queued data is authenticated again before sending" {
    var fixture: UploadFixture = undefined;
    try fixture.init(.hybrid);
    defer fixture.deinit();
    var controller: transfer_rates.Controller = .{};
    fixture.transfer.uploads = upload_rates.Queue.init(
        testing_io,
        .{ .controller = &controller, .index = 1 },
    );
    try fixture.interested();
    fixture.scratch.verified[0] = 0x80;
    try fixture.transfer.control(.{ .request = upload_first });
    try fixture.storage.write(testing_io, "xbcde", 0);
    try std.testing.expectError(error.HashMismatch, fixture.transfer.flush_uploads());
    try std.testing.expectEqual(@as(usize, 0), fixture.writer.buffered().len);
    try std.testing.expectEqual(@as(u64, 0), fixture.monitor.snapshot().uploaded_bytes);
}

test "v2 download: outgoing publication uses the remote mapping and incoming listen endpoint" {
    const io = testing_io;
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    transfer.torrent.private_torrent = false;
    transfer.extensions_enabled = true;
    transfer.pex_state.remote.pex_id = 9;
    var registry: pex_publish.Registry = .{};
    transfer.publication = &registry;
    const peer: pex_publish.Registration = .{
        .address = .{ .ip4 = .loopback(6881) },
        .info_hash = @splat(1),
        .peer_id = @splat(1),
        .local_peer_id = @splat(99),
        .private_torrent = false,
        .transport = .tcp,
        .outgoing = true,
    };
    try registry.connected(io, pex_publish.outgoing_index, peer);
    var incoming = peer;
    incoming.outgoing = false;
    incoming.peer_id = @splat(2);
    incoming.address.setPort(45000);
    try registry.connected(io, 0, incoming);
    try registry.listen_port(io, 0, 6882);
    try transfer.publish_pex();
    const sent = (try wire.decode(writer.buffered(), transfer.channel.layout)).message.extended;
    try std.testing.expectEqual(@as(u8, 9), sent.id);
    var nodes: [32]bencode.Node = undefined;
    const message = try @import("../peer/pex.zig").decode(sent.payload, &nodes, .{});
    const contact = try message.added[0].get(0);
    try std.testing.expectEqual(@as(u16, 6882), contact.address.getPort());
    try std.testing.expectEqual(@as(u8, 0), contact.flags);
    const before = writer.buffered().len;
    transfer.publisher = .{};
    transfer.torrent.private_torrent = true;
    try transfer.publish_pex();
    try std.testing.expectEqual(before, writer.buffered().len);
    transfer.torrent.private_torrent = false;
    transfer.pex_state.remote.pex_id = 0;
    try transfer.publish_pex();
    try std.testing.expectEqual(before, writer.buffered().len);
}

test "v2 download: swarm workers publish ut_pex added and dropped peers" {
    const io = testing_io;
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    transfer.torrent.private_torrent = false;
    transfer.extensions_enabled = true;
    transfer.pex_state.remote.pex_id = 9;
    scratch.pex = .{};
    transfer.publication = &scratch.pex;
    transfer.publication_index = 2;
    for (0..3) |index| {
        try scratch.pex.connected(io, @intCast(index), .{
            .address = .{ .ip4 = .loopback(@intCast(6881 + index)) },
            .info_hash = @splat(1),
            .peer_id = @splat(@intCast(index + 1)),
            .local_peer_id = @splat(99),
            .private_torrent = false,
            .transport = .tcp,
            .outgoing = true,
        });
    }
    var nodes: [32]bencode.Node = undefined;
    try transfer.publish_pex();
    const first = (try wire.decode(writer.buffered(), transfer.channel.layout)).message.extended;
    const added = try @import("../peer/pex.zig").decode(first.payload, &nodes, .{});
    try std.testing.expectEqual(@as(usize, 2), added.added_count());
    try std.testing.expectEqual(@as(usize, 0), added.dropped_count());
    scratch.pex.disconnected(io, 1);
    transfer.publisher.state.last_sent_ms = null;
    const before = writer.buffered().len;
    try transfer.publish_pex();
    const second_bytes = writer.buffered()[before..];
    const second = (try wire.decode(second_bytes, transfer.channel.layout)).message.extended;
    const dropped = try @import("../peer/pex.zig").decode(second.payload, &nodes, .{});
    try std.testing.expectEqual(@as(usize, 0), dropped.added_count());
    try std.testing.expectEqual(@as(usize, 1), dropped.dropped_count());
    const contact = try dropped.dropped[0].get(0);
    try std.testing.expectEqual(@as(u16, 6882), contact.address.getPort());
}

test "v2 download: lt_tex merges received trackers and shares contacted ones" {
    const io = testing_io;
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [1024]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    transfer.torrent.private_torrent = false;
    transfer.extensions_enabled = true;
    var book: TrackerExchange = .{};
    var nodes: [64]bencode.Node = undefined;
    transfer.tracker_exchange = &book;
    transfer.pex_nodes = &nodes;
    try transfer.publish_tex();
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    try transfer.receive_tex("d5:addedl22:udp://t.example.com:69ee");
    try std.testing.expectEqual(@as(u32, 1), book.list.len);
    try std.testing.expectEqual(tracker_exchange.Source.exchanged, book.list.sources[0]);
    try std.testing.expectError(
        error.TrackerExchangeInvalidMessage,
        transfer.receive_tex("d5:addedi1ee"),
    );
    try book.record_contacted(io, "http://a.example/announce");
    try transfer.publish_tex();
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    transfer.pex_state.remote.tex_id = 9;
    try transfer.publish_tex();
    const sent = (try wire.decode(writer.buffered(), transfer.channel.layout)).message.extended;
    try std.testing.expectEqual(@as(u8, 9), sent.id);
    try std.testing.expectEqualStrings("d5:addedl25:http://a.example/announceee", sent.payload);
    const before = writer.buffered().len;
    transfer.last_tex_ms = null;
    try transfer.publish_tex();
    try std.testing.expectEqual(before, writer.buffered().len);
    transfer.torrent.private_torrent = true;
    try book.record_contacted(io, "http://b.example/announce");
    transfer.last_tex_ms = null;
    try transfer.publish_tex();
    try std.testing.expectEqual(before, writer.buffered().len);
}

test "v2 transport fallback: refused TCP reaches the uTP-only provider" {
    try run_utp_transport_case(.pure, false, true);
}

test "v2 transport fallback: hybrid wire identities and IPv6 retain exact data" {
    for ([_]UtpCase{ .pure, .hybrid_v1, .hybrid_upgrade, .proof }) |scenario| {
        try run_utp_transport_case(scenario, false, true);
        try run_utp_transport_case(scenario, true, true);
    }
}

test "v2 transport fallback: cancellation identity resource and storage failures are final" {
    for ([_]anyerror{
        error.Canceled,
        error.InfoHashMismatch,
        error.PeerIdMismatch,
        error.InvalidProtocol,
        error.HashMismatch,
        error.NoSpaceLeft,
        error.ConcurrencyUnavailable,
        error.SystemResources,
    }) |failure| try std.testing.expect(!peer_failure.transport_retryable(failure));
    try std.testing.expect(peer_failure.transport_retryable(error.ConnectionRefused));
    try std.testing.expect(peer_failure.transport_retryable(error.Timeout));
    try std.testing.expect(peer_failure.transport_retryable(error.PeerTimeout));
    try std.testing.expect(handshake_fallback(error.Timeout));
    try std.testing.expect(handshake_fallback(error.PeerTimeout));
}

test "v2 transport fallback: unavailable UDP reaches authenticated TCP provider" {
    try test_fallback_transport(.hybrid, true);
}

test "v2 transport fallback: alternate transport still rejects identity and content errors" {
    for ([_]UtpCase{ .bad_hash, .bad_sha1, .bad_sha256, .stall }) |scenario|
        try run_utp_transport_case(scenario, false, true);
}

test "v2 peer budget: initial inactivity survives timer refresh and releases on requested blocks" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{ .now_ms = 1000 });
    transfer.initial_finish_ms = 2500;
    try transfer.arm_useful_deadline(2000);
    try std.testing.expectEqual(@as(i64, 2500), transfer.active_finish_ms());
    try transfer.check_activity(2499);
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(2500));
    transfer = try activity_transfer(scratch, &writer, .{ .now_ms = 1000 });
    transfer.initial_finish_ms = 2500;
    const request: wire.Request = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = wire.block_bytes_max,
    };
    try transfer.peer.start_request(request, .{ .now_ms = 1000, .timeout_ms = 3000 });
    const block: [wire.block_bytes_max]u8 = @splat(0x42);
    try std.testing.expectError(error.InvalidBlock, transfer.accept_at(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = block[0..1],
    }, 2000));
    try std.testing.expectEqual(@as(?i64, 2500), transfer.initial_finish_ms);
    try transfer.accept_at(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = &block,
    }, 2400);
    try std.testing.expect(transfer.initial_finish_ms == null);
    try std.testing.expect(transfer.active_finish_ms() > 2500);
    try std.testing.expectEqual(@as(i64, 10000), transfer.finish_ms);
}

test "v2 peer budget: local rate waiting releases initial inactivity before requesting data" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    const start = now_ms(testing_io);
    var transfer = try activity_transfer(scratch, &writer, .{
        .now_ms = start,
        .global_finish_ms = start + 10000,
    });
    transfer.channel.network = null;
    transfer.channel.utp_idle_timeout_ms = 3000;
    transfer.initial_finish_ms = 0;
    transfer.rate_gate.waiting = true;
    try transfer.request_blocks();
    try std.testing.expect(transfer.initial_finish_ms == null);
    try std.testing.expectEqual(@as(usize, test_requests_max * 17), writer.buffered().len);
}

test "v2 peer budget: alternate transport cannot extend the current candidate ceiling" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    const a: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const b: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{ a, b }, 0);
    _ = scratch.candidates.next();
    const current_ms = now_ms(testing_io);
    const reserved_finish = current_ms + 100;
    var connection: Connection = .{
        .io = testing_io,
        .torrent = undefined,
        .scratch = scratch,
        .options = .{
            .address = a,
            .output_path = "unused",
            .transport_fallback = true,
            .peer_timeout_ms = 5000,
        },
        .finish_ms = current_ms + 10000,
        .peer_finish_ms = reserved_finish,
        .peer_id = @splat(0),
        .layout = undefined,
    };
    try connection.configure_alternate_budget(5000);
    try std.testing.expect(connection.peer_finish_ms.? <= reserved_finish);
    try std.testing.expectEqual(current_ms + 10000, connection.finish_ms);
}

test "v2 peer budget: discovered candidate ceiling survives transfer cleanup" {
    var connection: Connection = .{
        .io = testing_io,
        .torrent = undefined,
        .scratch = undefined,
        .options = .{
            .address = .{ .ip4 = .loopback(1) },
            .output_path = "unused",
        },
        .finish_ms = 10000,
        .peer_id = @splat(0),
        .layout = undefined,
    };
    var active: Transfer = undefined;
    active.peer_revision = 7;
    active.downloaded_total_bytes = 0;
    active.initial_finish_ms = 1000;
    connection.finish_transfer(&active);
    try std.testing.expectEqual(@as(?i64, 1000), connection.peer_finish_ms);
    try std.testing.expectEqual(@as(u64, 7), connection.peer_revision);
    active.initial_finish_ms = 500;
    connection.finish_transfer(&active);
    try std.testing.expectEqual(@as(?i64, 1000), connection.peer_finish_ms);
    active.initial_finish_ms = null;
    connection.finish_transfer(&active);
    try std.testing.expect(connection.peer_finish_ms == null);
}

test "v2 download: known peers are dialed at the session connection speed" {
    const io = testing_io;
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    const peers = [_]Io.net.IpAddress{
        .{ .ip4 = .loopback(1) },
        .{ .ip4 = .loopback(2) },
        .{ .ip4 = .loopback(3) },
    };
    scratch.candidates = try candidates_module.Pool.init(&peers, 0);
    var control: dial_control.Control = .{ .tokens_milli = 0 };
    control.configure(io, .{ .attempts_per_s = 10 });
    const started_ms = now_ms(io);
    var connection: Connection = .{
        .io = io,
        .torrent = undefined,
        .scratch = scratch,
        .options = .{
            .address = peers[0],
            .output_path = "unused",
            .dialing = .{ .control = &control },
        },
        .finish_ms = started_ms + 10_000,
        .peer_id = @splat(0),
        .layout = undefined,
    };
    try connection.select_peer();
    connection.finish_candidate();
    try std.testing.expect(try connection.next_peer());
    connection.finish_candidate();
    try std.testing.expect(now_ms(io) - started_ms >= 200);
    control.configure(io, .{ .attempts_per_s = 0 });
    connection.finish_ms = now_ms(io) + 100;
    try std.testing.expectError(error.Timeout, connection.next_peer());
    try std.testing.expect(connection.current_candidate == null);
    try std.testing.expectEqual(@as(usize, 1), try scratch.candidates.pending_count(.{}));
}

test "v2 download: a peer that gave data is redialed after the shortest delay" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    const address: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    scratch.candidates = try candidates_module.Pool.init(&.{address}, 0);
    var connection: Connection = .{
        .io = testing_io,
        .torrent = undefined,
        .scratch = scratch,
        .options = .{ .address = address, .output_path = "unused" },
        .finish_ms = 10000,
        .peer_id = @splat(0),
        .layout = undefined,
    };
    var active: Transfer = undefined;
    active.peer_revision = 0;
    active.initial_finish_ms = null;
    const record = &scratch.candidates.records[0];
    for ([_]u64{ 0, 0, 0, 16384 }, [_]u8{ 1, 2, 3, 1 }) |bytes, failures| {
        try scratch.candidates.activate(0);
        connection.current_candidate = 0;
        active.downloaded_total_bytes = bytes;
        connection.finish_transfer(&active);
        connection.finish_candidate();
        try std.testing.expectEqual(failures, record.fail_count);
    }
    const pool = &scratch.candidates;
    try std.testing.expect(!pool.requeue_due(record.failed_ms + 999));
    try std.testing.expect(pool.requeue_due(record.failed_ms + 1000));
}

test "v2 peer budget: transport budgets preserve the original global connection ceiling" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    const a: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const b: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{ a, b }, 0);
    _ = scratch.candidates.next();
    const current_ms = now_ms(testing_io);
    var connection: Connection = .{
        .io = testing_io,
        .torrent = undefined,
        .scratch = scratch,
        .options = .{
            .address = a,
            .output_path = "unused",
            .transport_fallback = true,
            .peer_timeout_ms = 5000,
        },
        .finish_ms = current_ms + 10000,
        .peer_id = @splat(0),
        .layout = undefined,
    };
    try connection.configure_peer_budget(connection.options.peer_timeout_ms);
    try std.testing.expectEqual(current_ms + 10000, connection.finish_ms);
    connection.peer_finish_ms = current_ms + 1000;
    const initial = try connection.handshake_timeout(5000);
    try std.testing.expect(initial.deadline.raw.toMilliseconds() < connection.peer_finish_ms.?);
    const fallback = connection.alternate_transport();
    const alternate = try fallback.handshake_timeout(5000);
    try std.testing.expectEqual(
        connection.peer_finish_ms.?,
        alternate.deadline.raw.toMilliseconds(),
    );
    try std.testing.expectEqual(connection.finish_ms, fallback.finish_ms);
    try std.testing.expectEqual(
        connection.peer_finish_ms,
        try fallback.initial_data_finish_ms(.utp),
    );
}

test "v2 peer budget: requested progress restores explicitly unlimited idle policy" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{ .now_ms = 1000 });
    transfer.initial_finish_ms = 2500;
    transfer.unlimited_idle = true;
    try transfer.peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = 1000, .timeout_ms = 3000 });
    const block: [wire.block_bytes_max]u8 = @splat(0x43);
    try transfer.accept_at(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = &block,
    }, 2000);
    try std.testing.expect(transfer.initial_finish_ms == null);
    try std.testing.expect(transfer.peer_timeout_ms() == null);
    try std.testing.expectEqual(transfer.finish_ms, transfer.active_finish_ms());
}

test "v2 dynamic candidates: queued replacement bounds an already waiting data peer" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 5000,
        .global_finish_ms = 2500,
    });
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const other: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{first}, 0);
    transfer.candidate_index = scratch.candidates.next().?.index;
    try transfer.check_activity(0);
    try std.testing.expect(transfer.initial_finish_ms == null);
    _ = try scratch.candidates.admit_direct(other);
    try transfer.check_activity(100);
    try std.testing.expectEqual(@as(?i64, 1300), transfer.initial_finish_ms);
    try transfer.check_activity(200);
    try std.testing.expectEqual(@as(?i64, 1300), transfer.initial_finish_ms);
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(1300));
    try std.testing.expectEqual(@as(i64, 2500), transfer.finish_ms);
}

test "v2 dynamic candidates: live inbox drains during data wait without renewing the budget" {
    const io = testing_io;
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 5000,
        .global_finish_ms = 2500,
    });
    var live: stream_module.Live = .{};
    var live_inboxes: stream_module.InboxRecords = .{};
    live.bind_inboxes(&live_inboxes);
    defer live.close(io);
    transfer.live = &live;
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const other: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{first}, 0);
    transfer.candidate_index = scratch.candidates.next().?.index;
    try transfer.check_activity(0);
    try live.peers.push(io, other);
    try transfer.check_activity(100);
    try std.testing.expectEqual(@as(u64, 1), transfer.peer_revision);
    try std.testing.expectEqual(@as(?i64, 1300), transfer.initial_finish_ms);
    try live.peers.push(io, other);
    try transfer.check_activity(200);
    try std.testing.expectEqual(@as(u64, 2), transfer.peer_revision);
    try std.testing.expectEqual(@as(usize, 1), try scratch.candidates.pending_count(.{}));
    try std.testing.expectEqual(@as(?i64, 1300), transfer.initial_finish_ms);
    transfer.release_initial_budget();
    try transfer.arm_useful_deadline(1000);
    try transfer.check_activity(1400);
    try std.testing.expect(transfer.initial_finish_ms == null);
    try std.testing.expectEqual(@as(i64, 2500), transfer.finish_ms);
}

test "v2 dynamic candidates: strict transport ignores unsupported PEX alternatives" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 5000,
        .global_finish_ms = 2500,
    });
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const other: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{ first, other }, 0);
    transfer.candidate_index = scratch.candidates.next().?.index;
    scratch.candidates.records[1].source = 0;
    transfer.strict_utp = true;
    try transfer.check_activity(100);
    try std.testing.expect(transfer.initial_finish_ms == null);
    scratch.candidates.records[1].flags = 4;
    try transfer.check_activity(200);
    try std.testing.expectEqual(@as(?i64, 1350), transfer.initial_finish_ms);
}

test "v2 dynamic candidates: inbox peers beyond a full pool are dropped and consumed" {
    const io = testing_io;
    var pool: candidates_module.Pool = .{};
    for (0..candidates_module.peers_max) |index| {
        _ = try pool.admit_direct(.{ .ip4 = .loopback(@intCast(index + 1)) });
    }
    var live: stream_module.Live = .{};
    var live_inboxes: stream_module.InboxRecords = .{};
    live.bind_inboxes(&live_inboxes);
    defer live.close(io);
    try live.peers.push(io, .{ .ip6 = .loopback(1) });
    var revision: u64 = 0;
    const before = pool;
    try receive_live_candidates(.{
        .io = io,
        .live = &live,
        .revision = &revision,
        .candidates = &pool,
    });
    try std.testing.expectEqual(@as(u64, 1), revision);
    try std.testing.expectEqualDeep(before, pool);
}

test "v2 peer budget: short byte idle does not become a whole block deadline" {
    const io = testing_io;
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const other: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{ first, other }, 0);
    _ = scratch.candidates.next();
    const start_ms = now_ms(io);
    var connection: Connection = .{
        .io = io,
        .torrent = undefined,
        .scratch = scratch,
        .options = .{ .address = first, .output_path = "unused", .peer_timeout_ms = 100 },
        .finish_ms = start_ms + 5000,
        .peer_id = @splat(0),
        .layout = undefined,
    };
    try connection.configure_peer_budget(100);
    try std.testing.expectEqual(@as(?u32, 100), connection.options.peer_timeout_ms);
    try std.testing.expect(connection.peer_finish_ms.? > start_ms + 100);
    try std.testing.expect(connection.peer_finish_ms.? <= start_ms + 3000);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 100,
        .global_finish_ms = 5000,
    });
    transfer.candidate_index = 0;
    try transfer.check_activity(100);
    try std.testing.expectEqual(@as(?i64, 2550), transfer.initial_finish_ms);
    try std.testing.expectEqual(@as(?u32, 100), transfer.peer_timeout_ms());
    try transfer.check_activity(500);
}

test "v2 dynamic candidates: late replacement bounds a stall after useful progress" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 5000,
        .global_finish_ms = 2500,
    });
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const other: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{first}, 0);
    transfer.candidate_index = scratch.candidates.next().?.index;
    transfer.release_initial_budget();
    _ = try scratch.candidates.admit_direct(other);
    try transfer.check_activity(100);
    try std.testing.expectEqual(@as(i64, 1300), transfer.active_finish_ms());
    try std.testing.expect(transfer.initial_finish_ms == null);
    try transfer.arm_useful_deadline(1200);
    try transfer.check_activity(1300);
    try std.testing.expectEqual(@as(i64, 2400), transfer.active_finish_ms());
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(2400));
}

test "v2 dynamic candidates: a skipped request cannot outlive the reserved inactivity" {
    try expect_reserved_finish(1, 1300);
}

test "v2 dynamic candidates: a request queued behind useful progress renews its inactivity" {
    try expect_reserved_finish(0, 2100);
}

fn expect_reserved_finish(answered_block: u32, finish_ms: i64) !void {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 5000,
        .global_finish_ms = 2500,
    });
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const other: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{ first, other }, 0);
    transfer.candidate_index = scratch.candidates.next().?.index;
    transfer.release_initial_budget();
    for (0..2) |index| try transfer.peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = @intCast(index * wire.block_bytes_max),
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = 0, .timeout_ms = 5000 });
    try transfer.check_activity(100);
    for (scratch.peers[0].pending[0..2]) |pending|
        try std.testing.expectEqual(@as(u64, 1300), pending.?.deadline_ms);
    const block: [wire.block_bytes_max]u8 = @splat(0x32);
    try transfer.accept_at(.{
        .piece_index = 0,
        .begin_bytes = answered_block * wire.block_bytes_max,
        .block = &block,
    }, 900);
    try std.testing.expectEqual(@as(?i64, 2100), transfer.useful_finish_ms);
    try std.testing.expectEqual(finish_ms, transfer.active_finish_ms());
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(finish_ms));
}

test "v2 dynamic candidates: a canceled block that still arrives renews the inactivity" {
    try expect_late_finish(.{ .answered_block = 0, .arrived_ms = 900, .finish_ms = 2100 });
}

test "v2 dynamic candidates: a block never asked for or canceled long ago renews nothing" {
    try expect_late_finish(.{ .answered_block = 3, .arrived_ms = 900, .finish_ms = 1300 });
    try expect_late_finish(.{ .answered_block = 0, .arrived_ms = 1299, .due_ms = 1299 });
}

const LateAnswer = struct {
    answered_block: u32,
    arrived_ms: i64,
    due_ms: ?u64 = null,
    finish_ms: i64 = 1300,
};

fn expect_late_finish(late: LateAnswer) !void {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 5000,
        .global_finish_ms = 2500,
    });
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const other: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{ first, other }, 0);
    transfer.candidate_index = scratch.candidates.next().?.index;
    transfer.release_initial_budget();
    var requests: [2]wire.Request = undefined;
    for (&requests, 0..) |*request, index| {
        request.* = .{
            .piece_index = 0,
            .begin_bytes = @intCast(index * wire.block_bytes_max),
            .length_bytes = wire.block_bytes_max,
        };
        try transfer.peer.start_request(request.*, .{ .now_ms = 0, .timeout_ms = 5000 });
    }
    try transfer.check_activity(100);
    try std.testing.expectEqual(@as(i64, 1300), transfer.active_finish_ms());
    if (late.due_ms) |due_ms| scratch.peers[0].pending[0].?.deadline_ms = due_ms;
    try std.testing.expect(transfer.peer.cancel_request(requests[0]));
    const block: [wire.block_bytes_max]u8 = @splat(0x32);
    try transfer.accept_at(.{
        .piece_index = 0,
        .begin_bytes = late.answered_block * wire.block_bytes_max,
        .block = &block,
    }, late.arrived_ms);
    try std.testing.expectEqual(late.finish_ms, transfer.active_finish_ms());
    try std.testing.expectError(error.PeerTimeout, transfer.check_activity(late.finish_ms));
}

test "v2 dynamic candidates: local quota wait does not consume replacement inactivity" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 5000,
        .global_finish_ms = 2500,
    });
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const other: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{ first, other }, 0);
    transfer.candidate_index = scratch.candidates.next().?.index;
    transfer.release_initial_budget();
    transfer.rate_gate.waiting = true;
    try transfer.check_activity(100);
    try std.testing.expect(transfer.candidate_idle_ms == null);
    try std.testing.expectEqual(@as(i64, 2500), transfer.active_finish_ms());
    transfer.rate_gate.waiting = false;
    try transfer.check_activity(200);
    try std.testing.expectEqual(@as(i64, 1350), transfer.active_finish_ms());
    try std.testing.expectEqual(@as(?u32, 1150), transfer.candidate_idle_ms);
}

test "v2 dynamic candidates: short byte idle and unlimited policy survive replacement updates" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [32]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = 100,
        .global_finish_ms = 5000,
    });
    const first: Io.net.IpAddress = .{ .ip4 = .loopback(1) };
    const other: Io.net.IpAddress = .{ .ip6 = .loopback(2) };
    scratch.candidates = try candidates_module.Pool.init(&.{ first, other }, 0);
    transfer.candidate_index = scratch.candidates.next().?.index;
    transfer.release_initial_budget();
    try transfer.check_activity(100);
    try std.testing.expectEqual(@as(?u32, 100), transfer.peer_timeout_ms());
    try std.testing.expectEqual(@as(?u32, 2450), transfer.useful_timeout_ms());
    transfer = try activity_transfer(scratch, &writer, .{
        .peer_timeout_ms = null,
        .global_finish_ms = 5000,
    });
    transfer.candidate_index = 0;
    transfer.release_initial_budget();
    try transfer.check_activity(100);
    try std.testing.expect(transfer.peer_timeout_ms() == null);
    try std.testing.expect(transfer.candidate_idle_ms == null);
    try std.testing.expectEqual(@as(i64, 5000), transfer.active_finish_ms());
}

const HandshakeInjection = struct {
    io: Io,
    server: *Io.net.Server,
    live: *stream_module.Live,
    replacement: ?Io.net.IpAddress = null,
    received: Io.Event = .unset,
    observed_eof: bool = false,

    fn run(self: *HandshakeInjection) !void {
        const stream = try connect.accept(self.io, self.server, timeout_ms(3000));
        defer stream.close(self.io);
        var bytes: [handshake.handshake_bytes_len]u8 = undefined;
        var offset: usize = 0;
        while (offset < bytes.len) {
            var slices = [_][]u8{bytes[offset..]};
            const result = try self.io.operateTimeout(.{ .net_read = .{
                .socket_handle = stream.socket.handle,
                .data = &slices,
            } }, timeout_ms(3000));
            const count = (try result.net_read).data_len;
            if (count == 0) return error.EndOfStream;
            offset += count;
        }
        self.received.set(self.io);
        if (self.replacement) |address| try self.live.peers.push(self.io, address);
        var byte: [1]u8 = undefined;
        var slices = [_][]u8{&byte};
        const result = try self.io.operateTimeout(.{ .net_read = .{
            .socket_handle = stream.socket.handle,
            .data = &slices,
        } }, timeout_ms(3000));
        self.observed_eof = (try result.net_read).data_len == 0;
    }
};

test "v2 dynamic handshake: late contact reserves time and cancels the stalled socket" {
    var runtime: @import("../io/runtime.zig").Runtime = undefined;
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.pure_v2);
    defer fixture.deinit();
    fixture.scratch.candidates = .{};
    var live: stream_module.Live = undefined;
    in_place.assign_defaults(stream_module.Live, &live);
    var live_inboxes: stream_module.InboxRecords = .{};
    live.bind_inboxes(&live_inboxes);
    defer live.close(io);
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var injection: HandshakeInjection = .{
        .io = io,
        .server = &server,
        .live = &live,
        .replacement = .{ .ip6 = .loopback(9) },
    };
    var peer = try io.concurrent(HandshakeInjection.run, .{&injection});
    defer peer.cancel(io) catch {};
    const start_ms = now_ms(io);
    var connection: Connection = .{
        .io = io,
        .torrent = fixture.torrent,
        .scratch = fixture.scratch,
        .options = .{
            .address = server.socket.address,
            .output_path = "unused",
            .peer_timeout_ms = 5000,
            .live = &live,
            .network = &fixture.monitor,
        },
        .finish_ms = start_ms + 2000,
        .peer_id = @splat(0x33),
        .layout = try layout_module.layout_for_native(fixture.torrent),
    };
    try std.testing.expectError(error.Timeout, connection.open());
    try std.testing.expect(now_ms(io) - start_ms < 1600);
    try peer.await(io);
    try std.testing.expect(injection.observed_eof);
    try std.testing.expectEqual(@as(usize, 1), try fixture.scratch.candidates.pending_count(.{}));
    try std.testing.expectEqual(@as(u32, 0), fixture.monitor.active_connections.load(.acquire));
    try runtime.quiesce();
    const pool = runtime.pool.snapshot();
    try std.testing.expectEqual(pool.calls, pool.releases);
    try std.testing.expectEqual(@as(usize, 0), pool.denied);
    try std.testing.expectEqual(@as(u32, 0), pool.used);
    try std.testing.expect(pool.used_max <= @import("../io/runtime.zig").workers_max);
}

test "v2 dynamic handshake: caller cancellation joins the opener and closes its socket" {
    const io = testing_io;
    var fixture: UploadFixture = undefined;
    in_place.assign_defaults(UploadFixture, &fixture);
    try fixture.init(.pure_v2);
    defer fixture.deinit();
    fixture.scratch.candidates = .{};
    var live: stream_module.Live = undefined;
    in_place.assign_defaults(stream_module.Live, &live);
    var live_inboxes: stream_module.InboxRecords = .{};
    live.bind_inboxes(&live_inboxes);
    defer live.close(io);
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    var injection: HandshakeInjection = .{ .io = io, .server = &server, .live = &live };
    var peer = try io.concurrent(HandshakeInjection.run, .{&injection});
    defer peer.cancel(io) catch {};
    var connection: Connection = .{
        .io = io,
        .torrent = fixture.torrent,
        .scratch = fixture.scratch,
        .options = .{
            .address = server.socket.address,
            .output_path = "unused",
            .peer_timeout_ms = 5000,
            .live = &live,
            .network = &fixture.monitor,
        },
        .finish_ms = now_ms(io) + 5000,
        .peer_id = @splat(0x33),
        .layout = try layout_module.layout_for_native(fixture.torrent),
    };
    var future = try io.concurrent(Connection.open, .{&connection});
    defer {
        var established: ?Established = future.cancel(io) catch null;
        if (established) |*active| {
            active.close(io);
            fixture.monitor.disconnected();
        }
    }
    try injection.received.waitTimeout(io, timeout_ms(1000));
    try std.testing.expectError(error.Canceled, future.cancel(io));
    try peer.await(io);
    try std.testing.expect(injection.observed_eof);
    try std.testing.expectEqual(@as(u32, 0), fixture.monitor.active_connections.load(.acquire));
}

fn completed_opening(established: Established) anyerror!Established {
    return established;
}

test "v2 dynamic handshake: discarding completed success closes the unclaimed socket once" {
    const io = testing_io;
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer server.deinit(io);
    const client = try connect.connect(io, server.socket.address, timeout_ms(1000));
    var socket_owned = true;
    defer if (socket_owned) client.close(io);
    const remote = try connect.accept(io, &server, timeout_ms(1000));
    defer remote.close(io);
    var monitor: network_module.Monitor = .{};
    try monitor.connected();
    var opening: Opening = .{ .connection = .{
        .io = io,
        .torrent = undefined,
        .scratch = undefined,
        .options = .{
            .address = server.socket.address,
            .output_path = "unused",
            .network = &monitor,
        },
        .finish_ms = now_ms(io) + 2000,
        .peer_id = @splat(0),
        .layout = .{ .piece_count = 1, .piece_length_bytes = 1, .last_piece_length_bytes = 1 },
    } };
    {
        var future = try io.concurrent(
            completed_opening,
            .{Established{ .transport = .{ .tcp = .{ .stream = client } } }},
        );
        socket_owned = false;
        defer opening.discard(&future);
        _ = try future.await(io);
    }
    try std.testing.expectEqual(@as(u32, 0), monitor.active_connections.load(.acquire));
    var byte: [1]u8 = undefined;
    var slices = [_][]u8{&byte};
    const result = try io.operateTimeout(.{ .net_read = .{
        .socket_handle = remote.socket.handle,
        .data = &slices,
    } }, timeout_ms(1000));
    try std.testing.expectEqual(@as(usize, 0), (try result.net_read).data_len);
}

test "v2 download: completion syncs then applies executable bits and symlinks" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var source: [512]u8 = undefined;
    const root = try merkle.root("abc");
    const encoded = try std.fmt.bufPrint(&source, "d4:infod9:file treed" ++
        "1:ad0:d4:attr1:x6:lengthi3e11:pieces root32:{s}ee" ++
        "4:linkd0:d4:attr1:l12:symlink pathl1:aeeee" ++
        "12:meta versioni2e4:name4:root12:piece lengthi16384ee" ++
        "12:piece layersdee", .{&root});
    var nodes: [64]bencode.Node = undefined;
    var entries: [4]torrent_module.File = undefined;
    var paths: [8]bencode.Span = undefined;
    const torrent = try torrent_module.parse(encoded, .{
        .nodes = &nodes,
        .files = &entries,
        .path_components = &paths,
    });
    var parent: [files.path_bytes_max]u8 = undefined;
    const parent_length = try temporary.dir.realPath(io, &parent);
    var path: [files.path_bytes_max]u8 = undefined;
    const output = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..parent_length]});
    const workspace = try std.testing.allocator.create(storage_module.Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.* = .{};
    const storage = try storage_module.open(io, torrent, .{ .path = output }, workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    var progress: progress_module.Progress = .{};
    try finish_storage(io, .{
        .torrent = torrent,
        .storage = storage,
        .workspace = workspace,
        .finish_ms = now_ms(io) + 5000,
        .progress = &progress,
    });
    var link: [16]u8 = undefined;
    const length = try temporary.dir.readLink(io, "output/link", &link);
    try std.testing.expectEqualStrings("a", link[0..length]);
    try std.testing.expect(workspace.files.entries[1].virtual);
}

test "v2 download: an initial word set configures more than sixty four files" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var entries: [130]torrent_module.File = undefined;
    for (&entries, 0..) |*entry, index| entry.* = .{
        .length_bytes = 1,
        .piece_start = @intCast(index),
        .piece_count = 1,
        .path_components_start = 0,
        .path_components_count = 1,
        .pieces_root = .{ .start = 0, .end = 32 },
    };
    const source: *const [64]u8 = &@splat(0);
    var torrent: torrent_module.Torrent = .{
        .source = source,
        .files = &entries,
        .path_components = &.{},
        .info = .{},
        .name = .{},
        .announce = .{},
        .info_hash = @splat(0),
        .piece_length_bytes = 16384,
        .length_bytes = entries.len,
        .aligned_length_bytes = entries.len * 16384,
        .piece_count = entries.len,
        .private_torrent = false,
    };
    const words = [_]u64{ 1, 0, 1 << 1 };
    var memory = try file_policy.FilePolicyMemory.init(allocator, 256);
    defer memory.deinit(allocator);
    var policy = try file_policy.Controller.init_with_memory(memory);
    var policy_streams: file_policy.StreamStorage = undefined;
    policy.attach_streams(&policy_streams);
    var options: Options = .{
        .address = .{ .ip4 = .loopback(1) },
        .output_path = "unused",
        .selected_set = &words,
        .policy = &policy,
    };
    _ = try configure_controlled(io, torrent, options, &policy);
    try std.testing.expectEqual(@as(u32, 2), policy.snapshot(io).selected_count);
    try std.testing.expectEqualSlices(u64, &words, (try storage_words(io, torrent, &policy)).?);
    try std.testing.expectError(error.FilePolicyRequired, uncontrolled_bits(torrent, options));
    options.selected_files = 1;
    try std.testing.expectError(error.InvalidFileSelection, uncontrolled_bits(torrent, options));
    torrent.files = entries[0..3];
    options.selected_files = null;
    options.selected_set = &.{5};
    try std.testing.expectEqual(@as(?u64, 5), try uncontrolled_bits(torrent, options));
    options.selected_set = &.{8};
    try std.testing.expectError(error.InvalidFileIndex, uncontrolled_bits(torrent, options));
}

test "v2 download: lost verified pieces send lt_donthave and received donthave clears offers" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    transfer.torrent.private_torrent = false;
    transfer.extensions_enabled = true;
    transfer.pex_state.remote.dont_have_id = 7;
    transfer.space.advertised[0] = 0x80;
    try transfer.advertise_verified();
    const sent = (try wire.decode(writer.buffered(), transfer.channel.layout)).message.extended;
    try std.testing.expectEqual(@as(u8, 7), sent.id);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, sent.payload);
    try std.testing.expectEqual(@as(u8, 0), transfer.space.advertised[0]);
    const before = writer.buffered().len;
    transfer.space.advertised[0] = 0x80;
    transfer.pex_state.remote.dont_have_id = 0;
    try transfer.advertise_verified();
    try std.testing.expectEqual(before, writer.buffered().len);
    try std.testing.expect(transfer.peer.has_piece(0));
    try transfer.receive_extension(.{ .id = local_dont_have_id, .payload = &.{ 0, 0, 0, 0 } });
    try std.testing.expect(!transfer.peer.has_piece(0));
    try std.testing.expectError(
        error.InvalidDontHave,
        transfer.receive_extension(.{ .id = local_dont_have_id, .payload = &.{ 0, 0, 0, 9 } }),
    );
    try std.testing.expectError(
        error.InvalidDontHave,
        transfer.receive_extension(.{ .id = local_dont_have_id, .payload = &.{0} }),
    );
    try std.testing.expectEqual(peer_failure.Scope.peer, session_scope(error.InvalidDontHave));
}

test "v2 download: a peer stopped before a HAVE leaves announces that piece once" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(output[0..0]);
    var transfer = try test_transfer(scratch, &writer);
    const shared = &test_swarm.shared;
    @memset(&transfer.space.advertised, 0);
    mark(shared.verified, 0);
    shared.remaining = 0;
    transfer.advertised_generation = shared.verified_generation.load(.acquire);
    _ = shared.verified_generation.fetchAdd(1, .acq_rel);
    try std.testing.expectError(error.WriteFailed, transfer.advertise_verified());
    writer = .fixed(&output);
    transfer.advertise_final();
    const sent = (try wire.decode(writer.buffered(), transfer.channel.layout)).message;
    try std.testing.expectEqual(@as(u32, 0), sent.have);
    const sent_len = writer.buffered().len;
    transfer.advertise_final();
    try std.testing.expectEqual(sent_len, writer.buffered().len);
}

test "v2 download: a peer stopped at completion still announces the last verified piece" {
    const scratch = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(scratch);
    var output: [128]u8 = undefined;
    var writer: Io.Writer = .fixed(&output);
    var transfer = try test_transfer(scratch, &writer);
    const shared = &test_swarm.shared;
    @memset(&transfer.space.advertised, 0);
    mark(shared.verified, 0);
    shared.remaining = 0;
    transfer.advertise_final();
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    transfer.advertised_generation = shared.verified_generation.load(.acquire);
    _ = shared.verified_generation.fetchAdd(1, .acq_rel);
    shared.remaining = 1;
    transfer.advertise_final();
    try std.testing.expectEqual(@as(usize, 0), writer.buffered().len);
    shared.remaining = 0;
    transfer.advertise_final();
    const sent = (try wire.decode(writer.buffered(), transfer.channel.layout)).message;
    try std.testing.expectEqual(@as(u32, 0), sent.have);
    const sent_len = writer.buffered().len;
    transfer.advertise_final();
    try std.testing.expectEqual(sent_len, writer.buffered().len);
}
