const std = @import("std");

pub const payload_bytes_min: u16 = 512;
pub const payload_bytes_default: u16 = 1200;
pub const payload_bytes_max: u16 = 1400;
pub const probe_interval_us: u64 = 3000000;
pub const retry_interval_us: u64 = 1000000;
pub const search_interval_us: u64 = 60000000;
pub const Options = struct { enabled: bool = false, now_us: u64 = 0 };
pub const Selection = struct {
    seq_nr: u16,
    available_bytes: usize,
    window_bytes: u32,
    now_us: u64,
};
const Probe = struct { seq_nr: u16, payload_bytes: u16, sent: bool = false };

pub const Controller = struct {
    enabled: bool = false,
    floor_payload_bytes: u16 = payload_bytes_min,
    ceiling_payload_bytes: u16 = payload_bytes_max,
    probe: ?Probe = null,
    retry_after_us: u64 = 0,
    search_after_us: u64 = 0,
    last_now_us: u64 = 0,

    pub fn init(options: Options) Controller {
        return .{ .enabled = options.enabled, .last_now_us = options.now_us };
    }

    pub fn choose(self: *Controller, selection: Selection) !u16 {
        try self.clock(selection.now_us);
        const limit = if (self.enabled) self.floor_payload_bytes else payload_bytes_default;
        const safe: u16 = @intCast(@min(selection.available_bytes, limit));
        if (!self.enabled or self.probe != null or selection.now_us < self.retry_after_us)
            return safe;
        if (self.floor_payload_bytes == self.ceiling_payload_bytes and
            selection.now_us >= self.search_after_us)
        {
            self.ceiling_payload_bytes = payload_bytes_max;
            self.search_after_us = selection.now_us +| search_interval_us;
        }
        const candidate = (self.floor_payload_bytes + self.ceiling_payload_bytes + 1) / 2;
        const probe_window_bytes = @as(u32, candidate) + 3 * @as(u32, self.floor_payload_bytes);
        if (selection.window_bytes < probe_window_bytes) return safe;
        if (selection.available_bytes < candidate) return safe;
        self.probe = .{ .seq_nr = selection.seq_nr, .payload_bytes = candidate };
        return candidate;
    }

    pub fn is_probe(self: *const Controller, seq_nr: u16) bool {
        const probe = self.probe orelse return false;
        return probe.seq_nr == seq_nr and !probe.sent;
    }

    pub fn sent(self: *Controller, seq_nr: u16) void {
        if (self.probe) |*probe| {
            if (probe.seq_nr == seq_nr) probe.sent = true;
        }
    }

    pub fn acknowledged(self: *Controller, seq_nr: u16, now_us: u64) !bool {
        try self.clock(now_us);
        const probe = self.probe orelse return false;
        if (probe.seq_nr != seq_nr or !probe.sent) return false;
        self.floor_payload_bytes = probe.payload_bytes;
        self.probe = null;
        if (self.floor_payload_bytes == self.ceiling_payload_bytes and self.search_after_us == 0)
            self.search_after_us = now_us +| search_interval_us;
        self.retry_after_us = if (self.floor_payload_bytes == self.ceiling_payload_bytes)
            now_us +| probe_interval_us
        else
            now_us;
        return true;
    }

    pub fn failed(self: *Controller, seq_nr: u16, now_us: u64) !bool {
        try self.clock(now_us);
        const probe = self.probe orelse return false;
        if (probe.seq_nr != seq_nr) return false;
        if (probe.payload_bytes <= self.floor_payload_bytes)
            self.floor_payload_bytes = payload_bytes_min;
        self.ceiling_payload_bytes = @max(payload_bytes_min, probe.payload_bytes - 1);
        self.probe = null;
        self.retry_after_us = now_us +| retry_interval_us;
        self.search_after_us = now_us +| search_interval_us;
        return true;
    }

    fn clock(self: *Controller, now_us: u64) !void {
        if (now_us < self.last_now_us) return error.ClockWentBackwards;
        self.last_now_us = now_us;
    }
};

test "uTP path MTU: disabled discovery preserves conservative packetization" {
    var controller = Controller.init(.{});
    const length = try controller.choose(.{
        .seq_nr = 65535,
        .available_bytes = 10000,
        .window_bytes = 10000,
        .now_us = 0,
    });
    try std.testing.expectEqual(payload_bytes_default, length);
    try std.testing.expect(controller.probe == null);
}

test "uTP path MTU: only a transmitted matching probe confirms a larger payload" {
    var controller = Controller.init(.{ .enabled = true });
    const length = try controller.choose(.{
        .seq_nr = 65535,
        .available_bytes = 10000,
        .window_bytes = 10000,
        .now_us = 0,
    });
    try std.testing.expectEqual(@as(u16, 956), length);
    try std.testing.expect(!try controller.acknowledged(65535, 1));
    try std.testing.expect(!try controller.acknowledged(0, 2));
    try std.testing.expectEqual(payload_bytes_min, controller.floor_payload_bytes);
    controller.sent(65535);
    try std.testing.expect(!controller.is_probe(65535));
    try std.testing.expect(try controller.acknowledged(65535, 3));
    try std.testing.expectEqual(length, controller.floor_payload_bytes);
    try std.testing.expect(!try controller.acknowledged(65535, 4));
}

test "uTP path MTU: one outstanding probe leaves subsequent packets conservative" {
    var controller = Controller.init(.{ .enabled = true });
    _ = try controller.choose(.{
        .seq_nr = 1,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = 0,
    });
    const length = try controller.choose(.{
        .seq_nr = 2,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = 1,
    });
    try std.testing.expectEqual(payload_bytes_min, length);
    try std.testing.expect(controller.is_probe(1));
    try std.testing.expect(!controller.is_probe(2));
    try std.testing.expect(!try controller.failed(2, 2));
    try std.testing.expect(try controller.failed(1, 3));
    try std.testing.expect(!try controller.failed(1, 4));
    try std.testing.expectEqual(@as(u16, 955), controller.ceiling_payload_bytes);
}

test "uTP path MTU: every supported path size converges with bounded binary search" {
    for (payload_bytes_min..payload_bytes_max + 1) |limit| {
        var controller = Controller.init(.{ .enabled = true });
        for (0..16) |index| {
            const seq_nr: u16 = 65530 +% @as(u16, @intCast(index));
            const now_us = index * (probe_interval_us + retry_interval_us);
            const length = try controller.choose(.{
                .seq_nr = seq_nr,
                .available_bytes = 1400,
                .window_bytes = 10000,
                .now_us = now_us,
            });
            if (controller.is_probe(seq_nr)) {
                controller.sent(seq_nr);
                if (length <= limit) {
                    try std.testing.expect(try controller.acknowledged(seq_nr, now_us));
                } else try std.testing.expect(try controller.failed(seq_nr, now_us));
            }
            try std.testing.expect(controller.floor_payload_bytes <= limit);
            try std.testing.expect(controller.floor_payload_bytes <=
                controller.ceiling_payload_bytes);
        }
        try std.testing.expectEqual(limit, controller.floor_payload_bytes);
    }
}

test "uTP path MTU: zero and short writes and a small window never create a probe" {
    var controller = Controller.init(.{ .enabled = true });
    for ([_]usize{ 0, 1, 511, 512, 955 }) |available| {
        const length = try controller.choose(.{
            .seq_nr = 0,
            .available_bytes = available,
            .window_bytes = 10000,
            .now_us = 0,
        });
        try std.testing.expectEqual(@min(available, payload_bytes_min), length);
        try std.testing.expect(controller.probe == null);
    }
    try std.testing.expectEqual(payload_bytes_min, try controller.choose(.{
        .seq_nr = 0,
        .available_bytes = 1400,
        .window_bytes = 1535,
        .now_us = 0,
    }));
    try std.testing.expect(controller.probe == null);
}

test "uTP path MTU: probe budget leaves room for three conservative packets" {
    var controller = Controller.init(.{ .enabled = true });
    const budget: u32 = 956 + 3 * payload_bytes_min;
    try std.testing.expectEqual(payload_bytes_min, try controller.choose(.{
        .seq_nr = 0,
        .available_bytes = 1400,
        .window_bytes = budget - 1,
        .now_us = 0,
    }));
    try std.testing.expect(controller.probe == null);
    try std.testing.expectEqual(@as(u16, 956), try controller.choose(.{
        .seq_nr = 0,
        .available_bytes = 1400,
        .window_bytes = budget,
        .now_us = 0,
    }));
    try std.testing.expect(controller.is_probe(0));
}

test "uTP path MTU: a changed path restarts conservatively and backs off lost probes" {
    var controller = Controller.init(.{ .enabled = true });
    controller.floor_payload_bytes = payload_bytes_max;
    controller.ceiling_payload_bytes = payload_bytes_max;
    _ = try controller.choose(.{
        .seq_nr = 0,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = 0,
    });
    controller.sent(0);
    try std.testing.expect(try controller.failed(0, 1));
    try std.testing.expectEqual(payload_bytes_min, controller.floor_payload_bytes);
    try std.testing.expectEqual(@as(u16, 1399), controller.ceiling_payload_bytes);
    try std.testing.expectEqual(payload_bytes_min, try controller.choose(.{
        .seq_nr = 1,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = retry_interval_us,
    }));
    try std.testing.expect(controller.probe == null);
    _ = try controller.choose(.{
        .seq_nr = 1,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = retry_interval_us + 1,
    });
    try std.testing.expect(controller.is_probe(1));
}

test "uTP path MTU: clock reversal rejects mutation and cooldown saturates" {
    var controller = Controller.init(.{ .enabled = true, .now_us = 1 });
    try std.testing.expectError(error.ClockWentBackwards, controller.choose(.{
        .seq_nr = 0,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = 0,
    }));
    try std.testing.expect(controller.probe == null);
    _ = try controller.choose(.{
        .seq_nr = 0,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = std.math.maxInt(u64),
    });
    try std.testing.expect(try controller.failed(0, std.math.maxInt(u64)));
    try std.testing.expectEqual(std.math.maxInt(u64), controller.retry_after_us);
    try std.testing.expect(@sizeOf(Controller) <= 64);
}

test "uTP path MTU: late ACK for a failed probe cannot confirm its rollover successor" {
    var controller = Controller.init(.{ .enabled = true });
    _ = try controller.choose(.{
        .seq_nr = 65535,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = 0,
    });
    controller.sent(65535);
    try std.testing.expect(try controller.failed(65535, 1));
    const now_us = retry_interval_us + 1;
    const length = try controller.choose(.{
        .seq_nr = 0,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = now_us,
    });
    controller.sent(0);
    try std.testing.expect(!try controller.acknowledged(65535, now_us));
    try std.testing.expectEqual(payload_bytes_min, controller.floor_payload_bytes);
    try std.testing.expect(try controller.acknowledged(0, now_us));
    try std.testing.expectEqual(length, controller.floor_payload_bytes);
}

test "uTP path MTU: steady probes wait and periodically search a recovered larger path" {
    var controller = Controller.init(.{ .enabled = true });
    controller.ceiling_payload_bytes = payload_bytes_min;
    controller.search_after_us = search_interval_us;
    _ = try controller.choose(.{
        .seq_nr = 65535,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = search_interval_us - 1,
    });
    controller.sent(65535);
    try std.testing.expect(try controller.acknowledged(65535, search_interval_us - 1));
    _ = try controller.choose(.{
        .seq_nr = 0,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = search_interval_us,
    });
    try std.testing.expect(controller.probe == null);
    const now_us = search_interval_us + probe_interval_us;
    const length = try controller.choose(.{
        .seq_nr = 0,
        .available_bytes = 1400,
        .window_bytes = 10000,
        .now_us = now_us,
    });
    try std.testing.expectEqual(@as(u16, 956), length);
    controller.sent(0);
    try std.testing.expect(try controller.acknowledged(0, now_us));
    try std.testing.expectEqual(length, controller.floor_payload_bytes);
}

test "uTP path MTU: bounded probe transitions retain size and acknowledgement invariants fuzz" {
    try std.testing.fuzz({}, fuzz_controller, .{});
}

fn fuzz_controller(_: void, smith: *std.testing.Smith) !void {
    var now_us = smith.value(u64);
    var controller = Controller.init(.{ .enabled = smith.value(bool), .now_us = now_us });
    var seq_nr = smith.value(u16);
    for (0..64) |_| {
        now_us +|= smith.value(u32);
        const available = smith.index(payload_bytes_max + 1);
        const length = try controller.choose(.{
            .seq_nr = seq_nr,
            .available_bytes = available,
            .window_bytes = @intCast(smith.index(5000)),
            .now_us = now_us,
        });
        try std.testing.expect(length <= available and length <= payload_bytes_max);
        const pending = controller.probe;
        const target = if (pending) |probe|
            probe.seq_nr +% @as(u16, @intFromBool(smith.value(bool)))
        else
            smith.value(u16);
        const floor_before = controller.floor_payload_bytes;
        switch (smith.index(4)) {
            0 => controller.sent(target),
            1 => {
                const confirmed = try controller.acknowledged(target, now_us);
                if (confirmed) {
                    try std.testing.expect(pending != null);
                    try std.testing.expect(pending.?.sent and pending.?.seq_nr == target);
                } else try std.testing.expectEqual(floor_before, controller.floor_payload_bytes);
            },
            2 => {
                if (try controller.failed(target, now_us)) {
                    try std.testing.expect(pending != null and pending.?.seq_nr == target);
                }
            },
            else => {},
        }
        try std.testing.expect(controller.floor_payload_bytes >= payload_bytes_min);
        try std.testing.expect(controller.floor_payload_bytes <= controller.ceiling_payload_bytes);
        try std.testing.expect(controller.ceiling_payload_bytes <= payload_bytes_max);
        if (controller.probe) |probe| {
            try std.testing.expect(probe.payload_bytes >= controller.floor_payload_bytes);
            try std.testing.expect(probe.payload_bytes <= controller.ceiling_payload_bytes);
        }
        seq_nr +%= 1;
    }
}
