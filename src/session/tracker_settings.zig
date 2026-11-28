const std = @import("std");
const tuning_settings = @import("tuning_settings.zig");
const udp_client = @import("../tracker/udp_client.zig");
const schedule = @import("../tracker/schedule.zig");

const Range = tuning_settings.Range;
const ms_per_s = std.time.ms_per_s;

pub const completion_timeout_s_default: u32 = 3;
pub const completion_timeout_s_max: u32 = udp_client.timeout_ms_max / ms_per_s;
pub const receive_timeout_s_default: u32 = udp_client.retry_base_ms_default / ms_per_s;
pub const token_expiry_s_default: u32 = udp_client.token_expiry_ms_default / ms_per_s;
pub const token_expiry_s_max: u32 = 86400;
pub const backoff_pct_max: u32 = 100_000;
pub const auto_scrape_min_interval_s_default: u32 = 300;
pub const auto_scrape_min_interval_s_max: u32 = std.math.maxInt(u32) / ms_per_s;

pub const TrackerClient = struct {
    tracker_completion_timeout_s: u32 = completion_timeout_s_default,
    tracker_receive_timeout_s: u32 = receive_timeout_s_default,
    tracker_backoff_pct: u32 = schedule.backoff_pct_default,
    udp_tracker_token_expiry_s: u32 = token_expiry_s_default,
    announce_port: u32 = 0,
    auto_scrape_min_interval_s: u32 = auto_scrape_min_interval_s_default,

    pub const ranges = .{
        .tracker_completion_timeout_s = Range{ .min = 1, .max = completion_timeout_s_max },
        .tracker_receive_timeout_s = Range{ .min = 1, .max = completion_timeout_s_max },
        .tracker_backoff_pct = Range{ .min = 0, .max = backoff_pct_max },
        .udp_tracker_token_expiry_s = Range{ .min = 1, .max = token_expiry_s_max },
        .announce_port = Range{ .min = 0, .max = std.math.maxInt(u16) },
        .auto_scrape_min_interval_s = Range{ .min = 0, .max = auto_scrape_min_interval_s_max },
    };

    pub fn udp_timing(self: *const TrackerClient) udp_client.Timing {
        return .{
            .token_expiry_ms = self.udp_tracker_token_expiry_s * ms_per_s,
            .retry_base_ms = self.tracker_receive_timeout_s * ms_per_s,
        };
    }

    pub fn completion_timeout_ms(self: *const TrackerClient) u32 {
        return self.tracker_completion_timeout_s * ms_per_s;
    }

    pub fn reported_port(self: *const TrackerClient) u16 {
        return @intCast(self.announce_port);
    }

    pub fn scrape_floor_ms(self: *const TrackerClient, interval_ms: u32) u32 {
        if (interval_ms == 0) return 0;
        return @max(interval_ms, self.auto_scrape_min_interval_s * ms_per_s);
    }
};

pub const TrackerPolicy = struct {
    prefer_udp_trackers: bool = true,
    max_concurrent_http_announces: u32 = 50,
    allow_idna: bool = false,

    pub const ranges = .{
        .max_concurrent_http_announces = Range{ .min = 1, .max = std.math.maxInt(i32) },
    };
};

test "tracker settings: defaults reproduce the fixed tracker client timing" {
    const client: TrackerClient = .{};
    try tuning_settings.validate_ranges(&client);
    try std.testing.expect(std.meta.eql(udp_client.Timing{}, client.udp_timing()));
    try std.testing.expectEqual(@as(u32, 3000), client.completion_timeout_ms());
    try std.testing.expectEqual(@as(u16, 0), client.reported_port());
    try std.testing.expectEqual(@as(u32, 0), client.scrape_floor_ms(0));
    try std.testing.expectEqual(@as(u32, 300_000), client.scrape_floor_ms(60_000));
    try std.testing.expectEqual(@as(u32, 1_800_000), client.scrape_floor_ms(1_800_000));
}

test "tracker settings: out of range values are rejected" {
    try std.testing.expectError(error.InvalidSessionState, tuning_settings.validate_ranges(
        &TrackerClient{ .announce_port = 65536 },
    ));
    try std.testing.expectError(error.InvalidSessionState, tuning_settings.validate_ranges(
        &TrackerClient{ .tracker_completion_timeout_s = 61 },
    ));
    try std.testing.expectError(error.InvalidSessionState, tuning_settings.validate_ranges(
        &TrackerClient{ .udp_tracker_token_expiry_s = 0 },
    ));
}
