const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const metainfo = @import("../torrent/metainfo.zig");
const table = @import("../torrent/file_policy.zig");
const scheduler_module = @import("../torrent/scheduler.zig");
const controller_module = @import("file_policy.zig");
const files = @import("../storage/files.zig");
const local_failure = @import("swarm.zig").local_failure;
const reselection = @import("../storage/reselection.zig");
const stage = @import("../storage/piece_stage.zig");
const live_module = @import("stream.zig");
const progress_module = @import("progress.zig");
const stream_plan = @import("stream_plan.zig");
const stream_reservations = @import("stream_reservations.zig");
const stream_fences = @import("stream_fences.zig");

pub const State = struct {
    generation: u64 = 0,
    priorities: []u8 = &.{},
    first_last: bool = false,
    counters: table.Counters = .{},
};

pub const Context = struct {
    io: Io,
    torrent: metainfo.Torrent,
    controller: *controller_module.Controller,
    storage: files.Storage,
    live: ?*live_module.Live,
    progress: ?*progress_module.Progress,
    verified: []u8,
    wanted: []u8,
    priorities: []u8,
    piece: []u8,
    stage_workspace: *stage.Workspace,
    scheduler: *scheduler_module.SwarmScheduler,
    state: *State,
    deadline_ms: i64,
    streams: ?*stream_plan.Plan = null,
    live_priorities: ?[]const u8 = null,
    retain_leases: bool = false,

    pub fn reselect(self: Context) !void {
        try self.select_applied();
    }

    pub fn initialize(self: Context, selected: u64) !void {
        try self.controller.configure(self.io, self.torrent.files.len, selected);
        if (self.streams) |plan| {
            try self.controller.enable_streams(self.io, self.torrent.piece_count());
            plan.reservations = try self.controller.stream_view(self.io);
            plan.revision = self.controller.stream_state(self.io).processed_revision;
        }
        const snapshot = self.controller.snapshot(self.io);
        const worker = self.controller.worker_table();
        _ = try self.controller.copy_applied_priorities(self.io, worker);
        self.state.* = .{
            .generation = snapshot.applied_generation,
            .priorities = worker,
            .first_last = snapshot.first_last,
        };
        if (self.live) |live| live.attach_selection(
            self.controller.live_set(),
            snapshot.selected_files,
            try self.controller.copy_selected(self.io, self.controller.scratch_set()),
        );
        try self.select_applied();
        try self.recount();
        try self.publish_stream_progress();
        self.controller.deadline_ms.store(self.deadline_ms, .release);
    }

    pub fn apply(self: Context, update: controller_module.Update) !void {
        var report: reselection.Report = .{};
        var failure: ?anyerror = null;
        if (self.live) |live| try live.storage_mutex.lock(self.io);
        defer if (self.live) |live| live.storage_mutex.unlock(self.io);
        _ = reselection.reselect_set(self.io, self.storage, self.torrent, update.selected, .{
            .verified = self.verified,
            .piece = self.piece,
            .stage = self.stage_workspace,
        }, .{ .deadline_ms = self.deadline_ms, .report = &report }) catch |err| blk: {
            failure = local_failure(err);
            break :blk report;
        };
        try self.controller.record_storage_report(self.io, update.generation, .{
            .created_files = report.created_mask,
            .created_count = report.created_count,
            .invalidated_pieces = report.invalidated_pieces,
            .recovered_pieces = report.recovered_pieces,
        });
        if (report.invalidated_pieces != 0) self.controller.invalidate_streams(self.io);
        try self.publish_verified();
        if (failure) |err| {
            try self.recount();
            try self.select_applied();
            try self.controller.finalize_failure(self.io, update.generation, err);
            if (err == error.Canceled) return err;
            return;
        }
        @memcpy(self.state.priorities, update.priorities);
        self.state.generation = update.generation;
        self.state.first_last = update.first_last;
        try self.select_applied();
        self.state.counters = try table.counters(self.torrent, self.vector(), self.verified);
        try self.controller.finalize_success(self.io, update.generation, self.state.counters);
        if (self.live) |live| live.publish_selection(update.selected_files, update.selected);
    }

    pub fn retarget(self: Context, update: controller_module.Update) !void {
        std.debug.assert(self.retain_leases);
        @memcpy(self.state.priorities, update.priorities);
        self.state.generation = update.generation;
        self.state.first_last = update.first_last;
        try self.select_applied();
        self.state.counters = try table.counters(self.torrent, self.vector(), self.verified);
        try self.controller.finalize_success(self.io, update.generation, self.state.counters);
        if (self.live) |live| live.publish_selection(update.selected_files, update.selected);
    }

    pub fn fail_update(self: Context, generation: u64, failure: anyerror) void {
        const snapshot = self.controller.snapshot(self.io);
        if (snapshot.applying and snapshot.requested_generation == generation)
            self.controller.finalize_failure(self.io, generation, failure) catch {};
    }

    pub fn finish(self: Context) !void {
        try self.check_deadline();
        const captured: ?stream_fences.Capture = if (self.streams != null)
            try self.controller.prepare_stream_flush(
                self.io,
                Io.Clock.awake.now(self.io).toMilliseconds(),
                self.verified,
            )
        else
            null;
        self.sync_storage() catch |err| {
            if (captured) |capture| self.controller.fail_stream_flush(self.io, capture, err);
            return err;
        };
        if (captured) |capture| {
            self.controller.complete_stream_flush(
                self.io,
                capture,
                Io.Clock.awake.now(self.io).toMilliseconds(),
            ) catch |err| {
                self.controller.fail_stream_flush(self.io, capture, err);
                return err;
            };
        }
        if (try self.controller.mark_complete(self.io, self.state.generation)) {
            if (self.progress) |progress| progress.completed();
        }
        if (self.scheduler.complete()) self.controller.deadline_ms.store(0, .release);
    }

    fn sync_storage(self: Context) !void {
        const written_bytes = if (self.progress) |progress| progress.begin_flush() else 0;
        if (self.live) |live| try live.storage_mutex.lock(self.io);
        defer if (self.live) |live| live.storage_mutex.unlock(self.io);
        try self.storage.sync(self.io);
        if (self.progress) |progress| progress.flushed(written_bytes);
        try self.check_deadline();
    }

    pub fn count_piece(self: Context, index: u32) !void {
        const bytes = try table.selected_bytes_in_piece(self.torrent, self.vector(), index);
        if (bytes != 0) {
            self.state.counters.verified_bytes = try std.math.add(
                u64,
                self.state.counters.verified_bytes,
                bytes,
            );
            self.state.counters.verified_pieces = try std.math.add(
                u32,
                self.state.counters.verified_pieces,
                1,
            );
            try self.controller.update_counts(self.io, self.state.generation, self.state.counters);
        }
        try self.publish_stream_progress();
    }

    pub fn publish_stream_progress(self: Context) !void {
        const plan = self.streams orelse return;
        try self.controller.stream_progress(
            self.io,
            plan.revision,
            self.scheduler.target_count - self.scheduler.completed_count,
            self.verified,
        );
    }

    pub fn rebuild_streams(
        self: Context,
        pool: *const stream_reservations.Pool,
        revision: u64,
    ) !void {
        const plan = self.streams orelse return error.StreamNotReady;
        _ = try table.build(self.torrent, self.vector(), self.state.first_last, .{
            .priorities = self.priorities,
            .wanted = self.wanted,
        });
        try plan.rebuild(pool, revision);
        try self.select_effective();
    }

    fn check_deadline(self: Context) !void {
        try self.io.checkCancel();
        if (Io.Clock.awake.now(self.io).toMilliseconds() >= self.deadline_ms)
            return error.Timeout;
    }

    fn vector(self: Context) []const u8 {
        if (self.state.priorities.len != self.torrent.files.len)
            self.state.priorities = self.controller.worker_table();
        return self.state.priorities[0..self.torrent.files.len];
    }

    fn recount(self: Context) !void {
        self.state.counters = try table.counters(self.torrent, self.vector(), self.verified);
        try self.controller.update_counts(self.io, self.state.generation, self.state.counters);
    }

    fn select_applied(self: Context) !void {
        _ = try table.build(self.torrent, self.vector(), self.state.first_last, .{
            .priorities = self.priorities,
            .wanted = self.wanted,
        });
        if (self.streams) |plan| try plan.rebuild(&plan.reservations, plan.revision);
        try self.select_effective();
    }

    fn select_effective(self: Context) !void {
        const count = self.torrent.piece_count();
        const length = (count + 7) / 8;
        self.merge_live();
        if (self.streams) |plan| {
            const selection: scheduler_module.StreamSelection = .{
                .wanted = self.wanted[0..length],
                .priorities = self.priorities[0..count],
                .required = plan.buffers.required,
                .urgent = plan.buffers.urgent,
            };
            if (self.retain_leases) return self.scheduler.retarget_streams(selection);
            return self.scheduler.select_streams(selection);
        }
        const wanted = self.wanted[0..length];
        const priorities = self.priorities[0..count];
        if (self.retain_leases) return self.scheduler.retarget_priorities(wanted, priorities);
        return self.scheduler.select_priorities(wanted, priorities);
    }

    fn merge_live(self: Context) void {
        const explicit = self.live_priorities orelse return;
        const count = self.torrent.piece_count();
        if (explicit.len < count) return;
        for (self.priorities[0..count], explicit[0..count], 0..) |*priority, value, index| {
            if (priority.* == 0) continue;
            priority.* = value;
            if (value != 0) continue;
            const piece: u32 = @intCast(index);
            if (self.streams) |plan| {
                if (has_bit(plan.buffers.required, piece) or has_bit(plan.buffers.urgent, piece))
                    continue;
            }
            self.wanted[index / 8] &= ~(@as(u8, 0x80) >> @intCast(index % 8));
        }
    }

    fn publish_verified(self: Context) !void {
        if (self.live) |live| try live.publish_verified(self.verified);
        if (self.progress) |progress| progress.verified(self.torrent, self.verified);
    }
};

fn has_bit(bits: []const u8, index: u32) bool {
    if (index / 8 >= bits.len) return false;
    return bits[index / 8] & (@as(u8, 0x80) >> @intCast(index % 8)) != 0;
}

const TestFixture = struct {
    source: [42]u8 = undefined,
    entries: [2]metainfo.File = .{
        .{ .length_bytes = 2, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 3, .path_components_start = 1, .path_components_count = 1 },
    },
    paths: [2]@import("../bencode.zig").Span = .{
        .{ .start = 40, .end = 41 }, .{ .start = 41, .end = 42 },
    },
    storage_workspace: files.Workspace = .{},
    controller: controller_module.Controller = .{},
    controller_streams: controller_module.StreamStorage = undefined,
    state: State = .{},
    scheduler: scheduler_module.SwarmScheduler = undefined,
    verified: [1]u8 = .{0xc0},
    wanted: [1]u8 = undefined,
    required: [1]u8 = undefined,
    urgent: [1]u8 = undefined,
    priorities: [2]u8 = undefined,
    piece: [stage.range_bytes_max]u8 = undefined,
    stage_workspace: stage.Workspace = undefined,
    progress: progress_module.Progress = .{},
    live: live_module.Live = .{},

    fn torrent(self: *TestFixture) metainfo.Torrent {
        self.controller.attach_streams(&self.controller_streams);
        std.crypto.hash.Sha1.hash("abc", self.source[0..20], .{});
        std.crypto.hash.Sha1.hash("de", self.source[20..40], .{});
        @memcpy(self.source[40..], "ac");
        return .{
            .source = &self.source,
            .files = &self.entries,
            .path_components = &self.paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = 0, .end = 40 },
            .length_bytes = 5,
            .piece_length_bytes = 3,
            .info_hash = @splat(7),
            .multi_file = true,
        };
    }

    fn context(self: *TestFixture, io: Io, storage: files.Storage) Context {
        return .{
            .io = io,
            .torrent = self.torrent(),
            .controller = &self.controller,
            .storage = storage,
            .live = &self.live,
            .progress = &self.progress,
            .verified = &self.verified,
            .wanted = &self.wanted,
            .priorities = &self.priorities,
            .piece = &self.piece,
            .stage_workspace = &self.stage_workspace,
            .scheduler = &self.scheduler,
            .state = &self.state,
            .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 5000,
        };
    }

    fn open(self: *TestFixture, dir: Io.Dir, selected: u64) !files.Storage {
        const io = testing_io;
        var parent: [4096]u8 = undefined;
        const length = try dir.realPath(io, &parent);
        var path: [4096]u8 = undefined;
        const storage = try files.open(io, self.torrent(), .{
            .path = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..length]}),
            .selected_files = selected,
            .dynamic_selection = true,
        }, &self.storage_workspace);
        self.scheduler = try scheduler_module.SwarmScheduler.init(2, &self.verified);
        self.progress.metadata(5, 2);
        return storage;
    }
};

test "swarm policy: completed empty and reopened targets retain verified boundary data" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 1);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    const context = fixture.context(io, storage);
    try context.initialize(1);
    try context.finish();
    try std.testing.expect(controller_module.is_complete(fixture.controller.snapshot(io)));
    const empty = try fixture.controller.request(io, &.{ 0, 0 }, false);
    try context.apply((try fixture.controller.take_update(io)).?);
    try std.testing.expectEqual(empty, fixture.state.generation);
    try std.testing.expect(!controller_module.is_complete(fixture.controller.snapshot(io)));
    try context.finish();
    try std.testing.expect(controller_module.is_complete(fixture.controller.snapshot(io)));
    const activated = try fixture.controller.request(io, &.{ 0, 7 }, true);
    try context.apply((try fixture.controller.take_update(io)).?);
    try std.testing.expectEqual(activated, fixture.state.generation);
    try std.testing.expectEqual(@as(u64, 3), fixture.state.counters.verified_bytes);
    try std.testing.expectEqual(@as(u32, 2), fixture.state.counters.verified_pieces);
    try std.testing.expectEqual(@as(u64, 2), fixture.controller.snapshot(io).created_files);
    try std.testing.expectEqual(@as(u64, 2), fixture.live.selected_files.load(.acquire));
    try context.finish();
    const file = try temporary.dir.openFile(io, "output/c", .{});
    defer file.close(io);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(io, &bytes, 0));
    try std.testing.expectEqualStrings("cde", &bytes);
}

test "swarm policy: live piece priorities merge with file priorities and keep leases" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    fixture.verified[0] = 0;
    const storage = try fixture.open(temporary.dir, 3);
    defer storage.close(io);
    var context = fixture.context(io, storage);
    context.live_priorities = &.{ 6, 0 };
    try context.initialize(3);
    try std.testing.expectEqual(@as(u32, 1), fixture.scheduler.target_count);
    try std.testing.expectEqualSlices(u8, &.{ 6, 0 }, &fixture.priorities);
    try std.testing.expectEqual(@as(u8, 0x80), fixture.wanted[0]);
    try std.testing.expectEqual(@as(?u32, 0), try fixture.scheduler.claim(0, &.{0xc0}, 0));
    try std.testing.expectError(error.WorkerBusy, context.reselect());
    context.retain_leases = true;
    context.live_priorities = null;
    try context.reselect();
    try std.testing.expectEqual(@as(u32, 2), fixture.scheduler.target_count);
    try std.testing.expectEqual(@as(?u32, 0), fixture.scheduler.leases[0]);
    try std.testing.expectEqual(@as(u8, 0xc0), fixture.wanted[0]);
}

test "swarm policy: a priority update that keeps the file set retargets with leases kept" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    fixture.verified[0] = 0;
    const storage = try fixture.open(temporary.dir, 3);
    defer storage.close(io);
    var context = fixture.context(io, storage);
    try context.initialize(3);
    try fixture.controller.enable_streams(io, 2);
    try std.testing.expectEqual(@as(?u32, 0), try fixture.scheduler.claim(0, &.{0xc0}, 0));
    const now_ms = Io.Clock.awake.now(io).toMilliseconds();
    const kept = try fixture.controller.request(io, &.{ 1, 7 }, true);
    const work = switch (try fixture.controller.take_retargetable_work(io, now_ms)) {
        .work => |value| value,
        .restart, .idle => return error.TestUnexpectedResult,
    };
    context.retain_leases = true;
    try context.retarget(work.policy.?);
    try std.testing.expectEqual(@as(?u32, 0), fixture.scheduler.leases[0]);
    try std.testing.expectEqual(kept, fixture.state.generation);
    try std.testing.expect(fixture.state.first_last);
    const applied = fixture.controller.snapshot(io);
    try std.testing.expectEqual(kept, applied.applied_generation);
    try std.testing.expect(!applied.applying and !applied.pending);
    try fixture.controller.stream_applied(io, work.stream.revision);
    _ = try fixture.controller.request(io, &.{ 0, 7 }, false);
    try std.testing.expect(try fixture.controller.take_retargetable_work(io, now_ms) == .restart);
    try std.testing.expect(fixture.controller.snapshot(io).pending);
}

const TestSyncFailure = struct {
    fn sync(_: ?*anyopaque, _: Io.File) Io.File.SyncError!void {
        return error.NoSpaceLeft;
    }
};

test "swarm policy: materialization failure reports created files and retains applied routing" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 0);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    const context = fixture.context(io, storage);
    try context.initialize(0);
    const generation = try fixture.controller.request(io, &.{ 0, 7 }, false);
    var vtable = io.vtable.*;
    vtable.fileSync = TestSyncFailure.sync;
    const failing_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try fixture.context(failing_io, storage).apply((try fixture.controller.take_update(io)).?);
    const snapshot = fixture.controller.snapshot(io);
    try std.testing.expectEqual(error.NoSpaceLeft, snapshot.failure.?);
    try std.testing.expectEqual(@as(u64, 2), snapshot.created_files);
    try std.testing.expectEqual(generation, snapshot.requested_generation);
    try std.testing.expectEqual(@as(u64, 1), snapshot.applied_generation);
    try std.testing.expectEqual(@as(u64, 0), snapshot.selected_files);
    try std.testing.expect(!fixture.storage_workspace.entries[1].materialized);
    try std.testing.expectEqual(@as(u64, 0), fixture.state.counters.target_bytes);
    try std.testing.expect(!controller_module.is_complete(snapshot));
}

test "swarm policy: failed final sync cannot publish durable completion" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 1);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    try fixture.context(io, storage).initialize(1);
    fixture.progress.written(5);
    var vtable = io.vtable.*;
    vtable.fileSync = TestSyncFailure.sync;
    const failing_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try std.testing.expectError(error.NoSpaceLeft, fixture.context(failing_io, storage).finish());
    try std.testing.expectEqual(@as(u64, 0), fixture.controller.snapshot(io).completed_generation);
    try std.testing.expect(!controller_module.is_complete(fixture.controller.snapshot(io)));
    try std.testing.expectEqual(progress_module.Phase.flushing, fixture.progress.snapshot().phase);
}

const TestRequestDuringSync = struct {
    var controller: ?*controller_module.Controller = null;
    var base_io: Io = undefined;
    var requested: bool = false;

    fn sync(_: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        if (!requested) {
            requested = true;
            _ = controller.?.request(base_io, &.{ 0, 0 }, false) catch
                return error.Unexpected;
        }
        return file.sync(base_io);
    }
};

test "swarm policy: a request during final sync prevents completion of the previous intent" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 1);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    try fixture.context(io, storage).initialize(1);
    fixture.progress.written(5);
    TestRequestDuringSync.controller = &fixture.controller;
    TestRequestDuringSync.base_io = io;
    TestRequestDuringSync.requested = false;
    defer TestRequestDuringSync.controller = null;
    var vtable = io.vtable.*;
    vtable.fileSync = TestRequestDuringSync.sync;
    const request_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try fixture.context(request_io, storage).finish();
    const snapshot = fixture.controller.snapshot(io);
    try std.testing.expect(snapshot.pending);
    try std.testing.expectEqual(progress_module.Phase.flushing, fixture.progress.snapshot().phase);
    try std.testing.expectEqual(@as(u64, 2), snapshot.requested_generation);
    try std.testing.expectEqual(@as(u64, 1), snapshot.applied_generation);
    try std.testing.expectEqual(@as(u64, 0), snapshot.completed_generation);
    try std.testing.expect(!controller_module.is_complete(snapshot));
}

const TestPhaseDuringSync = struct {
    var progress: ?*progress_module.Progress = null;
    var base_io: Io = undefined;
    var phase: ?progress_module.Phase = null;

    fn sync(_: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        phase = progress.?.snapshot().phase;
        return file.sync(base_io);
    }
};

test "swarm policy: finishing checked data syncs without leaving the checking phase" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 1);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    try fixture.context(io, storage).initialize(1);
    fixture.progress.verifying();
    TestPhaseDuringSync.progress = &fixture.progress;
    TestPhaseDuringSync.base_io = io;
    TestPhaseDuringSync.phase = null;
    defer TestPhaseDuringSync.progress = null;
    var vtable = io.vtable.*;
    vtable.fileSync = TestPhaseDuringSync.sync;
    const probe_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try fixture.context(probe_io, storage).finish();
    try std.testing.expectEqual(progress_module.Phase.verifying, TestPhaseDuringSync.phase.?);
    try std.testing.expectEqual(progress_module.Phase.completed, fixture.progress.snapshot().phase);
    TestPhaseDuringSync.phase = null;
    try fixture.context(probe_io, storage).finish();
    try std.testing.expectEqual(progress_module.Phase.completed, TestPhaseDuringSync.phase.?);
    fixture.progress.written(5);
    try fixture.context(probe_io, storage).finish();
    try std.testing.expectEqual(progress_module.Phase.flushing, TestPhaseDuringSync.phase.?);
    try std.testing.expectEqual(progress_module.Phase.completed, fixture.progress.snapshot().phase);
}

test "swarm policy: an expired work deadline prevents flush completion" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 0);
    defer storage.close(io);
    var context = fixture.context(io, storage);
    try context.initialize(0);
    context.deadline_ms = 0;
    try std.testing.expectError(error.Timeout, context.finish());
    try std.testing.expectEqual(@as(u64, 0), fixture.controller.snapshot(io).completed_generation);
}

const TestSyncDeadline = struct {
    var base_io: Io = undefined;
    var time_ms: i64 = 0;

    fn now(_: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        return .fromNanoseconds(@as(i96, time_ms) * std.time.ns_per_ms);
    }

    fn sync(_: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        try file.sync(base_io);
        time_ms = 100;
    }
};

test "swarm policy: a flush crossing the work deadline never publishes completion" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 0);
    defer storage.close(io);
    var context = fixture.context(io, storage);
    try context.initialize(0);
    TestSyncDeadline.base_io = io;
    TestSyncDeadline.time_ms = 0;
    var vtable = io.vtable.*;
    vtable.fileSync = TestSyncDeadline.sync;
    vtable.now = TestSyncDeadline.now;
    context.io = .{ .userdata = io.userdata, .vtable = &vtable };
    context.deadline_ms = 100;
    try std.testing.expectError(error.Timeout, context.finish());
    try std.testing.expectEqual(@as(i64, 100), TestSyncDeadline.time_ms);
    try std.testing.expectEqual(@as(u64, 0), fixture.controller.snapshot(io).completed_generation);
}

fn test_now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

fn test_stream_initialize(
    fixture: *TestFixture,
    storage: files.Storage,
    plan: *stream_plan.Plan,
) !Context {
    const io = testing_io;
    fixture.verified[0] = 0;
    fixture.live.selected_files.store(0, .release);
    plan.* = try stream_plan.Plan.init(.{
        .piece_count = 2,
        .buffers = .{
            .wanted = &fixture.wanted,
            .required = &fixture.required,
            .urgent = &fixture.urgent,
            .verified = &fixture.verified,
        },
    });
    var context = fixture.context(io, storage);
    context.streams = plan;
    try context.initialize(0);
    try context.finish();
    return context;
}

fn test_stream_apply(context: Context) !void {
    const now_ms = Io.Clock.awake.now(context.io).toMilliseconds();
    const work = try context.controller.take_stream_work(context.io, now_ms) orelse
        return error.TestMissingStreamWork;
    if (work.policy != null) return error.TestUnexpectedPolicyWork;
    try context.rebuild_streams(&work.stream.reservations, work.stream.revision);
    try context.controller.stream_applied(context.io, work.stream.revision);
    try context.publish_stream_progress();
    context.controller.deadline_ms.store(context.deadline_ms, .release);
}

fn test_stream_admit(context: Context) !u64 {
    const admitted = try context.controller.reserve_range(context.io, .{
        .geometry = .{
            .file_index = 1,
            .piece_count = 2,
            .offset_bytes = 0,
            .length_bytes = 1,
            .required_first_piece = 0,
            .required_end_piece = 1,
            .urgent_first_piece = 0,
            .urgent_end_piece = 2,
        },
        .now_ms = Io.Clock.awake.now(context.io).toMilliseconds(),
    });
    try test_stream_apply(context);
    return admitted.token;
}

test "swarm streams: ignored bytes use sidecar and fence completes before unrelated anticipation" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 0);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var plan: stream_plan.Plan = undefined;
    const context = try test_stream_initialize(fixture, storage, &plan);
    const owner = try test_stream_admit(context);
    const fence = try fixture.controller.request_read_fence(io, owner, test_now_ms(io));
    try test_stream_apply(context);
    try std.testing.expect(!fixture.controller.stream_state(io).needs_flush);
    try std.testing.expectEqual(@as(?u32, 0), try fixture.scheduler.claim(0, &.{0xc0}, 0));
    try std.testing.expect(!try fixture.scheduler.commit(0, 0));
    try fixture.live.mark_verified(0);
    fixture.progress.written(3);
    try context.count_piece(0);
    try std.testing.expect(fixture.controller.stream_state(io).needs_flush);
    const persistent = fixture.controller.snapshot(io);
    try std.testing.expectEqual(@as(u64, 0), persistent.counters.verified_bytes);
    try std.testing.expectEqual(@as(u32, 0), persistent.counters.verified_pieces);
    try context.finish();
    const ready = try fixture.controller.fence_snapshot(io, fence.ticket, test_now_ms(io));
    try std.testing.expectEqual(stream_fences.Status.ready, ready.status);
    try std.testing.expectEqual(@as(u32, 1), fixture.controller.stream_state(io).remaining_pieces);
    try std.testing.expectEqual(context.deadline_ms, fixture.controller.deadline_ms.load(.acquire));
    try std.testing.expectEqual(@as(u64, 0), fixture.live.selected_files.load(.acquire));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0 }, fixture.state.priorities[0..2]);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(io, "output/c", .{}));
    _ = try fixture.controller.release_range(io, owner);
    try test_stream_apply(context);
    try std.testing.expectEqual(@as(u32, 0), fixture.scheduler.target_count);
    try context.finish();
    try std.testing.expectEqual(@as(i64, 0), fixture.controller.deadline_ms.load(.acquire));
}

const StreamSyncProbe = struct {
    var base_io: Io = undefined;
    var policy: *controller_module.Controller = undefined;
    var owner: u64 = 0;
    var during_sync: ?stream_fences.Snapshot = null;

    fn sync(_: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        if (during_sync == null) {
            during_sync = policy.request_read_fence(
                base_io,
                owner,
                test_now_ms(base_io),
            ) catch return error.Unexpected;
        }
        try file.sync(base_io);
    }
};

test "swarm streams: sync acknowledges captured tickets and leaves a newer ticket pending" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 0);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var plan: stream_plan.Plan = undefined;
    var context = try test_stream_initialize(fixture, storage, &plan);
    const owner = try test_stream_admit(context);
    const before = try fixture.controller.request_read_fence(io, owner, test_now_ms(io));
    try test_stream_apply(context);
    _ = try fixture.scheduler.claim(0, &.{0xc0}, 0);
    _ = try fixture.scheduler.commit(0, 0);
    try context.count_piece(0);
    StreamSyncProbe.base_io = io;
    StreamSyncProbe.policy = &fixture.controller;
    StreamSyncProbe.owner = owner;
    StreamSyncProbe.during_sync = null;
    var vtable = io.vtable.*;
    vtable.fileSync = StreamSyncProbe.sync;
    context.io = .{ .userdata = io.userdata, .vtable = &vtable };
    try context.finish();
    const now_ms = test_now_ms(io);
    const first = try fixture.controller.fence_snapshot(io, before.ticket, now_ms);
    try std.testing.expectEqual(stream_fences.Status.ready, first.status);
    const after = StreamSyncProbe.during_sync orelse return error.TestMissingFence;
    const pending = try fixture.controller.fence_snapshot(io, after.ticket, now_ms);
    try std.testing.expectEqual(stream_fences.Status.pending, pending.status);
    context.io = io;
    try test_stream_apply(context);
    try context.finish();
    const completed = try fixture.controller.fence_snapshot(io, after.ticket, test_now_ms(io));
    try std.testing.expectEqual(stream_fences.Status.ready, completed.status);
}

test "swarm streams: failed sync fails captured fences and preserves persistent completion" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 0);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var plan: stream_plan.Plan = undefined;
    var context = try test_stream_initialize(fixture, storage, &plan);
    const owner = try test_stream_admit(context);
    const requested = try fixture.controller.request_read_fence(io, owner, test_now_ms(io));
    try test_stream_apply(context);
    _ = try fixture.scheduler.claim(0, &.{0xc0}, 0);
    _ = try fixture.scheduler.commit(0, 0);
    try context.count_piece(0);
    var vtable = io.vtable.*;
    vtable.fileSync = TestSyncFailure.sync;
    context.io = .{ .userdata = io.userdata, .vtable = &vtable };
    try std.testing.expectError(error.NoSpaceLeft, context.finish());
    const failed = try fixture.controller.fence_snapshot(io, requested.ticket, test_now_ms(io));
    try std.testing.expectEqual(stream_fences.Status.failed, failed.status);
    try std.testing.expectEqual(error.NoSpaceLeft, failed.failure.?);
    try std.testing.expect(controller_module.is_complete(fixture.controller.snapshot(io)));
}

test "swarm streams: invalidated storage cancels old fence and new proof needs a fresh flush" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(TestFixture);
    defer std.testing.allocator.destroy(fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    const storage = try fixture.open(temporary.dir, 0);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var plan: stream_plan.Plan = undefined;
    const context = try test_stream_initialize(fixture, storage, &plan);
    const owner = try test_stream_admit(context);
    const fence = try fixture.controller.request_read_fence(io, owner, test_now_ms(io));
    try test_stream_apply(context);
    _ = try fixture.scheduler.claim(0, &.{0xc0}, 0);
    _ = try fixture.scheduler.commit(0, 0);
    try context.count_piece(0);
    try context.finish();
    const before = try fixture.controller.fence_snapshot(io, fence.ticket, test_now_ms(io));
    try std.testing.expectEqual(stream_fences.Status.ready, before.status);
    try storage.write(io, "BAD", 0);
    _ = try fixture.controller.request(io, &.{ 4, 0 }, false);
    const work = (try fixture.controller.take_stream_work(io, test_now_ms(io))).?;
    try context.apply(work.policy.?);
    try context.rebuild_streams(&work.stream.reservations, work.stream.revision);
    try fixture.controller.stream_applied(io, work.stream.revision);
    try context.publish_stream_progress();
    try std.testing.expectEqual(@as(u32, 1), fixture.controller.snapshot(io).invalidated_pieces);
    try std.testing.expectEqual(@as(u8, 0), fixture.verified[0]);
    try std.testing.expectEqual(@as(u8, 0), fixture.live.verified[0].load(.acquire));
    const invalidated = try fixture.controller.fence_snapshot(io, fence.ticket, test_now_ms(io));
    try std.testing.expectEqual(stream_fences.Status.cancelled, invalidated.status);
    try storage.write(io, "abc", 0);
    _ = try fixture.scheduler.claim(0, &.{0xc0}, 0);
    _ = try fixture.scheduler.commit(0, 0);
    try context.count_piece(0);
    const repaired = try fixture.controller.fence_snapshot(io, fence.ticket, test_now_ms(io));
    try std.testing.expectEqual(stream_fences.Status.cancelled, repaired.status);
    const renewed = try fixture.controller.request_read_fence(io, owner, test_now_ms(io));
    try test_stream_apply(context);
    const pending = try fixture.controller.fence_snapshot(io, renewed.ticket, test_now_ms(io));
    try std.testing.expectEqual(stream_fences.Status.pending, pending.status);
    try context.finish();
    const durable = try fixture.controller.fence_snapshot(io, renewed.ticket, test_now_ms(io));
    try std.testing.expectEqual(stream_fences.Status.ready, durable.status);
}

test {
    _ = @import("file_capacity_test.zig");
}
