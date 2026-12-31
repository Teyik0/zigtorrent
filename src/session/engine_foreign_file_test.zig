const std = @import("std");
const builtin = @import("builtin");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const engine_module = @import("engine.zig");
const merkle = @import("../torrent/merkle.zig");

const Engine = engine_module.Engine;
const file_bytes_len = 16384;
const poll_ms = 2;
const polls_max = 5000;
const wanted: [file_bytes_len]u8 = @splat('a');
const unwanted: [file_bytes_len]u8 = @splat('b');
const foreign: [file_bytes_len + 1]u8 = @splat('x');

const Format = enum { v1, v2, hybrid };
const Foreign = enum { too_large, hard_link, folder };

fn write_tree(writer: *Io.Writer) !void {
    try writer.writeAll("9:file treed");
    for ([_][]const u8{ "a", "b" }, [_][]const u8{ &wanted, &unwanted }) |name, bytes| {
        const root = try merkle.root(bytes);
        try writer.print("1:{s}d0:d6:lengthi{d}e11:pieces root32:", .{ name, bytes.len });
        try writer.writeAll(&root);
        try writer.writeAll("ee");
    }
    try writer.writeAll("e");
}

const Fixture = struct {
    temporary: std.testing.TmpDir,
    engine: *Engine,
    root: [engine_module.path_bytes_max]u8 = undefined,
    root_len: usize = 0,
    torrent: [1024]u8 = undefined,
    torrent_len: usize = 0,
    magnet: [256]u8 = undefined,
    magnet_len: usize = 0,

    fn init(self: *Fixture, format: Format) !void {
        self.* = .{ .temporary = std.testing.tmpDir(.{}), .engine = undefined };
        errdefer self.temporary.cleanup();
        self.root_len = try self.temporary.dir.realPath(testing_io, &self.root);
        try self.encode(format);
        try self.temporary.dir.createDir(testing_io, "output", .default_dir);
        try self.write("output/a", &wanted);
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
        if (format != .v1) try write_tree(&writer);
        if (format != .v2) try writer.print(
            "5:filesld6:lengthi{d}e4:pathl1:aeed6:lengthi{d}e4:pathl1:beee",
            .{ file_bytes_len, file_bytes_len },
        );
        if (format != .v1) try writer.writeAll("12:meta versioni2e");
        try writer.print("4:name1:t12:piece lengthi{d}e", .{file_bytes_len});
        if (format != .v2) {
            try writer.writeAll("6:pieces40:");
            for ([_][]const u8{ &wanted, &unwanted }) |bytes| {
                var hash: [20]u8 = undefined;
                std.crypto.hash.Sha1.hash(bytes, &hash, .{});
                try writer.writeAll(&hash);
            }
        }
        try writer.writeAll("e");
        const info = writer.buffered()[info_start..];
        if (format != .v1) try writer.writeAll("12:piece layersde");
        try writer.writeAll("e");
        self.torrent_len = writer.end;
        try self.encode_magnet(format, info);
    }

    fn encode_magnet(self: *Fixture, format: Format, info: []const u8) !void {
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

    fn write(self: *Fixture, name: []const u8, bytes: []const u8) !void {
        try self.temporary.dir.writeFile(testing_io, .{ .sub_path = name, .data = bytes });
    }

    fn place(self: *Fixture, kind: Foreign) !void {
        const directory = self.temporary.dir;
        switch (kind) {
            .too_large => try self.write("output/b", &foreign),
            .hard_link => {
                try self.write("outside", foreign[0..file_bytes_len]);
                try directory.hardLink("outside", directory, "output/b", testing_io, .{});
            },
            .folder => {
                try directory.createDir(testing_io, "output/b", .default_dir);
                try self.write("output/b/kept", &foreign);
            },
        }
    }

    fn expect_untouched(self: *Fixture, kind: Foreign) !void {
        const name = if (kind == .folder) "output/b/kept" else "output/b";
        const expected = if (kind == .hard_link) foreign[0..file_bytes_len] else &foreign;
        var bytes: [foreign.len + 1]u8 = undefined;
        const actual = try self.temporary.dir.readFile(testing_io, name, &bytes);
        try std.testing.expectEqualSlices(u8, expected, actual);
    }

    fn replace(self: *Fixture, kind: Foreign) !void {
        const directory = self.temporary.dir;
        if (kind == .folder)
            try directory.deleteTree(testing_io, "output/b")
        else
            try directory.deleteFile(testing_io, "output/b");
        try self.write("output/b", &unwanted);
    }

    fn start(self: *Fixture, priorities: []const u8) !u32 {
        var path: [engine_module.path_bytes_max]u8 = undefined;
        return self.engine.start(.{
            .magnet = self.magnet[0..self.magnet_len],
            .torrent = self.torrent[0..self.torrent_len],
            .output_path = try std.fmt.bufPrint(&path, "{s}/output", .{
                self.root[0..self.root_len],
            }),
            .dynamic_selection = true,
            .resume_existing = true,
            .file_priorities = priorities,
            .seed_after_download = .{ .address = .{ .ip4 = .loopback(0) } },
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

    fn wait_selected(self: *Fixture, handle: u32) !void {
        const requested = try self.engine.set_file_priorities(handle, &.{ 4, 4 }, false);
        try self.wait_applied(handle, requested.requested_generation);
    }

    fn wait_applied(self: *Fixture, handle: u32, generation: u64) !void {
        for (0..polls_max) |_| {
            const policy = try self.engine.file_policy(handle);
            if (policy.failure) |failure| return failure;
            if (policy.applied_generation >= generation and
                try self.engine.have_piece(handle, 1)) return;
            try testing_io.sleep(.fromMilliseconds(poll_ms), .awake);
        }
        return error.Timeout;
    }
};

fn expect_refused(kind: Foreign, result: anyerror!void) !void {
    const failure = if (result) |_| return error.TestUnexpectedResult else |err| err;
    switch (kind) {
        .too_large => try std.testing.expectEqual(error.FileTooLarge, failure),
        .hard_link => try std.testing.expectEqual(error.HardLinkUnsupported, failure),
        .folder => if (failure != error.IsDir)
            try std.testing.expectEqual(error.InvalidFileKind, failure),
    }
}

fn expect_failed(fixture: *Fixture, handle: u32, kind: Foreign) !void {
    const snapshot = try fixture.engine.snapshot(handle);
    try std.testing.expectEqual(engine_module.State.failed, snapshot.state);
    if (kind == .folder and std.mem.eql(u8, snapshot.error_name, "IsDir")) return;
    const expected: []const u8 = switch (kind) {
        .too_large => "FileTooLarge",
        .hard_link => "HardLinkUnsupported",
        .folder => "InvalidFileKind",
    };
    try std.testing.expectEqualStrings(expected, snapshot.error_name);
}

fn check_foreign(format: Format, kind: Foreign) !void {
    if (kind == .hard_link and builtin.os.tag == .windows) return;
    errdefer std.debug.print("foreign file: {s} {s}\n", .{ @tagName(format), @tagName(kind) });
    var fixture: Fixture = undefined;
    try fixture.init(format);
    defer fixture.deinit();
    try fixture.place(kind);
    const first = try fixture.start(&.{ 4, 0 });
    try fixture.wait_complete(first);
    try std.testing.expect(try fixture.engine.have_piece(first, 0));
    try std.testing.expect(!try fixture.engine.have_piece(first, 1));
    try expect_refused(kind, fixture.wait_selected(first));
    try expect_failed(&fixture, first, kind);
    try std.testing.expect(!try fixture.engine.have_piece(first, 1));
    try fixture.engine.remove(first);
    try fixture.expect_untouched(kind);
    const refused = try fixture.start(&.{ 4, 4 });
    try expect_refused(kind, fixture.wait_complete(refused));
    try expect_failed(&fixture, refused, kind);
    try fixture.engine.remove(refused);
    try fixture.expect_untouched(kind);
    const second = try fixture.start(&.{ 4, 0 });
    try fixture.wait_complete(second);
    try fixture.replace(kind);
    try fixture.wait_selected(second);
    try fixture.engine.remove(second);
}

fn check_format(format: Format) !void {
    for (std.enums.values(Foreign)) |kind| try check_foreign(format, kind);
}

fn check_resumed(format: Format, kind: Foreign) !void {
    if (kind == .hard_link and builtin.os.tag == .windows) return;
    errdefer std.debug.print("resumed: {s} {s}\n", .{ @tagName(format), @tagName(kind) });
    var fixture: Fixture = undefined;
    try fixture.init(format);
    defer fixture.deinit();
    try fixture.place(kind);
    const refused = try fixture.start(&.{ 4, 4 });
    try expect_refused(kind, fixture.wait_complete(refused));
    _ = try fixture.engine.request_resume(refused);
    try expect_refused(kind, fixture.wait_complete(refused));
    try expect_failed(&fixture, refused, kind);
    try fixture.expect_untouched(kind);
    try fixture.replace(kind);
    _ = try fixture.engine.request_resume(refused);
    try fixture.wait_complete(refused);
    try std.testing.expect(try fixture.engine.have_piece(refused, 1));
    try fixture.engine.remove(refused);
}

fn check_resumed_selection(format: Format) !void {
    var fixture: Fixture = undefined;
    try fixture.init(format);
    defer fixture.deinit();
    try fixture.place(.too_large);
    const handle = try fixture.start(&.{ 4, 0 });
    try fixture.wait_complete(handle);
    try expect_refused(.too_large, fixture.wait_selected(handle));
    try expect_failed(&fixture, handle, .too_large);
    const generation = (try fixture.engine.file_policy(handle)).requested_generation;
    try fixture.replace(.too_large);
    _ = try fixture.engine.request_resume(handle);
    try fixture.wait_applied(handle, generation);
    try fixture.wait_complete(handle);
    try fixture.engine.remove(handle);
}

test "engine foreign file: resume starts a refused torrent again" {
    for (std.enums.values(Format)) |format| {
        for (std.enums.values(Foreign)) |kind| try check_resumed(format, kind);
    }
}

test "engine foreign file: resume applies a refused selection again" {
    for (std.enums.values(Format)) |format| try check_resumed_selection(format);
}

test "engine foreign file: an unselected one does not stop a v1 torrent" {
    try check_format(.v1);
}

test "engine foreign file: an unselected one does not stop a v2 torrent" {
    try check_format(.v2);
}

test "engine foreign file: an unselected one does not stop a hybrid torrent" {
    try check_format(.hybrid);
}
