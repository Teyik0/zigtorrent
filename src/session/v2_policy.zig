const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const metainfo = @import("../torrent/metainfo_v2.zig");
const layout = @import("../torrent/v2_layout.zig");
const table = @import("../torrent/v2_file_policy.zig");
const controller = @import("file_policy.zig");
const storage_module = @import("../storage/files.zig");
const v2_storage = @import("../storage/v2.zig");
const local_failure = @import("swarm.zig").local_failure;
const reselection = @import("../storage/v2_reselection.zig");
const bitmap = @import("../storage/resume.zig");
const progress_module = @import("progress.zig");
const stream = @import("stream.zig");
const selection = @import("../torrent/selection.zig");
const v2_selection = @import("../torrent/v2_selection.zig");
const stream_plan = @import("stream_plan.zig");
const fences = @import("stream_fences.zig");

pub fn selection_plan(
    io: Io,
    torrent: metainfo.Torrent,
    initial: selection.Files,
    policy: ?*controller.Controller,
) !v2_selection.Plan {
    const active = policy orelse return v2_selection.Plan.init_native(torrent, initial);
    const deferred = active.take_deferred();
    const plan = try v2_selection.Plan.init_native(torrent, if (deferred != null) .{} else initial);
    if (deferred) |value| {
        const start = try real_initial(torrent, value, active.scratch_capacity());
        try active.configure_initial(io, torrent.files.len, start);
    } else if (!active.is_configured(io)) {
        try active.configure(io, torrent.files.len, plan.files);
    }
    try active.enable_streams(io, torrent.piece_count);
    if (torrent.files.len > selection.files_max) return v2_selection.Plan.init_native(torrent, .{});
    return v2_selection.Plan.init_native(torrent, .{
        .explicit = true,
        .bits = active.snapshot(io).selected_files,
    });
}

fn real_initial(
    torrent: metainfo.Torrent,
    deferred: controller.Controller.Deferred,
    scratch: []u64,
) !controller.Initial {
    if (!deferred.v1_indices) return deferred.initial;
    const words = switch (deferred.initial) {
        .words => |values| values,
        else => return error.InvalidFileSelection,
    };
    return .{ .words = try v2_selection.real_words(torrent, .{
        .words = trimmed_words(words),
        .explicit = true,
        .v1_indices = true,
    }, scratch) };
}

fn trimmed_words(words: []const u64) []const u64 {
    var length = words.len;
    while (length > 1 and words[length - 1] == 0) length -= 1;
    return words[0..length];
}

pub const State = struct {
    generation: u64 = 0,
    priorities: []u8 = &.{},
    first_last: bool = false,
    counters: controller.Counters = .{},
};

pub const Context = struct {
    io: Io,
    torrent: metainfo.Torrent,
    policy: *controller.Controller,
    storage: storage_module.Storage,
    live: ?*stream.Live,
    progress: ?*progress_module.Progress,
    global_progress: ?*progress_module.Progress,
    verified: []u8,
    wanted: []u8,
    priorities: []u8,
    piece: []u8,
    state: *State,
    deadline_ms: i64,
    streams: ?*stream_plan.Plan = null,
    attributes: ?*v2_storage.Workspace = null,
    live_scratch: ?[]u8 = null,

    pub fn refresh_live(self: Context) !void {
        if (self.live == null or self.live_scratch == null) return;
        try self.build();
    }

    pub fn initialize(self: Context, mask: u64) !void {
        try self.policy.configure(self.io, self.torrent.files.len, mask);
        if (self.streams) |plan| {
            try self.policy.enable_streams(self.io, self.torrent.piece_count);
            plan.reservations = try self.policy.stream_view(self.io);
            plan.revision = self.policy.stream_state(self.io).processed_revision;
        }
        const snapshot = self.policy.snapshot(self.io);
        const worker = self.policy.worker_table();
        _ = try self.policy.copy_applied_priorities(self.io, worker);
        self.state.* = .{
            .generation = snapshot.applied_generation,
            .priorities = worker,
            .first_last = snapshot.first_last,
        };
        if (self.live) |live| live.attach_selection(
            self.policy.live_set(),
            snapshot.selected_files,
            try self.policy.copy_selected(self.io, self.policy.scratch_set()),
        );
        try self.recount();
        try self.build();
        try self.policy.update_counts(self.io, self.state.generation, self.state.counters);
        try self.publish_stream_progress();
    }

    pub fn apply(self: Context, update: controller.Update) !void {
        var report: reselection.Report = .{};
        var failure: ?anyerror = null;
        if (self.live) |live| try live.storage_mutex.lock(self.io);
        defer if (self.live) |live| live.storage_mutex.unlock(self.io);
        _ = reselection.reselect_set(self.io, self.storage, self.torrent, update.selected, .{
            .verified = self.verified,
            .piece = self.piece,
        }, .{ .deadline_ms = self.deadline_ms, .report = &report }) catch |err| blk: {
            failure = local_failure(err);
            break :blk report;
        };
        try self.policy.record_storage_report(self.io, update.generation, .{
            .created_files = report.created_mask,
            .created_count = report.created_count,
            .invalidated_pieces = report.invalidated_pieces,
            .recovered_pieces = report.recovered_pieces,
        });
        if (failure) |err| {
            try self.recount();
            try self.policy.update_counts(self.io, self.state.generation, self.state.counters);
            try self.policy.finalize_failure(self.io, update.generation, err);
            if (err == error.Canceled) return err;
            return;
        }
        @memcpy(self.state.priorities, update.priorities);
        self.state.generation = update.generation;
        self.state.first_last = update.first_last;
        try self.build();
        try self.recount();
        try self.policy.finalize_success(self.io, update.generation, self.state.counters);
        if (self.live) |live| live.publish_selection(update.selected_files, update.selected);
    }

    pub fn count_piece(self: Context, index: u32) !void {
        const count = try table.selected_bytes_in_piece(self.torrent, self.vector(), index);
        if (count != 0) {
            self.state.counters.verified_bytes = try std.math.add(
                u64,
                self.state.counters.verified_bytes,
                count,
            );
            self.state.counters.verified_pieces = try std.math.add(
                u32,
                self.state.counters.verified_pieces,
                1,
            );
            try self.policy.update_counts(self.io, self.state.generation, self.state.counters);
            if (self.progress) |progress| progress.written(count);
        }
        if (self.global_progress) |progress|
            progress.written((try layout.info_native(self.torrent, index)).length_bytes);
        try self.publish_stream_progress();
    }

    pub fn remaining(self: Context) !u32 {
        if (self.streams) |plan| return plan.remaining();
        return self.state.counters.target_pieces - self.state.counters.verified_pieces;
    }

    pub fn publish_stream_progress(self: Context) !void {
        const plan = self.streams orelse return;
        try self.policy.stream_progress(
            self.io,
            plan.revision,
            try plan.remaining(),
            self.verified,
        );
    }

    pub fn finish(self: Context) !void {
        try self.check_deadline();
        const captured: ?fences.Capture = if (self.streams != null)
            try self.policy.prepare_stream_flush(
                self.io,
                Io.Clock.awake.now(self.io).toMilliseconds(),
                self.verified,
            )
        else
            null;
        self.sync_storage() catch |err| {
            if (captured) |capture| self.policy.fail_stream_flush(self.io, capture, err);
            return err;
        };
        if (captured) |capture| {
            self.policy.complete_stream_flush(
                self.io,
                capture,
                Io.Clock.awake.now(self.io).toMilliseconds(),
            ) catch |err| {
                self.policy.fail_stream_flush(self.io, capture, err);
                return err;
            };
        }
        try self.apply_attributes();
        if (try self.policy.mark_complete(self.io, self.state.generation)) {
            if (self.progress) |progress| progress.completed();
        }
        if (self.global_progress) |progress| progress.completed();
        if (try self.remaining() == 0) self.policy.deadline_ms.store(0, .release);
    }

    fn apply_attributes(self: Context) !void {
        const workspace = self.attributes orelse return;
        for (0..self.torrent.piece_count) |index| {
            if (!bitmap.has_piece(self.verified, @intCast(index))) return;
        }
        if (self.live) |live| try live.storage_mutex.lock(self.io);
        defer if (self.live) |live| live.storage_mutex.unlock(self.io);
        _ = try v2_storage.apply_attributes(self.io, self.torrent, self.storage, workspace);
        try self.check_deadline();
    }

    fn sync_storage(self: Context) !void {
        const written_bytes = if (self.progress) |progress| progress.begin_flush() else 0;
        const global_bytes = if (self.global_progress) |progress| progress.begin_flush() else 0;
        if (self.live) |live| try live.storage_mutex.lock(self.io);
        defer if (self.live) |live| live.storage_mutex.unlock(self.io);
        try self.storage.sync(self.io);
        if (self.progress) |progress| progress.flushed(written_bytes);
        if (self.global_progress) |progress| progress.flushed(global_bytes);
        try self.check_deadline();
    }

    pub fn apply_work(self: Context, update: controller.WorkUpdate) !void {
        const plan = self.streams orelse return error.StreamNotReady;
        var candidate = plan.*;
        const priorities = if (update.policy) |value| value.priorities else self.vector();
        const first_last = if (update.policy) |value| value.first_last else self.state.first_last;
        const selected = try table.build(
            self.torrent,
            priorities[0..self.torrent.files.len],
            first_last,
            .{ .priorities = self.priorities, .wanted = self.wanted },
        );
        try candidate.rebuild(&update.stream.reservations, update.stream.revision);
        const target = self.policy.scratch_set();
        priority_words(priorities[0..self.torrent.files.len], target);
        try update.stream.reservations.merge_active(target);
        var report: reselection.Report = .{};
        var failure: ?anyerror = null;
        if (self.live) |live| try live.storage_mutex.lock(self.io);
        defer if (self.live) |live| live.storage_mutex.unlock(self.io);
        if (update.policy != null or self.physical_differs(target)) {
            _ = reselection.reselect_set(self.io, self.storage, self.torrent, target, .{
                .verified = self.verified,
                .piece = self.piece,
            }, .{
                .deadline_ms = self.deadline_ms,
                .report = &report,
                .activation_wanted = if (update.policy == null)
                    self.wanted[0 .. (self.torrent.piece_count + 7) / 8]
                else
                    null,
            }) catch |err| blk: {
                failure = local_failure(err);
                break :blk report;
            };
        }
        if (update.policy) |value| {
            try self.policy.record_storage_report(self.io, value.generation, .{
                .created_files = report.created_mask,
                .created_count = report.created_count,
                .invalidated_pieces = report.invalidated_pieces,
                .recovered_pieces = report.recovered_pieces,
            });
        }
        if (report.invalidated_pieces != 0) self.policy.invalidate_streams(self.io);
        if (failure) |err| return self.fail_work(update, err);
        if (update.policy) |value| {
            @memcpy(self.state.priorities, value.priorities);
            self.state.generation = value.generation;
            self.state.first_last = value.first_last;
        }
        plan.* = candidate;
        try self.merge_live();
        try self.recount();
        if (update.policy) |value|
            try self.policy.finalize_success(self.io, value.generation, self.state.counters);
        try self.policy.stream_applied(self.io, update.stream.revision);
        try self.publish_stream_progress();
        if (self.live) |live| {
            priority_words(self.vector(), target);
            live.publish_selection(selected.selected_files, target);
        }
    }

    pub fn fail_work(self: Context, update: controller.WorkUpdate, failure: anyerror) !void {
        try self.recount();
        try self.policy.update_counts(self.io, self.state.generation, self.state.counters);
        if (update.policy) |value| {
            const snapshot = self.policy.snapshot(self.io);
            if (snapshot.applying)
                try self.policy.finalize_failure(self.io, value.generation, failure);
        }
        try self.policy.stream_failed(self.io, update.stream.revision, failure);
        if (self.streams) |plan| {
            const pool = try self.policy.stream_view(self.io);
            plan.revision = update.stream.revision;
            plan.reservations = pool;
            try self.build();
            try self.publish_stream_progress();
        }
        if (failure == error.Canceled) return failure;
    }

    fn physical_mask(self: Context) u64 {
        if (self.storage != .multi) return 1;
        var mask: u64 = 0;
        for (self.storage.multi.active_entries(), 0..) |entry, index| {
            if (index >= 64) break;
            if (entry.selected) mask |= @as(u64, 1) << @as(u6, @intCast(index));
        }
        return mask;
    }

    fn physical_differs(self: Context, target: []const u64) bool {
        if (self.storage != .multi) return target.len == 0 or target[0] & 1 == 0;
        for (self.storage.multi.active_entries(), 0..) |entry, index| {
            const wanted = target[index / 64] & (@as(u64, 1) << @as(u6, @intCast(index % 64))) != 0;
            if (entry.selected != wanted) return true;
        }
        return false;
    }

    fn vector(self: Context) []const u8 {
        if (self.state.priorities.len != self.torrent.files.len)
            self.state.priorities = self.policy.worker_table();
        return self.state.priorities[0..self.torrent.files.len];
    }

    fn build(self: Context) !void {
        _ = try table.build(self.torrent, self.vector(), self.state.first_last, .{
            .priorities = self.priorities,
            .wanted = self.wanted,
        });
        if (self.streams) |plan| try plan.rebuild(&plan.reservations, plan.revision);
        try self.merge_live();
    }

    fn merge_live(self: Context) !void {
        const live = self.live orelse return;
        const scratch = self.live_scratch orelse return;
        const count = self.torrent.piece_count;
        const explicit = try live.pieces.explicit_priorities(self.io, scratch);
        if (explicit.len != count or self.priorities.len < count) return;
        for (self.priorities[0..count], explicit, 0..) |*priority, value, index| {
            if (priority.* == 0) continue;
            priority.* = value;
            if (value != 0) continue;
            const piece: u32 = @intCast(index);
            if (self.streams) |plan| {
                if (bitmap.has_piece(plan.buffers.required, piece) or
                    bitmap.has_piece(plan.buffers.urgent, piece)) continue;
            }
            self.wanted[index / 8] &= ~(@as(u8, 0x80) >> @intCast(index % 8));
        }
    }

    fn recount(self: Context) !void {
        self.state.counters = try table.counters(self.torrent, self.vector(), self.verified);
        if (self.live) |live| try live.publish_verified(self.verified);
        if (self.progress) |progress| {
            progress.metadata(self.state.counters.target_bytes, self.state.counters.target_pieces);
            progress.set_verified_bytes(self.state.counters.verified_bytes);
        }
        if (self.global_progress) |progress| {
            const verified_bytes = try verified_length(self.torrent, self.verified);
            progress.metadata(self.torrent.length_bytes, self.torrent.piece_count);
            progress.set_verified_bytes(verified_bytes);
        }
    }

    fn check_deadline(self: Context) !void {
        try self.io.checkCancel();
        if (Io.Clock.awake.now(self.io).toMilliseconds() >= self.deadline_ms) return error.Timeout;
    }
};

fn verified_length(torrent: metainfo.Torrent, verified: []const u8) !u64 {
    const piece_length = torrent.piece_length_bytes;
    var total_bytes: u64 = 0;
    for (torrent.files) |file| {
        for (0..file.piece_count) |local| {
            const index = std.math.add(u64, file.piece_start, local) catch
                return error.InvalidMetadata;
            if (index >= torrent.piece_count) return error.InvalidMetadata;
            if (!bitmap.has_piece(verified, @intCast(index))) continue;
            const offset = std.math.mul(u64, local, piece_length) catch return error.Overflow;
            if (offset >= file.length_bytes) return error.InvalidMetadata;
            total_bytes += @min(piece_length, file.length_bytes - offset);
        }
    }
    return total_bytes;
}

fn priority_words(priorities: []const u8, output: []u64) void {
    @memset(output, 0);
    for (priorities, 0..) |priority, index| {
        if (priority != 0) output[index / 64] |= @as(u64, 1) << @as(u6, @intCast(index % 64));
    }
}

pub const StreamPick = struct {
    plan: *const stream_plan.Plan,
    priorities: []const u8,
    verified: []const u8,
    window: u64,
    priority_cursors: *[8]u32,
    stream_cursors: *[2]u32,
};

pub fn next_stream_piece(options: StreamPick) !?u32 {
    const masks = [_][]const u8{ options.plan.buffers.required, options.plan.buffers.urgent };
    for (masks, options.stream_cursors) |mask, *cursor| {
        if (try stream_plan.next_in_mask(.{
            .mask = mask,
            .verified = options.verified,
            .piece_count = options.plan.piece_count,
        }, cursor)) |index| return index;
    }
    return next_piece(
        options.priorities,
        options.verified,
        options.window,
        options.priority_cursors,
    );
}

pub fn next_piece(
    priorities: []const u8,
    verified: []const u8,
    window: u64,
    cursors: *[8]u32,
) !?u32 {
    const first: u32 = @intCast(window >> 32);
    const end: u32 = @truncate(window);
    if (first > end or end > priorities.len) return error.InvalidPriorityWindow;
    if (verified.len < (priorities.len + 7) / 8) return error.BufferTooSmall;
    for (first..end) |index| {
        if (priorities[index] != 0 and !bitmap.has_piece(verified, @intCast(index)))
            return @intCast(index);
    }
    var priority: usize = 7;
    while (priority != 0) : (priority -= 1) {
        while (cursors[priority] < priorities.len) {
            const index = cursors[priority];
            cursors[priority] += 1;
            if (priorities[index] == priority and !bitmap.has_piece(verified, index)) return index;
        }
    }
    return null;
}

test "v2 policy: window then priority cursors preserve verified data and skip excluded pieces" {
    var verified: [1]u8 = .{0};
    var cursors: [8]u32 = @splat(0);
    const priorities = [_]u8{ 4, 7, 7, 0, 1 };
    try std.testing.expectEqual(@as(?u32, 1), try next_piece(&priorities, &verified, 0, &cursors));
    verified[0] |= 0x40;
    try std.testing.expectEqual(@as(?u32, 0), try next_piece(&priorities, &verified, 1, &cursors));
    verified[0] |= 0x80;
    try std.testing.expectEqual(@as(?u32, 2), try next_piece(&priorities, &verified, 0, &cursors));
    verified[0] |= 0x20;
    try std.testing.expectEqual(@as(?u32, 4), try next_piece(&priorities, &verified, 0, &cursors));
    verified[0] |= 0x08;
    try std.testing.expectEqual(
        @as(?u32, null),
        try next_piece(&priorities, &verified, 0, &cursors),
    );
    try std.testing.expectError(
        error.InvalidPriorityWindow,
        next_piece(&priorities, &verified, 6, &cursors),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        next_piece(&priorities, &.{}, 0, &cursors),
    );
}

test {
    _ = @import("v2_policy_tests.zig");
}

const StreamFixture = struct {
    source: [66]u8 = undefined,
    entries: [2]metainfo.File = .{
        .{
            .length_bytes = 3,
            .piece_start = 0,
            .piece_count = 1,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
        },
        .{
            .length_bytes = 2,
            .piece_start = 1,
            .piece_count = 1,
            .path_components_start = 1,
            .path_components_count = 1,
            .pieces_root = .{ .start = 32, .end = 64 },
        },
    },
    paths: [2]@import("../bencode.zig").Span = .{
        .{ .start = 64, .end = 65 }, .{ .start = 65, .end = 66 },
    },
    workspace: @import("../storage/v2.zig").Workspace = .{},
    policy: controller.Controller = .{},
    policy_streams: controller.StreamStorage = undefined,
    live: stream.Live = .{},
    state: State = .{},
    verified: [1]u8 = .{0},
    wanted: [1]u8 = .{0},
    required: [1]u8 = .{0},
    urgent: [1]u8 = .{0},
    priorities: [2]u8 = @splat(0),
    piece: [32768]u8 = undefined,
    plan: stream_plan.Plan = undefined,

    fn torrent(self: *StreamFixture) !metainfo.Torrent {
        self.policy.attach_streams(&self.policy_streams);
        self.source[0..32].* = try @import("../torrent/merkle.zig").root("abc");
        self.source[32..64].* = try @import("../torrent/merkle.zig").root("de");
        @memcpy(self.source[64..], "ac");
        return .{
            .source = &self.source,
            .files = &self.entries,
            .path_components = &self.paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .length_bytes = 5,
            .aligned_length_bytes = 32768,
            .piece_length_bytes = 16384,
            .piece_count = 2,
            .info_hash = @splat(7),
            .private_torrent = false,
        };
    }

    fn open(self: *StreamFixture, directory: Io.Dir) !storage_module.Storage {
        const io = testing_io;
        var parent: [4096]u8 = undefined;
        var path: [4096]u8 = undefined;
        const length = try directory.realPath(io, &parent);
        self.plan = try stream_plan.Plan.init(.{
            .piece_count = 2,
            .buffers = .{
                .wanted = &self.wanted,
                .required = &self.required,
                .urgent = &self.urgent,
                .verified = &self.verified,
            },
        });
        const catalogue = try self.torrent();
        const storage = try @import("../storage/v2.zig").open_native(io, catalogue, .{
            .path = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..length]}),
            .selected_files = 0,
            .dynamic_selection = true,
        }, &self.workspace);
        self.live.publish_metadata_v2_selected(catalogue, 0);
        self.live.publish_storage(storage);
        return storage;
    }

    fn context(self: *StreamFixture, io: Io, storage: storage_module.Storage) !Context {
        return .{
            .io = io,
            .torrent = try self.torrent(),
            .policy = &self.policy,
            .storage = storage,
            .live = &self.live,
            .progress = null,
            .global_progress = null,
            .verified = &self.verified,
            .wanted = &self.wanted,
            .priorities = &self.priorities,
            .piece = &self.piece,
            .state = &self.state,
            .streams = &self.plan,
            .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 5000,
        };
    }

    fn admit(self: *StreamFixture) !u64 {
        return (try self.policy.reserve_range(testing_io, .{
            .geometry = .{
                .file_index = 1,
                .piece_count = 2,
                .offset_bytes = 0,
                .length_bytes = 1,
                .required_first_piece = 1,
                .required_end_piece = 2,
                .urgent_first_piece = 1,
                .urgent_end_piece = 2,
            },
            .now_ms = Io.Clock.awake.now(testing_io).toMilliseconds(),
        })).token;
    }
};

fn apply_stream_fixture(context: Context) !void {
    const work = (try context.policy.take_stream_work(
        context.io,
        Io.Clock.awake.now(context.io).toMilliseconds(),
    )) orelse return error.TestMissingWork;
    try context.apply_work(work);
}

test "v2 streams: ignored files activate without changing persistent intent and flush before read" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(StreamFixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{};
    const storage = try fixture.open(temporary.dir);
    defer storage.close(io);
    const context = try fixture.context(io, storage);
    try context.initialize(0);
    const owner = try fixture.admit();
    try apply_stream_fixture(context);
    const ticket = try fixture.policy.request_read_fence(
        io,
        owner,
        Io.Clock.awake.now(io).toMilliseconds(),
    );
    try apply_stream_fixture(context);
    try std.testing.expectEqual(@as(u32, 1), try context.remaining());
    try std.testing.expectEqual(@as(u64, 0), fixture.live.selected_files.load(.acquire));
    try std.testing.expectEqual(@as(u64, 2), context.physical_mask());
    try storage.write(io, "de", 3);
    try @import("../storage/v2_piece.zig").verify_storage(
        io,
        storage,
        context.torrent,
        1,
        &fixture.piece,
        context.deadline_ms,
    );
    fixture.verified[0] = 0x40;
    try context.count_piece(1);
    try std.testing.expectEqual(@as(u64, 0), fixture.policy.snapshot(io).counters.verified_bytes);
    try std.testing.expectEqual(@as(u32, 0), fixture.policy.snapshot(io).counters.verified_pieces);
    try std.testing.expectEqual(fences.Status.pending, (try fixture.policy.fence_snapshot(
        io,
        ticket.ticket,
        Io.Clock.awake.now(io).toMilliseconds(),
    )).status);
    try context.finish();
    try std.testing.expectEqual(fences.Status.ready, (try fixture.policy.fence_snapshot(
        io,
        ticket.ticket,
        Io.Clock.awake.now(io).toMilliseconds(),
    )).status);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(io, "output/a", .{}));
    try std.testing.expect(try fixture.policy.release_range(io, owner));
    try apply_stream_fixture(context);
    try std.testing.expectEqual(@as(u64, 0), context.physical_mask());
    try std.testing.expect(fixture.workspace.files.entries[1].materialized);
    try std.testing.expectEqual(@as(u8, 0x40), fixture.verified[0]);
}

test "v2 streams: independent required readers precede anticipation and persistent priorities" {
    var wanted: [1]u8 = .{0x80};
    var required: [1]u8 = .{0};
    var urgent: [1]u8 = .{0};
    var verified: [1]u8 = .{0};
    var plan = try stream_plan.Plan.init(.{ .piece_count = 8, .buffers = .{
        .wanted = &wanted,
        .required = &required,
        .urgent = &urgent,
        .verified = &verified,
    } });
    var pool: @import("stream_reservations.zig").Pool = .{};
    for ([_]u32{ 2, 7 }, 0..) |first, index| {
        _ = try pool.admit(.{
            .file_index = @intCast(index),
            .required_first_piece = first,
            .required_end_piece = first + 1,
            .urgent_first_piece = first,
            .urgent_end_piece = @min(first + 3, 8),
            .offset_bytes = 0,
            .length_bytes = 1,
            .now_ms = 0,
            .revision = 1,
        });
    }
    try plan.rebuild(&pool, 1);
    var priority_cursors: [8]u32 = @splat(0);
    var stream_cursors: [2]u32 = @splat(0);
    const options: StreamPick = .{
        .plan = &plan,
        .priorities = &.{ 7, 0, 0, 0, 0, 0, 0, 0 },
        .verified = &verified,
        .window = 0,
        .priority_cursors = &priority_cursors,
        .stream_cursors = &stream_cursors,
    };
    for ([_]u32{ 2, 7, 3, 4, 0 }) |expected| {
        try std.testing.expectEqual(@as(?u32, expected), try next_stream_piece(options));
        verified[0] |= @as(u8, 0x80) >> @as(u3, @intCast(expected));
    }
    try std.testing.expectEqual(@as(?u32, null), try next_stream_piece(options));
}

const StreamSyncFailure = struct {
    fn sync(_: ?*anyopaque, _: Io.File) Io.File.SyncError!void {
        return error.NoSpaceLeft;
    }
};

test "v2 streams: failed activation settles the owner and advancing the same file needs no sync" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(StreamFixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{};
    const storage = try fixture.open(temporary.dir);
    defer storage.close(io);
    const context = try fixture.context(io, storage);
    try context.initialize(0);
    const owner = try fixture.admit();
    var vtable = io.vtable.*;
    vtable.fileSync = StreamSyncFailure.sync;
    const failed_context = try fixture.context(
        .{ .userdata = io.userdata, .vtable = &vtable },
        storage,
    );
    try apply_stream_fixture(failed_context);
    const status = try fixture.policy.reservation_snapshot(
        io,
        owner,
        Io.Clock.awake.now(io).toMilliseconds(),
    );
    try std.testing.expectEqual(@import("stream_reservations.zig").Status.failed, status.status);
    try std.testing.expectEqual(error.NoSpaceLeft, status.failure.?);
    try std.testing.expectEqual(@as(u64, 0), context.physical_mask());
    try std.testing.expectEqual(@as(u32, 0), try context.remaining());
    try std.testing.expect(try fixture.policy.release_range(io, owner));
    try apply_stream_fixture(context);
    _ = try fixture.admit();
    try apply_stream_fixture(context);
    try std.testing.expectEqual(@as(u64, 2), context.physical_mask());
    _ = try fixture.admit();
    try apply_stream_fixture(failed_context);
    try std.testing.expectEqual(@as(u64, 2), context.physical_mask());
    const state = fixture.policy.stream_state(io);
    try std.testing.expectEqual(state.requested_revision, state.processed_revision);
}

test "v2 streams: admissions before context initialization remain pending until joined work" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(StreamFixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{};
    const storage = try fixture.open(temporary.dir);
    defer storage.close(io);
    try fixture.policy.configure(io, 2, 0);
    try fixture.policy.enable_streams(io, 2);
    const owner = try fixture.admit();
    const context = try fixture.context(io, storage);
    try context.initialize(0);
    try std.testing.expectEqual(@as(u32, 0), try context.remaining());
    try std.testing.expectEqual(@as(u64, 0), context.physical_mask());
    const before = fixture.policy.stream_state(io);
    try std.testing.expect(before.requested_revision > before.processed_revision);
    try std.testing.expectEqual(before.processed_revision, fixture.plan.revision);
    try apply_stream_fixture(context);
    try std.testing.expectEqual(@as(u32, 1), try context.remaining());
    try std.testing.expectEqual(@as(u64, 2), context.physical_mask());
    const snapshot = try fixture.policy.reservation_snapshot(
        io,
        owner,
        Io.Clock.awake.now(io).toMilliseconds(),
    );
    try std.testing.expectEqual(@import("stream_reservations.zig").Status.active, snapshot.status);
}

test "v2 streams: persistent changes revalidate corrupt files despite unchanged routing" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(StreamFixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{};
    const storage = try fixture.open(temporary.dir);
    defer storage.close(io);
    const context = try fixture.context(io, storage);
    try context.initialize(0);
    _ = try fixture.admit();
    try apply_stream_fixture(context);
    try storage.write(io, "de", 3);
    try @import("../storage/v2_piece.zig").verify_storage(
        io,
        storage,
        context.torrent,
        1,
        &fixture.piece,
        context.deadline_ms,
    );
    fixture.verified[0] = 0x40;
    try context.count_piece(1);
    try std.testing.expectEqual(@as(u64, 2), context.physical_mask());
    try storage.write(io, "xx", 3);
    _ = try fixture.policy.request(io, &.{ 0, 4 }, false);
    try apply_stream_fixture(context);
    const snapshot = fixture.policy.snapshot(io);
    try std.testing.expectEqual(@as(u32, 1), snapshot.invalidated_pieces);
    try std.testing.expectEqual(@as(u64, 2), snapshot.selected_files);
    try std.testing.expectEqual(@as(u64, 2), context.physical_mask());
    try std.testing.expectEqual(@as(u64, 0), snapshot.counters.verified_bytes);
    try std.testing.expectEqual(@as(u8, 0), fixture.verified[0]);
    try std.testing.expectEqual(@as(u8, 0), fixture.live.verified[0].load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), try context.remaining());
}

test "v2 streams: selection plans enable immutable geometry before metadata publication" {
    const io = testing_io;
    var fixture: StreamFixture = .{};
    const torrent = try fixture.torrent();
    const plan = try selection_plan(io, torrent, .{ .explicit = true, .bits = 1 }, &fixture.policy);
    fixture.live.publish_metadata_v2_selected(torrent, plan.files);
    try std.testing.expectEqual(@as(u32, 2), (try fixture.live.metadata_v2()).piece_count);
    try std.testing.expect(!fixture.live.storage_ready.load(.acquire));
    const reservation = try fixture.policy.reserve_range(io, .{
        .geometry = try @import("stream_ranges.zig").prepare(&fixture.live, .{
            .file_index = 1,
            .offset_bytes = 0,
            .length_bytes = 1,
            .lookahead_bytes = 0,
        }),
        .now_ms = 0,
    });
    try std.testing.expectEqual(@as(u32, 1), reservation.required_first_piece);
    try std.testing.expectEqual(@as(u32, 2), reservation.required_end_piece);
    try std.testing.expectEqual(@import("stream_reservations.zig").Status.pending, reservation.status);
    _ = try fixture.policy.request(io, &.{ 0, 7 }, false);
    const before = fixture.policy.snapshot(io);
    const streams_before = fixture.policy.stream_state(io);
    const refreshed = try selection_plan(io, torrent, .{ .explicit = true, .bits = 3 }, &fixture.policy);
    try std.testing.expectEqual(plan.files, refreshed.files);
    try std.testing.expectEqualDeep(before, fixture.policy.snapshot(io));
    try std.testing.expectEqualDeep(streams_before, fixture.policy.stream_state(io));
    const retained = try fixture.policy.reservation_snapshot(io, reservation.token, 0);
    try std.testing.expectEqual(reservation.token, retained.token);
    try std.testing.expectEqual(reservation.status, retained.status);
    var invalid = torrent;
    invalid.piece_count += 1;
    try std.testing.expectError(error.InvalidMetadata, selection_plan(io, invalid, .{}, &fixture.policy));
    try std.testing.expectEqualDeep(before, fixture.policy.snapshot(io));
    try std.testing.expectEqualDeep(streams_before, fixture.policy.stream_state(io));
}
