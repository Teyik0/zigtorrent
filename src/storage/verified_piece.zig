const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const Io = std.Io;
const files = @import("files.zig");
const metainfo = @import("../torrent/metainfo.zig");
const piece = @import("../torrent/piece.zig");

pub const piece_bytes_max = 64 * 1024 * 1024;
pub const block_bytes_max = 16384;
pub const range_bytes_max = 65536;
pub const Range = struct { piece_index: u32, begin_bytes: u32, length_bytes: u32 };
const Capture = struct { range: Range, output: []u8 };

pub fn verify_storage(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    piece_index: u32,
    scratch: []u8,
    deadline_ms: i64,
) !void {
    const info = try prepare(torrent, piece_index, scratch);
    try scan(io, storage, torrent, info, scratch, null, deadline_ms);
}

pub fn capture(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    range: Range,
    output: []u8,
    scratch: []u8,
    deadline_ms: i64,
) ![]const u8 {
    errdefer @memset(output[0..@min(output.len, range_bytes_max)], 0);
    try validate_request(range, output);
    if (overlaps(output, scratch) or overlaps(output, torrent.source))
        return error.OverlappingBuffers;
    const info = try prepare(torrent, range.piece_index, scratch);
    try validate_within(info, range);
    const target = output[0..range.length_bytes];
    try scan(io, storage, torrent, info, scratch, .{
        .range = range,
        .output = target,
    }, deadline_ms);
    return target;
}

pub fn read_trusted(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    range: Range,
    output: []u8,
) ![]const u8 {
    try validate_request(range, output);
    if (overlaps(output, torrent.source)) return error.OverlappingBuffers;
    if (torrent.piece_length_bytes == 0) return error.InvalidPieceLength;
    if (torrent.piece_length_bytes > piece_bytes_max) return error.PieceTooLarge;
    const info = try piece.info(torrent, range.piece_index);
    try validate_within(info, range);
    const piece_start = std.math.mul(u64, info.index, torrent.piece_length_bytes) catch
        return error.InvalidRange;
    const start = std.math.add(u64, piece_start, range.begin_bytes) catch
        return error.InvalidRange;
    const target = output[0..range.length_bytes];
    if (try storage.read(io, target, start) != target.len) return error.FileLengthMismatch;
    return target;
}

pub const SourceSpan = struct { start_bytes: u64, length_bytes: u64 };

pub fn unchanged_since(
    io: Io,
    storage: files.Storage,
    epoch: Io.Timestamp,
    span: SourceSpan,
) bool {
    return switch (storage) {
        .single => |file| stat_before(file.stat(io) catch |err| return unknown(io, err), epoch),
        .multi => |workspace| entries_unchanged_since(io, workspace, epoch, span),
    };
}

fn entries_unchanged_since(
    io: Io,
    workspace: *files.Workspace,
    epoch: Io.Timestamp,
    span: SourceSpan,
) bool {
    const entries = workspace.active_entries();
    const end_bytes = span.start_bytes +| span.length_bytes;
    var index = files.first_entry_at(entries, span.start_bytes);
    while (index < entries.len and entries[index].offset_bytes < end_bytes) : (index += 1) {
        const entry = entries[index];
        if (entry.virtual or entry.length_bytes == 0) continue;
        const stat = files.entry_stat(io, workspace, index) catch |err| return unknown(io, err);
        if (!stat_before(stat, epoch)) return false;
    }
    return true;
}

fn unknown(io: Io, failure: anyerror) bool {
    if (failure == error.Canceled) io.recancel();
    return false;
}

fn stat_before(stat: Io.File.Stat, epoch: Io.Timestamp) bool {
    return stat.mtime.nanoseconds < epoch.nanoseconds and
        stat.ctime.nanoseconds < epoch.nanoseconds;
}

fn validate_request(range: Range, output: []const u8) !void {
    if (output.len > range_bytes_max or range.length_bytes == 0 or
        range.length_bytes > range_bytes_max or range.length_bytes > output.len)
        return error.InvalidBlockRange;
}

fn validate_within(info: piece.Info, range: Range) !void {
    if (range.begin_bytes >= info.length_bytes or
        range.length_bytes > info.length_bytes - range.begin_bytes)
        return error.InvalidBlockRange;
}

fn prepare(torrent: metainfo.Torrent, index: u32, scratch: []u8) !piece.Info {
    if (torrent.piece_length_bytes == 0) return error.InvalidPieceLength;
    if (torrent.piece_length_bytes > piece_bytes_max) return error.PieceTooLarge;
    const info = try piece.info(torrent, index);
    if (info.length_bytes == 0) return error.InvalidMetadata;
    if (scratch.len < @min(info.length_bytes, block_bytes_max)) return error.BufferTooSmall;
    if (overlaps(scratch, torrent.source)) return error.OverlappingBuffers;
    return info;
}

fn scan(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    info: piece.Info,
    scratch: []u8,
    captured: ?Capture,
    deadline_ms: i64,
) !void {
    const start = std.math.mul(u64, info.index, torrent.piece_length_bytes) catch
        return error.InvalidRange;
    _ = std.math.add(u64, start, info.length_bytes) catch return error.InvalidRange;
    var sha1 = Sha1.init(.{});
    var offset: u32 = 0;
    while (offset < info.length_bytes) {
        try check(io, deadline_ms);
        const count = @min(block_bytes_max, info.length_bytes - offset);
        const bytes = scratch[0..count];
        if (try storage.read(io, bytes, start + offset) != count) return error.FileLengthMismatch;
        try check(io, deadline_ms);
        sha1.update(bytes);
        if (captured) |target| capture_chunk(target, bytes, offset);
        offset += count;
    }
    var actual: [20]u8 = undefined;
    sha1.final(&actual);
    try check(io, deadline_ms);
    if (!std.mem.eql(u8, &actual, &info.hash)) return error.HashMismatch;
}

fn capture_chunk(target: Capture, bytes: []const u8, offset: u32) void {
    const begin = @max(offset, target.range.begin_bytes);
    const end = @min(
        offset + bytes.len,
        @as(usize, target.range.begin_bytes) + target.range.length_bytes,
    );
    if (begin >= end) return;
    const source = bytes[begin - offset .. end - offset];
    @memcpy(target.output[begin - target.range.begin_bytes ..][0..source.len], source);
}

fn check(io: Io, deadline_ms: i64) !void {
    try io.checkCancel();
    if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return error.Timeout;
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const a = @intFromPtr(left.ptr);
    const b = @intFromPtr(right.ptr);
    return if (a <= b) b - a < left.len else a - b < right.len;
}

fn test_torrent(hash: *const [20]u8, length: u64) metainfo.Torrent {
    return .{
        .source = hash,
        .files = &.{},
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = 20 },
        .length_bytes = length,
        .piece_length_bytes = length,
        .info_hash = @splat(0),
    };
}

fn test_deadline() i64 {
    return Io.Clock.awake.now(testing_io).toMilliseconds() + 60000;
}

fn write_fixture(file: Io.File, length: u32, block: []const u8) ![20]u8 {
    var sha1 = std.crypto.hash.Sha1.init(.{});
    var offset: u32 = 0;
    while (offset < length) {
        const count = @min(length - offset, block.len);
        try file.writePositionalAll(testing_io, block[0..count], offset);
        sha1.update(block[0..count]);
        offset += @intCast(count);
    }
    var hash: [20]u8 = undefined;
    sha1.final(&hash);
    return hash;
}

test "verified piece: four and sixty four MiB files verify and capture nonaligned ranges" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var block: [block_bytes_max]u8 = undefined;
    for (&block, 0..) |*byte, index| byte.* = @intCast(index % 251);
    var scratch: [block_bytes_max]u8 = undefined;
    var output: [range_bytes_max]u8 = undefined;
    const storage: files.Storage = .{ .single = file };
    const deadline = test_deadline();
    for ([_]u32{ 4 * 1024 * 1024, piece_bytes_max }) |length| {
        const hash = try write_fixture(file, length, &block);
        const torrent = test_torrent(&hash, length);
        try verify_storage(io, storage, torrent, 0, &scratch, deadline);
        const bytes = try capture(io, storage, torrent, .{
            .piece_index = 0,
            .begin_bytes = 17,
            .length_bytes = output.len,
        }, &output, &scratch, deadline);
        for (bytes, 0..) |byte, index|
            try std.testing.expectEqual(block[(17 + index) % block.len], byte);
    }
}

test "verified piece: cross file capture detects mutation outside the requested range every call" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const first = try temporary.dir.createFile(io, "first", .{ .read = true });
    defer first.close(io);
    const second = try temporary.dir.createFile(io, "second", .{ .read = true });
    defer second.close(io);
    try first.writePositionalAll(io, "abc", 0);
    try second.writePositionalAll(io, "defgh", 0);
    var workspace: files.Workspace = .{ .count = 2, .total_bytes = 8 };
    workspace.entries[0] = .{ .file = first, .offset_bytes = 0, .length_bytes = 3 };
    workspace.entries[1] = .{ .file = second, .offset_bytes = 3, .length_bytes = 5 };
    const storage: files.Storage = .{ .multi = &workspace };
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abcdefgh", &hash, .{});
    const torrent = test_torrent(&hash, 8);
    var scratch: [8]u8 = undefined;
    var output: [3]u8 = undefined;
    const range: Range = .{ .piece_index = 0, .begin_bytes = 2, .length_bytes = 3 };
    const deadline = test_deadline();
    try std.testing.expectEqualStrings("cde", try capture(
        io,
        storage,
        torrent,
        range,
        &output,
        &scratch,
        deadline,
    ));
    try second.writePositionalAll(io, "x", 4);
    try std.testing.expectError(error.HashMismatch, capture(
        io,
        storage,
        torrent,
        range,
        &output,
        &scratch,
        deadline,
    ));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &output);
    try second.writePositionalAll(io, "h", 4);
    try std.testing.expectEqualStrings("cde", try capture(
        io,
        storage,
        torrent,
        range,
        &output,
        &scratch,
        deadline,
    ));
    try second.setLength(io, 4);
    try std.testing.expectError(error.FileLengthMismatch, capture(
        io,
        storage,
        torrent,
        range,
        &output,
        &scratch,
        deadline,
    ));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &output);
}

test "verified piece: trusted reads return the range without hashing the whole piece" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    try file.writePositionalAll(io, "abcdefgh", 0);
    const hash: [20]u8 = @splat(0);
    var torrent = test_torrent(&hash, 8);
    torrent.piece_length_bytes = 4;
    torrent.pieces = .{ .start = 0, .end = 40 };
    const both: [40]u8 = @splat(0);
    torrent.source = &both;
    const storage: files.Storage = .{ .single = file };
    var output: [4]u8 = undefined;
    const range: Range = .{ .piece_index = 1, .begin_bytes = 1, .length_bytes = 2 };
    const trusted = try read_trusted(io, storage, torrent, range, &output);
    try std.testing.expectEqualStrings("fg", trusted);
    const past_end: Range = .{ .piece_index = 1, .begin_bytes = 3, .length_bytes = 2 };
    try std.testing.expectError(
        error.InvalidBlockRange,
        read_trusted(io, storage, torrent, past_end, &output),
    );
    try std.testing.expectError(error.InvalidBlockRange, read_trusted(io, storage, torrent, .{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 0,
    }, &output));
    try file.setLength(io, 6);
    try std.testing.expectError(
        error.FileLengthMismatch,
        read_trusted(io, storage, torrent, range, &output),
    );
}

test "verified piece: sources written at or after the trust epoch are not unchanged" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    try file.writePositionalAll(io, "abcd", 0);
    const stat = try file.stat(io);
    const storage: files.Storage = .{ .single = file };
    const span: SourceSpan = .{ .start_bytes = 0, .length_bytes = 4 };
    const newest_ns = @max(stat.mtime.nanoseconds, stat.ctime.nanoseconds);
    try std.testing.expect(unchanged_since(io, storage, .fromNanoseconds(newest_ns + 1), span));
    try std.testing.expect(!unchanged_since(io, storage, .fromNanoseconds(newest_ns), span));
    try std.testing.expect(!unchanged_since(io, storage, .fromNanoseconds(0), span));
    try std.testing.expect(stat_before(stat, .fromNanoseconds(newest_ns + 1)));
    var touched = stat;
    touched.ctime = .fromNanoseconds(newest_ns + 1);
    try std.testing.expect(!stat_before(touched, .fromNanoseconds(newest_ns + 1)));
}

fn check_while_stopped(io: Io, storage: files.Storage) Io.Cancelable!bool {
    io.sleep(.fromSeconds(60), .awake) catch io.recancel();
    const span: SourceSpan = .{ .start_bytes = 0, .length_bytes = 4 };
    const unchanged = unchanged_since(io, storage, .fromNanoseconds(std.math.maxInt(i64)), span);
    try io.checkCancel();
    return unchanged;
}

test "verified piece: a stop order that interrupts the source check still stops the task" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    try file.writePositionalAll(io, "abcd", 0);
    var checking = try io.concurrent(check_while_stopped, .{ io, .{ .single = file } });
    try std.testing.expectError(error.Canceled, checking.cancel(io));
}

test "verified piece: invalid metadata ranges and overlapping buffers fail before storage access" {
    const io = testing_io;
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    const torrent = test_torrent(&hash, 3);
    var scratch: [3]u8 = undefined;
    var output: [3]u8 = @splat(1);
    const range: Range = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    const deadline = test_deadline();
    try std.testing.expectError(error.BufferTooSmall, capture(
        io,
        undefined,
        torrent,
        range,
        &output,
        scratch[0..2],
        deadline,
    ));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &output);
    var invalid = torrent;
    invalid.pieces.end = 21;
    try std.testing.expectError(error.InvalidMetadata, verify_storage(
        io,
        undefined,
        invalid,
        0,
        &scratch,
        deadline,
    ));
    invalid = torrent;
    invalid.piece_length_bytes = piece_bytes_max + 1;
    try std.testing.expectError(error.PieceTooLarge, verify_storage(
        io,
        undefined,
        invalid,
        0,
        &scratch,
        deadline,
    ));
    try std.testing.expectError(error.InvalidPieceIndex, verify_storage(
        io,
        undefined,
        torrent,
        1,
        &scratch,
        deadline,
    ));
    try std.testing.expectError(error.OverlappingBuffers, capture(
        io,
        undefined,
        torrent,
        range,
        &scratch,
        &scratch,
        deadline,
    ));
    var bad_range = range;
    bad_range.begin_bytes = 2;
    try std.testing.expectError(error.InvalidBlockRange, capture(
        io,
        undefined,
        torrent,
        bad_range,
        &output,
        &scratch,
        deadline,
    ));
    try std.testing.expectError(error.Timeout, capture(
        io,
        undefined,
        torrent,
        range,
        &output,
        &scratch,
        0,
    ));
}

test "verified piece: oversized output clears only the bounded prefix with sentinels intact" {
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    const torrent = test_torrent(&hash, 3);
    var scratch: [3]u8 = undefined;
    var buffer: [range_bytes_max + 10]u8 = @splat(0xab);
    try std.testing.expectError(error.InvalidBlockRange, capture(
        testing_io,
        undefined,
        torrent,
        .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 },
        buffer[1 .. buffer.len - 1],
        &scratch,
        test_deadline(),
    ));
    try std.testing.expectEqual(@as(u8, 0xab), buffer[0]);
    for (buffer[1 .. range_bytes_max + 1]) |byte|
        try std.testing.expectEqual(@as(u8, 0), byte);
    for (buffer[range_bytes_max + 1 ..]) |byte|
        try std.testing.expectEqual(@as(u8, 0xab), byte);
}

const ReadMutation = struct {
    base: Io,
    reads: u32 = 0,
    mutate: bool = false,
    cancel_after_read: bool = false,

    fn context(userdata: ?*anyopaque) *ReadMutation {
        return @ptrCast(@alignCast(userdata.?));
    }

    fn check_cancel(userdata: ?*anyopaque) Io.Cancelable!void {
        const self = context(userdata);
        if (self.cancel_after_read and self.reads != 0) return error.Canceled;
        try self.base.checkCancel();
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
        const self = context(userdata);
        const count = try file.readPositional(self.base, data, offset);
        self.reads += 1;
        if (self.mutate) file.writePositionalAll(self.base, "x", 0) catch
            return error.Unexpected;
        return count;
    }
};

test "verified piece: capture borrows the authenticated scan bytes without a second disk read" {
    const base = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(base, "source", .{ .read = true });
    defer file.close(base);
    try file.writePositionalAll(base, "abc", 0);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    const torrent = test_torrent(&hash, 3);
    var context: ReadMutation = .{ .base = base, .mutate = true };
    var vtable = base.vtable.*;
    vtable.checkCancel = ReadMutation.check_cancel;
    vtable.now = ReadMutation.now;
    vtable.fileReadPositional = ReadMutation.read;
    const io: Io = .{ .userdata = &context, .vtable = &vtable };
    var scratch: [3]u8 = undefined;
    var output: [3]u8 = undefined;
    const range: Range = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    const storage: files.Storage = .{ .single = file };
    try std.testing.expectEqualStrings("abc", try capture(
        io,
        storage,
        torrent,
        range,
        &output,
        &scratch,
        test_deadline(),
    ));
    try std.testing.expectEqual(@as(u32, 1), context.reads);
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(base, &scratch, 0));
    try std.testing.expectEqualStrings("xbc", &scratch);
    context.mutate = false;
    context.cancel_after_read = true;
    context.reads = 0;
    try std.testing.expectError(error.Canceled, capture(
        io,
        storage,
        torrent,
        range,
        &output,
        &scratch,
        test_deadline(),
    ));
    try std.testing.expectEqual(@as(u32, 1), context.reads);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &output);
}
