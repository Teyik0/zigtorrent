const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const active_pool = @import("active_pool.zig");

const Engine = engine_module.Engine;
const loaded_count = 600;
const active_count = 8;
const auto_seeds_max = 4;
const resume_scratch_bytes = 64 * 1024;
const source_bytes_max = 192;

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    file_path: [engine_module.path_bytes_max]u8 = undefined,
    file_path_len: usize = 0,
    active_max: u16 = active_count,

    fn init(self: *Fixture) !void {
        return self.init_with(active_count);
    }

    fn init_with(self: *Fixture, active_max: u16) !void {
        const io = testing_io;
        self.active_max = active_max;
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        try self.temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
        var parent: [engine_module.path_bytes_max]u8 = undefined;
        const parent_len = try self.temporary.dir.realPath(io, &parent);
        const joined = try std.fmt.bufPrint(&self.file_path, "{s}/a", .{parent[0..parent_len]});
        self.file_path_len = joined.len;
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        try self.open();
    }

    fn open(self: *Fixture) !void {
        self.engine.prepare();
        try self.engine.init_with_options(.{
            .transfers_limit = loaded_count,
            .transfers_capacity = loaded_count,
            .active_transfers_max = self.active_max,
            .files_capacity = 16,
            .metadata_bytes_max = 64 * 1024,
        });
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn source_path(self: *const Fixture) []const u8 {
        return self.file_path[0..self.file_path_len];
    }
};

fn tiny_source(output: *[source_bytes_max]u8, index: usize) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &digest, .{});
    try writer.print("d4:infod6:lengthi3e4:name5:t{d:0>4}", .{index});
    try writer.writeAll("12:piece lengthi16384e6:pieces20:");
    try writer.writeAll(&digest);
    try writer.writeAll("ee");
    return writer.buffered();
}

fn add_seeds(fixture: *Fixture, handles: *[loaded_count]u32, saved: ?*Saved) !void {
    for (handles, 0..) |*handle, index| {
        var source: [source_bytes_max]u8 = undefined;
        handle.* = try fixture.engine.start_seed(.{
            .torrent = try tiny_source(&source, index),
            .source_path = fixture.source_path(),
            .announce_trackers = false,
            .peer_timeout_ms = 60000,
            .resume_data = if (saved) |value| value.bytes(index) else &.{},
        });
    }
}

const Census = struct { running: u32 = 0, paused: u32 = 0, failed: u32 = 0, waiting: u32 = 0 };

fn census(engine: *Engine) !Census {
    _ = try engine.session_stats();
    var result: Census = .{};
    for (engine.slots) |*slot| switch (slot.state) {
        .running => result.running += 1,
        .paused => {
            result.paused += 1;
            result.waiting += @intFromBool(slot.waiting_active);
        },
        .failed => result.failed += 1,
        else => {},
    };
    return result;
}

fn first_with(engine: *Engine, state: engine_module.State) ?u32 {
    for (engine.slots) |*slot| if (slot.state == state) return slot.handle;
    return null;
}

const Slot = @typeInfo(@FieldType(Engine, "slots")).pointer.child;

fn slot_of(engine: *Engine, handle: u32) !*Slot {
    for (engine.slots) |*slot| if (slot.handle == handle) return slot;
    return error.TestUnexpectedResult;
}

const Saved = struct {
    storage: []u8,
    offsets: [loaded_count + 1]usize = undefined,

    fn bytes(self: *const Saved, index: usize) []const u8 {
        return self.storage[self.offsets[index]..self.offsets[index + 1]];
    }

    fn capture(self: *Saved, engine: *Engine, handles: *const [loaded_count]u32) !void {
        const scratch = try std.testing.allocator.alloc(u8, resume_scratch_bytes);
        defer std.testing.allocator.free(scratch);
        self.offsets[0] = 0;
        for (handles, 0..) |handle, index| {
            const encoded = try engine.save_resume_data(handle, scratch);
            const start = self.offsets[index];
            if (start + encoded.len > self.storage.len) return error.NoSpaceLeft;
            @memcpy(self.storage[start..][0..encoded.len], encoded);
            self.offsets[index + 1] = start + encoded.len;
        }
    }
};

fn queue_seeds(engine: *Engine) !void {
    var settings = engine.session_settings();
    settings.queue.active_seeds = auto_seeds_max;
    settings.queue.active_limit = auto_seeds_max;
    settings.queue.dont_count_slow_torrents = false;
    try engine.apply_settings(settings);
}

test "engine scale: 600 loaded seeds share 8 active workspaces and rotate" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [loaded_count]u32 = undefined;
    try add_seeds(&fixture, &handles, null);
    var counts = try census(engine);
    try std.testing.expectEqual(Census{
        .running = active_count,
        .paused = loaded_count - active_count,
        .waiting = loaded_count - active_count,
    }, counts);
    try std.testing.expectEqual(@as(u32, active_count), engine.active_pool.used);
    const stats = try engine.session_stats();
    const queued: u64 = loaded_count - active_count;
    try std.testing.expectEqual(queued, stats.num_queued_seeding_torrents);
    const stopped = first_with(engine, .running).?;
    _ = try engine.pause(stopped);
    counts = try census(engine);
    try std.testing.expectEqual(@as(u32, active_count), counts.running);
    try std.testing.expect(!(try slot_of(engine, stopped)).waiting_active);
    try std.testing.expectEqual(@as(u32, loaded_count - active_count - 1), counts.waiting);
    try queue_seeds(engine);
    for (handles) |handle| _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
    counts = try census(engine);
    try std.testing.expectEqual(@as(u32, auto_seeds_max), counts.running);
    try std.testing.expectEqual(@as(u32, 0), counts.waiting);
    try std.testing.expectEqual(@as(u32, 0), counts.failed);
    var settings = engine.session_settings();
    settings.queue.seed_time_limit = 10;
    try engine.apply_settings(settings);
    const rotated = first_with(engine, .running).?;
    const rotated_slot = try slot_of(engine, rotated);
    rotated_slot.totals.seeding_time_s = 10;
    for (0..5000) |_| {
        counts = try census(engine);
        if (counts.running == auto_seeds_max and rotated_slot.state == .paused) break;
        try testing_io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(@as(u32, auto_seeds_max), counts.running);
    try std.testing.expectEqual(engine_module.State.paused, rotated_slot.state);
    try std.testing.expect(rotated_slot.seed_limit_reached);
}

test "engine scale: 600 seeds save resume data and reload into the same queue" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var handles: [loaded_count]u32 = undefined;
    try add_seeds(&fixture, &handles, null);
    const paused_handle = handles[loaded_count - 1];
    _ = try fixture.engine.pause(paused_handle);
    _ = try census(fixture.engine);
    const storage = try std.testing.allocator.alloc(u8, loaded_count * 2048);
    defer std.testing.allocator.free(storage);
    var saved: Saved = .{ .storage = storage };
    try saved.capture(fixture.engine, &handles);
    fixture.engine.deinit();
    try fixture.open();
    const engine = fixture.engine;
    try queue_seeds(engine);
    try add_seeds(&fixture, &handles, &saved);
    var counts = try census(engine);
    try std.testing.expectEqual(@as(u32, 0), counts.failed);
    try std.testing.expectEqual(@as(u32, active_count), counts.running);
    try std.testing.expectEqual(@as(u32, loaded_count - active_count - 1), counts.waiting);
    try std.testing.expect(!(try slot_of(engine, handles[loaded_count - 1])).waiting_active);
    for (handles) |handle| _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
    counts = try census(engine);
    try std.testing.expectEqual(@as(u32, auto_seeds_max), counts.running);
    try std.testing.expectEqual(@as(u32, 0), counts.failed);
    try std.testing.expect(engine.active_pool.used_max <= active_count);
}

const announce_url = "udp://127.0.0.1:9/announce";
const magnet_bytes_max = 64;

fn download_source(output: *[source_bytes_max]u8, index: usize, tracked: bool) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &digest, .{});
    try writer.writeAll("d");
    if (tracked) try writer.print("8:announce{d}:{s}", .{ announce_url.len, announce_url });
    try writer.print("4:infod6:lengthi3e4:name5:t{d:0>4}", .{index});
    try writer.writeAll("12:piece lengthi16384e6:pieces20:");
    try writer.writeAll(&digest);
    try writer.writeAll("ee");
    return writer.buffered();
}

fn magnet_for(output: *[magnet_bytes_max]u8, source: []const u8) ![]const u8 {
    const marker = "4:infod";
    const found = std.mem.indexOf(u8, source, marker) orelse return error.InvalidMetadata;
    const info = source[found + 6 .. source.len - 1];
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &digest, .{});
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{x}", .{&digest});
}

fn add_download(fixture: *Fixture, index: usize, tracked: bool) !u32 {
    return add_download_with(fixture, index, .{ .tracked = tracked });
}

const DownloadCase = struct { tracked: bool = false, seed_after: bool = false };

fn add_download_with(fixture: *Fixture, index: usize, case: DownloadCase) !u32 {
    var source: [source_bytes_max]u8 = undefined;
    var magnet: [magnet_bytes_max]u8 = undefined;
    var name: [16]u8 = undefined;
    const file_name = try std.fmt.bufPrint(&name, "d{d:0>4}", .{index});
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = file_name, .data = "abc" });
    var path: [engine_module.path_bytes_max]u8 = undefined;
    const parent = fixture.source_path();
    const output_path = try std.fmt.bufPrint(&path, "{s}/{s}", .{
        parent[0 .. parent.len - 2],
        file_name,
    });
    const torrent = try download_source(&source, index, case.tracked);
    return fixture.engine.start(.{
        .magnet = try magnet_for(&magnet, torrent),
        .torrent = torrent,
        .output_path = output_path,
        .resume_existing = true,
        .defer_storage = true,
        .seed_after_download = if (case.seed_after) .{} else null,
    });
}

const Progress = struct { complete: u32 = 0, running: u32 = 0, waiting: u32 = 0, failed: u32 = 0 };

fn download_progress(engine: *Engine) !Progress {
    _ = try engine.session_stats();
    var result: Progress = .{};
    for (engine.slots) |*slot| {
        const snapshot = engine.snapshot(slot.handle) catch continue;
        switch (snapshot.state) {
            .complete => result.complete += 1,
            .running => {
                result.running += 1;
                _ = engine.admit_storage(slot.handle) catch {};
            },
            .paused => result.waiting += @intFromBool(slot.waiting_active),
            .failed => {
                result.failed += 1;
            },
            else => {},
        }
    }
    return result;
}

test "engine scale: 600 downloads queue beyond 8 workspaces and rotate through completion" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    for (0..loaded_count) |index| _ = try add_download(&fixture, index, false);
    const added = try census(engine);
    try std.testing.expectEqual(Census{
        .running = active_count,
        .paused = loaded_count - active_count,
        .waiting = loaded_count - active_count,
    }, added);
    try std.testing.expectEqual(@as(u32, active_count), engine.active_pool.used);
    const stats = try engine.session_stats();
    try std.testing.expect(stats.num_queued_download_torrents >= loaded_count - active_count);
    var progress: Progress = .{};
    for (0..20000) |_| {
        progress = try download_progress(engine);
        if (progress.complete == loaded_count or progress.failed != 0) break;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(Progress{ .complete = loaded_count }, progress);
    try std.testing.expectEqual(@as(u32, active_count), engine.active_pool.used_max);
}

test "engine scale: a queued download keeps imported trackers without a workspace" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [active_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        var source: [source_bytes_max]u8 = undefined;
        handle.* = try engine.start_seed(.{
            .torrent = try tiny_source(&source, index),
            .source_path = fixture.source_path(),
            .announce_trackers = false,
        });
    }
    try std.testing.expectEqual(@as(u32, active_count), engine.active_pool.used);
    const queued = try add_download(&fixture, active_count, true);
    const slot = try slot_of(engine, queued);
    try std.testing.expect(slot.active == null and slot.waiting_active);
    var exported: [2 * source_bytes_max]u8 = undefined;
    const before = try engine.export_torrent(queued, &exported);
    try std.testing.expect(std.mem.indexOf(u8, before, announce_url) != null);
    try engine.remove(handles[0]);
    _ = try engine.session_stats();
    try std.testing.expect(slot.active != null and !slot.waiting_active);
    const after = try engine.export_torrent(queued, &exported);
    try std.testing.expect(std.mem.indexOf(u8, after, announce_url) != null);
}

test "engine scale: connections_limit applies live to the session budget of running torrents" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var source: [source_bytes_max]u8 = undefined;
    const handle = try engine.start_seed(.{
        .torrent = try tiny_source(&source, 0),
        .source_path = fixture.source_path(),
        .announce_trackers = false,
    });
    const slot = try slot_of(engine, handle);
    try std.testing.expect(slot.seed_monitor.session == &engine.connection_budget);
    var settings = engine.session_settings();
    settings.swarm.connections_limit = 1;
    try engine.apply_settings(settings);
    try std.testing.expectEqual(@as(u32, 1), engine.connection_budget.limit.load(.acquire));
    try slot.seed_monitor.reserve_session();
    defer slot.seed_monitor.release_session();
    try std.testing.expectError(
        error.ConnectionCapacityExceeded,
        slot.seed_monitor.reserve_session(),
    );
}

test "engine scale: handle lookup survives removal, slot reuse and stale handles" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [loaded_count]u32 = undefined;
    try add_seeds(&fixture, &handles, null);
    for (handles) |handle|
        try std.testing.expectEqual(handle, (try engine.snapshot(handle)).handle);
    var index: usize = 0;
    while (index < loaded_count) : (index += 3) try engine.remove(handles[index]);
    index = 0;
    while (index < loaded_count) : (index += 3) {
        try std.testing.expectError(error.InvalidTransferHandle, engine.snapshot(handles[index]));
        var source: [source_bytes_max]u8 = undefined;
        const added = try engine.start_seed(.{
            .torrent = try tiny_source(&source, index),
            .source_path = fixture.source_path(),
            .announce_trackers = false,
        });
        try std.testing.expect(added > handles[loaded_count - 1]);
        try std.testing.expectEqual(added, (try engine.snapshot(added)).handle);
        try std.testing.expectError(error.InvalidTransferHandle, engine.snapshot(handles[index]));
    }
    for (handles, 0..) |handle, position| {
        if (position % 3 == 0) continue;
        try std.testing.expectEqual(handle, (try engine.snapshot(handle)).handle);
    }
    try std.testing.expectError(error.InvalidTransferHandle, engine.snapshot(0));
    try std.testing.expectError(error.InvalidTransferHandle, engine.snapshot(0xFFFF_FFFE));
}

fn running_slots(engine: *Engine) u32 {
    engine.lock_calls();
    defer engine.unlock_calls();
    var running: u32 = 0;
    for (engine.slots) |*slot| running += @intFromBool(slot.state == .running);
    return running;
}

test "engine scale: the background tick drives the auto-managed queue without calls" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [active_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        var source: [source_bytes_max]u8 = undefined;
        handle.* = try engine.start_seed(.{
            .torrent = try tiny_source(&source, index),
            .source_path = fixture.source_path(),
            .announce_trackers = false,
        });
    }
    try queue_seeds(engine);
    try engine.start_ticker(20);
    try std.testing.expectError(error.TickerRunning, engine.start_ticker(20));
    try std.testing.expectEqual(@as(u32, active_count), running_slots(engine));
    {
        engine.lock_calls();
        defer engine.unlock_calls();
        for (handles) |handle| _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
        try std.testing.expectEqual(@as(u32, active_count), running_slots_unlocked(engine));
    }
    const ticks_before = engine.tick_count();
    var running: u32 = active_count;
    for (0..500) |_| {
        running = running_slots(engine);
        if (running == auto_seeds_max) break;
        try engine.runtime.io().sleep(.fromMilliseconds(10), .awake);
    }
    try std.testing.expectEqual(@as(u32, auto_seeds_max), running);
    try std.testing.expect(engine.tick_count() > ticks_before);
}

test "engine scale: an idle ticker parks until a call adds running work" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const io = engine.runtime.io();
    try engine.start_ticker(20);
    for (0..500) |_| {
        if (engine.ticker_parked_now()) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    try std.testing.expect(engine.ticker_parked_now());
    const ticks_parked = engine.tick_count();
    try io.sleep(.fromMilliseconds(200), .awake);
    try std.testing.expectEqual(ticks_parked, engine.tick_count());
    {
        engine.lock_calls();
        defer engine.unlock_calls();
        var source: [source_bytes_max]u8 = undefined;
        _ = try engine.start_seed(.{
            .torrent = try tiny_source(&source, 0),
            .source_path = fixture.source_path(),
            .announce_trackers = false,
        });
    }
    try std.testing.expect(!engine.ticker_parked_now());
    for (0..500) |_| {
        if (engine.tick_count() > ticks_parked) break;
        try io.sleep(.fromMilliseconds(10), .awake);
    }
    try std.testing.expect(engine.tick_count() > ticks_parked);
    try std.testing.expect(!engine.ticker_parked_now());
}

fn running_slots_unlocked(engine: *Engine) u32 {
    var running: u32 = 0;
    for (engine.slots) |*slot| running += @intFromBool(slot.state == .running);
    return running;
}

fn wait_seeding(engine: *Engine, handles: []const u32) !void {
    for (0..20000) |_| {
        var seeding: usize = 0;
        for (handles) |handle| {
            const value = try engine.snapshot(handle);
            if (value.state == .failed) return error.UnexpectedTransferFailure;
            if (value.state == .running) _ = engine.admit_storage(handle) catch {};
            const ready = value.progress.phase == .seeding and value.network.listening;
            seeding += @intFromBool(ready);
        }
        if (seeding == handles.len) return;
        try engine.runtime.io().sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "engine scale: paused post-download seeds hand workspaces to queued downloads" {
    var fixture: Fixture = undefined;
    try fixture.init_with(2);
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [4]u32 = undefined;
    for (&handles, 0..) |*handle, index|
        handle.* = try add_download_with(&fixture, index, .{ .seed_after = true });
    try wait_seeding(engine, handles[0..2]);
    try std.testing.expect((try slot_of(engine, handles[2])).waiting_active);
    for (handles[0..2]) |handle| _ = try engine.pause(handle);
    _ = try engine.session_stats();
    for (handles[0..2]) |handle|
        try std.testing.expect((try slot_of(engine, handle)).active == null);
    for (handles[2..]) |handle|
        try std.testing.expect((try slot_of(engine, handle)).active != null);
    try wait_seeding(engine, handles[2..]);
    for (handles[2..]) |handle| _ = try engine.pause(handle);
    try std.testing.expectEqual(@as(u32, 0), engine.active_pool.used);
    _ = try engine.resume_transfer(handles[0]);
    try wait_seeding(engine, handles[0..1]);
    var bytes: [3]u8 = undefined;
    try std.testing.expectEqualStrings("abc", try engine.read(handles[0], .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 3,
    }, &bytes));
    try std.testing.expectEqual(@as(u32, 2), engine.active_pool.used_max);
}

const check_polls_max = 5000;

fn expect_all_checked(engine: *Engine, handles: []const u32) !void {
    var checked: std.StaticBitSet(loaded_count) = .empty;
    for (0..check_polls_max) |_| {
        const counts = try census(engine);
        try std.testing.expectEqual(@as(u32, 0), counts.failed);
        for (handles, 0..) |handle, index| {
            const phase = (try engine.snapshot(handle)).progress.phase;
            if (phase == .seeding) checked.set(index);
        }
        if (checked.count() == handles.len) return;
        try testing_io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(handles.len, checked.count());
}

fn check_more_seeds_than_slots(active_seeds: i32) !void {
    const slots = 2;
    var fixture: Fixture = undefined;
    try fixture.init_with(slots);
    defer fixture.deinit();
    const engine = fixture.engine;
    var settings = engine.session_settings();
    settings.queue.active_seeds = active_seeds;
    settings.queue.dont_count_slow_torrents = false;
    try engine.apply_settings(settings);
    var handles: [12]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        var source: [source_bytes_max]u8 = undefined;
        handle.* = try engine.start_seed(.{
            .torrent = try tiny_source(&source, index),
            .source_path = fixture.source_path(),
            .announce_trackers = false,
        });
        _ = try engine.queue_control(handle.*, .{ .set_auto_managed = true });
    }
    try expect_all_checked(engine, &handles);
    try std.testing.expectEqual(@as(u32, slots), engine.active_pool.used_max);
    const settled = try running_mask(engine, &handles);
    for (0..3) |_| _ = try census(engine);
    try std.testing.expectEqual(settled, try running_mask(engine, &handles));
}

test "engine scale: every unchecked seed gets its check when the queue limit is full" {
    try check_more_seeds_than_slots(2);
}

test "engine scale: every unchecked seed gets its check when the workspaces run out" {
    try check_more_seeds_than_slots(engine_module.torrent_queue.unlimited);
}

test "engine scale: a manual download takes the slot of an idle seed" {
    var fixture: Fixture = undefined;
    try fixture.init_with(2);
    defer fixture.deinit();
    const engine = fixture.engine;
    var settings = engine.session_settings();
    settings.queue.dont_count_slow_torrents = false;
    try engine.apply_settings(settings);
    var handles: [2]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        var source: [source_bytes_max]u8 = undefined;
        handle.* = try engine.start_seed(.{
            .torrent = try tiny_source(&source, index),
            .source_path = fixture.source_path(),
            .announce_trackers = false,
        });
        _ = try engine.queue_control(handle.*, .{ .set_auto_managed = true });
    }
    try expect_all_checked(engine, &handles);
    const added = try add_download(&fixture, 2, false);
    var progress: Progress = .{};
    for (0..check_polls_max) |_| {
        progress = try download_progress(engine);
        if (progress.complete != 0 or progress.failed != 0) break;
        try testing_io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expectEqual(@as(u32, 0), progress.failed);
    try std.testing.expectEqual(engine_module.State.complete, (try engine.snapshot(added)).state);
}

const SlowTracker = struct {
    socket: Io.net.Socket,
    starts: std.atomic.Value(u32) = .init(0),
    stops: std.atomic.Value(u32) = .init(0),
    stopped_last: [20]u8 = @splat(0),

    const reply_delay_ms = 300;

    fn open() !SlowTracker {
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        const socket = try loopback.bind(testing_io, .{ .mode = .dgram, .protocol = .udp });
        return .{ .socket = socket };
    }

    fn serve(self: *SlowTracker, io: Io) !void {
        var bytes: [256]u8 = undefined;
        while (true) {
            const message = try self.socket.receive(io, &bytes);
            if (message.data.len < 16) continue;
            var reply: [20]u8 = @splat(0);
            const action = std.mem.readInt(u32, message.data[8..12], .big);
            std.mem.writeInt(u32, reply[0..4], action, .big);
            @memcpy(reply[4..8], message.data[12..16]);
            if (action == 1 and message.data.len >= 84) {
                std.mem.writeInt(u32, reply[8..12], 1800, .big);
                try self.count(io, message.data[16..36], message.data[80..84]);
            }
            const length: usize = if (action == 0) 16 else 20;
            try self.socket.send(io, &message.from, reply[0..length]);
        }
    }

    fn count(self: *SlowTracker, io: Io, info_hash: *const [20]u8, event: *const [4]u8) !void {
        switch (std.mem.readInt(u32, event, .big)) {
            2 => _ = self.starts.fetchAdd(1, .acq_rel),
            3 => {
                if (std.mem.eql(u8, info_hash, &self.stopped_last)) return;
                self.stopped_last = info_hash.*;
                _ = self.stops.fetchAdd(1, .acq_rel);
                try io.sleep(.fromMilliseconds(reply_delay_ms), .awake);
            },
            else => {},
        }
    }
};

fn tracked_source(output: *[source_bytes_max]u8, index: usize, port: u16) ![]const u8 {
    var url: [64]u8 = undefined;
    const announce = try std.fmt.bufPrint(&url, "udp://127.0.0.1:{d}", .{port});
    var tiny: [source_bytes_max]u8 = undefined;
    const source = try tiny_source(&tiny, index);
    return std.fmt.bufPrint(output, "d8:announce{d}:{s}{s}", .{
        announce.len,
        announce,
        source[1..],
    });
}

fn start_idle_seeds(fixture: *Fixture, handles: []u32, tracker_port: ?u16) !void {
    const engine = fixture.engine;
    var settings = engine.session_settings();
    settings.queue.active_seeds = -1;
    settings.queue.active_limit = -1;
    settings.queue.dont_count_slow_torrents = false;
    try engine.apply_settings(settings);
    for (handles, 0..) |*handle, index| {
        var source: [source_bytes_max]u8 = undefined;
        handle.* = try engine.start_seed(.{
            .torrent = if (tracker_port) |port|
                try tracked_source(&source, index, port)
            else
                try tiny_source(&source, index),
            .source_path = fixture.source_path(),
            .announce_trackers = tracker_port != null,
        });
        _ = try engine.queue_control(handle.*, .{ .set_auto_managed = true });
    }
    try expect_all_checked(engine, handles);
}

fn wait_download_complete(engine: *Engine, handle: u32) !void {
    for (0..check_polls_max) |_| {
        const progress = try download_progress(engine);
        try std.testing.expectEqual(@as(u32, 0), progress.failed);
        if ((try engine.snapshot(handle)).state == .complete) return;
        try testing_io.sleep(.fromMilliseconds(1), .awake);
    }
    return error.Timeout;
}

test "engine scale: a waiting download stops one idle seed while its tracker answers slowly" {
    var tracker = try SlowTracker.open();
    defer tracker.socket.close(testing_io);
    var serving = try testing_io.concurrent(SlowTracker.serve, .{ &tracker, testing_io });
    defer serving.cancel(testing_io) catch {};
    var fixture: Fixture = undefined;
    try fixture.init_with(8);
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [8]u32 = undefined;
    try start_idle_seeds(&fixture, &handles, tracker.socket.address.getPort());
    for (0..check_polls_max) |_| {
        if (tracker.starts.load(.acquire) >= handles.len) break;
        engine.tick();
        try testing_io.sleep(.fromMilliseconds(1), .awake);
    }
    try std.testing.expect(tracker.starts.load(.acquire) >= handles.len);
    const added = try add_download(&fixture, handles.len, false);
    try wait_download_complete(engine, added);
    try expect_all_checked(engine, &handles);
    for (0..20) |_| engine.tick();
    try std.testing.expectEqual(@as(u32, 1), tracker.stops.load(.acquire));
}

test "engine scale: a stopped seed whose place cannot be taken yet is the only one stopped" {
    var fixture: Fixture = undefined;
    try fixture.init_with(4);
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [4]u32 = undefined;
    try start_idle_seeds(&fixture, &handles, null);
    active_pool.refusing_tested.store(true, .monotonic);
    defer active_pool.refusing_tested.store(false, .monotonic);
    const added = try add_download(&fixture, handles.len, false);
    var source: [source_bytes_max]u8 = undefined;
    const unchecked = try engine.start_seed(.{
        .torrent = try tiny_source(&source, handles.len + 1),
        .source_path = fixture.source_path(),
        .announce_trackers = false,
    });
    _ = try engine.queue_control(unchecked, .{ .set_auto_managed = true });
    for (0..20) |_| {
        engine.tick();
        _ = try census(engine);
    }
    try std.testing.expectEqual(@as(u32, 3), @popCount(try running_mask(engine, &handles)));
    active_pool.refusing_tested.store(false, .monotonic);
    try wait_download_complete(engine, added);
    try expect_all_checked(engine, &.{unchecked});
}

fn running_mask(engine: *Engine, handles: []const u32) !u32 {
    var mask: u32 = 0;
    for (handles, 0..) |handle, index| {
        const slot = try slot_of(engine, handle);
        if (slot.state == .running) mask |= @as(u32, 1) << @intCast(index);
    }
    return mask;
}

test "engine scale: idle auto-managed seeds rotate their workspaces to queued seeds" {
    var fixture: Fixture = undefined;
    try fixture.init_with(2);
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [4]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        var source: [source_bytes_max]u8 = undefined;
        handle.* = try engine.start_seed(.{
            .torrent = try tiny_source(&source, index),
            .source_path = fixture.source_path(),
            .announce_trackers = false,
        });
    }
    var settings = engine.session_settings();
    settings.queue.active_seeds = 4;
    settings.queue.dont_count_slow_torrents = false;
    try engine.apply_settings(settings);
    for (handles) |handle| _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
    const held = (try census(engine));
    try std.testing.expectEqual(@as(u32, 2), held.running);
    try expect_all_checked(engine, &handles);
    const before = try running_mask(engine, &handles);
    _ = try census(engine);
    try std.testing.expectEqual(before, try running_mask(engine, &handles));
    settings.queue.dont_count_slow_torrents = true;
    settings.queue.auto_manage_startup = 0;
    try engine.apply_settings(settings);
    var seen: u32 = before;
    for (0..check_polls_max) |_| {
        if (seen == 0xf) break;
        try testing_io.sleep(.fromMilliseconds(1), .awake);
        const counts = try census(engine);
        try std.testing.expectEqual(@as(u32, 2), counts.running);
        try std.testing.expectEqual(@as(u32, 0), counts.failed);
        try std.testing.expectEqual(@as(u32, 2), engine.active_pool.used);
        seen |= try running_mask(engine, &handles);
    }
    try std.testing.expectEqual(@as(u32, 0xf), seen);
    try std.testing.expectEqual(@as(u32, 2), engine.active_pool.used_max);
    settings.queue.auto_manage_startup = 60;
    try engine.apply_settings(settings);
    const settled = try running_mask(engine, &handles);
    _ = try census(engine);
    try std.testing.expectEqual(settled, try running_mask(engine, &handles));
}

test "engine scale: SDK consumer capacities open and claim a slot on lazily charged memory" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "a", .data = "abc" });
    var parent: [engine_module.path_bytes_max]u8 = undefined;
    const parent_len = try temporary.dir.realPath(io, &parent);
    var path: [engine_module.path_bytes_max]u8 = undefined;
    const source_path = try std.fmt.bufPrint(&path, "{s}/a", .{parent[0..parent_len]});
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init_with_options(.{
        .transfers_limit = 4096,
        .transfers_capacity = 4096,
        .active_transfers_max = 32,
        .seed_connections_max = 128,
        .download_peers_max = 64,
        .network_autostart = false,
    });
    defer engine.deinit();
    const record_bytes_min = 16 * 1024 * 1024 * 1024;
    try std.testing.expect(engine.torrent_region.len >= record_bytes_min);
    var source: [source_bytes_max]u8 = undefined;
    const handle = try engine.start_seed(.{
        .torrent = try tiny_source(&source, 0),
        .source_path = source_path,
        .announce_trackers = false,
    });
    try std.testing.expectEqual(@as(usize, 1), engine.slots.len);
    try std.testing.expectEqual(handle, (try engine.snapshot(handle)).handle);
}

test "engine scale: a refused add leaves no parsed metadata in the memory of its slot" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    for (0..2) |_| {
        if (engine.start_seed(.{
            .torrent = "d1:ali1ei2ei3eee",
            .source_path = fixture.source_path(),
            .announce_trackers = false,
        })) |_| return error.TestUnexpectedResult else |_| {}
        const parsed = std.mem.sliceAsBytes(engine.slots[0].memory.nodes()[0..4]);
        try std.testing.expect(!std.mem.allEqual(u8, parsed, 0));
        engine.tick();
        try std.testing.expect(std.mem.allEqual(u8, parsed, 0));
    }
}
