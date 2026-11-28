const std = @import("std");
const quota = @import("server_quota.zig");
const server_store = @import("server_store.zig");
const item_store = @import("item_store.zig");
const torrents = @import("torrents.zig");
const sampling = @import("sample_infohashes.zig");
const routing = @import("routing_table.zig");
const candidates = @import("candidates.zig");

pub const upload_rate_limit_default: u32 = 8000;
pub const upload_burst_ms = 1000;
pub const item_lifetime_s_default: u32 = item_store.item_ttl_ms / std.time.ms_per_s;
pub const max_peers_default: u32 = 500;
pub const block_timeout_s_default: u32 = 300;
pub const block_timeout_s_max: u32 = 86400;
pub const Settings = struct {
    upload_rate_limit: u32 = upload_rate_limit_default,
    max_peers_reply: u16 = 100,
    max_torrents: u16 = server_store.peers_max,
    max_dht_items: u16 = item_store.items_max,
    block_ratelimit: u32 = quota.source_settings.packets_per_second,
    packets_per_second_max: u32 = quota.global_settings.packets_per_second,
    announce_interval_ms: u32 = torrents.announce_interval_ms_default,
    item_lifetime_s: u32 = item_lifetime_s_default,
    sample_interval_s: u32 = sampling.interval_s_default,
    sample_count_max: u32 = sampling.samples_max,
    max_peers: u32 = max_peers_default,
    max_fail_count: u8 = routing.fail_count_default,
    search_branching: u8 = candidates.queries_in_flight_max,
    restrict_routing_ips: bool = true,
    enforce_node_id: bool = true,
    block_timeout_s: u32 = block_timeout_s_default,
    ignore_dark_internet: bool = true,
    prefer_verified_node_ids: bool = true,

    pub fn validate(self: Settings) !void {
        if (self.max_fail_count == 0) return error.InvalidDhtSettings;
        if (self.search_branching == 0 or self.search_branching > candidates.nodes_max)
            return error.InvalidDhtSettings;
        if (self.max_peers_reply == 0) return error.InvalidDhtSettings;
        if (self.sample_interval_s > sampling.interval_s_max) return error.InvalidDhtSettings;
        if (self.max_peers == 0) return error.InvalidDhtSettings;
        if (self.block_timeout_s > block_timeout_s_max) return error.InvalidDhtSettings;
        if (self.max_torrents == 0 or self.max_torrents > server_store.peers_max)
            return error.InvalidDhtSettings;
        if (self.max_dht_items == 0 or self.max_dht_items > item_store.items_max)
            return error.InvalidDhtSettings;
        if (self.announce_interval_ms < torrents.announce_interval_ms_min)
            return error.InvalidDhtSettings;
        try self.limits().validate();
    }

    pub fn routing_policy(self: Settings) routing.Policy {
        return .{
            .fail_count_max = self.max_fail_count,
            .restrict_ips = self.restrict_routing_ips,
            .enforce_node_id = self.enforce_node_id,
            .prefer_verified = self.prefer_verified_node_ids,
        };
    }

    pub fn item_lifetime_ms(self: Settings) u64 {
        if (self.item_lifetime_s == 0) return std.math.maxInt(u64);
        return @as(u64, self.item_lifetime_s) * std.time.ms_per_s;
    }

    pub fn samples_limit(self: Settings) u8 {
        return @intCast(@min(self.sample_count_max, sampling.samples_max));
    }

    pub fn peers_per_hash_limit(self: Settings) u8 {
        return @intCast(@min(self.max_peers, server_store.peers_per_hash_max));
    }

    pub fn limits(self: Settings) quota.Limits {
        return .{
            .global = .{
                .packets_per_second = self.packets_per_second_max,
                .burst_packets = self.packets_per_second_max *| 2,
            },
            .source = .{
                .packets_per_second = self.block_ratelimit,
                .burst_packets = self.block_ratelimit *| 2,
            },
            .block_timeout_ms = @as(u64, self.block_timeout_s) * std.time.ms_per_s,
        };
    }
};

pub const Upload = struct {
    rate_bytes_per_s: u32,
    credit_bytes: u64,
    updated_ms: u64,

    pub fn init(rate_bytes_per_s: u32, now_ms: u64) Upload {
        return .{
            .rate_bytes_per_s = rate_bytes_per_s,
            .credit_bytes = capacity(rate_bytes_per_s),
            .updated_ms = now_ms,
        };
    }

    pub fn admit(self: *Upload, bytes: usize, now_ms: u64) bool {
        if (self.rate_bytes_per_s == 0) return true;
        if (now_ms > self.updated_ms) {
            const elapsed_ms = @min(now_ms - self.updated_ms, upload_burst_ms);
            const refill = elapsed_ms * self.rate_bytes_per_s / std.time.ms_per_s;
            self.credit_bytes = @min(capacity(self.rate_bytes_per_s), self.credit_bytes + refill);
            self.updated_ms = now_ms;
        }
        if (self.credit_bytes < bytes) return false;
        self.credit_bytes -= bytes;
        return true;
    }

    fn capacity(rate_bytes_per_s: u32) u64 {
        return @as(u64, rate_bytes_per_s) * upload_burst_ms / std.time.ms_per_s;
    }
};

test "DHT settings: libtorrent limits validate against fixed capacities" {
    try (Settings{}).validate();
    try std.testing.expectError(error.InvalidDhtSettings, (Settings{
        .max_torrents = server_store.peers_max + 1,
    }).validate());
    try std.testing.expectError(error.InvalidDhtSettings, (Settings{
        .max_dht_items = 0,
    }).validate());
    try std.testing.expectError(error.InvalidDhtSettings, (Settings{
        .announce_interval_ms = 1,
    }).validate());
    try std.testing.expectError(error.InvalidDhtRateLimit, (Settings{
        .block_ratelimit = 0,
    }).validate());
}

test "DHT upload rate limit: bytes per second bucket refills and zero is unlimited" {
    var upload: Upload = .init(1000, 0);
    try std.testing.expect(upload.admit(600, 0));
    try std.testing.expect(!upload.admit(600, 0));
    try std.testing.expect(!upload.admit(600, 199));
    try std.testing.expect(upload.admit(600, 200));
    try std.testing.expect(upload.admit(1000, 1_000_000));
    try std.testing.expect(!upload.admit(1, 1_000_000));
    var unlimited: Upload = .init(0, 0);
    try std.testing.expect(unlimited.admit(std.math.maxInt(u32), 0));
}
