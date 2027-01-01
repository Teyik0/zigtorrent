const std = @import("std");
const Io = std.Io;
const progress = @import("../session/progress.zig");
const tiers = @import("tiers.zig");

pub const Scope = union(enum) { progress, unknown, known: u64 };

pub fn remaining(scope: Scope, snapshot: progress.Snapshot, initial_left_bytes: u64) u64 {
    return switch (scope) {
        .progress => if (snapshot.phase == .discovering)
            initial_left_bytes
        else
            snapshot.total_bytes -| snapshot.verified_bytes,
        .unknown => @max(initial_left_bytes, 1),
        .known => |total_bytes| if (snapshot.phase == .discovering)
            total_bytes
        else
            total_bytes -| @min(snapshot.verified_bytes, snapshot.total_bytes),
    };
}

pub fn completed(scope: Scope, snapshot: progress.Snapshot) bool {
    const selected_complete = snapshot.phase == .completed and snapshot.written_bytes != 0 and
        snapshot.verified_bytes == snapshot.total_bytes;
    return switch (scope) {
        .progress => selected_complete,
        .unknown => false,
        .known => |total_bytes| selected_complete and snapshot.total_bytes == total_bytes,
    };
}

pub const Completion = struct {
    owed: bool = false,
    records: [swarms_max * tiers.trackers_max]Record = undefined,
    records_used: usize = 0,

    const swarms_max = 2;
    pub const Heard = struct { last: enum { started, completed }, address: Io.net.IpAddress };
    const Record = struct { key: u64, heard: Heard };

    pub fn hear(self: *Completion, info_hash: [20]u8, url: []const u8, heard: Heard) void {
        const key = key_of(info_hash, url);
        for (self.records[0..self.records_used]) |*record| {
            if (record.key != key) continue;
            if (heard.last == .completed) record.heard = heard;
            return;
        }
        if (self.records_used == self.records.len) return;
        self.records[self.records_used] = .{ .key = key, .heard = heard };
        self.records_used += 1;
    }

    pub fn unanswered(self: *const Completion, info_hash: [20]u8, url: []const u8) ?Heard {
        const heard = self.of(info_hash, url) orelse return null;
        return if (self.owed and heard.last == .started) heard else null;
    }

    pub fn of(self: *const Completion, info_hash: [20]u8, url: []const u8) ?Heard {
        const key = key_of(info_hash, url);
        return for (self.records[0..self.records_used]) |record| {
            if (record.key == key) break record.heard;
        } else null;
    }

    fn key_of(info_hash: [20]u8, url: []const u8) u64 {
        var hasher: std.hash.Wyhash = .init(0);
        hasher.update(&info_hash);
        hasher.update(url);
        return hasher.final();
    }
};

fn test_snapshot() progress.Snapshot {
    return .{
        .phase = .discovering,
        .total_bytes = 0,
        .verified_bytes = 0,
        .written_bytes = 0,
        .piece_count = 0,
        .output_opened = false,
    };
}

test "download accounting: progress preserves finite transfer discovery and completion" {
    var snapshot = test_snapshot();
    snapshot.total_bytes = 10;
    snapshot.verified_bytes = 4;
    try std.testing.expectEqual(@as(u64, 20), remaining(.progress, snapshot, 20));
    try std.testing.expect(!completed(.progress, snapshot));
    snapshot.phase = .transferring;
    try std.testing.expectEqual(@as(u64, 6), remaining(.progress, snapshot, 20));
    snapshot.phase = .completed;
    snapshot.verified_bytes = 10;
    try std.testing.expect(!completed(.progress, snapshot));
    snapshot.written_bytes = 1;
    try std.testing.expect(completed(.progress, snapshot));
    snapshot.verified_bytes = 11;
    try std.testing.expectEqual(@as(u64, 0), remaining(.progress, snapshot, 20));
    try std.testing.expect(!completed(.progress, snapshot));
}

test "download accounting: unknown metadata remains incomplete for every apparent empty phase" {
    var snapshot = test_snapshot();
    snapshot.written_bytes = std.math.maxInt(u64);
    for (std.meta.tags(progress.Phase)) |phase| {
        snapshot.phase = phase;
        try std.testing.expectEqual(@as(u64, 1), remaining(.unknown, snapshot, 0));
        try std.testing.expectEqual(@as(u64, 19), remaining(.unknown, snapshot, 19));
        try std.testing.expectEqual(
            std.math.maxInt(u64),
            remaining(.unknown, snapshot, std.math.maxInt(u64)),
        );
        try std.testing.expect(!completed(.unknown, snapshot));
    }
}

test "download accounting: known global bytes exclude completion of partial or empty selection" {
    var snapshot = test_snapshot();
    snapshot.phase = .completed;
    snapshot.total_bytes = 4;
    snapshot.verified_bytes = 4;
    snapshot.written_bytes = 4;
    try std.testing.expectEqual(@as(u64, 6), remaining(.{ .known = 10 }, snapshot, 0));
    try std.testing.expect(!completed(.{ .known = 10 }, snapshot));
    snapshot.total_bytes = 0;
    snapshot.verified_bytes = 0;
    try std.testing.expectEqual(@as(u64, 10), remaining(.{ .known = 10 }, snapshot, 0));
    try std.testing.expect(!completed(.{ .known = 10 }, snapshot));
    snapshot.total_bytes = 10;
    snapshot.verified_bytes = 10;
    try std.testing.expectEqual(@as(u64, 0), remaining(.{ .known = 10 }, snapshot, 0));
    try std.testing.expect(completed(.{ .known = 10 }, snapshot));
}

test "download accounting: known discovery ignores stale counts and clamps hostile counters" {
    var snapshot = test_snapshot();
    snapshot.total_bytes = std.math.maxInt(u64);
    snapshot.verified_bytes = std.math.maxInt(u64);
    snapshot.written_bytes = std.math.maxInt(u64);
    try std.testing.expectEqual(@as(u64, 7), remaining(.{ .known = 7 }, snapshot, 0));
    snapshot.phase = .verifying;
    snapshot.total_bytes = 2;
    try std.testing.expectEqual(@as(u64, 5), remaining(.{ .known = 7 }, snapshot, 0));
    snapshot.total_bytes = std.math.maxInt(u64);
    try std.testing.expectEqual(@as(u64, 0), remaining(.{ .known = 7 }, snapshot, 0));
    try std.testing.expect(!completed(.{ .known = 7 }, snapshot));
    snapshot.phase = .completed;
    try std.testing.expect(!completed(.{ .known = 7 }, snapshot));
}

test "download accounting: hydration retains incomplete empty selections" {
    var snapshot = test_snapshot();
    snapshot.phase = .verifying;
    var scope: Scope = .unknown;
    try std.testing.expectEqual(@as(u64, 1), remaining(scope, snapshot, 0));
    try std.testing.expect(!completed(scope, snapshot));
    scope = .{ .known = 100 };
    try std.testing.expectEqual(@as(u64, 100), remaining(scope, snapshot, 0));
    snapshot.phase = .completed;
    try std.testing.expect(!completed(scope, snapshot));
    snapshot.total_bytes = 100;
    snapshot.verified_bytes = 100;
    try std.testing.expectEqual(@as(u64, 0), remaining(scope, snapshot, 0));
    try std.testing.expect(!completed(scope, snapshot));
    snapshot.written_bytes = 1;
    try std.testing.expect(completed(scope, snapshot));
}

test "download accounting: zero length and resumed torrents emit no duplicate completion" {
    var snapshot = test_snapshot();
    snapshot.phase = .completed;
    try std.testing.expectEqual(@as(u64, 0), remaining(.{ .known = 0 }, snapshot, 1));
    try std.testing.expect(!completed(.{ .known = 0 }, snapshot));
    snapshot.total_bytes = std.math.maxInt(u64);
    snapshot.verified_bytes = std.math.maxInt(u64);
    try std.testing.expectEqual(
        @as(u64, 0),
        remaining(.{ .known = std.math.maxInt(u64) }, snapshot, 1),
    );
    try std.testing.expect(!completed(.{ .known = std.math.maxInt(u64) }, snapshot));
    snapshot.verified_bytes -= 1;
    snapshot.written_bytes = 1;
    try std.testing.expectEqual(
        @as(u64, 1),
        remaining(.{ .known = std.math.maxInt(u64) }, snapshot, 0),
    );
    try std.testing.expect(!completed(.{ .known = std.math.maxInt(u64) }, snapshot));
}

const AccountingCase = struct {
    snapshot: progress.Snapshot,
    initial_left_bytes: u64,
    global_total_bytes: u64,
};

fn accounting_case(smith: *std.testing.Smith) AccountingCase {
    const mode = smith.index(8);
    var result: AccountingCase = .{
        .snapshot = .{
            .phase = std.meta.tags(progress.Phase)[smith.index(std.meta.tags(progress.Phase).len)],
            .total_bytes = smith.value(u64),
            .verified_bytes = smith.value(u64),
            .written_bytes = smith.value(u64),
            .piece_count = smith.value(u32),
            .output_opened = smith.value(bool),
        },
        .initial_left_bytes = smith.value(u64),
        .global_total_bytes = smith.value(u64),
    };
    const snapshot = &result.snapshot;
    switch (mode) {
        0 => {},
        1, 4 => {
            result.global_total_bytes = @max(result.global_total_bytes, 1);
            snapshot.phase = .completed;
            snapshot.total_bytes = result.global_total_bytes;
            snapshot.verified_bytes = result.global_total_bytes;
            snapshot.written_bytes = if (mode == 4) 0 else @max(snapshot.written_bytes, 1);
        },
        2 => {
            result.global_total_bytes = @max(result.global_total_bytes, 1);
            snapshot.phase = .completed;
            snapshot.total_bytes %= result.global_total_bytes;
            snapshot.verified_bytes = snapshot.total_bytes;
            snapshot.written_bytes = @max(snapshot.written_bytes, 1);
        },
        3 => {
            result.global_total_bytes = @max(result.global_total_bytes, 1);
            snapshot.phase = .verifying;
            snapshot.total_bytes = 0;
            snapshot.verified_bytes = 0;
            snapshot.written_bytes = 0;
        },
        5 => {
            snapshot.phase = .discovering;
            snapshot.total_bytes = std.math.maxInt(u64);
            snapshot.verified_bytes = std.math.maxInt(u64);
        },
        6 => {
            const extremes = [_]u64{ 0, 1, std.math.maxInt(u64) - 1, std.math.maxInt(u64) };
            result.global_total_bytes = extremes[smith.index(extremes.len)];
            snapshot.total_bytes = extremes[smith.index(extremes.len)];
            snapshot.verified_bytes = extremes[smith.index(extremes.len)];
            snapshot.written_bytes = extremes[smith.index(extremes.len)];
        },
        7 => {
            result.global_total_bytes = @max(result.global_total_bytes, 1);
            snapshot.phase = if (smith.value(bool)) .completed else .transferring;
            snapshot.total_bytes = result.global_total_bytes;
            snapshot.verified_bytes = result.global_total_bytes - 1;
            snapshot.written_bytes = 1;
        },
        else => {},
    }
    return result;
}

fn fuzz_accounting(_: void, smith: *std.testing.Smith) !void {
    const generated = accounting_case(smith);
    const snapshot = generated.snapshot;
    const initial_left_bytes = generated.initial_left_bytes;
    const global_total_bytes = generated.global_total_bytes;
    const legacy = if (snapshot.phase == .discovering)
        initial_left_bytes
    else
        snapshot.total_bytes -| snapshot.verified_bytes;
    try std.testing.expectEqual(legacy, remaining(.progress, snapshot, initial_left_bytes));
    try std.testing.expectEqual(
        @max(initial_left_bytes, 1),
        remaining(.unknown, snapshot, initial_left_bytes),
    );
    try std.testing.expect(!completed(.unknown, snapshot));
    const scope: Scope = .{ .known = global_total_bytes };
    const left = remaining(scope, snapshot, initial_left_bytes);
    try std.testing.expect(left <= global_total_bytes);
    if (snapshot.phase == .discovering) {
        try std.testing.expectEqual(global_total_bytes, left);
    } else {
        const reliable_bytes = @min(snapshot.verified_bytes, snapshot.total_bytes);
        const difference_bytes = @as(u128, global_total_bytes) -
            @min(@as(u128, global_total_bytes), reliable_bytes);
        try std.testing.expectEqual(@as(u64, @intCast(difference_bytes)), left);
    }
    const selected_done = snapshot.phase == .completed and snapshot.written_bytes > 0 and
        snapshot.verified_bytes == snapshot.total_bytes;
    try std.testing.expectEqual(selected_done, completed(.progress, snapshot));
    try std.testing.expectEqual(
        selected_done and snapshot.total_bytes == global_total_bytes,
        completed(scope, snapshot),
    );
    if (snapshot.total_bytes < global_total_bytes) {
        try std.testing.expect(!completed(scope, snapshot));
        try std.testing.expect(left >= global_total_bytes - snapshot.total_bytes);
    }
    if (completed(scope, snapshot)) try std.testing.expectEqual(@as(u64, 0), left);
}

test "download accounting: bounded model fuzz separates partial and global completion" {
    try std.testing.fuzz({}, fuzz_accounting, .{});
    var random = std.Random.Xoshiro256.init(0xacc0_0171_6015_2026);
    var input: [128]u8 = undefined;
    for (0..256) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_accounting({}, &smith);
    }
}
