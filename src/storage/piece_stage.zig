const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const builtin = @import("builtin");
const Io = std.Io;
const files = @import("files.zig");
const merkle = @import("../torrent/merkle.zig");
const piece_view = @import("../torrent/piece_view.zig");
const wire = @import("../peer/message.zig");
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const Sha256 = @import("../crypto/sha256.zig").Sha256;
const private_dir_permissions: Io.File.Permissions =
    if (builtin.os.tag == .windows) .default_dir else .fromMode(0o700);
const private_file_permissions: Io.File.Permissions =
    if (builtin.os.tag == .windows) .default_file else .fromMode(0o600);

pub const piece_bytes_max = 64 * 1024 * 1024;
pub const block_bytes_max = 16384;
pub const blocks_max = piece_bytes_max / block_bytes_max;
pub const range_bytes_max = 65536;
pub const Merkle = struct { root: merkle.Hash, height: u6 };
pub const Expected = struct {
    piece_index: u32,
    data_length_bytes: u32,
    sha1: ?[20]u8 = null,
    sha1_length_bytes: u32 = 0,
    merkle: ?Merkle = null,
};
pub const Workspace = struct {
    block_hashes: [blocks_max]merkle.Hash,
    received: [blocks_max / 8]u8,
    scratch: [block_bytes_max]u8,
};

pub const Stage = struct {
    io: Io,
    file: ?Io.File,
    workspace: *Workspace,
    expected: Expected = .{ .piece_index = 0, .data_length_bytes = 0 },
    phase: enum { empty, receiving, verified, failed, closed } = .empty,
    received_count: u32 = 0,

    pub fn open(io: Io, workspace: *Workspace) !Stage {
        return .{ .io = io, .file = try anonymous_file(io), .workspace = workspace };
    }

    pub fn close(self: *Stage) void {
        if (self.file) |file| file.close(self.io);
        self.file = null;
        self.phase = .closed;
    }

    pub fn begin(self: *Stage, expected: Expected) !void {
        const file = self.file orelse return error.StageClosed;
        self.phase = .failed;
        const checked = try validate_expected(expected);
        try file.setLength(self.io, 0);
        self.expected = checked;
        self.received_count = 0;
        @memset(&self.workspace.received, 0);
        self.phase = .receiving;
    }

    pub fn block_count(self: *const Stage) u32 {
        return self.expected.data_length_bytes / block_bytes_max +
            @intFromBool(self.expected.data_length_bytes % block_bytes_max != 0);
    }

    pub fn ready(self: *const Stage) bool {
        return self.phase == .verified;
    }

    pub fn has_block(self: *const Stage, index: u32) !bool {
        if (index >= self.block_count()) return error.InvalidBlockRange;
        return self.workspace.received[index / 8] & (@as(u8, 1) << @intCast(index % 8)) != 0;
    }

    pub fn request(self: *const Stage, index: u32) !wire.Request {
        if (index >= self.block_count()) return error.InvalidBlockRange;
        const begin_bytes = index * block_bytes_max;
        return .{
            .piece_index = self.expected.piece_index,
            .begin_bytes = begin_bytes,
            .length_bytes = @min(block_bytes_max, self.expected.data_length_bytes - begin_bytes),
        };
    }

    pub fn write_block(
        self: *Stage,
        requested: wire.Request,
        bytes: []const u8,
        deadline_ms: i64,
    ) !void {
        if (self.phase != .receiving) return error.StageNotReceiving;
        if (requested.piece_index != self.expected.piece_index or
            requested.begin_bytes % block_bytes_max != 0) return error.InvalidBlockRange;
        const index = requested.begin_bytes / block_bytes_max;
        const actual = try self.request(index);
        if (!std.meta.eql(actual, requested) or bytes.len != requested.length_bytes)
            return error.InvalidBlockRange;
        try self.check(deadline_ms);
        errdefer self.phase = .failed;
        const file = self.file orelse return error.StageClosed;
        if (try self.has_block(index)) {
            if (overlaps(bytes, &self.workspace.scratch)) return error.OverlappingBuffers;
            const existing = self.workspace.scratch[0..bytes.len];
            if (try file.readPositionalAll(self.io, existing, actual.begin_bytes) != bytes.len)
                return error.FileLengthMismatch;
            if (!std.mem.eql(u8, existing, bytes)) return error.ConflictingBlock;
        } else {
            try file.writePositionalAll(self.io, bytes, actual.begin_bytes);
            self.workspace.received[index / 8] |= @as(u8, 1) << @intCast(index % 8);
            self.received_count += 1;
        }
        try self.check(deadline_ms);
    }

    pub fn verify(self: *Stage, deadline_ms: i64) !void {
        if (self.phase != .receiving) return error.StageNotReceiving;
        if (self.received_count != self.block_count()) return error.MissingBlocks;
        errdefer self.phase = .failed;
        var sha1 = Sha1.init(.{});
        var builder = try merkle.Builder.init(self.expected.data_length_bytes);
        for (0..self.block_count()) |index| {
            try self.check(deadline_ms);
            const bytes = try self.read_raw(@intCast(index));
            if (self.expected.sha1 != null) sha1.update(bytes);
            if (self.expected.merkle != null) try builder.update(bytes);
            Sha256.hash(bytes, &self.workspace.block_hashes[index], .{});
        }
        try self.verify_hashes(&sha1, &builder, deadline_ms);
        try self.check(deadline_ms);
        self.phase = .verified;
    }

    fn verify_hashes(
        self: *Stage,
        sha1: *Sha1,
        builder: *merkle.Builder,
        deadline_ms: i64,
    ) !void {
        if (self.expected.sha1) |expected| {
            @memset(&self.workspace.scratch, 0);
            var padding = self.expected.sha1_length_bytes - self.expected.data_length_bytes;
            while (padding != 0) {
                try self.check(deadline_ms);
                const count = @min(padding, block_bytes_max);
                sha1.update(self.workspace.scratch[0..count]);
                padding -= count;
            }
            var actual: [20]u8 = undefined;
            sha1.final(&actual);
            if (!std.mem.eql(u8, &expected, &actual)) return error.HashMismatch;
        }
        if (self.expected.merkle) |expected| {
            const actual = try builder.finish_at_height(expected.height);
            if (!std.mem.eql(u8, &expected.root, &actual)) return error.MerkleRootMismatch;
        }
    }

    pub fn commit(
        self: *Stage,
        storage: files.Storage,
        offset_bytes: u64,
        deadline_ms: i64,
    ) !void {
        if (!self.ready()) return error.StageNotVerified;
        _ = std.math.add(u64, offset_bytes, self.expected.data_length_bytes) catch
            return error.InvalidRange;
        errdefer self.phase = .failed;
        const range: files.ByteRange = .{
            .offset_bytes = offset_bytes,
            .length_bytes = self.expected.data_length_bytes,
        };
        if (storage.holds_piece(range)) for (0..self.block_count()) |index| {
            try self.check(deadline_ms);
            const view: piece_view.View = .contiguous(try self.checked_block(@intCast(index)));
            try storage.compare_linked(self.io, view, offset_bytes + index * block_bytes_max);
        };
        for (0..self.block_count()) |index| {
            try self.check(deadline_ms);
            const bytes = try self.checked_block(@intCast(index));
            try storage.write(self.io, bytes, offset_bytes + index * block_bytes_max);
            try self.check(deadline_ms);
        }
    }

    pub fn load_verified(
        self: *Stage,
        storage: files.Storage,
        offset_bytes: u64,
        expected: Expected,
        deadline_ms: i64,
    ) !void {
        _ = std.math.add(u64, offset_bytes, expected.data_length_bytes) catch
            return error.InvalidRange;
        try self.check(deadline_ms);
        try self.begin(expected);
        errdefer self.phase = .failed;
        for (0..self.block_count()) |index| {
            const wanted = try self.request(@intCast(index));
            const bytes = self.workspace.scratch[0..wanted.length_bytes];
            try self.check(deadline_ms);
            if (try storage.read(self.io, bytes, offset_bytes + wanted.begin_bytes) != bytes.len)
                return error.FileLengthMismatch;
            try self.write_block(wanted, bytes, deadline_ms);
        }
        try self.verify(deadline_ms);
    }

    pub fn read_verified_block(
        self: *Stage,
        requested: wire.Request,
        output: []u8,
        deadline_ms: i64,
    ) ![]const u8 {
        errdefer @memset(output[0..@min(output.len, range_bytes_max)], 0);
        if (output.len > range_bytes_max) return error.InvalidBlockRange;
        if (requested.piece_index != self.expected.piece_index or
            requested.length_bytes == 0 or requested.length_bytes > block_bytes_max or
            requested.length_bytes > output.len) return error.InvalidBlockRange;
        return self.read_verified_range(
            requested.begin_bytes,
            output[0..requested.length_bytes],
            deadline_ms,
        );
    }

    pub fn read_verified_range(
        self: *Stage,
        begin_bytes: u32,
        output: []u8,
        deadline_ms: i64,
    ) ![]const u8 {
        errdefer @memset(output[0..@min(output.len, range_bytes_max)], 0);
        if (overlaps(output, std.mem.asBytes(self.workspace))) {
            self.phase = .failed;
            return error.OverlappingBuffers;
        }
        if (!self.ready()) return error.StageNotVerified;
        const length = self.expected.sha1_length_bytes;
        if (output.len == 0 or output.len > range_bytes_max or begin_bytes >= length or
            output.len > length - begin_bytes) return error.InvalidBlockRange;
        errdefer self.phase = .failed;
        var cursor: usize = 0;
        while (cursor < output.len) {
            try self.check(deadline_ms);
            const offset = begin_bytes + cursor;
            if (offset >= self.expected.data_length_bytes) {
                @memset(output[cursor..], 0);
                break;
            }
            const bytes = try self.checked_block(@intCast(offset / block_bytes_max));
            const within = offset % block_bytes_max;
            const count = @min(bytes.len - within, output.len - cursor);
            @memcpy(output[cursor..][0..count], bytes[within..][0..count]);
            cursor += count;
        }
        try self.check(deadline_ms);
        return output;
    }

    fn read_raw(self: *Stage, index: u32) ![]u8 {
        const wanted = try self.request(index);
        const bytes = self.workspace.scratch[0..wanted.length_bytes];
        const file = self.file orelse return error.StageClosed;
        if (try file.readPositionalAll(self.io, bytes, wanted.begin_bytes) != bytes.len)
            return error.FileLengthMismatch;
        return bytes;
    }

    fn checked_block(self: *Stage, index: u32) ![]const u8 {
        const bytes = try self.read_raw(index);
        var actual: merkle.Hash = undefined;
        Sha256.hash(bytes, &actual, .{});
        if (!std.mem.eql(u8, &actual, &self.workspace.block_hashes[index]))
            return error.StageIntegrityMismatch;
        return bytes;
    }

    fn check(self: *const Stage, deadline_ms: i64) !void {
        try self.io.checkCancel();
        if (Io.Clock.awake.now(self.io).toMilliseconds() >= deadline_ms) return error.Timeout;
    }
};

fn validate_expected(expected: Expected) !Expected {
    if (expected.data_length_bytes == 0 or expected.data_length_bytes > piece_bytes_max)
        return error.PieceTooLarge;
    if (expected.sha1 == null and expected.merkle == null) return error.InvalidMetadata;
    var checked = expected;
    if (checked.sha1_length_bytes == 0) checked.sha1_length_bytes = checked.data_length_bytes;
    if (checked.sha1_length_bytes < checked.data_length_bytes or
        checked.sha1_length_bytes > piece_bytes_max or
        (checked.sha1 == null and checked.sha1_length_bytes != checked.data_length_bytes))
        return error.InvalidMetadata;
    if (checked.merkle) |root| {
        if (root.height > 12) return error.MerkleDepthExceeded;
        const capacity = (@as(u32, 1) << @as(u5, @intCast(root.height))) * block_bytes_max;
        if (checked.data_length_bytes > capacity) return error.InvalidMetadata;
    }
    return checked;
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const a = @intFromPtr(left.ptr);
    const b = @intFromPtr(right.ptr);
    return if (a <= b) b - a < left.len else a - b < right.len;
}

const windows_path_units_max = 261;
const temporary_root_bytes_max = windows_path_units_max * 3;
const kernel32 = struct {
    extern "kernel32" fn GetTempPathW(units_len: u32, units: [*]u16) callconv(.winapi) u32;
};

fn temporary_root(buffer: *[temporary_root_bytes_max]u8) ![]const u8 {
    switch (builtin.os.tag) {
        .windows => {
            var units: [windows_path_units_max]u16 = undefined;
            const units_len = kernel32.GetTempPathW(units.len, &units);
            if (units_len == 0) return error.Unexpected;
            if (units_len >= units.len) return error.NameTooLong;
            return buffer[0..std.unicode.wtf16LeToWtf8(buffer, units[0..units_len])];
        },
        .wasi => return error.StagePlatformUnsupported,
        else => return "/tmp",
    }
}

fn anonymous_file(io: Io) !Io.File {
    var root_buffer: [temporary_root_bytes_max]u8 = undefined;
    const root = try Io.Dir.openDirAbsolute(io, try temporary_root(&root_buffer), .{});
    defer root.close(io);
    for (0..16) |_| {
        var entropy: [16]u8 = undefined;
        io.random(&entropy);
        var name_buffer: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buffer, "zigtorrent-stage-{x}", .{entropy});
        root.createDir(io, name, private_dir_permissions) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => return err,
        };
        defer root.deleteDir(io, name) catch {};
        const dir = try root.openDir(io, name, .{ .follow_symlinks = false });
        defer dir.close(io);
        const file = try dir.createFile(io, "piece", .{
            .read = true,
            .exclusive = true,
            .permissions = private_file_permissions,
        });
        errdefer file.close(io);
        dir.deleteFile(io, "piece") catch |err| {
            dir.deleteFile(io, "piece") catch {};
            return err;
        };
        try root.deleteDir(io, name);
        return file;
    }
    return error.StageCapacityExceeded;
}

fn test_open(workspace: *Workspace) !Stage {
    return Stage.open(testing_io, workspace);
}

test "piece stage: temporary root is an absolute directory that opens" {
    var buffer: [temporary_root_bytes_max]u8 = undefined;
    const root = try temporary_root(&buffer);
    try std.testing.expect(std.fs.path.isAbsolute(root));
    const directory = try Io.Dir.openDirAbsolute(testing_io, root, .{});
    directory.close(testing_io);
}

fn test_finish_ms() i64 {
    return Io.Clock.awake.now(testing_io).toMilliseconds() + 60000;
}

fn test_expected(length: u32, block: []const u8) !Expected {
    var sha1 = Sha1.init(.{});
    var remaining = length;
    while (remaining != 0) {
        const count = @min(remaining, block.len);
        sha1.update(block[0..count]);
        remaining -= @intCast(count);
    }
    var hash: [20]u8 = undefined;
    sha1.final(&hash);
    return .{ .piece_index = 7, .data_length_bytes = length, .sha1 = hash };
}

fn test_fill(stage: *Stage, block: []const u8, finish_ms: i64) !void {
    var index = stage.block_count();
    while (index != 0) {
        index -= 1;
        const requested = try stage.request(index);
        try stage.write_block(requested, block[0..requested.length_bytes], finish_ms);
    }
}

test "piece stage: real anonymous file receives four and sixty four MiB out of order" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    const stat = try stage.file.?.stat(testing_io);
    try std.testing.expectEqual(@as(u64, 0), stat.nlink);
    if (builtin.os.tag != .windows)
        try std.testing.expectEqual(@as(u32, 0o600), stat.permissions.toMode() & 0o777);
    const block: [block_bytes_max]u8 = @splat(0x5a);
    const finish_ms = test_finish_ms();
    for ([_]u32{ 4 * 1024 * 1024, piece_bytes_max }) |length| {
        var expected = try test_expected(length, &block);
        var root: merkle.Hash = undefined;
        Sha256.hash(&block, &root, .{});
        const height: u6 = @intCast(@ctz(length / block_bytes_max));
        for (0..height) |_| root = merkle.parent(root, root);
        expected.merkle = .{ .root = root, .height = height };
        try stage.begin(expected);
        try test_fill(&stage, &block, finish_ms);
        try stage.verify(finish_ms);
        try std.testing.expect(stage.ready());
        try std.testing.expectEqual(@as(u64, length), (try stage.file.?.stat(stage.io)).size);
        var output: [range_bytes_max]u8 = undefined;
        const bytes = try stage.read_verified_range(1, &output, finish_ms);
        for (bytes) |byte| try std.testing.expectEqual(@as(u8, 0x5a), byte);
    }
    stage.close();
    stage.close();
}

test "piece stage: commit authenticates captured blocks and source may be read only" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const source = try temporary.dir.createFile(io, "source", .{});
    try source.writePositionalAll(io, "abcde", 0);
    source.close(io);
    const input = try temporary.dir.openFile(io, "source", .{ .mode = .read_only });
    defer input.close(io);
    const expected = try test_expected(5, "abcde");
    const finish_ms = test_finish_ms();
    try stage.load_verified(.{ .single = input }, 0, expected, finish_ms);
    const target = try temporary.dir.createFile(io, "target", .{ .read = true });
    defer target.close(io);
    try stage.commit(.{ .single = target }, 2, finish_ms);
    var actual: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try target.readPositionalAll(io, &actual, 2));
    try std.testing.expectEqualStrings("abcde", &actual);
    try stage.file.?.writePositionalAll(io, "x", 0);
    try std.testing.expectError(error.StageIntegrityMismatch, stage.commit(
        .{ .single = target },
        0,
        finish_ms,
    ));
    try std.testing.expect(!stage.ready());
}

test "piece stage: modified staging never produces readable bytes after authentication" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    const finish_ms = test_finish_ms();
    try stage.begin(try test_expected(3, "abc"));
    try stage.write_block(try stage.request(0), "abc", finish_ms);
    try stage.verify(finish_ms);
    try stage.file.?.writePositionalAll(stage.io, "x", 1);
    var output: [3]u8 = @splat(0xff);
    try std.testing.expectError(error.StageIntegrityMismatch, stage.read_verified_range(
        0,
        &output,
        finish_ms,
    ));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &output);
    try std.testing.expect(!stage.ready());
}

test "piece stage: hybrid authentication includes virtual padding and short Merkle roots" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    var sha1: [20]u8 = undefined;
    Sha1.hash("abc\x00\x00", &sha1, .{});
    var root: merkle.Hash = undefined;
    Sha256.hash("abc", &root, .{});
    const expected: Expected = .{
        .piece_index = 3,
        .data_length_bytes = 3,
        .sha1 = sha1,
        .sha1_length_bytes = 5,
        .merkle = .{ .root = root, .height = 0 },
    };
    const finish_ms = test_finish_ms();
    try stage.begin(expected);
    try stage.write_block(try stage.request(0), "abc", finish_ms);
    try stage.verify(finish_ms);
    var output: [4]u8 = undefined;
    try std.testing.expectEqualSlices(u8, "bc\x00\x00", try stage.read_verified_block(.{
        .piece_index = 3,
        .begin_bytes = 1,
        .length_bytes = 4,
    }, &output, finish_ms));
    try std.testing.expectEqual(@as(u64, 3), (try stage.file.?.stat(stage.io)).size);
    var invalid = expected;
    invalid.sha1.?[0] ^= 1;
    try stage.begin(invalid);
    try stage.write_block(try stage.request(0), "abc", finish_ms);
    try std.testing.expectError(error.HashMismatch, stage.verify(finish_ms));
    invalid = expected;
    invalid.merkle.?.root[0] ^= 1;
    try stage.begin(invalid);
    try stage.write_block(try stage.request(0), "abc", finish_ms);
    try std.testing.expectError(error.MerkleRootMismatch, stage.verify(finish_ms));
}

test "piece stage: admissions duplicates exhaustion and deadlines are explicit" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    const expected = try test_expected(3, "abc");
    var invalid = expected;
    invalid.data_length_bytes = piece_bytes_max + 1;
    try std.testing.expectError(error.PieceTooLarge, stage.begin(invalid));
    invalid = expected;
    invalid.merkle = .{ .root = @splat(0), .height = 13 };
    try std.testing.expectError(error.MerkleDepthExceeded, stage.begin(invalid));
    try stage.begin(expected);
    const finish_ms = test_finish_ms();
    try std.testing.expectError(error.MissingBlocks, stage.verify(finish_ms));
    var request = try stage.request(0);
    request.piece_index += 1;
    try std.testing.expectError(error.InvalidBlockRange, stage.write_block(
        request,
        "abc",
        finish_ms,
    ));
    request = try stage.request(0);
    try std.testing.expectError(error.Timeout, stage.write_block(request, "abc", 0));
    try stage.write_block(request, "abc", finish_ms);
    try stage.write_block(request, "abc", finish_ms);
    try std.testing.expectEqual(@as(u32, 1), stage.received_count);
    try std.testing.expectError(error.ConflictingBlock, stage.write_block(
        request,
        "xyz",
        finish_ms,
    ));
    try stage.begin(expected);
    try stage.write_block(request, "abc", finish_ms);
    try stage.verify(finish_ms);
    try std.testing.expectError(error.OverlappingBuffers, stage.read_verified_range(
        0,
        workspace.scratch[0..3],
        finish_ms,
    ));
    try std.testing.expect(!stage.ready());
}

const StackCheck = struct {
    workspace: *Workspace,
    failure: ?anyerror = null,

    fn run(self: *StackCheck) void {
        self.check() catch |err| {
            self.failure = err;
        };
    }

    fn check(self: *StackCheck) !void {
        var stage = try test_open(self.workspace);
        defer stage.close();
        const finish_ms = test_finish_ms();
        const block: [block_bytes_max]u8 = @splat(0x7b);
        try stage.begin(try test_expected(4 * 1024 * 1024, &block));
        try test_fill(&stage, &block, finish_ms);
        try stage.verify(finish_ms);
        var output: [range_bytes_max]u8 = undefined;
        _ = try stage.read_verified_range(1, &output, finish_ms);
    }
};

test "piece stage: real file verification and range capture fit a 256 KiB worker stack" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var task: StackCheck = .{ .workspace = workspace };
    const thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, StackCheck.run, .{&task});
    thread.join();
    if (task.failure) |err| return err;
}

fn canceled(_: ?*anyopaque) Io.Cancelable!void {
    return error.Canceled;
}

test "piece stage: cancellation erases captured output and invalidates the verified cache" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    const finish_ms = test_finish_ms();
    try stage.begin(try test_expected(3, "abc"));
    try stage.write_block(try stage.request(0), "abc", finish_ms);
    try stage.verify(finish_ms);
    var vtable = stage.io.vtable.*;
    vtable.checkCancel = canceled;
    stage.io.vtable = &vtable;
    var output: [3]u8 = @splat(1);
    try std.testing.expectError(error.Canceled, stage.read_verified_range(0, &output, finish_ms));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &output);
    try std.testing.expect(!stage.ready());
}

test "piece stage: short final piece uses fixed Merkle height and nonaligned capture" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    const first: [block_bytes_max]u8 = @splat(0x11);
    const second: [block_bytes_max]u8 = @splat(0x22);
    const final: [17]u8 = @splat(0x33);
    var hashes: [4]merkle.Hash = undefined;
    Sha256.hash(&first, &hashes[0], .{});
    Sha256.hash(&second, &hashes[1], .{});
    Sha256.hash(&final, &hashes[2], .{});
    hashes[3] = @splat(0);
    const root = merkle.parent(
        merkle.parent(hashes[0], hashes[1]),
        merkle.parent(hashes[2], hashes[3]),
    );
    const finish_ms = test_finish_ms();
    try stage.begin(.{
        .piece_index = 4,
        .data_length_bytes = first.len + second.len + final.len,
        .merkle = .{ .root = root, .height = 2 },
    });
    try stage.write_block(try stage.request(2), &final, finish_ms);
    try stage.write_block(try stage.request(0), &first, finish_ms);
    try stage.write_block(try stage.request(1), &second, finish_ms);
    try stage.verify(finish_ms);
    var output: [8]u8 = undefined;
    _ = try stage.read_verified_range(block_bytes_max - 3, &output, finish_ms);
    const wanted = [_]u8{ 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x22 };
    try std.testing.expectEqualSlices(u8, &wanted, &output);
}

test "piece stage: oversized output errors erase only a bounded prefix and retain sentinels" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    const finish_ms = test_finish_ms();
    try stage.begin(try test_expected(3, "abc"));
    try stage.write_block(try stage.request(0), "abc", finish_ms);
    try stage.verify(finish_ms);
    var buffer: [range_bytes_max + 10]u8 = @splat(0x7b);
    const output = buffer[1 .. buffer.len - 1];
    try std.testing.expectError(error.InvalidBlockRange, stage.read_verified_range(
        0,
        output,
        finish_ms,
    ));
    try std.testing.expectEqual(@as(u8, 0x7b), buffer[0]);
    for (output[0..range_bytes_max]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    for (buffer[range_bytes_max + 1 ..]) |byte|
        try std.testing.expectEqual(@as(u8, 0x7b), byte);
    @memset(&buffer, 0x7b);
    try std.testing.expectError(error.InvalidBlockRange, stage.read_verified_block(
        try stage.request(0),
        output,
        finish_ms,
    ));
    try std.testing.expectEqual(@as(u8, 0x7b), buffer[0]);
    for (output[0..range_bytes_max]) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    for (buffer[range_bytes_max + 1 ..]) |byte|
        try std.testing.expectEqual(@as(u8, 0x7b), byte);
    try std.testing.expect(stage.ready());
}

const WriteExhaustion = struct {
    base: Io,
    target: Io.File,
    successful_writes_max: u32,
    partial_bytes: usize = 0,
    writes: u32 = 0,

    fn context(userdata: ?*anyopaque) *WriteExhaustion {
        return @ptrCast(@alignCast(userdata.?));
    }

    fn check_cancel(userdata: ?*anyopaque) Io.Cancelable!void {
        try context(userdata).base.checkCancel();
    }

    fn now(userdata: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
        return clock.now(context(userdata).base);
    }

    fn read(
        userdata: ?*anyopaque,
        file: Io.File,
        data: []const []u8,
        offset: u64,
    ) Io.File.ReadPositionalError!usize {
        return file.readPositional(context(userdata).base, data, offset);
    }

    fn write(
        userdata: ?*anyopaque,
        file: Io.File,
        header: []const u8,
        data: []const []const u8,
        splat: usize,
        offset: u64,
    ) Io.File.WritePositionalError!usize {
        const self = context(userdata);
        if (file.handle == self.target.handle) {
            if (self.writes == self.successful_writes_max) return error.NoSpaceLeft;
            self.writes += 1;
            if (self.partial_bytes != 0 and header.len == 0 and data.len == 1 and splat == 1) {
                const bytes = data[0][0..@min(self.partial_bytes, data[0].len)];
                return file.writePositional(self.base, &.{bytes}, offset);
            }
        }
        return self.base.vtable.fileWritePositional(
            self.base.userdata,
            file,
            header,
            data,
            splat,
            offset,
        );
    }

    fn vtable(base: Io) Io.VTable {
        var result = base.vtable.*;
        result.checkCancel = check_cancel;
        result.now = now;
        result.fileReadPositional = read;
        result.fileWritePositional = write;
        return result;
    }
};

test "piece stage: partial write exhaustion never marks a block received or ready" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    try stage.begin(try test_expected(3, "abc"));
    var context: WriteExhaustion = .{
        .base = io,
        .target = stage.file.?,
        .successful_writes_max = 1,
        .partial_bytes = 2,
    };
    var vtable = WriteExhaustion.vtable(io);
    stage.io = .{ .userdata = &context, .vtable = &vtable };
    defer stage.io = io;
    try std.testing.expectError(error.NoSpaceLeft, stage.write_block(
        try stage.request(0),
        "abc",
        test_finish_ms(),
    ));
    try std.testing.expectEqual(.failed, stage.phase);
    try std.testing.expect(!stage.ready());
    try std.testing.expect(!try stage.has_block(0));
    try std.testing.expectEqual(@as(u32, 0), stage.received_count);
    try std.testing.expectEqual(@as(u64, 2), (try stage.file.?.stat(io)).size);
}

test "piece stage: commit exhaustion leaves an authenticated incomplete prefix without readiness" {
    const io = testing_io;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var stage = try test_open(workspace);
    defer stage.close();
    const block: [block_bytes_max]u8 = @splat(0x5a);
    const deadline = test_finish_ms();
    try stage.begin(try test_expected(2 * block_bytes_max, &block));
    try test_fill(&stage, &block, deadline);
    try stage.verify(deadline);
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const output = try temporary.dir.createFile(io, "target", .{ .read = true });
    defer output.close(io);
    var context: WriteExhaustion = .{
        .base = io,
        .target = output,
        .successful_writes_max = 1,
    };
    var vtable = WriteExhaustion.vtable(io);
    stage.io = .{ .userdata = &context, .vtable = &vtable };
    defer stage.io = io;
    try std.testing.expectError(error.NoSpaceLeft, stage.commit(
        .{ .single = output },
        0,
        deadline,
    ));
    try std.testing.expectEqual(.failed, stage.phase);
    try std.testing.expect(!stage.ready());
    try std.testing.expectEqual(@as(u64, block_bytes_max), (try output.stat(io)).size);
    var actual: [block_bytes_max]u8 = undefined;
    try std.testing.expectEqual(block_bytes_max, try output.readPositionalAll(io, &actual, 0));
    try std.testing.expectEqualSlices(u8, &block, &actual);
    try std.testing.expectEqual(@as(u32, 1), context.writes);
}

const FuzzCycle = struct {
    stage: *Stage,
    source: []const u8,
    expected: Expected,
    received: [3]bool = @splat(false),
    verified: bool = false,
    failed: bool = false,
    deadline_ms: i64,

    fn count(self: *const FuzzCycle) usize {
        return self.source.len / block_bytes_max +
            @intFromBool(self.source.len % block_bytes_max != 0);
    }

    fn reset(self: *FuzzCycle) !void {
        try self.stage.begin(self.expected);
        @memset(&self.received, false);
        self.verified = false;
        self.failed = false;
    }

    fn receive(self: *FuzzCycle, index: usize, conflicting: bool) !void {
        const start = index * block_bytes_max;
        const bytes = self.source[start..@min(start + block_bytes_max, self.source.len)];
        const requested: wire.Request = .{
            .piece_index = 7,
            .begin_bytes = @intCast(start),
            .length_bytes = @intCast(bytes.len),
        };
        try std.testing.expectEqualDeep(requested, try self.stage.request(@intCast(index)));
        var changed: [block_bytes_max]u8 = undefined;
        @memcpy(changed[0..bytes.len], bytes);
        if (conflicting) changed[0] ^= 1;
        const supplied = if (conflicting) changed[0..bytes.len] else bytes;
        if (self.verified or self.failed) {
            try std.testing.expectError(error.StageNotReceiving, self.stage.write_block(
                requested,
                supplied,
                self.deadline_ms,
            ));
        } else if (conflicting and self.received[index]) {
            try std.testing.expectError(error.ConflictingBlock, self.stage.write_block(
                requested,
                supplied,
                self.deadline_ms,
            ));
            self.failed = true;
        } else {
            try self.stage.write_block(requested, bytes, self.deadline_ms);
            self.received[index] = true;
        }
    }

    fn verify(self: *FuzzCycle) !void {
        if (self.verified or self.failed) {
            return std.testing.expectError(error.StageNotReceiving, self.stage.verify(
                self.deadline_ms,
            ));
        }
        for (self.received[0..self.count()]) |received| {
            if (!received) return std.testing.expectError(error.MissingBlocks, self.stage.verify(
                self.deadline_ms,
            ));
        }
        try self.stage.verify(self.deadline_ms);
        self.verified = true;
    }

    fn capture(self: *FuzzCycle, begin: u32) !void {
        var output: [17]u8 = @splat(0xa5);
        const length = @min(output.len, self.source.len);
        const target = output[0..length];
        if (!self.verified) {
            try std.testing.expectError(error.StageNotVerified, self.stage.read_verified_range(
                begin,
                target,
                self.deadline_ms,
            ));
            for (target) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
        } else if (begin >= self.source.len or length > self.source.len - begin) {
            try std.testing.expectError(error.InvalidBlockRange, self.stage.read_verified_range(
                begin,
                target,
                self.deadline_ms,
            ));
            for (target) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
        } else {
            const bytes = try self.stage.read_verified_range(begin, target, self.deadline_ms);
            try std.testing.expectEqualSlices(u8, self.source[begin..][0..length], bytes);
        }
    }

    fn invariant(self: *const FuzzCycle) !void {
        var received_count: u32 = 0;
        try std.testing.expectEqual(self.count(), self.stage.block_count());
        for (self.received[0..self.count()], 0..) |received, index| {
            try std.testing.expectEqual(received, try self.stage.has_block(@intCast(index)));
            received_count += @intFromBool(received);
        }
        try std.testing.expectEqual(received_count, self.stage.received_count);
        try std.testing.expectEqual(self.verified, self.stage.ready());
        if (self.failed) try std.testing.expectEqual(.failed, self.stage.phase);
    }
};

fn fuzz_admission(cycle: *FuzzCycle, smith: *std.testing.Smith) !void {
    if (smith.value(bool)) {
        var expected = cycle.expected;
        expected.data_length_bytes = piece_bytes_max + 1 + @as(u32, @intCast(smith.index(1024)));
        try std.testing.expectError(error.PieceTooLarge, cycle.stage.begin(expected));
        try std.testing.expect(!cycle.stage.ready());
        try cycle.reset();
    } else {
        const index: u32 = if (smith.value(bool))
            @intCast(cycle.count() + smith.index(4))
        else
            std.math.maxInt(u32);
        try std.testing.expectError(error.InvalidBlockRange, cycle.stage.request(index));
        try std.testing.expectError(error.InvalidBlockRange, cycle.stage.has_block(index));
    }
}

fn fuzz_wrong_hash(cycle: *FuzzCycle, smith: *std.testing.Smith) !void {
    try cycle.reset();
    var expected = cycle.expected;
    expected.sha1.?[smith.index(20)] ^= 1;
    try cycle.stage.begin(expected);
    for (0..cycle.count()) |index| try cycle.receive(index, false);
    try std.testing.expectError(error.HashMismatch, cycle.stage.verify(cycle.deadline_ms));
    cycle.failed = true;
    try cycle.invariant();
    try cycle.capture(0);
}

fn fuzz_finish_cycle(cycle: *FuzzCycle, smith: *std.testing.Smith) !void {
    if (smith.value(bool)) try fuzz_wrong_hash(cycle, smith);
    try cycle.reset();
    const count = cycle.count();
    const first = smith.index(count);
    for (0..count) |offset| try cycle.receive((first + count - offset) % count, false);
    try cycle.receive(first, false);
    try cycle.verify();
    try cycle.invariant();
    try cycle.capture(0);
    try cycle.capture(@intCast(cycle.source.len - @min(cycle.source.len, 17)));
    if (smith.value(bool)) {
        const offset = smith.index(cycle.source.len);
        const bad: [1]u8 = .{cycle.source[offset] ^ 1};
        try cycle.stage.file.?.writePositionalAll(cycle.stage.io, &bad, offset);
        var output: [1]u8 = @splat(0xa5);
        try std.testing.expectError(error.StageIntegrityMismatch, cycle.stage.read_verified_range(
            @intCast(offset),
            &output,
            cycle.deadline_ms,
        ));
        try std.testing.expectEqual(@as(u8, 0), output[0]);
        cycle.verified = false;
        cycle.failed = true;
        try cycle.invariant();
    }
}

fn fuzz_cycle(workspace: *Workspace, smith: *std.testing.Smith) !void {
    var source: [3 * block_bytes_max]u8 = undefined;
    const length = smith.index(3) * block_bytes_max + smith.index(block_bytes_max) + 1;
    const seed = smith.value(u8);
    for (source[0..length], 0..) |*byte, index| byte.* = seed +% @as(u8, @truncate(index));
    var hash: [20]u8 = undefined;
    Sha1.hash(source[0..length], &hash, .{});
    var stage = try test_open(workspace);
    defer stage.close();
    var cycle: FuzzCycle = .{
        .stage = &stage,
        .source = source[0..length],
        .expected = .{ .piece_index = 7, .data_length_bytes = @intCast(length), .sha1 = hash },
        .deadline_ms = test_finish_ms(),
    };
    try cycle.reset();
    try cycle.capture(0);
    for (0..12) |_| {
        switch (smith.index(7)) {
            0 => try cycle.receive(smith.index(cycle.count()), false),
            1 => try cycle.receive(smith.index(cycle.count()), true),
            2 => try cycle.verify(),
            3 => try cycle.capture(if (smith.value(bool)) smith.value(u32) else 0),
            4 => try fuzz_admission(&cycle, smith),
            5 => try cycle.reset(),
            6 => try cycle.capture(@intCast(smith.index(length))),
            else => return error.TestUnexpectedResult,
        }
        try cycle.invariant();
    }
    try fuzz_finish_cycle(&cycle, smith);
}

test "piece stage: bounded lifecycle fuzz preserves received model and authenticated publication" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.fuzz(workspace, fuzz_cycle, .{});
}
