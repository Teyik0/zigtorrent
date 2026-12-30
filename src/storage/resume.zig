const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const Io = std.Io;
const torrent_module = @import("../torrent/metainfo.zig");
const piece_module = @import("../torrent/piece.zig");
const files_module = @import("files.zig");
const stage_module = @import("piece_stage.zig");
const full_check = @import("full_check.zig");
const block_bytes_max = 16384;

pub fn has_piece(bits: []const u8, index: u32) bool {
    if (index / 8 >= bits.len) return false;
    const shift: u3 = @intCast(index % 8);
    return bits[index / 8] & (@as(u8, 0x80) >> shift) != 0;
}

pub const Buffers = struct {
    piece: []u8,
    verified: []u8,
    wanted: ?[]const u8 = null,
    deadline_ms: ?i64 = null,
    preserve_verified: bool = false,
    observer: ?Observer = null,
};

pub const Observer = full_check.Observer;

pub fn scan(io: Io, file: Io.File, torrent: torrent_module.Torrent, buffers: Buffers) !u32 {
    return scan_storage(io, .{ .single = file }, torrent, buffers);
}

pub fn scan_storage(
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    buffers: Buffers,
) !u32 {
    if (torrent.pieces.start > torrent.pieces.end or torrent.pieces.end > torrent.source.len or
        (torrent.pieces.end - torrent.pieces.start) % 20 != 0 or
        torrent.piece_length_bytes == 0)
    {
        return error.InvalidMetadata;
    }
    if (torrent.piece_length_bytes > stage_module.piece_bytes_max) return error.PieceTooLarge;
    const count = torrent.piece_count();
    const expected = torrent.length_bytes / torrent.piece_length_bytes +
        @intFromBool(torrent.length_bytes % torrent.piece_length_bytes != 0);
    if (count != expected) return error.InvalidMetadata;
    const bitfield_length = count / 8 + @intFromBool(count % 8 != 0);
    const scan_bytes = @min(torrent.piece_length_bytes, block_bytes_max);
    if (buffers.verified.len < bitfield_length or buffers.piece.len < scan_bytes) {
        return error.BufferTooSmall;
    }
    if (buffers.wanted) |wanted| try validate_wanted(wanted, count);
    const existing_bytes: ?u64 = switch (storage) {
        .single => |file| result: {
            const length = (try file.stat(io)).size;
            if (length > torrent.length_bytes) return error.FileTooLarge;
            break :result length;
        },
        .multi => result: {
            try storage.validate_lengths(io);
            break :result null;
        },
    };
    if (buffers.preserve_verified) {
        try validate_wanted(buffers.verified, count);
    } else {
        @memset(buffers.verified[0..bitfield_length], 0);
    }
    var verified_count: u32 = 0;
    var verified_bytes: u64 = 0;
    for (0..count) |index_usize| {
        const index: u32 = @intCast(index_usize);
        if (buffers.wanted) |wanted| if (!has_piece(wanted, index)) continue;
        const mask = @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
        buffers.verified[index / 8] &= ~mask;
        const info = try piece_module.info(torrent, index);
        const offset = @as(u64, index) * torrent.piece_length_bytes;
        const stored = if (existing_bytes) |length|
            offset <= length and info.length_bytes <= length - offset
        else
            true;
        const matches = stored and try verify_stored(io, storage, info, offset, buffers);
        if (buffers.observer) |observer| observer.piece_checked(observer.context);
        if (!matches) continue;
        const shift: u3 = @intCast(index % 8);
        buffers.verified[index / 8] |= @as(u8, 0x80) >> shift;
        verified_count += 1;
        verified_bytes += info.length_bytes;
        if (buffers.observer) |observer|
            observer.piece_verified(observer.context, index, verified_bytes);
    }
    if (buffers.preserve_verified) {
        verified_count = 0;
        for (buffers.verified[0..bitfield_length]) |byte| verified_count += @popCount(byte);
    }
    return verified_count;
}

fn verify_stored(
    io: Io,
    storage: files_module.Storage,
    info: piece_module.Info,
    offset_bytes: u64,
    buffers: Buffers,
) !bool {
    var sha1 = Sha1.init(.{});
    var cursor: u32 = 0;
    while (cursor < info.length_bytes) {
        try io.checkCancel();
        if (buffers.deadline_ms) |finish_ms| {
            if (Io.Clock.awake.now(io).toMilliseconds() >= finish_ms) return error.Timeout;
        }
        const count = @min(block_bytes_max, info.length_bytes - cursor);
        const bytes = buffers.piece[0..count];
        if (try storage.read(io, bytes, offset_bytes + cursor) != count) return false;
        sha1.update(bytes);
        cursor += count;
    }
    var actual: [20]u8 = undefined;
    sha1.final(&actual);
    return std.mem.eql(u8, &actual, &info.hash);
}

fn validate_wanted(wanted: []const u8, count: u32) !void {
    const length = count / 8 + @intFromBool(count % 8 != 0);
    if (wanted.len < length) return error.BufferTooSmall;
    if (count % 8 != 0) {
        const shift: u3 = @intCast(8 - count % 8);
        if (wanted[length - 1] & ((@as(u8, 1) << shift) - 1) != 0) {
            return error.InvalidBitfield;
        }
    }
}

test "resume: partial and corrupt pieces are revalidated without writing" {
    var first_hash: [20]u8 = undefined;
    var last_hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &first_hash, .{});
    std.crypto.hash.Sha1.hash("de", &last_hash, .{});
    var metadata: [256]u8 = undefined;
    const source = try std.fmt.bufPrint(
        &metadata,
        "d8:announce1:x4:infod6:lengthi5e4:name1:x12:piece lengthi3e" ++
            "6:pieces40:{s}{s}ee",
        .{ first_hash, last_hash },
    );
    var nodes: [32]@import("../bencode.zig").Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]@import("../bencode.zig").Span = undefined;
    const torrent = try torrent_module.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "partial", .{ .read = true });
    defer file.close(io);
    var piece: [3]u8 = undefined;
    var bits: [1]u8 = undefined;
    try file.writePositionalAll(io, "abXde", 0);
    try std.testing.expectEqual(@as(u32, 1), try scan(io, file, torrent, .{
        .piece = &piece,
        .verified = &bits,
    }));
    try std.testing.expect(!has_piece(&bits, 0) and has_piece(&bits, 1));
    var unchanged: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try file.readPositionalAll(io, &unchanged, 0));
    try std.testing.expectEqualStrings("abXde", &unchanged);
    try file.writePositionalAll(io, "abcde", 0);
    try std.testing.expectEqual(@as(u32, 1), try scan_storage(io, .{ .single = file }, torrent, .{
        .piece = &piece,
        .verified = &bits,
        .wanted = &.{0x40},
    }));
    try std.testing.expectEqualSlices(u8, &.{0x40}, &bits);
    try std.testing.expectError(
        error.BufferTooSmall,
        scan_storage(io, .{ .single = file }, torrent, .{
            .piece = &piece,
            .verified = &bits,
            .wanted = &.{},
        }),
    );
    try std.testing.expectError(
        error.InvalidBitfield,
        scan_storage(io, .{ .single = file }, torrent, .{
            .piece = &piece,
            .verified = &bits,
            .wanted = &.{0x41},
        }),
    );
    try std.testing.expectEqualSlices(u8, &.{0x40}, &bits);
    try std.testing.expectEqual(@as(u32, 2), try scan_storage(io, .{ .single = file }, torrent, .{
        .piece = &piece,
        .verified = &bits,
        .wanted = &.{0x80},
        .preserve_verified = true,
    }));
    try std.testing.expectEqualSlices(u8, &.{0xc0}, &bits);
    try file.writePositionalAll(io, "XY", 3);
    try std.testing.expectEqual(@as(u32, 1), try scan_storage(io, .{ .single = file }, torrent, .{
        .piece = &piece,
        .verified = &bits,
        .wanted = &.{0x40},
        .preserve_verified = true,
    }));
    try std.testing.expectEqualSlices(u8, &.{0x80}, &bits);
    try file.setLength(io, 3);
    try file.writePositionalAll(io, "abc", 0);
    try std.testing.expectEqual(@as(u32, 1), try scan(io, file, torrent, .{
        .piece = &piece,
        .verified = &bits,
    }));
    try std.testing.expect(has_piece(&bits, 0) and !has_piece(&bits, 1));
    try file.setLength(io, 6);
    try std.testing.expectError(error.FileTooLarge, scan(io, file, torrent, .{
        .piece = &piece,
        .verified = &bits,
    }));
    try std.testing.expectError(error.BufferTooSmall, scan(io, file, torrent, .{
        .piece = piece[0..2],
        .verified = &bits,
    }));
}

const ObservedScan = struct {
    indexes: [4]u32 = undefined,
    verified_bytes: [4]u64 = undefined,
    calls: u32 = 0,
    checked: u32 = 0,

    fn piece_checked(context: *anyopaque) void {
        const self: *ObservedScan = @ptrCast(@alignCast(context));
        self.checked += 1;
    }

    fn piece_verified(context: *anyopaque, index: u32, verified_bytes: u64) void {
        const self: *ObservedScan = @ptrCast(@alignCast(context));
        self.indexes[self.calls] = index;
        self.verified_bytes[self.calls] = verified_bytes;
        self.calls += 1;
    }
};

test "resume: the observer sees each verified piece with the running verified bytes" {
    var hashes: [3][20]u8 = undefined;
    for ([_][]const u8{ "abc", "def", "gh" }, 0..) |piece, index| {
        std.crypto.hash.Sha1.hash(piece, &hashes[index], .{});
    }
    var metadata: [256]u8 = undefined;
    const source = try std.fmt.bufPrint(
        &metadata,
        "d8:announce1:x4:infod6:lengthi8e4:name1:x12:piece lengthi3e" ++
            "6:pieces60:{s}{s}{s}ee",
        .{ hashes[0], hashes[1], hashes[2] },
    );
    var nodes: [32]@import("../bencode.zig").Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]@import("../bencode.zig").Span = undefined;
    const torrent = try torrent_module.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "observed", .{ .read = true });
    defer file.close(io);
    try file.writePositionalAll(io, "abcXefgh", 0);
    var piece: [3]u8 = undefined;
    var bits: [1]u8 = undefined;
    var observed: ObservedScan = .{};
    try std.testing.expectEqual(@as(u32, 2), try scan(io, file, torrent, .{
        .piece = &piece,
        .verified = &bits,
        .observer = .{
            .context = &observed,
            .piece_checked = ObservedScan.piece_checked,
            .piece_verified = ObservedScan.piece_verified,
        },
    }));
    try std.testing.expectEqual(@as(u32, 2), observed.calls);
    try std.testing.expectEqual(@as(u32, 3), observed.checked);
    try std.testing.expectEqualSlices(u32, &.{ 0, 2 }, observed.indexes[0..2]);
    try std.testing.expectEqualSlices(u64, &.{ 3, 5 }, observed.verified_bytes[0..2]);
}
