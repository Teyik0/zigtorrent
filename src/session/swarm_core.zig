const std = @import("std");
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const wire = @import("../peer/message.zig");
const state = @import("../peer/state.zig");
const request_window = @import("../peer/request_window.zig");
const rate_meter = @import("../peer/rate_meter.zig");
const block_picker = @import("../torrent/block_picker.zig");
const scheduler = @import("../torrent/scheduler.zig");
const piece_stage = @import("../storage/piece_stage.zig");
const candidates = @import("peer_candidates.zig");
const peer_hooks = @import("peer_hooks.zig");
const choker_module = @import("choker.zig");

pub const peers_max = scheduler.swarm_peers_max;
pub const slots_max = scheduler.swarm_slots_max;
pub const blocks_max = tcp.piece_bytes_max / wire.block_bytes_max;
pub const Picker = block_picker.Picker(.{
    .downloading_max = slots_max,
    .blocks_max = piece_stage.blocks_max,
});
pub const PeerKey = candidates.PeerKey;
pub const Contributors = [blocks_max]?PeerKey;
pub const staged_slots_max = 2;
pub const staged_bans_max = 8;
pub const trust_points_max = 8;
pub const trust_points_ban = -7;
pub const trust_points_penalty = 2;
const CandidateSet = std.StaticBitSet(candidates.peers_max);

comptime {
    std.debug.assert(peers_max <= block_picker.peers_max);
    std.debug.assert(slots_max <= std.math.maxInt(u8));
}

pub fn unrestored(failure: anyerror) Io.Cancelable!bool {
    return if (failure == error.Canceled) error.Canceled else false;
}

pub const SwarmCore = struct {
    slot_sole: [slots_max]?PeerKey = @splat(null),
    slot_mixed: [slots_max]bool = @splat(false),
    cancel_hint: [peers_max]std.atomic.Value(bool) = @splat(.init(false)),

    pub fn reset_slot(self: *SwarmCore, contributors: *Contributors, slot: u8) void {
        contributors.* = @splat(null);
        self.slot_sole[slot] = null;
        self.slot_mixed[slot] = false;
    }

    pub fn record_contributor(
        self: *SwarmCore,
        contributors: *Contributors,
        slot: u8,
        block_index: u32,
        key: ?PeerKey,
    ) void {
        if (block_index < blocks_max) contributors[block_index] = key;
        if (self.slot_mixed[slot]) return;
        const previous = self.slot_sole[slot] orelse {
            self.slot_sole[slot] = key;
            if (key == null) self.slot_mixed[slot] = true;
            return;
        };
        if (key == null or key.? != previous) self.slot_mixed[slot] = true;
    }

    pub fn sole_contributor(self: *const SwarmCore, slot: u8) ?PeerKey {
        if (self.slot_mixed[slot]) return null;
        return self.slot_sole[slot];
    }

    pub fn hint_cancels(self: *SwarmCore, mask: block_picker.PeerMask) void {
        if (mask == 0) return;
        for (0..peers_max) |other| {
            if (mask & (@as(block_picker.PeerMask, 1) << @intCast(other)) == 0) continue;
            self.cancel_hint[other].store(true, .release);
        }
    }

    pub fn discard_piece(self: *SwarmCore, picker: *Picker, slot: u8, index: u32) bool {
        if (picker.slot_piece(slot) != index) return false;
        self.hint_cancels(piece_requesters(picker, index));
        picker.drop(index);
        return true;
    }

    pub fn take_cancel_hint(self: *SwarmCore, worker: u8) bool {
        const hint = &self.cancel_hint[worker];
        return hint.load(.monotonic) and hint.swap(false, .acq_rel);
    }

    pub fn clear_cancel_hint(self: *SwarmCore, worker: u8) void {
        self.cancel_hint[worker].store(false, .release);
    }
};

pub fn contributor_key(pool: *const candidates.Pool, candidate: ?u8) ?PeerKey {
    const index = candidate orelse return null;
    if (index >= pool.len) return null;
    return pool.peer_key(index);
}

pub const Advertisement = union(enum) { have: u32, lost: u32 };

pub fn next_advertisement(verified: []const u8, advertised: []const u8) ?Advertisement {
    for (verified, advertised[0..verified.len], 0..) |bits, sent, index| {
        const lost = sent & ~bits;
        if (lost != 0) return .{ .lost = @intCast(index * 8 + @clz(lost)) };
        const missing = bits & ~sent;
        if (missing != 0) return .{ .have = @intCast(index * 8 + @clz(missing)) };
    }
    return null;
}

pub const ChokeInput = struct {
    interested: bool,
    uploaded_bytes: u64 = 0,
    downloaded_bytes: u64 = 0,
    remote_seed: bool = false,
};

pub fn choke_round(
    choker: *choker_module.Choker,
    worker: u8,
    input: ChokeInput,
    now_ms: u64,
) !bool {
    const round: choker_module.Round = .{ .now_ms = now_ms, .seeding = false };
    if (!choker.connected(worker)) try choker.connect(worker, round.now_ms);
    try choker.record_upload(worker, input.uploaded_bytes);
    try choker.record_download(worker, input.downloaded_bytes);
    try choker.set_interested(worker, input.interested, round);
    _ = try choker.tick(round);
    return choker.unchoked(worker);
}

pub const CommitGate = struct {
    verified: bool,
    wanted: bool,
    interrupted: bool = false,
};

pub fn commit_refused(gate: CommitGate) bool {
    return gate.interrupted or !gate.wanted or gate.verified;
}

pub fn piece_requesters(picker: *const Picker, index: u32) block_picker.PeerMask {
    const active = picker.entry(index) orelse return 0;
    var mask: block_picker.PeerMask = 0;
    for (active.requesters[0..active.block_count]) |requesters| mask |= requesters;
    return mask;
}

pub fn choked(shared: anytype, worker: u8, peer: *const state.Peer) void {
    if (peer.fast_enabled) return;
    shared.abort_peer(worker);
}

pub fn receive_reject(
    shared: anytype,
    worker: u8,
    peer: *state.Peer,
    request: wire.Request,
) !u32 {
    if (!peer.fast_enabled) {
        if (peer.remove_request(request)) shared.abort_request(worker, request);
        return error.RequestRejected;
    }
    _ = try peer.receive(.{ .reject_request = request });
    shared.abort_request(worker, request);
    return request.piece_index;
}

pub fn claim_mask(peer: *const state.Peer, scratch: []u8, rejected_piece: ?u32) []const u8 {
    if (!peer.remote_choking and rejected_piece == null) return peer.available;
    const mask = scratch[0..peer.available.len];
    if (peer.remote_choking) {
        @memset(mask, 0);
        const allowed = &peer.fast_allowed;
        for (allowed.pieces[0..allowed.count]) |index| {
            if (peer.has_piece(index)) mask[index / 8] |= piece_bit(index);
        }
    } else @memcpy(mask, peer.available);
    const index = rejected_piece orelse return mask;
    if (index / 8 < mask.len) mask[index / 8] &= ~piece_bit(index);
    return mask;
}

fn piece_bit(index: u32) u8 {
    return @as(u8, 0x80) >> @intCast(index % 8);
}

pub const Trust = struct {
    staged: [slots_max]CandidateSet,
    untraced: std.StaticBitSet(slots_max),
    staged_keys: [slots_max][candidates.peers_max]PeerKey,
    points: [candidates.peers_max]i8,
    points_keys: [candidates.peers_max]PeerKey,

    pub fn reset(self: *Trust) void {
        self.clear_staged();
        self.points = @splat(0);
        self.points_keys = @splat(0);
    }

    pub fn clear_staged(self: *Trust) void {
        self.staged = @splat(.empty);
        self.untraced = .empty;
    }

    pub fn clear_slot(self: *Trust, slot: u8) void {
        if (slot >= slots_max) return;
        self.staged[slot] = .empty;
        self.untraced.unset(slot);
    }

    pub fn contribute(self: *Trust, slot: u8, contributor: ?PeerKey) void {
        if (slot >= slots_max) return;
        const key = contributor orelse return self.untraced.set(slot);
        const index = key_slot(key);
        self.staged[slot].set(index);
        self.staged_keys[slot][index] = key;
    }

    pub fn reward(self: *Trust, slot: u8) void {
        if (slot >= slots_max) return;
        var peers = self.staged[slot].iterator(.{});
        while (peers.next()) |position| {
            const points = self.points_of(self.staged_keys[slot][position]);
            if (points.* < trust_points_max) points.* += 1;
        }
    }

    pub fn strike(
        self: *Trust,
        pool: *const candidates.Pool,
        slot: u8,
        output: *[staged_bans_max]u8,
    ) []const u8 {
        if (slot >= slots_max or self.untraced.isSet(slot)) return output[0..0];
        var count: usize = 0;
        var peers = self.staged[slot].iterator(.{});
        while (peers.next()) |position| {
            const key = self.staged_keys[slot][position];
            const index = pool.key_index(key) orelse continue;
            const points = self.points_of(key);
            if (points.* > trust_points_ban) points.* -= trust_points_penalty;
            if (points.* > trust_points_ban) continue;
            if (pool.records[index].status == .banned or count == output.len) continue;
            output[count] = index;
            count += 1;
        }
        return output[0..count];
    }

    fn points_of(self: *Trust, key: PeerKey) *i8 {
        const index = key_slot(key);
        if (self.points_keys[index] != key) {
            self.points_keys[index] = key;
            self.points[index] = 0;
        }
        return &self.points[index];
    }

    fn key_slot(key: PeerKey) u8 {
        const index: u8 = @truncate(key);
        std.debug.assert(index < candidates.peers_max);
        return index;
    }
};

pub fn block_of(request: wire.Request) block_picker.Block {
    return .{
        .piece_index = request.piece_index,
        .block_index = request.begin_bytes / wire.block_bytes_max,
    };
}

pub fn obsolete(picker: *const Picker, request: wire.Request) bool {
    if (picker.slot_index(request.piece_index) == null) return true;
    const block_state = picker.block_state(block_of(request));
    return block_state == .writing or block_state == .finished;
}

pub fn obsolete_requests(
    picker: *const Picker,
    pending: []const ?state.Pending,
    output: []wire.Request,
) []const wire.Request {
    var count: usize = 0;
    for (pending) |slot| {
        const entry = slot orelse continue;
        if (entry.canceled or !obsolete(picker, entry.request)) continue;
        if (count == output.len) break;
        output[count] = entry.request;
        count += 1;
    }
    return output[0..count];
}

pub fn cancel_obsolete(shared: anytype, worker: u8, peer: *state.Peer, channel: tcp.Channel) !bool {
    if (!shared.core.take_cancel_hint(worker)) return false;
    var requests: [request_window.queue_depth_max]wire.Request = undefined;
    const found = try shared.obsolete_requests(peer.pending, &requests);
    try cancel_all(peer, channel, found);
    if (found.len != 0) shared.arrivals.canceled(worker, peer.pending_live);
    return found.len != 0;
}

pub fn cancel_all(peer: *state.Peer, channel: tcp.Channel, found: []const wire.Request) !void {
    for (found) |request| _ = peer.cancel_request(request);
    var sent: usize = 0;
    while (sent < found.len) {
        const count = @min(found.len - sent, request_window.requests_per_send_max);
        try channel.send_cancels(found[sent..][0..count]);
        sent += count;
    }
}

pub fn can_request_now(peer: *const state.Peer) bool {
    if (!peer.remote_choking) return true;
    return peer.fast_enabled and peer.fast_allowed.count != 0;
}

pub const QueueLimits = struct {
    request_queue_time_ms: u32,
    depth_max: u32,
    depth_initial: u32 = request_window.queue_depth_initial,
    remote_limit: ?u16,
};

pub fn queue_wanted(meter: *rate_meter.Meter, current_ms: i64, limits: QueueLimits) !u32 {
    const time_ms: u64 = @intCast(@max(current_ms, 0));
    const depth = try request_window.queue_depth(.{
        .download_rate_bytes_s = try meter.rate_bytes_s(time_ms),
        .latest_rate_bytes_s = try meter.latest_rate_bytes_s(time_ms),
        .received_bytes = meter.total_bytes,
        .request_queue_time_ms = limits.request_queue_time_ms,
        .depth_initial = limits.depth_initial,
        .depth_max = limits.depth_max,
    });
    const remote_limit = limits.remote_limit orelse request_window.queue_depth_unannounced_max;
    return @min(depth, @max(remote_limit, 1));
}

pub fn resize_queue(
    peer: *state.Peer,
    pending: []?state.Pending,
    meter: *rate_meter.Meter,
    current_ms: i64,
    limits: QueueLimits,
) !void {
    const depth = try queue_wanted(meter, current_ms, limits);
    peer.reorder_pending(try request_window.resize_pending(pending, peer.pending.len, depth));
}

pub fn report_stats(
    shared: anytype,
    stats: *peer_hooks.Peer,
    io: Io,
    peer: *const state.Peer,
    totals: peer_hooks.Totals,
) !void {
    stats.update(io, peer, totals);
    try shared.publish_rarity();
}

test "swarm core: a slot stays sole until a second key or an unknown contributor arrives" {
    var core: SwarmCore = .{};
    var contributors: Contributors = @splat(null);
    core.reset_slot(&contributors, 3);
    core.record_contributor(&contributors, 3, 0, 7);
    core.record_contributor(&contributors, 3, 1, 7);
    try std.testing.expectEqual(@as(?PeerKey, 7), core.sole_contributor(3));
    core.record_contributor(&contributors, 3, 2, 9);
    try std.testing.expectEqual(@as(?PeerKey, null), core.sole_contributor(3));
    try std.testing.expectEqual(@as(?PeerKey, 9), contributors[2]);
    core.reset_slot(&contributors, 3);
    core.record_contributor(&contributors, 3, 0, null);
    try std.testing.expectEqual(@as(?PeerKey, null), core.sole_contributor(3));
    try std.testing.expectEqual(@as(?PeerKey, null), contributors[0]);
}

test "swarm core: cancel hints reach every masked worker once" {
    var core: SwarmCore = .{};
    const mask = (@as(block_picker.PeerMask, 1) << 2) | (@as(block_picker.PeerMask, 1) << 254);
    core.hint_cancels(mask);
    try std.testing.expect(core.take_cancel_hint(2));
    try std.testing.expect(core.take_cancel_hint(254));
    try std.testing.expect(!core.take_cancel_hint(2));
    try std.testing.expect(!core.take_cancel_hint(1));
}

test "swarm core: requests for dropped or delivered blocks are obsolete" {
    const picker = try std.testing.allocator.create(Picker);
    defer std.testing.allocator.destroy(picker);
    try picker.init_in_place(.{
        .piece_count = 4,
        .piece_length_bytes = 2 * wire.block_bytes_max,
        .last_piece_length_bytes = 2 * wire.block_bytes_max,
    });
    try picker.begin_piece(0, 1);
    const pending = [_]?state.Pending{
        .{ .request = request_of(1, 0), .deadline_ms = 0 },
        null,
        .{ .request = request_of(1, 1), .deadline_ms = 0 },
        .{ .request = request_of(2, 0), .deadline_ms = 0 },
    };
    _ = try picker.mark_writing(0, .{ .piece_index = 1, .block_index = 1 });
    var output: [4]wire.Request = undefined;
    const found = obsolete_requests(picker, &pending, &output);
    try std.testing.expectEqual(@as(usize, 2), found.len);
    try std.testing.expectEqual(request_of(1, 1), found[0]);
    try std.testing.expectEqual(request_of(2, 0), found[1]);
    const bounded = obsolete_requests(picker, &pending, output[0..1]);
    try std.testing.expectEqual(@as(usize, 1), bounded.len);
}

test "swarm core: a choked peer requests only with fast allowed pieces" {
    var available: [1]u8 = undefined;
    var peer: state.Peer = try .init(.{
        .piece_count = 8,
        .piece_length_bytes = wire.block_bytes_max,
        .last_piece_length_bytes = wire.block_bytes_max,
    }, &available, &.{});
    try std.testing.expect(!can_request_now(&peer));
    peer.remote_choking = false;
    try std.testing.expect(can_request_now(&peer));
    peer.remote_choking = true;
    peer.fast_enabled = true;
    try std.testing.expect(!can_request_now(&peer));
    try peer.fast_allowed.add(3);
    try std.testing.expect(can_request_now(&peer));
}

test "swarm core: a refused commit drops its piece and hints every requester" {
    try std.testing.expect(!commit_refused(.{ .verified = false, .wanted = true }));
    try std.testing.expect(commit_refused(.{ .verified = true, .wanted = true }));
    try std.testing.expect(commit_refused(.{ .verified = false, .wanted = false }));
    try std.testing.expect(commit_refused(.{
        .verified = false,
        .wanted = true,
        .interrupted = true,
    }));
    const picker = try std.testing.allocator.create(Picker);
    defer std.testing.allocator.destroy(picker);
    try picker.init_in_place(.{
        .piece_count = 4,
        .piece_length_bytes = 2 * wire.block_bytes_max,
        .last_piece_length_bytes = 2 * wire.block_bytes_max,
    });
    try picker.begin_piece(1, 2);
    picker.slot_cells(1).states[1] = .requested;
    picker.slot_cells(1).requesters[1] = 0b1010;
    var core: SwarmCore = .{};
    try std.testing.expect(!core.discard_piece(picker, 0, 2));
    try std.testing.expect(!core.take_cancel_hint(1));
    try std.testing.expect(core.discard_piece(picker, 1, 2));
    try std.testing.expectEqual(@as(?usize, null), picker.slot_index(2));
    try std.testing.expect(core.take_cancel_hint(1) and core.take_cancel_hint(3));
    try std.testing.expect(!core.take_cancel_hint(0) and !core.take_cancel_hint(2));
}

test "swarm core: the claim mask keeps fast allowed pieces and drops a rejected piece" {
    var available: [2]u8 = undefined;
    var peer: state.Peer = try .init(.{
        .piece_count = 12,
        .piece_length_bytes = wire.block_bytes_max,
        .last_piece_length_bytes = wire.block_bytes_max,
    }, &available, &.{});
    peer.fast_enabled = true;
    _ = try peer.receive(.have_all);
    var scratch: [2]u8 = undefined;
    peer.remote_choking = false;
    try std.testing.expectEqual(peer.available.ptr, claim_mask(&peer, &scratch, null).ptr);
    try std.testing.expectEqualSlices(u8, &.{ 0xdf, 0xf0 }, claim_mask(&peer, &scratch, 2));
    peer.remote_choking = true;
    try peer.fast_allowed.add(2);
    try peer.fast_allowed.add(9);
    try std.testing.expectEqualSlices(u8, &.{ 0x20, 0x40 }, claim_mask(&peer, &scratch, null));
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x40 }, claim_mask(&peer, &scratch, 2));
}

test "swarm core: a piece holding a block of unknown origin strikes nobody" {
    var pool: candidates.Pool = .{};
    const honest = try pool.admit_direct(.{ .ip4 = .loopback(1) });
    const trust = try std.testing.allocator.create(Trust);
    defer std.testing.allocator.destroy(trust);
    trust.reset();
    trust.contribute(0, pool.peer_key(honest));
    trust.contribute(0, null);
    var output: [staged_bans_max]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), trust.strike(&pool, 0, &output).len);
    try std.testing.expectEqual(@as(i8, 0), trust.points[honest]);
    trust.clear_slot(0);
    trust.contribute(0, pool.peer_key(honest));
    _ = trust.strike(&pool, 0, &output);
    try std.testing.expectEqual(@as(i8, -trust_points_penalty), trust.points[honest]);
}

test "swarm core: staged trust bans a repeat offender and forgets a recycled slot" {
    var pool: candidates.Pool = .{};
    const corrupt = try pool.admit_direct(.{ .ip4 = .loopback(1) });
    const honest = try pool.admit_direct(.{ .ip4 = .loopback(2) });
    const trust = try std.testing.allocator.create(Trust);
    defer std.testing.allocator.destroy(trust);
    trust.reset();
    var output: [staged_bans_max]u8 = undefined;
    for (0..3) |_| {
        trust.contribute(0, pool.peer_key(corrupt));
        trust.contribute(0, pool.peer_key(honest));
        try std.testing.expectEqual(@as(usize, 0), trust.strike(&pool, 0, &output).len);
        trust.clear_slot(0);
    }
    trust.contribute(1, pool.peer_key(honest));
    trust.reward(1);
    trust.reward(1);
    trust.clear_slot(1);
    trust.contribute(1, pool.peer_key(corrupt));
    trust.contribute(1, pool.peer_key(honest));
    try std.testing.expectEqualSlices(u8, &.{corrupt}, trust.strike(&pool, 1, &output));
    trust.clear_slot(1);
    pool.generations[corrupt] +%= 1;
    trust.contribute(0, pool.peer_key(corrupt));
    try std.testing.expectEqual(@as(usize, 0), trust.strike(&pool, 0, &output).len);
    try std.testing.expectEqual(@as(i8, -trust_points_penalty), trust.points[corrupt]);
    trust.clear_slot(0);
    trust.contribute(0, pool.peer_key(honest));
    pool.generations[honest] +%= 1;
    try std.testing.expectEqual(@as(usize, 0), trust.strike(&pool, 0, &output).len);
}

test "swarm core: a withdrawn piece is announced lost before a new piece is announced" {
    const verified = [_]u8{ 0x40, 0x01 };
    try std.testing.expectEqual(
        Advertisement{ .lost = 0 },
        next_advertisement(&verified, &.{ 0xc0, 0x00 }).?,
    );
    try std.testing.expectEqual(
        Advertisement{ .have = 15 },
        next_advertisement(&verified, &.{ 0x40, 0x00 }).?,
    );
    const settled = next_advertisement(&verified, &verified);
    try std.testing.expectEqual(@as(?Advertisement, null), settled);
}

fn request_of(piece_index: u32, block_index: u32) wire.Request {
    return .{
        .piece_index = piece_index,
        .begin_bytes = block_index * wire.block_bytes_max,
        .length_bytes = wire.block_bytes_max,
    };
}
