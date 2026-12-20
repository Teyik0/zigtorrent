const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const builtin = @import("builtin");
const Io = std.Io;
const cache = @import("routing_cache.zig");
const routing = @import("routing_table.zig");
const private_dir_permissions: Io.File.Permissions =
    if (builtin.os.tag == .windows) .default_dir else .fromMode(0o700);
const private_file_permissions: Io.File.Permissions =
    if (builtin.os.tag == .windows) .default_file else .fromMode(0o600);

pub const path_bytes_max = 4096;
pub const Store = struct {
    directory: ?Io.Dir = null,
    lock: ?Io.File = null,
    input: [cache.bytes_max + 1]u8 = undefined,
    output: [cache.bytes_max]u8 = undefined,
    input_len: usize = 0,
    output_len: usize = 0,
    task: ?Io.Future(void) = null,
    completed: std.atomic.Value(bool) = .init(false),
    write_error: ?anyerror = null,

    pub fn open(self: *Store, io: Io, path: []const u8) !void {
        if (self.directory != null) return error.DhtCacheAlreadyOpen;
        if (path.len == 0 or path.len >= path_bytes_max or
            std.mem.indexOfScalar(u8, path, 0) != null) return error.DhtCachePathInvalid;
        if (builtin.os.tag == .wasi) return error.DhtCachePlatformUnsupported;
        try create_directory(io, path);
        const directory = try Io.Dir.cwd().openDir(io, path, .{ .follow_symlinks = false });
        errdefer directory.close(io);
        try check_private(io, directory);
        const lock = try acquire_lock(io, directory);
        errdefer lock.close(io);
        self.input_len = try load(io, directory, &self.input);
        if (self.input_len != 0) _ = cache.decode(self.input[0..self.input_len]) catch
            return error.DhtCacheInvalid;
        try validate_pending(io, directory);
        self.directory = directory;
        self.lock = lock;
        self.output_len = 0;
        self.task = null;
        self.write_error = null;
        self.completed.store(false, .release);
    }

    pub fn loaded(self: *const Store) !?cache.Decoded {
        if (self.directory == null) return error.DhtCacheClosed;
        if (self.input_len == 0) return null;
        return try cache.decode(self.input[0..self.input_len]);
    }

    pub fn busy(self: *const Store) bool {
        return self.task != null;
    }

    pub fn begin_checkpoint(self: *Store, io: Io, table: *const routing.Table, now_ms: u64) !void {
        if (self.directory == null) return error.DhtCacheClosed;
        if (self.busy()) return error.DhtCacheBusy;
        if (overlap(std.mem.asBytes(self), std.mem.asBytes(table)))
            return error.BufferOverlap;
        _ = try table.good_count(now_ms);
        var encoder = try cache.Encoder.init(&self.output, .{
            .node_id = table.node_id,
            .ipv6 = table.ipv6,
        });
        for (table.used_entries()) |*entry| {
            if (entry.active and entry.health(now_ms) == .good) try encoder.append(entry.contact);
        }
        self.output_len = (try encoder.finish()).len;
        self.write_error = null;
        self.completed.store(false, .release);
        self.task = try io.concurrent(write_worker, .{ self, io });
    }

    pub fn poll(self: *Store, io: Io) !void {
        if (self.task == null or !self.completed.load(.acquire)) return;
        try self.finish(io);
    }

    pub fn finish(self: *Store, io: Io) !void {
        if (self.task) |*task| {
            task.await(io);
            self.task = null;
        }
        if (self.write_error) |err| {
            self.write_error = null;
            return err;
        }
    }

    pub fn close(self: *Store, io: Io) void {
        self.finish(io) catch {};
        if (self.lock) |lock| lock.close(io);
        if (self.directory) |directory| directory.close(io);
        self.lock = null;
        self.directory = null;
        self.input_len = 0;
        self.output_len = 0;
    }

    fn write_worker(self: *Store, io: Io) void {
        self.write_atomic(io) catch |err| {
            self.write_error = err;
        };
        self.completed.store(true, .release);
    }

    fn write_atomic(self: *Store, io: Io) !void {
        const directory = self.directory orelse return error.DhtCacheClosed;
        _ = try cache.decode(self.output[0..self.output_len]);
        try check_destination(io, directory);
        try commit(io, directory, self.output[0..self.output_len], Disk);
    }
};

fn create_directory(io: Io, path: []const u8) !void {
    Io.Dir.cwd().createDir(io, path, private_dir_permissions) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
}

fn check_private(io: Io, directory: Io.Dir) !void {
    if (builtin.os.tag == .windows) return;
    const stat = try directory.stat(io);
    if (stat.permissions.toMode() & 0o077 != 0) return error.DhtCachePermissions;
}

fn acquire_lock(io: Io, directory: Io.Dir) !Io.File {
    const created = directory.createFile(io, "lock", .{
        .read = true,
        .exclusive = true,
        .permissions = private_file_permissions,
    }) catch |err| switch (err) {
        error.PathAlreadyExists, error.IsDir => return open_lock(io, directory),
        else => return err,
    };
    errdefer created.close(io);
    if (!try created.tryLock(io, .exclusive)) return error.DhtCacheBusy;
    return created;
}

fn open_lock(io: Io, directory: Io.Dir) !Io.File {
    const stat = try directory.statFile(io, "lock", .{ .follow_symlinks = false });
    if (stat.kind != .file or stat.nlink != 1) return error.DhtCacheInvalid;
    const file = try directory.openFile(io, "lock", .{
        .mode = .read_write,
        .follow_symlinks = false,
    });
    errdefer file.close(io);
    if (!try file.tryLock(io, .exclusive)) return error.DhtCacheBusy;
    return file;
}

fn load(io: Io, directory: Io.Dir, output: []u8) !usize {
    const stat = directory.statFile(io, "routing.bin", .{ .follow_symlinks = false }) catch |err|
        switch (err) {
            error.FileNotFound => return 0,
            else => return err,
        };
    if (stat.kind != .file or stat.nlink != 1 or stat.size == 0 or stat.size >= output.len)
        return error.DhtCacheInvalid;
    const file = try directory.openFile(io, "routing.bin", .{ .follow_symlinks = false });
    defer file.close(io);
    const length = try file.readPositionalAll(io, output, 0);
    if (length >= output.len or length != stat.size) return error.DhtCacheInvalid;
    return length;
}

fn check_destination(io: Io, directory: Io.Dir) !void {
    var existing: [cache.bytes_max + 1]u8 = undefined;
    const length = try load(io, directory, &existing);
    if (length != 0) _ = cache.decode(existing[0..length]) catch return error.DhtCacheInvalid;
}

fn overlap(first: []const u8, second: []const u8) bool {
    const first_start = @intFromPtr(first.ptr);
    const second_start = @intFromPtr(second.ptr);
    return first_start < second_start + second.len and second_start < first_start + first.len;
}

fn commit(io: Io, directory: Io.Dir, bytes: []const u8, comptime Operations: type) !void {
    var pending = try Pending.open(io, directory);
    defer pending.close(io);
    const file = pending.file orelse return error.DhtCacheClosed;
    try Operations.write(io, file, bytes);
    try Operations.file_sync(io, file);
    try Operations.replace(io, &pending);
    try Operations.directory_sync(io, directory);
}

const Pending = struct {
    directory: Io.Dir,
    file: ?Io.File,
    exists: bool,

    fn open(io: Io, directory: Io.Dir) !Pending {
        try validate_pending(io, directory);
        const file = directory.createFile(io, "routing.pending", .{
            .read = true,
            .exclusive = true,
            .permissions = private_file_permissions,
        }) catch |err| switch (err) {
            error.PathAlreadyExists => try directory.openFile(io, "routing.pending", .{
                .mode = .read_write,
                .follow_symlinks = false,
            }),
            else => return err,
        };
        errdefer file.close(io);
        try validate_pending_file(io, file);
        try file.setLength(io, 0);
        return .{ .directory = directory, .file = file, .exists = true };
    }

    fn close(self: *Pending, io: Io) void {
        if (self.file) |file| file.close(io);
        self.file = null;
        if (self.exists) self.directory.deleteFile(io, "routing.pending") catch {};
        self.exists = false;
    }

    fn replace(self: *Pending, io: Io) !void {
        if (self.file) |file| file.close(io);
        self.file = null;
        try self.directory.rename("routing.pending", self.directory, "routing.bin", io);
        self.exists = false;
    }
};

fn validate_pending(io: Io, directory: Io.Dir) !void {
    const stat = directory.statFile(io, "routing.pending", .{
        .follow_symlinks = false,
    }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    if (stat.kind != .file or stat.nlink != 1 or stat.size > cache.bytes_max)
        return error.DhtCacheInvalid;
    const file = try directory.openFile(io, "routing.pending", .{ .follow_symlinks = false });
    defer file.close(io);
    try validate_pending_file(io, file);
}

fn validate_pending_file(io: Io, file: Io.File) !void {
    const stat = try file.stat(io);
    if (stat.kind != .file or stat.nlink != 1 or stat.size > cache.bytes_max)
        return error.DhtCacheInvalid;
    var prefix: [4]u8 = undefined;
    const length: usize = @intCast(@min(stat.size, prefix.len));
    if (try file.readPositionalAll(io, prefix[0..length], 0) != length or
        !std.mem.eql(u8, prefix[0..length], "ZDR1"[0..length])) return error.DhtCacheInvalid;
}

const Disk = struct {
    fn write(io: Io, file: Io.File, bytes: []const u8) !void {
        try file.writePositionalAll(io, bytes, 0);
    }

    fn file_sync(io: Io, file: Io.File) !void {
        try file.sync(io);
    }

    fn replace(io: Io, pending: *Pending) !void {
        try pending.replace(io);
    }

    fn directory_sync(io: Io, directory: Io.Dir) !void {
        if (builtin.os.tag == .windows) return;
        const readable = try directory.openDir(io, ".", .{
            .iterate = true,
            .follow_symlinks = false,
        });
        defer readable.close(io);
        const file: Io.File = .{
            .handle = readable.handle,
            .flags = .{ .nonblocking = false },
        };
        try file.sync(io);
    }
};

const Fault = enum { write, file_sync, replace, directory_sync };

fn fault_disk(comptime fault: Fault) type {
    return struct {
        fn write(io: Io, file: Io.File, bytes: []const u8) !void {
            if (fault == .write) {
                try file.writePositionalAll(io, bytes[0 .. bytes.len / 2], 0);
                return error.NoSpaceLeft;
            }
            try Disk.write(io, file, bytes);
        }

        fn file_sync(io: Io, file: Io.File) !void {
            if (fault == .file_sync) return error.InputOutput;
            try Disk.file_sync(io, file);
        }

        fn replace(io: Io, pending: *Pending) !void {
            if (fault == .replace) return error.AccessDenied;
            try Disk.replace(io, pending);
        }

        fn directory_sync(io: Io, directory: Io.Dir) !void {
            if (fault == .directory_sync) return error.InputOutput;
            try Disk.directory_sync(io, directory);
        }
    };
}

fn test_path(temporary: std.testing.TmpDir, buffer: []u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, ".zig-cache/tmp/{s}/cache", .{temporary.sub_path});
}

fn test_table(table: *routing.Table) !void {
    table.init(.{ .node_id = @splat(1), .ipv6 = false, .now_ms = 0 });
    _ = try table.admit(.{
        .contact = .{ .id = @splat(2), .address = .{ .ip4 = .loopback(44001) } },
        .now_ms = 1,
    });
}

test "DHT cache store: checkpoint restores contacts and releases advisory ownership" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [128]u8 = undefined;
    const path = try test_path(temporary, &path_buffer);
    const store = try std.testing.allocator.create(Store);
    defer std.testing.allocator.destroy(store);
    in_place.assign_defaults(@TypeOf(store.*), store);
    defer store.close(io);
    try store.open(io, path);
    try std.testing.expect(try store.loaded() == null);
    const table = try std.testing.allocator.create(routing.Table);
    defer std.testing.allocator.destroy(table);
    try test_table(table);
    try store.begin_checkpoint(io, table, 1);
    try std.testing.expectError(error.DhtCacheBusy, store.begin_checkpoint(io, table, 1));
    try store.finish(io);
    try std.testing.expect(!store.busy());
    const contender = try std.testing.allocator.create(Store);
    defer std.testing.allocator.destroy(contender);
    in_place.assign_defaults(@TypeOf(contender.*), contender);
    defer contender.close(io);
    try std.testing.expectError(error.DhtCacheBusy, contender.open(io, path));
    store.close(io);
    try contender.open(io, path);
    const decoded = (try contender.loaded()).?;
    try std.testing.expectEqual(@as(u16, 1), decoded.count);
    try std.testing.expectEqualSlices(u8, &table.node_id, &decoded.node_id);
    try std.testing.expectEqual(@as(u16, 44001), (try decoded.contact_at(0)).address.getPort());
}

test "DHT cache store: invalid and oversized files are preserved" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "cache", private_dir_permissions);
    const directory = try temporary.dir.openDir(io, "cache", .{});
    defer directory.close(io);
    var path_buffer: [128]u8 = undefined;
    const path = try test_path(temporary, &path_buffer);
    const store = try std.testing.allocator.create(Store);
    defer std.testing.allocator.destroy(store);
    in_place.assign_defaults(@TypeOf(store.*), store);
    defer store.close(io);
    inline for (.{ 0, 4, cache.bytes_max + 1 }) |size| {
        const file = try directory.createFile(io, "routing.bin", .{});
        try file.setLength(io, size);
        file.close(io);
        try std.testing.expectError(error.DhtCacheInvalid, store.open(io, path));
        const stat = try directory.statFile(io, "routing.bin", .{});
        try std.testing.expectEqual(@as(u64, size), stat.size);
    }
}

test "DHT cache store: directory and file symlinks are rejected" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "private", private_dir_permissions);
    try temporary.dir.symLink(io, "private", "cache", .{ .is_directory = true });
    var path_buffer: [128]u8 = undefined;
    const path = try test_path(temporary, &path_buffer);
    const store = try std.testing.allocator.create(Store);
    defer std.testing.allocator.destroy(store);
    in_place.assign_defaults(@TypeOf(store.*), store);
    defer store.close(io);
    if (store.open(io, path)) |_| return error.TestUnexpectedResult else |_| {}
    try @import("../io/testing.zig").delete_directory_link(io, temporary.dir, "cache");
    try temporary.dir.createDir(io, "cache", private_dir_permissions);
    const directory = try temporary.dir.openDir(io, "cache", .{});
    defer directory.close(io);
    try directory.symLink(io, "../private", "routing.bin", .{});
    try std.testing.expectError(error.DhtCacheInvalid, store.open(io, path));
    try directory.deleteFile(io, "routing.bin");
    try directory.deleteFile(io, "lock");
    try directory.symLink(io, "../private", "lock", .{});
    try std.testing.expectError(error.DhtCacheInvalid, store.open(io, path));
}

test "DHT cache store: atomic faults retain old or complete new snapshot" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{ .iterate = true });
    defer temporary.cleanup();
    var old_bytes: [cache.header_bytes]u8 = undefined;
    var new_bytes: [cache.header_bytes]u8 = undefined;
    var old_encoder = try cache.Encoder.init(&old_bytes, .{ .node_id = @splat(1), .ipv6 = false });
    var new_encoder = try cache.Encoder.init(&new_bytes, .{ .node_id = @splat(2), .ipv6 = false });
    _ = try old_encoder.finish();
    _ = try new_encoder.finish();
    inline for (comptime std.meta.tags(Fault)) |fault| {
        try commit(io, temporary.dir, &old_bytes, Disk);
        const expected_error = switch (fault) {
            .write => error.NoSpaceLeft,
            .replace => error.AccessDenied,
            .file_sync, .directory_sync => error.InputOutput,
        };
        const result = commit(io, temporary.dir, &new_bytes, fault_disk(fault));
        try std.testing.expectError(expected_error, result);
        var actual: [cache.bytes_max + 1]u8 = undefined;
        const length = try load(io, temporary.dir, &actual);
        const expected = if (fault == .directory_sync) &new_bytes else &old_bytes;
        try std.testing.expectEqualSlices(u8, expected, actual[0..length]);
        var iterator = temporary.dir.iterate();
        var count: usize = 0;
        while (try iterator.next(io)) |entry| {
            try std.testing.expectEqualStrings("routing.bin", entry.name);
            count += 1;
        }
        try std.testing.expectEqual(@as(usize, 1), count);
    }
}

test "DHT cache store: a path-only directory handle still commits durably" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "cache", private_dir_permissions);
    const directory = try temporary.dir.openDir(io, "cache", .{});
    defer directory.close(io);
    var bytes: [cache.header_bytes]u8 = undefined;
    var encoder = try cache.Encoder.init(&bytes, .{ .node_id = @splat(3), .ipv6 = false });
    _ = try encoder.finish();
    try commit(io, directory, &bytes, Disk);
    var actual: [cache.bytes_max + 1]u8 = undefined;
    const length = try load(io, directory, &actual);
    try std.testing.expectEqualSlices(u8, &bytes, actual[0..length]);
}

test "DHT cache store: asynchronous checkpoint uses warmed bounded task pool" {
    const Runtime = @import("../io/runtime.zig").Runtime;
    const runtime = try std.testing.allocator.create(Runtime);
    defer std.testing.allocator.destroy(runtime);
    try runtime.init();
    defer runtime.deinit();
    const io = runtime.io();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [128]u8 = undefined;
    const path = try test_path(temporary, &path_buffer);
    const store = try std.testing.allocator.create(Store);
    defer std.testing.allocator.destroy(store);
    in_place.assign_defaults(@TypeOf(store.*), store);
    defer store.close(io);
    try store.open(io, path);
    const table = try std.testing.allocator.create(routing.Table);
    defer std.testing.allocator.destroy(table);
    try test_table(table);
    const before = runtime.pool.snapshot();
    try store.begin_checkpoint(io, table, 1);
    try store.finish(io);
    try runtime.quiesce();
    const after = runtime.pool.snapshot();
    try std.testing.expectEqual(@as(u32, 0), after.used);
    try std.testing.expectEqual(before.denied, after.denied);
    try std.testing.expectEqual(after.calls - before.calls, after.releases - before.releases);
    try std.testing.expect(after.calls > before.calls);
}

test "DHT cache store: snapshot excludes bad and stale contacts" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [128]u8 = undefined;
    const path = try test_path(temporary, &path_buffer);
    const store = try std.testing.allocator.create(Store);
    defer std.testing.allocator.destroy(store);
    in_place.assign_defaults(@TypeOf(store.*), store);
    defer store.close(io);
    try store.open(io, path);
    const table = try std.testing.allocator.create(routing.Table);
    defer std.testing.allocator.destroy(table);
    try test_table(table);
    _ = try table.admit(.{
        .contact = .{ .id = @splat(3), .address = .{ .ip4 = .loopback(44002) } },
        .now_ms = 4,
    });
    _ = try table.admit(.{
        .contact = .{ .id = @splat(4), .address = .{ .ip4 = .loopback(44003) } },
        .now_ms = routing.good_interval_ms + 5,
    });
    try table.note_failure(0, routing.good_interval_ms + 5);
    try table.note_failure(0, routing.good_interval_ms + 5);
    try store.begin_checkpoint(io, table, routing.good_interval_ms + 6);
    try store.finish(io);
    store.close(io);
    try store.open(io, path);
    const decoded = (try store.loaded()).?;
    try std.testing.expectEqual(@as(u16, 1), decoded.count);
    try std.testing.expectEqual(@as(u16, 44003), (try decoded.contact_at(0)).address.getPort());
}

test "DHT cache store: worker failure surfaces and preserves unrelated replacement" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [128]u8 = undefined;
    const path = try test_path(temporary, &path_buffer);
    const store = try std.testing.allocator.create(Store);
    defer std.testing.allocator.destroy(store);
    in_place.assign_defaults(@TypeOf(store.*), store);
    defer store.close(io);
    try store.open(io, path);
    const directory = store.directory.?;
    const file = try directory.createFile(io, "routing.bin", .{});
    try file.writePositionalAll(io, "unrelated", 0);
    file.close(io);
    const table = try std.testing.allocator.create(routing.Table);
    defer std.testing.allocator.destroy(table);
    try test_table(table);
    try store.begin_checkpoint(io, table, 1);
    try std.testing.expectError(error.DhtCacheInvalid, store.finish(io));
    try std.testing.expect(!store.busy());
    try store.poll(io);
    const preserved = try directory.openFile(io, "routing.bin", .{});
    defer preserved.close(io);
    var bytes: [16]u8 = undefined;
    const length = try preserved.readPositionalAll(io, &bytes, 0);
    try std.testing.expectEqualStrings("unrelated", bytes[0..length]);
}

fn test_file_count(io: Io, directory: Io.Dir, expected: usize) !void {
    var iterator = directory.iterate();
    var count: usize = 0;
    while (try iterator.next(io)) |_| count += 1;
    try std.testing.expectEqual(expected, count);
}

test "DHT cache store: interrupted fixed staging is reused without growing the namespace" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "cache", private_dir_permissions);
    const directory = try temporary.dir.openDir(io, "cache", .{ .iterate = true });
    defer directory.close(io);
    const unrelated = try directory.createFile(io, "0123456789abcdef", .{});
    try unrelated.writePositionalAll(io, "retained", 0);
    unrelated.close(io);
    var path_buffer: [128]u8 = undefined;
    const path = try test_path(temporary, &path_buffer);
    const store = try std.testing.allocator.create(Store);
    defer std.testing.allocator.destroy(store);
    in_place.assign_defaults(@TypeOf(store.*), store);
    defer store.close(io);
    const table = try std.testing.allocator.create(routing.Table);
    defer std.testing.allocator.destroy(table);
    try test_table(table);
    var staged_bytes: [cache.header_bytes]u8 = undefined;
    var encoder = try cache.Encoder.init(&staged_bytes, .{ .node_id = @splat(9), .ipv6 = false });
    _ = try encoder.finish();
    for (0..32) |iteration| {
        const length = @min(iteration * 3, staged_bytes.len);
        const pending = try directory.createFile(io, "routing.pending", .{});
        try pending.writePositionalAll(io, staged_bytes[0..length], 0);
        pending.close(io);
        try store.open(io, path);
        const saved = try store.loaded();
        if (saved) |decoded| {
            try std.testing.expectEqualSlices(u8, &table.node_id, &decoded.node_id);
        } else try std.testing.expectEqual(@as(usize, 0), iteration);
        const stat = try directory.statFile(io, "routing.pending", .{});
        try std.testing.expectEqual(@as(u64, length), stat.size);
        try store.begin_checkpoint(io, table, 1);
        try store.finish(io);
        store.close(io);
        try test_file_count(io, directory, 3);
    }
    const retained = try directory.openFile(io, "0123456789abcdef", .{});
    defer retained.close(io);
    var bytes: [16]u8 = undefined;
    const length = try retained.readPositionalAll(io, &bytes, 0);
    try std.testing.expectEqualStrings("retained", bytes[0..length]);
}

test "DHT cache store: malformed staging is rejected before startup without truncation" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "cache", private_dir_permissions);
    const directory = try temporary.dir.openDir(io, "cache", .{});
    defer directory.close(io);
    var path_buffer: [128]u8 = undefined;
    const path = try test_path(temporary, &path_buffer);
    const store = try std.testing.allocator.create(Store);
    defer std.testing.allocator.destroy(store);
    in_place.assign_defaults(@TypeOf(store.*), store);
    defer store.close(io);
    inline for (.{ 4, cache.bytes_max + 1 }) |size| {
        const file = try directory.createFile(io, "routing.pending", .{});
        try file.writePositionalAll(io, "oops", 0);
        try file.setLength(io, size);
        file.close(io);
        try std.testing.expectError(error.DhtCacheInvalid, store.open(io, path));
        try std.testing.expectError(error.DhtCacheInvalid, Pending.open(io, directory));
        const stat = try directory.statFile(io, "routing.pending", .{});
        try std.testing.expectEqual(@as(u64, size), stat.size);
        const preserved = try directory.openFile(io, "routing.pending", .{});
        defer preserved.close(io);
        var prefix: [4]u8 = undefined;
        try std.testing.expectEqual(@as(usize, 4), try preserved.readPositionalAll(io, &prefix, 0));
        try std.testing.expectEqualStrings("oops", &prefix);
    }
}

test "DHT cache store: linked and nonregular staging cannot be truncated" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const directory = temporary.dir;
    const file = try directory.createFile(io, "target", .{});
    try file.writePositionalAll(io, "ZDR1retained", 0);
    file.close(io);
    try directory.symLink(io, "target", "routing.pending", .{});
    try std.testing.expectError(error.DhtCacheInvalid, Pending.open(io, directory));
    try directory.deleteFile(io, "routing.pending");
    try directory.hardLink("target", directory, "routing.pending", io, .{});
    try std.testing.expectError(error.DhtCacheInvalid, Pending.open(io, directory));
    try directory.deleteFile(io, "routing.pending");
    try directory.createDir(io, "routing.pending", private_dir_permissions);
    try std.testing.expectError(error.DhtCacheInvalid, Pending.open(io, directory));
    const retained = try directory.openFile(io, "target", .{});
    defer retained.close(io);
    var bytes: [32]u8 = undefined;
    const length = try retained.readPositionalAll(io, &bytes, 0);
    try std.testing.expectEqualStrings("ZDR1retained", bytes[0..length]);
}
