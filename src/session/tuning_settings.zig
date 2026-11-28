const std = @import("std");
const utp_connection = @import("../net/utp/connection.zig");
const utp_congestion = @import("../net/utp/congestion.zig");
const upload_rates = @import("upload_rates.zig");

pub const Range = struct { min: i64, max: i64 };

pub fn key_name(comptime field_name: []const u8) []const u8 {
    inline for (.{ "_ms", "_s", "_pct" }) |suffix| {
        if (comptime std.mem.endsWith(u8, field_name, suffix))
            return field_name[0 .. field_name.len - suffix.len];
    }
    return field_name;
}

pub fn validate_ranges(group: anytype) !void {
    const Group = @TypeOf(group.*);
    const info = @typeInfo(Group).@"struct";
    inline for (info.field_names, info.field_types) |field_name, FieldType| {
        if (FieldType == bool) continue;
        const range: Range = @field(Group.ranges, field_name);
        const value: i64 = @field(group.*, field_name);
        if (value < range.min or value > range.max) return error.InvalidSessionState;
    }
}

const resends_max = utp_connection.transmissions_max - 1;

pub const Utp = struct {
    utp_target_delay_ms: u32 = utp_congestion.target_delay_us / std.time.us_per_ms,
    utp_gain_factor: u32 = utp_congestion.gain_factor_default,
    utp_min_timeout_ms: u32 = utp_congestion.rto_us_min / std.time.us_per_ms,
    utp_syn_resends: u32 = utp_connection.resends_default,
    utp_fin_resends: u32 = utp_connection.resends_default,
    utp_num_resends: u32 = utp_connection.resends_default,
    utp_connect_timeout_ms: u32 = utp_connection.connect_timeout_us_default / std.time.us_per_ms,
    utp_loss_multiplier_pct: u32 = utp_congestion.loss_multiplier_pct_default,
    utp_cwnd_reduce_timer_ms: u32 = utp_congestion.cwnd_reduce_timer_us_default /
        std.time.us_per_ms,

    pub const ranges = .{
        .utp_target_delay_ms = Range{ .min = 1, .max = 60000 },
        .utp_gain_factor = Range{ .min = 1, .max = utp_congestion.window_bytes_max },
        .utp_min_timeout_ms = Range{ .min = 1, .max = 60000 },
        .utp_syn_resends = Range{ .min = 1, .max = resends_max },
        .utp_fin_resends = Range{ .min = 1, .max = resends_max },
        .utp_num_resends = Range{ .min = 1, .max = resends_max },
        .utp_connect_timeout_ms = Range{ .min = 1, .max = 60000 },
        .utp_loss_multiplier_pct = Range{ .min = 1, .max = 100 },
        .utp_cwnd_reduce_timer_ms = Range{ .min = 0, .max = 60000 },
    };

    pub fn tuning(self: *const Utp) utp_connection.Tuning {
        const us_per_ms = std.time.us_per_ms;
        return .{
            .congestion = .{
                .target_delay_us = self.utp_target_delay_ms * us_per_ms,
                .gain_factor = self.utp_gain_factor,
                .min_timeout_us = self.utp_min_timeout_ms * us_per_ms,
                .loss_multiplier_pct = @intCast(self.utp_loss_multiplier_pct),
                .cwnd_reduce_timer_us = self.utp_cwnd_reduce_timer_ms * us_per_ms,
            },
            .syn_resends = @intCast(self.utp_syn_resends),
            .fin_resends = @intCast(self.utp_fin_resends),
            .num_resends = @intCast(self.utp_num_resends),
            .connect_timeout_us = self.utp_connect_timeout_ms * us_per_ms,
        };
    }
};

pub const max_allowed_in_request_queue_default = 2000;
pub const urlseed_timeout_s_default = 3;
pub const urlseed_timeout_s_max = 60;

pub const max_web_seed_connections_default = 3;
pub const urlseed_wait_retry_s_default = 30;
pub const urlseed_wait_retry_s_max = 86400;
pub const web_seed_name_lookup_retry_s_default = 1800;

pub const Peer = struct {
    max_allowed_in_request_queue: u32 = max_allowed_in_request_queue_default,
    urlseed_timeout_s: u32 = urlseed_timeout_s_default,
    max_web_seed_connections: u32 = max_web_seed_connections_default,
    urlseed_wait_retry_s: u32 = urlseed_wait_retry_s_default,
    web_seed_name_lookup_retry_s: u32 = web_seed_name_lookup_retry_s_default,
    ban_web_seeds: bool = true,

    pub const ranges = .{
        .max_allowed_in_request_queue = Range{ .min = 1, .max = std.math.maxInt(i32) },
        .urlseed_timeout_s = Range{ .min = 1, .max = urlseed_timeout_s_max },
        .max_web_seed_connections = Range{ .min = 0, .max = std.math.maxInt(i32) },
        .urlseed_wait_retry_s = Range{ .min = 0, .max = urlseed_wait_retry_s_max },
        .web_seed_name_lookup_retry_s = Range{ .min = 0, .max = urlseed_wait_retry_s_max },
    };

    pub fn webseed_connections(self: *const Peer) u32 {
        return @min(self.max_web_seed_connections, 1);
    }

    pub fn upload_requests_max(self: *const Peer) u32 {
        return @min(self.max_allowed_in_request_queue, upload_rates.requests_max);
    }

    pub fn webseed_timeout_ms(self: *const Peer) u32 {
        return self.urlseed_timeout_s * std.time.ms_per_s;
    }
};

test "tuning settings: keys drop unit suffixes and defaults reproduce the engine constants" {
    try std.testing.expectEqualStrings("utp_target_delay", key_name("utp_target_delay_ms"));
    try std.testing.expectEqualStrings("urlseed_timeout", key_name("urlseed_timeout_s"));
    try std.testing.expectEqualStrings("utp_loss_multiplier", key_name("utp_loss_multiplier_pct"));
    try std.testing.expectEqualStrings(
        "max_allowed_in_request_queue",
        key_name("max_allowed_in_request_queue"),
    );
    const utp: Utp = .{};
    try validate_ranges(&utp);
    try std.testing.expect(std.meta.eql(utp_connection.Tuning{}, utp.tuning()));
    const peer: Peer = .{};
    try validate_ranges(&peer);
    try std.testing.expectEqual(@as(u32, upload_rates.requests_max), peer.upload_requests_max());
    try std.testing.expectEqual(@as(u32, 3000), peer.webseed_timeout_ms());
}

test "tuning settings: out of range values are rejected" {
    try std.testing.expectError(error.InvalidSessionState, validate_ranges(&Utp{
        .utp_num_resends = 0,
    }));
    try std.testing.expectError(error.InvalidSessionState, validate_ranges(&Utp{
        .utp_loss_multiplier_pct = 101,
    }));
    try std.testing.expectError(error.InvalidSessionState, validate_ranges(&Peer{
        .urlseed_timeout_s = 0,
    }));
    const custom: Utp = .{ .utp_syn_resends = 2, .utp_target_delay_ms = 50 };
    try validate_ranges(&custom);
    try std.testing.expectEqual(@as(u8, 2), custom.tuning().syn_resends);
    try std.testing.expectEqual(@as(u32, 50000), custom.tuning().congestion.target_delay_us);
}
