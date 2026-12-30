const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const files = @import("files.zig");
const metainfo_v2 = @import("../torrent/metainfo_v2.zig");
const has_piece = @import("resume.zig").has_piece;

pub const Verified = struct {
    bits: []const u8,
    layout: union(enum) { v1: u64, v2: []const metainfo_v2.File },
    publishing: ?u32 = null,

    pub fn finished(self: Verified, index: usize, entry: files.Entry) bool {
        if (entry.length_bytes == 0) return true;
        const span = self.pieces(index, entry);
        const published = self.publishing orelse return all_verified(self.bits, span);
        if (published < span.first or published >= span.end) return all_verified(self.bits, span);
        return all_verified(self.bits, .{ .first = span.first, .end = published }) and
            all_verified(self.bits, .{ .first = published + 1, .end = span.end });
    }

    fn pieces(self: Verified, index: usize, entry: files.Entry) Span {
        switch (self.layout) {
            .v1 => |piece_length_bytes| {
                const last_bytes = entry.offset_bytes + entry.length_bytes - 1;
                return .{
                    .first = entry.offset_bytes / piece_length_bytes,
                    .end = last_bytes / piece_length_bytes + 1,
                };
            },
            .v2 => |entries| {
                const first: u64 = entries[index].piece_start;
                return .{ .first = first, .end = first + entries[index].piece_count };
            },
        }
    }
};

const Span = struct { first: u64, end: u64 };

fn all_verified(bits: []const u8, span: Span) bool {
    if (span.end > bits.len * 8) return false;
    var piece = span.first;
    while (piece < span.end and piece % 8 != 0) : (piece += 1) {
        if (!has_piece(bits, @intCast(piece))) return false;
    }
    if (piece >= span.end) return true;
    const last_byte = span.end / 8;
    if (!std.mem.allEqual(u8, bits[@intCast(piece / 8)..@intCast(last_byte)], 0xff)) return false;
    piece = last_byte * 8;
    while (piece < span.end) : (piece += 1) {
        if (!has_piece(bits, @intCast(piece))) return false;
    }
    return true;
}

pub const reader_poll_ms = 250;

pub fn settle(io: Io, storage: files.Storage, verified: Verified) !bool {
    return switch (storage) {
        .single => true,
        .multi => |workspace| files.settle_access(io, workspace, verified),
    };
}

pub fn wait_readers(io: Io) Io.Cancelable!void {
    return io.sleep(.fromMilliseconds(reader_poll_ms), .awake);
}

pub fn refused(io: Io, storage: files.Storage) bool {
    return storage == .multi and files.access_refused(io, storage.multi);
}

pub fn share(
    io: Io,
    storage: files.Storage,
    range: files.ByteRange,
    verified: Verified,
) void {
    if (storage == .multi) files.share_finished(io, storage.multi, range, verified);
}

test "verified files: a file is finished once every piece it touches is verified" {
    const entry: files.Entry = .{ .file = undefined, .offset_bytes = 10, .length_bytes = 95 };
    var bits = [_]u8{ 0x7f, 0xe0 };
    var verified: Verified = .{ .bits = &bits, .layout = .{ .v1 = 10 } };
    try std.testing.expect(verified.finished(0, entry));
    bits[1] = 0xc0;
    try std.testing.expect(!verified.finished(0, entry));
    verified.publishing = 10;
    try std.testing.expect(verified.finished(0, entry));
    bits[0] = 0x6f;
    try std.testing.expect(!verified.finished(0, entry));
    verified.publishing = 3;
    try std.testing.expect(!verified.finished(0, entry));
    const empty: files.Entry = .{ .file = undefined, .offset_bytes = 10, .length_bytes = 0 };
    try std.testing.expect(verified.finished(0, empty));
}

const testing_io = @import("../io/testing.zig").io();
const file_lock = @import("file_lock.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const test_piece_bytes = 4;
const test_content = "aaaabbbbcccc";
const test_all_verified = 0xe0;
const test_names = [_][]const u8{ "a", "b", "c" };

const test_torrent: torrent_module.Torrent = .{
    .source = "abc",
    .files = &.{
        .{ .length_bytes = 4, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 4, .path_components_start = 1, .path_components_count = 1 },
        .{ .length_bytes = 4, .path_components_start = 2, .path_components_count = 1 },
    },
    .path_components = &.{
        .{ .start = 0, .end = 1 },
        .{ .start = 1, .end = 2 },
        .{ .start = 2, .end = 3 },
    },
    .announce = .{},
    .info = .{},
    .name = .{},
    .pieces = .{},
    .length_bytes = test_content.len,
    .piece_length_bytes = test_piece_bytes,
    .info_hash = @splat(0),
    .multi_file = true,
};

const Fixture = struct {
    temporary: std.testing.TmpDir,
    memory: files.Memory,
    workspace: files.Workspace = .{},
    storage: files.Storage = undefined,
    pooled: bool,
    bits: [1]u8 = .{0},

    fn init(self: *Fixture, pooled: bool) !void {
        self.* = .{
            .temporary = std.testing.tmpDir(.{}),
            .memory = undefined,
            .pooled = pooled,
        };
        errdefer self.temporary.cleanup();
        const capacities: files.MemoryOptions = .{ .files_capacity = 8, .file_pool_size = 1 };
        self.memory = try .init(std.testing.allocator, capacities);
        errdefer self.memory.deinit(std.testing.allocator);
        try self.open_storage(false);
    }

    fn deinit(self: *Fixture) void {
        self.storage.close(testing_io);
        self.memory.deinit(std.testing.allocator);
        self.temporary.cleanup();
    }

    fn open_storage(self: *Fixture, resume_existing: bool) !void {
        var bytes: [files.path_bytes_max]u8 = undefined;
        const parent_length = try self.temporary.dir.realPath(testing_io, &bytes);
        const suffix = try std.fmt.bufPrint(bytes[parent_length..], "/out", .{});
        self.storage = try files.open(testing_io, test_torrent, .{
            .path = bytes[0 .. parent_length + suffix.len],
            .resume_existing = resume_existing,
            .memory = if (self.pooled) self.memory else null,
            .file_pool_size = if (self.pooled) 1 else 0,
        }, &self.workspace);
    }

    fn view(self: *const Fixture) Verified {
        return .{ .bits = &self.bits, .layout = .{ .v1 = test_piece_bytes } };
    }

    fn write_piece(self: *Fixture, index: u32) !void {
        const start = @as(usize, index) * test_piece_bytes;
        try self.storage.write(testing_io, test_content[start..][0..test_piece_bytes], start);
        self.bits[0] |= @as(u8, 0x80) >> @intCast(index);
        share(testing_io, self.storage, .{
            .offset_bytes = start,
            .length_bytes = test_piece_bytes,
        }, self.view());
    }

    fn write_all(self: *Fixture) !void {
        for (0..test_names.len) |index| try self.write_piece(@intCast(index));
    }

    fn settled(self: *Fixture) !bool {
        return settle(testing_io, self.storage, self.view());
    }

    fn hold(self: *Fixture, index: usize, mode: file_lock.Mode) !Io.File {
        var path: [8]u8 = undefined;
        const name = try std.fmt.bufPrint(&path, "out/{s}", .{test_names[index]});
        return file_lock.open(testing_io, self.temporary.dir, name, .{
            .mode = if (mode == .exclusive) .read_write else .read_only,
        }, mode);
    }

    fn expect_access(self: *Fixture, index: usize, mode: file_lock.Mode, free: bool) !void {
        const file = self.hold(index, mode) catch |err| {
            if (err != error.WouldBlock) return err;
            return std.testing.expect(!free);
        };
        file.close(testing_io);
        try std.testing.expect(free);
    }

    fn expect_shared(self: *Fixture, index: usize) !void {
        _ = try self.read_file(index);
        try self.expect_access(index, .shared, true);
        try self.expect_access(index, .exclusive, false);
    }

    fn read_file(self: *Fixture, index: usize) ![test_piece_bytes]u8 {
        var bytes: [test_piece_bytes]u8 = undefined;
        const start = index * test_piece_bytes;
        try std.testing.expectEqual(bytes.len, try self.storage.read(testing_io, &bytes, start));
        return bytes;
    }

    fn expect_content(self: *Fixture) !void {
        for (0..test_names.len) |index| {
            const expected = test_content[index * test_piece_bytes ..][0..test_piece_bytes];
            try std.testing.expectEqualStrings(expected, &try self.read_file(index));
        }
    }
};

fn exercise_sharing(pooled: bool) !void {
    var fixture: Fixture = undefined;
    try fixture.init(pooled);
    defer fixture.deinit();
    try fixture.storage.write(testing_io, "a", 0);
    try fixture.expect_access(0, .shared, false);
    try fixture.write_piece(0);
    try fixture.expect_shared(0);
    try fixture.storage.write(testing_io, "b", test_piece_bytes);
    try fixture.expect_access(1, .shared, false);
    try fixture.write_piece(1);
    try fixture.write_piece(2);
    try std.testing.expect(try fixture.settled());
    try fixture.storage.sync(testing_io);
    for (0..test_names.len) |index| try fixture.expect_shared(index);
    try fixture.expect_content();
}

test "verified files: each file is shared once complete and stays exclusive before" {
    if (!file_lock.convertible) return error.SkipZigTest;
    try exercise_sharing(false);
    try exercise_sharing(true);
}

fn exercise_repair(pooled: bool) !void {
    var fixture: Fixture = undefined;
    try fixture.init(pooled);
    defer fixture.deinit();
    try fixture.write_all();
    try fixture.expect_content();
    const reader = try fixture.hold(1, .shared);
    fixture.bits[0] = 0xa0;
    for (0..3) |_| {
        try std.testing.expect(!try fixture.settled());
        try std.testing.expect(refused(testing_io, fixture.storage));
        try std.testing.expectError(
            error.WouldBlock,
            fixture.storage.write(testing_io, "XXXX", test_piece_bytes),
        );
        try std.testing.expectEqualStrings("bbbb", &try fixture.read_file(1));
    }
    reader.close(testing_io);
    try std.testing.expect(try fixture.settled());
    try std.testing.expect(!refused(testing_io, fixture.storage));
    try fixture.storage.write(testing_io, "XX", test_piece_bytes);
    try fixture.expect_access(1, .shared, false);
    try fixture.write_piece(1);
    for (0..test_names.len) |index| try fixture.expect_shared(index);
    try fixture.expect_content();
}

test "verified files: a repair waits for the readers of a complete file" {
    if (!file_lock.convertible) return error.SkipZigTest;
    try exercise_repair(false);
    try exercise_repair(true);
}

fn exercise_hard_link(pooled: bool) !void {
    var fixture: Fixture = undefined;
    try fixture.init(pooled);
    defer fixture.deinit();
    try fixture.write_all();
    const directory = fixture.temporary.dir;
    try directory.hardLink("out/b", directory, "library", testing_io, .{});
    for (0..2) |_| try fixture.expect_content();
    try std.testing.expect(try fixture.settled());
    try fixture.storage.sync(testing_io);
    fixture.bits[0] = 0xa0;
    try std.testing.expectError(error.HardLinkUnsupported, fixture.settled());
    try std.testing.expectError(
        error.HardLinkUnsupported,
        fixture.storage.write(testing_io, "XXXX", test_piece_bytes),
    );
    var bytes: [8]u8 = undefined;
    try std.testing.expectEqualStrings(
        "bbbb",
        try directory.readFile(testing_io, "library", &bytes),
    );
    try fixture.expect_content();
}

test "verified files: a linked complete file keeps serving and refuses every repair" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try exercise_hard_link(false);
    try exercise_hard_link(true);
}

fn exercise_resume(pooled: bool) !void {
    var fixture: Fixture = undefined;
    try fixture.init(pooled);
    defer fixture.deinit();
    try fixture.write_all();
    fixture.storage.close(testing_io);
    const reader = fixture.hold(1, .shared) catch |err| {
        try fixture.open_storage(true);
        return err;
    };
    fixture.open_storage(true) catch |err| {
        reader.close(testing_io);
        return err;
    };
    fixture.bits[0] = 0xa0;
    try std.testing.expect(!try fixture.settled());
    try fixture.expect_content();
    fixture.bits[0] = test_all_verified;
    try std.testing.expect(try fixture.settled());
    fixture.bits[0] = 0xa0;
    try std.testing.expect(!try fixture.settled());
    reader.close(testing_io);
    try std.testing.expect(try fixture.settled());
    try fixture.write_piece(1);
    try fixture.expect_content();
}

test "verified files: storage reopens under a reader and claims the file once it leaves" {
    if (!file_lock.convertible) return error.SkipZigTest;
    try exercise_resume(false);
    try exercise_resume(true);
}

fn write_while_stopped(fixture: *Fixture) !void {
    testing_io.sleep(.fromSeconds(60), .awake) catch testing_io.recancel();
    try fixture.write_piece(1);
}

test "verified files: a stop order given before a write closes no other file" {
    var fixture: Fixture = undefined;
    try fixture.init(true);
    defer fixture.deinit();
    try fixture.write_piece(0);
    const open_index = fixture.workspace.pool_slots[0];
    var writing = try testing_io.concurrent(write_while_stopped, .{&fixture});
    try std.testing.expectError(error.Canceled, writing.cancel(testing_io));
    try std.testing.expectEqual(1, fixture.workspace.pool_count);
    try std.testing.expectEqual(open_index, fixture.workspace.pool_slots[0]);
    try fixture.write_all();
    try std.testing.expect(try fixture.settled());
}
