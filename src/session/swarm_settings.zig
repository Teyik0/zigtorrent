const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const choker = @import("choker.zig");
const request_window = @import("../peer/request_window.zig");

pub const interval_s_max: u32 = std.math.maxInt(u32) / std.time.ms_per_s;
pub const peer_connect_timeout_s_max: u32 = 60;
pub const peer_connect_timeout_s_default: u32 = 3;
pub const connections_limit_default: u32 = 200;
pub const max_out_request_queue_default: u32 = request_window.queue_depth_default;
pub const share_mode_target_default: u32 = 3;

pub const PeerTimeouts = struct {
    handshake_ms: u32 = 0,
    request_ms: u32 = 0,
    piece_ms: u32 = 0,
    peer_ms: u32 = 0,
    inactivity_ms: u32 = 0,

    pub fn fallback(selected_ms: u32, budget_ms: u32) u32 {
        return if (selected_ms == 0) budget_ms else selected_ms;
    }
};

pub const LiveValues = struct {
    choking: choker.Config = .{},
    request_queue_time_ms: u32 = request_window.request_queue_time_ms_default,
    max_out_request_queue: u32 = request_window.queue_depth_default,
    send_redundant_have: bool = true,
    timeouts: PeerTimeouts = .{},
};

pub const LiveFields = packed struct(u8) {
    choking: bool = false,
    request_queue_time: bool = false,
    max_out_request_queue: bool = false,
    send_redundant_have: bool = false,
    timeouts: bool = false,
    reserved: u3 = 0,

    pub fn any(self: LiveFields) bool {
        return @as(u8, @bitCast(self)) != 0;
    }
};

pub const Live = struct {
    mutex: Io.Mutex = .init,
    generation: std.atomic.Value(u32) = .init(0),
    values: LiveValues = .{},

    pub fn publish(self: *Live, io: Io, values: LiveValues) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (std.meta.eql(self.values, values)) return;
        self.values = values;
        _ = self.generation.fetchAdd(1, .release);
    }

    pub fn read(self: *Live, io: Io) LiveValues {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        return self.values;
    }

    pub fn subscribe(self: *Live, fields: LiveFields) ?Subscription {
        if (!fields.any()) return null;
        return .{ .live = self, .fields = fields, .seen = self.generation.load(.acquire) };
    }
};

pub const Subscription = struct {
    live: *Live,
    fields: LiveFields,
    seen: u32,

    pub fn poll(self: *Subscription, io: Io) ?LiveValues {
        if (self.live.generation.load(.acquire) == self.seen) return null;
        self.live.mutex.lockUncancelable(io);
        defer self.live.mutex.unlock(io);
        self.seen = self.live.generation.load(.acquire);
        return self.live.values;
    }

    pub fn current(self: Subscription, io: Io, base: LiveValues) LiveValues {
        const values = self.live.read(io);
        return .{
            .choking = if (self.fields.choking) values.choking else base.choking,
            .request_queue_time_ms = if (self.fields.request_queue_time)
                values.request_queue_time_ms
            else
                base.request_queue_time_ms,
            .max_out_request_queue = if (self.fields.max_out_request_queue)
                values.max_out_request_queue
            else
                base.max_out_request_queue,
            .send_redundant_have = if (self.fields.send_redundant_have)
                values.send_redundant_have
            else
                base.send_redundant_have,
            .timeouts = if (self.fields.timeouts) values.timeouts else base.timeouts,
        };
    }
};

pub const Swarm = struct {
    unchoke_slots_limit: i32 = choker.unchoke_slots_default,
    num_optimistic_unchoke_slots: u32 = 0,
    unchoke_interval_s: u32 = choker.unchoke_interval_ms_default / std.time.ms_per_s,
    optimistic_unchoke_interval_s: u32 = choker.optimistic_interval_ms_default /
        std.time.ms_per_s,
    seeding_piece_quota: u32 = choker.seeding_piece_quota_default,
    choking_algorithm: choker.Algorithm = .fixed_slots,
    seed_choking_algorithm: choker.SeedAlgorithm = .round_robin,
    request_queue_time_s: u32 = request_window.request_queue_time_ms_default /
        std.time.ms_per_s,
    max_out_request_queue: u32 = max_out_request_queue_default,
    send_redundant_have: bool = true,
    connections_limit: u32 = connections_limit_default,
    peer_connect_timeout_s: u32 = peer_connect_timeout_s_default,
    share_mode_target: u32 = share_mode_target_default,

    pub fn validate(self: *const Swarm) !void {
        if (self.unchoke_slots_limit < -1) return error.InvalidSwarmSettings;
        for ([_]u32{
            self.unchoke_interval_s,
            self.optimistic_unchoke_interval_s,
            self.request_queue_time_s,
        }) |interval_s| {
            if (interval_s == 0 or interval_s > interval_s_max) return error.InvalidSwarmSettings;
        }
        if (self.seeding_piece_quota == 0) return error.InvalidSwarmSettings;
        if (self.max_out_request_queue == 0) return error.InvalidSwarmSettings;
        if (self.connections_limit == 0) return error.InvalidSwarmSettings;
        if (self.share_mode_target == 0) return error.InvalidSwarmSettings;
        if (self.peer_connect_timeout_s == 0 or
            self.peer_connect_timeout_s > peer_connect_timeout_s_max)
            return error.InvalidSwarmSettings;
    }

    pub fn choking(self: *const Swarm) choker.Config {
        const slots: ?u16 = if (self.unchoke_slots_limit < 0)
            null
        else
            @intCast(@min(self.unchoke_slots_limit, choker.peers_max));
        const optimistic = @min(self.num_optimistic_unchoke_slots, choker.peers_max);
        return .{
            .algorithm = self.choking_algorithm,
            .seed_algorithm = self.seed_choking_algorithm,
            .unchoke_slots_limit = slots,
            .optimistic_slots = @intCast(optimistic),
            .unchoke_interval_ms = self.unchoke_interval_s * std.time.ms_per_s,
            .optimistic_interval_ms = self.optimistic_unchoke_interval_s * std.time.ms_per_s,
            .seeding_piece_quota = self.seeding_piece_quota,
        };
    }

    pub fn live_values(self: *const Swarm) LiveValues {
        return .{
            .choking = self.choking(),
            .request_queue_time_ms = self.request_queue_time_s * std.time.ms_per_s,
            .max_out_request_queue = self.out_request_queue(),
            .send_redundant_have = self.send_redundant_have,
        };
    }

    pub fn live_fields(requested: anytype) LiveFields {
        const defaults: @TypeOf(requested) = .{};
        return .{
            .choking = std.meta.eql(requested.choking, defaults.choking),
            .request_queue_time = requested.request_queue_time_ms ==
                defaults.request_queue_time_ms,
            .max_out_request_queue = requested.max_out_request_queue ==
                defaults.max_out_request_queue,
            .send_redundant_have = requested.send_redundant_have ==
                defaults.send_redundant_have,
        };
    }

    pub fn custom_choking(self: *const Swarm) bool {
        return !std.meta.eql(self.choking(), choker.Config{});
    }

    pub fn out_request_queue(self: *const Swarm) u32 {
        return std.math.clamp(
            self.max_out_request_queue,
            request_window.queue_depth_min,
            request_window.queue_depth_max,
        );
    }

    pub fn peers_cap(self: *const Swarm, requested: u8) u8 {
        return @intCast(@max(1, @min(requested, self.connections_limit)));
    }

    pub fn tuning(self: *const Swarm, requested: anytype) @TypeOf(requested) {
        const defaults: @TypeOf(requested) = .{};
        var result = requested;
        if (std.meta.eql(requested.choking, defaults.choking)) result.choking = self.choking();
        if (requested.request_queue_time_ms == defaults.request_queue_time_ms)
            result.request_queue_time_ms = self.request_queue_time_s * std.time.ms_per_s;
        if (requested.max_out_request_queue == defaults.max_out_request_queue)
            result.max_out_request_queue = self.out_request_queue();
        if (requested.send_redundant_have == defaults.send_redundant_have)
            result.send_redundant_have = self.send_redundant_have;
        result.peers_max = self.peers_cap(requested.peers_max);
        return result;
    }

    pub fn peer_timeout_ms(self: *const Swarm, requested_ms: u32, default_ms: u32) u32 {
        if (requested_ms != default_ms) return requested_ms;
        return self.peer_connect_timeout_s * std.time.ms_per_s;
    }
};

pub const Rates = struct {
    upload_rate_limit: i32 = 0,
    download_rate_limit: i32 = 0,

    pub fn validate(self: *const Rates) !void {
        if (self.upload_rate_limit < 0 or self.download_rate_limit < 0)
            return error.InvalidRateLimit;
    }

    pub fn engine_limit(libtorrent_bytes_s: i32) i32 {
        return if (libtorrent_bytes_s == 0) -1 else libtorrent_bytes_s;
    }

    pub fn libtorrent_limit(engine_bytes_s: i32) i32 {
        if (engine_bytes_s < 0) return 0;
        return @max(engine_bytes_s, 1);
    }
};

pub const Transports = struct {
    enable_outgoing_utp: bool = true,
    enable_incoming_utp: bool = true,
    enable_outgoing_tcp: bool = true,
    enable_incoming_tcp: bool = true,
    enable_lsd: bool = true,
};

const TestTuning = struct {
    choking: choker.Config = .{},
    request_queue_time_ms: u32 = request_window.request_queue_time_ms_default,
    max_out_request_queue: u32 = request_window.queue_depth_default,
    send_redundant_have: bool = true,
    peers_max: u8 = 8,
};

test "swarm settings: libtorrent defaults reproduce the engine swarm defaults" {
    const settings: Swarm = .{};
    try settings.validate();
    const tuned = settings.tuning(TestTuning{});
    const defaults: TestTuning = .{};
    try std.testing.expect(std.meta.eql(defaults, tuned));
    try std.testing.expect(!settings.custom_choking());
    try std.testing.expectEqual(@as(u32, 3000), settings.peer_timeout_ms(3000, 3000));
}

test "swarm settings: session values reach tuning unless the torrent overrides them" {
    const settings: Swarm = .{
        .unchoke_slots_limit = -1,
        .num_optimistic_unchoke_slots = 2,
        .unchoke_interval_s = 5,
        .optimistic_unchoke_interval_s = 10,
        .seeding_piece_quota = 4,
        .choking_algorithm = .rate_based,
        .seed_choking_algorithm = .anti_leech,
        .request_queue_time_s = 7,
        .max_out_request_queue = 16,
        .send_redundant_have = false,
        .connections_limit = 3,
        .peer_connect_timeout_s = 9,
    };
    try settings.validate();
    const tuned = settings.tuning(TestTuning{});
    try std.testing.expectEqual(@as(?u16, null), tuned.choking.unchoke_slots_limit);
    try std.testing.expectEqual(@as(u16, 2), tuned.choking.optimistic_slots);
    try std.testing.expectEqual(@as(u32, 5000), tuned.choking.unchoke_interval_ms);
    try std.testing.expectEqual(@as(u32, 10000), tuned.choking.optimistic_interval_ms);
    try std.testing.expectEqual(choker.Algorithm.rate_based, tuned.choking.algorithm);
    try std.testing.expectEqual(choker.SeedAlgorithm.anti_leech, tuned.choking.seed_algorithm);
    try std.testing.expectEqual(@as(u32, 7000), tuned.request_queue_time_ms);
    try std.testing.expectEqual(@as(u32, 16), tuned.max_out_request_queue);
    try std.testing.expect(!tuned.send_redundant_have);
    try std.testing.expectEqual(@as(u8, 3), tuned.peers_max);
    try std.testing.expectEqual(@as(u32, 9000), settings.peer_timeout_ms(3000, 3000));
    try std.testing.expectEqual(@as(u32, 1200), settings.peer_timeout_ms(1200, 3000));
    const explicit = settings.tuning(TestTuning{ .request_queue_time_ms = 1000, .peers_max = 2 });
    try std.testing.expectEqual(@as(u32, 1000), explicit.request_queue_time_ms);
    try std.testing.expectEqual(@as(u8, 2), explicit.peers_max);
    try tuned.choking.validate();
}

test "swarm settings: live subscriptions observe each published change once" {
    var live: Live = .{};
    const io = testing_io;
    try std.testing.expect(live.subscribe(.{}) == null);
    var subscription = live.subscribe(.{ .choking = true }).?;
    try std.testing.expect(subscription.poll(io) == null);
    const settings: Swarm = .{ .unchoke_slots_limit = 2, .max_out_request_queue = 9 };
    live.publish(io, settings.live_values());
    const values = subscription.poll(io).?;
    try std.testing.expectEqual(@as(?u16, 2), values.choking.unchoke_slots_limit);
    try std.testing.expectEqual(@as(u32, 9), values.max_out_request_queue);
    try std.testing.expect(subscription.poll(io) == null);
    live.publish(io, settings.live_values());
    try std.testing.expect(subscription.poll(io) == null);
    const fields = Swarm.live_fields(TestTuning{ .request_queue_time_ms = 1000 });
    try std.testing.expect(fields.choking and !fields.request_queue_time);
    try std.testing.expect(fields.max_out_request_queue and fields.send_redundant_have);
}

test "swarm settings: out of range values are rejected and large ones are clamped" {
    try std.testing.expectError(error.InvalidSwarmSettings, (Swarm{
        .unchoke_slots_limit = -2,
    }).validate());
    try std.testing.expectError(error.InvalidSwarmSettings, (Swarm{
        .unchoke_interval_s = 0,
    }).validate());
    try std.testing.expectError(error.InvalidSwarmSettings, (Swarm{
        .peer_connect_timeout_s = 61,
    }).validate());
    const wide: Swarm = .{ .unchoke_slots_limit = 100_000, .max_out_request_queue = 1 };
    try std.testing.expectEqual(@as(?u16, choker.peers_max), wide.choking().unchoke_slots_limit);
    try std.testing.expectEqual(request_window.queue_depth_min, wide.out_request_queue());
    try std.testing.expectEqual(@as(i32, -1), Rates.engine_limit(0));
    try std.testing.expectEqual(@as(i32, 0), Rates.libtorrent_limit(-1));
    try std.testing.expectEqual(@as(i32, 1), Rates.libtorrent_limit(0));
}
