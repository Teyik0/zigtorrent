const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const swarm_settings = @import("swarm_settings.zig");
const torrent_limits = @import("torrent_limits.zig");

pub const peers_max = 256;
pub const unchoke_slots_default = 8;
pub const unchoke_interval_ms_default = 15000;
pub const optimistic_interval_ms_default = 30000;
pub const seeding_piece_quota_default = 20;
pub const new_peer_weight = 3;
pub const settled_peer_weight = 1;
pub const rate_threshold_initial_bytes_s = 1024;
pub const rate_threshold_step_bytes_s = 2048;
pub const optimistic_share_divisor = 5;

pub const Algorithm = enum { fixed_slots, rate_based };
pub const SeedAlgorithm = enum { round_robin, fastest_upload, anti_leech };

pub const Error = error{
    InvalidChokerConfig,
    InvalidPeerSlot,
    PeerSlotBusy,
    PeerSlotIdle,
    ClockWentBackwards,
};

pub const Config = struct {
    algorithm: Algorithm = .fixed_slots,
    seed_algorithm: SeedAlgorithm = .round_robin,
    unchoke_slots_limit: ?u16 = unchoke_slots_default,
    optimistic_slots: u16 = 0,
    unchoke_interval_ms: u32 = unchoke_interval_ms_default,
    optimistic_interval_ms: u32 = optimistic_interval_ms_default,
    seeding_piece_quota: u32 = seeding_piece_quota_default,

    pub fn validate(self: Config) Error!void {
        if (self.unchoke_interval_ms == 0 or self.optimistic_interval_ms == 0)
            return error.InvalidChokerConfig;
        if (self.optimistic_slots > peers_max) return error.InvalidChokerConfig;
        if (self.unchoke_slots_limit) |limit| {
            if (limit > peers_max) return error.InvalidChokerConfig;
        }
        if (self.seeding_piece_quota == 0) return error.InvalidChokerConfig;
    }
};

pub const Round = struct {
    now_ms: u64,
    seeding: bool,
    piece_count: u32 = 0,
    piece_length_bytes: u32 = 0,
};

const Peer = struct {
    connected: bool = false,
    interested: bool = false,
    choked: bool = true,
    optimistic: bool = false,
    ever_optimistic: bool = false,
    last_unchoke_ms: u64 = 0,
    uploaded_round_bytes: u64 = 0,
    downloaded_round_bytes: u64 = 0,
    uploaded_since_unchoke_bytes: u64 = 0,
    pieces_have: u32 = 0,
};

const Slots = struct { regular: u32, optimistic: u32, unlimited: bool };

const RankContext = struct { choker: *const Choker, round: Round };

pub const Choker = struct {
    pub const default: Choker = .{
        .config = .{},
        .random_state = 0x5eed,
        .slots = initial_slots(.{}),
    };

    config: Config,
    base: Config = .{},
    uploads_cap: ?u16 = null,
    peers: [peers_max]Peer = undefined,
    peers_used: u16 = 0,
    random_state: u64,
    clock_ms: u64 = 0,
    round_start_ms: u64 = 0,
    next_unchoke_ms: ?u64 = null,
    next_optimistic_ms: ?u64 = null,
    slots: Slots,

    pub fn init(config: Config, seed: u64) Error!Choker {
        try config.validate();
        return .{
            .config = config,
            .base = config,
            .random_state = seed,
            .slots = initial_slots(config),
        };
    }

    pub fn reset(self: *Choker, config: Config, seed: u64) Error!void {
        const fresh = try init(config, seed);
        inline for (@typeInfo(Choker).@"struct".field_names) |name| {
            if (comptime !std.mem.eql(u8, name, "peers")) @field(self, name) = @field(fresh, name);
        }
    }

    fn used(self: *const Choker) []const Peer {
        return self.peers[0..self.peers_used];
    }

    fn used_mut(self: *Choker) []Peer {
        return self.peers[0..self.peers_used];
    }

    pub fn reconfigure(self: *Choker, config: Config) Error!void {
        try config.validate();
        self.base = config;
        self.apply(capped(config, self.uploads_cap));
    }

    pub fn set_uploads_cap(self: *Choker, cap: ?u16) void {
        if (cap == self.uploads_cap) return;
        self.uploads_cap = cap;
        self.apply(capped(self.base, cap));
    }

    fn capped(config: Config, cap: ?u16) Config {
        const limit = cap orelse return config;
        var result = config;
        const base_limit = config.unchoke_slots_limit orelse limit;
        result.unchoke_slots_limit = @min(base_limit, limit);
        return result;
    }

    fn apply(self: *Choker, config: Config) void {
        if (std.meta.eql(config, self.config)) return;
        self.config = config;
        self.slots = initial_slots(config);
        if (self.next_unchoke_ms != null) self.next_unchoke_ms = self.clock_ms;
        self.next_optimistic_ms = earliest(
            self.next_optimistic_ms,
            config.optimistic_interval_ms,
            self,
        );
    }

    fn earliest(scheduled_ms: ?u64, interval_ms: u32, self: *const Choker) ?u64 {
        const due_ms = scheduled_ms orelse return null;
        return @min(due_ms, self.clock_ms + interval_ms);
    }

    pub fn connect(self: *Choker, slot: usize, now_ms: u64) Error!void {
        const peer = try self.slot_peer(slot);
        if (peer.connected) return error.PeerSlotBusy;
        try self.observe_clock(now_ms);
        peer.* = .{ .connected = true };
    }

    pub fn disconnect(self: *Choker, slot: usize, round: Round) Error!void {
        const peer = try self.slot_peer(slot);
        if (!peer.connected) return error.PeerSlotIdle;
        try self.observe_clock(round.now_ms);
        peer.* = .{};
        self.fill_regular(round);
    }

    pub fn set_interested(self: *Choker, slot: usize, interested: bool, round: Round) Error!void {
        const peer = try self.connected_peer(slot);
        try self.observe_clock(round.now_ms);
        if (peer.interested == interested) return;
        peer.interested = interested;
        if (!interested) {
            choke(peer);
        }
        self.fill_regular(round);
    }

    pub fn record_upload(self: *Choker, slot: usize, bytes: u64) Error!void {
        const peer = try self.connected_peer(slot);
        peer.uploaded_round_bytes +|= bytes;
        peer.uploaded_since_unchoke_bytes +|= bytes;
    }

    pub fn record_download(self: *Choker, slot: usize, bytes: u64) Error!void {
        const peer = try self.connected_peer(slot);
        peer.downloaded_round_bytes +|= bytes;
    }

    pub fn set_pieces(self: *Choker, slot: usize, pieces_have: u32) Error!void {
        const peer = try self.connected_peer(slot);
        peer.pieces_have = pieces_have;
    }

    pub fn connected(self: *const Choker, slot: usize) bool {
        return slot < self.peers_used and self.peers[slot].connected;
    }

    pub fn is_interested(self: *const Choker, slot: usize) bool {
        return self.connected(slot) and self.peers[slot].interested;
    }

    pub fn unchoked(self: *const Choker, slot: usize) bool {
        if (slot >= self.peers_used) return false;
        const peer = self.peers[slot];
        return peer.connected and !peer.choked;
    }

    pub fn optimistic(self: *const Choker, slot: usize) bool {
        if (slot >= self.peers_used) return false;
        return self.peers[slot].connected and self.peers[slot].optimistic;
    }

    pub fn unchoked_count(self: *const Choker) u32 {
        var count: u32 = 0;
        for (self.used()) |peer| count += @intFromBool(peer.connected and !peer.choked);
        return count;
    }

    pub fn tick(self: *Choker, round: Round) Error!bool {
        try self.observe_clock(round.now_ms);
        var changed = false;
        if (due(self.next_optimistic_ms, round.now_ms)) {
            self.rotate_optimistic(round);
            self.next_optimistic_ms = round.now_ms + self.config.optimistic_interval_ms;
            changed = true;
        }
        if (due(self.next_unchoke_ms, round.now_ms)) {
            self.regular_round(round);
            self.next_unchoke_ms = round.now_ms + self.config.unchoke_interval_ms;
            changed = true;
        }
        return changed;
    }

    fn observe_clock(self: *Choker, now_ms: u64) Error!void {
        if (now_ms < self.clock_ms) return error.ClockWentBackwards;
        self.clock_ms = now_ms;
    }

    fn slot_peer(self: *Choker, slot: usize) Error!*Peer {
        if (slot >= peers_max) return error.InvalidPeerSlot;
        if (slot >= self.peers_used) {
            @memset(self.peers[self.peers_used .. slot + 1], .{});
            self.peers_used = @intCast(slot + 1);
        }
        return &self.peers[slot];
    }

    fn connected_peer(self: *Choker, slot: usize) Error!*Peer {
        if (slot >= peers_max) return error.InvalidPeerSlot;
        if (slot >= self.peers_used) return error.PeerSlotIdle;
        const peer = &self.peers[slot];
        if (!peer.connected) return error.PeerSlotIdle;
        return peer;
    }

    fn regular_round(self: *Choker, round: Round) void {
        self.slots = self.round_slots(round);
        var ranked: [peers_max]u8 = undefined;
        const candidates = self.rank(round, &ranked);
        for (candidates, 0..) |slot, position| {
            const peer = &self.peers[slot];
            if (self.slots.unlimited or position < self.slots.regular) {
                unchoke(peer, round.now_ms);
            } else choke(peer);
        }
        for (self.used_mut()) |*peer| {
            peer.uploaded_round_bytes = 0;
            peer.downloaded_round_bytes = 0;
        }
        self.round_start_ms = round.now_ms;
    }

    fn rotate_optimistic(self: *Choker, round: Round) void {
        for (self.used_mut()) |*peer| {
            if (!peer.optimistic) continue;
            peer.optimistic = false;
            choke(peer);
        }
        if (self.slots.unlimited) return;
        for (0..self.slots.optimistic) |_| {
            const slot = self.pick_optimistic() orelse return;
            const peer = &self.peers[slot];
            unchoke(peer, round.now_ms);
            peer.optimistic = true;
            peer.ever_optimistic = true;
        }
    }

    fn pick_optimistic(self: *Choker) ?usize {
        var total_weight: u64 = 0;
        for (self.used()) |peer| total_weight += optimistic_weight(peer);
        if (total_weight == 0) return null;
        var target = self.random() % total_weight;
        for (self.used(), 0..) |peer, slot| {
            const weight = optimistic_weight(peer);
            if (target < weight) return slot;
            target -= weight;
        }
        return null;
    }

    fn fill_regular(self: *Choker, round: Round) void {
        var ranked: [peers_max]u8 = undefined;
        const candidates = self.rank(round, &ranked);
        var regular_count: u32 = 0;
        for (candidates) |slot| regular_count += @intFromBool(!self.peers[slot].choked);
        for (candidates) |slot| {
            const peer = &self.peers[slot];
            if (!peer.choked) continue;
            if (!self.slots.unlimited and regular_count >= self.slots.regular) return;
            unchoke(peer, round.now_ms);
            regular_count += 1;
        }
    }

    fn rank(self: *const Choker, round: Round, output: *[peers_max]u8) []u8 {
        var count: usize = 0;
        for (self.used(), 0..) |peer, slot| {
            if (!peer.connected or !peer.interested or peer.optimistic) continue;
            output[count] = @intCast(slot);
            count += 1;
        }
        const context: RankContext = .{ .choker = self, .round = round };
        std.sort.insertion(u8, output[0..count], context, ranks_before);
        return output[0..count];
    }

    fn round_slots(self: *const Choker, round: Round) Slots {
        if (self.config.algorithm == .fixed_slots) return initial_slots(self.config);
        var rates: [peers_max]u64 = undefined;
        var count: usize = 0;
        const elapsed_ms = @max(round.now_ms -| self.round_start_ms, 1);
        for (self.used()) |peer| {
            if (!peer.connected or !peer.interested) continue;
            rates[count] = peer.uploaded_round_bytes * 1000 / elapsed_ms;
            count += 1;
        }
        std.sort.insertion(u64, rates[0..count], {}, std.sort.desc(u64));
        var threshold: u64 = rate_threshold_initial_bytes_s;
        var total: u32 = 1;
        for (rates[0..count]) |rate| {
            if (rate < threshold) break;
            total += 1;
            threshold += rate_threshold_step_bytes_s;
        }
        return split_slots(self.config, @min(total, peers_max));
    }

    fn random(self: *Choker) u64 {
        self.random_state +%= 0x9e3779b97f4a7c15;
        var value = self.random_state;
        value = (value ^ (value >> 30)) *% 0xbf58476d1ce4e5b9;
        value = (value ^ (value >> 27)) *% 0x94d049bb133111eb;
        return value ^ (value >> 31);
    }
};

fn initial_slots(config: Config) Slots {
    if (config.algorithm == .rate_based) return split_slots(config, 1);
    const limit = config.unchoke_slots_limit orelse
        return .{ .regular = peers_max, .optimistic = 0, .unlimited = true };
    return split_slots(config, limit);
}

fn split_slots(config: Config, total: u32) Slots {
    if (total == 0) return .{ .regular = 0, .optimistic = 0, .unlimited = false };
    const automatic = @max(1, total / optimistic_share_divisor);
    const optimistic_count = if (config.optimistic_slots == 0)
        automatic
    else
        @min(config.optimistic_slots, total);
    return .{
        .regular = total - optimistic_count,
        .optimistic = optimistic_count,
        .unlimited = false,
    };
}

fn due(next_ms: ?u64, now_ms: u64) bool {
    const scheduled = next_ms orelse return true;
    return now_ms >= scheduled;
}

fn choke(peer: *Peer) void {
    peer.choked = true;
    peer.optimistic = false;
}

fn unchoke(peer: *Peer, now_ms: u64) void {
    if (!peer.choked) return;
    peer.choked = false;
    peer.last_unchoke_ms = now_ms;
    peer.uploaded_since_unchoke_bytes = 0;
}

fn optimistic_weight(peer: Peer) u64 {
    if (!peer.connected or !peer.interested or !peer.choked) return 0;
    return if (peer.ever_optimistic) settled_peer_weight else new_peer_weight;
}

fn effective_upload(peer: Peer) u64 {
    return if (peer.choked) 0 else peer.uploaded_round_bytes;
}

fn ranks_before(context: RankContext, left_slot: u8, right_slot: u8) bool {
    const left = context.choker.peers[left_slot];
    const right = context.choker.peers[right_slot];
    const order = if (context.round.seeding)
        seed_order(context, left, right)
    else
        download_order(left, right);
    return switch (order) {
        .lt => true,
        .gt => false,
        .eq => left_slot < right_slot,
    };
}

fn download_order(left: Peer, right: Peer) std.math.Order {
    if (left.downloaded_round_bytes != right.downloaded_round_bytes)
        return descending(left.downloaded_round_bytes, right.downloaded_round_bytes);
    return upload_then_wait(left, right);
}

fn seed_order(context: RankContext, left: Peer, right: Peer) std.math.Order {
    const config = context.choker.config;
    switch (config.seed_algorithm) {
        .fastest_upload => return upload_then_wait(left, right),
        .round_robin => {
            const quota = @as(u64, context.round.piece_length_bytes) * config.seeding_piece_quota;
            const left_done = !left.choked and left.uploaded_since_unchoke_bytes > quota;
            const right_done = !right.choked and right.uploaded_since_unchoke_bytes > quota;
            if (left_done != right_done) return if (right_done) .lt else .gt;
            return upload_then_wait(left, right);
        },
        .anti_leech => {
            const pieces = context.round.piece_count;
            const left_score = anti_leech_score(left.pieces_have, pieces);
            const right_score = anti_leech_score(right.pieces_have, pieces);
            if (left_score != right_score) return descending(left_score, right_score);
            return upload_then_wait(left, right);
        },
    }
}

fn upload_then_wait(left: Peer, right: Peer) std.math.Order {
    const left_upload = effective_upload(left);
    const right_upload = effective_upload(right);
    if (left_upload != right_upload) return descending(left_upload, right_upload);
    return std.math.order(left.last_unchoke_ms, right.last_unchoke_ms);
}

fn descending(left: u64, right: u64) std.math.Order {
    return std.math.order(right, left);
}

pub fn anti_leech_score(pieces_have: u32, piece_count: u32) u64 {
    if (piece_count == 0) return 0;
    const half: i64 = piece_count / 2;
    const distance = @abs((@as(i64, pieces_have) - half) * 2000);
    return distance / piece_count;
}

pub const Shared = struct {
    mutex: Io.Mutex = .init,
    choker: Choker = Choker.default,
    settings_live: ?swarm_settings.Subscription = null,
    limits: ?*const torrent_limits.Limits = null,

    pub fn reset(self: *Shared, config: Config, seed: u64) Error!void {
        try self.choker.reset(config, seed);
        self.mutex = .init;
        self.settings_live = null;
        self.limits = null;
    }

    fn apply_live(self: *Shared, io: Io) Error!void {
        self.choker.set_uploads_cap(torrent_limits.uploads_cap(self.limits));
        const subscription = if (self.settings_live) |*live| live else return;
        const values = subscription.poll(io) orelse return;
        if (subscription.fields.choking) try self.choker.reconfigure(values.choking);
    }

    pub fn reconfigure(self: *Shared, io: Io, config: Config) !void {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        try self.choker.reconfigure(config);
    }

    pub fn disconnect(self: *Shared, io: Io, slot: usize) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!self.choker.connected(slot)) return;
        self.choker.disconnect(slot, .{
            .now_ms = clock_ms(io, self.choker.clock_ms),
            .seeding = true,
        }) catch {};
    }

    pub const Observation = struct {
        slot: usize,
        interested: bool,
        seeding: bool,
        uploaded_bytes: u64 = 0,
        downloaded_bytes: u64 = 0,
        pieces_have: ?u32 = null,
        piece_count: u32 = 0,
        piece_length_bytes: u32 = 0,
    };

    pub fn next_round_ms(self: *Shared, io: Io) u64 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const choker = &self.choker;
        const unchoke_ms = choker.next_unchoke_ms orelse choker.clock_ms;
        const optimistic_ms = choker.next_optimistic_ms orelse choker.clock_ms;
        return @min(unchoke_ms, optimistic_ms);
    }

    pub fn decide(self: *Shared, io: Io, observation: Observation) !bool {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        try self.apply_live(io);
        const choker = &self.choker;
        const round: Round = .{
            .now_ms = clock_ms(io, choker.clock_ms),
            .seeding = observation.seeding,
            .piece_count = observation.piece_count,
            .piece_length_bytes = observation.piece_length_bytes,
        };
        if (!choker.connected(observation.slot)) try choker.connect(observation.slot, round.now_ms);
        try choker.record_upload(observation.slot, observation.uploaded_bytes);
        try choker.record_download(observation.slot, observation.downloaded_bytes);
        if (observation.pieces_have) |count| try choker.set_pieces(observation.slot, count);
        try choker.set_interested(observation.slot, observation.interested, round);
        _ = try choker.tick(round);
        return choker.unchoked(observation.slot);
    }
};

fn clock_ms(io: Io, floor_ms: u64) u64 {
    const now = Io.Clock.awake.now(io).toMilliseconds();
    return @max(floor_ms, @as(u64, @intCast(@max(now, 0))));
}

const test_round_ms = unchoke_interval_ms_default;

fn test_choker(config: Config, peers: usize) !Choker {
    var choker = try Choker.init(config, 0x5eed);
    for (0..peers) |slot| try choker.connect(slot, 0);
    return choker;
}

fn downloading(now_ms: u64) Round {
    return .{ .now_ms = now_ms, .seeding = false };
}

fn seeding(now_ms: u64) Round {
    return .{ .now_ms = now_ms, .seeding = true, .piece_count = 100, .piece_length_bytes = 16384 };
}

test "choker: default eight slots preemptively unchoke interested peers and choke on loss" {
    var choker = try test_choker(.{}, 2);
    try choker.set_interested(0, true, downloading(0));
    try std.testing.expect(choker.unchoked(0));
    try choker.set_interested(1, true, downloading(0));
    try std.testing.expect(choker.unchoked(1));
    _ = try choker.tick(downloading(0));
    try std.testing.expect(choker.unchoked(0) and choker.unchoked(1));
    try choker.set_interested(0, false, downloading(1));
    try std.testing.expect(!choker.unchoked(0) and choker.unchoked(1));
    try std.testing.expectEqual(@as(u32, 7), choker.slots.regular);
    try std.testing.expectEqual(@as(u32, 1), choker.slots.optimistic);
}

test "choker: a live uploads cap narrows unchoke slots and lifting it restores the config" {
    var choker = try test_choker(.{ .unchoke_slots_limit = 4 }, 6);
    for (0..6) |slot| try choker.set_interested(slot, true, downloading(0));
    _ = try choker.tick(downloading(0));
    try std.testing.expectEqual(@as(u32, 4), choker.unchoked_count());
    choker.set_uploads_cap(1);
    _ = try choker.tick(downloading(1));
    try std.testing.expectEqual(@as(u32, 1), choker.unchoked_count());
    try choker.reconfigure(.{ .unchoke_slots_limit = 5 });
    try std.testing.expectEqual(@as(?u16, 1), choker.config.unchoke_slots_limit);
    choker.set_uploads_cap(null);
    try std.testing.expectEqual(@as(?u16, 5), choker.config.unchoke_slots_limit);
    _ = try choker.tick(downloading(2));
    try std.testing.expectEqual(@as(u32, 5), choker.unchoked_count());
}

test "choker: fixed slots keep the best reciprocating downloaders each fifteen seconds" {
    var choker = try test_choker(.{ .unchoke_slots_limit = 3 }, 6);
    for (0..6) |slot| try choker.set_interested(slot, true, downloading(0));
    _ = try choker.tick(downloading(0));
    try std.testing.expectEqual(@as(u32, 3), choker.unchoked_count());
    for (0..6) |slot| try choker.record_download(slot, (slot + 1) * 1000);
    try std.testing.expect(!try choker.tick(downloading(test_round_ms - 1)));
    try std.testing.expect(try choker.tick(downloading(test_round_ms)));
    try std.testing.expect(choker.unchoked(5) and choker.unchoked(4));
    var regular: u32 = 0;
    for (0..6) |slot| regular += @intFromBool(choker.unchoked(slot) and !choker.optimistic(slot));
    try std.testing.expectEqual(@as(u32, 2), regular);
    try std.testing.expectEqual(@as(u32, 3), choker.unchoked_count());
}

test "choker: optimistic unchoke rotates every thirty seconds among choked interested peers" {
    var choker = try test_choker(.{ .unchoke_slots_limit = 2 }, 5);
    for (0..5) |slot| try choker.set_interested(slot, true, downloading(0));
    var seen: [5]bool = @splat(false);
    var now_ms: u64 = 0;
    for (0..40) |_| {
        _ = try choker.tick(downloading(now_ms));
        var optimistic_count: u32 = 0;
        for (0..5) |slot| {
            if (!choker.optimistic(slot)) continue;
            optimistic_count += 1;
            seen[slot] = true;
            try std.testing.expect(slot != 0);
        }
        try std.testing.expectEqual(@as(u32, 1), optimistic_count);
        try choker.record_download(0, 1_000_000);
        now_ms += optimistic_interval_ms_default;
    }
    try std.testing.expect(choker.unchoked(0));
    for (seen[1..]) |value| try std.testing.expect(value);
}

test "choker: newly connected peers receive three times the optimistic weight" {
    var new_wins: u32 = 0;
    const trials = 3000;
    for (0..trials) |trial| {
        var choker = try Choker.init(.{ .unchoke_slots_limit = 1 }, trial);
        try choker.connect(0, 0);
        try choker.connect(1, 0);
        try choker.set_interested(0, true, downloading(0));
        try choker.set_interested(1, true, downloading(0));
        choker.peers[0].ever_optimistic = true;
        choker.peers[0].choked = true;
        choker.peers[1].choked = true;
        _ = try choker.tick(downloading(0));
        new_wins += @intFromBool(choker.optimistic(1));
    }
    try std.testing.expect(new_wins > trials * 70 / 100 and new_wins < trials * 80 / 100);
}

test "choker: rate based slots grow with upload rate thresholds" {
    var choker = try test_choker(.{ .algorithm = .rate_based }, 4);
    try std.testing.expectEqual(@as(u32, 0), choker.slots.regular);
    for (0..4) |slot| try choker.set_interested(slot, true, seeding(0));
    _ = try choker.tick(seeding(0));
    const window_s = test_round_ms / 1000;
    try choker.record_upload(0, 9000 * window_s);
    try choker.record_upload(1, 4000 * window_s);
    try choker.record_upload(2, 2000 * window_s);
    _ = try choker.tick(seeding(test_round_ms));
    try std.testing.expectEqual(@as(u32, 3), choker.slots.regular + choker.slots.optimistic);
    try std.testing.expectEqual(@as(u32, 1), choker.slots.optimistic);
}

test "choker: round robin seeding rotates a peer whose upload quota is complete" {
    var choker = try test_choker(.{ .unchoke_slots_limit = 2, .optimistic_slots = 1 }, 3);
    for (0..3) |slot| try choker.set_interested(slot, true, seeding(0));
    _ = try choker.tick(seeding(0));
    var regular_slot: ?usize = null;
    for (0..3) |slot| {
        if (choker.unchoked(slot) and !choker.optimistic(slot)) regular_slot = slot;
    }
    const first = regular_slot orelse return error.TestUnexpectedResult;
    try choker.record_upload(first, 16384 * 21);
    choker.next_optimistic_ms = std.math.maxInt(u64);
    _ = try choker.tick(seeding(test_round_ms));
    try std.testing.expect(!choker.unchoked(first) or choker.optimistic(first));
}

test "choker: fastest upload and anti leech seed algorithms order candidates" {
    var fastest = try test_choker(.{
        .unchoke_slots_limit = 2,
        .optimistic_slots = 1,
        .seed_algorithm = .fastest_upload,
    }, 3);
    for (0..3) |slot| try fastest.set_interested(slot, true, seeding(0));
    for (0..3) |slot| fastest.peers[slot].choked = false;
    fastest.peers[0].optimistic = false;
    try fastest.record_upload(2, 50000);
    fastest.next_optimistic_ms = std.math.maxInt(u64);
    _ = try fastest.tick(seeding(test_round_ms));
    try std.testing.expect(fastest.unchoked(2));
    try std.testing.expectEqual(@as(u32, 1), fastest.unchoked_count());
    var leech = try test_choker(.{
        .unchoke_slots_limit = 2,
        .optimistic_slots = 1,
        .seed_algorithm = .anti_leech,
    }, 3);
    for (0..3) |slot| try leech.set_interested(slot, true, seeding(0));
    try leech.set_pieces(0, 50);
    try leech.set_pieces(1, 98);
    try leech.set_pieces(2, 40);
    leech.next_optimistic_ms = std.math.maxInt(u64);
    _ = try leech.tick(seeding(0));
    try std.testing.expect(leech.unchoked(1));
    try std.testing.expectEqual(@as(u64, 960), anti_leech_score(@as(u32, 2), 100));
    try std.testing.expectEqual(@as(u64, 0), anti_leech_score(@as(u32, 50), 100));
}

test "choker: unlimited slots and hostile slot or clock input fail explicitly" {
    var choker = try test_choker(.{ .unchoke_slots_limit = null }, 3);
    for (0..3) |slot| try choker.set_interested(slot, true, downloading(5));
    _ = try choker.tick(downloading(5));
    try std.testing.expectEqual(@as(u32, 3), choker.unchoked_count());
    try std.testing.expectError(error.ClockWentBackwards, choker.tick(downloading(4)));
    try std.testing.expectError(error.InvalidPeerSlot, choker.connect(peers_max, 5));
    try std.testing.expectError(error.PeerSlotBusy, choker.connect(0, 5));
    try std.testing.expectError(error.PeerSlotIdle, choker.record_upload(4, 1));
    try std.testing.expectError(error.InvalidChokerConfig, Choker.init(.{
        .unchoke_interval_ms = 0,
    }, 0));
    try std.testing.expectError(error.InvalidChokerConfig, Choker.init(.{
        .unchoke_slots_limit = peers_max + 1,
    }, 0));
    try choker.disconnect(0, downloading(6));
    try std.testing.expect(!choker.unchoked(0));
    try std.testing.expect(!choker.unchoked(peers_max + 7));
}

test "choker: reconfigure keeps peers and reruns the regular round immediately" {
    var choker = try test_choker(.{ .unchoke_slots_limit = 2, .optimistic_slots = 1 }, 3);
    choker.next_optimistic_ms = std.math.maxInt(u64);
    for (0..3) |slot| try choker.set_interested(slot, true, downloading(0));
    _ = try choker.tick(downloading(0));
    try std.testing.expectEqual(@as(u32, 1), choker.unchoked_count());
    try choker.reconfigure(.{
        .unchoke_slots_limit = 4,
        .optimistic_slots = 1,
        .optimistic_interval_ms = 5000,
    });
    try std.testing.expectEqual(@as(?u64, 5000), choker.next_optimistic_ms);
    try std.testing.expect(try choker.tick(downloading(1)));
    try std.testing.expectEqual(@as(u32, 3), choker.unchoked_count());
    try std.testing.expectError(
        error.InvalidChokerConfig,
        choker.reconfigure(.{ .unchoke_interval_ms = 0 }),
    );
    try std.testing.expectEqual(@as(u32, 3), choker.unchoked_count());
}

test "choker: zero slots never unchoke and disconnect frees a regular slot" {
    var none = try test_choker(.{ .unchoke_slots_limit = 0 }, 2);
    try none.set_interested(0, true, downloading(0));
    _ = try none.tick(downloading(0));
    try std.testing.expectEqual(@as(u32, 0), none.unchoked_count());
    var choker = try test_choker(.{ .unchoke_slots_limit = 2, .optimistic_slots = 1 }, 3);
    choker.next_optimistic_ms = std.math.maxInt(u64);
    for (0..3) |slot| try choker.set_interested(slot, true, downloading(0));
    try std.testing.expect(choker.unchoked(0) and !choker.unchoked(1));
    try choker.disconnect(0, downloading(1));
    try std.testing.expect(choker.unchoked(1));
}

test "choker: seeded simulation keeps unchoked peers within configured slots" {
    var random_state: u64 = 0xc40c3;
    var choker = try Choker.init(.{ .unchoke_slots_limit = 4 }, 9);
    var now_ms: u64 = 0;
    for (0..2000) |_| {
        random_state = random_state *% 6364136223846793005 +% 1442695040888963407;
        const slot: usize = @intCast((random_state >> 33) % 16);
        const action = (random_state >> 20) % 5;
        now_ms += (random_state >> 40) % 4000;
        const round = downloading(now_ms);
        if (!choker.connected(slot)) {
            try choker.connect(slot, now_ms);
        } else switch (action) {
            0 => try choker.disconnect(slot, round),
            1 => try choker.set_interested(slot, !choker.peers[slot].interested, round),
            2 => try choker.record_download(slot, random_state % 100000),
            else => _ = try choker.tick(round),
        }
        try std.testing.expect(choker.unchoked_count() <= 4);
        for (choker.used()) |peer| {
            if (peer.connected and !peer.choked) try std.testing.expect(peer.interested);
        }
    }
}

test "choker: peer records are claimed in slot order and reset keeps them unclaimed" {
    var choker = try Choker.init(.{ .unchoke_slots_limit = 2 }, 7);
    try std.testing.expectEqual(@as(u16, 0), choker.peers_used);
    try std.testing.expect(!choker.connected(5));
    try std.testing.expectError(error.PeerSlotIdle, choker.record_upload(5, 1));
    try std.testing.expectEqual(@as(u16, 0), choker.peers_used);
    try choker.connect(5, 0);
    try std.testing.expectEqual(@as(u16, 6), choker.peers_used);
    for (choker.used()[0..5]) |peer| try std.testing.expect(!peer.connected and peer.choked);
    try std.testing.expect(choker.connected(5));
    try std.testing.expectError(error.InvalidPeerSlot, choker.connect(peers_max, 0));
    try choker.reset(.{ .unchoke_slots_limit = 3 }, 9);
    try std.testing.expectEqual(@as(u16, 0), choker.peers_used);
    try std.testing.expect(!choker.connected(5));
    try std.testing.expectEqual(@as(u64, 9), choker.random_state);
}

test "choker shared: concurrent connections decide under one clock and release slots" {
    const io = testing_io;
    var shared: Shared = .{};
    try shared.reset(.{ .unchoke_slots_limit = 2, .optimistic_slots = 1 }, 3);
    shared.choker.next_optimistic_ms = std.math.maxInt(u64);
    const base: Shared.Observation = .{ .slot = 0, .interested = true, .seeding = true };
    try std.testing.expect(try shared.decide(io, base));
    var second = base;
    second.slot = 1;
    try std.testing.expect(!try shared.decide(io, second));
    shared.disconnect(io, 0);
    try std.testing.expect(try shared.decide(io, second));
    try std.testing.expectError(error.InvalidPeerSlot, shared.decide(io, .{
        .slot = peers_max,
        .interested = true,
        .seeding = true,
    }));
}
