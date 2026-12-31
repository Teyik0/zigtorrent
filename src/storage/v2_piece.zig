const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const Io = std.Io;
const files = @import("files.zig");
const stage = @import("piece_stage.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const layout = @import("../torrent/v2_layout.zig");
const merkle = @import("../torrent/merkle.zig");
const Sha256 = @import("../crypto/sha256.zig").Sha256;

pub const block_bytes_max = 16384;
pub const range_bytes_max = 65536;
pub const Range = struct { piece_index: u32, begin_bytes: u32, length_bytes: u32 };
const Capture = struct { range: Range, output: []u8 };
const Prepared = struct { piece: layout.Piece, expected: stage.Expected };
const ScanOptions = struct { captured: ?Capture = null, leaves: ?[]merkle.Hash = null };
pub const leaves_max = stage.blocks_max;

pub fn expected(torrent: metainfo.Torrent, index: u32) !stage.Expected {
    try layout.validate_native(torrent);
    return expected_validated(torrent, index);
}

pub fn expected_validated(torrent: metainfo.Torrent, index: u32) !stage.Expected {
    const piece = try layout.info_native(torrent, index);
    const file = torrent.files[piece.file_index];
    const blocks = piece.length_bytes / block_bytes_max +
        @intFromBool(piece.length_bytes % block_bytes_max != 0);
    const height: u6 = if (file.length_bytes > torrent.piece_length_bytes)
        try merkle.piece_height(torrent.piece_length_bytes)
    else if (blocks == 1)
        0
    else
        @intCast(32 - @clz(blocks - 1));
    const sha1: ?[20]u8 = if (torrent.hybrid) |hybrid| value: {
        const first = @as(usize, hybrid.pieces.start) + @as(usize, index) * 20;
        break :value torrent.source[first..][0..20].*;
    } else null;
    const root = try layout.expected_piece_root_native(torrent, piece);
    return .{
        .piece_index = index,
        .data_length_bytes = piece.length_bytes,
        .sha1 = sha1,
        .sha1_length_bytes = try layout.upload_length_native(torrent, piece),
        .merkle = .{ .root = root, .height = height },
    };
}

pub fn verify_storage(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    index: u32,
    scratch: []u8,
    deadline_ms: i64,
) !void {
    try check(io, deadline_ms);
    const prepared = try prepare(torrent, index, scratch);
    try scan(io, storage, prepared, scratch, .{}, deadline_ms);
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
    if (overlaps(output, scratch) or metadata_overlap(output, torrent))
        return error.OverlappingBuffers;
    errdefer @memset(output[0..@min(output.len, range_bytes_max)], 0);
    if (output.len > range_bytes_max or range.length_bytes == 0 or
        range.length_bytes > range_bytes_max or range.length_bytes > output.len)
        return error.InvalidBlockRange;
    try check(io, deadline_ms);
    const prepared = try prepare(torrent, range.piece_index, scratch);
    if (range.begin_bytes >= prepared.piece.length_bytes or
        range.length_bytes > prepared.piece.length_bytes - range.begin_bytes)
        return error.InvalidBlockRange;
    const target = output[0..range.length_bytes];
    try scan(io, storage, prepared, scratch, .{
        .captured = .{ .range = range, .output = target },
    }, deadline_ms);
    return target;
}

pub fn read_hashes(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    index: u32,
    leaves: []merkle.Hash,
    scratch: []u8,
    deadline_ms: i64,
) !usize {
    const bytes = std.mem.sliceAsBytes(leaves);
    if (overlaps(bytes, scratch) or metadata_overlap(bytes, torrent))
        return error.OverlappingBuffers;
    const bounded = leaves[0..@min(leaves.len, leaves_max)];
    errdefer @memset(bounded, @as(merkle.Hash, @splat(0)));
    if (leaves.len > leaves_max) return error.BufferTooSmall;
    try check(io, deadline_ms);
    const prepared = try prepare(torrent, index, scratch);
    const count = prepared.piece.length_bytes / block_bytes_max +
        @intFromBool(prepared.piece.length_bytes % block_bytes_max != 0);
    if (leaves.len < count) return error.BufferTooSmall;
    @memset(leaves, @as(merkle.Hash, @splat(0)));
    try scan(io, storage, prepared, scratch, .{ .leaves = leaves }, deadline_ms);
    return count;
}

fn prepare(torrent: metainfo.Torrent, index: u32, scratch: []u8) !Prepared {
    const authenticated = try expected(torrent, index);
    if (scratch.len < @min(authenticated.data_length_bytes, block_bytes_max))
        return error.BufferTooSmall;
    if (metadata_overlap(scratch, torrent)) return error.OverlappingBuffers;
    return .{ .piece = try layout.info_native(torrent, index), .expected = authenticated };
}

fn scan(
    io: Io,
    storage: files.Storage,
    prepared: Prepared,
    scratch: []u8,
    options: ScanOptions,
    deadline_ms: i64,
) !void {
    const wanted = prepared.expected;
    var builder = try merkle.Builder.init(wanted.data_length_bytes);
    var sha1 = Sha1.init(.{});
    var offset: u32 = 0;
    while (offset < wanted.data_length_bytes) {
        try check(io, deadline_ms);
        const count = @min(block_bytes_max, wanted.data_length_bytes - offset);
        const bytes = scratch[0..count];
        const position = std.math.add(u64, prepared.piece.storage_offset_bytes, offset) catch
            return error.InvalidRange;
        if (try storage.read(io, bytes, position) != count) return error.FileLengthMismatch;
        try check(io, deadline_ms);
        try builder.update(bytes);
        if (wanted.sha1 != null) sha1.update(bytes);
        if (options.captured) |target| capture_chunk(target, bytes, offset);
        if (options.leaves) |leaves| {
            Sha256.hash(bytes, &leaves[offset / block_bytes_max], .{});
        }
        offset += count;
    }
    const tree = wanted.merkle orelse return error.InvalidMetadata;
    const actual = try builder.finish_at_height(tree.height);
    if (!std.mem.eql(u8, &actual, &tree.root)) return error.HashMismatch;
    try verify_sha1(io, wanted, &sha1, scratch, deadline_ms);
    try check(io, deadline_ms);
}

fn verify_sha1(
    io: Io,
    wanted: stage.Expected,
    digest: *Sha1,
    scratch: []u8,
    deadline_ms: i64,
) !void {
    const hash = wanted.sha1 orelse return;
    if (wanted.sha1_length_bytes < wanted.data_length_bytes) return error.InvalidMetadata;
    var padding = wanted.sha1_length_bytes - wanted.data_length_bytes;
    const zeros = scratch[0..@min(block_bytes_max, scratch.len)];
    if (padding != 0) @memset(zeros, 0);
    while (padding != 0) {
        try check(io, deadline_ms);
        const count = @min(zeros.len, padding);
        digest.update(zeros[0..count]);
        padding -= @intCast(count);
    }
    var actual: [20]u8 = undefined;
    digest.final(&actual);
    if (!std.mem.eql(u8, &actual, &hash)) return error.HashMismatch;
}

fn capture_chunk(target: Capture, bytes: []const u8, offset: u32) void {
    const begin = @max(offset, target.range.begin_bytes);
    const end = @min(
        @as(usize, offset) + bytes.len,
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

fn metadata_overlap(bytes: []const u8, torrent: metainfo.Torrent) bool {
    return overlaps(bytes, torrent.source) or
        overlaps(bytes, std.mem.sliceAsBytes(torrent.files)) or
        overlaps(bytes, std.mem.sliceAsBytes(torrent.path_components));
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const a = @intFromPtr(left.ptr);
    const b = @intFromPtr(right.ptr);
    return if (a <= b) b - a < left.len else a - b < right.len;
}

const Fixture = struct {
    source: [188]u8 = undefined,
    entries: [2]metainfo.File = undefined,
    piece_length_bytes: u32 = undefined,

    fn init(self: *Fixture, io: Io, file: Io.File, length: u32) !void {
        self.piece_length_bytes = length;
        const height = try merkle.piece_height(length);
        const first = try write_piece(io, file, .{
            .offset = 0,
            .length = length,
            .sha1_length = length,
            .height = height,
        });
        const tail = try write_piece(io, file, .{
            .offset = length,
            .length = 32769,
            .sha1_length = length,
            .height = height,
        });
        const last = try write_piece(io, file, .{
            .offset = @as(u64, length) + 32769,
            .length = 7,
            .sha1_length = 7,
            .height = 0,
        });
        self.source[0..32].* = merkle.parent(first.root, tail.root);
        self.source[32..64].* = last.root;
        self.source[64..96].* = first.root;
        self.source[96..128].* = tail.root;
        self.source[128..148].* = first.sha1;
        self.source[148..168].* = tail.sha1;
        self.source[168..188].* = last.sha1;
        self.entries = .{
            .{
                .length_bytes = @as(u64, length) + 32769,
                .piece_start = 0,
                .piece_count = 2,
                .path_components_start = 0,
                .path_components_count = 0,
                .pieces_root = .{ .start = 0, .end = 32 },
                .piece_layer = .{ .start = 64, .end = 128 },
            },
            .{
                .length_bytes = 7,
                .piece_start = 2,
                .piece_count = 1,
                .path_components_start = 0,
                .path_components_count = 0,
                .pieces_root = .{ .start = 32, .end = 64 },
            },
        };
    }

    fn torrent(self: *const Fixture, hybrid: bool) metainfo.Torrent {
        return .{
            .source = &self.source,
            .info = .{},
            .name = .{},
            .announce = .{},
            .files = &self.entries,
            .path_components = &.{},
            .info_hash = @splat(0),
            .piece_length_bytes = self.piece_length_bytes,
            .length_bytes = @as(u64, self.piece_length_bytes) + 32769 + 7,
            .aligned_length_bytes = @as(u64, self.piece_length_bytes) * 3,
            .piece_count = 3,
            .private_torrent = false,
            .hybrid = if (hybrid) .{
                .info_hash = @splat(0),
                .pieces = .{ .start = 128, .end = 188 },
                .length_bytes = @as(u64, self.piece_length_bytes) * 2 + 7,
            } else null,
        };
    }
};

const Write = struct { offset: u64, length: u32, sha1_length: u32, height: u6 };
const Hashes = struct { root: merkle.Hash, sha1: [20]u8 };

fn write_piece(io: Io, file: Io.File, options: Write) !Hashes {
    var block: [block_bytes_max]u8 = undefined;
    for (&block, 0..) |*byte, index| byte.* = @intCast(index % 251);
    var builder = try merkle.Builder.init(options.length);
    var sha1 = std.crypto.hash.Sha1.init(.{});
    var offset: u32 = 0;
    while (offset < options.length) {
        const count = @min(block.len, options.length - offset);
        const bytes = block[0..count];
        try file.writePositionalAll(io, bytes, options.offset + offset);
        try builder.update(bytes);
        sha1.update(bytes);
        offset += @intCast(count);
    }
    const root = try builder.finish_at_height(options.height);
    @memset(&block, 0);
    var padding = options.sha1_length - options.length;
    while (padding != 0) {
        const count = @min(padding, block.len);
        sha1.update(block[0..count]);
        padding -= @intCast(count);
    }
    var hash: [20]u8 = undefined;
    sha1.final(&hash);
    return .{ .root = root, .sha1 = hash };
}

fn test_deadline() i64 {
    return Io.Clock.awake.now(testing_io).toMilliseconds() + 30000;
}

fn verify_fixture(io: Io, file: Io.File, fixture: *const Fixture, hybrid: bool) !void {
    const torrent = fixture.torrent(hybrid);
    var scratch: [block_bytes_max]u8 = undefined;
    var output: [range_bytes_max]u8 = undefined;
    const leaves = try std.testing.allocator.alloc(merkle.Hash, leaves_max);
    defer std.testing.allocator.free(leaves);
    const storage: files.Storage = .{ .single = file };
    const finish_ms = test_deadline();
    for (0..torrent.piece_count) |index| {
        try verify_storage(io, storage, torrent, @intCast(index), &scratch, finish_ms);
        const wanted = try expected(torrent, @intCast(index));
        try std.testing.expectEqual(hybrid, wanted.sha1 != null);
        const piece_height = try merkle.piece_height(torrent.piece_length_bytes);
        const actual_height: u6 = if (index == 2) 0 else piece_height;
        try std.testing.expectEqual(actual_height, wanted.merkle.?.height);
        const piece_index: u32 = @intCast(index);
        const hashes = try read_hashes(
            io,
            storage,
            torrent,
            piece_index,
            leaves,
            &scratch,
            finish_ms,
        );
        try verify_leaves(wanted.data_length_bytes, leaves, hashes);
        const count = @min(wanted.data_length_bytes - 1, output.len);
        const bytes = try capture(io, storage, torrent, .{
            .piece_index = @intCast(index),
            .begin_bytes = 1,
            .length_bytes = @intCast(count),
        }, output[0..count], &scratch, finish_ms);
        for (bytes, 0..) |byte, position| {
            const expected_byte: u8 = @intCast(((position + 1) % block_bytes_max) % 251);
            try std.testing.expectEqual(expected_byte, byte);
        }
    }
    const tail = try expected(torrent, 1);
    const virtual_length = if (hybrid) fixture.piece_length_bytes else 32769;
    try std.testing.expectEqual(virtual_length, tail.sha1_length_bytes);
}

fn verify_leaves(length_bytes: u32, leaves: []const merkle.Hash, count: usize) !void {
    const real = length_bytes / block_bytes_max +
        @intFromBool(length_bytes % block_bytes_max != 0);
    try std.testing.expectEqual(@as(usize, real), count);
    var block: [block_bytes_max]u8 = undefined;
    for (&block, 0..) |*byte, index| byte.* = @intCast(index % 251);
    const final_length = (length_bytes - 1) % block_bytes_max + 1;
    var hash: merkle.Hash = undefined;
    std.crypto.hash.sha2.Sha256.hash(block[0..final_length], &hash, .{});
    try std.testing.expectEqualSlices(u8, &hash, &leaves[count - 1]);
    if (count > 1) {
        std.crypto.hash.sha2.Sha256.hash(&block, &hash, .{});
        try std.testing.expectEqualSlices(u8, &hash, &leaves[0]);
    }
    for (leaves[count..]) |leaf|
        try std.testing.expectEqualSlices(u8, &@as(merkle.Hash, @splat(0)), &leaf);
}

test "v2 piece: real four and sixty four MiB files authenticate tails and virtual hybrid padding" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: Fixture = .{};
    for ([_]u32{ 4 * 1024 * 1024, layout.native_piece_bytes_max }) |length| {
        try fixture.init(io, file, length);
        try verify_fixture(io, file, &fixture, false);
        try verify_fixture(io, file, &fixture, true);
        try std.testing.expectError(error.PieceTooLarge, layout.validate(fixture.torrent(false)));
        try std.testing.expectError(error.PieceTooLarge, layout.info(fixture.torrent(false), 0));
    }
}

test "v2 piece: expected geometry loads a real Stage with both authenticated hashes" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: Fixture = .{};
    try fixture.init(io, file, 4 * 1024 * 1024);
    const torrent = fixture.torrent(true);
    const workspace = try std.testing.allocator.create(stage.Workspace);
    defer std.testing.allocator.destroy(workspace);
    var staging = try stage.Stage.open(io, workspace);
    defer staging.close();
    for (0..torrent.piece_count) |index| {
        const wanted = try expected(torrent, @intCast(index));
        const piece = try layout.info_native(torrent, @intCast(index));
        try staging.load_verified(
            .{ .single = file },
            piece.storage_offset_bytes,
            wanted,
            test_deadline(),
        );
        try std.testing.expect(staging.ready());
        var output: [3]u8 = undefined;
        const bytes = try staging.read_verified_range(0, &output, test_deadline());
        try std.testing.expectEqualSlices(u8, &.{ 0, 1, 2 }, bytes);
    }
}

test "v2 piece: SHA1 Merkle corruption and truncation erase captured bytes" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: Fixture = .{};
    try fixture.init(io, file, 4 * 1024 * 1024);
    var scratch: [block_bytes_max]u8 = undefined;
    var output: [3]u8 = undefined;
    const storage: files.Storage = .{ .single = file };
    const range: Range = .{ .piece_index = 1, .begin_bytes = 3, .length_bytes = output.len };
    fixture.source[148] ^= 1;
    try std.testing.expectError(
        error.HashMismatch,
        capture(
            io,
            storage,
            fixture.torrent(true),
            range,
            &output,
            &scratch,
            test_deadline(),
        ),
    );
    try std.testing.expect(std.mem.allEqual(u8, &output, 0));
    fixture.source[148] ^= 1;
    try file.writePositionalAll(io, "X", @as(u64, fixture.piece_length_bytes) + 20000);
    try std.testing.expectError(
        error.HashMismatch,
        capture(
            io,
            storage,
            fixture.torrent(false),
            range,
            &output,
            &scratch,
            test_deadline(),
        ),
    );
    try std.testing.expect(std.mem.allEqual(u8, &output, 0));
    try file.setLength(io, @as(u64, fixture.piece_length_bytes) + 7);
    try std.testing.expectError(
        error.FileLengthMismatch,
        capture(
            io,
            storage,
            fixture.torrent(true),
            range,
            &output,
            &scratch,
            test_deadline(),
        ),
    );
    try std.testing.expect(std.mem.allEqual(u8, &output, 0));
}

const ReadMutation = struct {
    base: Io,
    reads: u32 = 0,
    mutate: bool = false,
    cancel_after_read: bool = false,
    expire_after_read: bool = false,
    finish_ms: i64,

    fn context(userdata: ?*anyopaque) *ReadMutation {
        return @ptrCast(@alignCast(userdata.?));
    }

    fn check_cancel(userdata: ?*anyopaque) Io.Cancelable!void {
        const self = context(userdata);
        if (self.cancel_after_read and self.reads != 0) return error.Canceled;
        try self.base.checkCancel();
    }

    fn now(userdata: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
        const self = context(userdata);
        if (self.expire_after_read and self.reads != 0)
            return .fromNanoseconds(@as(i96, self.finish_ms) * std.time.ns_per_ms);
        return clock.now(self.base);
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

test "v2 piece: captures authenticate the scan bytes and invalidate on cancellation or elapsed IO" {
    const base = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(base, "source", .{ .read = true });
    defer file.close(base);
    var fixture: Fixture = .{};
    try fixture.init(base, file, 65536);
    var context: ReadMutation = .{
        .base = base,
        .mutate = true,
        .finish_ms = test_deadline(),
    };
    var vtable = base.vtable.*;
    vtable.checkCancel = ReadMutation.check_cancel;
    vtable.now = ReadMutation.now;
    vtable.fileReadPositional = ReadMutation.read;
    const io: Io = .{ .userdata = &context, .vtable = &vtable };
    var scratch: [block_bytes_max]u8 = undefined;
    var output: [3]u8 = undefined;
    const range: Range = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = output.len };
    const storage: files.Storage = .{ .single = file };
    const bytes = try capture(
        io,
        storage,
        fixture.torrent(true),
        range,
        &output,
        &scratch,
        context.finish_ms,
    );
    try std.testing.expectEqualSlices(u8, &.{ 0, 1, 2 }, bytes);
    try std.testing.expectEqual(@as(u32, 4), context.reads);
    try std.testing.expectEqual(@as(usize, 3), try file.readPositionalAll(base, &output, 0));
    try std.testing.expectEqualSlices(u8, &.{ 'x', 1, 2 }, &output);
    context.mutate = false;
    context.cancel_after_read = true;
    context.reads = 0;
    try std.testing.expectError(
        error.Canceled,
        capture(
            io,
            storage,
            fixture.torrent(true),
            range,
            &output,
            &scratch,
            context.finish_ms,
        ),
    );
    try std.testing.expectEqual(@as(u32, 1), context.reads);
    try std.testing.expect(std.mem.allEqual(u8, &output, 0));
    context.cancel_after_read = false;
    context.expire_after_read = true;
    context.reads = 0;
    try std.testing.expectError(
        error.Timeout,
        capture(
            io,
            storage,
            fixture.torrent(true),
            range,
            &output,
            &scratch,
            context.finish_ms,
        ),
    );
    try std.testing.expectEqual(@as(u32, 1), context.reads);
    try std.testing.expect(std.mem.allEqual(u8, &output, 0));
}

test "v2 piece: bounded output and hostile ranges fail before storage access" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: Fixture = .{};
    try fixture.init(io, file, 65536);
    const torrent = fixture.torrent(false);
    var scratch: [block_bytes_max]u8 = undefined;
    var output: [range_bytes_max + 3]u8 = @splat(0x9b);
    const range: Range = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    try std.testing.expectError(
        error.InvalidBlockRange,
        capture(
            io,
            undefined,
            torrent,
            range,
            output[1..],
            &scratch,
            test_deadline(),
        ),
    );
    try std.testing.expectEqual(@as(u8, 0x9b), output[0]);
    try std.testing.expect(std.mem.allEqual(u8, output[1 .. range_bytes_max + 1], 0));
    try std.testing.expectEqual(@as(u8, 0x9b), output[range_bytes_max + 1]);
    try std.testing.expectError(
        error.BufferTooSmall,
        capture(
            io,
            undefined,
            torrent,
            range,
            output[0..3],
            scratch[0 .. scratch.len - 1],
            test_deadline(),
        ),
    );
    try std.testing.expectError(
        error.OverlappingBuffers,
        capture(
            io,
            undefined,
            torrent,
            range,
            scratch[0..3],
            &scratch,
            test_deadline(),
        ),
    );
    try std.testing.expectError(error.InvalidPieceIndex, expected(torrent, 3));
    try std.testing.expectError(
        error.Timeout,
        capture(
            io,
            undefined,
            torrent,
            range,
            output[0..3],
            &scratch,
            0,
        ),
    );
    var bad_range = range;
    bad_range.begin_bytes = std.math.maxInt(u32);
    try std.testing.expectError(
        error.InvalidBlockRange,
        capture(
            io,
            undefined,
            torrent,
            bad_range,
            output[0..3],
            &scratch,
            test_deadline(),
        ),
    );
    var invalid = torrent;
    invalid.piece_length_bytes = 128 * 1024 * 1024;
    try std.testing.expectError(error.PieceTooLarge, expected(invalid, 0));
    invalid = torrent;
    invalid.aligned_length_bytes += 1;
    try std.testing.expectError(error.InvalidMetadata, expected(invalid, 0));
}

const StackCheck = struct {
    fixture: *const Fixture,
    file: Io.File,
    failure: ?anyerror = null,

    fn run(self: *StackCheck) void {
        self.execute() catch |err| {
            self.failure = err;
        };
    }

    fn execute(self: *StackCheck) !void {
        var scratch: [block_bytes_max]u8 = undefined;
        var output: [range_bytes_max]u8 = undefined;
        const torrent = self.fixture.torrent(true);
        const io = testing_io;
        const storage: files.Storage = .{ .single = self.file };
        try verify_storage(io, storage, torrent, 0, &scratch, test_deadline());
        _ = try capture(io, storage, torrent, .{
            .piece_index = 0,
            .begin_bytes = 17,
            .length_bytes = output.len,
        }, &output, &scratch, test_deadline());
    }
};

test "v2 piece: dual hash scan and sixty four KiB capture fit an actual 256 KiB stack" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: Fixture = .{};
    try fixture.init(io, file, 4 * 1024 * 1024);
    var task: StackCheck = .{ .fixture = &fixture, .file = file };
    const thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, StackCheck.run, .{&task});
    thread.join();
    if (task.failure) |failure| return failure;
}

test "v2 piece: leaf errors clear only the bounded caller region with sentinels preserved" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    var fixture: Fixture = .{};
    try fixture.init(io, file, 4 * 1024 * 1024);
    const storage: files.Storage = .{ .single = file };
    var scratch: [block_bytes_max]u8 = undefined;
    const leaves = try std.testing.allocator.alloc(merkle.Hash, leaves_max + 2);
    defer std.testing.allocator.free(leaves);
    const sentinel: merkle.Hash = @splat(0x9b);
    const zero: merkle.Hash = @splat(0);
    @memset(leaves, sentinel);
    try std.testing.expectError(error.BufferTooSmall, read_hashes(
        io,
        undefined,
        fixture.torrent(true),
        0,
        leaves[1..],
        &scratch,
        test_deadline(),
    ));
    try std.testing.expectEqualSlices(u8, &sentinel, &leaves[0]);
    for (leaves[1 .. leaves_max + 1]) |leaf|
        try std.testing.expectEqualSlices(u8, &zero, &leaf);
    try std.testing.expectEqualSlices(u8, &sentinel, &leaves[leaves_max + 1]);
    @memset(leaves, sentinel);
    try std.testing.expectError(error.BufferTooSmall, read_hashes(
        io,
        undefined,
        fixture.torrent(true),
        0,
        leaves[1..2],
        &scratch,
        test_deadline(),
    ));
    try std.testing.expectEqualSlices(u8, &zero, &leaves[1]);
    try std.testing.expectEqualSlices(u8, &sentinel, &leaves[2]);
    fixture.source[148] ^= 1;
    try std.testing.expectError(error.HashMismatch, read_hashes(
        io,
        storage,
        fixture.torrent(true),
        1,
        leaves[1..5],
        &scratch,
        test_deadline(),
    ));
    for (leaves[1..5]) |leaf| try std.testing.expectEqualSlices(u8, &zero, &leaf);
    try std.testing.expectEqualSlices(u8, &sentinel, &leaves[5]);
    fixture.source[148] ^= 1;
    try file.writePositionalAll(io, "x", @as(u64, fixture.piece_length_bytes) + 17000);
    try std.testing.expectError(error.HashMismatch, read_hashes(
        io,
        storage,
        fixture.torrent(false),
        1,
        leaves[1..5],
        &scratch,
        test_deadline(),
    ));
    for (leaves[1..5]) |leaf| try std.testing.expectEqualSlices(u8, &zero, &leaf);
    try std.testing.expectError(error.Timeout, read_hashes(
        io,
        undefined,
        fixture.torrent(false),
        1,
        leaves[1..5],
        &scratch,
        0,
    ));
}
