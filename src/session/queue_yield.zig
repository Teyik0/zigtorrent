const std = @import("std");
const block_picker = @import("../torrent/block_picker.zig");
const state = @import("../peer/state.zig");
const wire = @import("../peer/message.zig");

pub const queue_wait_ms_min = 100;
const pieces_scan_max = 16;

pub const Demand = struct {
    deadlines: []const block_picker.Deadline,
    masks: [2]?[]const u8 = .{ null, null },
    available: []const u8,
    excluded: []const u8,
    arrival_ms: u64,

    fn listed(self: *const Demand, index: u32) bool {
        for (self.masks) |optional| if (optional) |mask| if (has_piece(mask, index)) return true;
        for (self.deadlines) |deadline| if (deadline.piece_index == index) return true;
        return false;
    }

    fn open(self: *const Demand, picker: anytype, index: u32) bool {
        if (!has_piece(self.available, index) or has_piece(self.excluded, index)) return false;
        const progress = picker.progress(index) orelse return true;
        return std.mem.findScalar(block_picker.BlockState, progress.states, .none) != null;
    }

    fn takeable(self: *const Demand, position: usize) u8 {
        if (position >= @min(self.available.len, self.excluded.len)) return 0;
        return self.available[position] & ~self.excluded[position];
    }

    pub fn waiting(self: *const Demand, picker: anytype) bool {
        for (self.deadlines) |deadline| {
            if (deadline.deadline_ms > self.arrival_ms) continue;
            if (self.open(picker, deadline.piece_index)) return true;
        }
        for (self.masks) |optional| {
            const mask = optional orelse continue;
            var scanned: u32 = 0;
            scan: for (mask, 0..) |byte, position| {
                var bits = byte & self.takeable(position);
                while (bits != 0) : (scanned += 1) {
                    if (scanned == pieces_scan_max) break :scan;
                    const offset: u3 = @intCast(@clz(bits));
                    bits &= ~(@as(u8, 0x80) >> offset);
                    if (self.open(picker, @intCast(position * 8 + offset))) return true;
                }
            }
        }
        return false;
    }

    pub fn deferrable(
        self: *const Demand,
        pending: []const ?state.Pending,
        output: []wire.Request,
    ) []const wire.Request {
        var count: usize = 0;
        for (pending) |slot| {
            const entry = slot orelse continue;
            if (entry.canceled or self.listed(entry.request.piece_index)) continue;
            if (count == output.len) break;
            output[count] = entry.request;
            count += 1;
        }
        return output[0..count];
    }
};

fn has_piece(bits: []const u8, index: u32) bool {
    if (index / 8 >= bits.len) return false;
    return bits[index / 8] & (@as(u8, 0x80) >> @intCast(index % 8)) != 0;
}

const TestPicker = struct {
    states: []const block_picker.BlockState,

    const Progress = struct { states: []const block_picker.BlockState };

    fn progress(self: *const TestPicker, index: u32) ?Progress {
        return if (index == 1) .{ .states = self.states } else null;
    }
};

test "queue yield: only a late piece with unrequested blocks this peer has is worth waiting for" {
    var states: [2]block_picker.BlockState = .{ .requested, .none };
    const picker: TestPicker = .{ .states = &states };
    var demand: Demand = .{
        .deadlines = &.{.{ .piece_index = 1, .deadline_ms = 500 }},
        .available = &.{0x40},
        .excluded = &.{0x00},
        .arrival_ms = 500,
    };
    try std.testing.expect(demand.waiting(&picker));
    demand.arrival_ms = 499;
    try std.testing.expect(!demand.waiting(&picker));
    demand.arrival_ms = 500;
    demand.available = &.{0xbf};
    try std.testing.expect(!demand.waiting(&picker));
    demand.available = &.{0xff};
    states[1] = .requested;
    try std.testing.expect(!demand.waiting(&picker));
    demand.masks[0] = &.{0x20};
    try std.testing.expect(demand.waiting(&picker));
    demand.excluded = &.{0x20};
    try std.testing.expect(!demand.waiting(&picker));
}

test "queue yield: pieces already received do not hide the one still missing" {
    var states: [1]block_picker.BlockState = .{.requested};
    const picker: TestPicker = .{ .states = &states };
    const demand: Demand = .{
        .deadlines = &.{},
        .masks = .{ &.{ 0xff, 0xff, 0x80 }, null },
        .available = &.{ 0xff, 0xff, 0xff },
        .excluded = &.{ 0xff, 0xff, 0x00 },
        .arrival_ms = 0,
    };
    try std.testing.expect(demand.waiting(&picker));
}

test "queue yield: urgent and already canceled requests are kept out of the deferred ones" {
    const demand: Demand = .{
        .deadlines = &.{.{ .piece_index = 1, .deadline_ms = 0 }},
        .masks = .{ &.{0x20}, null },
        .available = &.{0xff},
        .excluded = &.{0x00},
        .arrival_ms = 0,
    };
    var pending: [6]?state.Pending = @splat(null);
    for (pending[0..5], 0..) |*slot, index| slot.* = .{
        .request = .{ .piece_index = @intCast(index), .begin_bytes = 0, .length_bytes = 1 },
        .deadline_ms = 0,
        .canceled = index == 3,
    };
    var output: [6]wire.Request = undefined;
    const found = demand.deferrable(&pending, &output);
    try std.testing.expectEqual(@as(usize, 2), found.len);
    try std.testing.expectEqual(@as(u32, 0), found[0].piece_index);
    try std.testing.expectEqual(@as(u32, 4), found[1].piece_index);
}
