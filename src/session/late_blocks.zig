const std = @import("std");
const wire = @import("../peer/message.zig");
const block_picker = @import("../torrent/block_picker.zig");
const scheduler = @import("../torrent/scheduler.zig");

pub const peers_max = scheduler.swarm_peers_max;
const margin_ms_min = 50;
pub const dry_ms_min = 10;
const margin_round_trips = 4;
const lateness_divisor = 8;
const never_ms = std.math.maxInt(i64);
const wait_ms_max = std.time.ms_per_hour;
const PeerMask = block_picker.PeerMask;

pub const Queue = struct {
    now_ms: i64,
    blocks: usize,
    rate_bytes_s: ?u64,
    backlogged: bool = false,

    fn wait_ms(self: Queue) i64 {
        if (self.blocks == 0 or self.backlogged) return 0;
        const rate_bytes_s = self.rate_bytes_s orelse return 0;
        const bytes_len = @as(u64, self.blocks) *| wire.block_bytes_max;
        const elapsed_ms = bytes_len *| std.time.ms_per_s / @max(rate_bytes_s, 1);
        return @intCast(@min(elapsed_ms, wait_ms_max));
    }
};

pub const Reach = struct {
    margin_ms: i64 = margin_ms_min,
    queue_blocks: usize = 0,
    rate_bytes_s: u64 = 0,

    pub fn measured(queue: Queue, round_trip_ms: ?u64) ?Reach {
        const trip_ms: u64 = @min(round_trip_ms orelse 0, wait_ms_max);
        if (queue.blocks != 0) {
            if (queue.rate_bytes_s == null or queue.wait_ms() > trip_ms) return null;
        }
        const margin_ms = @min(@max(trip_ms * margin_round_trips, margin_ms_min), wait_ms_max);
        return .{
            .margin_ms = @intCast(margin_ms),
            .queue_blocks = queue.blocks,
            .rate_bytes_s = queue.rate_bytes_s orelse 0,
        };
    }

    fn blocks_max(self: Reach) usize {
        const span_ms: u64 = @intCast(@divTrunc(self.margin_ms, margin_round_trips));
        const bytes_len = self.rate_bytes_s *| span_ms / std.time.ms_per_s;
        const blocks = bytes_len / wire.block_bytes_max -| self.queue_blocks;
        return @intCast(std.math.clamp(blocks, 1, std.math.maxInt(u32)));
    }
};

pub const Late = struct {
    peers: PeerMask = 0,
    blocks_max: usize = 0,
};

const Limits = struct { queued_ms: i64, silent_ms: i64 };

pub const Arrivals = struct {
    due_ms: [peers_max]std.atomic.Value(i64) = @splat(.init(0)),
    dry_since_ms: [peers_max]std.atomic.Value(i64) = @splat(.init(never_ms)),
    busy: [peers_max]std.atomic.Value(bool) = @splat(.init(false)),

    pub fn requested(self: *Arrivals, worker: u8, now_ms: i64) void {
        const due = &self.due_ms[worker];
        due.store(@max(due.load(.monotonic), now_ms), .monotonic);
    }

    pub fn received(self: *Arrivals, worker: u8, queue: Queue) void {
        self.due_ms[worker].store(queue.now_ms +| queue.wait_ms(), .monotonic);
    }

    pub fn working(self: *Arrivals, worker: u8) void {
        self.busy[worker].store(true, .monotonic);
    }

    pub fn worked(self: *Arrivals, worker: u8, started_ms: i64, now_ms: i64) void {
        const due = &self.due_ms[worker];
        const due_ms = due.load(.monotonic);
        const excluded_ms = @min(due_ms +| (now_ms -| started_ms), now_ms);
        due.store(@max(due_ms, excluded_ms), .monotonic);
        self.busy[worker].store(false, .release);
    }

    pub fn released(self: *Arrivals, worker: u8) void {
        self.due_ms[worker].store(0, .monotonic);
        self.busy[worker].store(false, .monotonic);
        self.supplied(worker);
    }

    pub fn canceled(self: *Arrivals, worker: u8, blocks: usize) void {
        if (blocks == 0) self.due_ms[worker].store(0, .monotonic);
    }

    pub fn supplied(self: *Arrivals, worker: u8) void {
        self.dry_since_ms[worker].store(never_ms, .monotonic);
    }

    pub fn duplicable(self: *Arrivals, worker: u8, now_ms: i64, reach: ?Reach) Late {
        const since = &self.dry_since_ms[worker];
        if (since.load(.monotonic) == never_ms) since.store(now_ms, .monotonic);
        const allowed = reach orelse return .{};
        if (now_ms -| since.load(.monotonic) < dry_ms_min) return .{};
        return self.latest(now_ms, allowed);
    }

    fn latest(self: *const Arrivals, now_ms: i64, reach: Reach) Late {
        const latest_ms = self.lateness_ms(now_ms);
        const peers = self.late_peers(now_ms, .{
            .queued_ms = @max(reach.margin_ms, @divTrunc(latest_ms, lateness_divisor)),
            .silent_ms = reach.margin_ms,
        });
        return .{ .peers = peers, .blocks_max = reach.blocks_max() };
    }

    fn lateness_ms(self: *const Arrivals, now_ms: i64) i64 {
        var remaining_ms: i64 = 0;
        for (&self.due_ms) |*due| {
            remaining_ms = @max(remaining_ms, due.load(.monotonic) -| now_ms);
        }
        return remaining_ms;
    }

    fn late_peers(self: *const Arrivals, now_ms: i64, limits: Limits) PeerMask {
        var late: PeerMask = 0;
        for (&self.due_ms, 0..) |*due, worker| {
            const busy = self.busy[worker].load(.acquire);
            const remaining_ms = due.load(.monotonic) -| now_ms;
            const silent = !busy and remaining_ms < -limits.silent_ms;
            if (remaining_ms <= limits.queued_ms and !silent) continue;
            late |= @as(PeerMask, 1) << @intCast(worker);
        }
        return late;
    }
};

fn mask_of(workers: []const u8) PeerMask {
    var mask: PeerMask = 0;
    for (workers) |worker| mask |= @as(PeerMask, 1) << @intCast(worker);
    return mask;
}

test "late blocks: a peer is late when its queue ends after the margin or it went silent" {
    const margins: Limits = .{ .queued_ms = 50, .silent_ms = 50 };
    var arrivals: Arrivals = .{};
    for (0..peers_max) |worker| arrivals.requested(@intCast(worker), 1000);
    try std.testing.expectEqual(@as(PeerMask, 0), arrivals.late_peers(1050, margins));
    arrivals.received(3, .{ .now_ms = 1000, .blocks = 64, .rate_bytes_s = 1024 * 1024 });
    arrivals.received(4, .{ .now_ms = 1000, .blocks = 2, .rate_bytes_s = 1024 * 1024 });
    arrivals.received(5, .{ .now_ms = 1000, .blocks = 2, .rate_bytes_s = 0 });
    try std.testing.expectEqual(mask_of(&.{ 3, 5 }), arrivals.late_peers(1000, margins));
    arrivals.received(5, .{
        .now_ms = 1000,
        .blocks = 2,
        .rate_bytes_s = 0,
        .backlogged = true,
    });
    try std.testing.expectEqual(mask_of(&.{3}), arrivals.late_peers(1000, margins));
    arrivals.requested(3, 1010);
    try std.testing.expectEqual(mask_of(&.{3}), arrivals.late_peers(1010, margins));
    const everyone = std.math.maxInt(PeerMask) >> 1;
    try std.testing.expectEqual(@as(PeerMask, everyone), arrivals.late_peers(3000, margins));
}

test "late blocks: a peer waits a moment without free blocks before it asks for late ones" {
    var arrivals: Arrivals = .{};
    for (0..peers_max) |worker| arrivals.requested(@intCast(worker), 1000);
    arrivals.received(3, .{ .now_ms = 1000, .blocks = 64, .rate_bytes_s = 1024 * 1024 });
    const late = mask_of(&.{3});
    try std.testing.expectEqual(@as(PeerMask, 0), arrivals.duplicable(1, 1000, null).peers);
    try std.testing.expectEqual(@as(PeerMask, 0), arrivals.duplicable(1, 1009, .{}).peers);
    try std.testing.expectEqual(@as(PeerMask, 0), arrivals.duplicable(1, 1010, null).peers);
    try std.testing.expectEqual(late, arrivals.duplicable(1, 1010, .{}).peers);
    arrivals.supplied(1);
    try std.testing.expectEqual(@as(PeerMask, 0), arrivals.duplicable(1, 1011, .{}).peers);
    try std.testing.expectEqual(late, arrivals.duplicable(1, 1021, .{}).peers);
}

test "late blocks: only the latest peers are helped" {
    const rate_bytes_s = 1024 * 1024;
    var arrivals: Arrivals = .{};
    for (0..peers_max) |worker| arrivals.requested(@intCast(worker), 1000);
    arrivals.received(3, .{ .now_ms = 1000, .blocks = 64, .rate_bytes_s = rate_bytes_s });
    arrivals.received(4, .{ .now_ms = 1000, .blocks = 24, .rate_bytes_s = rate_bytes_s });
    arrivals.received(5, .{ .now_ms = 1000, .blocks = 8, .rate_bytes_s = rate_bytes_s });
    const reach: Reach = .{ .margin_ms = 100, .rate_bytes_s = 64 * rate_bytes_s };
    var late = arrivals.latest(1000, reach);
    try std.testing.expectEqual(mask_of(&.{ 3, 4 }), late.peers);
    try std.testing.expectEqual(@as(usize, 102), late.blocks_max);
    arrivals.canceled(3, 1);
    try std.testing.expectEqual(late, arrivals.latest(1000, reach));
    arrivals.canceled(3, 0);
    arrivals.canceled(4, 0);
    arrivals.requested(3, 1000);
    arrivals.requested(4, 1000);
    late = arrivals.latest(1000, reach);
    try std.testing.expectEqual(mask_of(&.{5}), late.peers);
    arrivals.received(5, .{ .now_ms = 1000, .blocks = 0, .rate_bytes_s = null });
    arrivals.working(5);
    try std.testing.expectEqual(@as(PeerMask, 0), arrivals.latest(1000, reach).peers);
    arrivals.worked(5, 1200, 2000);
    try std.testing.expect(arrivals.latest(1900, reach).peers & mask_of(&.{5}) == 0);
    try std.testing.expect(arrivals.latest(1901, reach).peers & mask_of(&.{5}) != 0);
}

test "late blocks: the reach follows the round trip and what the peer delivers in it" {
    const rate_bytes_s = 8 * 1024 * 1024;
    const unknown = Reach.measured(.{ .now_ms = 0, .blocks = 0, .rate_bytes_s = null }, null).?;
    try std.testing.expectEqual(@as(i64, margin_ms_min), unknown.margin_ms);
    try std.testing.expectEqual(@as(usize, 1), unknown.blocks_max());
    var queue: Queue = .{ .now_ms = 0, .blocks = 0, .rate_bytes_s = rate_bytes_s };
    var reach = Reach.measured(queue, 100).?;
    try std.testing.expectEqual(@as(i64, 400), reach.margin_ms);
    try std.testing.expectEqual(@as(usize, 51), reach.blocks_max());
    queue.blocks = 21;
    reach = Reach.measured(queue, 100).?;
    try std.testing.expectEqual(@as(usize, 30), reach.blocks_max());
    queue.blocks = 52;
    try std.testing.expect(Reach.measured(queue, 100) == null);
    queue = .{ .now_ms = 0, .blocks = 1, .rate_bytes_s = null };
    try std.testing.expect(Reach.measured(queue, 100) == null);
    queue = .{ .now_ms = 0, .blocks = 0, .rate_bytes_s = std.math.maxInt(u64) };
    const extreme = Reach.measured(queue, std.math.maxInt(u64)).?;
    try std.testing.expectEqual(@as(i64, wait_ms_max), extreme.margin_ms);
    try std.testing.expect(extreme.blocks_max() != 0);
}
