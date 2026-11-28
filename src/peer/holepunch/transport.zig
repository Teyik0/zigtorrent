const std = @import("std");
const driver = @import("driver.zig");
const address_policy = @import("../../net/utp/address.zig");
const utp_mux = @import("../../net/utp/multiplexer.zig");
const utp_stream = @import("../../net/utp/stream.zig");
const Io = std.Io;

pub const connection_id_attempts_max = 8;

pub const Plan = struct {
    endpoint: driver.Endpoint,
    finish_us: u64,
    timeout_ms: u32,
};

pub fn plan(request: driver.Action.Dial, now_us: u64) !Plan {
    try address_policy.validate_peer(request.endpoint);
    const finish_us = std.math.mul(u64, request.deadline_ms, 1000) catch
        return error.InvalidTimeout;
    if (finish_us <= now_us) return error.Expired;
    const remaining_ms = (finish_us - now_us) / 1000;
    if (remaining_ms == 0) return error.Expired;
    if (remaining_ms > driver.attempt_timeout_ms) return error.InvalidTimeout;
    return .{
        .endpoint = request.endpoint,
        .finish_us = finish_us,
        .timeout_ms = @intCast(remaining_ms),
    };
}

pub fn reserve(io: Io, mux: *utp_mux.Multiplexer, dial_plan: Plan) !utp_mux.Handle {
    for (0..connection_id_attempts_max) |_| {
        var entropy: [2]u8 = undefined;
        io.random(&entropy);
        if (mux.reserve_outgoing(io, .{
            .address = dial_plan.endpoint,
            .connection_id = std.mem.readInt(u16, &entropy, .big),
            .finish_us = dial_plan.finish_us,
        })) |handle| return handle else |err| {
            if (err != error.UtpConnectionCollision) return err;
        }
    }
    return error.UtpConnectionCollision;
}

pub fn dial(
    io: Io,
    mux: *utp_mux.Multiplexer,
    dial_plan: Plan,
    workspace: *utp_stream.Workspace,
) !utp_stream.Stream {
    const handle = try reserve(io, mux, dial_plan);
    return utp_stream.Stream.connect_multiplexer(io, handle, .{
        .timeout_ms = dial_plan.timeout_ms,
        .finish_us = dial_plan.finish_us,
    }, workspace);
}

pub fn awake_now_us(io: Io) !u64 {
    const value = @divTrunc(Io.Clock.awake.now(io).nanoseconds, 1000);
    if (value < 0 or value > std.math.maxInt(u64) / 2) return error.TimerOverflow;
    return @intCast(value);
}

pub fn awake_now_ms(io: Io) !u64 {
    return (try awake_now_us(io)) / 1000;
}

test "dial plan keeps absolute deadline and rejects expired or oversized work" {
    const dial_action: driver.Action.Dial = .{
        .endpoint = try driver.Endpoint.parseLiteral("192.0.2.2:6882"),
        .relay_id = 3,
        .deadline_ms = 9100,
        .role = .initiator,
    };
    const first = try plan(dial_action, 9000000);
    try std.testing.expectEqual(@as(u64, 9100000), first.finish_us);
    try std.testing.expectEqual(@as(u32, 100), first.timeout_ms);
    const later = try plan(dial_action, 9050999);
    try std.testing.expectEqual(first.finish_us, later.finish_us);
    try std.testing.expectEqual(@as(u32, 49), later.timeout_ms);
    try std.testing.expectError(error.Expired, plan(dial_action, 9100000));
    try std.testing.expectError(error.Expired, plan(dial_action, 9099500));
    var far = dial_action;
    far.deadline_ms = 9000 + driver.attempt_timeout_ms + 1;
    try std.testing.expectError(error.InvalidTimeout, plan(far, 9000000));
    far.deadline_ms = std.math.maxInt(u64) / 1000 + 1;
    try std.testing.expectError(error.InvalidTimeout, plan(far, 9000000));
}
