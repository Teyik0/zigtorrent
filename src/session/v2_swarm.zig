const std = @import("std");
const Io = std.Io;
const Sha256 = std.crypto.hash.sha2.Sha256;
const tcp = @import("../net/tcp.zig");
const wire = @import("../peer/message.zig");
const hash_wire = @import("../peer/hash.zig");
const state = @import("../peer/state.zig");
const merkle = @import("../torrent/merkle.zig");
const block_picker = @import("../torrent/block_picker.zig");
const scheduler_module = @import("../torrent/scheduler.zig");
const torrent_module = @import("../torrent/metainfo_v2.zig");
const layout_module = @import("../torrent/v2_layout.zig");
const piece_stage = @import("../storage/piece_stage.zig");
const v2_piece = @import("../storage/v2_piece.zig");
const files = @import("../storage/files.zig");
const ip_filter_module = @import("../net/ip_filter_controller.zig");
const availability = @import("availability.zig");
const choker_module = @import("choker.zig");
const swarm_settings = @import("swarm_settings.zig");
const candidates_module = @import("peer_candidates.zig");
const stream_module = @import("stream.zig");
const progress_module = @import("progress.zig");
const policy_module = @import("v2_policy.zig");
const peer_hooks = @import("peer_hooks.zig");
const share_mode = @import("share_mode.zig");
const incoming_peers = @import("incoming_peers.zig");
const piece_controls = @import("piece_controls.zig");
const swarm_core = @import("swarm_core.zig");

pub const peers_capacity = scheduler_module.swarm_peers_max;
pub const peers_default = 8;
pub const piece_slots_max = scheduler_module.swarm_slots_max;
pub const staged_slots_max = 2;
pub const arena_bytes = 8 * 1024 * 1024;
pub const leaves_max = tcp.piece_bytes_max / wire.block_bytes_max;
pub const queries_max = 4;
pub const query_ms_max = 60_000;
pub const Picker = block_picker.Picker(.{
    .downloading_max = piece_slots_max,
    .blocks_max = piece_stage.blocks_max,
});
const bitmap_bytes_max = tcp.pieces_max / 8;
const rank_required_ms = 0;
const rank_urgent_ms = 1;
const rank_window_ms = 2;
const rank_user_ms = 3;

comptime {
    std.debug.assert(peers_capacity <= block_picker.peers_max);
    std.debug.assert(peers_capacity == availability.swarm_workers_max);
    std.debug.assert(arena_bytes >= tcp.piece_bytes_max);
    std.debug.assert(piece_stage.blocks_max <= std.math.maxInt(u16));
}

pub const Query = struct {
    piece_index: u32,
    request: hash_wire.Request,
    expected: merkle.Hash,
    block_count: u32,
    leaves: [leaves_max]merkle.Hash,
    contributors: [leaves_max]?candidates_module.PeerKey,
    sent_by: ?u8 = null,
    tried: block_picker.PeerMask = 0,
    opened_ms: i64 = 0,
};

pub const Workspace = struct {
    arena: [arena_bytes]u8,
    stages: [staged_slots_max]piece_stage.Workspace,
    picker: Picker,
    availability: availability.SwarmWorkspace,
    block_counts: [tcp.pieces_max]u16,
    contributors: [piece_slots_max][leaves_max]?candidates_module.PeerKey,
    deadlines: [block_picker.deadlines_max]block_picker.Deadline,
    live_deadlines: [block_picker.deadlines_max]block_picker.Deadline,
    queries: [queries_max]?Query,
    share_allowed: [bitmap_bytes_max]u8,
    share_mask: [bitmap_bytes_max]u8,
    share_have: [bitmap_bytes_max]u8,
    upload_checked: [bitmap_bytes_max]u8,
    slot_info: [piece_slots_max]?layout_module.Piece,
    live_priorities: [tcp.pieces_max]u8,
    live_queue: [piece_slots_max]piece_controls.QueueEntry,
    unfinished: [piece_slots_max]UnfinishedPiece,
    trust: swarm_core.Trust,

    pub fn scratch_piece(self: *Workspace) *[tcp.piece_bytes_max]u8 {
        return self.arena[0..tcp.piece_bytes_max];
    }
};

pub const Config = struct {
    peers_max: u8 = peers_default,
    sequential: bool = false,
    peer_pieces_max: u32 = std.math.maxInt(u32),
    piece_deadlines: []const block_picker.Deadline = &.{},
    choking: choker_module.Config = .{},
    send_redundant_have: bool = true,
    settings_live: ?swarm_settings.Subscription = null,
    peer_filter: ?*ip_filter_module.Controller = null,
    live: ?*stream_module.Live = null,
    progress: ?*progress_module.Progress = null,
    policy_context: ?policy_module.Context = null,
    required: ?[]const u8 = null,
    urgent: ?[]const u8 = null,
    hooks: peer_hooks.Hooks = .{},
    share_mode: ?ShareMode = null,
    upload_mode: ?*const std.atomic.Value(bool) = null,
    local_peer_id: [20]u8 = @splat(0),
    allow_multiple_connections_per_ip: bool = true,
};

pub const ShareMode = @import("swarm.zig").ShareMode;
pub const Direction = incoming_peers.Direction;

pub const Init = struct {
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files.Storage,
    workspace: *Workspace,
    peer_bitmaps: ?[]availability.Bitmap = null,
    piece_memory: []u8 = &.{},
    piece_slots_target: usize = scheduler_module.swarm_slots_default,
    candidates: *candidates_module.Pool,
    verified: []u8,
    priorities: []const u8,
    finish_ms: i64,
    seed: u64,
    config: Config = .{},
};

pub const Received = enum { ignored, stored, verified, failed, banned_self };
pub const Advertisement = union(enum) { have: u32, lost: u32 };
pub const ChokeInput = struct {
    interested: bool,
    uploaded_bytes: u64 = 0,
    downloaded_bytes: u64 = 0,
    remote_seed: bool = false,
};
pub const Resolved = struct { matched: bool, banned_self: bool };

const UnfinishedPiece = @import("swarm.zig").UnfinishedPiece;
const Writing = struct { slot: u8, block: block_picker.Block, piece: layout_module.Piece };
const Bans = struct { keys: [leaves_max]u8 = undefined, len: usize = 0 };

pub const Shared = struct {
    io: Io,
    torrent: torrent_module.Torrent,
    storage: files.Storage,
    workspace: *Workspace,
    candidates: *candidates_module.Pool,
    verified: []u8,
    priorities: []const u8,
    base_priorities: []const u8,
    finish_ms: i64,
    config: Config,
    choker: choker_module.Choker,
    mutex: Io.Mutex = .init,
    commit_mutex: Io.Mutex = .init,
    proof_mutex: Io.Mutex = .init,
    failure: ?anyerror = null,
    remaining: u32 = 0,
    staged: bool = false,
    slots_active: u8 = 1,
    piece_memory: []u8 = &.{},
    piece_slots_target: usize = scheduler_module.swarm_slots_default,
    stages: [staged_slots_max]?piece_stage.Stage = @splat(null),
    stage_mutex: [staged_slots_max]Io.Mutex = @splat(.init),
    slot_pieces: [piece_slots_max]?u32 = @splat(null),
    core: swarm_core.SwarmCore = .{},
    verifying: [piece_slots_max]?u32 = @splat(null),
    verified_generation: std.atomic.Value(u64) = .init(0),
    assigned: [peers_capacity]?u8 = @splat(null),
    evict: [peers_capacity]std.atomic.Value(bool) = @splat(.init(false)),
    unchoke_bypass: [peers_capacity]bool = @splat(false),
    remote_seed: [peers_capacity]bool = @splat(false),
    banned_peers: u32 = 0,
    active_sessions: std.atomic.Value(u32) = .init(0),
    work_mutex: Io.Mutex = .init,
    work_exhausted: std.atomic.Value(bool) = .init(false),
    rarity_published_ms: i64 = 0,
    remote_ids: [peers_capacity]?[20]u8 = @splat(null),
    incoming_worker: [peers_capacity]bool = @splat(false),
    duplicates_closed: u64 = 0,
    uploaded_bytes: u64 = 0,
    share_random: u64 = 0x5eed,
    live_sync: piece_controls.Sync = .{},
    addresses: [peers_capacity]?Io.net.IpAddress = @splat(null),
    connecting_since_ms: [peers_capacity]?i64 = @splat(null),
    inbound_evictions: u64 = 0,
    external_learned: bool = false,
    priority_evictions: u64 = 0,
    unfinished_len: u8 = 0,
    restored_blocks: u32 = 0,

    pub fn init(options: Init) !Shared {
        const torrent = options.torrent;
        if (torrent.piece_count > tcp.pieces_max) return error.TooManyPieces;
        const workspace = options.workspace;
        const bitmaps = options.peer_bitmaps orelse &workspace.availability.inline_peers;
        if (options.config.peers_max == 0 or options.config.peers_max > bitmaps.len)
            return error.InvalidPeerLimit;
        try validate_deadlines(options.config.piece_deadlines, torrent.piece_count);
        if (options.priorities.len < torrent.piece_count) return error.BufferTooSmall;
        if (options.config.share_mode) |mode| {
            if (mode.ratio_target == 0) return error.InvalidShareTarget;
        }
        try fill_block_counts(torrent, &workspace.block_counts);
        try workspace.picker.init_in_place(.{
            .piece_count = torrent.piece_count,
            .piece_length_bytes = @intCast(torrent.piece_length_bytes),
            .last_piece_length_bytes = if (torrent.piece_count == 0)
                0
            else
                @intCast(torrent.piece_length_bytes),
        });
        workspace.picker.block_counts = workspace.block_counts[0..torrent.piece_count];
        try workspace.availability.reset_with(torrent.piece_count, bitmaps);
        workspace.queries = @splat(null);
        workspace.trust.reset();
        workspace.slot_info = @splat(null);
        @memset(workspace.share_allowed[0..bitmap_length(torrent.piece_count)], 0);
        @memset(workspace.upload_checked[0..bitmap_length(torrent.piece_count)], 0);
        var shared: Shared = .{
            .io = options.io,
            .torrent = torrent,
            .storage = options.storage,
            .workspace = workspace,
            .candidates = options.candidates,
            .verified = options.verified,
            .priorities = options.priorities[0..torrent.piece_count],
            .base_priorities = options.priorities[0..torrent.piece_count],
            .finish_ms = options.finish_ms,
            .config = options.config,
            .choker = try choker_module.Choker.init(options.config.choking, options.seed),
            .piece_memory = options.piece_memory,
            .piece_slots_target = options.piece_slots_target,
        };
        shared.live_sync.attach(&workspace.live_deadlines);
        shared.configure_slots();
        try workspace.picker.limit_slots(shared.slots_active);
        shared.remaining = shared.count_remaining();
        try shared.capture_unfinished();
        try shared.sync_live(true);
        return shared;
    }

    fn capture_unfinished(self: *Shared) !void {
        self.unfinished_len = 0;
        const live = self.config.live orelse return;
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

    pub fn restore_unfinished(self: *Shared) !void {
        try self.lock();
        defer self.unlock();
        defer self.unfinished_len = 0;
        for (self.workspace.unfinished[0..self.unfinished_len]) |*entry| {
            const slot = self.free_slot() orelse return;
            try self.restore_entry(slot, entry);
        }
    }

    fn free_slot(self: *const Shared) ?u8 {
        for (0..self.slots_active) |slot| {
            if (self.workspace.picker.slot_piece(slot) == null) return @intCast(slot);
        }
        return null;
    }

    fn restore_entry(self: *Shared, slot: u8, entry: *const UnfinishedPiece) !void {
        const index = entry.piece_index;
        if (index >= self.torrent.piece_count or has(self.verified, index)) return;
        if (self.priorities[index] == 0) return;
        if (self.workspace.picker.slot_index(index) != null) return;
        const blocks_count = self.workspace.picker.blocks_of(index);
        if ((blocks_count + 7) / 8 * 8 != entry.blocks_count) return;
        if (!entry.restorable(blocks_count)) return;
        try self.workspace.picker.begin_piece(slot, index);
        self.slot_pieces[slot] = index;
        self.open_slot(slot, index) catch |err| {
            self.workspace.picker.drop(index);
            self.slot_pieces[slot] = null;
            return err;
        };
        const piece = try layout_module.info_native(self.torrent, index);
        for (0..blocks_count) |block_index| {
            if (!entry.finished(block_index)) continue;
            const begin_bytes: u32 = @intCast(block_index * wire.block_bytes_max);
            const length = @min(piece.length_bytes - begin_bytes, wire.block_bytes_max);
            if (!try self.load_block(slot, piece, begin_bytes, length)) continue;
            try self.workspace.picker.restore_finished(.{
                .piece_index = index,
                .block_index = @intCast(block_index),
            });
            self.record_contributor(slot, @intCast(block_index), null);
            self.restored_blocks +|= 1;
        }
    }

    fn load_block(
        self: *Shared,
        slot: u8,
        piece: layout_module.Piece,
        begin_bytes: u32,
        length: u32,
    ) !bool {
        const output = if (self.staged)
            self.workspace.scratch_piece()[0..length]
        else
            self.slot_bytes(slot, piece.length_bytes)[begin_bytes..][0..length];
        const offset = piece.storage_offset_bytes + begin_bytes;
        const read = self.storage.read(self.io, output, offset) catch return false;
        if (read != length) return false;
        if (!self.staged) return true;
        const stage = try self.slot_stage(slot);
        stage.write_block(.{
            .piece_index = piece.index,
            .begin_bytes = begin_bytes,
            .length_bytes = length,
        }, output, self.finish_ms) catch return false;
        return true;
    }

    fn sequential(self: *const Shared) bool {
        const live = self.config.live orelse return self.config.sequential;
        return live.pieces.sequential_download();
    }

    fn deadline_entries(self: *const Shared) []const block_picker.Deadline {
        if (self.config.live == null) return self.config.piece_deadlines;
        return self.live_sync.deadline_entries();
    }

    fn sync_live(self: *Shared, force_publish: bool) !void {
        const live = self.config.live orelse return;
        const count = self.torrent.piece_count;
        const was_explicit = self.live_sync.explicit;
        const changed = try self.live_sync.load(
            self.io,
            &live.pieces,
            count,
            &self.workspace.live_priorities,
        );
        if (changed and (was_explicit or self.live_sync.explicit)) self.retarget_live();
        if (self.live_sync.explicit) self.reap_unwanted();
        if (!self.live_sync.publish_due(@intCast(clock_ms(self.io)), force_publish)) return;
        const queue = piece_controls.collect_queue(
            &self.workspace.picker,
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

    fn retarget_live(self: *Shared) void {
        const count = self.torrent.piece_count;
        if (self.live_sync.explicit) {
            const effective = self.workspace.live_priorities[0..count];
            piece_controls.merge_priorities(self.base_priorities, effective);
            self.priorities = effective;
        } else self.priorities = self.base_priorities;
        self.remaining = self.count_remaining();
    }

    fn reap_unwanted(self: *Shared) void {
        for (0..self.slots_active) |slot| {
            const index = self.workspace.picker.slot_piece(slot) orelse continue;
            if (self.piece_wanted(index) or has(self.verified, index)) continue;
            if (self.verifying[slot] == index or !self.workspace.picker.idle(index)) continue;
            self.workspace.picker.drop(index);
            self.slot_pieces[slot] = null;
        }
    }

    pub fn publish_live(self: *Shared) void {
        self.lock_uncancelable();
        defer self.unlock();
        self.sync_live(true) catch |err| self.record(err);
    }

    fn configure_slots(self: *Shared) void {
        const piece_length = self.torrent.piece_length_bytes;
        self.staged = piece_length > tcp.piece_bytes_max;
        if (self.staged) {
            self.slots_active = staged_slots_max;
            return;
        }
        const fitting = self.pieces().len / @max(piece_length, 1);
        const target = @min(fitting, self.piece_slots_target, piece_slots_max);
        self.slots_active = @intCast(@max(target, 1));
    }

    fn pieces(self: *Shared) []u8 {
        const external = self.piece_memory;
        return if (external.len > self.workspace.arena.len) external else &self.workspace.arena;
    }

    fn count_remaining(self: *const Shared) u32 {
        var count: u32 = 0;
        for (0..self.torrent.piece_count) |index| {
            if (!self.piece_wanted(@intCast(index))) continue;
            count += @intFromBool(!has(self.verified, @intCast(index)));
        }
        return count;
    }

    fn piece_wanted(self: *const Shared, index: u32) bool {
        if (self.priorities[index] != 0) return true;
        const masks = [_]?[]const u8{ self.config.required, self.config.urgent };
        for (masks) |optional| {
            const mask = optional orelse continue;
            if (has(mask, index)) return true;
        }
        return false;
    }

    pub fn open_stages(self: *Shared) !void {
        if (!self.staged) return;
        errdefer self.close_stages();
        for (&self.stages, &self.workspace.stages) |*stage, *workspace| {
            stage.* = try piece_stage.Stage.open(self.io, workspace);
        }
    }

    pub fn close_stages(self: *Shared) void {
        for (&self.stages) |*stage| {
            if (stage.*) |*active| active.close();
            stage.* = null;
        }
    }

    pub fn lock(self: *Shared) !void {
        try self.mutex.lock(self.io);
    }

    pub fn lock_uncancelable(self: *Shared) void {
        self.mutex.lockUncancelable(self.io);
    }

    pub fn unlock(self: *Shared) void {
        self.mutex.unlock(self.io);
    }

    pub fn fail(self: *Shared, failure: anyerror) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.failure == null) self.failure = failure;
    }

    fn local_failure(self: *Shared, failure: anyerror) anyerror {
        if (failure != error.Canceled) self.fail(failure);
        return failure;
    }

    pub fn complete(self: *Shared) !bool {
        try self.lock();
        defer self.unlock();
        if (self.failure) |failure| return failure;
        return self.remaining == 0;
    }

    pub fn connect_worker(self: *Shared, worker: u8, candidate: ?u8) !void {
        if (worker >= peers_capacity) return error.InvalidPeerIndex;
        try self.lock();
        defer self.unlock();
        self.assigned[worker] = candidate;
        if (self.connecting_since_ms[worker] == null) self.evict[worker].store(false, .release);
        self.core.clear_cancel_hint(worker);
        self.unchoke_bypass[worker] = false;
    }

    pub fn mark_connecting(self: *Shared, worker: u8) void {
        std.debug.assert(worker < peers_capacity);
        self.lock_uncancelable();
        defer self.unlock();
        self.connecting_since_ms[worker] = @intCast(clock_ms(self.io));
        self.evict[worker].store(false, .release);
    }

    pub fn clear_connecting(self: *Shared, worker: u8) void {
        std.debug.assert(worker < peers_capacity);
        self.lock_uncancelable();
        defer self.unlock();
        self.connecting_since_ms[worker] = null;
    }

    pub fn request_room(self: *Shared) bool {
        self.lock_uncancelable();
        defer self.unlock();
        const limit = self.config.peers_max;
        if (limit < 2) return false;
        var connecting: [peers_capacity]?i64 = @splat(null);
        for (1..limit) |worker| {
            if (self.evict[worker].load(.acquire)) continue;
            connecting[worker - 1] = self.connecting_since_ms[worker];
        }
        const victim = incoming_peers.replacement(.{
            .connecting_since_ms = connecting[0 .. limit - 1],
            .peers_max = limit,
        }) orelse return false;
        self.evict[victim + 1].store(true, .release);
        self.inbound_evictions +|= 1;
        return true;
    }

    pub fn learn_external_locked(self: *Shared, address: Io.net.IpAddress) void {
        if (self.external_learned) return;
        self.external_learned = true;
        self.candidates.prioritize(address);
    }

    pub fn consider_eviction_locked(self: *Shared, utp_only: bool) void {
        const local = self.candidates.priority_local orelse return;
        const limit = self.config.peers_max;
        for (self.addresses[0..limit], 0..) |entry, worker| {
            if (entry == null or self.evict[worker].load(.acquire)) return;
        }
        const candidate = self.candidates.peek() orelse return;
        const entry = self.candidates.records[candidate.index];
        if (utp_only and entry.source != null and entry.flags & 0x04 == 0) return;
        const worker = candidates_module.eviction_target(
            local,
            self.addresses[0..limit],
            candidate.address,
        ) orelse return;
        self.evict[worker].store(true, .release);
        self.priority_evictions +|= 1;
    }

    pub fn release_worker(self: *Shared, worker: u8) void {
        self.lock_uncancelable();
        defer self.unlock();
        self.workspace.picker.abort_peer(worker) catch |err| self.record(err);
        self.workspace.availability.remove(worker) catch |err| self.record(err);
        for (&self.workspace.queries) |*slot| {
            const query = if (slot.*) |*value| value else continue;
            if (query.sent_by == worker) query.sent_by = null;
            query.tried &= ~worker_bit(worker);
        }
        if (self.choker.connected(worker)) {
            self.choker.disconnect(worker, .{
                .now_ms = @max(self.choker.clock_ms, clock_ms(self.io)),
                .seeding = false,
            }) catch |err| self.record(err);
        }
        self.assigned[worker] = null;
        self.unchoke_bypass[worker] = false;
        self.remote_seed[worker] = false;
        self.remote_ids[worker] = null;
        self.addresses[worker] = null;
        self.incoming_worker[worker] = false;
        self.core.clear_cancel_hint(worker);
    }

    pub fn identified_at(
        self: *Shared,
        worker: u8,
        remote_id: [20]u8,
        direction: Direction,
        address: Io.net.IpAddress,
    ) !bool {
        if (!try self.identified(worker, remote_id, direction)) return false;
        try self.lock();
        defer self.unlock();
        if (!self.config.allow_multiple_connections_per_ip and self.ip_connected(worker, address)) {
            self.remote_ids[worker] = null;
            self.duplicates_closed +|= 1;
            return false;
        }
        self.addresses[worker] = address;
        return true;
    }

    pub fn ip_busy(self: *const Shared, worker: u8, address: Io.net.IpAddress) bool {
        if (self.config.allow_multiple_connections_per_ip) return false;
        return self.ip_connected(worker, address);
    }

    fn ip_connected(self: *const Shared, worker: u8, address: Io.net.IpAddress) bool {
        if (candidates_module.loopback(address)) return false;
        for (self.addresses, 0..) |entry, other| {
            if (other == worker) continue;
            const connected = entry orelse continue;
            if (self.evict[other].load(.acquire)) continue;
            if (candidates_module.same_ip(connected, address)) return true;
        }
        return false;
    }

    pub fn identified(
        self: *Shared,
        worker: u8,
        remote_id: [20]u8,
        direction: Direction,
    ) !bool {
        if (worker >= peers_capacity) return error.InvalidPeerIndex;
        try self.lock();
        defer self.unlock();
        self.connecting_since_ms[worker] = null;
        if (self.evict[worker].load(.acquire)) return false;
        self.incoming_worker[worker] = direction == .incoming;
        for (self.remote_ids, 0..) |entry, other| {
            const known = entry orelse continue;
            if (other == worker or !std.mem.eql(u8, &known, &remote_id)) continue;
            const keep = incoming_peers.keep_candidate(.{
                .local_id = self.config.local_peer_id,
                .remote_id = remote_id,
                .candidate = direction,
                .existing = if (self.incoming_worker[other]) .incoming else .outgoing,
            });
            self.duplicates_closed +|= 1;
            if (!keep) return false;
            self.evict[other].store(true, .release);
            self.remote_ids[other] = null;
        }
        self.remote_ids[worker] = remote_id;
        return true;
    }

    pub fn upload_mode(self: *const Shared) bool {
        const flag = self.config.upload_mode orelse return false;
        return flag.load(.acquire);
    }

    pub fn dont_have(self: *Shared, worker: u8, index: u32) !void {
        try self.lock();
        defer self.unlock();
        if (index >= self.torrent.piece_count) return error.InvalidPieceIndex;
        try self.workspace.availability.dont_have(worker, index);
    }

    fn record(self: *Shared, failure: anyerror) void {
        if (self.failure == null) self.failure = failure;
    }

    pub fn evicted(self: *const Shared, worker: u8) bool {
        return self.evict[worker].load(.acquire);
    }

    pub fn set_bypass(self: *Shared, worker: u8, bypass: bool) void {
        self.lock_uncancelable();
        defer self.unlock();
        self.unchoke_bypass[worker] = bypass;
    }

    pub fn observe(
        self: *Shared,
        worker: u8,
        message: wire.Message,
        available: []const u8,
    ) !void {
        switch (message) {
            .bitfield, .have, .have_all, .have_none => {},
            else => return,
        }
        try self.lock();
        defer self.unlock();
        const counts = &self.workspace.availability;
        switch (message) {
            .bitfield => |bits| try counts.bitfield(worker, bits),
            .have => |index| try counts.have(worker, index),
            .have_all, .have_none => try counts.bitfield(worker, available),
            else => {},
        }
    }

    pub fn pick(
        self: *Shared,
        worker: u8,
        offered: []const u8,
        output: []block_picker.Block,
    ) ![]block_picker.Block {
        try self.lock();
        defer self.unlock();
        if (self.failure) |failure| return failure;
        if (self.upload_mode()) return output[0..0];
        try self.sync_live(false);
        const length = bitmap_length(self.torrent.piece_count);
        if (offered.len < length) return error.BufferTooSmall;
        const available = try self.share_filter(offered[0..length]);
        const deadlines = self.compose_deadlines(available);
        const picked = try self.workspace.picker.pick(.{
            .peer = worker,
            .available = available,
            .have = self.verified[0..length],
            .counts = self.workspace.availability.rarity(),
            .priorities = self.priorities,
            .deadlines = deadlines,
            .sequential = self.sequential(),
            .pieces_max = self.config.peer_pieces_max,
            .output = output,
        });
        self.sync_slots() catch |err| {
            for (picked) |block| self.workspace.picker.abort(worker, block) catch {};
            self.record(err);
            return err;
        };
        return picked;
    }

    pub fn share_filter(self: *Shared, offered: []const u8) ![]const u8 {
        const mode = self.config.share_mode orelse return offered;
        const length = bitmap_length(self.torrent.piece_count);
        if (offered.len < length) return error.BufferTooSmall;
        const mask = self.workspace.share_mask[0..length];
        if (self.share_masked(offered, mask)) return mask;
        try self.admit_share_piece(mode);
        _ = self.share_masked(offered, mask);
        return mask;
    }

    fn share_masked(self: *Shared, offered: []const u8, mask: []u8) bool {
        var any = false;
        const allowed = self.workspace.share_allowed[0..mask.len];
        for (mask, offered[0..mask.len], allowed, self.verified[0..mask.len]) |*out, a, b, v| {
            out.* = a & b & ~v;
            any = any or out.* != 0;
        }
        return any;
    }

    fn admit_share_piece(self: *Shared, mode: ShareMode) !void {
        const count = self.torrent.piece_count;
        const length = bitmap_length(count);
        const have = self.workspace.share_have[0..length];
        @memcpy(have, self.verified[0..length]);
        for (0..count) |index| {
            if (self.priorities[index] == 0) mark(have, @intCast(index));
        }
        var peers: u32 = 0;
        var seeds: u32 = 0;
        var downloaders: u32 = 0;
        for (0..peers_capacity) |worker| {
            if (!self.choker.connected(worker)) continue;
            peers += 1;
            seeds += @intFromBool(self.remote_seed[worker]);
            downloaders += @intFromBool(self.choker.is_interested(worker));
        }
        self.share_random +%= 0x9e3779b97f4a7c15;
        const decision = try share_mode.decide(.{
            .piece_count = count,
            .piece_length_bytes = self.torrent.piece_length_bytes,
            .have = have,
            .allowed = self.workspace.share_allowed[0..length],
            .counts = self.workspace.availability.rarity()[0..count],
            .peers = peers,
            .seeds = seeds,
            .downloaders = downloaders,
            .uploaded_bytes = self.uploaded_bytes,
            .ratio_target = mode.ratio_target,
            .random = self.share_random,
        });
        const index = decision.piece orelse return;
        mark(self.workspace.share_allowed[0..length], index);
    }

    fn compose_deadlines(self: *Shared, offered: []const u8) []block_picker.Deadline {
        const output = &self.workspace.deadlines;
        var count: usize = 0;
        const masks = [_]?[]const u8{ self.config.required, self.config.urgent };
        const ranks = [_]u64{ rank_required_ms, rank_urgent_ms };
        for (masks, ranks) |optional, rank| {
            const mask = optional orelse continue;
            var cursor: u32 = 0;
            while (count < output.len) {
                const index = next_piece_in(mask, self.torrent.piece_count, cursor) orelse break;
                cursor = index + 1;
                if (!self.urgent_candidate(offered, index)) continue;
                output[count] = .{ .piece_index = index, .deadline_ms = rank };
                count += 1;
            }
        }
        count = self.compose_window(offered, output, count);
        for (self.deadline_entries()) |entry| {
            if (count == output.len) break;
            if (!self.urgent_candidate(offered, entry.piece_index)) continue;
            output[count] = .{
                .piece_index = entry.piece_index,
                .deadline_ms = entry.deadline_ms +| rank_user_ms,
            };
            count += 1;
        }
        return output[0..count];
    }

    fn compose_window(
        self: *Shared,
        offered: []const u8,
        output: []block_picker.Deadline,
        start: usize,
    ) usize {
        const live = self.config.live orelse return start;
        const window = live.window.load(.acquire);
        const first: u32 = @intCast(@min(window >> 32, self.torrent.piece_count));
        const end: u32 = @min(@as(u32, @truncate(window)), self.torrent.piece_count);
        var count = start;
        var index = first;
        while (index < end and count < output.len) : (index += 1) {
            if (!self.urgent_candidate(offered, index)) continue;
            output[count] = .{ .piece_index = index, .deadline_ms = rank_window_ms };
            count += 1;
        }
        return count;
    }

    fn urgent_candidate(self: *const Shared, offered: []const u8, index: u32) bool {
        if (index >= self.torrent.piece_count) return false;
        return has(offered, index) and !has(self.verified, index);
    }

    fn sync_slots(self: *Shared) !void {
        for (0..self.slots_active) |slot| {
            const piece = self.workspace.picker.slot_piece(slot);
            if (std.meta.eql(piece, self.slot_pieces[slot])) continue;
            self.slot_pieces[slot] = piece;
            const index = piece orelse continue;
            self.open_slot(@intCast(slot), index) catch |err| {
                self.workspace.picker.drop(index);
                self.slot_pieces[slot] = null;
                return err;
            };
        }
    }

    fn open_slot(self: *Shared, slot: u8, index: u32) !void {
        self.reset_attribution(slot);
        const cached = &self.workspace.slot_info[slot];
        cached.* = null;
        cached.* = try layout_module.info_native(self.torrent, index);
        if (!self.staged) return;
        const stage = try self.slot_stage(slot);
        try stage.begin(try v2_piece.expected_validated(self.torrent, index));
    }

    fn piece_info(self: *const Shared, slot: usize, index: u32) !layout_module.Piece {
        if (self.workspace.slot_info[slot]) |info| if (info.index == index) return info;
        return layout_module.info_native(self.torrent, index);
    }

    fn reset_attribution(self: *Shared, slot: u8) void {
        self.core.reset_slot(&self.workspace.contributors[slot], slot);
        self.workspace.trust.clear_slot(slot);
    }

    fn slot_stage(self: *Shared, slot: u8) !*piece_stage.Stage {
        if (slot >= staged_slots_max) return error.StageClosed;
        if (self.stages[slot]) |*stage| return stage;
        return error.StageClosed;
    }

    fn slot_bytes(self: *Shared, slot: u8, length_bytes: u32) []u8 {
        const offset = @as(usize, slot) * self.torrent.piece_length_bytes;
        return self.pieces()[offset..][0..length_bytes];
    }

    pub fn abort(self: *Shared, worker: u8, blocks: []const block_picker.Block) void {
        self.lock_uncancelable();
        defer self.unlock();
        for (blocks) |block| self.workspace.picker.abort(worker, block) catch {};
    }

    pub fn abort_request(self: *Shared, worker: u8, request: wire.Request) void {
        self.abort(worker, &.{block_of(request)});
    }

    pub fn abort_peer(self: *Shared, worker: u8) void {
        self.lock_uncancelable();
        defer self.unlock();
        self.workspace.picker.abort_peer(worker) catch |err| self.record(err);
    }

    pub fn accept(self: *Shared, worker: u8, block: wire.Piece) !Received {
        const writing = try self.begin_block(worker, block) orelse return .ignored;
        self.write_block(writing, block) catch |err| {
            self.lock_uncancelable();
            defer self.unlock();
            self.workspace.picker.write_failed(writing.block) catch {};
            return err;
        };
        if (!try self.finish_block(writing)) return .stored;
        defer self.end_verifying(writing);
        return self.finish_piece(worker, writing);
    }

    fn end_verifying(self: *Shared, writing: Writing) void {
        self.lock_uncancelable();
        defer self.unlock();
        if (self.verifying[writing.slot] == writing.piece.index)
            self.verifying[writing.slot] = null;
    }

    fn begin_block(self: *Shared, worker: u8, block: wire.Piece) !?Writing {
        try self.lock();
        defer self.unlock();
        if (self.failure) |failure| return failure;
        if (block.piece_index >= self.torrent.piece_count) return error.InvalidBlock;
        const slot = self.workspace.picker.slot_index(block.piece_index) orelse return null;
        if (block.begin_bytes % wire.block_bytes_max != 0) return error.InvalidBlock;
        const piece = try self.piece_info(slot, block.piece_index);
        if (block.begin_bytes >= piece.length_bytes) return error.InvalidBlock;
        const expected = @min(wire.block_bytes_max, piece.length_bytes - block.begin_bytes);
        if (block.block.len != expected) return error.InvalidBlock;
        const target: block_picker.Block = .{
            .piece_index = block.piece_index,
            .block_index = block.begin_bytes / wire.block_bytes_max,
        };
        const received = self.workspace.picker.mark_writing(worker, target) catch |err| {
            if (err == error.UnrequestedBlock or err == error.InvalidBlockIndex) return null;
            return err;
        };
        if (received.duplicate) return null;
        self.core.hint_cancels(received.cancel_peers);
        const key = self.contributor_key(worker);
        self.record_contributor(@intCast(slot), target.block_index, key);
        return .{ .slot = @intCast(slot), .block = target, .piece = piece };
    }

    fn contributor_key(self: *const Shared, worker: u8) ?candidates_module.PeerKey {
        return swarm_core.contributor_key(self.candidates, self.assigned[worker]);
    }

    fn record_contributor(
        self: *Shared,
        slot: u8,
        block_index: u32,
        key: ?candidates_module.PeerKey,
    ) void {
        self.core.record_contributor(&self.workspace.contributors[slot], slot, block_index, key);
        if (key) |value| self.workspace.trust.contribute(slot, value);
    }

    fn write_block(self: *Shared, writing: Writing, block: wire.Piece) !void {
        if (self.staged) {
            const stage = try self.slot_stage(writing.slot);
            try self.stage_mutex[writing.slot].lock(self.io);
            defer self.stage_mutex[writing.slot].unlock(self.io);
            return stage.write_block(.{
                .piece_index = block.piece_index,
                .begin_bytes = block.begin_bytes,
                .length_bytes = @intCast(block.block.len),
            }, block.block, self.finish_ms);
        }
        const piece = self.slot_bytes(writing.slot, writing.piece.length_bytes);
        @memcpy(piece[block.begin_bytes..][0..block.block.len], block.block);
    }

    fn finish_block(self: *Shared, writing: Writing) !bool {
        try self.lock();
        defer self.unlock();
        const complete_piece = try self.workspace.picker.mark_finished(writing.block);
        if (complete_piece) self.verifying[writing.slot] = writing.piece.index;
        return complete_piece;
    }

    fn finish_piece(self: *Shared, worker: u8, writing: Writing) !Received {
        const piece = writing.piece;
        if (self.staged) {
            const stage = try self.slot_stage(writing.slot);
            stage.verify(self.finish_ms) catch |err| {
                if (err == error.HybridInconsistent) return self.local_failure(err);
                if (err != error.MerkleRootMismatch and err != error.HashMismatch) return err;
                return self.piece_failed(worker, writing.slot, piece, null);
            };
            if (!stage.ready()) return error.StageNotVerified;
            self.reward_staged(writing.slot);
            return self.commit(writing.slot, piece, null) catch |err|
                return self.local_failure(err);
        }
        const bytes = self.slot_bytes(writing.slot, piece.length_bytes);
        layout_module.verify(self.torrent, piece, bytes) catch |err| {
            if (err == error.HybridInconsistent) return self.local_failure(err);
            if (err != error.HashMismatch) return err;
            return self.piece_failed(worker, writing.slot, piece, bytes);
        };
        return self.commit(writing.slot, piece, bytes) catch |err| return self.local_failure(err);
    }

    fn commit(
        self: *Shared,
        slot: u8,
        piece: layout_module.Piece,
        bytes: ?[]const u8,
    ) !Received {
        try self.commit_mutex.lock(self.io);
        defer self.commit_mutex.unlock(self.io);
        if (!try self.commit_required(slot, piece.index)) return .stored;
        if (bytes) |data| {
            try self.storage.write(self.io, data, piece.storage_offset_bytes);
        } else {
            const stage = try self.slot_stage(slot);
            try stage.commit(self.storage, piece.storage_offset_bytes, self.finish_ms);
        }
        try self.publish_commit(slot, piece);
        return .verified;
    }

    fn commit_required(self: *Shared, slot: u8, index: u32) !bool {
        try self.lock();
        defer self.unlock();
        if (self.failure) |failure| return failure;
        try self.io.checkCancel();
        const refused = swarm_core.commit_refused(.{
            .verified = has(self.verified, index),
            .wanted = self.piece_wanted(index),
        });
        if (!refused) return self.workspace.picker.slot_piece(slot) == index;
        if (self.core.discard_piece(&self.workspace.picker, slot, index))
            self.slot_pieces[slot] = null;
        return false;
    }

    fn publish_commit(self: *Shared, slot: u8, piece: layout_module.Piece) !void {
        try self.lock();
        defer self.unlock();
        if (self.failure) |failure| return failure;
        mark(self.verified, piece.index);
        _ = self.verified_generation.fetchAdd(1, .acq_rel);
        if (self.piece_wanted(piece.index) and self.remaining != 0) self.remaining -= 1;
        if (self.workspace.picker.slot_piece(slot) == piece.index) {
            try self.workspace.picker.piece_passed(piece.index);
            self.slot_pieces[slot] = null;
        }
        if (self.config.live) |live| try live.mark_downloaded(self.io, piece.index);
        if (self.config.policy_context) |context| {
            try context.count_piece(piece.index);
        } else if (self.config.progress) |progress| progress.written(piece.length_bytes);
    }

    fn piece_failed(
        self: *Shared,
        worker: u8,
        slot: u8,
        piece: layout_module.Piece,
        bytes: ?[]const u8,
    ) !Received {
        var bans: Bans = .{};
        var banned_self = false;
        {
            try self.lock();
            defer self.unlock();
            try self.workspace.picker.piece_failed(piece.index);
            if (self.core.slot_mixed[slot]) {
                if (bytes) |data| try self.open_query(slot, piece, data) else {
                    self.strike_staged(slot, &bans);
                }
            } else if (self.core.slot_sole[slot]) |key| self.add_key(&bans, key);
            self.reset_attribution(slot);
            if (self.staged) {
                const stage = try self.slot_stage(slot);
                try stage.begin(try v2_piece.expected_validated(self.torrent, piece.index));
            }
            banned_self = try self.apply_bans(worker, &bans);
        }
        try self.filter_bans(&bans);
        return if (banned_self) .banned_self else .failed;
    }

    fn open_query(
        self: *Shared,
        slot: u8,
        piece: layout_module.Piece,
        bytes: []const u8,
    ) !void {
        const request = try leaf_request(self.torrent, piece) orelse return;
        const time_ms: i64 = @intCast(clock_ms(self.io));
        self.expire_queries(time_ms);
        const target = free_query(&self.workspace.queries) orelse return;
        const block_count = (piece.length_bytes + wire.block_bytes_max - 1) / wire.block_bytes_max;
        if (block_count > leaves_max) return;
        target.* = .{
            .piece_index = piece.index,
            .request = request,
            .expected = try layout_module.expected_piece_root_native(self.torrent, piece),
            .block_count = block_count,
            .leaves = undefined,
            .contributors = self.workspace.contributors[slot],
            .opened_ms = time_ms,
        };
        const query = &target.*.?;
        for (0..block_count) |index| {
            const begin = index * wire.block_bytes_max;
            const end = @min(begin + wire.block_bytes_max, bytes.len);
            Sha256.hash(bytes[begin..end], &query.leaves[index], .{});
        }
    }

    fn strike_staged(self: *Shared, slot: u8, bans: *Bans) void {
        var indexes: [swarm_core.staged_bans_max]u8 = undefined;
        const struck = self.workspace.trust.strike(self.candidates, slot, &indexes);
        for (struck) |index| add_ban(bans, index);
    }

    fn reward_staged(self: *Shared, slot: u8) void {
        self.lock_uncancelable();
        defer self.unlock();
        self.workspace.trust.reward(slot);
    }

    fn add_key(self: *const Shared, bans: *Bans, key: candidates_module.PeerKey) void {
        const index = self.candidates.key_index(key) orelse return;
        add_ban(bans, index);
    }

    fn apply_bans(self: *Shared, worker: u8, bans: *const Bans) !bool {
        var banned_self = false;
        for (bans.keys[0..bans.len]) |key| {
            if (key >= self.candidates.len) continue;
            _ = try self.candidates.ban(key);
            self.banned_peers += 1;
            for (self.assigned, 0..) |assigned, index| {
                if (assigned != key) continue;
                if (index == worker) {
                    banned_self = true;
                } else self.evict[index].store(true, .release);
            }
        }
        return banned_self;
    }

    fn filter_bans(self: *Shared, bans: *const Bans) !void {
        for (bans.keys[0..bans.len]) |key| {
            if (key >= self.candidates.len) continue;
            const address = self.candidates.records[key].address;
            self.config.hooks.banned(self.io, address);
            const filter = self.config.peer_filter orelse continue;
            _ = filter.ban_peer(self.io, address) catch |err| {
                if (err == error.Canceled) return err;
            };
        }
    }

    pub fn publish_rarity(self: *Shared) !void {
        if (self.config.hooks.peer_stats == null) return;
        const time_ms: i64 = @intCast(clock_ms(self.io));
        try self.lock();
        defer self.unlock();
        if (time_ms - self.rarity_published_ms < peer_hooks.update_interval_ms) return;
        self.rarity_published_ms = time_ms;
        self.config.hooks.publish_rarity(
            self.io,
            self.workspace.availability.rarity(),
            self.verified,
        );
    }

    pub fn queries_outstanding(self: *Shared, worker: u8) !bool {
        try self.lock();
        defer self.unlock();
        for (self.workspace.queries) |slot| {
            const query = slot orelse continue;
            if (query.sent_by == worker) return true;
        }
        return false;
    }

    pub fn take_query(self: *Shared, worker: u8) !?hash_wire.Request {
        try self.lock();
        defer self.unlock();
        if (worker >= peers_capacity) return error.InvalidPeerIndex;
        self.expire_queries(@intCast(clock_ms(self.io)));
        const bit = worker_bit(worker);
        for (&self.workspace.queries) |*slot| {
            const query = if (slot.*) |*value| value else continue;
            if (query.sent_by != null or query.tried & bit != 0) continue;
            query.sent_by = worker;
            query.tried |= bit;
            return query.request;
        }
        return null;
    }

    pub fn reject_query(self: *Shared, worker: u8, request: hash_wire.Request) !bool {
        try self.lock();
        defer self.unlock();
        const query = self.sent_query(worker, request) orelse return false;
        query.sent_by = null;
        return true;
    }

    fn sent_query(self: *Shared, worker: u8, request: hash_wire.Request) ?*Query {
        for (&self.workspace.queries) |*slot| {
            const query = if (slot.*) |*value| value else continue;
            if (query.sent_by != worker) continue;
            if (!std.meta.eql(query.request, request)) continue;
            return query;
        }
        return null;
    }

    pub fn resolve_query(self: *Shared, worker: u8, response: hash_wire.Hashes) !Resolved {
        var bans: Bans = .{};
        var banned_self = false;
        {
            try self.lock();
            defer self.unlock();
            const query = self.sent_query(worker, response.request) orelse
                return .{ .matched = false, .banned_self = false };
            const length: usize = query.request.length;
            if (response.hashes.len != length * 32) return error.InvalidHashCount;
            const root = try subtree_root(response.hashes);
            if (!std.mem.eql(u8, &root, &query.expected)) {
                query.sent_by = null;
                return error.MerkleRootMismatch;
            }
            for (0..query.block_count) |index| {
                const trusted = response.hashes[index * 32 ..][0..32];
                if (std.mem.eql(u8, trusted, &query.leaves[index])) continue;
                if (query.contributors[index]) |key| self.add_key(&bans, key);
            }
            self.clear_query(query);
            banned_self = try self.apply_bans(worker, &bans);
        }
        try self.filter_bans(&bans);
        return .{ .matched = true, .banned_self = banned_self };
    }

    fn expire_queries(self: *Shared, time_ms: i64) void {
        for (&self.workspace.queries) |*slot| {
            const query = slot.* orelse continue;
            if (query_expired(query, time_ms)) slot.* = null;
        }
    }

    fn clear_query(self: *Shared, query: *Query) void {
        for (&self.workspace.queries) |*slot| {
            const active = if (slot.*) |*value| value else continue;
            if (active == query) slot.* = null;
        }
    }

    pub fn obsolete_requests(
        self: *Shared,
        pending: []const ?state.Pending,
        output: []wire.Request,
    ) ![]const wire.Request {
        try self.lock();
        defer self.unlock();
        return swarm_core.obsolete_requests(&self.workspace.picker, pending, output);
    }

    pub fn next_advertisement(self: *Shared, advertised: []const u8) !?Advertisement {
        try self.lock();
        defer self.unlock();
        const count = bitmap_length(self.torrent.piece_count);
        if (advertised.len < count) return error.BufferTooSmall;
        for (self.verified[0..count], advertised[0..count], 0..) |bits, sent, index| {
            const lost = sent & ~bits;
            if (lost != 0) return .{ .lost = @intCast(index * 8 + @clz(lost)) };
            const missing = bits & ~sent;
            if (missing != 0) return .{ .have = @intCast(index * 8 + @clz(missing)) };
        }
        return null;
    }

    pub fn offers_needed(self: *Shared, offered: []const u8) !bool {
        try self.lock();
        defer self.unlock();
        const length = bitmap_length(self.torrent.piece_count);
        if (offered.len < length) return error.BufferTooSmall;
        for (offered[0..length], self.verified[0..length], 0..) |bits, verified, byte| {
            var missing = bits & ~verified;
            while (missing != 0) {
                const bit: u3 = @intCast(@clz(missing));
                const index: u32 = @intCast(byte * 8 + bit);
                if (index < self.torrent.piece_count and self.piece_wanted(index)) return true;
                missing &= ~(@as(u8, 0x80) >> bit);
            }
        }
        return false;
    }

    pub fn copy_verified(self: *Shared, output: []u8) ![]const u8 {
        try self.lock();
        defer self.unlock();
        const count = bitmap_length(self.torrent.piece_count);
        if (output.len < count) return error.BufferTooSmall;
        @memcpy(output[0..count], self.verified[0..count]);
        return output[0..count];
    }

    pub fn upload_checked(self: *Shared, index: u32) !bool {
        try self.lock();
        defer self.unlock();
        if (index >= self.torrent.piece_count) return false;
        return has(&self.workspace.upload_checked, index) and has(self.verified, index);
    }

    pub fn mark_upload_checked(self: *Shared, index: u32) !void {
        try self.lock();
        defer self.unlock();
        if (index >= self.torrent.piece_count) return error.InvalidPieceIndex;
        mark(&self.workspace.upload_checked, index);
    }

    pub fn piece_verified(self: *Shared, index: u32) !bool {
        try self.lock();
        defer self.unlock();
        if (index >= self.torrent.piece_count) return false;
        return has(self.verified, index);
    }

    pub fn peers_allowed(self: *const Shared) u8 {
        const live = self.config.live orelse return self.config.peers_max;
        return live.limits.connections_allowed(self.config.peers_max);
    }

    fn apply_live_choking(self: *Shared) !void {
        if (self.config.live) |live| self.choker.set_uploads_cap(live.limits.uploads_cap());
        const subscription = if (self.config.settings_live) |*live| live else return;
        const values = subscription.poll(self.io) orelse return;
        if (subscription.fields.choking) try self.choker.reconfigure(values.choking);
    }

    pub fn choke_decision(self: *Shared, worker: u8, input: ChokeInput) !bool {
        try self.lock();
        defer self.unlock();
        self.remote_seed[worker] = input.remote_seed;
        self.uploaded_bytes +|= input.uploaded_bytes;
        try self.apply_live_choking();
        if (self.unchoke_bypass[worker]) return input.interested;
        const round: choker_module.Round = .{ .now_ms = clock_ms(self.io), .seeding = false };
        const choker = &self.choker;
        if (!choker.connected(worker)) try choker.connect(worker, round.now_ms);
        try choker.record_upload(worker, input.uploaded_bytes);
        try choker.record_download(worker, input.downloaded_bytes);
        try choker.set_interested(worker, input.interested, round);
        _ = try choker.tick(round);
        return choker.unchoked(worker);
    }
};

pub fn validate_deadlines(deadlines: []const block_picker.Deadline, piece_count: u32) !void {
    if (deadlines.len > block_picker.deadlines_max) return error.TooManyDeadlines;
    for (deadlines) |entry| {
        if (entry.piece_index >= piece_count) return error.InvalidPieceIndex;
    }
}

fn fill_block_counts(torrent: torrent_module.Torrent, output: []u16) !void {
    if (torrent.piece_count > output.len) return error.TooManyPieces;
    @memset(output[0..torrent.piece_count], 0);
    const piece_length = torrent.piece_length_bytes;
    if (piece_length == 0) return error.InvalidPieceLength;
    for (torrent.files) |file| {
        if (file.length_bytes == 0) continue;
        for (0..file.piece_count) |local| {
            const index = std.math.add(u64, file.piece_start, local) catch
                return error.InvalidMetadata;
            if (index >= torrent.piece_count) return error.InvalidMetadata;
            const offset = std.math.mul(u64, local, piece_length) catch return error.Overflow;
            if (offset >= file.length_bytes) return error.InvalidMetadata;
            const length = @min(piece_length, file.length_bytes - offset);
            const blocks = (length + wire.block_bytes_max - 1) / wire.block_bytes_max;
            output[@intCast(index)] = std.math.cast(u16, blocks) orelse return error.PieceTooLarge;
        }
    }
}

fn leaf_request(torrent: torrent_module.Torrent, piece: layout_module.Piece) !?hash_wire.Request {
    const file = torrent.files[piece.file_index];
    const span = file.pieces_root orelse return error.InvalidPiecesRoot;
    if (span.start > span.end or span.end > torrent.source.len or span.end - span.start != 32)
        return error.InvalidPiecesRoot;
    const root = torrent.source[span.start..span.end][0..32].*;
    const piece_length = torrent.piece_length_bytes;
    if (file.length_bytes > piece_length) {
        const leaves = piece_length / wire.block_bytes_max;
        if (leaves < 2 or leaves > hash_wire.hashes_max) return null;
        const index = std.math.mul(u64, piece.file_piece_index, leaves) catch return null;
        return .{
            .root = root,
            .base_layer = 0,
            .index = std.math.cast(u32, index) orelse return null,
            .length = @intCast(leaves),
            .proof_layers = 0,
        };
    }
    const blocks = (file.length_bytes + wire.block_bytes_max - 1) / wire.block_bytes_max;
    if (blocks < 2) return null;
    const width = std.math.ceilPowerOfTwo(u64, blocks) catch return null;
    if (width > hash_wire.hashes_max) return null;
    return .{
        .root = root,
        .base_layer = 0,
        .index = 0,
        .length = @intCast(width),
        .proof_layers = 0,
    };
}

fn query_expired(query: Query, time_ms: i64) bool {
    const age_ms = time_ms -| query.opened_ms;
    const limit_ms: i64 = if (query.sent_by == null) query_ms_max else 2 * query_ms_max;
    return age_ms >= limit_ms;
}

fn worker_bit(worker: u8) block_picker.PeerMask {
    return @as(block_picker.PeerMask, 1) << worker;
}

fn free_query(queries: *[queries_max]?Query) ?*?Query {
    for (queries) |*slot| if (slot.* == null) return slot;
    return null;
}

fn add_ban(bans: *Bans, key: u8) void {
    for (bans.keys[0..bans.len]) |existing| if (existing == key) return;
    if (bans.len == bans.keys.len) return;
    bans.keys[bans.len] = key;
    bans.len += 1;
}

pub fn subtree_root(hashes: []const u8) !merkle.Hash {
    const count = hashes.len / 32;
    if (hashes.len % 32 != 0 or count < 2 or !std.math.isPowerOfTwo(count) or
        count > hash_wire.hashes_max) return error.InvalidHashCount;
    var stack: [16]merkle.Hash = undefined;
    var depth: usize = 0;
    for (0..count) |index| {
        var current: merkle.Hash = hashes[index * 32 ..][0..32].*;
        var occupied = index;
        while (occupied & 1 != 0) : (occupied >>= 1) {
            if (depth == 0) return error.InvalidHashCount;
            depth -= 1;
            current = merkle.parent(stack[depth], current);
        }
        if (depth == stack.len) return error.InvalidHashCount;
        stack[depth] = current;
        depth += 1;
    }
    if (depth != 1) return error.InvalidHashCount;
    return stack[0];
}

pub const block_of = swarm_core.block_of;

pub fn block_request(
    torrent: torrent_module.Torrent,
    block: block_picker.Block,
) !wire.Request {
    const length_bytes = try layout_module.piece_length_native(torrent, block.piece_index);
    const begin = std.math.mul(u32, block.block_index, wire.block_bytes_max) catch
        return error.InvalidBlock;
    if (begin >= length_bytes) return error.InvalidBlock;
    return .{
        .piece_index = block.piece_index,
        .begin_bytes = begin,
        .length_bytes = @min(wire.block_bytes_max, length_bytes - begin),
    };
}

pub fn next_piece_in(mask: []const u8, piece_count: u32, first: u32) ?u32 {
    var index = first;
    while (index < piece_count) {
        if (index / 8 >= mask.len) return null;
        const byte = mask[index / 8] & (@as(u8, 0xff) >> @intCast(index % 8));
        if (byte != 0) {
            const found = (index / 8) * 8 + @clz(byte);
            return if (found < piece_count) found else null;
        }
        index = (index / 8 + 1) * 8;
    }
    return null;
}

pub fn bitmap_length(piece_count: u32) usize {
    return (piece_count + 7) / 8;
}

pub fn has(bits: []const u8, index: u32) bool {
    return bits[index / 8] & (@as(u8, 0x80) >> @as(u3, @intCast(index % 8))) != 0;
}

pub fn mark(bits: []u8, index: u32) void {
    bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
}

fn clock_ms(io: Io) u64 {
    return @intCast(@max(Io.Clock.awake.now(io).toMilliseconds(), 0));
}

test "v2 swarm: a local commit failure ends the swarm while cancellation does not" {
    var shared: Shared = .{
        .io = std.testing.io,
        .torrent = undefined,
        .storage = undefined,
        .workspace = undefined,
        .candidates = undefined,
        .verified = &.{},
        .priorities = &.{},
        .base_priorities = &.{},
        .finish_ms = 0,
        .config = undefined,
        .choker = undefined,
    };
    try std.testing.expectEqual(error.Canceled, shared.local_failure(error.Canceled));
    try std.testing.expect(shared.failure == null);
    const failure = shared.local_failure(error.InvalidPieceIndex);
    try std.testing.expectEqual(error.InvalidPieceIndex, failure);
    try std.testing.expectError(error.InvalidPieceIndex, shared.complete());
}

test "v2 swarm smart ban: staged failures strike every contributor and ban repeat offenders" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var pool: candidates_module.Pool = .{};
    const corrupt = try pool.admit_direct(.{ .ip4 = .loopback(1) });
    const honest = try pool.admit_direct(.{ .ip4 = .loopback(2) });
    try workspace.picker.init_in_place(.{
        .piece_count = 1,
        .piece_length_bytes = 2 * wire.block_bytes_max,
        .last_piece_length_bytes = 2 * wire.block_bytes_max,
    });
    try workspace.picker.begin_piece(0, 0);
    workspace.trust.reset();
    var shared: Shared = .{
        .io = std.testing.io,
        .torrent = undefined,
        .storage = undefined,
        .workspace = workspace,
        .candidates = &pool,
        .verified = &.{},
        .priorities = &.{},
        .base_priorities = &.{},
        .finish_ms = 0,
        .config = .{},
        .choker = undefined,
    };
    shared.assigned[0] = corrupt;
    shared.assigned[1] = honest;
    var piece: layout_module.Piece = undefined;
    piece.index = 0;
    for (0..3) |_| {
        shared.record_contributor(0, 0, pool.peer_key(corrupt));
        shared.record_contributor(0, 1, pool.peer_key(honest));
        try std.testing.expectEqual(Received.failed, try shared.piece_failed(2, 0, piece, null));
    }
    try std.testing.expect(pool.records[corrupt].status != .banned);
    shared.record_contributor(0, 0, pool.peer_key(honest));
    shared.reward_staged(0);
    shared.reward_staged(0);
    shared.reset_attribution(0);
    shared.record_contributor(0, 0, pool.peer_key(corrupt));
    shared.record_contributor(0, 1, pool.peer_key(honest));
    const outcome = try shared.piece_failed(0, 0, piece, null);
    try std.testing.expectEqual(Received.banned_self, outcome);
    try std.testing.expectEqual(candidates_module.Status.banned, pool.records[corrupt].status);
    try std.testing.expect(pool.records[honest].status != .banned);
    try std.testing.expectEqual(@as(u32, 1), shared.banned_peers);
    try std.testing.expect(!shared.evict[1].load(.acquire));
}
