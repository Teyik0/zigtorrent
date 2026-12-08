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

pub const peers_max = scheduler.swarm_peers_max;
pub const slots_max = scheduler.swarm_slots_max;
pub const blocks_max = tcp.piece_bytes_max / wire.block_bytes_max;
pub const Picker = block_picker.Picker(.{
    .downloading_max = slots_max,
    .blocks_max = piece_stage.blocks_max,
});
pub const PeerKey = candidates.PeerKey;
pub const Contributors = [blocks_max]?PeerKey;

comptime {
    std.debug.assert(peers_max <= block_picker.peers_max);
    std.debug.assert(slots_max <= std.math.maxInt(u8));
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

    pub fn take_cancel_hint(self: *SwarmCore, worker: u8) bool {
        return self.cancel_hint[worker].swap(false, .acq_rel);
    }

    pub fn clear_cancel_hint(self: *SwarmCore, worker: u8) void {
        self.cancel_hint[worker].store(false, .release);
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
        if (!obsolete(picker, entry.request)) continue;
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
    for (found) |request| {
        _ = peer.cancel_request(request);
        try channel.send(.{ .cancel = request });
    }
    return found.len != 0;
}

pub fn can_request_now(peer: *const state.Peer) bool {
    if (!peer.remote_choking) return true;
    return peer.fast_enabled and peer.fast_allowed.count != 0;
}

pub const QueueLimits = struct {
    request_queue_time_ms: u32,
    depth_max: u32,
    remote_limit: ?u16,
};

pub fn resize_queue(
    peer: *state.Peer,
    pending: []?state.Pending,
    meter: *rate_meter.Meter,
    current_ms: i64,
    limits: QueueLimits,
) !void {
    const time_ms: u64 = @intCast(@max(current_ms, 0));
    var depth = try request_window.queue_depth(.{
        .download_rate_bytes_s = try meter.rate_bytes_s(time_ms),
        .request_queue_time_ms = limits.request_queue_time_ms,
        .depth_max = limits.depth_max,
    });
    if (limits.remote_limit) |limit| depth = @min(depth, @max(limit, 1));
    peer.pending = try request_window.resize_pending(pending, peer.pending.len, depth);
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

fn request_of(piece_index: u32, block_index: u32) wire.Request {
    return .{
        .piece_index = piece_index,
        .begin_bytes = block_index * wire.block_bytes_max,
        .length_bytes = wire.block_bytes_max,
    };
}
