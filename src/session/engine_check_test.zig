const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");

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
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{
            .transfers_limit = slots_count,
            .active_transfers_max = active_count,
        });
        errdefer self.engine.deinit();
        for (&self.holders, 0..) |*holder, index| {
            holder.* = try self.add_seed(.{ .index = 100 + index, .format = .v1 });
            try wait_seeding(self.engine, holder.*);
        }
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
        resume_data: []const u8 = &.{},
    };

    fn write_content(self: *Fixture, case: Case, output: []u8) ![]const u8 {
        const io = testing_io;
        var name: [32]u8 = undefined;
        const root = try std.fmt.bufPrint(&name, "c{d:0>3}", .{case.index});
        const data = if (case.intact) content else damaged;
        if (case.format == .v1) {
            try self.temporary.dir.writeFile(io, .{ .sub_path = root, .data = data });
        } else {
            self.temporary.dir.createDir(io, root, .default_dir) catch |err|
                if (err != error.PathAlreadyExists) return err;
            var file: [40]u8 = undefined;
            const path = try std.fmt.bufPrint(&file, "{s}/a", .{root});
            try self.temporary.dir.writeFile(io, .{ .sub_path = path, .data = data });
        }
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], root });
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
            .resume_existing = true,
            .defer_storage = true,
            .dynamic_selection = true,
            .keep_discovering = true,
            .timeout_ms = std.math.maxInt(u32),
            .resume_data = case.resume_data,
        });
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
        handle.* = try fixture.add_seed(.{ .index = index, .format = formats[index % formats.len] });
        _ = try engine.request_pause(handle.*);
        var path: [engine_module.path_bytes_max]u8 = undefined;
        _ = try fixture.write_content(.{
            .index = index,
            .format = formats[index % formats.len],
            .intact = index % 4 != 3,
        }, &path);
    }
    for (handles) |handle| _ = try engine.force_recheck(handle, 0);
    for (handles, 0..) |handle, index| {
        const status = try wait_checked(engine, handle);
        const intact = index % 4 != 3;
        try std.testing.expectEqual(@as(u32, @intFromBool(intact)), status.pieces_verified);
        try std.testing.expectEqual(intact, status.finished);
        try std.testing.expect(status.paused);
    }
    try fixture.holders_running();
}
