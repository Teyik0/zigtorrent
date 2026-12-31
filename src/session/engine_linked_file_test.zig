const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const merkle = @import("../torrent/merkle.zig");
const alerts = @import("alerts.zig");

const Engine = engine_module.Engine;
const piece_bytes = 16384;
const v1_file_bytes = piece_bytes + piece_bytes / 2;
const poll_ms = 2;
const polls_max = 5000;
const resumes_max = 20;
const wanted_data: [v1_file_bytes]u8 = @splat('a');
const unwanted_data: [v1_file_bytes]u8 = @splat('b');

const Format = enum { v1, v2, hybrid };

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    file_bytes: usize,
    root: [engine_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,
    path: [engine_module.path_bytes_max]u8 = undefined,
    torrent: [1024]u8 = undefined,
    torrent_len: usize = 0,
    magnet: [128]u8 = undefined,
    magnet_len: usize = 0,

    fn init(self: *Fixture, format: Format) !void {
        self.* = .{
            .temporary = std.testing.tmpDir(.{}),
            .engine = undefined,
            .file_bytes = if (format == .v1) v1_file_bytes else piece_bytes,
        };
        errdefer self.temporary.cleanup();
        self.root_len = try self.temporary.dir.realPath(testing_io, &self.root);
        try self.encode(format);
        try self.temporary.dir.createDir(testing_io, "source", .default_dir);
        try self.write("source/a", wanted_data[0..self.file_bytes]);
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init();
    }

    fn deinit(self: *Fixture) void {
        self.engine.deinit();
        std.testing.allocator.destroy(self.engine);
        self.temporary.cleanup();
    }

    fn encode(self: *Fixture, format: Format) !void {
        var writer: Io.Writer = .fixed(&self.torrent);
        try writer.writeAll("d4:info");
        const info_start = writer.end;
        try writer.writeAll("d");
        if (format != .v1) try self.encode_tree(&writer);
        if (format != .v2) try writer.print(
            "5:filesld6:lengthi{d}e4:pathl1:aeed6:lengthi{d}e4:pathl1:beee",
            .{ self.file_bytes, self.file_bytes },
        );
        if (format != .v1) try writer.writeAll("12:meta versioni2e");
        try writer.print("4:name1:t12:piece lengthi{d}e", .{piece_bytes});
        if (format != .v2) try self.encode_pieces(&writer);
        try writer.writeAll("e");
        try self.encode_magnet(format, writer.buffered()[info_start..]);
        if (format != .v1) try writer.writeAll("12:piece layersde");
        try writer.writeAll("e");
        self.torrent_len = writer.end;
    }

    fn encode_magnet(self: *Fixture, format: Format, info: []const u8) !void {
        var sha1: [20]u8 = undefined;
        var sha256: [32]u8 = undefined;
        std.crypto.hash.Sha1.hash(info, &sha1, .{});
        std.crypto.hash.sha2.Sha256.hash(info, &sha256, .{});
        const v1 = std.fmt.bytesToHex(sha1, .lower);
        const v2 = std.fmt.bytesToHex(sha256, .lower);
        const text = if (format == .v1)
            try std.fmt.bufPrint(&self.magnet, "magnet:?xt=urn:btih:{s}", .{v1})
        else
            try std.fmt.bufPrint(&self.magnet, "magnet:?xt=urn:btmh:1220{s}", .{v2});
        self.magnet_len = text.len;
    }

    fn encode_tree(self: *Fixture, writer: *Io.Writer) !void {
        try writer.writeAll("9:file treed");
        const contents = [_][]const u8{ &wanted_data, &unwanted_data };
        for ([_][]const u8{ "a", "b" }, contents) |name, data| {
            const root = try merkle.root(data[0..self.file_bytes]);
            try writer.print("1:{s}d0:d6:lengthi{d}e11:pieces root32:", .{ name, self.file_bytes });
            try writer.writeAll(&root);
            try writer.writeAll("ee");
        }
        try writer.writeAll("e");
    }

    fn encode_pieces(self: *Fixture, writer: *Io.Writer) !void {
        var data: [2 * v1_file_bytes]u8 = undefined;
        @memcpy(data[0..self.file_bytes], wanted_data[0..self.file_bytes]);
        @memcpy(data[self.file_bytes..][0..self.file_bytes], unwanted_data[0..self.file_bytes]);
        const count = 2 * self.file_bytes / piece_bytes;
        try writer.print("6:pieces{d}:", .{20 * count});
        for (0..count) |index| {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(data[index * piece_bytes ..][0..piece_bytes], &hash, .{});
            try writer.writeAll(&hash);
        }
    }

    fn write(self: *Fixture, name: []const u8, bytes: []const u8) !void {
        try self.temporary.dir.writeFile(testing_io, .{ .sub_path = name, .data = bytes });
    }

    fn options(self: *Fixture) !engine_module.StartSeed {
        const root = self.root[0..self.root_len];
        return .{
            .torrent = self.torrent[0..self.torrent_len],
            .source_path = try std.fmt.bufPrint(&self.path, "{s}/source", .{root}),
            .announce_trackers = false,
        };
    }

    fn download(self: *Fixture, priorities: []const u8) !u32 {
        const root = self.root[0..self.root_len];
        return self.engine.start(.{
            .magnet = self.magnet[0..self.magnet_len],
            .torrent = self.torrent[0..self.torrent_len],
            .output_path = try std.fmt.bufPrint(&self.path, "{s}/source", .{root}),
            .dynamic_selection = true,
            .resume_existing = true,
            .file_priorities = priorities,
        });
    }

    fn wait_complete(self: *Fixture, handle: u32) !void {
        for (0..polls_max) |_| {
            if (self.engine.completion(handle)) |_| return else |err| {
                if (err != error.TransferNotFinished) return err;
            }
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn wait_failure(self: *Fixture, handle: u32, expected: []const anyerror) !void {
        for (0..polls_max) |_| {
            self.engine.completion(handle) catch |err| {
                if (std.mem.indexOfScalar(anyerror, expected, err) != null) return;
                if (err != error.TransferNotFinished) return err;
            };
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }
};

fn expect_refused(fixture: *Fixture, priorities: []const u8, library: []const u8) !void {
    const directory = fixture.temporary.dir;
    const refused = try fixture.download(priorities);
    try fixture.wait_failure(refused, &.{error.HardLinkUnsupported});
    const status = try fixture.engine.torrent_status(refused);
    try std.testing.expectEqualStrings("HardLinkUnsupported", status.error_name);
    try fixture.engine.remove(refused);
    var bytes: [v1_file_bytes + 1]u8 = undefined;
    const kept = try directory.readFile(testing_io, "library", &bytes);
    try std.testing.expectEqualSlices(u8, library, kept);
}

fn check_linked_download(format: Format) !void {
    var fixture: Fixture = undefined;
    try fixture.init(format);
    defer fixture.deinit();
    const directory = fixture.temporary.dir;
    const data = wanted_data[0..fixture.file_bytes];
    try directory.hardLink("source/a", directory, "library", testing_io, .{});
    try fixture.write("source/b", unwanted_data[0..fixture.file_bytes]);
    const complete = try fixture.download(&.{ 4, 4 });
    try fixture.wait_complete(complete);
    try fixture.engine.remove(complete);
    try fixture.write("library", unwanted_data[0..fixture.file_bytes]);
    try expect_refused(&fixture, &.{ 4, 4 }, unwanted_data[0..fixture.file_bytes]);
    try fixture.write("library", data[0 .. piece_bytes / 2]);
    try expect_refused(&fixture, &.{ 4, 4 }, data[0 .. piece_bytes / 2]);
    try fixture.write("library", data);
    try directory.deleteFile(testing_io, "source/b");
    if (format == .v1) return;
    const alone = try fixture.download(&.{ 4, 0 });
    try fixture.wait_complete(alone);
    try fixture.engine.remove(alone);
}

const Tail = enum { intact, damaged };

fn check_shared_piece(tail: Tail) !void {
    var source: Fixture = undefined;
    try source.init(.v1);
    defer source.deinit();
    try source.write("source/b", &unwanted_data);
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    const address = (try source.engine.listen_tcp(loopback)).address.?;
    _ = try source.engine.start_seed(try source.options());
    var fixture: Fixture = undefined;
    try fixture.init(.v1);
    defer fixture.deinit();
    const directory = fixture.temporary.dir;
    var library = wanted_data;
    if (tail == .damaged) library[library.len - 1] = 'x';
    try fixture.write("source/a", &library);
    try fixture.write("source/b", unwanted_data[0..0]);
    try directory.hardLink("source/a", directory, "library", testing_io, .{});
    const handle = try fixture.download(&.{ 4, 4 });
    for (0..polls_max) |_| {
        if (fixture.engine.connect_peer(handle, address)) |_| break else |err| {
            if (err != error.TransferNotRunning) return err;
        }
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    var bytes: [v1_file_bytes + 1]u8 = undefined;
    if (tail == .intact) {
        try fixture.wait_complete(handle);
        const other = try directory.readFile(testing_io, "source/b", &bytes);
        try std.testing.expectEqualSlices(u8, &unwanted_data, other);
    } else {
        try fixture.wait_failure(handle, &.{error.HardLinkUnsupported});
        const file = try directory.openFile(testing_io, "source/b", .{});
        defer file.close(testing_io);
        const length = try file.readPositionalAll(testing_io, bytes[0 .. piece_bytes / 2], 0);
        try std.testing.expect(std.mem.allEqual(u8, bytes[0..length], 0));
        try std.testing.expectEqual(@as(u64, 1), fixture.engine.alert_queue.total(.file_error));
        _ = try fixture.engine.snapshot(handle);
    }
    try fixture.engine.remove(handle);
    const kept = try directory.readFile(testing_io, "library", &bytes);
    try std.testing.expectEqualSlices(u8, &library, kept);
}

test "engine linked file: a v1 piece shared with a missing file is compared, not refused" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try check_shared_piece(.intact);
    try check_shared_piece(.damaged);
}

test "engine linked file: a download serves it when complete and stops before any repair" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    for (std.enums.values(Format)) |format| {
        errdefer std.debug.print("linked file: {s}\n", .{@tagName(format)});
        try check_linked_download(format);
    }
}

test "engine refused file: a download names the selected file it cannot use" {
    for (std.enums.values(Format)) |format| {
        errdefer std.debug.print("refused file: {s}\n", .{@tagName(format)});
        var fixture: Fixture = undefined;
        try fixture.init(format);
        defer fixture.deinit();
        const directory = fixture.temporary.dir;
        try directory.deleteFile(testing_io, "source/a");
        try directory.createDir(testing_io, "source/a", .default_dir);
        const folder = try fixture.download(&.{ 4, 0 });
        try fixture.wait_failure(folder, &.{ error.InvalidFileKind, error.IsDir });
        try fixture.engine.remove(folder);
    }
}

const Outcome = enum { seeding, incomplete, refused };

fn check_seed_states(fixture: *Fixture, check_full: bool, expected: Outcome) !void {
    var options = try fixture.options();
    options.check_full = check_full;
    const handle = try fixture.engine.start_seed(options);
    for (0..polls_max) |_| {
        const status = try fixture.engine.torrent_status(handle);
        if (status.error_name.len != 0) {
            try std.testing.expectEqualStrings("FileNotFound", status.error_name);
            try std.testing.expectEqual(expected, .refused);
            break;
        }
        if (status.state == .seeding) {
            try std.testing.expectEqual(@as(u32, 1_000_000), status.progress_ppm);
            try std.testing.expectEqual(status.piece_count, status.pieces_verified);
            try std.testing.expectEqual(expected, .seeding);
            break;
        }
        if (status.state == .downloading) {
            try std.testing.expectEqual(@as(u32, 1), status.pieces_verified);
            try std.testing.expect(!status.finished);
            try std.testing.expectEqual(expected, .incomplete);
            break;
        }
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.Timeout;
    try fixture.engine.remove(handle);
}

const sparse_piece_bytes = 4 << 20;
const sparse_pieces = 5;

fn encode_sparse(output: []u8) ![]const u8 {
    var hasher: std.crypto.hash.Sha1 = .init(.{});
    const zeros: [4096]u8 = @splat(0);
    for (0..sparse_piece_bytes / zeros.len) |_| hasher.update(&zeros);
    var hash: [20]u8 = undefined;
    hasher.final(&hash);
    var writer: Io.Writer = .fixed(output);
    try writer.print(
        "d4:infod5:filesld6:lengthi{d}e4:pathl1:aeed6:lengthi{d}e4:pathl1:beee",
        .{ (sparse_pieces - 1) * sparse_piece_bytes, sparse_piece_bytes },
    );
    try writer.print("4:name1:t12:piece lengthi{d}e", .{sparse_piece_bytes});
    try writer.print("6:pieces{d}:", .{20 * sparse_pieces});
    for (0..sparse_pieces) |_| try writer.writeAll(&hash);
    try writer.writeAll("ee");
    return writer.buffered();
}

fn write_sparse(fixture: *Fixture, name: []const u8, length_bytes: u64) !void {
    const file = try fixture.temporary.dir.createFile(testing_io, name, .{});
    defer file.close(testing_io);
    try file.setLength(testing_io, length_bytes);
}

fn wait_unfinished_check(engine: *Engine, handle: u32) !void {
    var checking = false;
    const finish_ms = Io.Clock.awake.now(testing_io).toMilliseconds() + 20_000;
    while (Io.Clock.awake.now(testing_io).toMilliseconds() < finish_ms) {
        engine.tick();
        const status = try engine.torrent_status(handle);
        try std.testing.expect(!status.finished);
        try std.testing.expect(status.state != .seeding);
        if (status.state == .checking_files) checking = true;
        if (checking and status.paused and status.state == .downloading) return;
    }
    return error.Timeout;
}

const SparseSeed = struct {
    fixture: Fixture,
    torrent: [512]u8,
    finishes: usize,
    pauses: usize,

    fn init(self: *SparseSeed, complete: bool) !engine_module.StartSeed {
        self.finishes = 0;
        self.pauses = 0;
        try self.fixture.init(.v1);
        errdefer self.fixture.deinit();
        try write_sparse(&self.fixture, "source/a", (sparse_pieces - 1) * sparse_piece_bytes);
        if (complete) try write_sparse(&self.fixture, "source/b", sparse_piece_bytes);
        var settings = self.fixture.engine.session_settings();
        settings.alert_mask = alerts.mask_all;
        try self.fixture.engine.apply_settings(settings);
        var options = try self.fixture.options();
        options.torrent = try encode_sparse(&self.torrent);
        return options;
    }

    fn count_finishes(self: *SparseSeed) !void {
        while (true) {
            var buffer: [alerts.pop_max]alerts.Alert = undefined;
            const popped = try self.fixture.engine.pop_alerts(&buffer);
            for (popped.alerts) |alert| {
                self.finishes += @intFromBool(alert.kind == .torrent_finished);
                self.pauses += @intFromBool(alert.kind == .torrent_paused);
            }
            if (popped.pending == 0) return;
        }
    }

    fn expect_no_seeding_time(self: *SparseSeed, handle: u32) !void {
        for (self.fixture.engine.slots) |*slot| {
            if (slot.handle != handle) continue;
            try std.testing.expectEqual(@as(i64, 0), slot.seeding_remainder_ms);
            try std.testing.expectEqual(@as(i64, 0), slot.totals.seeding_time_s);
            try std.testing.expectEqual(@as(i64, 0), slot.totals.finished_time_s);
        }
    }

    fn wait_seeding(self: *SparseSeed, handle: u32) !u32 {
        const engine = self.fixture.engine;
        var checking: u32 = 0;
        for (0..polls_max) |_| {
            engine.tick();
            try self.count_finishes();
            const status = try engine.torrent_status(handle);
            if (status.finished) {
                try std.testing.expectEqual(@as(u32, sparse_pieces), status.pieces_verified);
                try std.testing.expectEqual(@as(u32, 1_000_000), status.progress_ppm);
                try std.testing.expectEqual(alerts.TorrentState.seeding, status.state);
                return checking;
            }
            try std.testing.expect(status.state != .seeding);
            try std.testing.expectEqual(@as(usize, 0), self.finishes);
            try self.expect_no_seeding_time(handle);
            checking += @intFromBool(status.state == .checking_files);
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn expect_one_finish(self: *SparseSeed) !void {
        for (0..100) |_| {
            self.fixture.engine.tick();
            try self.count_finishes();
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        try std.testing.expectEqual(@as(usize, 1), self.finishes);
    }
};

test "engine seed: a healthy seed finishes once and only after its check" {
    for ([_]bool{ false, true }) |check_full| {
        errdefer std.debug.print("full check: {}\n", .{check_full});
        var seed: SparseSeed = undefined;
        var options = try seed.init(true);
        defer seed.fixture.deinit();
        options.check_full = check_full;
        const handle = try seed.fixture.engine.start_seed(options);
        try std.testing.expect(try seed.wait_seeding(handle) != 0);
        try seed.expect_one_finish();
        try seed.fixture.engine.remove(handle);
    }
}

test "engine seed: a trusted seed is finished at once" {
    var seed: SparseSeed = undefined;
    var options = try seed.init(true);
    defer seed.fixture.deinit();
    options.seed_mode = true;
    const handle = try seed.fixture.engine.start_seed(options);
    try std.testing.expect((try seed.fixture.engine.torrent_status(handle)).finished);
    try seed.expect_one_finish();
    try seed.fixture.engine.remove(handle);
}

fn resume_shows_check(engine: *Engine, handle: u32) !bool {
    _ = try engine.resume_transfer(handle);
    var unfinished = false;
    for (0..polls_max) |_| {
        const status = try engine.torrent_status(handle);
        unfinished = unfinished or !status.finished;
        if (status.state == .seeding) return unfinished;
        try std.testing.expectEqual(alerts.TorrentState.checking_files, status.state);
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "engine seed: a finished seed read again after a resume shows its check" {
    for ([_]bool{ false, true }) |check_full| {
        errdefer std.debug.print("full check: {}\n", .{check_full});
        var seed: SparseSeed = undefined;
        var options = try seed.init(true);
        defer seed.fixture.deinit();
        options.check_full = check_full;
        const engine = seed.fixture.engine;
        const handle = try engine.start_seed(options);
        _ = try seed.wait_seeding(handle);
        try seed.expect_one_finish();
        for (0..resumes_max) |_| {
            _ = try engine.pause(handle);
            const paused = try engine.torrent_status(handle);
            try std.testing.expect(paused.finished);
            try std.testing.expectEqual(alerts.TorrentState.seeding, paused.state);
            try write_sparse(&seed.fixture, "source/b", sparse_piece_bytes);
            if (try resume_shows_check(engine, handle)) break;
        } else return error.TestUnexpectedResult;
        const status = try engine.torrent_status(handle);
        try std.testing.expect(status.finished);
        try std.testing.expectEqual(@as(u32, sparse_pieces), status.pieces_verified);
        try engine.remove(handle);
    }
}

test "engine seed: a check runs to its end while every download place is taken" {
    const loopback: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
    var server = try loopback.listen(testing_io, .{ .kernel_backlog = 8 });
    defer server.deinit(testing_io);
    for ([_]bool{ false, true }) |check_full| {
        errdefer std.debug.print("full check: {}\n", .{check_full});
        var seed: SparseSeed = undefined;
        var options = try seed.init(true);
        defer seed.fixture.deinit();
        options.check_full = check_full;
        const engine = seed.fixture.engine;
        var settings = engine.session_settings();
        settings.queue.active_downloads = 1;
        settings.queue.dont_count_slow_torrents = false;
        try engine.apply_settings(settings);
        var uri: [160]u8 = undefined;
        const download = try engine.start(.{
            .magnet = try std.fmt.bufPrint(
                &uri,
                "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&x.pe={f}",
                .{server.socket.address},
            ),
            .output_path = "unused-seed-check-output",
            .timeout_ms = std.math.maxInt(u32),
        });
        _ = try engine.queue_control(download, .{ .set_auto_managed = true });
        const handle = try engine.start_seed(options);
        _ = try engine.queue_control(handle, .{ .set_auto_managed = true });
        try std.testing.expect(try seed.wait_seeding(handle) != 0);
        try seed.expect_one_finish();
        try std.testing.expectEqual(@as(usize, 0), seed.pauses);
        try std.testing.expect(!(try engine.torrent_status(download)).paused);
        try engine.remove(handle);
        try engine.remove(download);
    }
}

test "engine seed: a pause during the check never reads as finished before its end" {
    for ([_]bool{ false, true }) |check_full| {
        for ([_]bool{ false, true }) |at_once| {
            errdefer std.debug.print("full: {}, at once: {}\n", .{ check_full, at_once });
            var seed: SparseSeed = undefined;
            var options = try seed.init(true);
            defer seed.fixture.deinit();
            options.check_full = check_full;
            const engine = seed.fixture.engine;
            const handle = try engine.start_seed(options);
            _ = if (at_once) try engine.pause(handle) else try engine.request_pause(handle);
            const paused = try engine.torrent_status(handle);
            try std.testing.expect(!paused.finished);
            try std.testing.expect(paused.state != .seeding);
            _ = try engine.request_resume(handle);
            _ = try seed.wait_seeding(handle);
            try seed.expect_one_finish();
            try engine.remove(handle);
        }
    }
}

test "engine seed: a resumed check with an absent file never reads as finished" {
    var seed: SparseSeed = undefined;
    var options = try seed.init(false);
    defer seed.fixture.deinit();
    options.check_full = true;
    const engine = seed.fixture.engine;
    const handle = try engine.start_seed(options);
    try wait_unfinished_check(engine, handle);
    _ = try engine.resume_transfer(handle);
    try wait_unfinished_check(engine, handle);
    _ = try engine.resume_transfer(handle);
    for (0..polls_max) |_| {
        const status = try engine.torrent_status(handle);
        try std.testing.expect(!status.finished);
        if (status.pieces_checked != 0) break;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    } else return error.Timeout;
    _ = try engine.pause(handle);
    try std.testing.expect(!(try engine.torrent_status(handle)).finished);
    try seed.count_finishes();
    try std.testing.expectEqual(@as(usize, 0), seed.finishes);
    try write_sparse(&seed.fixture, "source/b", sparse_piece_bytes);
    _ = try engine.resume_transfer(handle);
    _ = try seed.wait_seeding(handle);
    try seed.expect_one_finish();
    try engine.remove(handle);
}

test "engine seed: seeding means every piece, and an absent file is never accepted" {
    for (std.enums.values(Format)) |format| {
        errdefer std.debug.print("seed states: {s}\n", .{@tagName(format)});
        var fixture: Fixture = undefined;
        try fixture.init(format);
        defer fixture.deinit();
        try check_seed_states(&fixture, false, .refused);
        try check_seed_states(&fixture, true, .incomplete);
        try fixture.write("source/b", unwanted_data[0..fixture.file_bytes]);
        try check_seed_states(&fixture, false, .seeding);
        try check_seed_states(&fixture, true, .seeding);
    }
}
