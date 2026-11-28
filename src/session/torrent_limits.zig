const std = @import("std");
const choker = @import("choker.zig");

pub const unlimited: i32 = -1;

pub const Values = struct {
    max_connections: i32 = unlimited,
    max_uploads: i32 = unlimited,
};

pub const Limits = struct {
    max_connections: std.atomic.Value(i32) = .init(unlimited),
    max_uploads: std.atomic.Value(i32) = .init(unlimited),

    pub fn store(self: *Limits, values: Values) !void {
        if (values.max_connections < unlimited or values.max_uploads < unlimited)
            return error.InvalidPeerLimit;
        self.max_connections.store(values.max_connections, .release);
        self.max_uploads.store(values.max_uploads, .release);
    }

    pub fn load(self: *const Limits) Values {
        return .{
            .max_connections = self.max_connections.load(.acquire),
            .max_uploads = self.max_uploads.load(.acquire),
        };
    }

    pub fn connections_allowed(self: *const Limits, started: u8) u8 {
        const value = self.max_connections.load(.acquire);
        if (value <= 0) return started;
        return @intCast(@max(1, @min(value, started)));
    }

    pub fn seed_connections_allowed(self: *const Limits, started: u32) u32 {
        const value = self.max_connections.load(.acquire);
        if (value <= 0) return started;
        return @max(1, @min(@as(u32, @intCast(value)), started));
    }

    pub fn uploads_cap(self: *const Limits) ?u16 {
        const value = self.max_uploads.load(.acquire);
        if (value < 0) return null;
        return @intCast(@min(value, choker.peers_max));
    }
};

pub fn connections_allowed(limits: ?*const Limits, started: u8) u8 {
    const value = limits orelse return started;
    return value.connections_allowed(started);
}

pub fn uploads_cap(limits: ?*const Limits) ?u16 {
    const value = limits orelse return null;
    return value.uploads_cap();
}

test "torrent limits: unlimited keeps the started count and caps clamp live" {
    var limits: Limits = .{};
    try std.testing.expectEqual(@as(u8, 8), limits.connections_allowed(8));
    try std.testing.expectEqual(@as(?u16, null), limits.uploads_cap());
    try limits.store(.{ .max_connections = 3, .max_uploads = 0 });
    try std.testing.expectEqual(@as(u8, 3), limits.connections_allowed(8));
    try std.testing.expectEqual(@as(u8, 2), limits.connections_allowed(2));
    try std.testing.expectEqual(@as(u32, 3), limits.seed_connections_allowed(40));
    try std.testing.expectEqual(@as(?u16, 0), limits.uploads_cap());
    try limits.store(.{ .max_connections = 0, .max_uploads = 100000 });
    try std.testing.expectEqual(@as(u8, 8), limits.connections_allowed(8));
    try std.testing.expectEqual(@as(?u16, choker.peers_max), limits.uploads_cap());
    try std.testing.expectError(error.InvalidPeerLimit, limits.store(.{ .max_uploads = -2 }));
    try std.testing.expectEqual(@as(i32, 0), limits.load().max_connections);
}
