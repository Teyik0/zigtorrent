const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const seed_mode = @import("seed_mode.zig");
const seed = @import("seed.zig");
const v2_seed = @import("v2_seed.zig");
const source_return = @import("engine_source_return_test.zig");

const Format = source_return.Format;
const Engine = engine_module.Engine;
const Slot = @typeInfo(@FieldType(Engine, "slots")).pointer.child;
const piece_bytes_len = 16384;
const pieces_count = 16;
const poll_ms = 10;
const wait_ms_max = 20_000;
const margin_ms = seed_mode.source_change_margin_ns / std.time.ns_per_ms + 100;

const Change = enum { none, date, replaced, damage_served, recheck, date_while_downloading };

const Check = struct {
    fixture: source_return.Fixture = undefined,
    format: Format,
    dynamic: bool,

    fn slot(self: *Check) !*Slot {
        for (self.fixture.leecher.slots) |*value|
            if (value.handle == self.fixture.handle and value.state != .empty) return value;
        return error.InvalidTransferHandle;
    }

    fn start(self: *Check, change: Change) !void {
        const fixture = &self.fixture;
        try fixture.open_seed();
        var path: [engine_module.path_bytes_max]u8 = undefined;
        const torrent = fixture.torrent[0..fixture.torrent_len];
        fixture.handle = try fixture.leecher.start(.{
            .magnet = fixture.magnet[0..fixture.magnet_len],
            .torrent = torrent,
            .output_path = try fixture.path("output", &path),
            .keep_discovering = true,
            .dynamic_selection = self.dynamic,
            .seed_after_download = .{},
            .timeout_ms = 2 * wait_ms_max,
        });
        const limited = change == .date_while_downloading;
        if (limited) _ = try fixture.leecher.set_rate_limits(fixture.handle, .{
            .download_limit_bytes_s = 2 * piece_bytes_len,
        });
        try fixture.give_once();
        if (limited) try self.change_while_downloading();
        try self.wait_whole();
    }

    fn change_while_downloading(self: *Check) !void {
        const fixture = &self.fixture;
        try fixture.wait_pieces(1);
        const live = &(try self.slot()).live;
        const file: u8 = for (0..pieces_count) |index| {
            const mask = @as(u8, 0x80) >> @intCast(index % 8);
            if (live.verified[index / 8].load(.acquire) & mask != 0) break @intCast(index);
        } else return error.TestUnexpectedResult;
        try self.move_date('a' + file);
        try std.testing.expect(!live.verified_complete());
        _ = try fixture.leecher.set_rate_limits(fixture.handle, .{});
    }

    fn wait_whole(self: *Check) !void {
        try self.fixture.wait_pieces(pieces_count);
        const end_ms = now_ms() + wait_ms_max;
        while (now_ms() < end_ms) {
            self.fixture.leecher.tick();
            const snapshot = try self.fixture.leecher.snapshot(self.fixture.handle);
            if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
            const phase = snapshot.progress.phase;
            if (phase == .seeding or (self.keeps_downloading() and phase == .completed)) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn keeps_downloading(self: *const Check) bool {
        return self.dynamic and self.format != .v1;
    }

    fn move_date(self: *Check, name: u8) !void {
        var bytes: [16]u8 = undefined;
        const path = try std.fmt.bufPrint(&bytes, "output/{c}", .{name});
        const mode: Io.Dir.OpenFileOptions.Mode = .read_write;
        const file = try self.fixture.temporary.dir.openFile(testing_io, path, .{ .mode = mode });
        defer file.close(testing_io);
        const day: Io.Timestamp = .fromNanoseconds(std.time.ns_per_day);
        try file.setTimestamps(testing_io, .{ .modify_timestamp = .{ .new = day } });
    }

    fn apply(self: *Check, change: Change) !void {
        const fixture = &self.fixture;
        switch (change) {
            .none, .damage_served, .date_while_downloading => {},
            .date => try self.move_date('a'),
            .replaced => {
                const dir = fixture.temporary.dir;
                const bytes: [piece_bytes_len]u8 = @splat('0');
                try dir.writeFile(testing_io, .{ .sub_path = "next", .data = &bytes });
                try dir.rename("next", dir, "output/a", testing_io);
            },
            .recheck => _ = try fixture.leecher.force_recheck(fixture.handle, 0),
        }
    }

    fn pause(self: *Check) !void {
        _ = try self.fixture.leecher.pause(self.fixture.handle);
    }

    fn resumed_unread(self: *Check) !bool {
        _ = try self.fixture.leecher.resume_transfer(self.fixture.handle);
        try self.wait_whole();
        const unread = (try self.slot()).files_unchanged;
        const expected: u32 = if (unread) 0 else pieces_count;
        try std.testing.expectEqual(expected, try self.read_count());
        return unread;
    }

    fn read_count(self: *Check) !u32 {
        const value = try self.slot();
        if (!value.done_after_flush.load(.acquire)) return value.live.pieces_checked.load(.acquire);
        const bytes = &value.active.?.auto_seed.bytes;
        const verified = if (self.format == .v1)
            &@as(*seed.Workspace, @ptrCast(bytes)).verified
        else
            &@as(*v2_seed.Workspace, @ptrCast(bytes)).verified;
        var count: u32 = 0;
        for (0..pieces_count) |index| count += @intFromBool(verified.has(@intCast(index)));
        return count;
    }

    fn run(self: *Check, change: Change) !void {
        try self.start(change);
        if (change == .damage_served)
            (try self.slot()).seed_monitor.damage_served.store(true, .release);
        if (change != .recheck) try self.pause();
        try self.apply(change);
        if (change == .recheck) {
            try self.wait_whole();
            try self.pause();
        }
        if (change != .none) try testing_io.sleep(.fromMilliseconds(margin_ms), .awake);
        const unread = try self.resumed_unread();
        try std.testing.expectEqual(change == .none or change == .recheck, unread);
        try self.pause();
        try std.testing.expect(try self.resumed_unread());
        try self.fixture.expect_output();
    }
};

fn now_ms() i64 {
    return Io.Clock.awake.now(testing_io).toMilliseconds();
}

fn check_kept(format: Format, dynamic: bool) !void {
    for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("{t}, dynamic {}, change {t}\n", .{ format, dynamic, change });
        const check = try std.testing.allocator.create(Check);
        defer std.testing.allocator.destroy(check);
        check.* = .{ .format = format, .dynamic = dynamic };
        try check.fixture.init(format);
        defer check.fixture.deinit();
        defer check.fixture.tracker.socket.close(testing_io);
        try check.run(change);
    }
}

test "engine keep files: a resumed v1 download that seeds reads only changed files again" {
    try check_kept(.v1, false);
}

test "engine keep files: a resumed v2 download that seeds reads only changed files again" {
    try check_kept(.v2, false);
}

test "engine keep files: a resumed hybrid download that seeds reads only changed files again" {
    try check_kept(.hybrid, false);
}

test "engine keep files: a resumed dynamic v1 download reads only changed files again" {
    try check_kept(.v1, true);
}

test "engine keep files: a resumed dynamic v2 download reads only changed files again" {
    try check_kept(.v2, true);
}

test "engine keep files: a resumed dynamic hybrid download reads only changed files again" {
    try check_kept(.hybrid, true);
}
