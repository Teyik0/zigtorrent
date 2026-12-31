const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const pieces_test = @import("engine_pieces_test.zig");
const Engine = engine_module.Engine;

const piece_bytes_len = 16384;
const long_bytes_len = 20000;
const short_bytes_len = 5000;
const padding_bytes_len = 2 * piece_bytes_len - long_bytes_len;
const pieces_count = 5;
const poll_ms = 2;
const polls_max = 10000;
const padding_path = std.fmt.comptimePrint(".pad/{d}", .{padding_bytes_len});
const old_padding: [padding_bytes_len]u8 = @splat('o');

const File = struct { name: ?[]const u8, length_bytes: usize };
const layout = [_]File{
    .{ .name = "a", .length_bytes = long_bytes_len },
    .{ .name = null, .length_bytes = padding_bytes_len },
    .{ .name = "b", .length_bytes = long_bytes_len },
    .{ .name = null, .length_bytes = padding_bytes_len },
    .{ .name = "c", .length_bytes = short_bytes_len },
    .{ .name = "d", .length_bytes = short_bytes_len },
};
const total_bytes_len = 4 * piece_bytes_len + 2 * short_bytes_len;
const every_file: [layout.len]u8 = @splat(4);

const StartOptions = struct {
    output: []const u8 = "output",
    priorities: []const u8 = &every_file,
    peer: bool = true,
    resume_data: []const u8 = &.{},
};

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    parent: [engine_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,
    content: [total_bytes_len]u8 = undefined,
    torrent: [1024]u8 = undefined,
    torrent_len: usize = 0,
    seed: u32 = 0,
    peer_port: u16 = 0,

    fn init(self: *Fixture) !void {
        self.* = .{ .temporary = std.testing.tmpDir(.{}), .engine = undefined };
        errdefer self.temporary.cleanup();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
        self.fill();
        try self.encode();
        try self.write_tree("seed");
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{ .transfers_limit = 2 });
        errdefer self.engine.deinit();
        var path: [engine_module.path_bytes_max]u8 = undefined;
        self.seed = try self.engine.start_seed(.{
            .torrent = self.torrent[0..self.torrent_len],
            .source_path = try self.absolute("seed", &path),
            .announce_trackers = false,
        });
        const ready = try pieces_test.wait_seed_ready(self.engine, self.seed);
        self.peer_port = ready.network.bound_address.?.getPort();
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn fill(self: *Fixture) void {
        var offset: usize = 0;
        for (layout, 0..) |file, file_index| {
            const bytes = self.content[offset..][0..file.length_bytes];
            offset += file.length_bytes;
            for (bytes, 0..) |*byte, index| {
                const value: u8 = @truncate(index *% 31 +% index / 251 +% file_index * 7);
                byte.* = if (file.name == null) 0 else value;
            }
        }
        std.debug.assert(offset == total_bytes_len);
    }

    fn encode(self: *Fixture) !void {
        var writer: Io.Writer = .fixed(&self.torrent);
        try writer.writeAll("d4:infod5:filesl");
        for (layout) |file| {
            if (file.name) |name| {
                try writer.print("d6:lengthi{d}e4:pathl{d}:{s}ee", .{
                    file.length_bytes, name.len, name,
                });
                continue;
            }
            const name = padding_path[".pad/".len..];
            try writer.print("d4:attr1:p6:lengthi{d}e4:pathl4:.pad{d}:{s}ee", .{
                file.length_bytes, name.len, name,
            });
        }
        try writer.print("e4:name1:t12:piece lengthi{d}e6:pieces{d}:", .{
            piece_bytes_len, pieces_count * 20,
        });
        for (0..pieces_count) |index| {
            const first = index * piece_bytes_len;
            const end = @min(first + piece_bytes_len, total_bytes_len);
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(self.content[first..end], &hash, .{});
            try writer.writeAll(&hash);
        }
        try writer.writeAll("ee");
        self.torrent_len = writer.end;
    }

    fn absolute(self: *const Fixture, name: []const u8, output: []u8) ![]const u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.parent[0..self.parent_len], name });
    }

    fn bytes_of(self: *const Fixture, index: usize) []const u8 {
        var offset: usize = 0;
        for (layout[0..index]) |file| offset += file.length_bytes;
        return self.content[offset..][0..layout[index].length_bytes];
    }

    fn write_tree(self: *Fixture, root: []const u8) !void {
        try self.temporary.dir.createDirPath(testing_io, root);
        for (layout, 0..) |file, index| {
            const name = file.name orelse continue;
            try self.write(root, name, self.bytes_of(index));
        }
    }

    fn write(self: *Fixture, root: []const u8, name: []const u8, bytes: []const u8) !void {
        var path: [64]u8 = undefined;
        try self.temporary.dir.writeFile(testing_io, .{
            .sub_path = try std.fmt.bufPrint(&path, "{s}/{s}", .{ root, name }),
            .data = bytes,
        });
    }

    fn start(self: *Fixture, options: StartOptions) !u32 {
        const torrent = self.torrent[0..self.torrent_len];
        const info = torrent["d4:info".len .. torrent.len - 1];
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(info, &hash, .{});
        var uri: [128]u8 = undefined;
        var writer: Io.Writer = .fixed(&uri);
        try writer.print("magnet:?xt=urn:btih:{s}", .{std.fmt.bytesToHex(hash, .lower)});
        if (options.peer) try writer.print("&x.pe=127.0.0.1:{d}", .{self.peer_port});
        var path: [engine_module.path_bytes_max]u8 = undefined;
        return self.engine.start(.{
            .magnet = writer.buffered(),
            .torrent = torrent,
            .output_path = try self.absolute(options.output, &path),
            .dynamic_selection = true,
            .resume_existing = true,
            .file_priorities = options.priorities,
            .resume_data = options.resume_data,
            .seed_after_download = .{ .address = .{ .ip4 = .loopback(0) } },
        });
    }

    fn select(self: *Fixture, handle: u32, priorities: []const u8, pieces: []const u32) !void {
        const requested = try self.engine.set_file_priorities(handle, priorities, false);
        for (0..polls_max) |_| {
            const policy = try self.engine.file_policy(handle);
            if (policy.failure) |failure| return failure;
            if (policy.applied_generation >= requested.requested_generation and
                try self.has_pieces(handle, pieces)) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn has_pieces(self: *Fixture, handle: u32, pieces: []const u32) !bool {
        for (pieces) |piece| if (!try self.engine.have_piece(handle, piece)) return false;
        return true;
    }

    fn expect_file(self: *Fixture, path: []const u8, index: usize) !void {
        errdefer std.debug.print("padding: file {s}\n", .{path});
        var bytes: [long_bytes_len + 1]u8 = undefined;
        const actual = try self.temporary.dir.readFile(testing_io, path, &bytes);
        try std.testing.expectEqualSlices(u8, self.bytes_of(index), actual);
    }

    fn expect_tree(self: *Fixture, root: []const u8) !void {
        for (layout, 0..) |file, index| {
            var path: [64]u8 = undefined;
            const name = file.name orelse continue;
            try self.expect_file(try std.fmt.bufPrint(&path, "{s}/{s}", .{ root, name }), index);
        }
    }

    fn expect_missing(self: *Fixture, path: []const u8) !void {
        errdefer std.debug.print("padding: {s} must not exist\n", .{path});
        const found = self.temporary.dir.statFile(testing_io, path, .{});
        try std.testing.expectError(error.FileNotFound, found);
    }

    fn save(self: *Fixture, handle: u32, output: []u8) ![]const u8 {
        const saved = try self.engine.save_resume_data(handle, output);
        try self.engine.remove(handle);
        return saved;
    }
};

fn wait_complete(engine: *Engine, handle: u32) !void {
    for (0..polls_max) |_| {
        if (engine.completion(handle)) |_| return else |err| {
            if (err != error.TransferNotFinished) return err;
        }
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine padding: a v1 download with two padding files of one path never writes them" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const handle = try fixture.start(.{});
    try wait_complete(fixture.engine, handle);
    try fixture.expect_tree("output");
    try fixture.expect_missing("output/.pad");
    var bytes: [16]u8 = @splat('x');
    const padding = try fixture.engine.read(handle, .{
        .file_index = 3,
        .offset_bytes = padding_bytes_len - bytes.len,
        .length_bytes = bytes.len,
    }, &bytes);
    try std.testing.expectEqualSlices(u8, &@as([16]u8, @splat(0)), padding);
    try fixture.engine.remove(handle);
}

test "engine padding: existing real files complete without a peer or a padding file" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.write_tree("output");
    const handle = try fixture.start(.{ .peer = false });
    try wait_complete(fixture.engine, handle);
    try fixture.expect_missing("output/.pad");
    try fixture.engine.remove(handle);
}

test "engine padding: padding files of an earlier version stay as they are" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.write_tree("output");
    try fixture.temporary.dir.createDirPath(testing_io, "output/.pad");
    try fixture.write("output", padding_path, &old_padding);
    const handle = try fixture.start(.{ .peer = false });
    try wait_complete(fixture.engine, handle);
    try fixture.select(handle, &.{ 4, 0, 0, 0, 4, 4 }, &.{ 0, 1, 2, 3, 4 });
    try fixture.select(handle, &every_file, &.{ 0, 1, 2, 3, 4 });
    try fixture.engine.remove(handle);
    var bytes: [padding_bytes_len + 1]u8 = undefined;
    const kept = try fixture.temporary.dir.readFile(testing_io, "output/" ++ padding_path, &bytes);
    try std.testing.expectEqualSlices(u8, &old_padding, kept);
    try fixture.expect_tree("output");
}

test "engine padding: selecting a neighbour ignores padding priorities and keeps parts apart" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const first = try fixture.start(.{ .priorities = &.{ 4, 0, 0, 4, 4, 0 } });
    try wait_complete(engine, first);
    for ([_]bool{ true, true, false, false, true }, 0..) |expected, piece|
        try std.testing.expectEqual(expected, try engine.have_piece(first, @intCast(piece)));
    try fixture.expect_file("output/a", 0);
    try fixture.expect_file("output/c", 4);
    for ([_][]const u8{ "output/b", "output/d", "output/.pad" }) |path|
        try fixture.expect_missing(path);
    var resume_bytes: [engine_module.resume_bytes_max]u8 = undefined;
    const saved = try fixture.save(first, &resume_bytes);
    const second = try fixture.start(.{ .priorities = &.{}, .resume_data = saved });
    try wait_complete(engine, second);
    try std.testing.expect(!try engine.have_piece(second, 2));
    try fixture.select(second, &.{ 4, 0, 4, 0, 4, 4 }, &.{ 0, 1, 2, 3, 4 });
    try fixture.expect_tree("output");
    try fixture.select(second, &.{ 0, 4, 4, 4, 0, 4 }, &.{ 0, 1, 2, 3, 4 });
    try fixture.expect_tree("output");
    try fixture.expect_missing("output/.pad");
    try engine.remove(second);
}

test "engine padding: rename move and a restart keep the indices of the real files" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const engine = fixture.engine;
    const first = try fixture.start(.{});
    try wait_complete(engine, first);
    try engine.rename_file(first, 2, "renamed/b");
    try std.testing.expectError(error.RenameUnsupported, engine.rename_file(first, 3, "p"));
    var path: [engine_module.path_bytes_max]u8 = undefined;
    const target = try fixture.absolute("moved", &path);
    _ = try engine.move_storage(first, target, .fail_if_exist);
    try fixture.expect_file("moved/a", 0);
    try fixture.expect_file("moved/renamed/b", 2);
    try fixture.expect_missing("moved/.pad");
    var resume_bytes: [engine_module.resume_bytes_max]u8 = undefined;
    const saved = try fixture.save(first, &resume_bytes);
    const second = try fixture.start(.{
        .output = "moved",
        .peer = false,
        .resume_data = saved,
    });
    try wait_complete(engine, second);
    try std.testing.expect(try fixture.has_pieces(second, &.{ 0, 1, 2, 3, 4 }));
    try fixture.expect_missing("moved/b");
    try fixture.expect_missing("moved/.pad");
    try engine.remove(second);
}
