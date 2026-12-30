const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const pieces_test = @import("engine_pieces_test.zig");
const Engine = engine_module.Engine;

const piece_bytes = 16384;
const file_pieces = 16;
const files_count = 3;
const pieces_count = file_pieces * files_count;
const file_bytes = piece_bytes * file_pieces;
const slow_pieces_per_second = 2;
const last_file_first_piece = pieces_count - file_pieces;

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    parent: [engine_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,
    source: [2048]u8 = undefined,
    source_len: usize = 0,
    uri: [192]u8 = undefined,
    uri_len: usize = 0,

    fn init(self: *Fixture) !void {
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{ .transfers_limit = 2 });
        errdefer self.engine.deinit();
        try pieces_test.enable_all_alerts(self.engine);
        try self.write_source();
        try self.start_seed();
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn path(self: *const Fixture, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], name });
    }

    fn write_source(self: *Fixture) !void {
        const data = try std.testing.allocator.alloc(u8, files_count * file_bytes);
        defer std.testing.allocator.free(data);
        for (data, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% index / piece_bytes);
        try self.temporary.dir.createDirPath(testing_io, "seed");
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod5:filesl");
        for ([files_count][]const u8{ "a", "b", "c" }, 0..) |name, index| {
            var sub_path: [6]u8 = undefined;
            try self.temporary.dir.writeFile(testing_io, .{
                .sub_path = try std.fmt.bufPrint(&sub_path, "seed/{s}", .{name}),
                .data = data[index * file_bytes ..][0..file_bytes],
            });
            try writer.print("d6:lengthi{d}e4:pathl1:{s}ee", .{ file_bytes, name });
        }
        try writer.print("e4:name1:t12:piece lengthi{d}e6:pieces{d}:", .{
            piece_bytes,
            pieces_count * 20,
        });
        for (0..pieces_count) |index| {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(data[index * piece_bytes ..][0..piece_bytes], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        self.source_len = writer.end;
    }

    fn start_seed(self: *Fixture) !void {
        var seed_path: [engine_module.path_bytes_max]u8 = undefined;
        const seed = try self.engine.start_seed(.{
            .torrent = self.source[0..self.source_len],
            .source_path = try self.path("seed", &seed_path),
            .announce_trackers = false,
        });
        const ready = try pieces_test.wait_seed_ready(self.engine, seed);
        const torrent = try self.engine.metadata(seed);
        const format = "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}";
        self.uri_len = (try std.fmt.bufPrint(&self.uri, format, .{
            std.fmt.bytesToHex(torrent.info_hash, .lower),
            ready.network.bound_address.?.getPort(),
        })).len;
    }

    fn start(self: *Fixture, priorities: *const [files_count]u8) !u32 {
        var output_path: [engine_module.path_bytes_max]u8 = undefined;
        const handle = try self.engine.start(.{
            .magnet = self.uri[0..self.uri_len],
            .torrent = self.source[0..self.source_len],
            .output_path = try self.path("output", &output_path),
            .timeout_ms = 60000,
            .defer_storage = true,
            .keep_discovering = true,
            .dynamic_selection = true,
            .sequential_download = true,
            .file_priorities = priorities,
            .swarm = .{ .max_out_request_queue = 2 },
        });
        try pieces_test.wait_metadata(self.engine, handle);
        return handle;
    }
};

test "engine priorities: a sequential v1 download starts with the file of highest priority" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const handle = try fixture.start(&.{ 4, 4, 7 });
    _ = try engine.admit_storage(handle);
    var log: pieces_test.PieceLog = .{};
    try log.wait_finished(engine, handle, pieces_count);
    for (log.finished[0..pieces_count], 0..) |piece, position| {
        const expected = (position + last_file_first_piece) % pieces_count;
        try std.testing.expectEqual(@as(u32, @intCast(expected)), piece);
    }
    try engine.remove(handle);
}

test "engine priorities: a sequential v1 download follows a file raised and lowered again" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const handle = try fixture.start(&.{ 4, 0, 0 });
    _ = try engine.admit_storage(handle);
    var log: pieces_test.PieceLog = .{};
    try log.wait_finished(engine, handle, file_pieces);
    const slow_bytes_s = slow_pieces_per_second * piece_bytes;
    _ = try engine.set_rate_limits(handle, .{ .download_limit_bytes_s = slow_bytes_s });
    _ = try engine.set_file_priorities(handle, &.{ 4, 4, 7 }, false);
    try log.wait_finished(engine, handle, file_pieces + 1);
    _ = try engine.pause(handle);
    _ = try engine.resume_transfer(handle);
    try log.wait_finished(engine, handle, file_pieces + 4);
    for (log.finished[file_pieces..log.finished_len]) |piece|
        try std.testing.expect(piece >= last_file_first_piece);
    _ = try engine.set_file_priorities(handle, &.{ 4, 4, 4 }, false);
    try log.wait_finished(engine, handle, file_pieces + 8);
    _ = try engine.set_rate_limits(handle, .{ .download_limit_bytes_s = -1 });
    try log.wait_finished(engine, handle, pieces_count);
    try std.testing.expectEqual(@as(u32, pieces_count - 1), log.finished[pieces_count - 1]);
    const last_of_middle = std.mem.indexOfScalar(u32, &log.finished, last_file_first_piece - 1);
    try std.testing.expect(last_of_middle.? < pieces_count - 1);
    try engine.remove(handle);
}

test "engine priorities: a sequential v1 download fetches the ends of each file first" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const handle = try fixture.start(&.{ 4, 4, 4 });
    _ = try engine.set_file_priorities(handle, &.{ 4, 4, 4 }, true);
    _ = try engine.admit_storage(handle);
    var log: pieces_test.PieceLog = .{};
    try log.wait_finished(engine, handle, pieces_count);
    const expected = [_]u32{ 0, 15, 16, 31, 32, 47, 1, 2 };
    try std.testing.expectEqualSlices(u32, &expected, log.finished[0..expected.len]);
    try engine.remove(handle);
}
