const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const alerts = @import("alerts.zig");
const check_queue = @import("check_queue.zig");
const resume_data = @import("../storage/resume_data.zig");

const Engine = engine_module.Engine;
const Format = enum { v1, v2, hybrid };
const formats = [_]Format{ .v1, .v2, .hybrid };
const active_count = 2;
const checks_count = 9;
const slots_count = active_count + checks_count;
const poll_ms = 2;
const polls_max = 5000;
const source_bytes_max = 512;
const content = "abc";
const damaged = "abx";

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    parent: [engine_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,
    holders: [active_count]u32 = undefined,

    fn init(self: *Fixture) !void {
        try self.open(.{
            .transfers_limit = slots_count,
            .active_transfers_max = active_count,
        });
        errdefer self.deinit();
        for (&self.holders, 0..) |*holder, index| {
            holder.* = try self.add_seed(.{ .index = 100 + index, .format = .v1 });
            try wait_seeding(self.engine, holder.*);
        }
    }

    fn open(self: *Fixture, options: engine_module.InitOptions) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(options);
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    const Case = struct {
        index: usize,
        format: Format,
        intact: bool = true,
        check_full: bool = false,
        resume_existing: bool = true,
        keep_discovering: bool = true,
        defer_storage: bool = true,
        resume_data: []const u8 = &.{},
        modified_s: ?i64 = null,
    };

    fn write_content(self: *Fixture, case: Case, output: []u8) ![]const u8 {
        const io = testing_io;
        var name: [32]u8 = undefined;
        const root = try std.fmt.bufPrint(&name, "c{d:0>3}", .{case.index});
        const data = if (case.intact) content else damaged;
        if (case.format == .v1) {
            try self.write_file(root, data, case.modified_s);
        } else {
            self.temporary.dir.createDir(io, root, .default_dir) catch |err|
                if (err != error.PathAlreadyExists) return err;
            var file: [40]u8 = undefined;
            const path = try std.fmt.bufPrint(&file, "{s}/a", .{root});
            try self.write_file(path, data, case.modified_s);
        }
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], root });
    }

    fn write_file(self: *Fixture, path: []const u8, data: []const u8, modified_s: ?i64) !void {
        const io = testing_io;
        try self.temporary.dir.writeFile(io, .{ .sub_path = path, .data = data });
        const date: Io.Timestamp = .fromNanoseconds(
            @as(i96, modified_s orelse return) * std.time.ns_per_s,
        );
        const file = try self.temporary.dir.openFile(io, path, .{ .mode = .read_write });
        defer file.close(io);
        try file.setTimestamps(io, .{ .modify_timestamp = .{ .new = date } });
    }

    fn add_seed(self: *Fixture, case: Case) !u32 {
        var source: [source_bytes_max]u8 = undefined;
        var path: [engine_module.path_bytes_max]u8 = undefined;
        return self.engine.start_seed(.{
            .torrent = try torrent_source(case, &source),
            .source_path = try self.write_content(case, &path),
            .announce_trackers = false,
            .check_full = case.check_full,
            .resume_data = case.resume_data,
        });
    }

    fn add_download(self: *Fixture, case: Case) !u32 {
        var source: [source_bytes_max]u8 = undefined;
        var path: [engine_module.path_bytes_max]u8 = undefined;
        var uri: [128]u8 = undefined;
        const torrent = try torrent_source(case, &source);
        return self.engine.start(.{
            .magnet = try magnet_for(case.format, torrent, &uri),
            .torrent = torrent,
            .output_path = try self.write_content(case, &path),
            .resume_existing = case.resume_existing,
            .defer_storage = case.defer_storage,
            .dynamic_selection = true,
            .keep_discovering = case.keep_discovering,
            .timeout_ms = std.math.maxInt(u32),
            .resume_data = case.resume_data,
        });
    }

    fn add_paused_seed(self: *Fixture, index: usize) !u32 {
        const handle = try self.add_seed(.{ .index = index, .format = formats[index % 3] });
        _ = try self.engine.request_pause(handle);
        return handle;
    }

    fn saved(self: *Fixture, handle: u32, output: []u8) ![]const u8 {
        return self.engine.save_resume_data(handle, output);
    }

    fn holders_running(self: *Fixture) !void {
        for (self.holders) |holder| {
            const state = (try self.engine.snapshot(holder)).state;
            try std.testing.expectEqual(engine_module.State.running, state);
        }
    }
};

fn torrent_source(case: Fixture.Case, output: *[source_bytes_max]u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    var piece_v1: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(content, &piece_v1, .{});
    var root_v2: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(content, &root_v2, .{});
    if (case.format == .v1) {
        try writer.print("d4:infod6:lengthi3e4:name4:c{d:0>3}", .{case.index});
        try writer.writeAll("12:piece lengthi16384e6:pieces20:");
        try writer.writeAll(&piece_v1);
        try writer.writeAll("ee");
        return writer.buffered();
    }
    try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi3e11:pieces root32:");
    try writer.writeAll(&root_v2);
    try writer.writeAll("eee");
    if (case.format == .hybrid) try writer.writeAll("5:filesld6:lengthi3e4:pathl1:aeee");
    try writer.print("12:meta versioni2e4:name4:c{d:0>3}12:piece lengthi16384e", .{case.index});
    if (case.format == .hybrid) {
        try writer.writeAll("6:pieces20:");
        try writer.writeAll(&piece_v1);
    }
    try writer.writeAll("e12:piece layersdee");
    return writer.buffered();
}

fn magnet_for(format: Format, source: []const u8, output: []u8) ![]const u8 {
    const start = "d4:info".len;
    const end = if (format == .v1) source.len - 1 else source.len - "12:piece layersdee".len;
    const info = source[start..end];
    if (format == .v1) {
        var digest: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(info, &digest, .{});
        return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{x}", .{&digest});
    }
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(info, &digest, .{});
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btmh:1220{x}", .{&digest});
}

fn wait_seeding(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.state == .running and snapshot.progress.phase == .seeding) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_checked(engine: *Engine, handle: u32) !engine_module.TorrentStatus {
    for (0..polls_max) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        if (status.error_name.len != 0) return error.UnexpectedTransferFailure;
        if (status.state != .checking_files) return status;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine check: imports verified while every slot is taken report their real pieces" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [checks_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        handle.* = try fixture.add_download(.{
            .index = index,
            .format = formats[index % formats.len],
            .intact = index % 4 != 3,
        });
        _ = try engine.request_pause(handle.*);
        _ = try engine.admit_storage(handle.*);
    }
    for (handles, 0..) |handle, index| {
        const status = try wait_checked(engine, handle);
        const expected: u32 = if (index % 4 != 3) 1 else 0;
        try std.testing.expectEqual(expected, status.pieces_verified);
        try std.testing.expect(status.paused);
    }
    try fixture.holders_running();
}

test "engine check: a full seed check without a free slot is never reported as finished" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [checks_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        handle.* = try fixture.add_seed(.{
            .index = index,
            .format = formats[index % formats.len],
            .intact = index % 4 != 3,
            .check_full = true,
        });
        _ = try engine.request_pause(handle.*);
    }
    for (handles, 0..) |handle, index| {
        const status = try wait_checked(engine, handle);
        const intact = index % 4 != 3;
        try std.testing.expectEqual(@as(u32, @intFromBool(intact)), status.pieces_verified);
        try std.testing.expectEqual(intact, status.finished);
    }
    try fixture.holders_running();
}

test "engine check: a forced recheck of paused torrents runs beside busy slots" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [checks_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        handle.* = try fixture.add_paused_seed(index);
        var path: [engine_module.path_bytes_max]u8 = undefined;
        _ = try fixture.write_content(.{
            .index = index,
            .format = formats[index % formats.len],
            .intact = index % 4 != 3,
        }, &path);
    }
    for (handles) |handle| _ = try engine.force_recheck(handle, 0);
    for (handles, 0..) |handle, index| {
        errdefer describe(engine, handle, index);
        const status = try wait_checked(engine, handle);
        const intact = index % 4 != 3;
        try std.testing.expectEqual(@as(u32, @intFromBool(intact)), status.pieces_verified);
        try std.testing.expectEqual(intact, status.finished);
        try std.testing.expect(status.paused);
    }
    try fixture.holders_running();
}

fn describe(engine: *Engine, handle: u32, index: usize) void {
    const snapshot = engine.snapshot(handle) catch |err| {
        std.debug.print("torrent {d}: {t}\n", .{ index, err });
        return;
    };
    std.debug.print("torrent {d}: state {t}, phase {t}, error '{s}'\n", .{
        index, snapshot.state, snapshot.progress.phase, snapshot.error_name,
    });
}

fn wait_ended(engine: *Engine, handle: u32) !void {
    for (engine.slots) |*slot| {
        if (slot.state != .running or slot.handle != handle) continue;
        for (0..polls_max) |_| {
            if (slot.done.load(.acquire)) return slot.done.store(false, .release);
            try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }
    return error.TestUnexpectedResult;
}

test "engine check: a seed stopped just after its check found damage is paused" {
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = 3, .active_transfers_max = 3 });
    defer fixture.deinit();
    const engine = fixture.engine;
    for (formats, 0..) |format, index| {
        const handle = try fixture.add_seed(.{
            .index = index,
            .format = format,
            .intact = false,
            .check_full = true,
        });
        try wait_ended(engine, handle);
        const stopped = try engine.pause(handle);
        try std.testing.expectEqual(engine_module.State.paused, stopped.state);
        const incomplete = try engine.torrent_status(handle);
        try std.testing.expectEqual(@as(i64, 0), incomplete.completed_time_s);
        try std.testing.expectError(error.TransferNotFinished, engine.completion(handle));
        var path: [engine_module.path_bytes_max]u8 = undefined;
        _ = try fixture.write_content(.{ .index = index, .format = format }, &path);
        _ = try engine.request_resume(handle);
        try wait_seeding(engine, handle);
        const status = try engine.torrent_status(handle);
        try std.testing.expectEqual(@as(u32, 1), status.pieces_verified);
        try std.testing.expect(status.finished);
    }
}

fn expect_left_alone(engine: *Engine, handle: u32) !void {
    for (0..50) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        try std.testing.expect(status.paused and status.auto_managed and !status.finished);
        try std.testing.expectEqual(alerts.TorrentState.downloading, status.state);
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
}

fn wait_left_alone(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        engine.tick();
        if ((try engine.snapshot(handle)).state == .paused) break;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.Timeout;
    try expect_left_alone(engine, handle);
}

fn wait_ticked_seeding(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        engine.tick();
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .running and snapshot.progress.phase == .seeding) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine check: the queue leaves an incomplete seed alone until a resume or a recheck" {
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = 3, .active_transfers_max = 3 });
    defer fixture.deinit();
    const engine = fixture.engine;
    for (formats, 0..) |format, index| for ([_]bool{ false, true }) |rechecked| {
        const handle = try fixture.add_seed(.{
            .index = index,
            .format = format,
            .intact = false,
            .check_full = true,
        });
        _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
        try wait_left_alone(engine, handle);
        _ = try engine.request_resume(handle);
        try wait_left_alone(engine, handle);
        var path: [engine_module.path_bytes_max]u8 = undefined;
        _ = try fixture.write_content(.{ .index = index, .format = format }, &path);
        if (rechecked)
            _ = try engine.force_recheck(handle, 0)
        else
            _ = try engine.request_resume(handle);
        try wait_ticked_seeding(engine, handle);
        try std.testing.expect((try engine.torrent_status(handle)).finished);
        try engine.remove(handle);
    };
}

test "engine check: an incomplete seed resumed without a free place is checked when one opens" {
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = 2, .active_transfers_max = 1 });
    defer fixture.deinit();
    const engine = fixture.engine;
    const handle = try fixture.add_seed(.{
        .index = 0,
        .format = .v1,
        .intact = false,
        .check_full = true,
    });
    _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
    try wait_left_alone(engine, handle);
    const holder = try fixture.add_seed(.{ .index = 1, .format = .v1 });
    try wait_seeding(engine, holder);
    var path: [engine_module.path_bytes_max]u8 = undefined;
    _ = try fixture.write_content(.{ .index = 0, .format = .v1 }, &path);
    try std.testing.expect((try engine.request_resume(handle)).state == .paused);
    for (0..50) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        try std.testing.expect(status.paused and !status.finished);
        try std.testing.expectEqual(alerts.TorrentState.checking_files, status.state);
    }
    _ = try engine.pause(holder);
    try wait_ticked_seeding(engine, handle);
}

test "engine check: a pause ends the wait of an incomplete seed for a place" {
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = 2, .active_transfers_max = 1 });
    defer fixture.deinit();
    const engine = fixture.engine;
    const handle = try fixture.add_seed(.{
        .index = 0,
        .format = .v1,
        .intact = false,
        .check_full = true,
    });
    _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
    try wait_left_alone(engine, handle);
    const holder = try fixture.add_seed(.{ .index = 1, .format = .v1 });
    try wait_seeding(engine, holder);
    var path: [engine_module.path_bytes_max]u8 = undefined;
    _ = try fixture.write_content(.{ .index = 0, .format = .v1 }, &path);
    _ = try engine.request_resume(handle);
    const waiting = try engine.torrent_status(handle);
    try std.testing.expectEqual(alerts.TorrentState.checking_files, waiting.state);
    _ = try engine.request_pause(handle);
    try expect_left_alone(engine, handle);
    _ = try engine.pause(holder);
    try expect_left_alone(engine, handle);
    _ = try engine.request_resume(handle);
    try wait_ticked_seeding(engine, handle);
}

test "engine check: a parked incomplete seed stays parked while queued torrents use its place" {
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = 4, .active_transfers_max = 1 });
    defer fixture.deinit();
    const engine = fixture.engine;
    const parked = try fixture.add_seed(.{
        .index = 0,
        .format = .v1,
        .intact = false,
        .check_full = true,
    });
    _ = try engine.queue_control(parked, .{ .set_auto_managed = true });
    try wait_left_alone(engine, parked);
    var queued: [3]u32 = undefined;
    for (&queued, formats, 1..) |*handle, format, index| {
        handle.* = try fixture.add_seed(.{ .index = index, .format = format, .check_full = true });
        _ = try engine.queue_control(handle.*, .{ .set_auto_managed = true });
    }
    for (queued) |handle| {
        try wait_ticked_seeding(engine, handle);
        try expect_left_alone(engine, parked);
        try engine.remove(handle);
        try expect_left_alone(engine, parked);
    }
    _ = try engine.request_resume(parked);
    try wait_left_alone(engine, parked);
}

fn wait_failed(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) {
            try std.testing.expectEqualStrings("HashMismatch", snapshot.error_name);
            return;
        }
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine check: a seed whose first check failed serves after its file is back and a resume" {
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = 3, .active_transfers_max = 3 });
    defer fixture.deinit();
    const engine = fixture.engine;
    for (formats, 0..) |format, index| {
        const handle = try fixture.add_seed(.{ .index = index, .format = format, .intact = false });
        try wait_failed(engine, handle);
        var path: [engine_module.path_bytes_max]u8 = undefined;
        _ = try fixture.write_content(.{ .index = index, .format = format }, &path);
        _ = try engine.request_resume(handle);
        try wait_seeding(engine, handle);
    }
}

fn expect_queued(engine: *Engine, handle: u32) !void {
    const status = try engine.torrent_status(handle);
    try std.testing.expectEqual(alerts.TorrentState.checking_files, status.state);
    try std.testing.expect(!status.finished);
    const position = (try engine.check_position(handle)) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(check_queue.State.queued, position.state);
}

fn count_alerts(engine: *Engine, handle: u32, kind: alerts.Kind) !u32 {
    var buffer: [alerts.pop_max]alerts.Alert = undefined;
    var total: u32 = 0;
    while (true) {
        const popped = try engine.pop_alerts(&buffer);
        for (popped.alerts) |alert| {
            if (alert.handle == handle and alert.kind == kind) total += 1;
        }
        if (popped.pending == 0) return total;
    }
}

test "engine check: a waiting check survives pause and resume and is cancelled by removal" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var settings = engine.session_settings();
    settings.alert_mask = alerts.mask_all;
    try engine.apply_settings(settings);
    var handles: [4]u32 = undefined;
    for (&handles, 0..) |*handle, index| handle.* = try fixture.add_paused_seed(index);
    const blocker = try engine.force_recheck(handles[0], 0);
    try std.testing.expectEqual(check_queue.State.checking, blocker.state);
    for (handles[1..]) |handle| {
        try engine.check_queue.enqueue(handle, 0);
        try engine.check_queue.set_paused(handle, true);
    }
    for (handles[1..]) |handle| try expect_queued(engine, handle);
    _ = try engine.request_pause(handles[1]);
    _ = try engine.set_check_paused(handles[2], false);
    _ = try engine.request_resume(handles[2]);
    try engine.remove(handles[3]);
    try std.testing.expectError(error.InvalidTransferHandle, engine.check_position(handles[3]));
    _ = try engine.set_check_paused(handles[1], false);
    const paused = try wait_checked(engine, handles[1]);
    try std.testing.expectEqual(@as(u32, 1), paused.pieces_verified);
    try std.testing.expect(paused.paused);
    const waiting = try wait_checked(engine, handles[2]);
    try std.testing.expectEqual(@as(u32, 1), waiting.pieces_verified);
    const alerted = try count_alerts(engine, handles[1], .torrent_checked);
    try std.testing.expectEqual(@as(u32, 1), alerted);
    try std.testing.expect(engine.active_pool.used <= active_count);
    try fixture.holders_running();
    try engine.remove(fixture.holders[0]);
    fixture.holders[0] = handles[2];
    for (0..polls_max) |_| {
        engine.tick();
        if ((try engine.snapshot(handles[2])).state == .running) break;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    try wait_seeding(engine, handles[2]);
    try std.testing.expectEqual(
        engine_module.State.paused,
        (try engine.snapshot(handles[1])).state,
    );
}

test "engine check: resume data saved before a check is not trusted and is checked on reload" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const bytes = try std.testing.allocator.alloc(u8, 64 * 1024);
    defer std.testing.allocator.free(bytes);
    const workspace = try std.testing.allocator.create(resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    for (formats, 0..) |format, index| {
        const case: Fixture.Case = .{ .index = index, .format = format };
        const handle = try fixture.add_download(case);
        _ = try engine.request_pause(handle);
        _ = try engine.admit_storage(handle);
        const checked = try wait_checked(engine, handle);
        try std.testing.expectEqual(@as(u32, 1), checked.pieces_verified);
        const before = try resume_data.decode(try fixture.saved(handle, bytes), workspace);
        try std.testing.expect(resume_data.any_piece(before));
        try engine.check_queue.enqueue(handle, 0);
        try engine.check_queue.set_paused(handle, true);
        const queued = try fixture.saved(handle, bytes);
        const decoded = try resume_data.decode(queued, workspace);
        const unstamped = decoded.file_stamps.len == 0;
        try std.testing.expect(unstamped or !resume_data.any_piece(decoded));
        try std.testing.expect(!decoded.seed_mode);
        try std.testing.expect(decoded.paused);
        try engine.remove(handle);
        var reloaded = case;
        reloaded.resume_data = queued;
        reloaded.resume_existing = false;
        const restored = try fixture.add_download(reloaded);
        _ = try engine.admit_storage(restored);
        const result = try wait_checked(engine, restored);
        try std.testing.expectEqual(@as(u32, 1), result.pieces_verified);
        try std.testing.expect(result.paused);
        try engine.remove(restored);
    }
}

fn wait_verified(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        if (status.error_name.len != 0) return error.UnexpectedTransferFailure;
        if (status.pieces_verified == 1) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn slot_of(engine: *Engine, handle: u32) !*@TypeOf(engine.slots[0]) {
    for (engine.slots) |*slot| if (slot.handle == handle) return slot;
    return error.TestUnexpectedResult;
}

fn wait_priorities_applied(engine: *Engine, handle: u32) !void {
    const io = engine.runtime.io();
    const slot = try slot_of(engine, handle);
    for (0..polls_max) |_| {
        engine.tick();
        const policy = slot.file_policy.snapshot(io);
        if (!slot.resume_priorities_pending and !policy.pending and !policy.applying) return;
        try io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_damage_found(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        engine.tick();
        const status = try engine.torrent_status(handle);
        if (status.pieces_checked == 1 and status.pieces_verified == 0) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine check: resume data spares a complete download its read until a file date moves" {
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = 3, .active_transfers_max = 3 });
    defer fixture.deinit();
    const engine = fixture.engine;
    const bytes = try std.testing.allocator.alloc(u8, 64 * 1024);
    defer std.testing.allocator.free(bytes);
    for (formats, 0..) |format, index| {
        errdefer std.debug.print("{t} download\n", .{format});
        var case: Fixture.Case = .{
            .index = index,
            .format = format,
            .defer_storage = false,
            .modified_s = 86400,
        };
        const first = try fixture.add_download(case);
        try wait_verified(engine, first);
        case.resume_data = try fixture.saved(first, bytes);
        case.resume_existing = false;
        case.intact = false;
        try engine.remove(first);
        const unread = try fixture.add_download(case);
        try wait_verified(engine, unread);
        try wait_priorities_applied(engine, unread);
        const status = try engine.torrent_status(unread);
        try std.testing.expectEqual(@as(u32, 1), status.pieces_verified);
        try std.testing.expectEqual(@as(u32, 0), status.pieces_checked);
        try engine.remove(unread);
        case.modified_s = 2 * 86400;
        const moved = try fixture.add_download(case);
        try wait_damage_found(engine, moved);
        try engine.remove(moved);
    }
}

test "engine check: resume data spares a complete seed its read until a file date moves" {
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = 3, .active_transfers_max = 3 });
    defer fixture.deinit();
    const engine = fixture.engine;
    const bytes = try std.testing.allocator.alloc(u8, 64 * 1024);
    defer std.testing.allocator.free(bytes);
    for (formats, 0..) |format, index| {
        errdefer std.debug.print("{t} seed\n", .{format});
        var case: Fixture.Case = .{ .index = index, .format = format, .modified_s = 86400 };
        const first = try fixture.add_seed(case);
        try wait_seeding(engine, first);
        case.resume_data = try fixture.saved(first, bytes);
        try engine.remove(first);
        for ([_]i64{ 86400, 2 * 86400 }, [_]bool{ true, false }) |modified_s, trusted| {
            case.modified_s = modified_s;
            const reloaded = try fixture.add_seed(case);
            try std.testing.expectEqual(trusted, (try slot_of(engine, reloaded)).seed_mode);
            try wait_seeding(engine, reloaded);
            try engine.remove(reloaded);
        }
    }
}

test "engine check: a plain reload opens the files of a paused torrent saved before a recheck" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const bytes = try std.testing.allocator.alloc(u8, 64 * 1024);
    defer std.testing.allocator.free(bytes);
    const workspace = try std.testing.allocator.create(resume_data.Workspace);
    defer std.testing.allocator.destroy(workspace);
    for (formats, 0..) |format, index| {
        const case: Fixture.Case = .{ .index = index, .format = format };
        const handle = try fixture.add_download(case);
        _ = try engine.request_pause(handle);
        _ = try engine.admit_storage(handle);
        _ = try wait_checked(engine, handle);
        try engine.check_queue.enqueue(handle, 0);
        try engine.check_queue.set_paused(handle, true);
        _ = try engine.request_resume(handle);
        const queued = try fixture.saved(handle, bytes);
        const decoded = try resume_data.decode(queued, workspace);
        try std.testing.expect(!decoded.paused);
        try std.testing.expectEqual(@as(usize, 0), decoded.file_stamps.len);
        try engine.remove(handle);
        try engine.remove(fixture.holders[0]);
        var reloaded = case;
        reloaded.resume_data = queued;
        reloaded.resume_existing = false;
        reloaded.defer_storage = false;
        const restored = try fixture.add_download(reloaded);
        try wait_verified(engine, restored);
        try engine.remove(restored);
        fixture.holders[0] = try fixture.add_seed(.{ .index = 100, .format = .v1 });
        try wait_seeding(engine, fixture.holders[0]);
    }
}

test "engine check: the automatic queue never stops a running check" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var settings = engine.session_settings();
    settings.queue.active_seeds = active_count;
    settings.queue.active_downloads = 0;
    settings.queue.active_limit = active_count;
    settings.queue.dont_count_slow_torrents = false;
    try engine.apply_settings(settings);
    for (fixture.holders) |holder|
        _ = try engine.queue_control(holder, .{ .set_auto_managed = true });
    var handles: [checks_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        const case: Fixture.Case = .{
            .index = index,
            .format = formats[index % formats.len],
            .check_full = true,
        };
        handle.* = if (index % 2 == 0)
            try fixture.add_seed(case)
        else
            try fixture.add_download(case);
        _ = try engine.queue_control(handle.*, .{ .set_auto_managed = true });
        if (index % 2 != 0) _ = try engine.admit_storage(handle.*);
    }
    for (handles) |handle| {
        const status = try wait_checked(engine, handle);
        try std.testing.expectEqual(@as(u32, 1), status.pieces_verified);
        try std.testing.expect(status.auto_managed);
    }
    try std.testing.expectEqual(@as(u32, 0), engine.active_pool.checks_used);
    try std.testing.expect(engine.active_pool.used <= active_count);
}

test "engine check: a cancelled check leaves a paused torrent paused and unverified" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const handle = try fixture.add_seed(.{ .index = 0, .format = .v2, .check_full = true });
    _ = try engine.request_pause(handle);
    try std.testing.expect(try engine.cancel_check(handle));
    try std.testing.expect(!try engine.cancel_check(handle));
    const status = try engine.torrent_status(handle);
    try std.testing.expect(status.paused);
    try std.testing.expect(!status.finished);
    try std.testing.expectEqual(alerts.TorrentState.downloading, status.state);
    try std.testing.expectEqual(@as(u32, 0), engine.active_pool.checks_used);
    _ = try engine.force_recheck(handle, 0);
    const checked = try wait_checked(engine, handle);
    try std.testing.expect(checked.finished and checked.paused);
}

test "engine check: twenty queued checks run one after the other without waiting for a tick" {
    const queued_count = 20;
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = queued_count, .active_transfers_max = queued_count });
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [queued_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| handle.* = try fixture.add_paused_seed(index);
    const io = engine.runtime.io();
    try engine.start_ticker(engine_module.tick_interval_ms_default);
    const start = Io.Clock.awake.now(io);
    {
        engine.lock_calls();
        defer engine.unlock_calls();
        _ = try engine.force_recheck(handles[0], 0);
        for (handles[1..]) |handle| try engine.check_queue.enqueue(handle, 0);
    }
    try wait_queue_empty(engine);
    const elapsed_ms = start.durationTo(Io.Clock.awake.now(io)).toMilliseconds();
    try std.testing.expect(elapsed_ms < 5 * engine_module.tick_interval_ms_default);
    engine.lock_calls();
    defer engine.unlock_calls();
    for (handles) |handle| {
        const status = try engine.torrent_status(handle);
        try std.testing.expectEqual(@as(u32, 1), status.pieces_verified);
        try std.testing.expect(status.paused);
    }
}

test "engine check: a paused download without peers is still paused once its check ends" {
    const queued_count = 20;
    const rounds = 10;
    const tick_ms = engine_module.tick_interval_ms_default;
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = queued_count, .active_transfers_max = queued_count });
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [queued_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| {
        handle.* = try fixture.add_download(.{
            .index = index,
            .format = formats[index % formats.len],
            .intact = false,
            .keep_discovering = false,
        });
        _ = try engine.request_pause(handle.*);
        _ = try engine.admit_storage(handle.*);
    }
    try engine.start_ticker(tick_ms);
    for (0..rounds) |_| {
        try wait_queue_empty(engine);
        engine.lock_calls();
        defer engine.unlock_calls();
        for (handles) |handle| {
            const status = try engine.torrent_status(handle);
            try std.testing.expect(status.paused);
            try std.testing.expectEqual(@as(u32, 0), status.pieces_verified);
        }
        for (handles) |handle| try engine.check_queue.enqueue(handle, 0);
        engine.tick();
    }
    try wait_queue_empty(engine);
    try engine.runtime.io().sleep(.fromMilliseconds(3 * tick_ms), .awake);
    engine.lock_calls();
    defer engine.unlock_calls();
    for (handles) |handle| try std.testing.expect((try engine.torrent_status(handle)).paused);
}

fn wait_queue_empty(engine: *Engine) !void {
    for (0..30_000 / poll_ms) |_| {
        engine.lock_calls();
        const left = engine.check_queue.len;
        engine.unlock_calls();
        if (left == 0) return;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine check: closing with checks waiting returns every workspace" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [checks_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| handle.* = try fixture.add_paused_seed(index);
    _ = try engine.force_recheck(handles[0], 0);
    for (handles[1..]) |handle| try engine.check_queue.enqueue(handle, 0);
    try std.testing.expectEqual(@as(u32, checks_count), engine.check_queue.len);
    try engine.close();
}

test "engine check: active_checking sets how many checks run beside busy slots" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    var handles: [checks_count]u32 = undefined;
    for (&handles, 0..) |*handle, index| handle.* = try fixture.add_paused_seed(index);
    for (handles) |handle| try engine.check_queue.enqueue(handle, 0);
    const checking_max = 4;
    try engine.set_active_checking(checking_max);
    try std.testing.expectEqual(@as(u32, checking_max), engine.active_pool.checks_used);
    try std.testing.expectEqual(@as(u32, active_count), engine.active_pool.used);
    try fixture.holders_running();
    for (handles) |handle| {
        const status = try wait_checked(engine, handle);
        try std.testing.expectEqual(@as(u32, 1), status.pieces_verified);
        try std.testing.expect(status.paused);
    }
    try std.testing.expectEqual(@as(u32, 0), engine.active_pool.checks_used);
}

test "engine check: the smallest engine checks its only torrent in its only workspace" {
    var fixture: Fixture = undefined;
    try fixture.open(.{ .transfers_limit = 1 });
    defer fixture.deinit();
    const engine = fixture.engine;
    try std.testing.expectEqual(@as(usize, 1), engine.active_pool.entries.len);
    const handle = try fixture.add_paused_seed(0);
    _ = try engine.force_recheck(handle, 0);
    const paused = try wait_checked(engine, handle);
    try std.testing.expectEqual(@as(u32, 1), paused.pieces_verified);
    try std.testing.expect(paused.paused);
    _ = try engine.request_resume(handle);
    try wait_seeding(engine, handle);
    _ = try engine.force_recheck(handle, 0);
    const running = try wait_checked(engine, handle);
    try std.testing.expectEqual(@as(u32, 1), running.pieces_verified);
    try std.testing.expect(!running.paused);
}
