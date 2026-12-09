const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const policy_module = @import("v2_policy.zig");
const controller = @import("file_policy.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const storage_module = @import("../storage/v2.zig");
const files = @import("../storage/files.zig");
const merkle = @import("../torrent/merkle.zig");
const stream = @import("stream.zig");
const progress_module = @import("progress.zig");
const accounting = @import("../tracker/download_accounting.zig");

const Fixture = struct {
    source: [71]u8 = undefined,
    entries: [3]metainfo.File = .{
        .{
            .length_bytes = 3,
            .piece_start = 0,
            .piece_count = 1,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
        },
        .{
            .length_bytes = 0,
            .piece_start = 1,
            .piece_count = 0,
            .path_components_start = 1,
            .path_components_count = 1,
            .pieces_root = null,
        },
        .{
            .length_bytes = 2,
            .piece_start = 1,
            .piece_count = 1,
            .path_components_start = 2,
            .path_components_count = 1,
            .pieces_root = .{ .start = 32, .end = 64 },
        },
    },
    paths: [3]@import("../bencode.zig").Span = .{
        .{ .start = 64, .end = 65 }, .{ .start = 65, .end = 70 },
        .{ .start = 70, .end = 71 },
    },
    storage_workspace: storage_module.Workspace = .{},
    policy: controller.Controller = .{},
    policy_streams: controller.StreamStorage = undefined,
    live: stream.Live = .{},
    progress: progress_module.Progress = .{},
    global_progress: progress_module.Progress = .{},
    state: policy_module.State = .{},
    verified: [1]u8 = .{0},
    wanted: [1]u8 = undefined,
    priorities: [2]u8 = undefined,
    piece: [65536]u8 = undefined,

    fn torrent(self: *Fixture) !metainfo.Torrent {
        self.policy.attach_streams(&self.policy_streams);
        self.source[0..32].* = try merkle.root("abc");
        self.source[32..64].* = try merkle.root("de");
        @memcpy(self.source[64..], "aemptyc");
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

    fn open(self: *Fixture, dir: Io.Dir, mask: u64) !files.Storage {
        const io = testing_io;
        var parent: [4096]u8 = undefined;
        var path: [4096]u8 = undefined;
        const length = try dir.realPath(io, &parent);
        const catalogue = try self.torrent();
        const storage = try storage_module.open_native(io, catalogue, .{
            .path = try std.fmt.bufPrint(&path, "{s}/output", .{parent[0..length]}),
            .dynamic_selection = true,
            .selected_files = mask,
        }, &self.storage_workspace);
        self.live.publish_metadata_v2_selected(catalogue, mask);
        self.live.publish_storage(storage);
        return storage;
    }

    fn context(self: *Fixture, io: Io, storage: files.Storage) !policy_module.Context {
        return .{
            .io = io,
            .torrent = try self.torrent(),
            .policy = &self.policy,
            .storage = storage,
            .live = &self.live,
            .progress = &self.progress,
            .global_progress = &self.global_progress,
            .verified = &self.verified,
            .wanted = &self.wanted,
            .priorities = &self.priorities,
            .piece = &self.piece,
            .state = &self.state,
            .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 5000,
        };
    }
};

fn fixture_create() !*Fixture {
    const fixture = try std.testing.allocator.create(Fixture);
    in_place.assign_defaults(@TypeOf(fixture.*), fixture);
    return fixture;
}

test "v2 policy context: initialize retains applied priorities and a newer pending intent" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const storage = try fixture.open(temporary.dir, 5);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    fixture.verified[0] = 0xc0;
    try fixture.policy.configure(io, 3, 5);
    const applied = try fixture.policy.request(io, &.{ 7, 0, 1 }, true);
    _ = try fixture.policy.take_update(io);
    try fixture.policy.finalize_success(io, applied, .{
        .target_bytes = 5,
        .verified_bytes = 5,
        .target_pieces = 2,
        .verified_pieces = 2,
    });
    const pending = try fixture.policy.request(io, &.{ 0, 0, 0 }, false);
    const context = try fixture.context(io, storage);
    try context.initialize(2);
    const snapshot = fixture.policy.snapshot(io);
    try std.testing.expectEqual(applied, fixture.state.generation);
    try std.testing.expectEqual(pending, snapshot.requested_generation);
    try std.testing.expectEqual(applied, snapshot.applied_generation);
    try std.testing.expect(snapshot.pending and !snapshot.applying);
    try std.testing.expectEqualSlices(u8, &.{ 7, 0, 1 }, fixture.state.priorities[0..3]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, snapshot.priorities[0..3]);
    try std.testing.expect(fixture.state.first_last);
    try std.testing.expectEqualSlices(u8, &.{ 7, 7 }, &fixture.priorities);
    try std.testing.expectEqual(@as(u8, 0xc0), fixture.wanted[0]);
    try std.testing.expectEqual(@as(u64, 5), snapshot.counters.verified_bytes);
    try std.testing.expectEqual(@as(u64, 5), fixture.live.selected_files.load(.acquire));
    const plan = try policy_module.selection_plan(io, context.torrent, .{
        .explicit = true,
        .bits = 2,
    }, &fixture.policy);
    try std.testing.expectEqual(@as(u64, 5), plan.files);
    try std.testing.expect(!controller.is_complete(snapshot));
}

test "v2 policy context: exclusion preserves global verified bytes and cumulative writes" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const storage = try fixture.open(temporary.dir, 5);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    fixture.verified[0] = 0xc0;
    const context = try fixture.context(io, storage);
    try context.initialize(5);
    fixture.global_progress.written(5);
    const generation = try fixture.policy.request(io, &.{ 7, 0, 0 }, false);
    try context.apply((try fixture.policy.take_update(io)).?);
    const snapshot = fixture.policy.snapshot(io);
    try std.testing.expectEqual(generation, snapshot.applied_generation);
    try std.testing.expectEqual(@as(u64, 3), snapshot.counters.target_bytes);
    try std.testing.expectEqual(@as(u64, 3), snapshot.counters.verified_bytes);
    try std.testing.expectEqual(@as(u32, 1), snapshot.counters.verified_pieces);
    try std.testing.expectEqual(@as(u64, 3), fixture.progress.snapshot().verified_bytes);
    const global = fixture.global_progress.snapshot();
    try std.testing.expectEqual(@as(u64, 5), global.total_bytes);
    try std.testing.expectEqual(@as(u64, 5), global.verified_bytes);
    try std.testing.expectEqual(@as(u64, 5), global.written_bytes);
    try std.testing.expectEqual(@as(u8, 0xc0), fixture.live.verified[0].load(.acquire));
    try std.testing.expectEqual(@as(u64, 1), fixture.live.selected_files.load(.acquire));
    try std.testing.expect(fixture.storage_workspace.files.entries[2].materialized);
    try std.testing.expect(!fixture.storage_workspace.files.entries[2].selected);
    try std.testing.expectEqual(@as(u64, 0), snapshot.completed_generation);
    try context.finish();
    try std.testing.expect(controller.is_complete(fixture.policy.snapshot(io)));
    try std.testing.expectEqual(progress_module.Phase.completed, fixture.progress.snapshot().phase);
}

const FailedSync = struct {
    var failure: Io.File.SyncError = error.NoSpaceLeft;

    fn sync(_: ?*anyopaque, _: Io.File) Io.File.SyncError!void {
        return failure;
    }
};

fn test_failed_apply(failure: Io.File.SyncError) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const storage = try fixture.open(temporary.dir, 1);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    fixture.verified[0] = 0x80;
    const context = try fixture.context(io, storage);
    try context.initialize(1);
    try storage.write(io, "BAD", 0);
    const generation = try fixture.policy.request(io, &.{ 0, 0, 7 }, false);
    var vtable = io.vtable.*;
    vtable.fileSync = FailedSync.sync;
    FailedSync.failure = failure;
    const failing_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    const failing_context = try fixture.context(failing_io, storage);
    const update = (try fixture.policy.take_update(io)).?;
    if (failure == error.Canceled) {
        try std.testing.expectError(error.Canceled, failing_context.apply(update));
    } else try failing_context.apply(update);
    const snapshot = fixture.policy.snapshot(io);
    try std.testing.expectEqual(failure, snapshot.failure.?);
    try std.testing.expectEqual(generation, snapshot.requested_generation);
    try std.testing.expectEqual(@as(u64, 1), snapshot.applied_generation);
    try std.testing.expectEqual(@as(u64, 1), snapshot.selected_files);
    try std.testing.expectEqual(@as(u64, 4), snapshot.created_files);
    try std.testing.expectEqual(@as(u32, 1), snapshot.invalidated_pieces);
    try std.testing.expectEqual(@as(u64, 3), snapshot.counters.target_bytes);
    try std.testing.expectEqual(@as(u64, 0), snapshot.counters.verified_bytes);
    try std.testing.expectEqual(@as(u8, 0), fixture.verified[0]);
    try std.testing.expectEqual(@as(u8, 0), fixture.live.verified[0].load(.acquire));
    try std.testing.expectEqual(@as(u64, 1), fixture.live.selected_files.load(.acquire));
    try std.testing.expectEqual(@as(u64, 0), fixture.progress.snapshot().verified_bytes);
    try std.testing.expectEqual(@as(u64, 5), fixture.global_progress.snapshot().total_bytes);
    try std.testing.expectEqual(@as(u64, 0), fixture.global_progress.snapshot().verified_bytes);
    try std.testing.expectEqualSlices(u8, &.{ 4, 0, 0 }, fixture.state.priorities[0..3]);
    try std.testing.expect(!controller.is_complete(snapshot));
}

test "v2 policy context: apply failure publishes invalidation and retains old policy" {
    try test_failed_apply(error.NoSpaceLeft);
    try test_failed_apply(error.Canceled);
}

const SyncProbe = struct {
    var base_io: Io = undefined;
    var fixture: *Fixture = undefined;
    var calls: u32 = 0;
    var fail_at: ?u32 = null;
    var request_during_sync: bool = false;
    var early_completion: bool = false;

    fn reset(value: *Fixture) void {
        base_io = testing_io;
        fixture = value;
        calls = 0;
        fail_at = null;
        request_during_sync = false;
        early_completion = false;
    }

    fn sync(_: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        calls += 1;
        early_completion = early_completion or
            fixture.policy.snapshot(base_io).completed_generation != 0 or
            fixture.progress.snapshot().phase != .flushing or
            fixture.global_progress.snapshot().phase != .flushing;
        if (request_during_sync and calls == 1)
            _ = fixture.policy.request(base_io, &.{ 0, 0, 0 }, false) catch
                return error.Unexpected;
        if (fail_at == calls) return error.NoSpaceLeft;
        try file.sync(base_io);
    }
};

fn context_with_sync(
    fixture: *Fixture,
    storage: files.Storage,
    vtable: *Io.VTable,
) !policy_module.Context {
    const io = testing_io;
    vtable.* = io.vtable.*;
    vtable.fileSync = SyncProbe.sync;
    return fixture.context(.{ .userdata = io.userdata, .vtable = vtable }, storage);
}

test "v2 policy context: completion follows every file sync and survives no earlier publication" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const storage = try fixture.open(temporary.dir, 5);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    fixture.verified[0] = 0xc0;
    try (try fixture.context(io, storage)).initialize(5);
    SyncProbe.reset(fixture);
    fixture.progress.written(5);
    fixture.global_progress.written(5);
    var vtable: Io.VTable = undefined;
    const context = try context_with_sync(fixture, storage, &vtable);
    try context.finish();
    try std.testing.expectEqual(@as(u32, 2), SyncProbe.calls);
    try std.testing.expect(!SyncProbe.early_completion);
    try std.testing.expect(controller.is_complete(fixture.policy.snapshot(io)));
    try std.testing.expectEqual(progress_module.Phase.completed, fixture.progress.snapshot().phase);
    try std.testing.expectEqual(@as(i64, 0), fixture.policy.deadline_ms.load(.acquire));
}

test "v2 policy context: failed second sync prevents selected and global completion" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const storage = try fixture.open(temporary.dir, 5);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    fixture.verified[0] = 0xc0;
    try (try fixture.context(io, storage)).initialize(5);
    SyncProbe.reset(fixture);
    SyncProbe.fail_at = 2;
    fixture.progress.written(5);
    fixture.global_progress.written(5);
    var vtable: Io.VTable = undefined;
    const context = try context_with_sync(fixture, storage, &vtable);
    try std.testing.expectError(error.NoSpaceLeft, context.finish());
    try std.testing.expectEqual(@as(u32, 2), SyncProbe.calls);
    try std.testing.expect(!SyncProbe.early_completion);
    try std.testing.expectEqual(@as(u64, 0), fixture.policy.snapshot(io).completed_generation);
    try std.testing.expectEqual(progress_module.Phase.flushing, fixture.progress.snapshot().phase);
    try std.testing.expectEqual(
        progress_module.Phase.flushing,
        fixture.global_progress.snapshot().phase,
    );
}

test "v2 policy context: request during sync retains pending intent without selected completion" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const storage = try fixture.open(temporary.dir, 5);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    fixture.verified[0] = 0xc0;
    try (try fixture.context(io, storage)).initialize(5);
    SyncProbe.reset(fixture);
    SyncProbe.request_during_sync = true;
    fixture.progress.written(5);
    fixture.global_progress.written(5);
    var vtable: Io.VTable = undefined;
    const context = try context_with_sync(fixture, storage, &vtable);
    try context.finish();
    const snapshot = fixture.policy.snapshot(io);
    try std.testing.expect(snapshot.pending);
    try std.testing.expectEqual(@as(u64, 2), snapshot.requested_generation);
    try std.testing.expectEqual(@as(u64, 1), snapshot.applied_generation);
    try std.testing.expectEqual(@as(u64, 0), snapshot.completed_generation);
    try std.testing.expect(!controller.is_complete(snapshot));
    try std.testing.expectEqual(progress_module.Phase.flushing, fixture.progress.snapshot().phase);
    try std.testing.expectEqual(@as(u64, 5), fixture.global_progress.snapshot().verified_bytes);
}

test "v2 policy context: a committed piece keeps selected and global counters distinct" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const storage = try fixture.open(temporary.dir, 1);
    defer storage.close(io);
    const context = try fixture.context(io, storage);
    try context.initialize(1);
    try storage.write(io, "abc", 0);
    fixture.verified[0] = 0x80;
    try fixture.live.mark_verified(0);
    try context.count_piece(0);
    const committed = fixture.policy.snapshot(io);
    try std.testing.expectEqual(@as(u64, 3), committed.counters.verified_bytes);
    try std.testing.expectEqual(@as(u32, 1), committed.counters.verified_pieces);
    const global = fixture.global_progress.snapshot();
    try std.testing.expectEqual(@as(u64, 5), global.total_bytes);
    try std.testing.expectEqual(@as(u64, 3), global.verified_bytes);
    try std.testing.expectEqual(@as(u64, 3), global.written_bytes);
    _ = try fixture.policy.request(io, &.{ 0, 0, 0 }, false);
    try context.apply((try fixture.policy.take_update(io)).?);
    try context.finish();
    try std.testing.expect(controller.is_complete(fixture.policy.snapshot(io)));
    try std.testing.expectEqual(@as(u64, 0), fixture.state.counters.target_bytes);
    const excluded = fixture.global_progress.snapshot();
    try std.testing.expectEqual(@as(u64, 5), excluded.total_bytes);
    try std.testing.expectEqual(@as(u64, 3), excluded.verified_bytes);
    try std.testing.expectEqual(@as(u64, 3), excluded.written_bytes);
    try std.testing.expect(!accounting.completed(.{ .known = 5 }, excluded));
}
