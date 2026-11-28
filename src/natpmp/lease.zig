const std = @import("std");
const wire = @import("message.zig");

pub const Window = struct { sent_boot_ms: i64, received_boot_ms: i64 };
pub const Lease = struct {
    request: wire.MappingRequest,
    mapping: wire.Mapping,
    received_boot_ms: i64,
    renew_at_boot_ms: i64,
    expires_at_boot_ms: i64,

    pub fn init(request: wire.MappingRequest, mapping: wire.Mapping, window: Window) !Lease {
        if (request.internal_port == 0 or request.lifetime_seconds == 0 or
            mapping.internal_port != request.internal_port or
            mapping.protocol != request.protocol or
            mapping.external_port == 0 or mapping.lifetime_seconds == 0)
            return error.NatPmpInvalidLease;
        if (window.sent_boot_ms < 0 or window.received_boot_ms < window.sent_boot_ms)
            return error.NatPmpInvalidTimestamp;
        const lifetime_ms = @as(i64, mapping.lifetime_seconds) * 1000;
        const expires = std.math.add(i64, window.sent_boot_ms, lifetime_ms) catch
            return error.NatPmpInvalidTimestamp;
        if (window.received_boot_ms >= expires) return error.NatPmpLeaseExpired;
        return .{
            .request = request,
            .mapping = mapping,
            .received_boot_ms = window.received_boot_ms,
            .renew_at_boot_ms = window.sent_boot_ms + @divTrunc(lifetime_ms, 2),
            .expires_at_boot_ms = expires,
        };
    }

    pub fn valid(self: Lease, now_boot_ms: i64) bool {
        return now_boot_ms >= self.received_boot_ms and now_boot_ms < self.expires_at_boot_ms;
    }

    pub fn renewal(self: Lease) wire.MappingRequest {
        var request = self.request;
        request.external_port = self.mapping.external_port;
        return request;
    }

    pub fn deletion(self: Lease) wire.MappingRequest {
        return .{
            .protocol = self.mapping.protocol,
            .internal_port = self.mapping.internal_port,
            .lifetime_seconds = 0,
        };
    }
};

pub const Epoch = struct {
    last_seconds: ?u32 = null,
    last_received_boot_ms: i64 = 0,

    pub fn observe(self: *Epoch, seconds: u32, now_boot_ms: i64) !bool {
        if (now_boot_ms < 0 or now_boot_ms < self.last_received_boot_ms)
            return error.NatPmpInvalidTimestamp;
        var restarted = false;
        if (self.last_seconds) |previous| {
            const elapsed_ms: u64 = @intCast(now_boot_ms - self.last_received_boot_ms);
            const expected = @as(u128, previous) + @as(u128, elapsed_ms) * 7 / 8000;
            restarted = @as(u128, seconds) + 2 < expected;
        }
        self.last_seconds = seconds;
        self.last_received_boot_ms = now_boot_ms;
        return restarted;
    }
};

const test_request: wire.MappingRequest = .{
    .protocol = .tcp,
    .internal_port = 6881,
    .external_port = 6881,
};
const test_mapping: wire.Mapping = .{
    .protocol = .tcp,
    .internal_port = 6881,
    .external_port = 40000,
    .lifetime_seconds = 30,
    .epoch_seconds = 500,
};

test "NAT-PMP lease: renewal preserves assigned port and granted duration governs expiry" {
    const window: Window = .{ .sent_boot_ms = 1000, .received_boot_ms = 1250 };
    const lease = try Lease.init(test_request, test_mapping, window);
    try std.testing.expectEqual(@as(i64, 16000), lease.renew_at_boot_ms);
    try std.testing.expectEqual(@as(i64, 31000), lease.expires_at_boot_ms);
    try std.testing.expect(!lease.valid(1249));
    try std.testing.expect(lease.valid(1250));
    try std.testing.expect(lease.valid(30999));
    try std.testing.expect(!lease.valid(31000));
    const renewal = lease.renewal();
    try std.testing.expectEqual(test_mapping.external_port, renewal.external_port);
    try std.testing.expectEqual(test_request.lifetime_seconds, renewal.lifetime_seconds);
    var bytes: [12]u8 = undefined;
    _ = try wire.encode(.{ .mapping = lease.deletion() }, &bytes);
    try std.testing.expectEqualSlices(u8, &.{ 0, 2, 0, 0, 0x1a, 0xe1, 0, 0, 0, 0, 0, 0 }, &bytes);
}

test "NAT-PMP lease: delayed replies cannot extend or revive an expired grant" {
    var grant = test_mapping;
    grant.lifetime_seconds = 1;
    const window: Window = .{ .sent_boot_ms = 0, .received_boot_ms = 700 };
    const lease = try Lease.init(test_request, grant, window);
    try std.testing.expect(lease.renew_at_boot_ms <= lease.received_boot_ms);
    try std.testing.expectEqual(@as(i64, 1000), lease.expires_at_boot_ms);
    try std.testing.expectError(error.NatPmpLeaseExpired, Lease.init(test_request, grant, .{
        .sent_boot_ms = 0,
        .received_boot_ms = 1000,
    }));
    try std.testing.expectError(error.NatPmpInvalidTimestamp, Lease.init(test_request, grant, .{
        .sent_boot_ms = -1,
        .received_boot_ms = 0,
    }));
    try std.testing.expectError(error.NatPmpInvalidTimestamp, Lease.init(test_request, grant, .{
        .sent_boot_ms = 3,
        .received_boot_ms = 2,
    }));
    try std.testing.expectError(error.NatPmpInvalidTimestamp, Lease.init(test_request, grant, .{
        .sent_boot_ms = std.math.maxInt(i64) - 999,
        .received_boot_ms = std.math.maxInt(i64),
    }));
}

test "NAT-PMP lease: wrong transport port and zero grants never become active" {
    var grant = test_mapping;
    grant.protocol = .udp;
    const window: Window = .{ .sent_boot_ms = 0, .received_boot_ms = 1 };
    try std.testing.expectError(error.NatPmpInvalidLease, Lease.init(test_request, grant, window));
    grant = test_mapping;
    grant.internal_port += 1;
    try std.testing.expectError(error.NatPmpInvalidLease, Lease.init(test_request, grant, window));
    grant = test_mapping;
    grant.external_port = 0;
    try std.testing.expectError(error.NatPmpInvalidLease, Lease.init(test_request, grant, window));
    grant = test_mapping;
    grant.lifetime_seconds = 0;
    try std.testing.expectError(error.NatPmpInvalidLease, Lease.init(test_request, grant, window));
}

test "NAT-PMP epoch: reboot comparison includes elapsed time and two second tolerance" {
    var epoch: Epoch = .{};
    try std.testing.expect(!try epoch.observe(100, 0));
    try std.testing.expect(!try epoch.observe(98, 0));
    try std.testing.expect(try epoch.observe(95, 0));
    try std.testing.expect(!try epoch.observe(100, 5000));
    try std.testing.expect(try epoch.observe(101, 15000));
    try std.testing.expect(try epoch.observe(0, 15001));
    try std.testing.expect(!try epoch.observe(1, 16001));
}

test "NAT-PMP epoch: invalid clocks do not mutate state and long elapsed time cannot overflow" {
    var epoch: Epoch = .{};
    try std.testing.expectError(error.NatPmpInvalidTimestamp, epoch.observe(1, -1));
    try std.testing.expectEqual(@as(?u32, null), epoch.last_seconds);
    try std.testing.expect(!try epoch.observe(std.math.maxInt(u32), 1));
    const saved = epoch;
    try std.testing.expectError(error.NatPmpInvalidTimestamp, epoch.observe(0, 0));
    try std.testing.expectEqualDeep(saved, epoch);
    try std.testing.expect(try epoch.observe(std.math.maxInt(u32), std.math.maxInt(i64)));
}
