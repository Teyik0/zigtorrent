const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const bencode = @import("../bencode.zig");
const metainfo = @import("../torrent/metainfo.zig");
const metainfo_v2 = @import("../torrent/metainfo_v2.zig");
const merkle = @import("../torrent/merkle.zig");
const scheduler_module = @import("../torrent/scheduler.zig");
const files = @import("../storage/files.zig");
const file_lock = @import("../storage/file_lock.zig");
const reselection = @import("../storage/reselection.zig");
const part_file = @import("../storage/part_file.zig");
const stage = @import("../storage/piece_stage.zig");
const storage_v2 = @import("../storage/v2.zig");
const v2_reselection = @import("../storage/v2_reselection.zig");
const file_policy = @import("file_policy.zig");
const swarm_policy = @import("swarm_policy.zig");
const progress_module = @import("progress.zig");
const live_module = @import("stream.zig");

const v1_files_count = 5000;
const v1_file_bytes = 8;
const v1_piece_bytes = 64;
const v1_length_bytes = v1_files_count * v1_file_bytes;
const v1_pieces_count = v1_length_bytes / v1_piece_bytes;
const name_bytes = 5;
const capacity_files = 8192;
const reader_changes_count = 20;
const reader_burst_count = 64;
const reader_polls_max = 10000;

const V1Fixture = struct {
    source: [v1_pieces_count * 20 + v1_files_count * name_bytes]u8 = undefined,
    entries: [v1_files_count]metainfo.File = undefined,
    paths: [v1_files_count]bencode.Span = undefined,
    payload: [v1_length_bytes]u8 = undefined,
    storage_workspace: files.Workspace = .{},
    verified: [v1_pieces_count / 8 + 1]u8 = undefined,
    wanted: [v1_pieces_count / 8 + 1]u8 = undefined,
    piece_priorities: [v1_pieces_count]u8 = undefined,
    piece: [stage.range_bytes_max]u8 = undefined,
    stage_workspace: stage.Workspace = undefined,
    scheduler: scheduler_module.SwarmScheduler = undefined,
    state: swarm_policy.State = .{},
    progress: progress_module.Progress = .{},
    live: live_module.Live = .{},
    priorities: [v1_files_count]u8 = undefined,
    words: [(v1_files_count + 63) / 64]u64 = undefined,

    fn torrent(self: *V1Fixture) !metainfo.Torrent {
        for (&self.payload, 0..) |*byte, index| byte.* = @truncate(index *% 7 +% 3);
        for (0..v1_pieces_count) |index| {
            const bytes = self.payload[index * v1_piece_bytes ..][0..v1_piece_bytes];
            std.crypto.hash.Sha1.hash(bytes, self.source[index * 20 ..][0..20], .{});
        }
        const names_start = v1_pieces_count * 20;
        for (&self.entries, &self.paths, 0..) |*entry, *path, index| {
            const start = names_start + index * name_bytes;
            _ = try std.fmt.bufPrint(self.source[start..][0..name_bytes], "f{d:0>4}", .{index});
            path.* = .{ .start = @intCast(start), .end = @intCast(start + name_bytes) };
            entry.* = .{
                .length_bytes = v1_file_bytes,
                .path_components_start = @intCast(index),
                .path_components_count = 1,
            };
        }
        return .{
            .source = &self.source,
            .files = &self.entries,
            .path_components = &self.paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = 0, .end = v1_pieces_count * 20 },
            .length_bytes = v1_length_bytes,
            .piece_length_bytes = v1_piece_bytes,
            .info_hash = @splat(5),
            .multi_file = true,
        };
    }

    fn select(self: *V1Fixture) []const u64 {
        @memset(&self.priorities, 0);
        @memset(self.priorities[0..10], 4);
        @memset(self.priorities[v1_files_count - 10 ..], 7);
        @memset(&self.words, 0);
        for (self.priorities, 0..) |priority, index| {
            if (priority != 0) self.words[index / 64] |= @as(u64, 1) << @intCast(index % 64);
        }
        return &self.words;
    }
};

fn output_path(dir: Io.Dir, buffer: []u8) ![]const u8 {
    var parent: [files.path_bytes_max]u8 = undefined;
    const length = try dir.realPath(testing_io, &parent);
    return std.fmt.bufPrint(buffer, "{s}/output", .{parent[0..length]});
}

fn exists(dir: Io.Dir, name: []const u8) bool {
    var path: [64]u8 = undefined;
    const relative = std.fmt.bufPrint(&path, "output/{s}", .{name}) catch return false;
    const file = dir.openFile(testing_io, relative, .{}) catch return false;
    file.close(testing_io);
    return true;
}

fn file_name(index: usize, buffer: *[name_bytes]u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "f{d:0>4}", .{index});
}

fn expect_created(dir: Io.Dir, index: usize, expected: bool) !void {
    var name: [name_bytes]u8 = undefined;
    try std.testing.expectEqual(expected, exists(dir, try file_name(index, &name)));
}

const V1Memory = struct {
    storage: files.Memory,
    policy: file_policy.FilePolicyMemory,

    fn init(allocator: std.mem.Allocator) !V1Memory {
        var storage = try files.Memory.init(allocator, .{
            .files_capacity = capacity_files,
            .file_pool_size = 16,
            .pieces_capacity = 1024,
        });
        errdefer storage.deinit(allocator);
        return .{
            .storage = storage,
            .policy = try file_policy.FilePolicyMemory.init(allocator, capacity_files),
        };
    }

    fn deinit(self: *V1Memory, allocator: std.mem.Allocator) void {
        self.policy.deinit(allocator);
        self.storage.deinit(allocator);
    }
};

test "file capacity: 5000 file v1 priorities materialize only selected files at runtime" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try allocator.create(V1Fixture);
    defer allocator.destroy(fixture);
    in_place.assign_defaults(V1Fixture, fixture);
    var memory = try V1Memory.init(allocator);
    defer memory.deinit(allocator);
    const torrent = try fixture.torrent();
    const words = fixture.select();
    var controller = try file_policy.Controller.init_with_memory(memory.policy);
    try controller.configure_initial(io, v1_files_count, .{ .priorities = &fixture.priorities });
    var path: [files.path_bytes_max]u8 = undefined;
    const storage = try files.open(io, torrent, .{
        .path = try output_path(temporary.dir, &path),
        .selected_set = words,
        .dynamic_selection = true,
        .memory = memory.storage,
    }, &fixture.storage_workspace);
    defer storage.close(io);
    try std.testing.expect(fixture.storage_workspace.pooled());
    @memset(&fixture.verified, 0);
    fixture.scheduler = try scheduler_module.SwarmScheduler.init(
        v1_pieces_count,
        &fixture.verified,
    );
    fixture.progress.metadata(v1_length_bytes, v1_pieces_count);
    const context: swarm_policy.Context = .{
        .io = io,
        .torrent = torrent,
        .controller = &controller,
        .storage = storage,
        .live = &fixture.live,
        .progress = &fixture.progress,
        .verified = &fixture.verified,
        .wanted = &fixture.wanted,
        .priorities = &fixture.piece_priorities,
        .piece = &fixture.piece,
        .stage_workspace = &fixture.stage_workspace,
        .scheduler = &fixture.scheduler,
        .state = &fixture.state,
        .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 60000,
    };
    try context.initialize(std.math.maxInt(u64));
    try expect_v1_initial(temporary.dir, &controller, &fixture.live);
    try reprioritize_v1(context, fixture, temporary.dir);
}

fn expect_v1_initial(
    dir: Io.Dir,
    controller: *file_policy.Controller,
    live: *const live_module.Live,
) !void {
    const io = testing_io;
    try expect_created(dir, 0, true);
    try expect_created(dir, 9, true);
    try expect_created(dir, v1_files_count - 1, true);
    try expect_created(dir, 10, false);
    try expect_created(dir, 2500, false);
    const snapshot = controller.snapshot(io);
    try std.testing.expectEqual(@as(u32, v1_files_count), snapshot.files_count);
    try std.testing.expectEqual(@as(u32, 20), snapshot.selected_count);
    try std.testing.expectEqual(@as(u64, 160), snapshot.counters.target_bytes);
    try std.testing.expectEqual(@as(u32, 4), snapshot.counters.target_pieces);
    try std.testing.expect(live.file_selected(v1_files_count - 5));
    try std.testing.expect(!live.file_selected(2500));
    var copied: [v1_files_count]u8 = undefined;
    const priorities = try controller.copy_priorities(io, &copied);
    try std.testing.expectEqual(@as(u8, 7), priorities[v1_files_count - 1]);
    try std.testing.expectEqual(@as(u8, 0), priorities[2500]);
}

fn reprioritize_v1(context: swarm_policy.Context, fixture: *V1Fixture, dir: Io.Dir) !void {
    const io = testing_io;
    fixture.priorities[2500] = 7;
    fixture.priorities[0] = 0;
    const generation = try context.controller.request(io, &fixture.priorities, false);
    const update = (try context.controller.take_update(io)) orelse return error.TestMissingUpdate;
    try std.testing.expectEqual(generation, update.generation);
    try std.testing.expectEqual(@as(usize, v1_files_count), update.priorities.len);
    try context.apply(update);
    const snapshot = context.controller.snapshot(io);
    try std.testing.expectEqual(generation, snapshot.applied_generation);
    try std.testing.expect(snapshot.failure == null);
    try std.testing.expectEqual(@as(u32, 1), snapshot.created_count);
    try std.testing.expectEqual(@as(u32, 20), snapshot.selected_count);
    try std.testing.expectEqual(@as(u64, 160), snapshot.counters.target_bytes);
    try expect_created(dir, 2500, true);
    try expect_created(dir, 2501, false);
    try std.testing.expect(context.live.?.file_selected(2500));
    try std.testing.expect(!context.live.?.file_selected(0));
    const entries = context.storage.multi.active_entries();
    try std.testing.expect(entries[2500].selected and entries[2500].materialized);
    try std.testing.expect(!entries[0].selected and entries[0].materialized);
    const offset = 2500 * v1_file_bytes;
    const expected = fixture.payload[offset..][0..v1_file_bytes];
    try context.storage.write(io, expected, offset);
    var read: [v1_file_bytes]u8 = undefined;
    _ = try context.storage.read(io, &read, offset);
    try std.testing.expectEqualSlices(u8, expected, &read);
}

fn reselect_first(fixture: *V1Fixture, storage: files.Storage, selected: bool) !void {
    if (selected) fixture.words[0] |= 1 else fixture.words[0] &= ~@as(u64, 1);
    const torrent = try fixture.torrent();
    _ = try reselection.reselect_set(testing_io, storage, torrent, &fixture.words, .{
        .verified = &fixture.verified,
        .piece = &fixture.piece,
        .stage = &fixture.stage_workspace,
    }, .{ .deadline_ms = Io.Clock.awake.now(testing_io).toMilliseconds() + 60000 });
}

fn claim(dir: Io.Dir, index: usize) !void {
    var name: [name_bytes]u8 = undefined;
    var path: [64]u8 = undefined;
    const relative = try std.fmt.bufPrint(&path, "output/{s}", .{try file_name(index, &name)});
    const options: Io.Dir.OpenFileOptions = .{ .mode = .read_write };
    const file = try file_lock.open(testing_io, dir, relative, options, .exclusive);
    file.close(testing_io);
}

test "file capacity: a pooled selection change keeps one lock per file and leaves none behind" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try allocator.create(V1Fixture);
    defer allocator.destroy(fixture);
    in_place.assign_defaults(V1Fixture, fixture);
    var memory = try V1Memory.init(allocator);
    defer memory.deinit(allocator);
    const torrent = try fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    const storage = try files.open(io, torrent, .{
        .path = try output_path(temporary.dir, &path),
        .selected_set = fixture.select(),
        .dynamic_selection = true,
        .memory = memory.storage,
    }, &fixture.storage_workspace);
    {
        defer storage.close(io);
        try storage.write(io, fixture.payload[0..v1_piece_bytes], 0);
        @memset(&fixture.verified, 0);
        fixture.verified[0] = 0x80;
        for ([_]bool{ false, true, false, true }) |selected| {
            try reselect_first(fixture, storage, selected);
            try std.testing.expectError(error.WouldBlock, claim(temporary.dir, 1));
            try std.testing.expectEqual(@as(u8, 0x80), fixture.verified[0]);
            var bytes: [v1_piece_bytes]u8 = undefined;
            _ = try storage.read(io, &bytes, 0);
            try std.testing.expectEqualSlices(u8, fixture.payload[0..v1_piece_bytes], &bytes);
            try storage.write(io, &bytes, 0);
        }
    }
    for (0..10) |index| try claim(temporary.dir, index);
}

const PoolReader = struct {
    storage: files.Storage,
    expected: [v1_piece_bytes]u8,
    reads_count: std.atomic.Value(u32) = .init(0),
    stopped: std.atomic.Value(bool) = .init(false),

    fn run(self: *PoolReader, io: Io) !void {
        while (!self.stopped.load(.acquire)) {
            for (0..reader_burst_count) |_| try self.read_once(io);
            try io.sleep(.fromMilliseconds(1), .awake);
        }
    }

    fn read_once(self: *PoolReader, io: Io) !void {
        var bytes: [v1_piece_bytes]u8 = undefined;
        try std.testing.expectEqual(bytes.len, try self.storage.read(io, &bytes, 0));
        try std.testing.expectEqualSlices(u8, &self.expected, &bytes);
        _ = self.reads_count.fetchAdd(1, .release);
    }

    fn wait_reads(self: *PoolReader, io: Io) !void {
        const before = self.reads_count.load(.acquire);
        for (0..reader_polls_max) |_| {
            if (self.reads_count.load(.acquire) -% before > 1) return;
            try io.sleep(.fromMilliseconds(1), .awake);
        }
        return error.Timeout;
    }
};

test "file capacity: a pooled selection change runs beside a reader" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try allocator.create(V1Fixture);
    defer allocator.destroy(fixture);
    in_place.assign_defaults(V1Fixture, fixture);
    var memory = try V1Memory.init(allocator);
    defer memory.deinit(allocator);
    const torrent = try fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    const storage = try files.open(io, torrent, .{
        .path = try output_path(temporary.dir, &path),
        .selected_set = fixture.select(),
        .dynamic_selection = true,
        .memory = memory.storage,
    }, &fixture.storage_workspace);
    {
        defer storage.close(io);
        try storage.write(io, fixture.payload[0..v1_piece_bytes], 0);
        @memset(&fixture.verified, 0);
        fixture.verified[0] = 0x80;
        var reader: PoolReader = .{
            .storage = storage,
            .expected = fixture.payload[0..v1_piece_bytes].*,
        };
        var reading = try io.concurrent(PoolReader.run, .{ &reader, io });
        defer reading.cancel(io) catch {};
        for (0..reader_changes_count) |index| {
            try reselect_first(fixture, storage, index % 2 == 1);
            try reader.wait_reads(io);
        }
        reader.stopped.store(true, .release);
        try reading.await(io);
        try std.testing.expectEqual(@as(u8, 0x80), fixture.verified[0]);
    }
    for (0..10) |index| try claim(temporary.dir, index);
}

test "file capacity: 5000 file v1 static selection keeps unselected bytes in the part file" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try allocator.create(V1Fixture);
    defer allocator.destroy(fixture);
    in_place.assign_defaults(V1Fixture, fixture);
    var memory = try V1Memory.init(allocator);
    defer memory.deinit(allocator);
    const torrent = try fixture.torrent();
    const words = fixture.select();
    var path: [files.path_bytes_max]u8 = undefined;
    const tuning: files.Tuning = .{ .memory = memory.storage, .use_part_file = true };
    const storage = try files.open(io, torrent, tuning.apply(true, .{
        .path = try output_path(temporary.dir, &path),
        .selected_set = words,
    }), &fixture.storage_workspace);
    defer storage.close(io);
    try storage.write(io, &fixture.payload, 0);
    try storage.sync(io);
    try expect_created(temporary.dir, 0, true);
    try expect_created(temporary.dir, v1_files_count - 1, true);
    try expect_created(temporary.dir, 10, false);
    try expect_created(temporary.dir, 2500, false);
    const part_name = part_file.name(torrent.info_hash);
    try std.testing.expect(exists(temporary.dir, &part_name));
    var piece: [v1_piece_bytes]u8 = undefined;
    for ([_]usize{ 1, v1_pieces_count - 2 }) |index| {
        _ = try storage.read(io, &piece, index * v1_piece_bytes);
        try std.testing.expectEqualSlices(
            u8,
            fixture.payload[index * v1_piece_bytes ..][0..v1_piece_bytes],
            &piece,
        );
    }
}

const v2_files_count = 300;
const v2_file_bytes = 4;
const v2_piece_bytes = 16384;

const V2Fixture = struct {
    source: [v2_files_count * 32 + v2_files_count * name_bytes]u8 = undefined,
    entries: [v2_files_count]metainfo_v2.File = undefined,
    paths: [v2_files_count]bencode.Span = undefined,
    storage_workspace: storage_v2.Workspace = .{},
    verified: [(v2_files_count + 7) / 8]u8 = undefined,
    piece: [v2_piece_bytes]u8 = undefined,
    priorities: [v2_files_count]u8 = undefined,
    words: [(v2_files_count + 63) / 64]u64 = undefined,

    fn content(index: usize) [v2_file_bytes]u8 {
        const value: u32 = @truncate(index *% 2654435761 +% 1);
        return @bitCast(value);
    }

    fn torrent(self: *V2Fixture) !metainfo_v2.Torrent {
        const names_start = v2_files_count * 32;
        for (&self.entries, &self.paths, 0..) |*entry, *path, index| {
            const bytes = content(index);
            self.source[index * 32 ..][0..32].* = try merkle.root(&bytes);
            const start = names_start + index * name_bytes;
            _ = try std.fmt.bufPrint(self.source[start..][0..name_bytes], "f{d:0>4}", .{index});
            path.* = .{ .start = @intCast(start), .end = @intCast(start + name_bytes) };
            entry.* = .{
                .length_bytes = v2_file_bytes,
                .piece_start = @intCast(index),
                .piece_count = 1,
                .path_components_start = @intCast(index),
                .path_components_count = 1,
                .pieces_root = .{ .start = @intCast(index * 32), .end = @intCast(index * 32 + 32) },
            };
        }
        return .{
            .source = &self.source,
            .files = &self.entries,
            .path_components = &self.paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .length_bytes = v2_files_count * v2_file_bytes,
            .aligned_length_bytes = v2_files_count * v2_piece_bytes,
            .piece_length_bytes = v2_piece_bytes,
            .piece_count = v2_files_count,
            .info_hash = @splat(6),
            .private_torrent = false,
        };
    }

    fn words_of(self: *V2Fixture) []const u64 {
        @memset(&self.words, 0);
        for (self.priorities, 0..) |priority, index| {
            if (priority != 0) self.words[index / 64] |= @as(u64, 1) << @intCast(index % 64);
        }
        return &self.words;
    }
};

test "file capacity: 300 file v2 selection reselects and recovers existing data at runtime" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try allocator.create(V2Fixture);
    defer allocator.destroy(fixture);
    in_place.assign_defaults(V2Fixture, fixture);
    var storage_memory = try files.Memory.init(allocator, .{
        .files_capacity = 512,
        .file_pool_size = 8,
        .pieces_capacity = 512,
    });
    defer storage_memory.deinit(allocator);
    var policy_memory = try file_policy.FilePolicyMemory.init(allocator, 512);
    defer policy_memory.deinit(allocator);
    const torrent = try fixture.torrent();
    @memset(&fixture.priorities, 0);
    for (0..v2_files_count) |index| {
        if (index % 3 == 0) fixture.priorities[index] = 4;
    }
    var controller = try file_policy.Controller.init_with_memory(policy_memory);
    try controller.configure_initial(io, v2_files_count, .{ .priorities = &fixture.priorities });
    var path: [files.path_bytes_max]u8 = undefined;
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try output_path(temporary.dir, &path),
        .selected_set = fixture.words_of(),
        .dynamic_selection = true,
        .memory = storage_memory,
    }, &fixture.storage_workspace);
    defer storage.close(io);
    try expect_created(temporary.dir, 0, true);
    try expect_created(temporary.dir, 1, false);
    try expect_created(temporary.dir, 299, false);
    const recovered = V2Fixture.content(298);
    try temporary.dir.writeFile(io, .{ .sub_path = "output/f0298", .data = &recovered });
    fixture.priorities[298] = 7;
    fixture.priorities[299] = 1;
    fixture.priorities[0] = 0;
    _ = try controller.request(io, &fixture.priorities, false);
    const update = (try controller.take_update(io)) orelse return error.TestMissingUpdate;
    @memset(&fixture.verified, 0);
    const report = try v2_reselection.reselect_set(io, storage, torrent, update.selected, .{
        .verified = &fixture.verified,
        .piece = &fixture.piece,
    }, .{ .deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 60000 });
    try std.testing.expectEqual(@as(u32, 1), report.created_count);
    try std.testing.expectEqual(@as(u32, 1), report.recovered_pieces);
    try expect_created(temporary.dir, 298, true);
    try expect_created(temporary.dir, 299, true);
    try expect_created(temporary.dir, 1, false);
    const entries = storage.multi.active_entries();
    try std.testing.expect(entries[298].selected and entries[299].selected);
    try std.testing.expect(!entries[0].selected and entries[0].materialized);
    try std.testing.expect(fixture.verified[298 / 8] & (@as(u8, 0x80) >> (298 % 8)) != 0);
}
