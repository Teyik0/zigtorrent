const std = @import("std");
const tuning_settings = @import("tuning_settings.zig");
const swarm_settings = @import("swarm_settings.zig");
const peer_candidates = @import("peer_candidates.zig");
const socket_options = @import("../net/socket_options.zig");
const dial_control = @import("dial_control.zig");

const Range = tuning_settings.Range;
const ms_per_s = std.time.ms_per_s;

pub const peer_budget_s_default: u32 = swarm_settings.peer_connect_timeout_s_default;
pub const handshake_timeout_s_max: u32 = 60;
pub const timeout_s_max: u32 = 3600;
pub const inactivity_timeout_s_default: u32 = 600;
pub const inactivity_timeout_s_max: u32 = 86400;
pub const max_peerlist_size_default: u32 = 3000;

pub const Connections = struct {
    handshake_timeout_s: u32 = peer_budget_s_default,
    peer_timeout_s: u32 = peer_budget_s_default,
    request_timeout_s: u32 = peer_budget_s_default,
    piece_timeout_s: u32 = peer_budget_s_default,
    inactivity_timeout_s: u32 = inactivity_timeout_s_default,
    max_peerlist_size: u32 = max_peerlist_size_default,
    max_pex_peers: u32 = peer_candidates.source_peers_max,

    pub const ranges = .{
        .handshake_timeout_s = Range{ .min = 1, .max = handshake_timeout_s_max },
        .peer_timeout_s = Range{ .min = 1, .max = timeout_s_max },
        .request_timeout_s = Range{ .min = 1, .max = timeout_s_max },
        .piece_timeout_s = Range{ .min = 1, .max = timeout_s_max },
        .inactivity_timeout_s = Range{ .min = 1, .max = inactivity_timeout_s_max },
        .max_peerlist_size = Range{ .min = 1, .max = std.math.maxInt(i32) },
        .max_pex_peers = Range{ .min = 0, .max = std.math.maxInt(i32) },
    };

    pub fn timeouts(self: *const Connections) swarm_settings.PeerTimeouts {
        return .{
            .handshake_ms = self.handshake_timeout_s * ms_per_s,
            .request_ms = self.request_timeout_s * ms_per_s,
            .piece_ms = self.piece_timeout_s * ms_per_s,
            .peer_ms = self.peer_timeout_s * ms_per_s,
            .inactivity_ms = self.inactivity_timeout_s * ms_per_s,
        };
    }

    pub fn pex_source_max(self: *const Connections) u8 {
        return @intCast(@min(self.max_pex_peers, peer_candidates.source_peers_max));
    }

    pub fn peer_list_max(self: *const Connections) u8 {
        return @intCast(@min(self.max_peerlist_size, peer_candidates.peers_max));
    }
};

pub const local_service_announce_interval_s_default: u32 = 300;

pub const Dialing = struct {
    max_failcount: u32 = dial_control.max_failcount_default,
    min_reconnect_time_s: u32 = dial_control.min_reconnect_time_s_default,
    connection_speed: u32 = dial_control.connection_speed_default,
    torrent_connect_boost: u32 = dial_control.torrent_connect_boost_default,
    max_paused_peerlist_size: u32 = dial_control.max_paused_peerlist_size_default,
    no_connect_privileged_ports: bool = false,
    local_service_announce_interval_s: u32 = local_service_announce_interval_s_default,

    pub const ranges = .{
        .local_service_announce_interval_s = Range{ .min = 1, .max = 86400 },
        .max_failcount = Range{ .min = 1, .max = dial_control.failcount_limit },
        .min_reconnect_time_s = Range{ .min = 0, .max = 86400 },
        .connection_speed = Range{ .min = 0, .max = std.math.maxInt(i32) },
        .torrent_connect_boost = Range{ .min = 0, .max = std.math.maxInt(u8) },
        .max_paused_peerlist_size = Range{ .min = 0, .max = std.math.maxInt(i32) },
    };

    pub fn policy(self: *const Dialing) dial_control.Policy {
        return .{
            .failcount_max = @intCast(self.max_failcount),
            .reconnect_ms_min = self.min_reconnect_time_s * ms_per_s,
            .attempts_per_s = self.connection_speed,
            .privileged_ports_blocked = self.no_connect_privileged_ports,
        };
    }
};

pub const peer_dscp_default: u32 = 1;
pub const not_sent_low_watermark_default: u32 = 16384;

pub const Sockets = struct {
    send_socket_buffer_size: u32 = 0,
    recv_socket_buffer_size: u32 = 0,
    send_not_sent_low_watermark: u32 = not_sent_low_watermark_default,
    peer_dscp: u32 = peer_dscp_default,

    pub const ranges = .{
        .send_socket_buffer_size = Range{ .min = 0, .max = std.math.maxInt(i32) },
        .recv_socket_buffer_size = Range{ .min = 0, .max = std.math.maxInt(i32) },
        .send_not_sent_low_watermark = Range{ .min = 0, .max = std.math.maxInt(i32) },
        .peer_dscp = Range{ .min = 0, .max = socket_options.dscp_max },
    };

    pub fn options(self: *const Sockets) socket_options.Options {
        return .{
            .send_buffer_bytes = self.send_socket_buffer_size,
            .receive_buffer_bytes = self.recv_socket_buffer_size,
            .not_sent_low_watermark_bytes = self.send_not_sent_low_watermark,
            .dscp = @intCast(self.peer_dscp),
        };
    }
};

test "peer settings: defaults keep the engine peer budget and libtorrent inactivity" {
    const connections: Connections = .{};
    try tuning_settings.validate_ranges(&connections);
    const timeouts = connections.timeouts();
    try std.testing.expectEqual(@as(u32, 3000), timeouts.handshake_ms);
    try std.testing.expectEqual(@as(u32, 3000), timeouts.request_ms);
    try std.testing.expectEqual(@as(u32, 600_000), timeouts.inactivity_ms);
    try std.testing.expectEqual(@as(u8, peer_candidates.peers_max), connections.peer_list_max());
    const small: Connections = .{ .max_peerlist_size = 7, .piece_timeout_s = 20 };
    try std.testing.expectEqual(@as(u8, 7), small.peer_list_max());
    try std.testing.expectEqual(@as(u32, 20_000), small.timeouts().piece_ms);
}

test "peer settings: socket keys map to the peer socket options" {
    const sockets: Sockets = .{ .send_socket_buffer_size = 4096, .peer_dscp = 0x2e };
    try tuning_settings.validate_ranges(&sockets);
    const options = sockets.options();
    try std.testing.expectEqual(@as(u32, 4096), options.send_buffer_bytes);
    try std.testing.expectEqual(@as(u8, 0x2e), options.dscp);
    try std.testing.expectEqual(@as(u32, 16384), options.not_sent_low_watermark_bytes);
    try std.testing.expectError(error.InvalidSessionState, tuning_settings.validate_ranges(
        &Sockets{ .peer_dscp = 64 },
    ));
}

test "peer settings: out of range timeouts are rejected" {
    try std.testing.expectError(error.InvalidSessionState, tuning_settings.validate_ranges(
        &Connections{ .handshake_timeout_s = 61 },
    ));
    try std.testing.expectError(error.InvalidSessionState, tuning_settings.validate_ranges(
        &Connections{ .request_timeout_s = 0 },
    ));
    try std.testing.expectError(error.InvalidSessionState, tuning_settings.validate_ranges(
        &Connections{ .max_peerlist_size = 0 },
    ));
}

test "peer settings: dialing keys form the session dial policy" {
    const dialing: Dialing = .{ .max_failcount = 5, .min_reconnect_time_s = 2 };
    try tuning_settings.validate_ranges(&dialing);
    const policy = dialing.policy();
    try std.testing.expectEqual(@as(u8, 5), policy.failcount_max);
    try std.testing.expectEqual(@as(u32, 2000), policy.reconnect_ms_min);
    try std.testing.expectEqual(@as(u32, 30), policy.attempts_per_s);
    try std.testing.expectError(error.InvalidSessionState, tuning_settings.validate_ranges(
        &Dialing{ .max_failcount = 0 },
    ));
}
