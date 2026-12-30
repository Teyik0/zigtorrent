const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const wire = @import("hash.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const merkle = @import("../torrent/merkle.zig");
const Sha256 = @import("../crypto/sha256.zig").Sha256;

pub const requests_max = 64;
pub const NativeWorkspace = struct { nodes: [8192]merkle.Hash };

const MissingReader = struct {
    fn read_piece(_: MissingReader, _: usize, _: u32) error{HashUnavailable}![]const u8 {
        return error.HashUnavailable;
    }
};

pub fn respond(torrent: metainfo.Torrent, request: wire.Request, output: []u8) ![]const u8 {
    return respond_with_reader(torrent, request, output, MissingReader{});
}

pub fn respond_with_reader(
    torrent: metainfo.Torrent,
    request: wire.Request,
    output: []u8,
    reader: anytype,
) ![]const u8 {
    var nodes: [128]merkle.Hash = undefined;
    return respond_bounded(torrent, request, output, reader, &nodes, 1024 * 1024);
}

pub fn respond_native_with_reader(
    torrent: metainfo.Torrent,
    request: wire.Request,
    output: []u8,
    reader: anytype,
    workspace: *NativeWorkspace,
) ![]const u8 {
    return respond_bounded(torrent, request, output, reader, &workspace.nodes, 64 * 1024 * 1024);
}

fn respond_bounded(
    torrent: metainfo.Torrent,
    request: wire.Request,
    output: []u8,
    reader: anytype,
    nodes: []merkle.Hash,
    piece_length_max: u32,
) ![]const u8 {
    const cache_bytes = std.mem.sliceAsBytes(nodes);
    if (metadata_overlap(output, torrent) or overlaps(output, cache_bytes) or
        metadata_overlap(cache_bytes, torrent)) return error.OverlappingBuffers;
    if (request.length > wire.hashes_max) return wire.encode(.{ .reject = request }, output);
    try wire.validate(request);
    const selected = try find_file(torrent, request.root, reader) orelse
        return wire.encode(.{ .reject = request }, output);
    const model = try Model.init(torrent, selected, piece_length_max);
    wire.validate_file(request, .{
        .length_bytes = model.file.length_bytes,
        .pieces_root = request.root,
    }) catch return wire.encode(.{ .reject = request }, output);
    var cache: Cache = .{ .nodes = nodes };
    return write_response(model, request, output, reader, &cache) catch |err| {
        if (err == error.HashUnavailable) return wire.encode(.{ .reject = request }, output);
        return err;
    };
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

const Model = struct {
    torrent: metainfo.Torrent,
    file_index: usize,
    file: metainfo.File,
    height: u6,
    root: merkle.Hash,
    hashes: []const u8,

    fn init(torrent: metainfo.Torrent, index: usize, piece_length_max: u32) !Model {
        if (torrent.source.len > metainfo.source_bytes_scaled_max or
            torrent.piece_length_bytes > piece_length_max) return error.InvalidMetadata;
        const height = try merkle.piece_height(torrent.piece_length_bytes);
        const file = torrent.files[index];
        const count = file.length_bytes / torrent.piece_length_bytes +
            @intFromBool(file.length_bytes % torrent.piece_length_bytes != 0);
        if (count == 0 or count > metainfo.pieces_max or count != file.piece_count)
            return error.InvalidMetadata;
        const span = file.pieces_root orelse return error.InvalidMetadata;
        const root = torrent.source[span.start..span.end][0..32].*;
        const hashes = if (file.length_bytes > torrent.piece_length_bytes)
            try layer(torrent, file)
        else
            &.{};
        if (hashes.len != 0) try merkle.validate_layer(.{
            .file_length_bytes = file.length_bytes,
            .piece_length_bytes = torrent.piece_length_bytes,
            .hashes = hashes,
            .expected_root = root,
        });
        return .{
            .torrent = torrent,
            .file_index = index,
            .file = file,
            .height = height,
            .root = root,
            .hashes = hashes,
        };
    }
};

const Position = struct { height: u6, index: u64 };

fn write_response(
    model: Model,
    request: wire.Request,
    output: []u8,
    reader: anytype,
    cache: *Cache,
) ![]const u8 {
    const count = try wire.hash_count(request);
    const required = wire.header_bytes + count * 32;
    if (output.len < required) return error.BufferTooSmall;
    _ = try wire.encode(.{ .request = request }, output);
    var cursor: usize = wire.header_bytes;
    for (0..request.length) |index| {
        append(output, &cursor, try node_hash(model, .{
            .height = @intCast(request.base_layer),
            .index = @as(u64, request.index) + index,
        }, reader, cache));
    }
    const first: u6 = @intCast(@ctz(request.length));
    if (first <= request.proof_layers) {
        for (first..request.proof_layers + 1) |level| {
            const shift: u6 = @intCast(level);
            append(output, &cursor, try node_hash(model, .{
                .height = @intCast(request.base_layer + level),
                .index = (@as(u64, request.index) >> shift) ^ 1,
            }, reader, cache));
        }
    }
    if (cursor != required) return error.InvalidHashCount;
    output[4] = 22;
    std.mem.writeInt(u32, output[0..4], @intCast(required - 4), .big);
    return output[0..required];
}

fn node_hash(model: Model, position: Position, reader: anytype, cache: *Cache) !merkle.Hash {
    const blocks = model.file.length_bytes / merkle.block_bytes +
        @intFromBool(model.file.length_bytes % merkle.block_bytes != 0);
    const first = position.index << position.height;
    if (first >= blocks) return merkle.zero_hash(position.height);
    if (position.height >= model.height) {
        const shift: u6 = position.height - model.height;
        return subtree(model.hashes, .{
            .height = model.height,
            .first = position.index << shift,
            .count = @as(u64, 1) << shift,
        });
    }
    const piece_index: u32 = @intCast(first >> model.height);
    try cache.load(model, reader, piece_index);
    const width = @as(u32, 1) << @intCast(model.height - position.height);
    const local: u32 = @intCast(position.index & (width - 1));
    return cache.nodes[width + local];
}

const Cache = struct {
    nodes: []merkle.Hash,
    piece_index: ?u32 = null,

    fn load(self: *Cache, model: Model, reader: anytype, index: u32) !void {
        if (self.piece_index == index) return;
        const offset = @as(u64, index) * model.torrent.piece_length_bytes;
        if (offset >= model.file.length_bytes) return error.InvalidPieceIndex;
        const expected = @min(model.torrent.piece_length_bytes, model.file.length_bytes - offset);
        const width = @as(u32, 1) << @as(u5, @intCast(model.height));
        if (self.nodes.len < @as(usize, width) * 2) return error.BufferTooSmall;
        @memset(self.nodes[width..][0..width], @as(merkle.Hash, @splat(0)));
        const read: PieceRead = .{ .index = index, .bytes_len = expected };
        try fill_leaves(model, reader, read, self.nodes[width..][0..width]);
        var parent = width - 1;
        while (parent != 0) : (parent -= 1) {
            self.nodes[parent] = merkle.parent(self.nodes[parent * 2], self.nodes[parent * 2 + 1]);
        }
        const root_height: u6 = if (model.hashes.len != 0) model.height else blk: {
            const blocks = expected / merkle.block_bytes +
                @intFromBool(expected % merkle.block_bytes != 0);
            break :blk if (blocks == 1) 0 else @intCast(64 - @clz(blocks - 1));
        };
        const expected_root = if (model.hashes.len != 0)
            base_hash(model.hashes, index, merkle.zero_hash(model.height))
        else
            model.root;
        const actual = self.nodes[width >> @as(u5, @intCast(root_height))];
        if (!std.mem.eql(u8, &expected_root, &actual)) return error.HashMismatch;
        self.piece_index = index;
    }
};

const PieceRead = struct { index: u32, bytes_len: u64 };

fn fill_leaves(model: Model, reader: anytype, options: PieceRead, leaves: []merkle.Hash) !void {
    const Reader = switch (@typeInfo(@TypeOf(reader))) {
        .pointer => |pointer| pointer.child,
        else => @TypeOf(reader),
    };
    const blocks = options.bytes_len / merkle.block_bytes +
        @intFromBool(options.bytes_len % merkle.block_bytes != 0);
    if (comptime @hasDecl(Reader, "read_piece_hashes")) {
        const count = try reader.read_piece_hashes(model.file_index, options.index, leaves);
        if (count != blocks) return error.FileLengthMismatch;
        const zero: merkle.Hash = @splat(0);
        for (leaves[@intCast(blocks)..]) |hash| {
            if (!std.mem.eql(u8, &hash, &zero)) return error.InvalidMerklePadding;
        }
    } else {
        const bytes = try reader.read_piece(model.file_index, options.index);
        if (bytes.len != options.bytes_len) return error.FileLengthMismatch;
        var cursor: usize = 0;
        while (cursor < bytes.len) : (cursor += merkle.block_bytes) {
            const block = bytes[cursor..@min(cursor + merkle.block_bytes, bytes.len)];
            Sha256.hash(block, &leaves[cursor / merkle.block_bytes], .{});
        }
    }
}

fn find_file(torrent: metainfo.Torrent, root: merkle.Hash, reader: anytype) !?usize {
    if (torrent.source.len > metainfo.source_bytes_scaled_max) return error.InvalidMetadata;
    if (torrent.files.len > metainfo.files_scaled_max) return error.TooManyFiles;
    var selected: ?usize = null;
    var geometry: ?usize = null;
    for (torrent.files, 0..) |file, index| {
        const span = file.pieces_root orelse continue;
        if (span.start > span.end or span.end > torrent.source.len or span.end - span.start != 32)
            return error.InvalidMetadata;
        if (!std.mem.eql(u8, torrent.source[span.start..span.end], &root)) continue;
        if (geometry) |previous| {
            const previous_file = torrent.files[previous];
            if (previous_file.length_bytes != file.length_bytes or
                previous_file.piece_count != file.piece_count) return error.InvalidMetadata;
        } else geometry = index;
        if (selected == null and try file_available(reader, index)) selected = index;
    }
    return selected;
}

fn file_available(reader: anytype, index: usize) !bool {
    const Reader = switch (@typeInfo(@TypeOf(reader))) {
        .pointer => |pointer| pointer.child,
        else => @TypeOf(reader),
    };
    if (comptime @hasDecl(Reader, "file_available")) return reader.file_available(index);
    return true;
}

fn layer(torrent: metainfo.Torrent, file: metainfo.File) ![]const u8 {
    const span = file.piece_layer;
    const expected = file.length_bytes / torrent.piece_length_bytes +
        @intFromBool(file.length_bytes % torrent.piece_length_bytes != 0);
    if (file.piece_count == 0 or file.piece_count > metainfo.pieces_max or
        file.piece_count != expected or
        span.start > span.end or span.end > torrent.source.len or
        span.end - span.start != @as(u64, file.piece_count) * 32) return error.InvalidMetadata;
    return torrent.source[span.start..span.end];
}

const Subtree = struct { height: u6, first: u64, count: u64 };

fn base_hash(hashes: []const u8, index: u64, zero: merkle.Hash) merkle.Hash {
    if (index >= hashes.len / 32) return zero;
    const offset: usize = @intCast(index * 32);
    return hashes[offset..][0..32].*;
}

fn subtree(hashes: []const u8, options: Subtree) !merkle.Hash {
    if (options.count == 0 or options.count > metainfo.pieces_max or
        !std.math.isPowerOfTwo(options.count) or
        options.first > metainfo.pieces_max - options.count) return error.InvalidHashRequest;
    var stack: [17]merkle.Hash = undefined;
    const zero = merkle.zero_hash(options.height);
    for (0..options.count) |index| {
        var value = base_hash(hashes, options.first + index, zero);
        var position = index;
        var height: usize = 0;
        while (position & 1 != 0) {
            value = merkle.parent(stack[height], value);
            height += 1;
            position >>= 1;
        }
        stack[height] = value;
    }
    return stack[@ctz(options.count)];
}

fn append(output: []u8, cursor: *usize, value: merkle.Hash) void {
    @memcpy(output[cursor.*..][0..32], &value);
    cursor.* += 32;
}

const Fixture = struct {
    source: [192]u8 = undefined,
    files: [1]metainfo.File = undefined,

    fn torrent(self: *Fixture) !metainfo.Torrent {
        _ = try std.fmt.hexToBytes(
            &self.source,
            "adab913ef21b15e4d822a094c3a5adb2b9fb304a75f5e920a0a98be8f1007ba8" ++
                "6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d" ++
                "4bf5122f344554c53bde2ebb8cd2b7e3d1600ad631c385a5d7cce23c7785459a" ++
                "dbc1b4c900ffe48d575b5da5c638040125f65db0fe3e24494b76ea986457d986" ++
                "084fed08b978af4d7d196a7446a86b58009e636b611db16211b65a9aadff29c5" ++
                "e52d9c508c502347344d8c07ad91cbd6068afc75ff6292f062a09ca381c89e71",
        );
        self.files = .{.{
            .length_bytes = 4 * 32768 + 1,
            .piece_start = 0,
            .piece_count = 5,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
            .piece_layer = .{ .start = 32, .end = 192 },
        }};
        return .{
            .source = &self.source,
            .info = .{},
            .name = .{},
            .announce = .{},
            .path_components = &.{},
            .info_hash = @splat(0),
            .private_torrent = false,
            .files = &self.files,
            .piece_length_bytes = 32768,
            .length_bytes = 4 * 32768 + 1,
            .aligned_length_bytes = 5 * 32768,
            .piece_count = 5,
        };
    }

    fn request(self: *const Fixture) wire.Request {
        return .{
            .root = self.source[0..32].*,
            .base_layer = 1,
            .index = 2,
            .length = 2,
            .proof_layers = 2,
        };
    }
};

test "hash service: nonzero subtree and padded uncle match independent SHA256 vectors" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    var output: [wire.frame_bytes_max]u8 = undefined;
    const encoded = try respond(torrent, fixture.request(), &output);
    const response = (try wire.decode(encoded)).hashes;
    var expected: [128]u8 = undefined;
    _ = try std.fmt.hexToBytes(
        &expected,
        "dbc1b4c900ffe48d575b5da5c638040125f65db0fe3e24494b76ea986457d986" ++
            "084fed08b978af4d7d196a7446a86b58009e636b611db16211b65a9aadff29c5" ++
            "30e1867424e66e8b6d159246db94e3486778136f7e386ff5f001859d6b8484ab" ++
            "f63bdd60c6fe1960be684b98362944002509341f3f83b0b6dbc966c84e150690",
    );
    try std.testing.expectEqualSlices(u8, &expected, response.hashes);
    try wire.verify(response, .{
        .length_bytes = torrent.files[0].length_bytes,
        .pieces_root = fixture.request().root,
    });
    try std.testing.expectError(
        error.BufferTooSmall,
        respond(torrent, fixture.request(), output[0 .. encoded.len - 1]),
    );
}

test "hash service: unknown roots unsupported layers and padded bounds reject explicitly" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    var output: [wire.frame_bytes_max]u8 = undefined;
    var request = fixture.request();
    request.root[0] ^= 1;
    try std.testing.expect((try wire.decode(try respond(torrent, request, &output))) == .reject);
    request = fixture.request();
    request.base_layer = 0;
    try std.testing.expect((try wire.decode(try respond(torrent, request, &output))) == .reject);
    request = fixture.request();
    request.index = 8;
    try std.testing.expect((try wire.decode(try respond(torrent, request, &output))) == .reject);
    request = fixture.request();
    fixture.files[0].piece_count = 1;
    try std.testing.expectError(error.InvalidMetadata, respond(torrent, request, &output));
}

const Reference = struct {
    nodes: [256]merkle.Hash = undefined,
    width: u32 = 1,
    height: u6 = 0,

    fn init(self: *Reference, bytes: []const u8) !void {
        const blocks = bytes.len / merkle.block_bytes +
            @intFromBool(bytes.len % merkle.block_bytes != 0);
        while (self.width < blocks) {
            self.width *= 2;
            self.height += 1;
        }
        if (self.width > 128) return error.BufferTooSmall;
        @memset(self.nodes[self.width..][0..self.width], @as(merkle.Hash, @splat(0)));
        for (0..blocks) |index| {
            const start = index * merkle.block_bytes;
            const block = bytes[start..@min(start + merkle.block_bytes, bytes.len)];
            std.crypto.hash.sha2.Sha256.hash(block, &self.nodes[self.width + index], .{});
        }
        var index = self.width - 1;
        while (index != 0) : (index -= 1) {
            var pair: [64]u8 = undefined;
            pair[0..32].* = self.nodes[index * 2];
            pair[32..64].* = self.nodes[index * 2 + 1];
            std.crypto.hash.sha2.Sha256.hash(&pair, &self.nodes[index], .{});
        }
    }

    fn get(self: *const Reference, height: u6, index: u32) merkle.Hash {
        return self.nodes[(self.width >> @as(u5, @intCast(height))) + index];
    }
};

const ReaderFixture = struct {
    source: [4096]u8 = undefined,
    entries: [2]metainfo.File = undefined,
    data: []u8,
    reference: Reference = .{},
    piece_length: u64,
    calls: u32 = 0,
    missing: bool = false,
    short: bool = false,
    long: bool = false,
    failure: ?anyerror = null,

    fn torrent(self: *ReaderFixture) !metainfo.Torrent {
        try self.reference.init(self.data);
        self.source[0..32].* = self.reference.nodes[1];
        const height = try merkle.piece_height(self.piece_length);
        const count: u32 = @intCast(self.data.len / self.piece_length +
            @intFromBool(self.data.len % self.piece_length != 0));
        var length: usize = 32;
        if (self.data.len > self.piece_length) {
            for (0..count) |index| {
                const hash = self.reference.get(height, @intCast(index));
                self.source[length..][0..32].* = hash;
                length += 32;
            }
        }
        self.entries[0] = .{
            .length_bytes = self.data.len,
            .piece_start = 0,
            .piece_count = count,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
            .piece_layer = .{ .start = 32, .end = @intCast(length) },
        };
        return .{
            .source = self.source[0..length],
            .files = self.entries[0..1],
            .path_components = &.{},
            .info = .{},
            .name = .{},
            .announce = .{},
            .info_hash = @splat(0),
            .piece_length_bytes = self.piece_length,
            .length_bytes = self.data.len,
            .aligned_length_bytes = @as(u64, count) * self.piece_length,
            .piece_count = count,
            .private_torrent = false,
        };
    }

    pub fn read_piece(self: *ReaderFixture, file: usize, index: u32) ![]const u8 {
        try std.testing.expectEqual(@as(usize, 0), file);
        self.calls += 1;
        if (self.failure) |err| return err;
        if (self.missing) return error.HashUnavailable;
        const offset: usize = @intCast(@as(u64, index) * self.piece_length);
        if (offset >= self.data.len) return error.InvalidPieceIndex;
        var end = @min(offset + self.piece_length, self.data.len);
        if (self.short) end -= 1;
        if (self.long and end < self.data.len) end += 1;
        return self.data[offset..end];
    }
};

fn check_reference(
    fixture: *ReaderFixture,
    torrent: metainfo.Torrent,
    request: wire.Request,
) !void {
    fixture.calls = 0;
    var output: [wire.frame_bytes_max]u8 = undefined;
    const encoded = try respond_with_reader(torrent, request, &output, fixture);
    const response = (try wire.decode(encoded)).hashes;
    try wire.verify(response, .{ .length_bytes = fixture.data.len, .pieces_root = request.root });
    var cursor: usize = 0;
    for (0..request.length) |index| {
        const expected = fixture.reference.get(
            @intCast(request.base_layer),
            request.index + @as(u32, @intCast(index)),
        );
        try std.testing.expectEqualSlices(u8, &expected, response.hashes[cursor..][0..32]);
        cursor += 32;
    }
    const first = @ctz(request.length);
    if (first <= request.proof_layers) {
        for (first..request.proof_layers + 1) |level| {
            const expected = fixture.reference.get(
                @intCast(request.base_layer + level),
                (request.index >> @as(u5, @intCast(level))) ^ 1,
            );
            try std.testing.expectEqualSlices(u8, &expected, response.hashes[cursor..][0..32]);
            cursor += 32;
        }
    }
    try std.testing.expectEqual(response.hashes.len, cursor);
    const height = try merkle.piece_height(torrent.piece_length_bytes);
    if (request.base_layer >= height) {
        try std.testing.expectEqual(@as(u32, 0), fixture.calls);
        const metadata_response = try respond(torrent, request, &output);
        try std.testing.expect((try wire.decode(metadata_response)) == .hashes);
    } else {
        const blocks = @as(u64, request.length) << @as(u6, @intCast(request.base_layer));
        const bound = @max(@as(u64, 1), blocks >> height);
        try std.testing.expect(fixture.calls <= bound);
    }
}

fn check_case(fixture: *ReaderFixture, torrent: metainfo.Torrent) !void {
    for (0..fixture.reference.height) |base| {
        const width = fixture.reference.width >> @as(u5, @intCast(base));
        var length: u32 = 2;
        while (length <= width) : (length *= 2) {
            const request: wire.Request = .{
                .root = fixture.source[0..32].*,
                .base_layer = @intCast(base),
                .index = 0,
                .length = length,
                .proof_layers = fixture.reference.height - @as(u32, @intCast(base)) - 1,
            };
            try check_reference(fixture, torrent, request);
            if (width > length) {
                var last = request;
                last.index = width - length;
                try check_reference(fixture, torrent, last);
            }
        }
    }
}

test "hash service: all layers match independent flat trees across file and piece boundaries" {
    const data = try std.testing.allocator.alloc(u8, 1024 * 1024 + 1);
    defer std.testing.allocator.free(data);
    for (data, 0..) |*byte, index| byte.* = @intCast((index * 7 + 3) % 251);
    for ([_]usize{ 1, 16384, 16385, 32768, 32769, 65537, 131073, data.len }) |length| {
        for ([_]u64{ 16384, 32768, 131072, 1024 * 1024 }) |piece_length| {
            var fixture = ReaderFixture{ .data = data[0..length], .piece_length = piece_length };
            try check_case(&fixture, try fixture.torrent());
        }
    }
}

test "hash service: one verified piece serves sixty four leaves and all lower proofs" {
    const data = try std.testing.allocator.alloc(u8, 1024 * 1024 + 1);
    defer std.testing.allocator.free(data);
    @memset(data, 7);
    var fixture = ReaderFixture{ .data = data, .piece_length = 1024 * 1024 };
    const torrent = try fixture.torrent();
    try check_reference(&fixture, torrent, .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = 0,
        .length = 64,
        .proof_layers = 6,
    });
    try std.testing.expectEqual(@as(u32, 1), fixture.calls);
    var output: [wire.frame_bytes_max]u8 = undefined;
    const padding: wire.Request = .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = 66,
        .length = 2,
        .proof_layers = 0,
    };
    const response = (try wire.decode(try respond(torrent, padding, &output))).hashes;
    const zero: [64]u8 = @splat(0);
    try std.testing.expectEqualSlices(u8, &zero, response.hashes);
    try std.testing.expect(@sizeOf(Cache) <= 4104);
}

test "hash service: missing corrupt truncated and failed readers never expose successful proof" {
    var data: [65537]u8 = @splat(3);
    var fixture = ReaderFixture{ .data = &data, .piece_length = 32768 };
    const torrent = try fixture.torrent();
    const request: wire.Request = .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 2,
    };
    var output: [wire.frame_bytes_max]u8 = undefined;
    try std.testing.expect((try wire.decode(try respond(torrent, request, &output))) == .reject);
    fixture.missing = true;
    try std.testing.expect((try wire.decode(try respond_with_reader(
        torrent,
        request,
        &output,
        &fixture,
    ))) == .reject);
    fixture.missing = false;
    fixture.short = true;
    try std.testing.expectError(
        error.FileLengthMismatch,
        respond_with_reader(torrent, request, &output, &fixture),
    );
    try std.testing.expectEqual(@as(u8, 21), output[4]);
    fixture.short = false;
    fixture.long = true;
    try std.testing.expectError(
        error.FileLengthMismatch,
        respond_with_reader(torrent, request, &output, &fixture),
    );
    fixture.long = false;
    const errors = [_]anyerror{
        error.Canceled, error.HashMismatch, error.AccessDenied, error.InputOutput,
    };
    for (errors) |err| {
        fixture.failure = err;
        try std.testing.expectError(err, respond_with_reader(torrent, request, &output, &fixture));
        try std.testing.expectEqual(@as(u8, 21), output[4]);
    }
    fixture.failure = null;
    data[0] ^= 1;
    try std.testing.expectError(
        error.HashMismatch,
        respond_with_reader(torrent, request, &output, &fixture),
    );
    data[0] ^= 1;
    fixture.calls = 0;
    const required = wire.header_bytes + 32 * try wire.hash_count(request);
    try std.testing.expectError(
        error.BufferTooSmall,
        respond_with_reader(torrent, request, output[0 .. required - 1], &fixture),
    );
    try std.testing.expectEqual(@as(u32, 0), fixture.calls);
}

test "hash service: duplicate roots require identical file geometry and bounded metadata" {
    var data: [65537]u8 = @splat(3);
    var fixture = ReaderFixture{ .data = &data, .piece_length = 32768 };
    var torrent = try fixture.torrent();
    fixture.entries[1] = fixture.entries[0];
    torrent.files = &fixture.entries;
    const request: wire.Request = .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 2,
    };
    try check_reference(&fixture, torrent, request);
    var output: [wire.frame_bytes_max]u8 = undefined;
    fixture.entries[1].length_bytes += 1;
    try std.testing.expectError(
        error.InvalidMetadata,
        respond_with_reader(torrent, request, &output, &fixture),
    );
    fixture.entries[1] = fixture.entries[0];
    fixture.entries[1].pieces_root = .{ .start = 64, .end = 32 };
    try std.testing.expectError(
        error.InvalidMetadata,
        respond_with_reader(torrent, request, &output, &fixture),
    );
    torrent.files = fixture.entries[0..1];
    fixture.source[32] ^= 1;
    try std.testing.expectError(
        error.MerkleRootMismatch,
        respond_with_reader(torrent, request, &output, &fixture),
    );
    fixture.source[32] ^= 1;
    const many = try std.testing.allocator.alloc(metainfo.File, metainfo.files_scaled_max + 1);
    defer std.testing.allocator.free(many);
    @memset(many, fixture.entries[0]);
    torrent.files = many;
    try std.testing.expectError(
        error.TooManyFiles,
        respond_with_reader(torrent, request, &output, &fixture),
    );
}

test "hash service: hostile layer indices proof bounds and oversized requests stay bounded" {
    var fixture: Fixture = .{};
    const torrent = try fixture.torrent();
    var request = fixture.request();
    var output: [wire.frame_bytes_max]u8 = undefined;
    request.length = 1024;
    request.index = 0;
    try std.testing.expect((try wire.decode(try respond(torrent, request, &output))) == .reject);
    request = fixture.request();
    request.base_layer = 51;
    try std.testing.expectError(error.InvalidHashRequest, respond(torrent, request, &output));
    request = fixture.request();
    request.proof_layers = 51;
    try std.testing.expectError(error.InvalidHashRequest, respond(torrent, request, &output));
    request = fixture.request();
    request.index = 0xfffffffe;
    try std.testing.expect((try wire.decode(try respond(torrent, request, &output))) == .reject);
    request = fixture.request();
    request.base_layer = 2;
    request.index = 0;
    request.proof_layers = 1;
    const upper = (try wire.decode(try respond(torrent, request, &output))).hashes;
    try wire.verify(upper, .{ .length_bytes = torrent.length_bytes, .pieces_root = request.root });
}

test "hash service: fuzz hostile requests cannot bypass bounded authenticated response" {
    try std.testing.fuzz({}, fuzz_reader, .{});
}

fn fuzz_reader(_: void, smith: *std.testing.Smith) !void {
    var data: [32769]u8 = @splat(7);
    var fixture = ReaderFixture{ .data = &data, .piece_length = 32768 };
    const torrent = try fixture.torrent();
    var request: wire.Request = .{
        .root = fixture.source[0..32].*,
        .base_layer = smith.value(u32) % 8,
        .index = smith.value(u32),
        .length = @as(u32, 1) << @intCast(smith.value(u8) % 12),
        .proof_layers = smith.value(u32) % 53,
    };
    if (smith.value(bool)) request = .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = if (smith.value(bool)) 0 else 2,
        .length = 2,
        .proof_layers = 1,
    };
    if (smith.value(bool)) request.root[0] ^= 1;
    var output: [wire.frame_bytes_max]u8 = undefined;
    const encoded = if (smith.value(bool))
        respond_with_reader(torrent, request, &output, LeafReaderFixture{
            .fixture = &fixture,
            .bad_count = smith.value(bool),
            .bad_padding = smith.value(bool),
            .bad_hash = smith.value(bool),
        }) catch return
    else
        respond_with_reader(torrent, request, &output, &fixture) catch return;
    const response = try wire.decode(encoded);
    if (response == .hashes) {
        wire.verify(response.hashes, .{
            .length_bytes = data.len,
            .pieces_root = request.root,
        }) catch |err| {
            if (err != error.IncompleteHashProof) return err;
        };
    }
    try std.testing.expect(fixture.calls <= 2);
}

const LeafReaderFixture = struct {
    fixture: *ReaderFixture,
    bad_count: bool = false,
    bad_padding: bool = false,
    bad_hash: bool = false,

    pub fn read_piece_hashes(
        self: LeafReaderFixture,
        file_index: usize,
        index: u32,
        leaves: []merkle.Hash,
    ) !usize {
        const bytes = try self.fixture.read_piece(file_index, index);
        const count = bytes.len / merkle.block_bytes +
            @intFromBool(bytes.len % merkle.block_bytes != 0);
        if (count > leaves.len) return error.BufferTooSmall;
        for (0..count) |block| {
            const first = block * merkle.block_bytes;
            const data = bytes[first..@min(first + merkle.block_bytes, bytes.len)];
            std.crypto.hash.sha2.Sha256.hash(data, &leaves[block], .{});
        }
        if (self.bad_padding and count < leaves.len) leaves[count][0] = 1;
        if (self.bad_hash) leaves[0][0] ^= 1;
        return count + @intFromBool(self.bad_count);
    }
};

test "hash service: streamed leaf provider authenticates count padding and root" {
    var data: [32769]u8 = @splat(7);
    var fixture = ReaderFixture{ .data = &data, .piece_length = 32768 };
    const torrent = try fixture.torrent();
    var request: wire.Request = .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 1,
    };
    var output: [wire.frame_bytes_max]u8 = undefined;
    var reader = LeafReaderFixture{ .fixture = &fixture };
    const encoded = try respond_with_reader(torrent, request, &output, &reader);
    try wire.verify((try wire.decode(encoded)).hashes, .{
        .length_bytes = data.len,
        .pieces_root = request.root,
    });
    reader.bad_count = true;
    try std.testing.expectError(
        error.FileLengthMismatch,
        respond_with_reader(torrent, request, &output, reader),
    );
    reader.bad_count = false;
    reader.bad_hash = true;
    try std.testing.expectError(
        error.HashMismatch,
        respond_with_reader(torrent, request, &output, reader),
    );
    reader.bad_hash = false;
    reader.bad_padding = true;
    request.index = 2;
    try std.testing.expectError(
        error.InvalidMerklePadding,
        respond_with_reader(torrent, request, &output, reader),
    );
    reader.bad_padding = false;
    fixture.missing = true;
    try std.testing.expect((try wire.decode(
        try respond_with_reader(torrent, request, &output, reader),
    )) == .reject);
    fixture.missing = false;
    fixture.failure = error.Canceled;
    try std.testing.expectError(
        error.Canceled,
        respond_with_reader(torrent, request, &output, reader),
    );
}

const SelectedLeafReader = struct {
    fixture: *ReaderFixture,
    selected: ?usize,

    pub fn file_available(self: SelectedLeafReader, index: usize) !bool {
        return self.selected == index;
    }

    pub fn read_piece_hashes(
        self: SelectedLeafReader,
        file_index: usize,
        index: u32,
        leaves: []merkle.Hash,
    ) !usize {
        try std.testing.expectEqual(self.selected.?, file_index);
        return (LeafReaderFixture{ .fixture = self.fixture }).read_piece_hashes(0, index, leaves);
    }
};

test "hash service: duplicate roots choose a selected provider and retain geometry checks" {
    var data: [32769]u8 = @splat(7);
    var fixture = ReaderFixture{ .data = &data, .piece_length = 32768 };
    var torrent = try fixture.torrent();
    fixture.entries[1] = fixture.entries[0];
    fixture.entries[1].piece_start = fixture.entries[0].piece_count;
    torrent.files = &fixture.entries;
    const request: wire.Request = .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 1,
    };
    var output: [wire.frame_bytes_max]u8 = undefined;
    var reader = SelectedLeafReader{ .fixture = &fixture, .selected = 1 };
    const response = try respond_with_reader(torrent, request, &output, reader);
    try wire.verify((try wire.decode(response)).hashes, .{
        .length_bytes = data.len,
        .pieces_root = request.root,
    });
    reader.selected = null;
    try std.testing.expect((try wire.decode(
        try respond_with_reader(torrent, request, &output, reader),
    )) == .reject);
    fixture.entries[1].length_bytes += 1;
    try std.testing.expectError(
        error.InvalidMetadata,
        respond_with_reader(torrent, request, &output, reader),
    );
}

const NativeFixture = struct {
    source: [96]u8 = undefined,
    file_entry: [1]metainfo.File = undefined,
    reference: []merkle.Hash,
    width: usize,
    piece_length: u32,
    io: std.Io,
    file: std.Io.File,
    calls: u32 = 0,
    unavailable: bool = false,
    wrong_count: bool = false,
    selected_file: ?usize = null,
    scratch: [16384]u8 = undefined,

    fn init(io: std.Io, file: std.Io.File, piece_length: u32) !NativeFixture {
        const width = @as(usize, piece_length / merkle.block_bytes) * 2;
        const nodes = try std.testing.allocator.alloc(merkle.Hash, width * 2);
        errdefer std.testing.allocator.free(nodes);
        var fixture: NativeFixture = .{
            .io = io,
            .file = file,
            .piece_length = piece_length,
            .reference = nodes,
            .width = width,
        };
        try fixture.fill();
        return fixture;
    }

    fn fill(self: *NativeFixture) !void {
        const blocks = self.piece_length / merkle.block_bytes + 1;
        @memset(self.reference, @as(merkle.Hash, @splat(0)));
        for (0..blocks) |index| {
            const length: usize = if (index == blocks - 1) 17 else 16384;
            for (self.scratch[0..length], 0..) |*byte, position|
                byte.* = @intCast((index * 17 + position) % 251);
            try self.file.writePositionalAll(self.io, self.scratch[0..length], index * 16384);
            std.crypto.hash.sha2.Sha256.hash(
                self.scratch[0..length],
                &self.reference[self.width + index],
                .{},
            );
        }
        var index = self.width - 1;
        while (index != 0) : (index -= 1) {
            var children: [64]u8 = undefined;
            children[0..32].* = self.reference[index * 2];
            children[32..64].* = self.reference[index * 2 + 1];
            std.crypto.hash.sha2.Sha256.hash(&children, &self.reference[index], .{});
        }
        self.source[0..32].* = self.reference[1];
        self.source[32..64].* = self.reference[2];
        self.source[64..96].* = self.reference[3];
        self.file_entry[0] = .{
            .length_bytes = self.piece_length + 17,
            .piece_start = 0,
            .piece_count = 2,
            .path_components_start = 0,
            .path_components_count = 0,
            .pieces_root = .{ .start = 0, .end = 32 },
            .piece_layer = .{ .start = 32, .end = 96 },
        };
    }

    fn torrent(self: *NativeFixture) metainfo.Torrent {
        return .{
            .source = &self.source,
            .files = &self.file_entry,
            .path_components = &.{},
            .info = .{},
            .name = .{},
            .announce = .{},
            .info_hash = @splat(0),
            .piece_length_bytes = self.piece_length,
            .length_bytes = self.piece_length + 17,
            .private_torrent = false,
            .aligned_length_bytes = @as(u64, self.piece_length) * 2,
            .piece_count = 2,
        };
    }

    pub fn file_available(self: *NativeFixture, index: usize) !bool {
        return if (self.selected_file) |selected| selected == index else true;
    }

    pub fn read_piece_hashes(
        self: *NativeFixture,
        file_index: usize,
        piece_index: u32,
        leaves: []merkle.Hash,
    ) !usize {
        try std.testing.expectEqual(self.selected_file orelse 0, file_index);
        self.calls += 1;
        if (self.unavailable) return error.HashUnavailable;
        const verified = @import("../storage/v2_verified.zig");
        const count = try verified.read_hashes_native(
            self.io,
            .{ .single = self.file },
            self.torrent(),
            piece_index,
            leaves,
            &self.scratch,
            native_deadline(self.io),
        );
        return if (self.wrong_count) count + 1 else count;
    }
};

fn native_deadline(io: std.Io) i64 {
    return std.Io.Clock.awake.now(io).toMilliseconds() + 60000;
}

fn check_native_response(
    fixture: *NativeFixture,
    request: wire.Request,
    workspace: *NativeWorkspace,
) !void {
    var output: [wire.frame_bytes_max]u8 = undefined;
    fixture.calls = 0;
    const encoded = try respond_native_with_reader(
        fixture.torrent(),
        request,
        &output,
        fixture,
        workspace,
    );
    const response = (try wire.decode(encoded)).hashes;
    try wire.verify(response, .{
        .length_bytes = fixture.file_entry[0].length_bytes,
        .pieces_root = fixture.source[0..32].*,
    });
    const base: u6 = @intCast(request.base_layer);
    for (0..request.length) |index| {
        const expected = fixture.reference[(fixture.width >> base) + request.index + index];
        try std.testing.expectEqualSlices(u8, &expected, response.hashes[index * 32 ..][0..32]);
    }
    const height = try merkle.piece_height(fixture.piece_length);
    if (base >= height) try std.testing.expectEqual(@as(u32, 0), fixture.calls);
}

fn native_pages(fixture: *NativeFixture, workspace: *NativeWorkspace) !void {
    const height = try merkle.piece_height(fixture.piece_length);
    const width: u32 = @intCast(fixture.piece_length / merkle.block_bytes);
    const page = @min(width, wire.hashes_max);
    var request: wire.Request = .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = 0,
        .length = page,
        .proof_layers = height,
    };
    var index: u32 = 0;
    while (index < width) : (index += page) {
        request.index = index;
        try check_native_response(fixture, request, workspace);
        try std.testing.expectEqual(@as(u32, 1), fixture.calls);
    }
    request.index = width;
    try check_native_response(fixture, request, workspace);
    request.base_layer = height;
    request.index = 0;
    request.length = 2;
    request.proof_layers = 0;
    try check_native_response(fixture, request, workspace);
    request.base_layer = height - 1;
    request.proof_layers = 1;
    try check_native_response(fixture, request, workspace);
}

test "native hash service: four and sixty four MiB files yield independent paginated proofs" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "large", .{ .read = true });
    defer file.close(io);
    const workspace = try std.testing.allocator.create(NativeWorkspace);
    defer std.testing.allocator.destroy(workspace);
    try std.testing.expectEqual(@as(usize, 262144), @sizeOf(NativeWorkspace));
    for ([_]u32{ 4 * 1024 * 1024, 64 * 1024 * 1024 }) |length| {
        var fixture = try NativeFixture.init(io, file, length);
        defer std.testing.allocator.free(fixture.reference);
        try native_pages(&fixture, workspace);
    }
}

test "native hash service: missing corrupt readers saturation and legacy admission stay explicit" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "large", .{ .read = true });
    defer file.close(io);
    const workspace = try std.testing.allocator.create(NativeWorkspace);
    defer std.testing.allocator.destroy(workspace);
    var fixture = try NativeFixture.init(io, file, 4 * 1024 * 1024);
    defer std.testing.allocator.free(fixture.reference);
    const request: wire.Request = .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = 0,
        .length = 256,
        .proof_layers = 8,
    };
    var output: [wire.frame_bytes_max]u8 = undefined;
    fixture.unavailable = true;
    const rejected = try respond_native_with_reader(
        fixture.torrent(),
        request,
        &output,
        &fixture,
        workspace,
    );
    try std.testing.expect((try wire.decode(rejected)) == .reject);
    fixture.unavailable = false;
    try std.testing.expectError(error.InvalidMetadata, respond_with_reader(
        fixture.torrent(),
        request,
        &output,
        &fixture,
    ));
    try std.testing.expectError(error.BufferTooSmall, respond_native_with_reader(
        fixture.torrent(),
        request,
        output[0..53],
        &fixture,
        workspace,
    ));
    fixture.wrong_count = true;
    try std.testing.expectError(error.FileLengthMismatch, respond_native_with_reader(
        fixture.torrent(),
        request,
        &output,
        &fixture,
        workspace,
    ));
    fixture.wrong_count = false;
    try file.writePositionalAll(io, "x", 0);
    try std.testing.expectError(error.HashMismatch, respond_native_with_reader(
        fixture.torrent(),
        request,
        &output,
        &fixture,
        workspace,
    ));
    try std.testing.expect(output[4] != 22);
    const aliased = std.mem.sliceAsBytes(&workspace.nodes)[0..wire.frame_bytes_max];
    try std.testing.expectError(error.OverlappingBuffers, respond_native_with_reader(
        fixture.torrent(),
        request,
        aliased,
        &fixture,
        workspace,
    ));
}

test "native hash service: duplicate roots preserve selection and reject geometry conflicts" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "duplicate", .{ .read = true });
    defer file.close(io);
    const workspace = try std.testing.allocator.create(NativeWorkspace);
    defer std.testing.allocator.destroy(workspace);
    var fixture = try NativeFixture.init(io, file, 4 * 1024 * 1024);
    defer std.testing.allocator.free(fixture.reference);
    fixture.selected_file = 1;
    var entries: [2]metainfo.File = @splat(fixture.file_entry[0]);
    entries[1].piece_start = 2;
    var torrent = fixture.torrent();
    torrent.files = &entries;
    torrent.length_bytes *= 2;
    torrent.aligned_length_bytes *= 2;
    torrent.piece_count *= 2;
    const request: wire.Request = .{
        .root = fixture.source[0..32].*,
        .base_layer = 0,
        .index = 0,
        .length = 256,
        .proof_layers = 8,
    };
    var output: [wire.frame_bytes_max]u8 = undefined;
    const encoded = try respond_native_with_reader(torrent, request, &output, &fixture, workspace);
    try wire.verify((try wire.decode(encoded)).hashes, .{
        .length_bytes = fixture.file_entry[0].length_bytes,
        .pieces_root = request.root,
    });
    entries[1].length_bytes -= 1;
    try std.testing.expectError(error.InvalidMetadata, respond_native_with_reader(
        torrent,
        request,
        &output,
        &fixture,
        workspace,
    ));
}

const NativeStackCheck = struct {
    fixture: *NativeFixture,
    workspace: *NativeWorkspace,
    failure: ?anyerror = null,

    fn run(self: *NativeStackCheck) void {
        const request: wire.Request = .{
            .root = self.fixture.source[0..32].*,
            .base_layer = 0,
            .index = 0,
            .length = 256,
            .proof_layers = 8,
        };
        check_native_response(self.fixture, request, self.workspace) catch |err| {
            self.failure = err;
        };
    }
};

test "native hash service: caller owned large tree fits an actual 256 KiB worker stack" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "stack", .{ .read = true });
    defer file.close(io);
    const workspace = try std.testing.allocator.create(NativeWorkspace);
    defer std.testing.allocator.destroy(workspace);
    var fixture = try NativeFixture.init(io, file, 4 * 1024 * 1024);
    defer std.testing.allocator.free(fixture.reference);
    var task: NativeStackCheck = .{ .fixture = &fixture, .workspace = workspace };
    const config: std.Thread.SpawnConfig = .{ .stack_size = 256 * 1024 };
    const worker = try std.Thread.spawn(config, NativeStackCheck.run, .{&task});
    worker.join();
    if (task.failure) |err| return err;
}
