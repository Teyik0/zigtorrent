const std = @import("std");
const request_window = @import("request_window.zig");

pub const Demand = struct {
    capacity_blocks: u32 = request_window.queue_depth_max,
    wanted_blocks: std.atomic.Value(u32) = .init(0),

    pub fn publish(self: *Demand, published_blocks: *u32, wanted_blocks: u32) void {
        const previous = published_blocks.*;
        if (previous == wanted_blocks) return;
        published_blocks.* = wanted_blocks;
        if (wanted_blocks > previous) {
            _ = self.wanted_blocks.fetchAdd(wanted_blocks - previous, .monotonic);
        } else {
            _ = self.wanted_blocks.fetchSub(previous - wanted_blocks, .monotonic);
        }
    }

    pub fn share(self: *const Demand, wanted_blocks: u32) u32 {
        return self.share_within(wanted_blocks, self.capacity_blocks);
    }

    pub fn share_within(self: *const Demand, wanted_blocks: u32, limit_blocks: u32) u32 {
        const capacity_blocks = @min(limit_blocks, self.capacity_blocks);
        const total_blocks = self.wanted_blocks.load(.monotonic);
        if (total_blocks <= capacity_blocks) return wanted_blocks;
        const floor_blocks = @min(wanted_blocks, request_window.queue_depth_shallow_max);
        const scaled_blocks = @as(u64, wanted_blocks) * capacity_blocks / total_blocks;
        return @max(floor_blocks, @as(u32, @intCast(@min(scaled_blocks, wanted_blocks))));
    }
};

test "queue demand: one peer keeps its full depth while the capacity covers it" {
    var demand: Demand = .{ .capacity_blocks = 512 };
    var published: u32 = 0;
    demand.publish(&published, 512);
    try std.testing.expectEqual(@as(u32, 512), demand.share(512));
    demand.publish(&published, 0);
    try std.testing.expectEqual(@as(u32, 0), demand.wanted_blocks.load(.monotonic));
}

test "queue demand: peers above the capacity share it by wanted depth" {
    var demand: Demand = .{ .capacity_blocks = 512 };
    var published: [3]u32 = @splat(0);
    demand.publish(&published[0], 512);
    demand.publish(&published[1], 256);
    demand.publish(&published[2], 256);
    try std.testing.expectEqual(@as(u32, 256), demand.share(512));
    try std.testing.expectEqual(@as(u32, 128), demand.share(256));
    try std.testing.expectEqual(@as(u32, 64), demand.share_within(256, 256));
    demand.publish(&published[0], 0);
    try std.testing.expectEqual(@as(u32, 256), demand.share(256));
}

test "queue demand: sharing never drops a peer below the shallow depth it asked for" {
    var demand: Demand = .{ .capacity_blocks = 32 };
    var published: [128]u32 = @splat(0);
    for (&published) |*entry| demand.publish(entry, request_window.queue_depth_max);
    try std.testing.expectEqual(
        request_window.queue_depth_shallow_max,
        demand.share(request_window.queue_depth_max),
    );
    try std.testing.expectEqual(@as(u32, 5), demand.share(5));
}
