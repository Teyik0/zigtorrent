const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const Io = std.Io;
const files = @import("files.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const layout = @import("../torrent/v2_layout.zig");
const merkle = @import("../torrent/merkle.zig");
const native = @import("v2_piece.zig");
const Sha256 = @import("../crypto/sha256.zig").Sha256;

pub const block_bytes_max = 16384;
pub const leaves_max = 64;
pub const Request = struct { begin_bytes: u32, length_bytes: u32 };
pub const Tree = struct {
    nodes: [128]merkle.Hash = undefined,
    piece_index: ?u32 = null,

    fn invalidate(self: *Tree) void {
        self.piece_index = null;
        @memset(&self.nodes, @as(merkle.Hash, @splat(0)));
    }
};

pub fn read_block_native(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    piece_index: u32,
    request: Request,
    output: []u8,
    scratch: []u8,
    deadline_ms: i64,
) ![]const u8 {
    if (overlaps(output, scratch) or overlaps(output, torrent.source) or
        overlaps(output, std.mem.sliceAsBytes(torrent.files)) or
        overlaps(output, std.mem.sliceAsBytes(torrent.path_components)))
        return error.OverlappingBuffers;
    errdefer @memset(output[0..@min(output.len, block_bytes_max)], 0);
    try check_deadline(io, deadline_ms);
    const expected = try native.expected(torrent, piece_index);
    if (request.length_bytes == 0 or request.length_bytes > block_bytes_max or
        request.begin_bytes >= expected.sha1_length_bytes or
        request.length_bytes > expected.sha1_length_bytes - request.begin_bytes)
        return error.InvalidBlockRange;
    if (request.length_bytes > output.len) return error.BufferTooSmall;
    const target = output[0..request.length_bytes];
    const count = if (request.begin_bytes >= expected.data_length_bytes)
        0
    else
        @min(request.length_bytes, expected.data_length_bytes - request.begin_bytes);
    if (count != 0) {
        _ = try native.capture(io, storage, torrent, .{
            .piece_index = piece_index,
            .begin_bytes = request.begin_bytes,
            .length_bytes = count,
        }, target[0..count], scratch, deadline_ms);
    } else try native.verify_storage(io, storage, torrent, piece_index, scratch, deadline_ms);
    @memset(target[count..], 0);
    return target;
}

pub fn read_trusted(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    piece_index: u32,
    request: Request,
    output: []u8,
    deadline_ms: i64,
) ![]const u8 {
    if (overlaps(output, torrent.source) or
        overlaps(output, std.mem.sliceAsBytes(torrent.files)) or
        overlaps(output, std.mem.sliceAsBytes(torrent.path_components)))
        return error.OverlappingBuffers;
    errdefer @memset(output[0..@min(output.len, block_bytes_max)], 0);
    try check_deadline(io, deadline_ms);
    const piece = try layout.info_native(torrent, piece_index);
    const logical_length = try layout.upload_length_native(torrent, piece);
    if (request.length_bytes == 0 or request.length_bytes > block_bytes_max or
        request.begin_bytes >= logical_length or
        request.length_bytes > logical_length - request.begin_bytes)
        return error.InvalidBlockRange;
    if (request.length_bytes > output.len) return error.BufferTooSmall;
    const target = output[0..request.length_bytes];
    @memset(target, 0);
    if (request.begin_bytes < piece.length_bytes) {
        const stored = target[0..@min(target.len, piece.length_bytes - request.begin_bytes)];
        const position = piece.storage_offset_bytes + request.begin_bytes;
        if (try storage.read(io, stored, position) != stored.len)
            return error.FileLengthMismatch;
    }
    try check_deadline(io, deadline_ms);
    return target;
}

pub fn read_hashes_native(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    piece_index: u32,
    leaves: []merkle.Hash,
    scratch: []u8,
    deadline_ms: i64,
) !usize {
    return native.read_hashes(io, storage, torrent, piece_index, leaves, scratch, deadline_ms);
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const a = @intFromPtr(left.ptr);
    const b = @intFromPtr(right.ptr);
    return if (a <= b) b - a < left.len else a - b < right.len;
}

pub fn read_block(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    piece_index: u32,
    request: Request,
    output: []u8,
    deadline_ms: i64,
) ![]const u8 {
    errdefer @memset(output[0..@min(output.len, block_bytes_max)], 0);
    const piece = try prepare(io, torrent, piece_index, deadline_ms);
    const logical_length = try layout.upload_length(torrent, piece);
    if (request.length_bytes == 0 or request.length_bytes > block_bytes_max or
        request.begin_bytes >= logical_length or
        request.length_bytes > logical_length - request.begin_bytes)
        return error.InvalidBlockRange;
    if (request.length_bytes > output.len) return error.BufferTooSmall;
    const target = output[0..request.length_bytes];
    @memset(target, 0);
    var tree: Tree = .{};
    try scan(io, storage, torrent, piece, .{
        .tree = &tree,
        .deadline_ms = deadline_ms,
        .capture = .{ .request = request, .output = target },
    });
    return target;
}

pub fn read_hashes(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    piece_index: u32,
    leaves: []merkle.Hash,
    deadline_ms: i64,
) !usize {
    const bounded = leaves[0..@min(leaves.len, leaves_max)];
    errdefer @memset(bounded, @as(merkle.Hash, @splat(0)));
    const piece = try prepare(io, torrent, piece_index, deadline_ms);
    const count = piece.length_bytes / block_bytes_max +
        @intFromBool(piece.length_bytes % block_bytes_max != 0);
    if (leaves.len < count or leaves.len > leaves_max) return error.BufferTooSmall;
    var tree: Tree = .{};
    try scan(io, storage, torrent, piece, .{ .tree = &tree, .deadline_ms = deadline_ms });
    @memset(leaves, @as(merkle.Hash, @splat(0)));
    const width: usize = @intCast(torrent.piece_length_bytes / block_bytes_max);
    @memcpy(leaves[0..count], tree.nodes[width..][0..count]);
    return count;
}

pub fn scan_piece(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    piece_index: u32,
    tree: *Tree,
    deadline_ms: i64,
) !void {
    errdefer tree.invalidate();
    const piece = try prepare(io, torrent, piece_index, deadline_ms);
    try scan(io, storage, torrent, piece, .{ .tree = tree, .deadline_ms = deadline_ms });
}

fn prepare(io: Io, torrent: metainfo.Torrent, index: u32, deadline_ms: i64) !layout.Piece {
    try check_deadline(io, deadline_ms);
    try layout.validate(torrent);
    const piece = try layout.info(torrent, index);
    _ = try layout.expected_piece_root(torrent, piece);
    _ = try layout.upload_length(torrent, piece);
    try check_deadline(io, deadline_ms);
    return piece;
}

const Capture = struct { request: Request, output: []u8 };
const Scan = struct { tree: *Tree, deadline_ms: i64, capture: ?Capture = null };

fn scan(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    piece: layout.Piece,
    options: Scan,
) !void {
    options.tree.invalidate();
    errdefer options.tree.invalidate();
    const width: usize = @intCast(torrent.piece_length_bytes / block_bytes_max);
    var block: [block_bytes_max]u8 = undefined;
    var sha1 = Sha1.init(.{});
    var offset: u32 = 0;
    while (offset < piece.length_bytes) {
        try check_deadline(io, options.deadline_ms);
        const length = @min(block.len, piece.length_bytes - offset);
        const bytes = block[0..length];
        if (try storage.read(io, bytes, piece.storage_offset_bytes + offset) != length)
            return error.FileLengthMismatch;
        try check_deadline(io, options.deadline_ms);
        if (options.capture) |capture| capture_block(capture, bytes, offset);
        if (torrent.hybrid != null) sha1.update(bytes);
        const digest = &options.tree.nodes[width + offset / block_bytes_max];
        Sha256.hash(bytes, digest, .{});
        offset += @intCast(length);
    }
    var parent = width - 1;
    while (parent != 0) : (parent -= 1) {
        options.tree.nodes[parent] = merkle.parent(
            options.tree.nodes[parent * 2],
            options.tree.nodes[parent * 2 + 1],
        );
    }
    const file = torrent.files[piece.file_index];
    const root_height = if (file.length_bytes > torrent.piece_length_bytes)
        try merkle.piece_height(torrent.piece_length_bytes)
    else
        file_height(file.length_bytes);
    const actual = options.tree.nodes[width >> @intCast(root_height)];
    const expected = try layout.expected_piece_root(torrent, piece);
    if (!std.mem.eql(u8, &actual, &expected)) return error.HashMismatch;
    try verify_sha1(io, torrent, piece, &sha1, &block, options.deadline_ms);
    try check_deadline(io, options.deadline_ms);
    options.tree.piece_index = piece.index;
}

fn file_height(length: u64) u6 {
    const count = length / block_bytes_max + @intFromBool(length % block_bytes_max != 0);
    return if (count == 1) 0 else @intCast(64 - @clz(count - 1));
}

fn capture_block(capture: Capture, bytes: []const u8, offset: u32) void {
    const start = @max(offset, capture.request.begin_bytes);
    const block_end = offset + @as(u32, @intCast(bytes.len));
    const request_end = capture.request.begin_bytes + capture.request.length_bytes;
    const end = @min(block_end, request_end);
    if (start >= end) return;
    const target = capture.output[start - capture.request.begin_bytes ..][0 .. end - start];
    @memcpy(target, bytes[start - offset ..][0 .. end - start]);
}

fn verify_sha1(
    io: Io,
    torrent: metainfo.Torrent,
    piece: layout.Piece,
    digest: *Sha1,
    scratch: []u8,
    deadline_ms: i64,
) !void {
    const hybrid = torrent.hybrid orelse return;
    var padding = try layout.upload_length(torrent, piece) - piece.length_bytes;
    @memset(scratch, 0);
    while (padding != 0) {
        try check_deadline(io, deadline_ms);
        const length = @min(padding, scratch.len);
        digest.update(scratch[0..length]);
        padding -= @intCast(length);
    }
    const start = @as(usize, hybrid.pieces.start) + @as(usize, piece.index) * 20;
    var actual: [20]u8 = undefined;
    digest.final(&actual);
    if (!std.mem.eql(u8, &actual, torrent.source[start..][0..20])) return error.HashMismatch;
}

fn check_deadline(io: Io, deadline_ms: i64) !void {
    try io.checkCancel();
    if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return error.Timeout;
}

const Fixture = struct {
    source: [4096]u8 = undefined,
    entries: [3]metainfo.File = undefined,
    paths: [3]@import("../bencode.zig").Span = undefined,
    data: []const u8,
    piece_length: u64,
    count: usize = 0,
    cursor: u32 = 0,
    piece_count: u32 = 0,
    length: u64 = 0,

    fn append(self: *Fixture, bytes: []const u8) !@import("../bencode.zig").Span {
        if (bytes.len > self.source.len - self.cursor) return error.BufferTooSmall;
        const start = self.cursor;
        @memcpy(self.source[start..][0..bytes.len], bytes);
        self.cursor += @intCast(bytes.len);
        return .{ .start = start, .end = self.cursor };
    }

    fn add_file(self: *Fixture, data: []const u8, name: []const u8) !void {
        const count: u32 = @intCast(data.len / self.piece_length +
            @intFromBool(data.len % self.piece_length != 0));
        const root = if (data.len != 0) try self.append(&(try merkle.root(data))) else null;
        const layer_start = self.cursor;
        if (data.len > self.piece_length) for (0..count) |index| {
            const first: usize = @intCast(index * self.piece_length);
            const bytes = data[first..@min(first + self.piece_length, data.len)];
            _ = try self.append(&(try merkle.piece_root(.{
                .bytes = bytes,
                .file_length_bytes = data.len,
                .piece_length_bytes = self.piece_length,
                .piece_index = index,
            })));
        };
        self.entries[self.count] = .{
            .length_bytes = data.len,
            .piece_start = self.piece_count,
            .piece_count = count,
            .path_components_start = @intCast(self.count),
            .path_components_count = 1,
            .pieces_root = root,
            .piece_layer = .{ .start = layer_start, .end = self.cursor },
        };
        self.paths[self.count] = try self.append(name);
        self.count += 1;
        self.piece_count += count;
        self.length += data.len;
    }

    fn torrent(self: *Fixture, multiple: bool, hybrid: bool) !metainfo.Torrent {
        try self.add_file(self.data, "a");
        if (multiple) {
            try self.add_file("de", "b");
            try self.add_file("", "empty");
        }
        var legacy: ?metainfo.Hybrid = null;
        if (hybrid) legacy = try self.hybrid_hashes(multiple);
        return .{
            .source = self.source[0..self.cursor],
            .files = self.entries[0..self.count],
            .path_components = self.paths[0..self.count],
            .info = .{},
            .name = .{},
            .announce = .{},
            .info_hash = @splat(0),
            .piece_length_bytes = self.piece_length,
            .length_bytes = self.length,
            .aligned_length_bytes = @as(u64, self.piece_count) * self.piece_length,
            .piece_count = self.piece_count,
            .private_torrent = false,
            .hybrid = legacy,
        };
    }

    fn hybrid_hashes(self: *Fixture, multiple: bool) !metainfo.Hybrid {
        const start = self.cursor;
        const logical_length = if (multiple)
            @as(u64, self.entries[0].piece_count) * self.piece_length + 2
        else
            self.length;
        const zeros: [block_bytes_max]u8 = @splat(0);
        for (self.entries[0..self.count], 0..) |file, file_index| {
            const data = if (file_index == 0) self.data else "de";
            for (0..file.piece_count) |index| {
                const first: usize = @intCast(index * self.piece_length);
                const bytes = data[first..@min(first + self.piece_length, file.length_bytes)];
                var digest = std.crypto.hash.Sha1.init(.{});
                digest.update(bytes);
                const global = @as(u64, file.piece_start + @as(u32, @intCast(index)));
                var missing = @min(self.piece_length, logical_length - global * self.piece_length) -
                    bytes.len;
                while (missing != 0) {
                    const length = @min(missing, zeros.len);
                    digest.update(zeros[0..length]);
                    missing -= length;
                }
                var hash: [20]u8 = undefined;
                digest.final(&hash);
                _ = try self.append(&hash);
            }
        }
        return .{
            .info_hash = @splat(0),
            .pieces = .{ .start = start, .end = self.cursor },
            .length_bytes = logical_length,
        };
    }
};

fn test_deadline() i64 {
    return Io.Clock.awake.now(testing_io).toMilliseconds() + 60000;
}

fn test_path(dir: Io.Dir, output: []u8) ![]const u8 {
    var parent: [4096]u8 = undefined;
    const length = try dir.realPath(testing_io, &parent);
    return std.fmt.bufPrint(output, "{s}/output", .{parent[0..length]});
}

test "v2 verified: block capture and leaf scans match every file and piece boundary" {
    const data = try std.testing.allocator.alloc(u8, 1024 * 1024 + 1);
    defer std.testing.allocator.free(data);
    for (data, 0..) |*byte, index| byte.* = @intCast((index * 7 + 3) % 251);
    for ([_]usize{ 1, 16383, 16384, 16385, 32769, data.len }) |length| {
        for ([_]u64{ 16384, 32768, 1024 * 1024 }) |piece_length| {
            try test_scan_case(data[0..length], piece_length);
        }
    }
}

fn test_scan_case(data: []const u8, piece_length: u64) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture = Fixture{ .data = data, .piece_length = piece_length };
    const torrent = try fixture.torrent(false, false);
    var workspace: @import("v2.zig").Workspace = .{};
    var path: [4096]u8 = undefined;
    const storage = try @import("v2.zig").open(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, data, 0);
    var output: [block_bytes_max]u8 = undefined;
    var leaves: [leaves_max]merkle.Hash = undefined;
    for (0..torrent.piece_count) |index| {
        const piece = try layout.info(torrent, @intCast(index));
        const begin: u32 = if (piece.length_bytes > 16388) 16380 else 0;
        const length = @min(8, piece.length_bytes - begin);
        const request: Request = .{ .begin_bytes = begin, .length_bytes = length };
        const deadline = test_deadline();
        const bytes = try read_block(io, storage, torrent, piece.index, request, &output, deadline);
        const expected = data[@intCast(piece.storage_offset_bytes + begin)..][0..length];
        try std.testing.expectEqualSlices(u8, expected, bytes);
        const count = try read_hashes(io, storage, torrent, piece.index, &leaves, test_deadline());
        for (0..count) |leaf| {
            const start: usize = @intCast(piece.storage_offset_bytes + leaf * block_bytes_max);
            const piece_end: usize = @intCast(piece.storage_offset_bytes + piece.length_bytes);
            const end = @min(start + block_bytes_max, piece_end);
            var hash: merkle.Hash = undefined;
            std.crypto.hash.sha2.Sha256.hash(data[start..end], &hash, .{});
            try std.testing.expectEqualSlices(u8, &hash, &leaves[leaf]);
        }
        for (leaves[count..]) |hash| try std.testing.expectEqual(@as(merkle.Hash, @splat(0)), hash);
    }
}

test "v2 verified: file gaps remain packed and hybrid SHA1 authenticates virtual zero padding" {
    try test_file_gaps(false);
    try test_file_gaps(true);
}

fn test_file_gaps(hybrid: bool) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const data: [32769]u8 = @splat(7);
    var fixture = Fixture{ .data = &data, .piece_length = 32768 };
    const torrent = try fixture.torrent(true, hybrid);
    var workspace: @import("v2.zig").Workspace = .{};
    var path: [4096]u8 = undefined;
    const storage = try @import("v2.zig").open(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, &data, 0);
    try storage.write(io, "de", data.len);
    var output: [block_bytes_max]u8 = @splat(0xa5);
    const request: Request = .{ .begin_bytes = 0, .length_bytes = if (hybrid) 8 else 1 };
    const deadline = test_deadline();
    const short = try read_block(io, storage, torrent, 1, request, &output, deadline);
    if (hybrid) {
        try std.testing.expectEqualSlices(u8, "\x07\x00\x00\x00\x00\x00\x00\x00", short);
    } else try std.testing.expectEqualSlices(u8, "\x07", short);
    const second_request: Request = .{ .begin_bytes = 0, .length_bytes = 2 };
    const second = try read_block(io, storage, torrent, 2, second_request, &output, deadline);
    try std.testing.expectEqualStrings("de", second);
    var leaves: [64]merkle.Hash = undefined;
    try std.testing.expectEqual(@as(usize, 1), try read_hashes(
        io,
        storage,
        torrent,
        1,
        &leaves,
        test_deadline(),
    ));
    try std.testing.expectEqual(@as(merkle.Hash, @splat(0)), leaves[1]);
    if (hybrid) {
        const expected = torrent.hybrid.?.pieces.start + 20;
        fixture.source[expected] ^= 1;
        try std.testing.expectError(
            error.HashMismatch,
            read_block(io, storage, torrent, 1, request, &output, deadline),
        );
        for (output) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
        @memset(&leaves, @as(merkle.Hash, @splat(0xa5)));
        try std.testing.expectError(
            error.HashMismatch,
            read_hashes(io, storage, torrent, 1, &leaves, deadline),
        );
        for (leaves) |hash| try std.testing.expectEqual(@as(merkle.Hash, @splat(0)), hash);
    } else {
        const invalid: Request = .{ .begin_bytes = 1, .length_bytes = 1 };
        try std.testing.expectError(
            error.InvalidBlockRange,
            read_block(io, storage, torrent, 1, invalid, &output, deadline),
        );
    }
}

test "v2 verified: trusted reads copy stored bytes and virtual padding without hashing" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const data: [32769]u8 = @splat(7);
    var fixture = Fixture{ .data = &data, .piece_length = 32768 };
    const torrent = try fixture.torrent(true, true);
    var workspace: @import("v2.zig").Workspace = .{};
    var path: [4096]u8 = undefined;
    const storage = try @import("v2.zig").open(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, &data, 0);
    try storage.write(io, "de", data.len);
    var output: [block_bytes_max]u8 = @splat(0xa5);
    const deadline = test_deadline();
    const padded: Request = .{ .begin_bytes = 0, .length_bytes = 8 };
    const tail = try read_trusted(io, storage, torrent, 1, padded, &output, deadline);
    try std.testing.expectEqualSlices(u8, "\x07\x00\x00\x00\x00\x00\x00\x00", tail);
    try storage.write(io, "X", 0);
    const head: Request = .{ .begin_bytes = 0, .length_bytes = 2 };
    const changed = try read_trusted(io, storage, torrent, 0, head, &output, deadline);
    try std.testing.expectEqualStrings("X\x07", changed);
    try std.testing.expectError(
        error.HashMismatch,
        read_block(io, storage, torrent, 0, head, &output, deadline),
    );
    const beyond: Request = .{ .begin_bytes = 32768, .length_bytes = 1 };
    try std.testing.expectError(
        error.InvalidBlockRange,
        read_trusted(io, storage, torrent, 1, beyond, &output, deadline),
    );
    try std.testing.expectError(
        error.InvalidPieceIndex,
        read_trusted(io, storage, torrent, 3, head, &output, deadline),
    );
    try std.testing.expectError(
        error.Timeout,
        read_trusted(io, storage, torrent, 0, head, &output, 0),
    );
}

test "v2 verified: resume capture survives mutation and failures invalidate outputs" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture = Fixture{ .data = "abc", .piece_length = 32768 };
    const torrent = try fixture.torrent(false, false);
    var workspace: @import("v2.zig").Workspace = .{};
    var path: [4096]u8 = undefined;
    const root = try test_path(temporary.dir, &path);
    const created = try @import("v2.zig").open(io, torrent, .{ .path = root }, &workspace);
    try created.write(io, "abc", 0);
    try created.sync(io);
    created.close(io);
    const storage = try @import("v2.zig").open(io, torrent, .{
        .path = root,
        .read_only = true,
    }, &workspace);
    defer storage.close(io);
    var output: [16]u8 = @splat(0xa5);
    const request: Request = .{ .begin_bytes = 0, .length_bytes = 3 };
    const captured = try read_block(io, storage, torrent, 0, request, &output, test_deadline());
    try temporary.dir.writeFile(io, .{ .sub_path = "output/a", .data = "bad" });
    try std.testing.expectEqualStrings("abc", captured);
    try std.testing.expectError(
        error.HashMismatch,
        read_block(io, storage, torrent, 0, request, &output, test_deadline()),
    );
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    try temporary.dir.writeFile(io, .{ .sub_path = "output/a", .data = "a" });
    try std.testing.expectError(
        error.FileLengthMismatch,
        read_block(io, storage, torrent, 0, request, &output, test_deadline()),
    );
    var tree: Tree = .{};
    tree.piece_index = 9;
    @memset(&tree.nodes, @as(merkle.Hash, @splat(0xa5)));
    try std.testing.expectError(error.Timeout, scan_piece(io, storage, torrent, 0, &tree, 0));
    try std.testing.expectEqual(@as(?u32, null), tree.piece_index);
    for (tree.nodes) |hash| try std.testing.expectEqual(@as(merkle.Hash, @splat(0)), hash);
    try std.testing.expect(@sizeOf(Tree) <= 4104);
}

test "v2 verified: hostile metadata indices ranges and capacities reject before I O" {
    var fixture = Fixture{ .data = "abc", .piece_length = 32768 };
    var torrent = try fixture.torrent(false, false);
    var output: [16]u8 = @splat(0xa5);
    const requests = [_]Request{
        .{ .begin_bytes = 3, .length_bytes = 1 },
        .{ .begin_bytes = 0, .length_bytes = 0 },
        .{ .begin_bytes = 0xffffffff, .length_bytes = 1 },
        .{ .begin_bytes = 0, .length_bytes = 16385 },
        .{ .begin_bytes = 1, .length_bytes = 3 },
    };
    for (requests) |request| try std.testing.expectError(
        error.InvalidBlockRange,
        read_block(testing_io, undefined, torrent, 0, request, &output, test_deadline()),
    );
    const request: Request = .{ .begin_bytes = 0, .length_bytes = 2 };
    try std.testing.expectError(error.BufferTooSmall, read_block(
        testing_io,
        undefined,
        torrent,
        0,
        request,
        output[0..1],
        test_deadline(),
    ));
    try std.testing.expectError(error.InvalidPieceIndex, read_block(
        testing_io,
        undefined,
        torrent,
        1,
        request,
        &output,
        test_deadline(),
    ));
    var leaves: [65]merkle.Hash = undefined;
    try std.testing.expectError(error.BufferTooSmall, read_hashes(
        testing_io,
        undefined,
        torrent,
        0,
        &leaves,
        test_deadline(),
    ));
    try std.testing.expectError(error.BufferTooSmall, read_hashes(
        testing_io,
        undefined,
        torrent,
        0,
        leaves[0..0],
        test_deadline(),
    ));
    torrent.aligned_length_bytes += 1;
    try std.testing.expectError(error.InvalidMetadata, read_block(
        testing_io,
        undefined,
        torrent,
        0,
        request,
        &output,
        test_deadline(),
    ));
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
}

test "v2 verified: copied capture remains stable when the bounded read scratch is reused" {
    var block: [8]u8 = "abcdefgh".*;
    var output: [4]u8 = @splat(0);
    capture_block(.{
        .request = .{ .begin_bytes = 2, .length_bytes = 4 },
        .output = &output,
    }, &block, 0);
    @memset(&block, 'x');
    try std.testing.expectEqualStrings("cdef", &output);
}

fn check_native_padding(piece_length: u32, leaves: []merkle.Hash) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "packed", .{ .read = true });
    defer file.close(io);
    const data = try std.testing.allocator.alloc(u8, 32769);
    defer std.testing.allocator.free(data);
    @memset(data, 7);
    var fixture: Fixture = .{ .data = data, .piece_length = piece_length };
    const torrent = try fixture.torrent(true, true);
    try file.writePositionalAll(io, data, 0);
    try file.writePositionalAll(io, "de", data.len);
    const storage: files.Storage = .{ .single = file };
    var scratch: [block_bytes_max]u8 = undefined;
    var output: [8]u8 = @splat(0xa5);
    const request: Request = .{ .begin_bytes = 32767, .length_bytes = 8 };
    const bytes = try read_block_native(
        io,
        storage,
        torrent,
        0,
        request,
        &output,
        &scratch,
        test_deadline(),
    );
    try std.testing.expectEqualSlices(u8, &.{ 7, 7, 0, 0, 0, 0, 0, 0 }, bytes);
    try std.testing.expectEqual(@as(usize, 3), try read_hashes_native(
        io,
        storage,
        torrent,
        0,
        leaves,
        &scratch,
        test_deadline(),
    ));
    for (leaves[3..]) |hash| try std.testing.expectEqual(@as(merkle.Hash, @splat(0)), hash);
    const padding: Request = .{ .begin_bytes = piece_length - 8, .length_bytes = 8 };
    const padding_deadline = test_deadline();
    const padded = &output;
    _ = try read_block_native(io, storage, torrent, 0, padding, padded, &scratch, padding_deadline);
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    try std.testing.expectError(error.PieceTooLarge, read_block(
        io,
        storage,
        torrent,
        0,
        request,
        &output,
        test_deadline(),
    ));
    fixture.source[torrent.hybrid.?.pieces.start] ^= 1;
    try check_native_sha1_failure(storage, torrent, padding, leaves);
}

fn check_native_sha1_failure(
    storage: files.Storage,
    torrent: metainfo.Torrent,
    padding: Request,
    leaves: []merkle.Hash,
) !void {
    const io = testing_io;
    var scratch: [block_bytes_max]u8 = undefined;
    var output: [8]u8 = undefined;
    @memset(&output, 0xa5);
    try std.testing.expectError(error.HashMismatch, read_block_native(
        io,
        storage,
        torrent,
        0,
        padding,
        &output,
        &scratch,
        test_deadline(),
    ));
    for (output) |byte| try std.testing.expectEqual(@as(u8, 0), byte);
    @memset(leaves, @as(merkle.Hash, @splat(0xa5)));
    try std.testing.expectError(error.HashMismatch, read_hashes_native(
        io,
        storage,
        torrent,
        0,
        leaves,
        &scratch,
        test_deadline(),
    ));
    for (leaves) |hash| try std.testing.expectEqual(@as(merkle.Hash, @splat(0)), hash);
}

test "native v2 verified: hybrid padding and short roots stay authenticated" {
    const leaves = try std.testing.allocator.alloc(merkle.Hash, 4096);
    defer std.testing.allocator.free(leaves);
    try check_native_padding(4 * 1024 * 1024, leaves[0..256]);
    try check_native_padding(64 * 1024 * 1024, leaves);
}

test "native v2 verified: oversized leaves and aliased output reject with bounded invalidation" {
    const io = testing_io;
    var fixture: Fixture = .{ .data = "abc", .piece_length = 64 * 1024 * 1024 };
    const torrent = try fixture.torrent(false, false);
    var scratch: [block_bytes_max]u8 = undefined;
    const leaves = try std.testing.allocator.alloc(merkle.Hash, 4098);
    defer std.testing.allocator.free(leaves);
    @memset(leaves, @as(merkle.Hash, @splat(0xa5)));
    try std.testing.expectError(error.BufferTooSmall, read_hashes_native(
        io,
        undefined,
        torrent,
        0,
        leaves[0..4097],
        &scratch,
        test_deadline(),
    ));
    for (leaves[0..4096]) |hash| try std.testing.expectEqual(@as(merkle.Hash, @splat(0)), hash);
    for (leaves[4096..]) |hash|
        try std.testing.expectEqual(@as(merkle.Hash, @splat(0xa5)), hash);
    const request: Request = .{ .begin_bytes = 0, .length_bytes = 3 };
    var output: [3]u8 = @splat(0xa5);
    try std.testing.expectError(error.Timeout, read_block_native(
        io,
        undefined,
        torrent,
        0,
        request,
        &output,
        &scratch,
        0,
    ));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0 }, &output);
    try std.testing.expectError(error.OverlappingBuffers, read_block_native(
        io,
        undefined,
        torrent,
        0,
        request,
        scratch[0..3],
        &scratch,
        test_deadline(),
    ));
}
