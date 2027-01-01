const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const engine_module = @import("engine.zig");
const Io = std.Io;
const Engine = engine_module.Engine;
const resume_data = @import("../storage/resume_data.zig");

const poll_ms = 2;
const polls_max = 10000;
const seed_polls_max = 60000;

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    parent: [engine_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,

    fn init(self: *Fixture, options: engine_module.InitOptions) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(options);
        errdefer self.engine.deinit();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn path(self: *const Fixture, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], name });
    }
};

fn file_name(index: usize, output: *[5]u8) []const u8 {
    std.debug.assert(index < 10000);
    output[0] = 'f';
    var remainder = index;
    var position: usize = 5;
    while (position > 1) {
        position -= 1;
        output[position] = @intCast('0' + remainder % 10);
        remainder /= 10;
    }
    return output;
}

fn file_byte(index: usize) u8 {
    return @intCast('a' + index % 26);
}

fn write_seed_files(fixture: *Fixture, count: usize) !void {
    const io = testing_io;
    try fixture.temporary.dir.createDir(io, "seed", .default_dir);
    var seed_dir = try fixture.temporary.dir.openDir(io, "seed", .{});
    defer seed_dir.close(io);
    for (0..count) |index| {
        var name: [5]u8 = undefined;
        const data = [1]u8{file_byte(index)};
        try seed_dir.writeFile(io, .{ .sub_path = file_name(index, &name), .data = &data });
    }
}

fn v1_source(allocator: std.mem.Allocator, count: usize) ![]u8 {
    var writer: Io.Writer.Allocating = .init(allocator);
    errdefer writer.deinit();
    const output = &writer.writer;
    try output.writeAll("d4:infod5:filesl");
    var hasher = std.crypto.hash.Sha1.init(.{});
    for (0..count) |index| {
        var name: [5]u8 = undefined;
        try output.print("d6:lengthi1e4:pathl5:{s}ee", .{file_name(index, &name)});
        hasher.update(&[1]u8{file_byte(index)});
    }
    var digest: [20]u8 = undefined;
    hasher.final(&digest);
    try output.writeAll("e4:name1:t12:piece lengthi16384e6:pieces20:");
    try output.writeAll(&digest);
    try output.writeAll("ee");
    return writer.toOwnedSlice();
}

fn v2_source(allocator: std.mem.Allocator, count: usize) ![]u8 {
    var writer: Io.Writer.Allocating = .init(allocator);
    errdefer writer.deinit();
    const output = &writer.writer;
    try output.writeAll("d4:infod9:file treed");
    for (0..count) |index| {
        var name: [5]u8 = undefined;
        var root: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(&[1]u8{file_byte(index)}, &root, .{});
        try output.print("5:{s}d0:d6:lengthi1e11:pieces root32:", .{file_name(index, &name)});
        try output.writeAll(&root);
        try output.writeAll("ee");
    }
    try output.writeAll("e12:meta versioni2e4:name1:t12:piece lengthi16384ee12:piece layersdee");
    return writer.toOwnedSlice();
}

fn hybrid_source(allocator: std.mem.Allocator, count: usize) ![]u8 {
    const pad_bytes = 16383;
    var writer: Io.Writer.Allocating = .init(allocator);
    errdefer writer.deinit();
    const output = &writer.writer;
    const v2 = try v2_source(allocator, count);
    defer allocator.free(v2);
    const tree_end = std.mem.indexOf(u8, v2, "12:meta version") orelse return error.TestBadSource;
    try output.writeAll(v2[0..tree_end]);
    try output.writeAll("5:filesl");
    for (0..count) |index| {
        var name: [5]u8 = undefined;
        try output.print("d6:lengthi1e4:pathl5:{s}ee", .{file_name(index, &name)});
        if (index + 1 == count) continue;
        try output.print("d4:attr1:p6:lengthi{d}e4:pathl4:.pad5:{d}ee", .{ pad_bytes, pad_bytes });
    }
    try output.print("e12:meta versioni2e4:name1:t12:piece lengthi16384e6:pieces{d}:", .{
        count * 20,
    });
    const padding: [pad_bytes]u8 = @splat(0);
    for (0..count) |index| {
        var digest = std.crypto.hash.Sha1.init(.{});
        digest.update(&[1]u8{file_byte(index)});
        if (index + 1 != count) digest.update(&padding);
        var hash: [20]u8 = undefined;
        digest.final(&hash);
        try output.writeAll(&hash);
    }
    try output.writeAll("e12:piece layersdee");
    return writer.toOwnedSlice();
}

fn wait_seed_ready(engine: *Engine, handle: u32) !engine_module.Snapshot {
    for (0..seed_polls_max) |_| {
        const snapshot = try engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.network.listening and snapshot.progress.phase == .seeding) return snapshot;
        try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

fn wait_complete(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        engine.completion(handle) catch |err| {
            if (err != error.TransferNotFinished) return err;
            try engine.runtime.io().sleep(.fromMilliseconds(poll_ms), .awake);
            continue;
        };
        return;
    }
    return error.Timeout;
}

fn expect_files(fixture: *Fixture, root: []const u8, count: usize) !void {
    const io = testing_io;
    var dir = try fixture.temporary.dir.openDir(io, root, .{});
    defer dir.close(io);
    for ([_]usize{ 0, 1, count / 2, count - 1 }) |index| {
        var name: [5]u8 = undefined;
        var buffer: [4]u8 = undefined;
        const data = try dir.readFile(io, file_name(index, &name), &buffer);
        try std.testing.expectEqualSlices(u8, &[1]u8{file_byte(index)}, data);
    }
}

fn hex_hash(hash: [20]u8) [40]u8 {
    return std.fmt.bytesToHex(hash, .lower);
}

test "engine storage: v1 torrent with 2000 files seeds and downloads through pooled storage" {
    const allocator = std.testing.allocator;
    const count = 2000;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2 });
    defer fixture.deinit();
    try write_seed_files(&fixture, count);
    const source = try v1_source(allocator, count);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, seed_handle);
    const torrent = try fixture.engine.metadata(seed_handle);
    try std.testing.expectEqual(@as(usize, count), torrent.files.len);
    var uri: [192]u8 = undefined;
    const magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
        hex_hash(torrent.info_hash),
        ready.network.bound_address.?.getPort(),
    });
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 20000,
    });
    try wait_complete(fixture.engine, handle);
    try expect_files(&fixture, "out", count);
    const report = try fixture.engine.storage_memory_report();
    try std.testing.expect(report.slot_bytes > 0);
    try fixture.engine.remove(handle);
    try fixture.engine.remove(seed_handle);
}

test "engine storage: v2 torrent with 300 files seeds and downloads through pooled storage" {
    const allocator = std.testing.allocator;
    const count = 300;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2 });
    defer fixture.deinit();
    try write_seed_files(&fixture, count);
    const source = try v2_source(allocator, count);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, seed_handle);
    try std.testing.expectEqual(
        @as(usize, count),
        (try fixture.engine.metadata_v2(seed_handle)).files.len,
    );
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = source,
        .address = ready.network.bound_address.?,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 20000,
    });
    try wait_complete(fixture.engine, handle);
    try expect_files(&fixture, "out", count);
    try fixture.engine.remove(handle);
    try fixture.engine.remove(seed_handle);
}

test "engine storage: v2 torrent with 6000 files seeds and downloads past 4096 files" {
    const allocator = std.testing.allocator;
    const count = 6000;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2, .files_capacity = 8192 });
    defer fixture.deinit();
    try write_seed_files(&fixture, count);
    const source = try v2_source(allocator, count);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, seed_handle);
    try std.testing.expectEqual(
        @as(usize, count),
        (try fixture.engine.metadata_v2(seed_handle)).files.len,
    );
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = source,
        .address = ready.network.bound_address.?,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 60000,
    });
    try wait_complete(fixture.engine, handle);
    try expect_files(&fixture, "out", count);
    const saved = try allocator.alloc(u8, fixture.engine.resume_bytes_capacity());
    defer allocator.free(saved);
    const bytes = try fixture.engine.save_resume_data(handle, saved);
    try std.testing.expect(bytes.len > engine_module.resume_bytes_max);
    const decoded = try allocator.create(resume_data.Workspace);
    defer allocator.destroy(decoded);
    decoded.* = .{};
    var decode_memory = try resume_data.Memory.init(allocator, 8192);
    defer decode_memory.deinit(allocator);
    const data = try resume_data.decode_with(bytes, decoded, decode_memory);
    try std.testing.expectEqual(@as(usize, count), data.file_priority.len);
    try std.testing.expectEqual(@as(usize, count), data.file_stamps.len);
    try fixture.engine.remove(handle);
    const restored = try fixture.engine.start_v2(.{
        .torrent = source,
        .address = ready.network.bound_address.?,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 60000,
        .resume_data = bytes,
    });
    try wait_complete(fixture.engine, restored);
    try fixture.engine.remove(restored);
    try fixture.engine.remove(seed_handle);
}

test "engine storage: v2 short selection words past 64 files extend in slot memory" {
    const allocator = std.testing.allocator;
    const count = 300;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2 });
    defer fixture.deinit();
    try write_seed_files(&fixture, count);
    const source = try v2_source(allocator, count);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, seed_handle);
    const selected = [_]usize{ 0, 70, 127 };
    var words: [2]u64 = @splat(0);
    for (selected) |index| words[index / 64] |= @as(u64, 1) << @intCast(index % 64);
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    var start: engine_module.StartV2 = .{
        .torrent = source,
        .address = ready.network.bound_address.?,
        .output_path = try fixture.path("short", &output_path),
        .timeout_ms = 20000,
        .selected_set = &words,
        .selected_files = 1,
    };
    try std.testing.expectError(error.InvalidFileIndex, fixture.engine.start_v2(start));
    start.selected_files = null;
    const handle = try fixture.engine.start_v2(start);
    try wait_complete(fixture.engine, handle);
    try expect_selected(&fixture, "short", &selected);
    const policy = try fixture.engine.file_policy(handle);
    try std.testing.expectEqual(@as(u32, count), policy.files_count);
    try std.testing.expectEqual(@as(u32, selected.len), policy.requested_count);
    try fixture.engine.remove(handle);
    var beyond: [6]u64 = @splat(0);
    beyond[5] = 1;
    start.selected_set = &beyond;
    try std.testing.expectError(error.InvalidFileIndex, fixture.engine.start_v2(start));
    try fixture.engine.remove(seed_handle);
}

fn expect_selected(fixture: *Fixture, root: []const u8, selected: []const usize) !void {
    const io = testing_io;
    var dir = try fixture.temporary.dir.openDir(io, root, .{});
    defer dir.close(io);
    for (selected) |index| {
        var name: [5]u8 = undefined;
        var buffer: [4]u8 = undefined;
        const data = try dir.readFile(io, file_name(index, &name), &buffer);
        try std.testing.expectEqualSlices(u8, &[1]u8{file_byte(index)}, data);
    }
    var name: [5]u8 = undefined;
    var buffer: [4]u8 = undefined;
    try std.testing.expectError(error.FileNotFound, dir.readFile(io, file_name(1, &name), &buffer));
}

test "engine storage: v2 add-time selection past 64 files creates a file policy" {
    const allocator = std.testing.allocator;
    const count = 6000;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2, .files_capacity = 8192 });
    defer fixture.deinit();
    try write_seed_files(&fixture, count);
    const source = try v2_source(allocator, count);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, seed_handle);
    const selected = [_]usize{ 0, 70, 4097, 5999 };
    var words: [(count + 63) / 64]u64 = @splat(0);
    for (selected) |index| words[index / 64] |= @as(u64, 1) << @intCast(index % 64);
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_v2(.{
        .torrent = source,
        .address = ready.network.bound_address.?,
        .output_path = try fixture.path("part", &output_path),
        .timeout_ms = 60000,
        .selected_set = &words,
    });
    try wait_complete(fixture.engine, handle);
    try expect_selected(&fixture, "part", &selected);
    const policy = try fixture.engine.file_policy(handle);
    try std.testing.expectEqual(@as(u32, count), policy.files_count);
    try std.testing.expectEqual(@as(u32, selected.len), policy.requested_count);
    try fixture.engine.remove(handle);
    const narrow = try fixture.engine.start_v2(.{
        .torrent = source,
        .address = ready.network.bound_address.?,
        .output_path = try fixture.path("mask", &output_path),
        .timeout_ms = 60000,
        .selected_files = 1,
    });
    try wait_complete(fixture.engine, narrow);
    try expect_selected(&fixture, "mask", &.{0});
    try fixture.engine.remove(narrow);
    try fixture.engine.remove(seed_handle);
}

test "engine storage: 6000 file hybrid torrent seeds selects and resumes past 4096 files" {
    const allocator = std.testing.allocator;
    const count = 6000;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2, .files_capacity = 16384 });
    defer fixture.deinit();
    try write_seed_files(&fixture, count);
    const source = try hybrid_source(allocator, count);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, seed_handle);
    const torrent = try fixture.engine.metadata_v2(seed_handle);
    try std.testing.expectEqual(@as(usize, count), torrent.files.len);
    try std.testing.expect(torrent.hybrid != null);
    const selected = [_]usize{ 0, 70, 4097, 5999 };
    var words: [(count + 63) / 64]u64 = @splat(0);
    for (selected) |index| words[index / 64] |= @as(u64, 1) << @intCast(index % 64);
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const start: engine_module.StartV2 = .{
        .torrent = source,
        .address = ready.network.bound_address.?,
        .output_path = try fixture.path("part", &output_path),
        .timeout_ms = 60000,
        .selected_set = &words,
    };
    const handle = try fixture.engine.start_v2(start);
    try wait_complete(fixture.engine, handle);
    try expect_selected(&fixture, "part", &selected);
    const saved = try allocator.alloc(u8, fixture.engine.resume_bytes_capacity());
    defer allocator.free(saved);
    const bytes = try fixture.engine.save_resume_data(handle, saved);
    const decoded = try allocator.create(resume_data.Workspace);
    defer allocator.destroy(decoded);
    decoded.* = .{};
    var decode_memory = try resume_data.Memory.init(allocator, 16384);
    defer decode_memory.deinit(allocator);
    const data = try resume_data.decode_with(bytes, decoded, decode_memory);
    try std.testing.expectEqual(@as(usize, count), data.file_priority.len);
    for (data.file_priority, 0..) |priority, index| {
        const wanted = std.mem.indexOfScalar(usize, &selected, index) != null;
        try std.testing.expectEqual(wanted, priority != 0);
    }
    try fixture.engine.remove(handle);
    var resumed = start;
    resumed.selected_set = null;
    resumed.resume_data = bytes;
    const restored = try fixture.engine.start_v2(resumed);
    try wait_complete(fixture.engine, restored);
    try std.testing.expectEqual(@as(u32, selected.len), (try fixture.engine.file_policy(restored))
        .requested_count);
    try fixture.engine.remove(restored);
    try fixture.engine.remove(seed_handle);
}

test "engine storage: 6000 file v2 download seeds automatically from the peer arena" {
    const allocator = std.testing.allocator;
    const count = 6000;
    var fixture: Fixture = undefined;
    try fixture.init(.{
        .transfers_limit = 3,
        .files_capacity = 8192,
        .seed_connections_max = 12,
    });
    defer fixture.deinit();
    try write_seed_files(&fixture, count);
    const source = try v2_source(allocator, count);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const origin = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, origin);
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const relay = try fixture.engine.start_v2(.{
        .torrent = source,
        .address = ready.network.bound_address.?,
        .output_path = try fixture.path("relay", &output_path),
        .timeout_ms = 60000,
        .seed_after_download = .{},
    });
    const seeding = try wait_seed_ready(fixture.engine, relay);
    try fixture.engine.remove(origin);
    var receiver_path: [engine_module.path_bytes_max]u8 = undefined;
    const receiver = try fixture.engine.start_v2(.{
        .torrent = source,
        .address = seeding.network.bound_address.?,
        .output_path = try fixture.path("receiver", &receiver_path),
        .timeout_ms = 60000,
    });
    try wait_complete(fixture.engine, receiver);
    try expect_files(&fixture, "receiver", count);
    try fixture.engine.remove(receiver);
    try fixture.engine.remove(relay);
}

test "engine storage: v2 and hybrid magnets honor wide add-time and so selections" {
    const allocator = std.testing.allocator;
    const count = 6000;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 3, .files_capacity = 16384 });
    defer fixture.deinit();
    try write_seed_files(&fixture, count);
    const source = try hybrid_source(allocator, count);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, seed_handle);
    const torrent = try fixture.engine.metadata_v2(seed_handle);
    const port = ready.network.bound_address.?.getPort();
    const selected = [_]usize{ 0, 70, 4097, 5999 };
    var uri: [512]u8 = undefined;
    const hybrid = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btmh:1220{s}&xt=urn:btih:{s}" ++
        "&x.pe=127.0.0.1:{d}&so=0,140,8194,11998", .{
        std.fmt.bytesToHex(&torrent.info_hash, .lower),
        std.fmt.bytesToHex(&torrent.hybrid.?.info_hash, .lower),
        port,
    });
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const by_magnet = try fixture.engine.start(.{
        .magnet = hybrid,
        .torrent = source,
        .output_path = try fixture.path("so", &output_path),
        .timeout_ms = 60000,
        .peer_timeout_ms = 30000,
        .source_timeout_ms = 30000,
    });
    try wait_complete(fixture.engine, by_magnet);
    try expect_selected(&fixture, "so", &selected);
    try std.testing.expectEqual(@as(u32, selected.len), (try fixture.engine.file_policy(by_magnet))
        .requested_count);
    try fixture.engine.remove(by_magnet);
    const priorities = try allocator.alloc(u8, count);
    defer allocator.free(priorities);
    @memset(priorities, 0);
    for (selected) |index| priorities[index] = 4;
    var v2_uri: [256]u8 = undefined;
    const v2_magnet = try std.fmt.bufPrint(&v2_uri, "magnet:?xt=urn:btmh:1220{s}" ++
        "&x.pe=127.0.0.1:{d}", .{ std.fmt.bytesToHex(&torrent.info_hash, .lower), port });
    const by_priority = try fixture.engine.start(.{
        .magnet = v2_magnet,
        .torrent = source,
        .output_path = try fixture.path("priority", &output_path),
        .timeout_ms = 60000,
        .peer_timeout_ms = 30000,
        .source_timeout_ms = 30000,
        .file_priorities = priorities,
    });
    try wait_complete(fixture.engine, by_priority);
    try expect_selected(&fixture, "priority", &selected);
    try fixture.engine.remove(by_priority);
    try fixture.engine.remove(seed_handle);
}

fn v1_small_source(output: []u8, url_list: []const u8) ![]const u8 {
    var writer: Io.Writer = .fixed(output);
    try writer.writeAll("d4:infod5:filesl");
    var hasher = std.crypto.hash.Sha1.init(.{});
    for (0..3) |index| {
        var name: [5]u8 = undefined;
        try writer.print("d6:lengthi1e4:pathl5:{s}ee", .{file_name(index, &name)});
        hasher.update(&[1]u8{file_byte(index)});
    }
    var digest: [20]u8 = undefined;
    hasher.final(&digest);
    try writer.writeAll("e4:name1:t12:piece lengthi16384e6:pieces20:");
    try writer.writeAll(&digest);
    try writer.writeAll("e");
    if (url_list.len != 0) try writer.print("8:url-list{d}:{s}", .{ url_list.len, url_list });
    try writer.writeAll("e");
    return writer.buffered();
}

fn read_file(fixture: *Fixture, path: []const u8, output: []u8) ![]u8 {
    return fixture.temporary.dir.readFile(testing_io, path, output);
}

test "engine storage: move_storage relocates a running seed and keeps serving" {
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    try write_seed_files(&fixture, 3);
    var source_bytes: [256]u8 = undefined;
    const source = try v1_small_source(&source_bytes, "");
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    var target_path: [engine_module.path_bytes_max]u8 = undefined;
    const target = try fixture.path("moved/seed", &target_path);
    const report = try fixture.engine.move_storage(handle, target, .always_replace_files);
    try std.testing.expectEqual(@as(u32, 3), report.moved_files);
    _ = try wait_seed_ready(fixture.engine, handle);
    var buffer: [4]u8 = undefined;
    try std.testing.expectEqualStrings("c", try read_file(&fixture, "moved/seed/f0002", &buffer));
    try std.testing.expectError(error.FileNotFound, read_file(&fixture, "seed/f0002", &buffer));
    var output: [4]u8 = undefined;
    const bytes = try fixture.engine.read(handle, .{
        .file_index = 1,
        .offset_bytes = 0,
        .length_bytes = 1,
    }, &output);
    try std.testing.expectEqualStrings("b", bytes);
    try std.testing.expectError(
        error.InvalidOutputPath,
        fixture.engine.move_storage(handle, "", .fail_if_exist),
    );
    try std.testing.expectEqual(@as(u64, 1), fixture.engine.alert_queue.total(.storage_moved));
    var alerts_output: [engine_module.alerts.pop_max]engine_module.alerts.Alert = undefined;
    const popped = (try fixture.engine.pop_alerts(&alerts_output)).alerts;
    const failed = for (popped) |alert| {
        if (alert.kind == .storage_moved_failed) break alert;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("InvalidOutputPath", failed.error_name);
    try std.testing.expectEqual(handle, failed.handle);
    try fixture.engine.remove(handle);
}

test "engine storage: move_storage relocates a seed with more files than the inline order" {
    const allocator = std.testing.allocator;
    const count = 100;
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    try write_seed_files(&fixture, count);
    const source = try v1_source(allocator, count);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    var target_path: [engine_module.path_bytes_max]u8 = undefined;
    const target = try fixture.path("moved/seed", &target_path);
    const report = try fixture.engine.move_storage(handle, target, .always_replace_files);
    try std.testing.expectEqual(@as(u32, count), report.moved_files);
    _ = try wait_seed_ready(fixture.engine, handle);
    try expect_files(&fixture, "moved/seed", count);
    var buffer: [4]u8 = undefined;
    try std.testing.expectError(error.FileNotFound, read_file(&fixture, "seed/f0099", &buffer));
    try std.testing.expectEqual(file_byte(count - 1), try read_byte(&fixture, handle, count - 1));
    try fixture.engine.remove(handle);
}

test "engine storage: rename_file renames on disk and round trips through resume data" {
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    try write_seed_files(&fixture, 3);
    var source_bytes: [256]u8 = undefined;
    const source = try v1_small_source(&source_bytes, "");
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const path = try fixture.path("seed", &seed_path);
    const handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = path,
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    try fixture.engine.rename_file(handle, 1, "renamed/one");
    _ = try wait_seed_ready(fixture.engine, handle);
    var buffer: [4]u8 = undefined;
    try std.testing.expectEqualStrings("b", try read_file(&fixture, "seed/renamed/one", &buffer));
    try std.testing.expectError(error.InvalidFileIndex, fixture.engine.rename_file(handle, 9, "x"));
    try std.testing.expectEqual(@as(u64, 1), fixture.engine.alert_queue.total(.file_renamed));
    try std.testing.expectEqual(@as(u64, 1), fixture.engine.alert_queue.total(.file_rename_failed));
    var resume_bytes: [engine_module.resume_bytes_max]u8 = undefined;
    const saved = try fixture.engine.save_resume_data(handle, &resume_bytes);
    try std.testing.expect(std.mem.indexOf(u8, saved, "12:mapped_filesl0:11:renamed/onee") != null);
    var copy: [engine_module.resume_bytes_max]u8 = undefined;
    @memcpy(copy[0..saved.len], saved);
    try fixture.engine.remove(handle);
    const restored = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = path,
        .announce_trackers = false,
        .resume_data = copy[0..saved.len],
    });
    _ = try wait_seed_ready(fixture.engine, restored);
    var output: [4]u8 = undefined;
    try std.testing.expectEqualStrings("b", try fixture.engine.read(restored, .{
        .file_index = 1,
        .offset_bytes = 0,
        .length_bytes = 1,
    }, &output));
    try fixture.engine.remove(restored);
}

fn single_source(output: []u8) ![]const u8 {
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("z", &digest, .{});
    return std.fmt.bufPrint(output, "d4:infod6:lengthi1e4:name1:s12:piece lengthi16384e" ++
        "6:pieces20:{s}ee", .{&digest});
}

test "engine storage: single file rename moves the file and survives resume" {
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    const io = testing_io;
    try fixture.temporary.dir.writeFile(io, .{ .sub_path = "s", .data = "z" });
    var source_bytes: [128]u8 = undefined;
    const source = try single_source(&source_bytes);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const path = try fixture.path("s", &seed_path);
    const handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = path,
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    try std.testing.expectError(error.InvalidFileIndex, fixture.engine.rename_file(handle, 1, "x"));
    try fixture.engine.rename_file(handle, 0, "named/s.bin");
    _ = try wait_seed_ready(fixture.engine, handle);
    var buffer: [4]u8 = undefined;
    try std.testing.expectEqualStrings("z", try read_file(&fixture, "named/s.bin", &buffer));
    try std.testing.expectError(error.FileNotFound, read_file(&fixture, "s", &buffer));
    var resume_bytes: [engine_module.resume_bytes_max]u8 = undefined;
    const saved = try fixture.engine.save_resume_data(handle, &resume_bytes);
    try std.testing.expect(std.mem.indexOf(u8, saved, "12:mapped_filesl11:named/s.bine") != null);
    try std.testing.expect(std.mem.indexOf(u8, saved, "9:save_path") != null);
    var copy: [engine_module.resume_bytes_max]u8 = undefined;
    @memcpy(copy[0..saved.len], saved);
    try fixture.engine.remove(handle);
    const restored = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = path,
        .announce_trackers = false,
        .resume_data = copy[0..saved.len],
    });
    _ = try wait_seed_ready(fixture.engine, restored);
    var output: [4]u8 = undefined;
    try std.testing.expectEqualStrings("z", try fixture.engine.read(restored, .{
        .file_index = 0,
        .offset_bytes = 0,
        .length_bytes = 1,
    }, &output));
    try fixture.engine.remove(restored);
}

test "engine storage: reset_save_path flags change the path without moving files" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    try write_seed_files(&fixture, 3);
    var source_bytes: [256]u8 = undefined;
    const source = try v1_small_source(&source_bytes, "");
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    const io = testing_io;
    try fixture.temporary.dir.rename("seed", fixture.temporary.dir, "copy", io);
    var target_path: [engine_module.path_bytes_max]u8 = undefined;
    const target = try fixture.path("copy", &target_path);
    const flags = [_]engine_module.MoveFlags{ .reset_save_path_unchecked, .reset_save_path };
    for (flags, 0..) |flag, index| {
        const destination = if (index == 0) target else try fixture.path("seed", &seed_path);
        if (index == 1) try fixture.temporary.dir.rename("copy", fixture.temporary.dir, "seed", io);
        const report = try fixture.engine.move_storage(handle, destination, flag);
        try std.testing.expectEqual(@as(u32, 0), report.moved_files);
        _ = try wait_seed_ready(fixture.engine, handle);
        var output: [4]u8 = undefined;
        try std.testing.expectEqualStrings("c", try fixture.engine.read(handle, .{
            .file_index = 2,
            .offset_bytes = 0,
            .length_bytes = 1,
        }, &output));
    }
    try fixture.engine.remove(handle);
}

test "engine storage: url seeds come from metainfo and change at runtime" {
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    var source_bytes: [320]u8 = undefined;
    const source = try v1_small_source(&source_bytes, "http://127.0.0.1:9/t/");
    var nodes: [64]@import("../bencode.zig").Node = undefined;
    var files: [3]@import("../torrent/metainfo.zig").File = undefined;
    var paths: [3]@import("../bencode.zig").Span = undefined;
    const torrent = try @import("../torrent/metainfo.zig").parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var server = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(testing_io, .{});
    defer server.deinit(testing_io);
    var uri: [192]u8 = undefined;
    const magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
        hex_hash(torrent.info_hash),
        server.socket.address.getPort(),
    });
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .torrent = source,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = std.math.maxInt(u32),
    });
    const automatic = try fixture.engine.web_seeds(handle);
    try std.testing.expectEqual(@as(u32, 1), automatic.count);
    try std.testing.expectEqualStrings("http://127.0.0.1:9/t/", automatic.entries[0].url_bytes());
    try std.testing.expect(automatic.entries[0].address != null);
    try std.testing.expect(try fixture.engine.add_web_seed(handle, .{
        .url = "http://127.0.0.1:10/s",
        .kind = .http_seed,
    }));
    try std.testing.expect(!try fixture.engine.add_web_seed(handle, .{
        .url = "http://127.0.0.1:10/s",
        .kind = .http_seed,
    }));
    try std.testing.expectEqual(@as(u32, 2), (try fixture.engine.web_seeds(handle)).count);
    var resume_bytes: [engine_module.resume_bytes_max]u8 = undefined;
    const saved = try fixture.engine.save_resume_data(handle, &resume_bytes);
    try std.testing.expect(std.mem.indexOf(u8, saved, "9:httpseedsl21:http://127.0.0.1:10/se") !=
        null);
    try fixture.engine.remove_web_seed(handle, "http://127.0.0.1:9/t/", .url_list);
    try std.testing.expectEqual(@as(u32, 1), (try fixture.engine.web_seeds(handle)).count);
    try std.testing.expectError(
        error.WebseedNotFound,
        fixture.engine.remove_web_seed(handle, "http://127.0.0.1:9/t/", .url_list),
    );
    try fixture.engine.remove(handle);
}

test "engine storage: startup capacities size slots storage memory and settings" {
    var fixture: Fixture = undefined;
    try fixture.init(.{
        .transfers_limit = 3,
        .transfers_capacity = 6,
        .files_capacity = 512,
        .file_pool_size = 8,
        .v2_peers_max = 4,
    });
    defer fixture.deinit();
    const report = try fixture.engine.storage_memory_report();
    try std.testing.expectEqual(@as(u32, 6), report.slots);
    const per_storage = @import("../storage/files.zig").Memory.bytes_required(.{
        .files_capacity = 512,
        .file_pool_size = 8,
    });
    try std.testing.expectEqual(per_storage, report.slot_storage_bytes);
    try std.testing.expectEqual(
        6 * (report.slot_bytes + per_storage + report.slot_startup_bytes) + per_storage +
            report.resume_bytes,
        report.total_bytes,
    );
    var settings = fixture.engine.session_settings();
    try std.testing.expectEqual(@as(u32, 512), settings.storage.files_capacity);
    try std.testing.expectEqual(@as(u32, 8), settings.storage.file_pool_size);
    settings.storage.file_pool_size = 9;
    try std.testing.expectError(
        error.InvalidStorageSettings,
        fixture.engine.apply_settings(settings),
    );
    settings.storage.file_pool_size = 4;
    settings.storage.storage_mode = .allocate;
    settings.storage.use_part_file = true;
    try fixture.engine.apply_settings(settings);
    var state: [engine_module.network_settings.state_bytes_max]u8 = undefined;
    const encoded = try fixture.engine.save_state(&state);
    try std.testing.expect(std.mem.indexOf(u8, encoded, "14:file_pool_sizei4e") != null);
    try std.testing.expect(std.mem.indexOf(u8, encoded, "12:storage_modei0e") != null);
    const engine = try std.testing.allocator.create(Engine);
    defer std.testing.allocator.destroy(engine);
    engine.prepare();
    for ([_]engine_module.InitOptions{
        .{ .transfers_capacity = engine_module.transfers_capacity_max + 1 },
        .{ .files_capacity = 0 },
        .{ .file_pool_size = 0 },
        .{ .v2_peers_max = 0 },
    }) |options| {
        try std.testing.expect(std.meta.isError(engine.init_with_options(options)));
        try std.testing.expect(!engine.initialized);
    }
}

test "engine storage: allocate storage mode preallocates a v1 download that completes" {
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    var settings = fixture.engine.session_settings();
    settings.storage.storage_mode = .allocate;
    try fixture.engine.apply_settings(settings);
    try write_seed_files(&fixture, 3);
    var source_bytes: [256]u8 = undefined;
    const source = try v1_small_source(&source_bytes, "");
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed_handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const ready = try wait_seed_ready(fixture.engine, seed_handle);
    const torrent = try fixture.engine.metadata(seed_handle);
    var uri: [192]u8 = undefined;
    const magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
        hex_hash(torrent.info_hash),
        ready.network.bound_address.?.getPort(),
    });
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try fixture.engine.start(.{
        .magnet = magnet,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 20000,
    });
    try wait_complete(fixture.engine, handle);
    try expect_files(&fixture, "out", 3);
    try fixture.engine.remove(handle);
    try fixture.engine.remove(seed_handle);
}

const V2Format = enum { v2, hybrid };

fn start_v2_seed(fixture: *Fixture, source: []const u8, path: []const u8) !u32 {
    const handle = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = path,
        .announce_trackers = false,
    });
    _ = try wait_seed_ready(fixture.engine, handle);
    return handle;
}

fn read_byte(fixture: *Fixture, handle: u32, file_index: u32) !u8 {
    var output: [1]u8 = undefined;
    const bytes = try fixture.engine.read(handle, .{
        .file_index = file_index,
        .offset_bytes = 0,
        .length_bytes = 1,
    }, &output);
    return bytes[0];
}

fn v2_move_storage(format: V2Format) !void {
    const allocator = std.testing.allocator;
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    try write_seed_files(&fixture, 3);
    const source = switch (format) {
        .v2 => try v2_source(allocator, 3),
        .hybrid => try hybrid_source(allocator, 3),
    };
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const handle = try start_v2_seed(&fixture, source, try fixture.path("seed", &seed_path));
    var target_path: [engine_module.path_bytes_max]u8 = undefined;
    const target = try fixture.path("moved/seed", &target_path);
    const report = try fixture.engine.move_storage(handle, target, .always_replace_files);
    try std.testing.expectEqual(@as(u32, 3), report.moved_files);
    _ = try wait_seed_ready(fixture.engine, handle);
    var buffer: [4]u8 = undefined;
    try std.testing.expectEqualStrings("c", try read_file(&fixture, "moved/seed/f0002", &buffer));
    try std.testing.expectError(error.FileNotFound, read_file(&fixture, "seed/f0002", &buffer));
    try std.testing.expectEqual(@as(u8, 'b'), try read_byte(&fixture, handle, 1));
    try std.testing.expectEqual(@as(u64, 1), fixture.engine.alert_queue.total(.storage_moved));
    var resume_bytes: [engine_module.resume_bytes_max]u8 = undefined;
    const saved = try fixture.engine.save_resume_data(handle, &resume_bytes);
    try std.testing.expect(std.mem.indexOf(u8, saved, "moved") != null);
    try fixture.engine.remove(handle);
}

fn v2_rename_file(format: V2Format) !void {
    const allocator = std.testing.allocator;
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    try write_seed_files(&fixture, 3);
    const source = switch (format) {
        .v2 => try v2_source(allocator, 3),
        .hybrid => try hybrid_source(allocator, 3),
    };
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const path = try fixture.path("seed", &seed_path);
    const handle = try start_v2_seed(&fixture, source, path);
    try fixture.engine.rename_file(handle, 1, "renamed/one");
    _ = try wait_seed_ready(fixture.engine, handle);
    var buffer: [4]u8 = undefined;
    try std.testing.expectEqualStrings("b", try read_file(&fixture, "seed/renamed/one", &buffer));
    try std.testing.expectError(error.FileNotFound, read_file(&fixture, "seed/f0001", &buffer));
    try std.testing.expectError(error.InvalidFileIndex, fixture.engine.rename_file(handle, 9, "x"));
    try std.testing.expectEqual(@as(u64, 1), fixture.engine.alert_queue.total(.file_renamed));
    var resume_bytes: [engine_module.resume_bytes_max]u8 = undefined;
    const saved = try fixture.engine.save_resume_data(handle, &resume_bytes);
    try std.testing.expect(std.mem.indexOf(u8, saved, "11:renamed/one") != null);
    var copy: [engine_module.resume_bytes_max]u8 = undefined;
    @memcpy(copy[0..saved.len], saved);
    try fixture.engine.remove(handle);
    const restored = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = path,
        .announce_trackers = false,
        .resume_data = copy[0..saved.len],
    });
    _ = try wait_seed_ready(fixture.engine, restored);
    try std.testing.expectEqual(@as(u8, 'b'), try read_byte(&fixture, restored, 1));
    try fixture.engine.remove(restored);
}

test "engine storage: v2 and hybrid move_storage relocates a running seed and keeps serving" {
    try v2_move_storage(.v2);
    try v2_move_storage(.hybrid);
}

test "engine storage: v2 and hybrid rename_file renames on disk and round trips resume data" {
    try v2_rename_file(.v2);
    try v2_rename_file(.hybrid);
}

const DownloadFormat = enum { v1, v2 };

fn start_download(
    fixture: *Fixture,
    format: DownloadFormat,
    source: []const u8,
    address: Io.net.IpAddress,
    saved: []const u8,
) !u32 {
    var path: [engine_module.path_bytes_max]u8 = undefined;
    const output = try fixture.path("disk/out", &path);
    const after: engine_module.SeedAfterDownload = .{ .address = .{ .ip4 = .loopback(0) } };
    if (format == .v2) return fixture.engine.start_v2(.{
        .torrent = source,
        .address = address,
        .output_path = output,
        .resume_data = saved,
        .seed_after_download = after,
    });
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source["d4:info".len .. source.len - 1], &hash, .{});
    var uri: [128]u8 = undefined;
    return fixture.engine.start(.{
        .magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
            hex_hash(hash), address.getPort(),
        }),
        .torrent = source,
        .output_path = output,
        .resume_data = saved,
        .seed_after_download = after,
    });
}

fn download_rename_file(format: DownloadFormat) !void {
    const allocator = std.testing.allocator;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2 });
    defer fixture.deinit();
    try write_seed_files(&fixture, 3);
    const source = if (format == .v2) try v2_source(allocator, 3) else try v1_source(allocator, 3);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const address = (try wait_seed_ready(fixture.engine, seed)).network.bound_address.?;
    try fixture.temporary.dir.createDir(testing_io, "disk", .default_dir);
    const first = try start_download(&fixture, format, source, address, &.{});
    try wait_complete(fixture.engine, first);
    try fixture.engine.rename_file(first, 1, "renamed/one");
    var resume_bytes: [engine_module.resume_bytes_max]u8 = undefined;
    const saved = try fixture.engine.save_resume_data(first, &resume_bytes);
    try fixture.engine.remove(first);
    const second = try start_download(&fixture, format, source, address, saved);
    try wait_complete(fixture.engine, second);
    try fixture.engine.remove(second);
    var buffer: [4]u8 = undefined;
    const renamed = try read_file(&fixture, "disk/out/renamed/one", &buffer);
    try std.testing.expectEqualStrings("b", renamed);
    try std.testing.expectError(error.FileNotFound, read_file(&fixture, "disk/out/f0001", &buffer));
}

test "engine storage: a download keeps the name of a renamed file after a restart" {
    try download_rename_file(.v1);
    try download_rename_file(.v2);
}

fn resume_missing_disk(format: DownloadFormat) !void {
    const allocator = std.testing.allocator;
    var fixture: Fixture = undefined;
    try fixture.init(.{ .transfers_limit = 2 });
    defer fixture.deinit();
    try write_seed_files(&fixture, 3);
    const source = if (format == .v2) try v2_source(allocator, 3) else try v1_source(allocator, 3);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed = try fixture.engine.start_seed(.{
        .torrent = source,
        .source_path = try fixture.path("seed", &seed_path),
        .announce_trackers = false,
    });
    const address = (try wait_seed_ready(fixture.engine, seed)).network.bound_address.?;
    const handle = try start_download(&fixture, format, source, address, &.{});
    for (0..2) |_| {
        try std.testing.expectError(error.FileNotFound, wait_complete(fixture.engine, handle));
        const failed = try fixture.engine.snapshot(handle);
        try std.testing.expectEqual(engine_module.State.failed, failed.state);
        try std.testing.expectEqualStrings("FileNotFound", failed.error_name);
        _ = try fixture.engine.request_resume(handle);
    }
    try std.testing.expectError(error.FileNotFound, wait_complete(fixture.engine, handle));
    try fixture.temporary.dir.createDir(testing_io, "disk", .default_dir);
    _ = try fixture.engine.request_resume(handle);
    try wait_complete(fixture.engine, handle);
    try expect_files(&fixture, "disk/out", 3);
}

test "engine storage: resume starts a download again once its missing disk is back" {
    try resume_missing_disk(.v1);
    try resume_missing_disk(.v2);
}

fn wait_wanted(engine: *Engine, handle: u32, wanted_bytes: u64) !void {
    for (0..polls_max) |_| {
        const status = try engine.torrent_status(handle);
        if (status.finished and status.total_wanted_bytes == wanted_bytes and
            status.total_wanted_done_bytes == wanted_bytes)
            return std.testing.expectEqual(@as(u32, 1_000_000), status.progress_ppm);
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine storage: the wanted size of a hybrid download follows its selection" {
    const allocator = std.testing.allocator;
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    try write_seed_files(&fixture, 3);
    const source = try hybrid_source(allocator, 3);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed = try start_v2_seed(&fixture, source, try fixture.path("seed", &seed_path));
    const seeding = try fixture.engine.snapshot(seed);
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    var start: engine_module.StartV2 = .{
        .torrent = source,
        .address = seeding.network.bound_address.?,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 30000,
        .dynamic_selection = true,
        .keep_discovering = true,
        .file_priorities = &.{ 4, 4, 0 },
    };
    const handle = try fixture.engine.start_v2(start);
    try wait_wanted(fixture.engine, handle, 2);
    _ = try fixture.engine.set_file_priorities(handle, &.{ 4, 4, 4 }, false);
    try wait_wanted(fixture.engine, handle, 3);
    _ = try fixture.engine.set_file_priorities(handle, &.{ 0, 4, 0 }, false);
    try wait_wanted(fixture.engine, handle, 1);
    const output = try allocator.alloc(u8, engine_module.resume_bytes_max);
    defer allocator.free(output);
    start.resume_data = try fixture.engine.save_resume_data(handle, output);
    start.file_priorities = &.{};
    try fixture.engine.remove(handle);
    const restored = try fixture.engine.start_v2(start);
    try wait_wanted(fixture.engine, restored, 1);
    try fixture.engine.remove(restored);
    try fixture.engine.remove(seed);
}

test "engine storage: a hybrid start keeps its own selection and every finished piece" {
    const allocator = std.testing.allocator;
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    try write_seed_files(&fixture, 3);
    const source = try hybrid_source(allocator, 3);
    defer allocator.free(source);
    var seed_path: [engine_module.path_bytes_max]u8 = undefined;
    const seed = try start_v2_seed(&fixture, source, try fixture.path("seed", &seed_path));
    const seeding = try fixture.engine.snapshot(seed);
    var output_path: [engine_module.path_bytes_max]u8 = undefined;
    var start: engine_module.StartV2 = .{
        .torrent = source,
        .address = seeding.network.bound_address.?,
        .output_path = try fixture.path("out", &output_path),
        .timeout_ms = 30000,
        .dynamic_selection = true,
        .keep_discovering = true,
        .file_priorities = &.{ 4, 4, 4 },
    };
    const output = try allocator.alloc(u8, engine_module.resume_bytes_max);
    defer allocator.free(output);
    var handle = try fixture.engine.start_v2(start);
    try wait_wanted(fixture.engine, handle, 3);
    _ = try fixture.engine.pause(seed);
    const selections = [_][]const u8{ &.{ 0, 4, 4 }, &.{ 4, 0, 0 }, &.{ 4, 4, 4 } };
    for (selections, [_]u64{ 2, 1, 3 }) |after, wanted| {
        start.resume_data = try fixture.engine.save_resume_data(handle, output);
        start.file_priorities = after;
        try fixture.engine.remove(handle);
        handle = try fixture.engine.start_v2(start);
        try wait_wanted(fixture.engine, handle, wanted);
        const policy = try fixture.engine.file_policy(handle);
        try std.testing.expectEqualSlices(u8, after, policy.applied_priorities[0..3]);
    }
    try fixture.engine.remove(handle);
    try fixture.engine.remove(seed);
}
