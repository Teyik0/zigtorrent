const std = @import("std");
const message = @import("message.zig");
const Address = std.Io.net.IpAddress;

pub const sources_max = 64;
pub const source_idle_ms_max = 30000;
pub const Settings = struct { packets_per_second: u32, burst_packets: u32 };
pub const global_settings: Settings = .{ .packets_per_second = 64, .burst_packets = 128 };
pub const source_settings: Settings = .{ .packets_per_second = 16, .burst_packets = 32 };
pub const Limits = struct {
    global: Settings = global_settings,
    source: Settings = source_settings,
    block_timeout_ms: u64 = 0,

    pub fn validate(self: Limits) !void {
        for ([_]Settings{ self.global, self.source }) |settings| {
            if (settings.packets_per_second == 0 or settings.packets_per_second > 1_000_000)
                return error.InvalidDhtRateLimit;
            if (settings.burst_packets < 1 or settings.burst_packets > 1_000_000)
                return error.InvalidDhtRateLimit;
        }
    }
};
pub const Snapshot = struct {
    admitted: u64 = 0,
    global_denied: u64 = 0,
    source_denied: u64 = 0,
    sources_full: u64 = 0,
};

const Bucket = struct {
    credit_milli: u32 = 0,
    updated_ms: u64 = 0,

    fn init(now_ms: u64, settings: Settings) Bucket {
        return .{ .credit_milli = settings.burst_packets * 1000, .updated_ms = now_ms };
    }

    fn refill(self: *Bucket, now_ms: u64, settings: Settings) void {
        const capacity: u64 = @as(u64, settings.burst_packets) * 1000;
        const elapsed_ms_max = (capacity + settings.packets_per_second - 1) /
            settings.packets_per_second;
        const elapsed_ms: u64 = @min(now_ms - self.updated_ms, elapsed_ms_max);
        const credit = @min(capacity, self.credit_milli + elapsed_ms * settings.packets_per_second);
        self.credit_milli = @intCast(credit);
        self.updated_ms = now_ms;
    }
};

const Source = struct {
    address: Address = undefined,
    bucket: Bucket = .{},
    last_ms: u64 = 0,
    blocked_until_ms: u64 = 0,
    active: bool = false,
};

pub const Quota = struct {
    sources: [sources_max]Source = @splat(.{}),
    global: Bucket,
    now_ms: u64,
    limits: Limits = .{},
    snapshot: Snapshot = .{},

    pub fn init(now_ms: u64) Quota {
        return init_limited(now_ms, .{});
    }

    pub fn init_limited(now_ms: u64, limits: Limits) Quota {
        return .{ .global = .init(now_ms, limits.global), .now_ms = now_ms, .limits = limits };
    }

    pub fn admit(self: *Quota, address: Address, now_ms: u64) !bool {
        try message.validate_address(address);
        if (now_ms < self.now_ms) return error.DhtClockBackwards;
        self.now_ms = now_ms;
        self.global.refill(now_ms, self.limits.global);
        if (self.global.credit_milli < 1000) {
            self.snapshot.global_denied +|= 1;
            return false;
        }
        var key = address;
        key.setPort(0);
        const index = self.find(key, now_ms) orelse {
            self.snapshot.sources_full +|= 1;
            return false;
        };
        const source = &self.sources[index];
        source.last_ms = now_ms;
        if (now_ms < source.blocked_until_ms) {
            self.snapshot.source_denied +|= 1;
            return false;
        }
        source.bucket.refill(now_ms, self.limits.source);
        if (source.bucket.credit_milli < 1000) {
            self.snapshot.source_denied +|= 1;
            source.blocked_until_ms = now_ms +| self.limits.block_timeout_ms;
            return false;
        }
        source.bucket.credit_milli -= 1000;
        self.global.credit_milli -= 1000;
        self.snapshot.admitted +|= 1;
        return true;
    }

    fn find(self: *Quota, key: Address, now_ms: u64) ?usize {
        var available: ?usize = null;
        for (&self.sources, 0..) |*source, index| {
            if (source.active and source.address.eql(&key)) return index;
            const idle = now_ms - source.last_ms >= source_idle_ms_max and
                now_ms >= source.blocked_until_ms;
            if (!source.active or idle) {
                if (available == null) available = index;
            }
        }
        const index = available orelse return null;
        self.sources[index] = .{
            .address = key,
            .bucket = .init(now_ms, self.limits.source),
            .last_ms = now_ms,
            .active = true,
        };
        return index;
    }
};

fn test_address(index: u8) Address {
    return .{ .ip4 = .{ .bytes = .{ 127, 0, 0, index }, .port = 6881 } };
}

test "DHT server quota: source ports share one budget and another IP retains credit" {
    var quota: Quota = .init(0);
    var first = test_address(1);
    for (0..source_settings.burst_packets) |port| {
        first.setPort(@intCast(1000 + port));
        try std.testing.expect(try quota.admit(first, 0));
    }
    try std.testing.expect(!try quota.admit(first, 0));
    try std.testing.expect(try quota.admit(test_address(2), 0));
    try std.testing.expectEqual(@as(u64, 1), quota.snapshot.source_denied);
    try std.testing.expectEqual(@as(u64, 33), quota.snapshot.admitted);
}

test "DHT server quota: fractional refill preserves the declared source rate" {
    var quota: Quota = .init(0);
    for (0..source_settings.burst_packets) |_| {
        try std.testing.expect(try quota.admit(test_address(1), 0));
    }
    try std.testing.expect(!try quota.admit(test_address(1), 62));
    try std.testing.expect(try quota.admit(test_address(1), 63));
    try std.testing.expect(!try quota.admit(test_address(1), 63));
    for (0..16) |_| try std.testing.expect(try quota.admit(test_address(1), 1063));
    try std.testing.expect(!try quota.admit(test_address(1), 1063));
}

test "DHT server quota: global burst rate and large elapsed time remain bounded" {
    var quota: Quota = .init(0);
    for (1..5) |index| {
        for (0..source_settings.burst_packets) |_| {
            try std.testing.expect(try quota.admit(test_address(@intCast(index)), 0));
        }
    }
    try std.testing.expect(!try quota.admit(test_address(5), 0));
    try std.testing.expect(!try quota.admit(test_address(5), 15));
    try std.testing.expect(try quota.admit(test_address(5), 16));
    try std.testing.expect(try quota.admit(test_address(5), std.math.maxInt(u64)));
    try std.testing.expect(quota.global.credit_milli <= global_settings.burst_packets * 1000);
}

test "DHT server quota: source saturation recovers only after a bounded idle expiry" {
    var quota: Quota = .init(0);
    for (1..sources_max + 1) |index| {
        try std.testing.expect(try quota.admit(test_address(@intCast(index)), 0));
    }
    try std.testing.expect(!try quota.admit(test_address(65), 0));
    try std.testing.expectEqual(@as(u64, 1), quota.snapshot.sources_full);
    try std.testing.expect(!try quota.admit(test_address(65), source_idle_ms_max - 1));
    try std.testing.expect(try quota.admit(test_address(65), source_idle_ms_max));
}

test "DHT server quota: backwards time and invalid addresses preserve admission state" {
    var quota: Quota = .init(1000);
    try std.testing.expect(try quota.admit(test_address(1), 1000));
    const credit = quota.global.credit_milli;
    try std.testing.expectError(error.DhtClockBackwards, quota.admit(test_address(2), 999));
    try std.testing.expectEqual(credit, quota.global.credit_milli);
    try std.testing.expectEqual(@as(u64, 1000), quota.now_ms);
    var invalid = test_address(1);
    invalid.setPort(0);
    try std.testing.expectError(error.InvalidPort, quota.admit(invalid, 1001));
    try std.testing.expectEqual(@as(u64, 1000), quota.now_ms);
    try std.testing.expect(try quota.admit(test_address(2), 1000));
}

test "DHT server quota: IPv4 and IPv6 source keys remain distinct" {
    var quota: Quota = .init(0);
    const ipv6: Address = .{ .ip6 = .loopback(6881) };
    for (0..source_settings.burst_packets) |_| {
        try std.testing.expect(try quota.admit(test_address(1), 0));
        try std.testing.expect(try quota.admit(ipv6, 0));
    }
    try std.testing.expect(!try quota.admit(test_address(1), 0));
    try std.testing.expect(!try quota.admit(ipv6, 0));
}

test "DHT server quota: runtime limits admit configured bursts and reject zero rates" {
    var quota: Quota = .init_limited(0, .{
        .global = .{ .packets_per_second = 4, .burst_packets = 3 },
        .source = .{ .packets_per_second = 1000, .burst_packets = 1000 },
    });
    for (0..3) |_| try std.testing.expect(try quota.admit(test_address(1), 0));
    try std.testing.expect(!try quota.admit(test_address(2), 0));
    try std.testing.expect(try quota.admit(test_address(2), 250));
    const invalid: Limits = .{ .source = .{ .packets_per_second = 0, .burst_packets = 1 } };
    try std.testing.expectError(error.InvalidDhtRateLimit, invalid.validate());
    try (Limits{}).validate();
}

test "DHT server quota: deterministic hostile source churn never grows state or credit" {
    try std.testing.fuzz({}, fuzz_quota, .{});
}

fn fuzz_quota(_: void, smith: *std.testing.Smith) !void {
    var quota: Quota = .init(0);
    var now_ms: u64 = 0;
    for (0..128) |_| {
        now_ms += smith.index(1001);
        const source = test_address(@intCast(1 + smith.index(200)));
        _ = try quota.admit(source, now_ms);
        try std.testing.expect(quota.global.credit_milli <= global_settings.burst_packets * 1000);
        for (quota.sources) |entry| {
            if (!entry.active) continue;
            try std.testing.expect(
                entry.bucket.credit_milli <= source_settings.burst_packets * 1000,
            );
            try std.testing.expect(entry.bucket.updated_ms <= now_ms);
        }
    }
}

test "DHT server quota: dht_block_timeout keeps a flooding source blocked" {
    var quota: Quota = .init_limited(0, .{ .block_timeout_ms = 300_000 });
    for (0..source_settings.burst_packets) |_| {
        try std.testing.expect(try quota.admit(test_address(9), 0));
    }
    try std.testing.expect(!try quota.admit(test_address(9), 0));
    try std.testing.expect(!try quota.admit(test_address(9), 299_999));
    try std.testing.expect(try quota.admit(test_address(9), 300_000));
}
