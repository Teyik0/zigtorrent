const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const files = @import("files.zig");
const reselection = @import("reselection.zig");
const stage_module = @import("piece_stage.zig");
const part_file = @import("part_file.zig");
const metainfo = @import("../torrent/metainfo.zig");
const Span = @import("../bencode.zig").Span;

const piece_bytes = 65536;
const a_bytes = 150000;
const c_bytes = 100000;
const total_bytes = a_bytes + c_bytes;
const piece_count = (total_bytes + piece_bytes - 1) / piece_bytes;
const hash_bytes = 20;
const strings_start = piece_count * hash_bytes;
const source_bytes = strings_start + 7;
const verified_mask = 0xf0;
const old_timestamp: Io.Timestamp = .{
    .nanoseconds = @as(i96, 1_700_000_000) * std.time.ns_per_s,
};

const Fixture = struct {
    content: []u8 = &.{},
    source: [source_bytes]u8 = undefined,
    entries: [3]metainfo.File = .{
        .{ .length_bytes = a_bytes, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 0, .path_components_start = 1, .path_components_count = 1 },
        .{ .length_bytes = c_bytes, .path_components_start = 2, .path_components_count = 1 },
    },
    paths: [3]Span = .{
        .{ .start = strings_start, .end = strings_start + 1 },
        .{ .start = strings_start + 1, .end = strings_start + 6 },
        .{ .start = strings_start + 6, .end = source_bytes },
    },

    fn init(self: *Fixture) !void {
        self.content = try std.testing.allocator.alloc(u8, total_bytes);
        errdefer std.testing.allocator.free(self.content);
        fill_pattern(self.content);
        var index: usize = 0;
        while (index < piece_count) : (index += 1) {
            const start = index * piece_bytes;
            const end = @min(start + piece_bytes, total_bytes);
            std.crypto.hash.Sha1.hash(
                self.content[start..end],
                self.source[index * hash_bytes ..][0..hash_bytes],
                .{},
            );
        }
        @memcpy(self.source[strings_start..], "aemptyc");
    }

    fn deinit(self: *Fixture) void {
        std.testing.allocator.free(self.content);
    }

    fn torrent(self: *Fixture) metainfo.Torrent {
        return .{
            .source = &self.source,
            .files = &self.entries,
            .path_components = &self.paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = 0, .end = strings_start },
            .length_bytes = total_bytes,
            .piece_length_bytes = piece_bytes,
            .info_hash = @splat(7),
            .multi_file = true,
        };
    }
};

fn fill_pattern(bytes: []u8) void {
    var state: u32 = 0x9152_3a7c;
    for (bytes) |*byte| {
        state = state *% 1664525 +% 1013904223;
        byte.* = @truncate(state >> 24);
    }
}

const TestBuffers = struct {
    bytes: [piece_bytes]u8 = undefined,
    stage: stage_module.Workspace = undefined,
    verified: [1]u8 = .{verified_mask},

    fn buffers(self: *TestBuffers) reselection.Buffers {
        return .{ .verified = &self.verified, .piece = &self.bytes, .stage = &self.stage };
    }
};

pub const WriteSpy = struct {
    var base: Io = undefined;
    var watched: Io.VTable = undefined;
    var store_handle: ?Io.File.Handle = null;
    var refused_handle: ?Io.File.Handle = null;
    var refusal: Io.File.ReadPositionalError = error.InputOutput;
    var room_bytes: ?u64 = null;
    var room_failure: Io.File.WritePositionalError = error.NoSpaceLeft;
    pub var store_bytes: u64 = 0;
    pub var file_bytes: u64 = 0;

    pub fn observe(io: Io) Io {
        base = io;
        store_bytes = 0;
        file_bytes = 0;
        store_handle = null;
        refused_handle = null;
        room_bytes = null;
        watched = io.vtable.*;
        watched.fileWritePositional = write;
        watched.fileReadPositional = read;
        return .{ .userdata = io.userdata, .vtable = &watched };
    }

    fn track_store(handle: Io.File.Handle) void {
        store_handle = handle;
    }

    fn refuse_reads(handle: Io.File.Handle, failure: Io.File.ReadPositionalError) void {
        refused_handle = handle;
        refusal = failure;
    }

    fn allow_reads() void {
        refused_handle = null;
    }

    fn limit_room(bytes: u64, failure: Io.File.WritePositionalError) void {
        room_bytes = bytes;
        room_failure = failure;
    }

    fn free_room() void {
        room_bytes = null;
    }

    fn write(
        _: ?*anyopaque,
        file: Io.File,
        header: []const u8,
        data: []const []const u8,
        splat: usize,
        offset: u64,
    ) Io.File.WritePositionalError!usize {
        if (room_bytes == 0) return room_failure;
        const count = try base.vtable.fileWritePositional(
            base.userdata,
            file,
            header,
            data,
            splat,
            offset,
        );
        if (room_bytes) |left| room_bytes = left -| count;
        if (file.handle == store_handle) store_bytes += count else file_bytes += count;
        return count;
    }

    fn read(
        _: ?*anyopaque,
        file: Io.File,
        data: []const []u8,
        offset_bytes: u64,
    ) Io.File.ReadPositionalError!usize {
        if (file.handle == refused_handle) return refusal;
        return base.vtable.fileReadPositional(base.userdata, file, data, offset_bytes);
    }
};

const Store = enum { sidecar, part };

const Case = struct {
    temporary: std.testing.TmpDir = undefined,
    fixture: Fixture = .{},
    memory: files.Memory = .{},
    buffers: *TestBuffers = undefined,
    store: Store = .sidecar,
    workspace: files.Workspace = .{},

    fn init(self: *Case, store: Store) !void {
        self.store = store;
        self.fixture = .{};
        try self.fixture.init();
        errdefer self.fixture.deinit();
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        if (store == .part)
            self.memory = try files.Memory.init(std.testing.allocator, .{
                .files_capacity = 64,
                .pieces_capacity = 16,
            });
        errdefer if (store == .part) self.memory.deinit(std.testing.allocator);
        self.buffers = try std.testing.allocator.create(TestBuffers);
        in_place.assign_defaults(TestBuffers, self.buffers);
    }

    fn deinit(self: *Case) void {
        std.testing.allocator.destroy(self.buffers);
        if (self.store == .part) self.memory.deinit(std.testing.allocator);
        self.fixture.deinit();
        self.temporary.cleanup();
    }

    fn open(self: *Case, selected: u64) !files.Storage {
        var path: [files.path_bytes_max]u8 = undefined;
        const tuning: files.Tuning = .{
            .memory = if (self.store == .part) self.memory else null,
            .use_part_file = self.store == .part,
        };
        return files.open(testing_io, self.fixture.torrent(), tuning.apply(true, .{
            .path = try output_path(self.temporary.dir, &path),
            .selected_files = selected,
            .dynamic_selection = true,
            .resume_existing = true,
        }), &self.workspace);
    }

    fn store_handle(self: *Case) !Io.File.Handle {
        if (self.workspace.part) |part| return part.file.handle;
        if (self.workspace.sidecar) |sidecar| return sidecar.handle;
        return error.TestUnexpectedResult;
    }

    fn write_all(self: *Case, storage: files.Storage) !void {
        try storage.write(testing_io, self.fixture.content, 0);
    }

    fn reselect(self: *Case, io: Io, storage: files.Storage, selected: u64) !reselection.Report {
        return reselection.reselect(
            io,
            storage,
            self.fixture.torrent(),
            selected,
            self.buffers.buffers(),
            .{ .deadline_ms = deadline() },
        );
    }

    fn track(self: *Case) !void {
        WriteSpy.track_store(try self.store_handle());
    }
};

fn output_path(dir: Io.Dir, buffer: []u8) ![]const u8 {
    var parent: [files.path_bytes_max]u8 = undefined;
    const length = try dir.realPath(testing_io, &parent);
    return std.fmt.bufPrint(buffer, "{s}/output", .{parent[0..length]});
}

fn deadline() i64 {
    return Io.Clock.awake.now(testing_io).toMilliseconds() + 60000;
}

fn mtime_ns(dir: Io.Dir, name: []const u8) !i96 {
    return (try dir.statFile(testing_io, name, .{})).mtime.nanoseconds;
}

fn set_old_mtime(file: Io.File) !void {
    try file.setTimestamps(testing_io, .{ .modify_timestamp = .{ .new = old_timestamp } });
}

fn expect_file_bytes(dir: Io.Dir, name: []const u8, expected: []const u8) !void {
    const file = try dir.openFile(testing_io, name, .{});
    defer file.close(testing_io);
    const bytes = try std.testing.allocator.alloc(u8, expected.len);
    defer std.testing.allocator.free(bytes);
    const length = try file.readPositionalAll(testing_io, bytes, 0);
    try std.testing.expectEqual(expected.len, length);
    try std.testing.expectEqualSlices(u8, expected, bytes);
}

fn expect_storage(case: *Case, storage: files.Storage) !void {
    const bytes = try std.testing.allocator.alloc(u8, total_bytes);
    defer std.testing.allocator.free(bytes);
    const length = try storage.read(testing_io, bytes, 0);
    try std.testing.expectEqual(@as(usize, total_bytes), length);
    try std.testing.expectEqualSlices(u8, case.fixture.content, bytes);
}

fn damage_byte(dir: Io.Dir, name: []const u8, offset: u64) !void {
    const file = try dir.openFile(testing_io, name, .{ .mode = .read_write });
    defer file.close(testing_io);
    var byte: [1]u8 = undefined;
    _ = try file.readPositionalAll(testing_io, &byte, offset);
    byte[0] ^= 0xff;
    try file.writePositionalAll(testing_io, &byte, offset);
}

fn truncate_file(dir: Io.Dir, name: []const u8, length_bytes: u64) !void {
    const file = try dir.openFile(testing_io, name, .{ .mode = .read_write });
    defer file.close(testing_io);
    try file.setLength(testing_io, length_bytes);
}

test "reselect write: selecting a complete file again writes no bytes and keeps mtimes" {
    for ([_]Store{ .sidecar, .part }) |store| {
        var case: Case = .{};
        try case.init(store);
        defer case.deinit();
        const storage = try case.open(5);
        defer storage.close(testing_io);
        try case.write_all(storage);
        case.buffers.verified[0] = verified_mask;
        try set_old_mtime(case.workspace.entries[0].file);
        try set_old_mtime(case.workspace.entries[2].file);
        const a_before = try mtime_ns(case.temporary.dir, "output/a");
        const c_before = try mtime_ns(case.temporary.dir, "output/c");
        const observed = WriteSpy.observe(testing_io);
        try case.track();
        _ = try case.reselect(observed, storage, 4);
        _ = try case.reselect(observed, storage, 5);
        try std.testing.expectEqual(@as(u64, 0), WriteSpy.file_bytes);
        try std.testing.expectEqual(a_before, try mtime_ns(case.temporary.dir, "output/a"));
        try std.testing.expectEqual(c_before, try mtime_ns(case.temporary.dir, "output/c"));
        try std.testing.expectEqual(@as(u8, verified_mask), case.buffers.verified[0]);
        try expect_storage(&case, storage);
    }
}

test "reselect write: selecting a complete file again after reopen writes no bytes" {
    for ([_]Store{ .sidecar, .part }) |store| {
        var case: Case = .{};
        try case.init(store);
        defer case.deinit();
        var a_before: i96 = 0;
        var c_before: i96 = 0;
        {
            const storage = try case.open(5);
            defer storage.close(testing_io);
            try case.write_all(storage);
            case.buffers.verified[0] = verified_mask;
            try set_old_mtime(case.workspace.entries[0].file);
            try set_old_mtime(case.workspace.entries[2].file);
            a_before = try mtime_ns(case.temporary.dir, "output/a");
            c_before = try mtime_ns(case.temporary.dir, "output/c");
            _ = try case.reselect(testing_io, storage, 4);
        }
        const storage = try case.open(4);
        defer storage.close(testing_io);
        const observed = WriteSpy.observe(testing_io);
        try case.track();
        _ = try case.reselect(observed, storage, 5);
        try std.testing.expectEqual(@as(u64, 0), WriteSpy.file_bytes);
        try std.testing.expectEqual(a_before, try mtime_ns(case.temporary.dir, "output/a"));
        try std.testing.expectEqual(c_before, try mtime_ns(case.temporary.dir, "output/c"));
        try std.testing.expectEqual(@as(u8, verified_mask), case.buffers.verified[0]);
        try expect_storage(&case, storage);
    }
}

test "reselect write: selecting a file never on disk writes only its length" {
    for ([_]Store{ .sidecar, .part }) |store| {
        var case: Case = .{};
        try case.init(store);
        defer case.deinit();
        const storage = try case.open(4);
        defer storage.close(testing_io);
        try case.write_all(storage);
        case.buffers.verified[0] = verified_mask;
        try set_old_mtime(case.workspace.entries[2].file);
        const c_before = try mtime_ns(case.temporary.dir, "output/c");
        const observed = WriteSpy.observe(testing_io);
        try case.track();
        _ = try case.reselect(observed, storage, 5);
        try std.testing.expectEqual(@as(u64, a_bytes), WriteSpy.file_bytes);
        try std.testing.expectEqual(c_before, try mtime_ns(case.temporary.dir, "output/c"));
        try expect_file_bytes(case.temporary.dir, "output/a", case.fixture.content[0..a_bytes]);
    }
}

test "reselect write: one damaged piece rewrites only that piece" {
    for ([_]Store{ .sidecar, .part }) |store| {
        var case: Case = .{};
        try case.init(store);
        defer case.deinit();
        const storage = try case.open(5);
        defer storage.close(testing_io);
        try case.write_all(storage);
        case.buffers.verified[0] = verified_mask;
        _ = try case.reselect(testing_io, storage, 4);
        try damage_byte(case.temporary.dir, "output/a", piece_bytes + 100);
        const observed = WriteSpy.observe(testing_io);
        try case.track();
        _ = try case.reselect(observed, storage, 5);
        try std.testing.expectEqual(@as(u64, piece_bytes), WriteSpy.file_bytes);
        try expect_file_bytes(case.temporary.dir, "output/a", case.fixture.content[0..a_bytes]);
    }
}

test "reselect write: a short file rewrites only its missing bytes" {
    for ([_]Store{ .sidecar, .part }) |store| {
        var case: Case = .{};
        try case.init(store);
        defer case.deinit();
        const storage = try case.open(5);
        defer storage.close(testing_io);
        try case.write_all(storage);
        case.buffers.verified[0] = verified_mask;
        _ = try case.reselect(testing_io, storage, 4);
        try truncate_file(case.temporary.dir, "output/a", 70000);
        const observed = WriteSpy.observe(testing_io);
        try case.track();
        _ = try case.reselect(observed, storage, 5);
        try std.testing.expectEqual(@as(u64, a_bytes - piece_bytes), WriteSpy.file_bytes);
        try expect_file_bytes(case.temporary.dir, "output/a", case.fixture.content[0..a_bytes]);
    }
}

test "reselect write: a deleted unselected file is rewritten whole" {
    for ([_]Store{ .sidecar, .part }) |store| {
        var case: Case = .{};
        try case.init(store);
        defer case.deinit();
        {
            const storage = try case.open(5);
            defer storage.close(testing_io);
            try case.write_all(storage);
            case.buffers.verified[0] = verified_mask;
            _ = try case.reselect(testing_io, storage, 4);
        }
        const storage = try case.open(4);
        defer storage.close(testing_io);
        try case.temporary.dir.deleteFile(testing_io, "output/a");
        const observed = WriteSpy.observe(testing_io);
        try case.track();
        _ = try case.reselect(observed, storage, 5);
        try std.testing.expectEqual(@as(u64, a_bytes), WriteSpy.file_bytes);
        try expect_file_bytes(case.temporary.dir, "output/a", case.fixture.content[0..a_bytes]);
    }
}

test "reselect write: unreadable old file bytes are overwritten" {
    for ([_]Store{ .sidecar, .part }) |store| {
        var case: Case = .{};
        try case.init(store);
        defer case.deinit();
        const storage = try case.open(5);
        defer storage.close(testing_io);
        try case.write_all(storage);
        case.buffers.verified[0] = verified_mask;
        _ = try case.reselect(testing_io, storage, 4);
        const a_handle = case.workspace.entries[0].file.handle;
        const observed = WriteSpy.observe(testing_io);
        try case.track();
        WriteSpy.refuse_reads(a_handle, error.InputOutput);
        _ = try case.reselect(observed, storage, 5);
        WriteSpy.allow_reads();
        try std.testing.expectEqual(@as(u64, a_bytes), WriteSpy.file_bytes);
        try expect_file_bytes(case.temporary.dir, "output/a", case.fixture.content[0..a_bytes]);
    }
}

test "reselect write: canceled read of old file bytes keeps the file unselected" {
    for ([_]Store{ .sidecar, .part }) |store| {
        var case: Case = .{};
        try case.init(store);
        defer case.deinit();
        const storage = try case.open(5);
        defer storage.close(testing_io);
        try case.write_all(storage);
        case.buffers.verified[0] = verified_mask;
        _ = try case.reselect(testing_io, storage, 4);
        const a_handle = case.workspace.entries[0].file.handle;
        const observed = WriteSpy.observe(testing_io);
        try case.track();
        WriteSpy.refuse_reads(a_handle, error.Canceled);
        const result = case.reselect(observed, storage, 5);
        WriteSpy.allow_reads();
        try std.testing.expectError(error.Canceled, result);
        try std.testing.expect(!case.workspace.active_entries()[0].selected);
        try expect_storage(&case, storage);
    }
}

fn expect_store_gone(case: *Case) !void {
    const torrent = case.fixture.torrent();
    const part_name = part_file.name(torrent.info_hash);
    const name: []const u8 = if (case.store == .part) &part_name else files.sidecar_name;
    var path: [files.path_bytes_max]u8 = undefined;
    const sub_path = try std.fmt.bufPrint(&path, "output/{s}", .{name});
    try std.testing.expectError(
        error.FileNotFound,
        case.temporary.dir.statFile(testing_io, sub_path, .{}),
    );
}

test "reselect write: a failed clear gives its room back and keeps the selection" {
    for ([_]Store{ .sidecar, .part }) |store| {
        for ([_]Io.File.WritePositionalError{ error.NoSpaceLeft, error.Canceled }) |failure| {
            var case: Case = .{};
            try case.init(store);
            defer case.deinit();
            const storage = try case.open(5);
            defer storage.close(testing_io);
            try case.write_all(storage);
            case.buffers.verified[0] = verified_mask;
            const observed = WriteSpy.observe(testing_io);
            WriteSpy.limit_room(piece_bytes, failure);
            const result = case.reselect(observed, storage, 4);
            WriteSpy.free_room();
            try std.testing.expectError(failure, result);
            try std.testing.expect(WriteSpy.file_bytes >= piece_bytes);
            try expect_store_gone(&case);
            try std.testing.expect(case.workspace.active_entries()[0].selected);
            try std.testing.expectEqual(@as(u8, verified_mask), case.buffers.verified[0]);
            try expect_storage(&case, storage);
            _ = try case.reselect(testing_io, storage, 4);
            try expect_storage(&case, storage);
        }
    }
}

test "reselect write: a failed clear cuts the store back to the files it held" {
    var case: Case = .{};
    try case.init(.sidecar);
    defer case.deinit();
    const storage = try case.open(4);
    defer storage.close(testing_io);
    try case.write_all(storage);
    case.buffers.verified[0] = verified_mask;
    const held_bytes = try case.workspace.sidecar.?.length(testing_io);
    const observed = WriteSpy.observe(testing_io);
    WriteSpy.limit_room(piece_bytes, error.NoSpaceLeft);
    const result = case.reselect(observed, storage, 0);
    WriteSpy.free_room();
    try std.testing.expectError(error.NoSpaceLeft, result);
    try std.testing.expect(WriteSpy.file_bytes > 0);
    try std.testing.expectEqual(held_bytes, try case.workspace.sidecar.?.length(testing_io));
    try std.testing.expect(case.workspace.active_entries()[2].selected);
    try expect_storage(&case, storage);
}
