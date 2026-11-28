const std = @import("std");
const credentials = @import("credentials.zig");
const wire = @import("wire.zig");

pub const local_candidates_max = 8;
pub const remote_candidates_max = 16;
pub const pairs_max = 128;
pub const transactions_max = 8;
pub const responses_max = 8;
pub const consent_expiry_ms = 30000;
pub const pacing_ms = 50;
pub const packets_max = 8388608;

pub const Kind = enum { host, server_reflexive, peer_reflexive, relay };
pub const State = enum { checking, connected, failed, closed };
pub const PairState = enum { frozen, waiting, in_progress, succeeded, failed };
pub const Purpose = enum { connectivity, nomination, consent };

pub const Candidate = struct {
    address: std.Io.net.IpAddress,
    priority: u32 = 2130706431,
    foundation: u32 = 1,
    kind: Kind = .host,
    base: ?u8 = null,
};

pub const Pair = struct {
    priority: u64,
    trigger_order: u64 = 0,
    consent_ms: ?u64 = null,
    local: u8,
    remote: u8,
    valid_pair: u8,
    state: PairState = .frozen,
    nomination_received: bool = false,
    nominated: bool = false,
};

pub const Transaction = struct {
    id: [12]u8 = @splat(0),
    next_ms: u64 = 0,
    finish_ms: u64 = 0,
    tiebreaker: u64 = 0,
    rto_ms: u32 = 500,
    pair: u8 = 0,
    attempts: u8 = 0,
    active: bool = false,
    canceled: bool = false,
    purpose: Purpose = .connectivity,
    role: wire.Role = .controlled,
};

pub const Response = struct {
    transaction: [12]u8,
    destination: std.Io.net.IpAddress,
    local: u8,
    role_conflict: bool,
};

pub const Options = struct {
    local: credentials.Credentials,
    remote: credentials.Credentials,
    seed: [32]u8,
    tiebreaker: u64,
    role: wire.Role,
    now_ms: u64,
    connect_timeout_ms: u32 = 30000,
};

pub const Datagram = struct {
    local_socket: u8,
    destination: std.Io.net.IpAddress,
    bytes: []const u8,
};

pub const Selected = struct {
    local: Candidate,
    remote: Candidate,
    local_socket: u8,
    consent_ms: u64,
};

pub fn pair_priority(local: u32, remote: u32, role: wire.Role) u64 {
    const controlling = if (role == .controlling) local else remote;
    const controlled = if (role == .controlling) remote else local;
    return (@as(u64, @min(controlling, controlled)) << 32) +
        @as(u64, @max(controlling, controlled)) * 2 + @intFromBool(controlling > controlled);
}

pub fn reflexive_priority(priority: u32) u32 {
    return (@as(u32, 110) << 24) | (priority & 0x00ffffff);
}
