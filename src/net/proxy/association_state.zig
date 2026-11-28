const std = @import("std");

pub const State = enum(u8) { none = 0, up = 1, retrying = 2 };

pub const Source = enum(u8) { dht = 1, tracker = 2, utp = 3, seed = 4 };

pub const Status = struct {
    state: State = .none,
    last_error: ?anyerror = null,
    retries: u64 = 0,
};

pub const Observed = struct {
    maintained: bool,
    associated: bool,
    retries: u64,
    last_error: ?anyerror,
};

pub fn status(observed: Observed) Status {
    const state: State = if (!observed.maintained)
        .none
    else if (observed.associated)
        .up
    else
        .retrying;
    return .{ .state = state, .last_error = observed.last_error, .retries = observed.retries };
}

pub fn retries_u32(value: Status) u32 {
    return @intCast(@min(value.retries, std.math.maxInt(u32)));
}

test "proxy association: maintained services report up or retrying, stopped ones none" {
    const idle = status(.{
        .maintained = false,
        .associated = false,
        .retries = 3,
        .last_error = null,
    });
    try std.testing.expectEqual(State.none, idle.state);
    const refused = status(.{
        .maintained = true,
        .associated = false,
        .retries = 2,
        .last_error = error.ProxyUdpAssociateFailed,
    });
    try std.testing.expectEqual(State.retrying, refused.state);
    try std.testing.expectEqual(@as(u32, 2), retries_u32(refused));
    const up = status(.{
        .maintained = true,
        .associated = true,
        .retries = 2,
        .last_error = null,
    });
    try std.testing.expectEqual(State.up, up.state);
    const saturated: Status = .{ .retries = std.math.maxInt(u64) };
    try std.testing.expectEqual(std.math.maxInt(u32), retries_u32(saturated));
}
