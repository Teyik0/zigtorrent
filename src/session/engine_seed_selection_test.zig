const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const merkle = @import("../torrent/merkle.zig");

const Engine = engine_module.Engine;
const piece_bytes = 16384;
const v1_file_bytes = piece_bytes + piece_bytes / 2;
const poll_ms = 2;
const polls_max = 5000;
const wanted_data: [v1_file_bytes]u8 = @splat('a');
const unwanted_data: [v1_file_bytes]u8 = @splat('b');

const Format = enum { v1, v2, hybrid };
const Unselected = enum { absent, too_large, folder };
const Check = enum { fast, full, trusted };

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

    fn place(self: *Fixture, kind: Unselected) !void {
        const directory = self.temporary.dir;
        directory.deleteTree(testing_io, "source/b") catch {};
        switch (kind) {
            .absent => {},
            .too_large => try self.write("source/b", &(unwanted_data ++ unwanted_data)),
            .folder => try directory.createDir(testing_io, "source/b", .default_dir),
        }
    }

    fn options(self: *Fixture, priorities: []const u8) !engine_module.StartSeed {
        const root = self.root[0..self.root_len];
        return .{
            .torrent = self.torrent[0..self.torrent_len],
            .source_path = try std.fmt.bufPrint(&self.path, "{s}/source", .{root}),
            .announce_trackers = false,
            .file_priorities = priorities,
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

    fn wait_seeding(self: *Fixture, handle: u32) !void {
        for (0..polls_max) |_| {
            const status = try self.engine.torrent_status(handle);
            self.engine.completion(handle) catch |err|
                if (err != error.TransferNotFinished) return err;
            if (status.state == .seeding and status.pieces_verified != 0) {
                try std.testing.expect(status.finished and status.seeding);
                try std.testing.expectEqual(@as(u32, 1_000_000), status.progress_ppm);
                try std.testing.expectEqual(@as(u64, piece_bytes), status.total_wanted_bytes);
                try std.testing.expectEqual(@as(u32, 1), status.pieces_verified);
                try std.testing.expect(try self.engine.have_piece(handle, 0));
                try std.testing.expect(!try self.engine.have_piece(handle, 1));
                return;
            }
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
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

fn check_seeding(fixture: *Fixture, check: Check) !void {
    var options = try fixture.options(&.{ 4, 0 });
    options.check_full = check == .full;
    options.seed_mode = check == .trusted;
    const first = try fixture.engine.start_seed(options);
    try fixture.wait_seeding(first);
    try std.testing.expectError(
        error.FilePolicyNotEnabled,
        fixture.engine.set_file_priorities(first, &.{ 4, 4 }, false),
    );
    _ = try fixture.engine.pause(first);
    _ = try fixture.engine.resume_transfer(first);
    try fixture.wait_seeding(first);
    var saved: [4096]u8 = undefined;
    const resume_bytes = try fixture.engine.save_resume_data(first, &saved);
    try std.testing.expect(std.mem.indexOf(u8, resume_bytes, "13:file_priorityli4ei0ee") != null);
    try fixture.engine.remove(first);
    options.resume_data = resume_bytes;
    options.check_full = false;
    const second = try fixture.engine.start_seed(options);
    try fixture.wait_seeding(second);
    try fixture.engine.remove(second);
}

fn check_format(format: Format) !void {
    var fixture: Fixture = undefined;
    try fixture.init(format);
    defer fixture.deinit();
    const linked = builtin.os.tag != .windows;
    const directory = fixture.temporary.dir;
    if (linked) try directory.hardLink("source/a", directory, "library", testing_io, .{});
    for (std.enums.values(Unselected)) |kind| {
        errdefer std.debug.print("seed selection: b {s}\n", .{@tagName(kind)});
        try fixture.place(kind);
        for (std.enums.values(Check)) |check| {
            errdefer std.debug.print("seed selection: check {s}\n", .{@tagName(check)});
            try check_seeding(&fixture, check);
        }
    }
    try fixture.place(.absent);
    const whole = try fixture.engine.start_seed(try fixture.options(&.{}));
    try fixture.wait_failure(whole, &.{error.FileNotFound});
    try fixture.engine.remove(whole);
    var bytes: [v1_file_bytes + 1]u8 = undefined;
    const kept = try directory.readFile(testing_io, "source/a", &bytes);
    try std.testing.expectEqualSlices(u8, wanted_data[0..fixture.file_bytes], kept);
    const stat = try directory.statFile(testing_io, "source/a", .{});
    if (linked) try std.testing.expectEqual(2, stat.nlink);
}

test "engine seed selection: v1 seeds a linked file while another is absent" {
    try check_format(.v1);
}

test "engine seed selection: v2 seeds a linked file while another is absent" {
    try check_format(.v2);
}

test "engine seed selection: hybrid seeds a linked file while another is absent" {
    try check_format(.hybrid);
}

test "engine seed selection: a damaged selected file and a wrong selection are refused" {
    for (std.enums.values(Format)) |format| {
        var fixture: Fixture = undefined;
        try fixture.init(format);
        defer fixture.deinit();
        const engine = fixture.engine;
        try std.testing.expectError(
            error.InvalidFileSelection,
            engine.start_seed(try fixture.options(&.{ 0, 0 })),
        );
        try std.testing.expectError(
            error.InvalidFileIndex,
            engine.start_seed(try fixture.options(&.{4})),
        );
        try std.testing.expectError(
            error.InvalidFilePriority,
            engine.start_seed(try fixture.options(&.{ 8, 0 })),
        );
        var super = try fixture.options(&.{ 4, 0 });
        super.super_seeding = true;
        const refused = try engine.start_seed(super);
        try fixture.wait_failure(refused, &.{error.SuperSeedingRequiresComplete});
        try engine.remove(refused);
        try fixture.write("source/a", unwanted_data[0..fixture.file_bytes]);
        const damaged = try engine.start_seed(try fixture.options(&.{ 4, 0 }));
        try fixture.wait_failure(damaged, &.{error.HashMismatch});
        try engine.remove(damaged);
    }
}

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
    _ = try source.engine.start_seed(try source.options(&.{ 4, 4 }));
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
