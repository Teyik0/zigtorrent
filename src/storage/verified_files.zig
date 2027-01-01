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

    pub fn interior_finished(
        self: Verified,
        index: usize,
        entry: files.Entry,
        interior: files.Interior,
    ) bool {
        const piece_length_bytes = switch (self.layout) {
            .v1 => |value| value,
            .v2 => return self.finished(index, entry),
        };
        const pieces_end = interior.end_bytes / piece_length_bytes;
        const last = interior.end_bytes == interior.total_bytes and
            interior.end_bytes % piece_length_bytes != 0;
        const span: Span = .{
            .first = (interior.start_bytes + piece_length_bytes - 1) / piece_length_bytes,
            .end = pieces_end + @intFromBool(last),
        };
        return span.first >= span.end or all_verified(self.bits, span);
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

pub fn take_refused(storage: files.Storage) ?u32 {
    if (storage == .single) return null;
    defer storage.multi.linked_refused = null;
    return storage.multi.linked_refused;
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
const creation_rival = @import("testing/creation_rival.zig");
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
    piece_bytes: u32 = test_piece_bytes,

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
        var torrent = test_torrent;
        torrent.piece_length_bytes = self.piece_bytes;
        self.storage = try files.open(testing_io, torrent, .{
            .path = bytes[0 .. parent_length + suffix.len],
            .resume_existing = resume_existing,
            .memory = if (self.pooled) self.memory else null,
            .file_pool_size = if (self.pooled) 1 else 0,
        }, &self.workspace);
    }

    fn view(self: *const Fixture) Verified {
        return .{ .bits = &self.bits, .layout = .{ .v1 = self.piece_bytes } };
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

fn exercise_linked_start(pooled: bool) !void {
    var fixture: Fixture = undefined;
    try fixture.init(pooled);
    defer fixture.deinit();
    try fixture.write_all();
    const directory = fixture.temporary.dir;
    try directory.hardLink("out/b", directory, "library", testing_io, .{});
    fixture.storage.close(testing_io);
    try fixture.open_storage(true);
    const before = try directory.statFile(testing_io, "library", .{});
    try fixture.expect_content();
    try std.testing.expect(try fixture.settled());
    try fixture.storage.sync(testing_io);
    fixture.storage.close(testing_io);
    try fixture.open_storage(true);
    fixture.bits[0] = 0xa0;
    try std.testing.expectError(error.HardLinkUnsupported, fixture.settled());
    try std.testing.expectError(
        error.HardLinkUnsupported,
        fixture.storage.write(testing_io, "XXXX", test_piece_bytes),
    );
    const after = try directory.statFile(testing_io, "library", .{});
    try std.testing.expectEqual(before.mtime.nanoseconds, after.mtime.nanoseconds);
    try fixture.expect_content();
    try fixture.storage.write(testing_io, "aaaa", 0);
    if (!pooled) return;
    try directory.deleteFile(testing_io, "library");
    try std.testing.expect(try fixture.settled());
    try fixture.write_piece(1);
    try fixture.expect_content();
}

test "verified files: a linked file opens read-only and only its repair is refused" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try exercise_linked_start(false);
    try exercise_linked_start(true);
}

test "verified files: a linked file replaced while the pool had it closed is refused" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var fixture: Fixture = undefined;
    try fixture.init(true);
    defer fixture.deinit();
    try fixture.write_all();
    const directory = fixture.temporary.dir;
    try directory.hardLink("out/b", directory, "library", testing_io, .{});
    fixture.storage.close(testing_io);
    try fixture.open_storage(true);
    try fixture.expect_content();
    _ = try fixture.read_file(0);
    try directory.writeFile(testing_io, .{ .sub_path = "new", .data = "bbbb" });
    try directory.rename("new", directory, "out/b", testing_io);
    try std.testing.expectError(error.SourceChanged, fixture.read_file(1));
    try directory.hardLink("out/b", directory, "other", testing_io, .{});
    try std.testing.expectError(error.SourceChanged, fixture.read_file(1));
    try directory.rename("library", directory, "out/b", testing_io);
    try fixture.expect_content();
}

fn expect_stored(directory: Io.Dir, name: []const u8, expected: []const u8) !void {
    var bytes: [test_content.len]u8 = undefined;
    try std.testing.expectEqualStrings(
        expected,
        try directory.readFile(testing_io, name, &bytes),
    );
}

fn exercise_linked_middle(pooled: bool, damaged: bool) !void {
    var fixture: Fixture = undefined;
    try fixture.init(pooled);
    defer fixture.deinit();
    try fixture.write_all();
    const directory = fixture.temporary.dir;
    const content = if (damaged) "bbXb" else "bbbb";
    try directory.writeFile(testing_io, .{ .sub_path = "out/a", .data = "...." });
    try directory.writeFile(testing_io, .{ .sub_path = "out/b", .data = content });
    try directory.writeFile(testing_io, .{ .sub_path = "out/c", .data = "...." });
    try directory.hardLink("out/b", directory, "library", testing_io, .{});
    fixture.storage.close(testing_io);
    fixture.piece_bytes = test_content.len;
    fixture.bits[0] = 0;
    try fixture.open_storage(true);
    const before = try directory.statFile(testing_io, "library", .{});
    try std.testing.expect(try fixture.settled());
    const piece: files.ByteRange = .{ .offset_bytes = 0, .length_bytes = test_content.len };
    try std.testing.expect(fixture.storage.holds_piece(piece));
    const compared = fixture.storage.compare_linked(testing_io, .contiguous(test_content), 0);
    if (damaged) {
        try std.testing.expectError(error.HardLinkUnsupported, compared);
        try std.testing.expectEqual(@as(?u32, 1), take_refused(fixture.storage));
        try expect_stored(directory, "out/a", "....");
        try expect_stored(directory, "out/c", "....");
        const middle = fixture.storage.write(testing_io, "bbbb", test_piece_bytes);
        try std.testing.expectError(error.HardLinkUnsupported, middle);
    } else {
        try compared;
        try fixture.storage.write(testing_io, test_content, 0);
        try fixture.expect_content();
        fixture.bits[0] = 0x80;
        try std.testing.expect(try fixture.settled());
        try std.testing.expect(!fixture.storage.holds_piece(piece));
    }
    const after = try directory.statFile(testing_io, "library", .{});
    try std.testing.expectEqual(before.mtime.nanoseconds, after.mtime.nanoseconds);
    try expect_stored(directory, "library", content);
}

test "verified files: a piece around a linked file is compared with it and never written" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    for ([_]bool{ false, true }) |pooled| {
        for ([_]bool{ false, true }) |damaged| try exercise_linked_middle(pooled, damaged);
    }
}

test "verified files: only pieces shared with another file may be missing around a link" {
    var bits = [_]u8{0x20};
    const verified: Verified = .{ .bits = &bits, .layout = .{ .v1 = 4 } };
    const entry: files.Entry = .{ .file = undefined, .offset_bytes = 6, .length_bytes = 7 };
    const middle: files.Interior = .{ .start_bytes = 6, .end_bytes = 13, .total_bytes = 20 };
    try std.testing.expect(verified.interior_finished(0, entry, middle));
    bits[0] = 0;
    try std.testing.expect(!verified.interior_finished(0, entry, middle));
    bits[0] = 0x20;
    const last: files.Interior = .{ .start_bytes = 6, .end_bytes = 13, .total_bytes = 13 };
    try std.testing.expect(!verified.interior_finished(0, entry, last));
    bits[0] = 0x30;
    try std.testing.expect(verified.interior_finished(0, entry, last));
    const small: files.Interior = .{ .start_bytes = 5, .end_bytes = 7, .total_bytes = 13 };
    try std.testing.expect(verified.interior_finished(0, entry, small));
}

fn exercise_linked_single(dynamic_selection: bool) !void {
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const directory = temporary.dir;
    var bytes: [files.path_bytes_max]u8 = undefined;
    const parent_length = try directory.realPath(testing_io, &bytes);
    const suffix = try std.fmt.bufPrint(bytes[parent_length..], "/a", .{});
    var torrent = test_torrent;
    torrent.files = test_torrent.files[0..1];
    torrent.length_bytes = test_piece_bytes;
    torrent.multi_file = false;
    const options: files.Options = .{
        .path = bytes[0 .. parent_length + suffix.len],
        .resume_existing = true,
        .dynamic_selection = dynamic_selection,
        .allocation = .allocate,
    };
    try directory.writeFile(testing_io, .{ .sub_path = "library", .data = "aaaa" });
    try directory.hardLink("library", directory, "a", testing_io, .{});
    var workspace: files.Workspace = .{};
    const storage = try files.open(testing_io, torrent, options, &workspace);
    {
        defer storage.close(testing_io);
        var content: [test_piece_bytes]u8 = undefined;
        try std.testing.expectEqual(content.len, try storage.read(testing_io, &content, 0));
        try std.testing.expectEqualStrings("aaaa", &content);
        const missing: Verified = .{ .bits = &.{0}, .layout = .{ .v1 = test_piece_bytes } };
        const refusal = settle(testing_io, storage, missing);
        try std.testing.expectError(error.HardLinkUnsupported, refusal);
        const verified: Verified = .{ .bits = &.{0x80}, .layout = .{ .v1 = test_piece_bytes } };
        try std.testing.expect(try settle(testing_io, storage, verified));
        const written = storage.write(testing_io, "XXXX", 0);
        try std.testing.expectError(error.HardLinkUnsupported, written);
    }
    try directory.writeFile(testing_io, .{ .sub_path = "library", .data = "aaa" });
    const short = files.open(testing_io, torrent, options, &workspace);
    try std.testing.expectError(error.HardLinkUnsupported, short);
    var kept: [8]u8 = undefined;
    const library = try directory.readFile(testing_io, "library", &kept);
    try std.testing.expectEqualStrings("aaa", library);
}

test "verified files: a linked single file is served and never repaired" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    try exercise_linked_single(false);
    try exercise_linked_single(true);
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

const single_torrent: torrent_module.Torrent = single: {
    var torrent = test_torrent;
    torrent.files = &.{.{
        .length_bytes = test_content.len,
        .path_components_start = 0,
        .path_components_count = 1,
    }};
    torrent.multi_file = false;
    break :single torrent;
};

fn open_beside_rival(
    fixture: *Fixture,
    torrent: torrent_module.Torrent,
    conduct: creation_rival.Conduct,
    resume_existing: bool,
) !files.Storage {
    var vtable = testing_io.vtable.*;
    creation_rival.attach(&vtable, conduct);
    var bytes: [files.path_bytes_max]u8 = undefined;
    const parent_length = try fixture.temporary.dir.realPath(testing_io, &bytes);
    const suffix = try std.fmt.bufPrint(bytes[parent_length..], "/rival", .{});
    return files.open(.{ .userdata = testing_io.userdata, .vtable = &vtable }, torrent, .{
        .path = bytes[0 .. parent_length + suffix.len],
        .resume_existing = resume_existing,
    }, &fixture.workspace);
}

fn expect_single_waits(fixture: *Fixture, reader: ?Io.File) !void {
    fixture.storage = try open_beside_rival(
        fixture,
        single_torrent,
        .locks_ours,
        reader != null,
    );
    try std.testing.expect(!try fixture.settled());
    const early = fixture.storage.write(testing_io, test_content, 0);
    try std.testing.expectError(error.WouldBlock, early);
    creation_rival.leave();
    if (reader) |file| file.close(testing_io);
    try std.testing.expect(try fixture.settled());
    try fixture.storage.write(testing_io, test_content, 0);
    var bytes: [test_content.len]u8 = undefined;
    try std.testing.expectEqual(bytes.len, try fixture.storage.read(testing_io, &bytes, 0));
    try std.testing.expectEqualStrings(test_content, &bytes);
}

test "verified files: a single file, new or existing, waits for its reader" {
    if (!file_lock.convertible) return error.SkipZigTest;
    for ([_]bool{ false, true }) |exists| {
        var fixture: Fixture = undefined;
        try fixture.init(false);
        defer fixture.deinit();
        fixture.storage.close(testing_io);
        const directory = fixture.temporary.dir;
        if (exists) try directory.writeFile(testing_io, .{ .sub_path = "rival", .data = "" });
        const reader = if (exists)
            try file_lock.open(testing_io, directory, "rival", .{}, .shared)
        else
            null;
        try expect_single_waits(&fixture, reader);
    }
}

test "verified files: a file that another program creates first is refused and kept" {
    const Case = struct {
        torrent: torrent_module.Torrent,
        name: []const u8,
        resume_existing: bool,
    };
    const cases = [_]Case{
        .{ .torrent = single_torrent, .name = "rival", .resume_existing = false },
        .{ .torrent = test_torrent, .name = "rival/a", .resume_existing = false },
        .{ .torrent = test_torrent, .name = "rival/a", .resume_existing = true },
    };
    for (cases) |case| {
        var fixture: Fixture = undefined;
        try fixture.init(false);
        defer fixture.deinit();
        fixture.storage.close(testing_io);
        defer fixture.storage = .{ .multi = &fixture.workspace };
        try std.testing.expectError(
            error.PathAlreadyExists,
            open_beside_rival(&fixture, case.torrent, .creates_first, case.resume_existing),
        );
        var bytes: [16]u8 = undefined;
        const kept = try fixture.temporary.dir.readFile(testing_io, case.name, &bytes);
        try std.testing.expectEqualStrings(creation_rival.foreign_bytes, kept);
    }
}
