const std = @import("std");
const request_window = @import("request_window.zig");
const wire = @import("message.zig");

pub const Mode = enum { bulk, streaming };
pub const streaming_linger_ms = 10_000;
pub const depth_floor_bulk = request_window.queue_depth_initial;
pub const depth_floor_streaming = 16;
const probe_ms_max = 5000;
const bulk_margin_ms = 50;
const streaming_margin_ms = 10;

const Probe = struct {
    request: wire.Request,
    sent_ms: u64,
    ahead_blocks: u32,
    depth_blocks: u32,
};

const Full = struct { blocks: u64, elapsed_ms: u64, fastest_ms: u64 };

pub const Latency = struct {
    probe: ?Probe = null,
    fastest_ms: u64 = std.math.maxInt(u64),
    full: ?Full = null,

    pub fn sent(self: *Latency, probe: Probe) void {
        if (self.probe) |active| {
            if (probe.sent_ms -| active.sent_ms < probe_ms_max) return;
        }
        self.probe = probe;
    }

    pub fn received(self: *Latency, request: wire.Request, current_ms: u64) void {
        const probe = self.probe orelse return;
        if (!std.meta.eql(probe.request, request)) return;
        self.probe = null;
        const elapsed_ms = @max(current_ms -| probe.sent_ms, 1);
        self.fastest_ms = @min(self.fastest_ms, elapsed_ms);
        const queue_full = probe.ahead_blocks >= probe.depth_blocks / 2;
        if (!queue_full or probe.ahead_blocks == 0) return;
        self.full = .{
            .blocks = probe.ahead_blocks,
            .elapsed_ms = elapsed_ms,
            .fastest_ms = self.fastest_ms,
        };
    }

    pub fn round_trip_ms(self: *const Latency) ?u64 {
        return if (self.fastest_ms == std.math.maxInt(u64)) null else self.fastest_ms;
    }

    pub fn interrupted(self: *Latency) void {
        self.probe = null;
    }

    pub fn bound(self: *const Latency, wanted_blocks: u32, mode: Mode) u32 {
        const full = self.full orelse return wanted_blocks;
        const measured = full.blocks * target_ms(full, mode) / full.elapsed_ms;
        const floor: u64 = switch (mode) {
            .bulk => depth_floor_bulk,
            .streaming => depth_floor_streaming,
        };
        return @intCast(@min(wanted_blocks, @max(measured, floor)));
    }

    fn target_ms(full: Full, mode: Mode) u64 {
        const fastest_ms = full.fastest_ms;
        const path_full = full.elapsed_ms > fastest_ms + fastest_ms / 2;
        return switch (mode) {
            .bulk => if (path_full)
                fastest_ms + @max(fastest_ms, bulk_margin_ms)
            else
                fastest_ms * 3 + bulk_margin_ms,
            .streaming => fastest_ms + fastest_ms / 4 + streaming_margin_ms,
        };
    }
};

fn test_request(index: u32) wire.Request {
    return .{ .piece_index = index, .begin_bytes = 0, .length_bytes = wire.block_bytes_max };
}

fn sample(latency: *Latency, blocks: u32, elapsed_ms: u64) void {
    const request = test_request(1);
    latency.sent(.{
        .request = request,
        .sent_ms = 1000,
        .ahead_blocks = blocks,
        .depth_blocks = blocks,
    });
    latency.received(request, 1000 + elapsed_ms);
}

test "queue latency: an unmeasured peer keeps the depth its rate asks for" {
    var latency: Latency = .{};
    try std.testing.expectEqual(@as(u32, 512), latency.bound(512, .bulk));
    sample(&latency, 0, 50);
    try std.testing.expectEqual(@as(u64, 50), latency.fastest_ms);
    try std.testing.expectEqual(@as(u32, 512), latency.bound(512, .bulk));
}

test "queue latency: a queue that only fills the path keeps growing in either mode" {
    var latency: Latency = .{};
    sample(&latency, 64, 100);
    try std.testing.expectEqual(@as(u32, 224), latency.bound(512, .bulk));
    try std.testing.expectEqual(@as(u32, 86), latency.bound(512, .streaming));
}

test "queue latency: a standing queue shrinks to its target and stops at the floor" {
    var latency: Latency = .{};
    sample(&latency, 0, 100);
    sample(&latency, 400, 800);
    try std.testing.expectEqual(@as(u32, 100), latency.bound(512, .bulk));
    try std.testing.expectEqual(@as(u32, 67), latency.bound(512, .streaming));
    sample(&latency, 40, 4000);
    try std.testing.expectEqual(@as(u32, depth_floor_bulk), latency.bound(512, .bulk));
    try std.testing.expectEqual(@as(u32, depth_floor_streaming), latency.bound(512, .streaming));
    try std.testing.expectEqual(@as(u32, 5), latency.bound(5, .bulk));
}

test "queue latency: one probe at a time, replaced when its answer never comes" {
    var latency: Latency = .{};
    const first: Probe = .{
        .request = test_request(1),
        .sent_ms = 0,
        .ahead_blocks = 8,
        .depth_blocks = 8,
    };
    latency.sent(first);
    var second = first;
    second.request = test_request(2);
    second.sent_ms = 10;
    latency.sent(second);
    latency.received(second.request, 20);
    try std.testing.expect(latency.full == null);
    second.sent_ms = probe_ms_max;
    latency.sent(second);
    latency.received(second.request, probe_ms_max + 20);
    try std.testing.expectEqual(@as(u64, 20), latency.fastest_ms);
    latency.sent(first);
    latency.interrupted();
    try std.testing.expect(latency.probe == null);
}
