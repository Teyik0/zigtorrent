const std = @import("std");
const wire = @import("message.zig");

pub const Lease = struct {
    request: wire.Request,
    response: wire.Response,
    obtained_boot_ms: i64,
    expires_boot_ms: i64,
    renew_boot_ms: i64,

    pub fn init(request: wire.Request, response: wire.Response, sent_boot_ms: i64) !Lease {
        if (response.result_code != 0 or response.lifetime_seconds == 0)
            return error.NoLease;
        const duration_ms = @as(i64, response.lifetime_seconds) * 1000;
        return .{
            .request = request,
            .response = response,
            .obtained_boot_ms = sent_boot_ms,
            .expires_boot_ms = try std.math.add(i64, sent_boot_ms, duration_ms),
            .renew_boot_ms = try std.math.add(i64, sent_boot_ms, @divTrunc(duration_ms, 2)),
        };
    }

    pub fn valid(self: Lease, now_boot_ms: i64) bool {
        return now_boot_ms >= self.obtained_boot_ms and now_boot_ms < self.expires_boot_ms;
    }
};

pub const Epoch = struct {
    seconds: ?u32 = null,
    observed_boot_ms: i64 = 0,

    pub fn observe(self: *Epoch, seconds: u32, now_boot_ms: i64) !bool {
        if (now_boot_ms < self.observed_boot_ms) return error.ClockRegression;
        var reboot = false;
        if (self.seconds) |previous| {
            const elapsed = @divFloor(now_boot_ms - self.observed_boot_ms, 1000);
            const server_elapsed = @as(i64, seconds) - previous;
            reboot = server_elapsed < 0 or
                elapsed + 2 < server_elapsed - @divFloor(server_elapsed, 16) or
                server_elapsed + 2 < elapsed - @divFloor(elapsed, 16);
        }
        self.* = .{ .seconds = seconds, .observed_boot_ms = now_boot_ms };
        return reboot;
    }
};

test "epoch discontinuity invalidates server state" {
    var epoch: Epoch = .{};
    try std.testing.expect(!try epoch.observe(100, 1000));
    try std.testing.expect(!try epoch.observe(101, 2000));
    try std.testing.expect(try epoch.observe(0, 3000));
}
