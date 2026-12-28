const std = @import("std");
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const torrent_module = @import("metainfo.zig");
const wire = @import("../peer/message.zig");
const View = @import("piece_view.zig").View;

pub const Error = error{
    InvalidMetadata,
    InvalidPieceIndex,
    UnsupportedPieceLength,
    BufferTooSmall,
    InvalidBlock,
    ConflictingBlock,
    HashMismatch,
    AlreadyVerified,
};

pub const Info = struct {
    index: u32,
    length_bytes: u32,
    hash: [20]u8,
};

pub fn info(torrent: torrent_module.Torrent, index: u32) Error!Info {
    if (torrent.pieces.start > torrent.pieces.end or torrent.pieces.end > torrent.source.len or
        (torrent.pieces.end - torrent.pieces.start) % 20 != 0 or
        torrent.piece_length_bytes == 0)
    {
        return error.InvalidMetadata;
    }
    const count = torrent.piece_count();
    const expected_count = torrent.length_bytes / torrent.piece_length_bytes +
        @intFromBool(torrent.length_bytes % torrent.piece_length_bytes != 0);
    if (count != expected_count) return error.InvalidMetadata;
    if (index >= count) return error.InvalidPieceIndex;
    if (torrent.piece_length_bytes > std.math.maxInt(u32)) return error.UnsupportedPieceLength;
    const offset = @as(u64, index) * torrent.piece_length_bytes;
    const length = @min(torrent.piece_length_bytes, torrent.length_bytes - offset);
    const hash_offset = @as(usize, torrent.pieces.start) + @as(usize, index) * 20;
    return .{
        .index = index,
        .length_bytes = @intCast(length),
        .hash = torrent.source[hash_offset..][0..20].*,
    };
}

pub fn verify(piece_info: Info, bytes: []const u8) Error!void {
    return verify_view(piece_info, .contiguous(bytes));
}

pub fn verify_view(piece_info: Info, view: View) Error!void {
    if (piece_info.length_bytes == 0 or view.length_bytes != piece_info.length_bytes) {
        return error.InvalidBlock;
    }
    var hasher = Sha1.init(.{});
    var runs = view.runs();
    while (runs.next()) |run| hasher.update(run.bytes);
    const actual = hasher.final_result();
    if (!std.mem.eql(u8, &actual, &piece_info.hash)) return error.HashMismatch;
}

pub fn block_count(length_bytes: u32) u32 {
    return length_bytes / wire.block_bytes_max +
        @intFromBool(length_bytes % wire.block_bytes_max != 0);
}

pub const Assembler = struct {
    piece_info: Info,
    bytes: []u8,
    received: []bool,
    received_count: u32 = 0,
    verified: bool = false,

    pub const Result = enum { pending, duplicate, verified };

    pub fn init(piece_info: Info, bytes: []u8, received: []bool) Error!Assembler {
        if (piece_info.length_bytes == 0) return error.InvalidMetadata;
        const count = block_count(piece_info.length_bytes);
        if (bytes.len < piece_info.length_bytes or received.len < count) {
            return error.BufferTooSmall;
        }
        @memset(received[0..count], false);
        return .{
            .piece_info = piece_info,
            .bytes = bytes[0..piece_info.length_bytes],
            .received = received[0..count],
        };
    }

    pub fn request(self: Assembler, block_index: u32) Error!wire.Request {
        if (block_index >= self.received.len) return error.InvalidBlock;
        const begin = block_index * wire.block_bytes_max;
        return .{
            .piece_index = self.piece_info.index,
            .begin_bytes = begin,
            .length_bytes = @min(wire.block_bytes_max, self.piece_info.length_bytes - begin),
        };
    }

    pub fn accept(self: *Assembler, piece: wire.Piece) Error!Result {
        if (self.verified) return error.AlreadyVerified;
        if (piece.piece_index != self.piece_info.index or
            piece.begin_bytes % wire.block_bytes_max != 0)
        {
            return error.InvalidBlock;
        }
        const block_index = piece.begin_bytes / wire.block_bytes_max;
        const expected = try self.request(block_index);
        if (piece.block.len != expected.length_bytes) return error.InvalidBlock;
        const destination = self.bytes[piece.begin_bytes..][0..piece.block.len];
        if (self.received[block_index]) {
            if (!std.mem.eql(u8, destination, piece.block)) return error.ConflictingBlock;
            return .duplicate;
        }
        @memcpy(destination, piece.block);
        self.received[block_index] = true;
        self.received_count += 1;
        if (self.received_count != self.received.len) return .pending;
        verify(self.piece_info, self.bytes) catch |err| {
            @memset(self.received, false);
            self.received_count = 0;
            return err;
        };
        self.verified = true;
        return .verified;
    }

    pub fn verified_bytes(self: Assembler) ?[]const u8 {
        return if (self.verified) self.bytes else null;
    }
};

fn test_info(bytes: []const u8) Info {
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(bytes, &hash, .{});
    return .{ .index = 7, .length_bytes = @intCast(bytes.len), .hash = hash };
}

test "piece: known SHA1, exact length and corruption" {
    const piece_info = Info{
        .index = 0,
        .length_bytes = 3,
        .hash = .{
            0xa9, 0x99, 0x3e, 0x36, 0x47, 0x06, 0x81, 0x6a, 0xba, 0x3e,
            0x25, 0x71, 0x78, 0x50, 0xc2, 0x6c, 0x9c, 0xd0, 0xd8, 0x9d,
        },
    };
    try verify(piece_info, "abc");
    try std.testing.expectError(error.HashMismatch, verify(piece_info, "abd"));
    try std.testing.expectError(error.InvalidBlock, verify(piece_info, "ab"));
    try std.testing.expectError(error.InvalidBlock, verify(piece_info, "abcd"));
}

test "piece: reverse blocks, duplicates, immutable verified result" {
    var source: [wire.block_bytes_max + 3]u8 = @splat(0x42);
    @memcpy(source[wire.block_bytes_max..], "end");
    var bytes: [source.len]u8 = undefined;
    var received: [2]bool = undefined;
    var assembler = try Assembler.init(test_info(&source), &bytes, &received);
    const tail = wire.Piece{
        .piece_index = 7,
        .begin_bytes = wire.block_bytes_max,
        .block = source[wire.block_bytes_max..],
    };
    try std.testing.expectEqual(Assembler.Result.pending, try assembler.accept(tail));
    try std.testing.expectEqual(Assembler.Result.duplicate, try assembler.accept(tail));
    try std.testing.expectEqual(@as(u32, 1), assembler.received_count);
    try std.testing.expect(assembler.verified_bytes() == null);
    try std.testing.expectEqual(Assembler.Result.verified, try assembler.accept(.{
        .piece_index = 7,
        .begin_bytes = 0,
        .block = source[0..wire.block_bytes_max],
    }));
    try std.testing.expectEqualSlices(u8, &source, assembler.verified_bytes().?);
    try std.testing.expectError(error.AlreadyVerified, assembler.accept(tail));
}

test "piece: hash failure resets all blocks for a clean retry" {
    var bytes: [3]u8 = undefined;
    var received: [1]bool = undefined;
    var assembler = try Assembler.init(test_info("abc"), &bytes, &received);
    try std.testing.expectError(error.HashMismatch, assembler.accept(.{
        .piece_index = 7,
        .begin_bytes = 0,
        .block = "abd",
    }));
    try std.testing.expectEqual(@as(u32, 0), assembler.received_count);
    try std.testing.expect(!received[0]);
    try std.testing.expect(assembler.verified_bytes() == null);
    try std.testing.expectEqual(Assembler.Result.verified, try assembler.accept(.{
        .piece_index = 7,
        .begin_bytes = 0,
        .block = "abc",
    }));
}

test "piece: reject wrong, overlapping, short and conflicting blocks" {
    var bytes: [wire.block_bytes_max + 3]u8 = @splat(0xa5);
    var received: [2]bool = undefined;
    var assembler = try Assembler.init(test_info(&bytes), &bytes, &received);
    const invalid = [_]wire.Piece{
        .{ .piece_index = 8, .begin_bytes = wire.block_bytes_max, .block = "abc" },
        .{ .piece_index = 7, .begin_bytes = 1, .block = "abc" },
        .{ .piece_index = 7, .begin_bytes = 0, .block = "abc" },
        .{ .piece_index = 7, .begin_bytes = 0xffffc000, .block = "abc" },
        .{ .piece_index = 7, .begin_bytes = wire.block_bytes_max, .block = "ab" },
    };
    for (invalid) |piece| {
        try std.testing.expectError(error.InvalidBlock, assembler.accept(piece));
        try std.testing.expectEqual(@as(u32, 0), assembler.received_count);
        try std.testing.expectEqual(@as(u8, 0xa5), bytes[0]);
    }
    _ = try assembler.accept(.{
        .piece_index = 7,
        .begin_bytes = wire.block_bytes_max,
        .block = "abc",
    });
    try std.testing.expectError(error.ConflictingBlock, assembler.accept(.{
        .piece_index = 7,
        .begin_bytes = wire.block_bytes_max,
        .block = "abd",
    }));
    try std.testing.expectEqualStrings("abc", bytes[wire.block_bytes_max..]);
}

test "piece: capacities and block request boundaries" {
    var bytes: [3]u8 = undefined;
    var received: [1]bool = .{true};
    try std.testing.expectError(
        error.BufferTooSmall,
        Assembler.init(test_info("abc"), bytes[0..2], &received),
    );
    try std.testing.expect(received[0]);
    try std.testing.expectError(
        error.BufferTooSmall,
        Assembler.init(test_info("abc"), &bytes, received[0..0]),
    );
    const assembler = try Assembler.init(test_info("abc"), &bytes, &received);
    try std.testing.expectEqualDeep(wire.Request{
        .piece_index = 7,
        .begin_bytes = 0,
        .length_bytes = 3,
    }, try assembler.request(0));
    try std.testing.expectError(error.InvalidBlock, assembler.request(1));
    try std.testing.expectEqual(@as(u32, 262144), block_count(0xffffffff));
}

test "piece: actual torrent metadata selects last piece and hash" {
    const source = "d8:announce1:x4:infod6:lengthi5e4:name1:x12:piece lengthi3e" ++
        "6:pieces40:01234567890123456789abcdefghijklmnopqrstee";
    var nodes: [32]@import("../bencode.zig").Node = undefined;
    var files: [1]torrent_module.File = undefined;
    var paths: [1]@import("../bencode.zig").Span = undefined;
    var torrent = try torrent_module.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    const first = try info(torrent, 0);
    const last = try info(torrent, 1);
    try std.testing.expectEqual(@as(u32, 3), first.length_bytes);
    try std.testing.expectEqual(@as(u32, 2), last.length_bytes);
    try std.testing.expectEqualStrings("abcdefghijklmnopqrst", &last.hash);
    try std.testing.expectError(error.InvalidPieceIndex, info(torrent, 2));
    const original = torrent;
    torrent.length_bytes = 0;
    try std.testing.expectError(error.InvalidMetadata, info(torrent, 0));
    torrent = original;
    torrent.piece_length_bytes = @as(u64, 1) << 32;
    torrent.length_bytes = 2 * torrent.piece_length_bytes;
    try std.testing.expectError(error.UnsupportedPieceLength, info(torrent, 0));
    torrent = original;
    torrent.pieces.end = 0xffffffff;
    try std.testing.expectError(error.InvalidMetadata, info(torrent, 0));
}

test "piece: deterministic fragmented wire exchange reassembles verified data" {
    var source: [2 * wire.block_bytes_max + 7]u8 = undefined;
    for (&source, 0..) |*byte, index| byte.* = @truncate(index);
    var piece_info = test_info(&source);
    piece_info.index = 0;
    var destination: [source.len]u8 = undefined;
    var received: [3]bool = undefined;
    for ([_]usize{ 1, 7, 97, 16397 }) |chunk_bytes| {
        var assembler = try Assembler.init(piece_info, &destination, &received);
        const layout = wire.Layout{
            .piece_count = 1,
            .piece_length_bytes = source.len,
            .last_piece_length_bytes = source.len,
        };
        for ([_]u32{ 2, 1, 0 }) |index| {
            try simulate_block(&assembler, &source, layout, .{
                .block_index = index,
                .chunk_bytes = chunk_bytes,
            });
        }
        try std.testing.expectEqualSlices(u8, &source, assembler.verified_bytes().?);
    }
}

const Simulation = struct { block_index: u32, chunk_bytes: usize };

fn simulate_block(
    assembler: *Assembler,
    source: []const u8,
    layout: wire.Layout,
    options: Simulation,
) !void {
    var request_buffer: [17]u8 = undefined;
    const encoded_request = try wire.encode(.{
        .request = try assembler.request(options.block_index),
    }, layout, &request_buffer);
    const request = (try wire.decode(encoded_request, layout)).message.request;
    var response_buffer: [wire.block_bytes_max + 13]u8 = undefined;
    const response = try wire.encode(.{ .piece = .{
        .piece_index = request.piece_index,
        .begin_bytes = request.begin_bytes,
        .block = source[request.begin_bytes..][0..request.length_bytes],
    } }, layout, &response_buffer);
    var receive_buffer: [wire.block_bytes_max + 13]u8 = undefined;
    var receiver = try wire.Receiver.init(&receive_buffer, layout);
    var offset: usize = 0;
    while (offset < response.len) {
        const end = offset + @min(response.len - offset, options.chunk_bytes);
        const result = try receiver.feed(response[offset..end]);
        offset += result.consumed_bytes;
        if (result.message) |message| _ = try assembler.accept(message.piece);
    }
}

test "piece: fuzz reordered blocks, duplicates and corrupt data" {
    try std.testing.fuzz({}, fuzz_assembly, .{});
}

fn fuzz_assembly(_: void, smith: *std.testing.Smith) !void {
    var source: [2 * wire.block_bytes_max + 7]u8 = undefined;
    const length = 1 + smith.index(source.len);
    const original = source[0..length];
    @memset(original, smith.value(u8));
    const piece_info = test_info(original);
    var destination: [source.len]u8 = undefined;
    var received: [3]bool = undefined;
    var assembler = try Assembler.init(piece_info, &destination, &received);
    const corrupt = smith.value(bool);
    if (corrupt) original[smith.index(length)] ^= 1;
    const start = smith.index(assembler.received.len);
    for (0..assembler.received.len) |offset| {
        const index: u32 = @intCast((start + offset) % assembler.received.len);
        const request = try assembler.request(index);
        const block = wire.Piece{
            .piece_index = piece_info.index,
            .begin_bytes = request.begin_bytes,
            .block = original[request.begin_bytes..][0..request.length_bytes],
        };
        if (corrupt and offset == assembler.received.len - 1) {
            try std.testing.expectError(error.HashMismatch, assembler.accept(block));
            try std.testing.expect(assembler.verified_bytes() == null);
            try std.testing.expectEqual(@as(u32, 0), assembler.received_count);
        } else {
            const result = try assembler.accept(block);
            if (result == .pending) {
                try std.testing.expectEqual(
                    Assembler.Result.duplicate,
                    try assembler.accept(block),
                );
            }
        }
    }
    if (!corrupt) try std.testing.expectEqualSlices(u8, original, assembler.verified_bytes().?);
}

test "piece info: offsets beyond four GiB keep the exact final piece length" {
    const piece_bytes: u64 = 1 << 20;
    const length_bytes: u64 = (5 << 30) + 3;
    const count: usize = @intCast(length_bytes / piece_bytes + 1);
    const source = try std.testing.allocator.alloc(u8, count * 20);
    defer std.testing.allocator.free(source);
    for (source, 0..) |*byte, index| byte.* = @truncate(index);
    const files = [_]torrent_module.File{.{
        .length_bytes = length_bytes,
        .path_components_start = 0,
        .path_components_count = 0,
    }};
    const torrent: torrent_module.Torrent = .{
        .source = source,
        .files = &files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = @intCast(source.len) },
        .length_bytes = length_bytes,
        .piece_length_bytes = piece_bytes,
        .info_hash = @splat(0),
    };
    const last = try info(torrent, @intCast(count - 1));
    try std.testing.expectEqual(@as(u32, 3), last.length_bytes);
    try std.testing.expectEqualSlices(u8, source[(count - 1) * 20 ..][0..20], &last.hash);
    const beyond = try info(torrent, 4097);
    try std.testing.expectEqual(@as(u32, 1 << 20), beyond.length_bytes);
    try std.testing.expectError(error.InvalidPieceIndex, info(torrent, @intCast(count)));
}
