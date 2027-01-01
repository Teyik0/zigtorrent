const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const file_lock = @import("../storage/file_lock.zig");
const global_scope = @import("transfer_rates.zig").global_scope;
const creation_rival = @import("../storage/testing/creation_rival.zig");
const Engine = engine_module.Engine;

const piece_bytes = 16384;
const files_count = 3;
const data_bytes = files_count * piece_bytes;
const names = [files_count][]const u8{ "a", "b", "c" };
const poll_ms = 2;
const polls_max = 15000;
const reader_polls = 200;

const Format = enum { v1, v2, hybrid };
const Setup = struct { format: Format, dynamic: bool };
const setups = [_]Setup{
    .{ .format = .v1, .dynamic = false },
    .{ .format = .v1, .dynamic = true },
    .{ .format = .v2, .dynamic = false },
    .{ .format = .v2, .dynamic = true },
    .{ .format = .hybrid, .dynamic = false },
    .{ .format = .hybrid, .dynamic = true },
};

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    setup: Setup,
    parent: [engine_module.path_bytes_max]u8 = undefined,
    parent_len: usize = 0,
    data: [data_bytes]u8 = undefined,
    source: [768]u8 = undefined,
    source_len: usize = 0,
    seed_address: Io.net.IpAddress = undefined,

    fn init(self: *Fixture, setup: Setup) !void {
        self.* = .{
            .temporary = std.testing.tmpDir(.{}),
            .engine = undefined,
            .setup = setup,
        };
        errdefer self.temporary.cleanup();
        self.engine = try std.testing.allocator.create(Engine);
        errdefer std.testing.allocator.destroy(self.engine);
        self.engine.prepare();
        try self.engine.init_with_options(.{ .transfers_limit = 2 });
        errdefer self.engine.deinit();
        self.parent_len = try self.temporary.dir.realPath(testing_io, &self.parent);
        for (&self.data, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% index / 251);
        try self.encode();
        try self.write_files("seed");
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

    fn file_data(self: *const Fixture, index: usize) []const u8 {
        return self.data[index * piece_bytes ..][0..piece_bytes];
    }

    fn encode(self: *Fixture) !void {
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod");
        if (self.setup.format != .v1) try self.encode_tree(&writer);
        if (self.setup.format != .v2) {
            try writer.writeAll("5:filesl");
            for (names) |name| try writer.print("d6:lengthi{d}e4:pathl1:{s}ee", .{
                piece_bytes, name,
            });
            try writer.writeAll("e");
        }
        if (self.setup.format != .v1) try writer.writeAll("12:meta versioni2e");
        try writer.print("4:name1:t12:piece lengthi{d}e", .{piece_bytes});
        if (self.setup.format != .v2) {
            try writer.print("6:pieces{d}:", .{files_count * 20});
            for (0..files_count) |index| {
                var hash: [20]u8 = undefined;
                std.crypto.hash.Sha1.hash(self.file_data(index), &hash, .{});
                try writer.writeAll(&hash);
            }
        }
        try writer.writeAll("e");
        if (self.setup.format != .v1) try writer.writeAll("12:piece layersde");
        try writer.writeAll("e");
        self.source_len = writer.end;
    }

    fn encode_tree(self: *const Fixture, writer: *Io.Writer) !void {
        try writer.writeAll("9:file treed");
        for (names, 0..) |name, index| {
            var root: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(self.file_data(index), &root, .{});
            try writer.print("1:{s}d0:d6:lengthi{d}e11:pieces root32:", .{ name, piece_bytes });
            try writer.writeAll(&root);
            try writer.writeAll("ee");
        }
        try writer.writeAll("e");
    }

    fn write_files(self: *Fixture, directory: []const u8) !void {
        try self.temporary.dir.createDir(testing_io, directory, .default_dir);
        var target = try self.temporary.dir.openDir(testing_io, directory, .{});
        defer target.close(testing_io);
        for (names, 0..) |name, index|
            try target.writeFile(testing_io, .{ .sub_path = name, .data = self.file_data(index) });
    }

    fn start_seed(self: *Fixture) !void {
        var bytes: [engine_module.path_bytes_max]u8 = undefined;
        const handle = try self.engine.start_seed(.{
            .torrent = self.source[0..self.source_len],
            .source_path = try self.path("seed", &bytes),
            .announce_trackers = false,
        });
        const ready = try self.wait_seeding(handle);
        self.seed_address = ready.network.bound_address.?;
    }

    fn hold_downloads(self: *Fixture) !void {
        const rates = &self.engine.rates;
        try rates.configure(testing_io, global_scope, .{ .download_limit_bytes_s = 0 });
    }

    fn release_downloads(self: *Fixture) !void {
        try self.engine.rates.configure(testing_io, global_scope, .{});
    }

    fn start(self: *Fixture, resume_existing: bool) !u32 {
        var bytes: [engine_module.path_bytes_max]u8 = undefined;
        const output_path = try self.path("out", &bytes);
        const dynamic = self.setup.dynamic;
        const source = self.source[0..self.source_len];
        if (self.setup.format != .v1) return self.engine.start_v2(.{
            .torrent = source,
            .address = self.seed_address,
            .output_path = output_path,
            .resume_existing = resume_existing,
            .keep_discovering = dynamic,
            .dynamic_selection = dynamic,
            .seed_after_download = .{},
        });
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(source[7 .. source.len - 1], &hash, .{});
        var uri: [128]u8 = undefined;
        return self.engine.start(.{
            .magnet = try std.fmt.bufPrint(&uri, "magnet:?xt=urn:btih:{s}&x.pe=127.0.0.1:{d}", .{
                std.fmt.bytesToHex(hash, .lower),
                self.seed_address.getPort(),
            }),
            .torrent = source,
            .output_path = output_path,
            .resume_existing = resume_existing,
            .keep_discovering = dynamic,
            .dynamic_selection = dynamic,
            .seed_after_download = .{},
        });
    }

    fn wait_seeding(self: *Fixture, handle: u32) !engine_module.Snapshot {
        for (0..polls_max) |_| {
            const snapshot = try self.engine.snapshot(handle);
            if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
            if (snapshot.network.listening and snapshot.progress.phase == .seeding) return snapshot;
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

    fn hold(self: *Fixture, index: usize, mode: file_lock.Mode) !Io.File {
        var bytes: [8]u8 = undefined;
        const name = try std.fmt.bufPrint(&bytes, "out/{s}", .{names[index]});
        return file_lock.open(testing_io, self.temporary.dir, name, .{
            .mode = if (mode == .exclusive) .read_write else .read_only,
        }, mode);
    }

    fn available(self: *Fixture, index: usize, mode: file_lock.Mode) !bool {
        const file = self.hold(index, mode) catch |err| {
            if (err == error.WouldBlock) return false;
            return err;
        };
        file.close(testing_io);
        return true;
    }

    fn wait_locked(self: *Fixture, index: usize) !void {
        for (0..polls_max) |_| {
            const free = self.available(index, .shared) catch |err| switch (err) {
                error.FileNotFound => true,
                else => return err,
            };
            if (!free) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }

    fn expect_downloaded(self: *Fixture, handle: u32) !void {
        try self.wait_complete(handle);
        for (0..files_count) |index| {
            try std.testing.expect(try self.available(index, .shared));
            try std.testing.expect(!try self.available(index, .exclusive));
            const file = try self.hold(index, .shared);
            defer file.close(testing_io);
            var bytes: [piece_bytes]u8 = undefined;
            const count = try file.readPositionalAll(testing_io, &bytes, 0);
            try std.testing.expectEqual(bytes.len, count);
            try std.testing.expectEqualSlices(u8, self.file_data(index), &bytes);
        }
    }
};

fn exercise_creation_reader(setup: Setup) !void {
    var fixture: Fixture = undefined;
    try fixture.init(setup);
    defer fixture.deinit();
    creation_rival.attach(&fixture.engine.runtime.vtable, .locks_ours);
    const handle = blk: {
        defer creation_rival.leave();
        const handle = try fixture.start(false);
        try wait_phase(&fixture, handle, .transferring);
        try std.testing.expectEqual(files_count, creation_rival.met.load(.acquire));
        for (0..reader_polls) |_| {
            const snapshot = try fixture.engine.snapshot(handle);
            try std.testing.expectEqual(.transferring, snapshot.progress.phase);
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        break :blk handle;
    };
    try fixture.expect_downloaded(handle);
}

test "file sharing: a download waits for a reader that locks a file as it is created" {
    if (!file_lock.convertible) return error.SkipZigTest;
    for (setups) |setup| try exercise_creation_reader(setup);
}

fn exercise_download(setup: Setup) !void {
    var fixture: Fixture = undefined;
    try fixture.init(setup);
    defer fixture.deinit();
    try fixture.hold_downloads();
    const handle = try fixture.start(false);
    try fixture.wait_locked(files_count - 1);
    try std.testing.expectError(error.TransferNotFinished, fixture.engine.completion(handle));
    try fixture.release_downloads();
    try fixture.expect_downloaded(handle);
}

test "file sharing: a download locks its files and shares them while it seeds" {
    if (!file_lock.convertible) return error.SkipZigTest;
    for (setups) |setup| try exercise_download(setup);
}

fn exercise_repair(setup: Setup) !void {
    var fixture: Fixture = undefined;
    try fixture.init(setup);
    defer fixture.deinit();
    try fixture.write_files("out");
    const damaged: [piece_bytes]u8 = @splat('x');
    try fixture.temporary.dir.writeFile(testing_io, .{ .sub_path = "out/b", .data = &damaged });
    const reader = try fixture.hold(1, .shared);
    const handle = blk: {
        defer reader.close(testing_io);
        const handle = try fixture.start(true);
        try wait_phase(&fixture, handle, .transferring);
        for (0..reader_polls) |_| {
            const snapshot = try fixture.engine.snapshot(handle);
            try std.testing.expectEqual(.transferring, snapshot.progress.phase);
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        var bytes: [piece_bytes]u8 = undefined;
        try std.testing.expectEqual(bytes.len, try reader.readPositionalAll(testing_io, &bytes, 0));
        try std.testing.expectEqualSlices(u8, &damaged, &bytes);
        break :blk handle;
    };
    try fixture.expect_downloaded(handle);
}

fn wait_phase(fixture: *Fixture, handle: u32, phase: anytype) !void {
    for (0..polls_max) |_| {
        const snapshot = try fixture.engine.snapshot(handle);
        if (snapshot.state == .failed) return error.UnexpectedTransferFailure;
        if (snapshot.progress.phase == phase) return;
        try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
    }
    return error.Timeout;
}

test "file sharing: a repair stays in transfer until the reader of the file leaves" {
    if (!file_lock.convertible) return error.SkipZigTest;
    for (setups) |setup| try exercise_repair(setup);
}
