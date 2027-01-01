const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const merkle = @import("../torrent/merkle.zig");
const file_lock = @import("../storage/file_lock.zig");

const Engine = engine_module.Engine;
const piece_bytes_len = 16384;
const pieces_per_file = 2;
const files_count_max = 65;
const rate_bytes_s = 16384;
const poll_ms = 5;
const polls_max = 6000;

extern "kernel32" fn MoveFileExW([*:0]const u16, [*:0]const u16, u32) callconv(.winapi) c_int;
extern "kernel32" fn DeleteFileW([*:0]const u16) callconv(.winapi) c_int;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;

const Format = enum {
    v1,
    v2,
    hybrid,

    fn file_bytes_len(self: Format) usize {
        return if (self == .v1) piece_bytes_len * 3 / 2 else piece_bytes_len * pieces_per_file;
    }
};
const Stage = enum { unfinished, finished, restarted };
const Case = struct { format: Format, files_count: usize, stage: Stage };

const Fixture = struct {
    case: Case,
    temporary: std.testing.TmpDir,
    seeder: *Engine = undefined,
    leecher: *Engine = undefined,
    root: [engine_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,
    torrent: [32768]u8 = undefined,
    torrent_len: usize = 0,
    magnet: [256]u8 = undefined,
    magnet_len: usize = 0,
    saved: [65536]u8 = undefined,
    priorities: [files_count_max]u8 = @splat(1),
    step: []const u8 = "start",
    source: Io.net.IpAddress = undefined,
    seed: u32 = 0,
    handle: u32 = 0,

    fn init(self: *Fixture, case: Case) !void {
        self.* = .{ .case = case, .temporary = std.testing.tmpDir(.{}) };
        errdefer self.temporary.cleanup();
        self.root_len = try self.temporary.dir.realPath(testing_io, &self.root);
        try self.encode();
        try self.temporary.dir.createDir(testing_io, "source", .default_dir);
        var bytes: [piece_bytes_len * pieces_per_file]u8 = undefined;
        for (0..case.files_count) |index| {
            var name: [16]u8 = undefined;
            try self.temporary.dir.writeFile(testing_io, .{
                .sub_path = try std.fmt.bufPrint(&name, "source/f{d:0>2}", .{index}),
                .data = self.file_content(index, &bytes),
            });
        }
        self.seeder = try open_engine();
        errdefer close_engine(self.seeder);
        self.leecher = try open_engine();
        errdefer close_engine(self.leecher);
        const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        self.source = (try self.seeder.listen_tcp(loopback)).address.?;
        _ = try self.leecher.listen_tcp(loopback);
    }

    fn deinit(self: *Fixture) void {
        close_engine(self.leecher);
        close_engine(self.seeder);
        self.temporary.cleanup();
    }

    fn total_bytes_len(self: *const Fixture) usize {
        return self.case.files_count * self.case.format.file_bytes_len();
    }

    fn pieces_count(self: *const Fixture) usize {
        return (self.total_bytes_len() + piece_bytes_len - 1) / piece_bytes_len;
    }

    fn fill(self: *const Fixture, start: usize, output: []u8) void {
        const file_bytes_len = self.case.format.file_bytes_len();
        for (output, start..) |*byte, position| {
            const local = position % file_bytes_len;
            byte.* = @truncate(position / file_bytes_len *% 17 +% local *% 13 +% (local >> 8));
        }
    }

    fn file_content(self: *const Fixture, index: usize, output: []u8) []const u8 {
        const bytes = output[0..self.case.format.file_bytes_len()];
        self.fill(index * bytes.len, bytes);
        return bytes;
    }

    fn encode(self: *Fixture) !void {
        const format = self.case.format;
        var writer: Io.Writer = .fixed(&self.torrent);
        try writer.writeAll("d4:info");
        const info_start = writer.end;
        try writer.writeAll("d");
        if (format != .v1) try self.write_tree(&writer);
        if (format != .v2) {
            try writer.writeAll("5:filesl");
            for (0..self.case.files_count) |index| try writer.print(
                "d6:lengthi{d}e4:pathl3:f{d:0>2}ee",
                .{ format.file_bytes_len(), index },
            );
            try writer.writeAll("e");
        }
        if (format != .v1) try writer.writeAll("12:meta versioni2e");
        try writer.print("4:name1:t12:piece lengthi{d}e", .{piece_bytes_len});
        if (format != .v2) try self.write_pieces(&writer);
        try writer.writeAll("e");
        const info = writer.buffered()[info_start..];
        if (format != .v1) try self.write_layers(&writer);
        try writer.writeAll("e");
        self.torrent_len = writer.end;
        try self.encode_magnet(info);
    }

    fn write_pieces(self: *const Fixture, writer: *Io.Writer) !void {
        try writer.print("6:pieces{d}:", .{self.pieces_count() * 20});
        var bytes: [piece_bytes_len]u8 = undefined;
        for (0..self.pieces_count()) |index| {
            const start = index * piece_bytes_len;
            const piece = bytes[0..@min(piece_bytes_len, self.total_bytes_len() - start)];
            self.fill(start, piece);
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(piece, &hash, .{});
            try writer.writeAll(&hash);
        }
    }

    const Layer = struct {
        root: [32]u8,
        hashes: [pieces_per_file][32]u8,

        fn before(_: void, left: Layer, right: Layer) bool {
            return std.mem.lessThan(u8, &left.root, &right.root);
        }
    };

    fn layer(self: *const Fixture, index: usize) Layer {
        var result: Layer = undefined;
        var bytes: [piece_bytes_len]u8 = undefined;
        for (&result.hashes, 0..) |*hash, piece_index| {
            self.fill((index * pieces_per_file + piece_index) * piece_bytes_len, &bytes);
            std.crypto.hash.sha2.Sha256.hash(&bytes, hash, .{});
        }
        result.root = merkle.parent(result.hashes[0], result.hashes[1]);
        return result;
    }

    fn write_tree(self: *const Fixture, writer: *Io.Writer) !void {
        try writer.writeAll("9:file treed");
        for (0..self.case.files_count) |index| {
            try writer.print("3:f{d:0>2}d0:d6:lengthi{d}e11:pieces root32:", .{
                index, self.case.format.file_bytes_len(),
            });
            try writer.writeAll(&self.layer(index).root);
            try writer.writeAll("ee");
        }
        try writer.writeAll("e");
    }

    fn write_layers(self: *const Fixture, writer: *Io.Writer) !void {
        var storage: [files_count_max]Layer = undefined;
        const layers = storage[0..self.case.files_count];
        for (layers, 0..) |*entry, index| entry.* = self.layer(index);
        std.mem.sort(Layer, layers, {}, Layer.before);
        try writer.writeAll("12:piece layersd");
        for (layers) |entry| {
            try writer.writeAll("32:");
            try writer.writeAll(&entry.root);
            try writer.print("{d}:", .{pieces_per_file * 32});
            for (entry.hashes) |hash| try writer.writeAll(&hash);
        }
        try writer.writeAll("e");
    }

    fn encode_magnet(self: *Fixture, info: []const u8) !void {
        const format = self.case.format;
        var writer: Io.Writer = .fixed(&self.magnet);
        try writer.writeAll("magnet:?");
        if (format != .v2) {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(info, &hash, .{});
            try writer.print("xt=urn:btih:{s}", .{std.fmt.bytesToHex(hash, .lower)});
        }
        if (format == .hybrid) try writer.writeAll("&");
        if (format != .v1) {
            var hash: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(info, &hash, .{});
            try writer.print("xt=urn:btmh:1220{s}", .{std.fmt.bytesToHex(hash, .lower)});
        }
        self.magnet_len = writer.end;
    }

    fn path(self: *const Fixture, name: []const u8, output: []u8) ![]u8 {
        return std.fmt.bufPrint(output, "{s}/{s}", .{ self.root[0..self.root_len], name });
    }

    fn wanted(self: *Fixture) []const u8 {
        return self.priorities[0..self.case.files_count];
    }

    fn start_seed(self: *Fixture) !void {
        var buffer: [engine_module.path_bytes_max]u8 = undefined;
        self.seed = try self.seeder.start_seed(.{
            .torrent = self.torrent[0..self.torrent_len],
            .source_path = try self.path("source", &buffer),
            .announce_trackers = false,
        });
    }

    fn start_download(self: *Fixture, resume_data: []const u8) !void {
        var buffer: [engine_module.path_bytes_max]u8 = undefined;
        self.handle = try self.leecher.start(.{
            .magnet = self.magnet[0..self.magnet_len],
            .torrent = self.torrent[0..self.torrent_len],
            .output_path = try self.path("output", &buffer),
            .keep_discovering = true,
            .dynamic_selection = true,
            .file_priorities = self.wanted(),
            .seed_after_download = .{},
            .resume_data = resume_data,
            .timeout_ms = 120_000,
        });
        try self.limit(rate_bytes_s);
    }

    fn limit(self: *Fixture, bytes_s: i32) !void {
        _ = try self.leecher.set_rate_limits(self.handle, .{ .download_limit_bytes_s = bytes_s });
    }

    fn poll(self: *Fixture) !void {
        self.leecher.tick();
        if ((try self.leecher.snapshot(self.handle)).state == .failed)
            return error.UnexpectedTransferFailure;
        if ((try self.leecher.torrent_status(self.handle)).num_peers == 0)
            _ = self.leecher.connect_peer(self.handle, self.source) catch {};
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }

    fn first_file_pieces(self: *Fixture) !usize {
        var count: usize = 0;
        for (0..pieces_per_file) |index| {
            const held = self.leecher.have_piece(self.handle, @intCast(index)) catch |err| {
                if (err == error.MetadataNotReady) return 0;
                return err;
            };
            count += @intFromBool(held);
        }
        return count;
    }

    fn wait_first_file(self: *Fixture, pieces_wanted: usize) !void {
        for (0..polls_max) |_| {
            if (try self.first_file_pieces() >= pieces_wanted) return;
            try self.poll();
        }
        return error.Timeout;
    }

    fn verified_bytes(self: *Fixture) !u64 {
        return (try self.leecher.snapshot(self.handle)).progress.verified_bytes;
    }

    fn wait_progress(self: *Fixture) !void {
        const before = try self.verified_bytes();
        for (0..polls_max) |_| {
            if (try self.verified_bytes() > before) return;
            try self.poll();
        }
        return error.Timeout;
    }

    fn request_priorities(self: *Fixture) !void {
        for (0..polls_max) |_| {
            _ = self.leecher.set_file_priorities(self.handle, self.wanted(), false) catch |err| {
                if (err != error.FilePolicyBusy) return err;
                try self.poll();
                continue;
            };
            return;
        }
        return error.Timeout;
    }

    fn select_first_file(self: *Fixture, priority: u8) !void {
        self.priorities[0] = priority;
        try self.request_priorities();
        var requested: [files_count_max]u8 = undefined;
        var applied: [files_count_max]u8 = undefined;
        const count = self.case.files_count;
        for (0..polls_max) |_| {
            _ = try self.leecher.file_policy_tables(
                self.handle,
                requested[0..count],
                applied[0..count],
            );
            if (std.mem.eql(u8, applied[0..count], self.wanted())) return;
            try self.poll();
        }
        return error.Timeout;
    }

    fn restart(self: *Fixture) !void {
        const saved = try self.leecher.save_resume_data(self.handle, &self.saved);
        try self.leecher.remove(self.handle);
        try self.start_download(saved);
    }

    fn wait_complete(self: *Fixture) !void {
        for (0..polls_max) |_| {
            const status = try self.leecher.torrent_status(self.handle);
            if (status.pieces_verified == self.pieces_count()) return;
            try self.poll();
        }
        return error.Timeout;
    }

    fn expect_output(self: *Fixture) !void {
        var expected: [piece_bytes_len * pieces_per_file]u8 = undefined;
        var written: [piece_bytes_len * pieces_per_file + 1]u8 = undefined;
        for (0..self.case.files_count) |index| {
            var name: [16]u8 = undefined;
            const sub_path = try std.fmt.bufPrint(&name, "output/f{d:0>2}", .{index});
            const bytes = try self.temporary.dir.readFile(testing_io, sub_path, &written);
            try std.testing.expectEqualSlices(u8, self.file_content(index, &expected), bytes);
        }
    }

    fn run(self: *Fixture) !void {
        try self.start_seed();
        self.priorities[0] = 7;
        try self.start_download(&.{});
        self.step = "first file";
        try self.wait_first_file(if (self.case.stage == .unfinished) 1 else pieces_per_file);
        self.step = "unselect";
        try self.select_first_file(0);
        self.step = "download after unselect";
        try self.wait_progress();
        if (self.case.stage == .restarted) {
            self.step = "restart";
            try self.restart();
            try self.wait_progress();
        }
        self.step = "select again";
        try self.select_first_file(7);
        self.step = "finish";
        try self.limit(-1);
        try self.wait_complete();
        try self.expect_output();
    }

    fn outcome(self: *Fixture, name: []const u8, result: anyerror!void) void {
        const text = if (result) |_| "ok" else |err| @errorName(err);
        std.debug.print("OUTSIDE {t} {d} {t}: {s} {s}\n", .{
            self.case.format, self.case.files_count, self.case.stage, name, text,
        });
    }

    fn open_plain(dir: Io.Dir, mode: Io.Dir.OpenFileOptions.Mode) anyerror!void {
        const file = try dir.openFile(testing_io, "output/f00", .{ .mode = mode });
        file.close(testing_io);
    }

    fn open_locked(dir: Io.Dir, mode: file_lock.Mode) anyerror!void {
        const file = try file_lock.open(
            testing_io,
            dir,
            "output/f00",
            .{ .mode = .read_write },
            mode,
        );
        file.close(testing_io);
    }

    fn wide(self: *Fixture, name: []const u8, output: *[1024]u16) ![*:0]const u16 {
        var buffer: [engine_module.path_bytes_max]u8 = undefined;
        const text = try self.path(name, &buffer);
        const len = try std.unicode.wtf8ToWtf16Le(output[0 .. output.len - 1], text);
        for (output[0..len]) |*unit| {
            if (unit.* == '/') unit.* = '\\';
        }
        output[len] = 0;
        return output[0..len :0].ptr;
    }

    fn move_win32(self: *Fixture, from: []const u8, to: []const u8, flags: u32) anyerror!void {
        var source_units: [1024]u16 = undefined;
        var target_units: [1024]u16 = undefined;
        const source = try self.wide(from, &source_units);
        const target = try self.wide(to, &target_units);
        if (MoveFileExW(source, target, flags) != 0) return;
        std.debug.print("OUTSIDE code {d}\n", .{GetLastError()});
        return error.AccessDenied;
    }

    fn expect_gone(dir: Io.Dir) anyerror!void {
        dir.access(testing_io, "output/f00", .{}) catch |err| {
            if (err == error.FileNotFound) return;
            return err;
        };
        return error.PathAlreadyExists;
    }

    fn delete_win32(self: *Fixture, name: []const u8) anyerror!void {
        var units: [1024]u16 = undefined;
        if (DeleteFileW(try self.wide(name, &units)) != 0) return;
        std.debug.print("OUTSIDE code {d}\n", .{GetLastError()});
        return error.AccessDenied;
    }

    fn outside(self: *Fixture) !void {
        const dir = self.temporary.dir;
        self.outcome("rename", self.move_win32("output/f00", "output/moved", 0));
        self.outcome("rename back", self.move_win32("output/moved", "output/f00", 0));
        try dir.writeFile(testing_io, .{ .sub_path = "other", .data = "other" });
        self.outcome("replace", self.move_win32("other", "output/f00", 1));
        self.outcome("delete", self.delete_win32("output/f00"));
        self.outcome("gone", expect_gone(dir));
        self.outcome("create", dir.writeFile(testing_io, .{
            .sub_path = "output/f00",
            .data = "new",
        }));
    }

    fn run_outside(self: *Fixture) !void {
        try self.start_seed();
        self.priorities[0] = 7;
        try self.start_download(&.{});
        self.step = "first file";
        try self.wait_first_file(if (self.case.stage == .unfinished) 1 else pieces_per_file);
        self.step = "unselect";
        try self.select_first_file(0);
        self.step = "download after unselect";
        try self.wait_progress();
        if (self.case.stage == .restarted) {
            self.step = "restart";
            try self.restart();
            try self.wait_progress();
        }
        self.step = "outside";
        try self.outside();
        self.step = "download after outside";
        try self.wait_progress();
    }

    fn describe(self: *Fixture, failure: anyerror) void {
        std.debug.print("{t}, {d} files, {t}, step {s}: {t}\n", .{
            self.case.format, self.case.files_count, self.case.stage, self.step, failure,
        });
        const snapshot = self.leecher.snapshot(self.handle) catch return;
        std.debug.print("{t} '{s}', {d} files, step bytes {d}\n", .{
            snapshot.state,        snapshot.error_name,
            self.case.files_count, snapshot.progress.verified_bytes,
        });
    }
};

fn open_engine() !*Engine {
    const engine = try std.testing.allocator.create(Engine);
    errdefer std.testing.allocator.destroy(engine);
    engine.prepare();
    try engine.init();
    return engine;
}

fn close_engine(engine: *Engine) void {
    engine.deinit();
    std.testing.allocator.destroy(engine);
}

fn check_reselected(format: Format, files_count: usize) !void {
    var failed: ?anyerror = null;
    for (std.enums.values(Stage)) |stage| {
        const fixture = try std.testing.allocator.create(Fixture);
        defer std.testing.allocator.destroy(fixture);
        try fixture.init(.{ .format = format, .files_count = files_count, .stage = stage });
        defer fixture.deinit();
        fixture.run() catch |err| {
            fixture.describe(err);
            failed = err;
        };
    }
    if (failed) |err| return err;
}

test "engine many files: a v1 pack of 64 goes on when a file is selected again" {
    try check_reselected(.v1, 64);
}

test "engine many files: a v1 pack of 65 goes on when a file is selected again" {
    try check_reselected(.v1, 65);
}

test "engine many files: a v2 pack of 64 goes on when a file is selected again" {
    try check_reselected(.v2, 64);
}

test "engine many files: a v2 pack of 65 goes on when a file is selected again" {
    try check_reselected(.v2, 65);
}

test "engine many files: a hybrid pack of 64 goes on when a file is selected again" {
    try check_reselected(.hybrid, 64);
}

test "engine many files: a hybrid pack of 65 goes on when a file is selected again" {
    try check_reselected(.hybrid, 65);
}

fn probe_outside(format: Format, files_count: usize) !void {
    for (std.enums.values(Stage)) |stage| {
        const fixture = try std.testing.allocator.create(Fixture);
        defer std.testing.allocator.destroy(fixture);
        try fixture.init(.{ .format = format, .files_count = files_count, .stage = stage });
        defer fixture.deinit();
        fixture.run_outside() catch |err| fixture.describe(err);
    }
}

test "outside program: an unselected file" {
    for (std.enums.values(Format)) |format| {
        try probe_outside(format, 64);
        try probe_outside(format, 65);
    }
}
