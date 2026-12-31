const std = @import("std");
const piece_view = @import("piece_view.zig");
const Sha256 = @import("../crypto/sha256.zig").Sha256;

pub const Hash = [32]u8;
pub const block_bytes: u64 = 16384;
pub const depth_max = 64;
pub const leaves_max: u64 = @as(u64, 1) << 50;

const Tree = struct {
    hashes: [depth_max]Hash = undefined,
    leaves: u64 = 0,

    fn append(self: *Tree, hash: Hash, height: u6) !void {
        const count = @as(u64, 1) << height;
        if (count > leaves_max or self.leaves > leaves_max - count) {
            return error.MerkleFileTooLarge;
        }
        if (self.leaves & (count - 1) != 0) return error.InvalidMerkleState;
        var merged = hash;
        var level: usize = height;
        var occupied = self.leaves >> height;
        while (occupied & 1 != 0) {
            merged = parent(self.hashes[level], merged);
            level += 1;
            occupied >>= 1;
        }
        if (level >= depth_max) return error.MerkleDepthExceeded;
        self.hashes[level] = merged;
        self.leaves += count;
    }

    fn finish(self: *Tree, base_height: u6) !Hash {
        if (self.leaves == 0) return error.MerkleEmptyFile;
        if (self.leaves > leaves_max) return error.MerkleFileTooLarge;
        const height: u6 = if (self.leaves == 1) 0 else @intCast(64 - @clz(self.leaves - 1));
        return self.finish_height(.{ .height = height, .base_height = base_height });
    }

    const Height = struct { height: u6, base_height: u6 };

    fn finish_height(self: *Tree, options: Height) !Hash {
        const target = @as(u64, 1) << options.height;
        if (self.leaves == 0) return error.MerkleEmptyFile;
        if (self.leaves > target) return error.InvalidMerkleState;
        if (@as(u8, options.base_height) + options.height >= depth_max) {
            return error.MerkleDepthExceeded;
        }
        while (self.leaves < target) {
            const missing_height: u6 = @intCast(@ctz(self.leaves));
            const zero_height: u6 = @intCast(@as(u8, options.base_height) + missing_height);
            try self.append(zero_hash(zero_height), missing_height);
        }
        return self.hashes[options.height];
    }
};

pub const Builder = struct {
    tree: Tree = .{},
    hasher: Sha256 = .init(.{}),
    expected_bytes: u64,
    received_bytes: u64 = 0,
    block_received_bytes: u32 = 0,
    finished: bool = false,

    pub fn init(file_length_bytes: u64) !Builder {
        if (file_length_bytes == 0) return error.MerkleEmptyFile;
        return .{ .expected_bytes = file_length_bytes };
    }

    pub fn update(self: *Builder, bytes: []const u8) !void {
        if (self.finished) return error.MerkleBuilderFinished;
        if (self.received_bytes > self.expected_bytes or
            bytes.len > self.expected_bytes - self.received_bytes) return error.InvalidLength;
        var offset: usize = 0;
        while (offset < bytes.len) {
            const length = @min(bytes.len - offset, block_bytes - self.block_received_bytes);
            self.hasher.update(bytes[offset..][0..length]);
            self.block_received_bytes += @intCast(length);
            offset += length;
            if (self.block_received_bytes == block_bytes) try self.flush_block();
        }
        self.received_bytes += bytes.len;
    }

    pub fn finish(self: *Builder) !Hash {
        if (self.finished) return error.MerkleBuilderFinished;
        if (self.received_bytes != self.expected_bytes) return error.InvalidLength;
        if (self.block_received_bytes != 0) try self.flush_block();
        const result = try self.tree.finish(0);
        self.finished = true;
        return result;
    }

    pub fn finish_at_height(self: *Builder, height: u6) !Hash {
        if (self.finished) return error.MerkleBuilderFinished;
        if (self.received_bytes != self.expected_bytes) return error.InvalidLength;
        const leaves = self.expected_bytes / block_bytes +
            @intFromBool(self.expected_bytes % block_bytes != 0);
        if (leaves > (@as(u64, 1) << height)) return error.InvalidLength;
        if (self.block_received_bytes != 0) try self.flush_block();
        var result = try self.tree.finish(0);
        const minimum_height: u6 = if (leaves == 1) 0 else @intCast(64 - @clz(leaves - 1));
        for (minimum_height..height) |level| {
            result = parent(result, zero_hash(@intCast(level)));
        }
        self.finished = true;
        return result;
    }

    fn flush_block(self: *Builder) !void {
        var hash: Hash = undefined;
        self.hasher.final(&hash);
        try self.tree.append(hash, 0);
        self.hasher = .init(.{});
        self.block_received_bytes = 0;
    }
};

pub fn root(bytes: []const u8) !Hash {
    var builder = try Builder.init(bytes.len);
    try builder.update(bytes);
    return builder.finish();
}

pub const Piece = struct {
    bytes: []const u8,
    file_length_bytes: u64,
    piece_length_bytes: u64,
    piece_index: u64,
};

pub const PieceView = struct {
    view: piece_view.View,
    file_length_bytes: u64,
    piece_length_bytes: u64,
    piece_index: u64,
};

pub fn piece_root(options: Piece) !Hash {
    return piece_root_view(.{
        .view = .contiguous(options.bytes),
        .file_length_bytes = options.file_length_bytes,
        .piece_length_bytes = options.piece_length_bytes,
        .piece_index = options.piece_index,
    });
}

pub fn piece_root_view(options: PieceView) !Hash {
    if (options.file_length_bytes == 0) return error.MerkleEmptyFile;
    const height = try piece_height(options.piece_length_bytes);
    const count = options.file_length_bytes / options.piece_length_bytes +
        @intFromBool(options.file_length_bytes % options.piece_length_bytes != 0);
    if (options.piece_index >= count) return error.InvalidPieceIndex;
    const offset = options.piece_index * options.piece_length_bytes;
    const length = @min(options.piece_length_bytes, options.file_length_bytes - offset);
    if (options.view.length_bytes != length) return error.InvalidLength;
    var builder = try Builder.init(length);
    var runs = options.view.runs();
    while (runs.next()) |run| try builder.update(run.bytes);
    if (options.file_length_bytes <= options.piece_length_bytes) return builder.finish();
    if (builder.block_received_bytes != 0) try builder.flush_block();
    return builder.tree.finish_height(.{ .height = height, .base_height = 0 });
}

pub const PieceLeaves = struct {
    leaves: []const Hash,
    file_length_bytes: u64,
    piece_length_bytes: u64,
    piece_index: u64,
};

pub fn piece_root_from_leaves(options: PieceLeaves) !Hash {
    if (options.file_length_bytes == 0) return error.MerkleEmptyFile;
    const height = try piece_height(options.piece_length_bytes);
    const offset = std.math.mul(u64, options.piece_index, options.piece_length_bytes) catch
        return error.InvalidPieceIndex;
    if (offset >= options.file_length_bytes) return error.InvalidPieceIndex;
    const length = @min(options.piece_length_bytes, options.file_length_bytes - offset);
    if (options.leaves.len != (length + block_bytes - 1) / block_bytes) return error.InvalidLength;
    var tree: Tree = .{};
    for (options.leaves) |leaf| try tree.append(leaf, 0);
    if (options.file_length_bytes <= options.piece_length_bytes) return tree.finish(0);
    return tree.finish_height(.{ .height = height, .base_height = 0 });
}

pub const Layer = struct {
    file_length_bytes: u64,
    piece_length_bytes: u64,
    hashes: []const u8,
    expected_root: Hash,
};

pub fn validate_layer(options: Layer) !void {
    if (options.file_length_bytes == 0) return error.MerkleEmptyFile;
    const piece_depth = try piece_height(options.piece_length_bytes);
    if (options.file_length_bytes <= options.piece_length_bytes) {
        return error.MerkleLayerNotRequired;
    }
    const count = options.file_length_bytes / options.piece_length_bytes +
        @intFromBool(options.file_length_bytes % options.piece_length_bytes != 0);
    if (options.hashes.len % 32 != 0 or options.hashes.len / 32 != count) {
        return error.InvalidMerkleLayer;
    }
    const actual = try layer_root_at_height(options.hashes, piece_depth);
    if (!std.mem.eql(u8, &actual, &options.expected_root)) return error.MerkleRootMismatch;
}

pub const LayerRoot = struct {
    piece_length_bytes: u64,
    hashes: []const u8,
};

pub fn layer_root(options: LayerRoot) !Hash {
    const piece_depth = try piece_height(options.piece_length_bytes);
    return layer_root_at_height(options.hashes, piece_depth);
}

fn layer_root_at_height(hashes: []const u8, piece_depth: u6) !Hash {
    if (hashes.len == 0 or hashes.len % 32 != 0) return error.InvalidMerkleLayer;
    var tree: Tree = .{};
    var offset: usize = 0;
    while (offset < hashes.len) : (offset += 32) {
        try tree.append(hashes[offset..][0..32].*, 0);
    }
    return tree.finish(piece_depth);
}

pub fn piece_height(piece_length_bytes: u64) !u6 {
    if (piece_length_bytes < block_bytes or !std.math.isPowerOfTwo(piece_length_bytes)) {
        return error.InvalidPieceLength;
    }
    return @intCast(@ctz(piece_length_bytes) - 14);
}

pub fn parent(left: Hash, right: Hash) Hash {
    var hasher: Sha256 = .init(.{});
    hasher.update(&left);
    hasher.update(&right);
    var result: Hash = undefined;
    hasher.final(&result);
    return result;
}

pub fn zero_hash(height: u6) Hash {
    var result: Hash = @splat(0);
    for (0..height) |_| result = parent(result, result);
    return result;
}

const Vector = struct { length: usize, hash: []const u8 };
const vectors = [_]Vector{
    .{
        .length = 1,
        .hash = "6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d",
    },
    .{
        .length = 16383,
        .hash = "e08c7d58e58b9318263144a618d6f2b6f6825974decd9e6f9371567354b6f566",
    },
    .{
        .length = 16384,
        .hash = "4348e3b98e8a327b34ced39c1da9e67cdb4cd5e48e4d7960607a3ae403d35f0c",
    },
    .{
        .length = 16385,
        .hash = "9d7887c65d577a0237fb3c0998b87b3a62762d03796889a2caea01db914ccbb8",
    },
    .{
        .length = 32768,
        .hash = "d9e13d0b676ad681164ef0b7b5910d1328ea83a047cad57e619d76bbe3a08525",
    },
    .{
        .length = 32769,
        .hash = "934c793a4cecccfd47faaf6b69c17703875e6c58ffe623bcd31ff3b2170770d1",
    },
    .{
        .length = 49152,
        .hash = "c23d35ec942288a7d9b58d1d0446a76104660b7c72e5cf39f38bddb028ff8ca0",
    },
    .{
        .length = 65537,
        .hash = "27e4ccf8e3d554bfce504235da1292c2c8beb24ba5b3e1cd62f41bd692517fbe",
    },
    .{
        .length = 81920,
        .hash = "ecc31c9c67d9c7b8c7f2540df72208ac59a0dc2f7b2477b26638db313a245ca4",
    },
};

fn patterned(bytes: []u8) void {
    for (bytes, 0..) |*byte, index| byte.* = @intCast(index % 251);
}

fn hash_hex(text: []const u8) !Hash {
    var result: Hash = undefined;
    _ = try std.fmt.hexToBytes(&result, text);
    return result;
}

test "Merkle v2: independent SHA256 roots cover short exact and unbalanced files" {
    var bytes: [81920]u8 = undefined;
    patterned(&bytes);
    for (vectors) |vector| {
        const expected = try hash_hex(vector.hash);
        try std.testing.expectEqualSlices(u8, &expected, &try root(bytes[0..vector.length]));
    }
}

test "Merkle v2: streaming chunk boundaries preserve roots and terminal state" {
    var bytes: [81920]u8 = undefined;
    patterned(&bytes);
    for (vectors) |vector| {
        for ([_]usize{ 1, 17, 16383, 16384, 16385, 65536 }) |chunk_length| {
            var builder = try Builder.init(vector.length);
            var offset: usize = 0;
            while (offset < vector.length) {
                const length = @min(chunk_length, vector.length - offset);
                try builder.update(bytes[offset..][0..length]);
                offset += length;
            }
            const expected = try hash_hex(vector.hash);
            try std.testing.expectEqualSlices(u8, &expected, &try builder.finish());
            try std.testing.expectError(error.MerkleBuilderFinished, builder.finish());
            try std.testing.expectError(error.MerkleBuilderFinished, builder.update(""));
        }
    }
}

test "Merkle v2: zero leaves are hashes not hashes of zero-filled payload blocks" {
    const empty_hash: Hash = @splat(0);
    try std.testing.expectEqualSlices(u8, &empty_hash, &zero_hash(0));
    var zeros: [16384]u8 = @splat(0);
    var digest: Hash = undefined;
    Sha256.hash(&zeros, &digest, .{});
    try std.testing.expect(!std.mem.eql(u8, &digest, &empty_hash));
    try std.testing.expectEqualSlices(u8, &parent(empty_hash, empty_hash), &zero_hash(1));
}

test "Merkle v2: layer validation pads missing pieces from the correct subtree height" {
    const encoded = "d9e13d0b676ad681164ef0b7b5910d1328ea83a047cad57e619d76bbe3a08525" ++
        "e28097eaaa55956702cf8195d1a551dbabb63e3d679b294cf33d506a6b5ef479" ++
        "8f954551952d5d157cc3a8502295e436fdb881a09a5498dfe0edf5aa61702abf";
    var hashes: [96]u8 = undefined;
    _ = try std.fmt.hexToBytes(&hashes, encoded);
    var options: Layer = .{
        .file_length_bytes = 81920,
        .piece_length_bytes = 32768,
        .hashes = &hashes,
        .expected_root = try hash_hex(vectors[8].hash),
    };
    try validate_layer(options);
    for (0..hashes.len) |length| {
        options.hashes = hashes[0..length];
        try std.testing.expectError(error.InvalidMerkleLayer, validate_layer(options));
    }
    options.hashes = &hashes;
    hashes[95] ^= 1;
    try std.testing.expectError(error.MerkleRootMismatch, validate_layer(options));
}

test "Merkle v2: hostile sizes and incomplete builders fail without wrapping" {
    try std.testing.expectError(error.MerkleEmptyFile, Builder.init(0));
    try std.testing.expectError(error.MerkleEmptyFile, root(""));
    var builder = try Builder.init(1);
    try std.testing.expectError(error.InvalidLength, builder.update("xx"));
    try std.testing.expectEqual(@as(u64, 0), builder.received_bytes);
    try std.testing.expectError(error.InvalidLength, builder.finish());
    try builder.update("x");
    _ = try builder.finish();
    var largest = try Builder.init(std.math.maxInt(u64));
    try std.testing.expectError(error.InvalidLength, largest.finish());
    for ([_]u64{ 0, 1, 8192, 16383, 16385, std.math.maxInt(u64) }) |length| {
        try std.testing.expectError(error.InvalidPieceLength, piece_height(length));
    }
    try std.testing.expectEqual(@as(u6, 49), try piece_height(@as(u64, 1) << 63));
    var tree: Tree = .{};
    try tree.append(zero_hash(50), 50);
    try std.testing.expectError(error.MerkleFileTooLarge, tree.append(@splat(0), 0));
    try std.testing.expectEqualSlices(u8, &zero_hash(50), &try tree.finish(0));
}

test "Merkle v2: layers are absent for small files and empty files have no root" {
    var options: Layer = .{
        .file_length_bytes = 0,
        .piece_length_bytes = 16384,
        .hashes = &.{},
        .expected_root = @splat(0),
    };
    try std.testing.expectError(error.MerkleEmptyFile, validate_layer(options));
    options.file_length_bytes = 16384;
    try std.testing.expectError(error.MerkleLayerNotRequired, validate_layer(options));
    options.file_length_bytes = std.math.maxInt(u64);
    try std.testing.expectError(error.InvalidMerkleLayer, validate_layer(options));
    options.piece_length_bytes = @as(u64, 1) << 63;
    var hashes: [64]u8 = @splat(0);
    options.hashes = &hashes;
    try std.testing.expectError(error.MerkleRootMismatch, validate_layer(options));
}

test "Merkle v2: bounded hostile inputs preserve streaming and layer integrity" {
    try std.testing.fuzz({}, fuzz_merkle, .{});
}

fn fuzz_merkle(_: void, smith: *std.testing.Smith) !void {
    var bytes: [65537]u8 = undefined;
    const length = smith.index(bytes.len) + 1;
    for (bytes[0..length]) |*byte| byte.* = smith.value(u8);
    const expected = try root(bytes[0..length]);
    var builder = try Builder.init(length);
    const split = smith.index(length + 1);
    try builder.update(bytes[0..split]);
    try builder.update(bytes[split..length]);
    try std.testing.expectEqualSlices(u8, &expected, &try builder.finish());
    const piece_length: usize = if (smith.value(bool)) 16384 else 32768;
    const count = (length + piece_length - 1) / piece_length;
    if (count < 2) return;
    var hashes: [5 * 32]u8 = undefined;
    for (0..count) |index| {
        const offset = index * piece_length;
        const hash = try piece_root(.{
            .bytes = bytes[offset..@min(offset + piece_length, length)],
            .file_length_bytes = length,
            .piece_length_bytes = piece_length,
            .piece_index = index,
        });
        @memcpy(hashes[index * 32 ..][0..32], &hash);
    }
    var options: Layer = .{
        .file_length_bytes = length,
        .piece_length_bytes = piece_length,
        .hashes = hashes[0 .. count * 32],
        .expected_root = expected,
    };
    try validate_layer(options);
    hashes[smith.index(count * 32)] ^= 1;
    try std.testing.expectError(error.MerkleRootMismatch, validate_layer(options));
    options.hashes = hashes[0 .. count * 32 - 1];
    try std.testing.expectError(error.InvalidMerkleLayer, validate_layer(options));
}

test "Merkle v2: deterministic hostile corpus checks one thousand bounded inputs" {
    var prng = std.Random.Xoshiro256.init(0x0052_1638_4327_6800);
    var input: [65560]u8 = undefined;
    for (0..1000) |_| {
        prng.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_merkle({}, &smith);
    }
}

test "Merkle v2: piece roots distinguish final-piece padding from tiny-file padding" {
    var bytes: [81920]u8 = undefined;
    patterned(&bytes);
    const expected = [_][]const u8{
        "d9e13d0b676ad681164ef0b7b5910d1328ea83a047cad57e619d76bbe3a08525",
        "e28097eaaa55956702cf8195d1a551dbabb63e3d679b294cf33d506a6b5ef479",
        "8f954551952d5d157cc3a8502295e436fdb881a09a5498dfe0edf5aa61702abf",
    };
    for (expected, 0..) |encoded, index| {
        const offset = index * 32768;
        const actual = try piece_root(.{
            .bytes = bytes[offset..@min(offset + 32768, bytes.len)],
            .file_length_bytes = bytes.len,
            .piece_length_bytes = 32768,
            .piece_index = index,
        });
        try std.testing.expectEqualSlices(u8, &try hash_hex(encoded), &actual);
    }
    const tiny = try piece_root(.{
        .bytes = bytes[0..16384],
        .file_length_bytes = 16384,
        .piece_length_bytes = 32768,
        .piece_index = 0,
    });
    try std.testing.expectEqualSlices(u8, &try root(bytes[0..16384]), &tiny);
    try std.testing.expectError(error.InvalidPieceIndex, piece_root(.{
        .bytes = &.{},
        .file_length_bytes = 16384,
        .piece_length_bytes = 16384,
        .piece_index = std.math.maxInt(u64),
    }));
    try std.testing.expectError(error.InvalidLength, piece_root(.{
        .bytes = &.{},
        .file_length_bytes = std.math.maxInt(u64),
        .piece_length_bytes = 16384,
        .piece_index = std.math.maxInt(u64) / 16384,
    }));
}

test "Merkle v2: every reference root survives reconstruction across piece depths" {
    var bytes: [81920]u8 = undefined;
    patterned(&bytes);
    for (vectors) |vector| {
        for ([_]usize{ 16384, 32768, 65536, 131072 }) |piece_length| {
            const count = (vector.length + piece_length - 1) / piece_length;
            var hashes: [5 * 32]u8 = undefined;
            for (0..count) |index| {
                const offset = index * piece_length;
                const hash = try piece_root(.{
                    .bytes = bytes[offset..@min(offset + piece_length, vector.length)],
                    .file_length_bytes = vector.length,
                    .piece_length_bytes = piece_length,
                    .piece_index = index,
                });
                @memcpy(hashes[index * 32 ..][0..32], &hash);
            }
            const expected = try hash_hex(vector.hash);
            if (count == 1) {
                try std.testing.expectEqualSlices(u8, &expected, hashes[0..32]);
            } else try validate_layer(.{
                .file_length_bytes = vector.length,
                .piece_length_bytes = piece_length,
                .hashes = hashes[0 .. count * 32],
                .expected_root = expected,
            });
        }
    }
}

test "merkle: streaming explicit piece height pads short pieces and rejects excess capacity" {
    var builder = try Builder.init(3);
    try builder.update("abc");
    const actual = try builder.finish_at_height(2);
    var leaf: Hash = undefined;
    Sha256.hash("abc", &leaf, .{});
    const expected = parent(parent(leaf, zero_hash(0)), zero_hash(1));
    try std.testing.expectEqualSlices(u8, &expected, &actual);
    try std.testing.expectError(error.MerkleBuilderFinished, builder.finish_at_height(2));
    builder = try Builder.init(block_bytes + 1);
    const oversized: [block_bytes + 1]u8 = @splat(1);
    try builder.update(&oversized);
    try std.testing.expectError(error.InvalidLength, builder.finish_at_height(0));
    for ([_]u6{ 13, 63 }) |height| {
        builder = try Builder.init(3);
        try builder.update("abc");
        const padded = try builder.finish_at_height(height);
        var reference = leaf;
        for (0..height) |level| reference = parent(reference, zero_hash(@intCast(level)));
        try std.testing.expectEqualSlices(u8, &reference, &padded);
    }
    builder = try Builder.init(1);
    try builder.update("a");
    try std.testing.expectError(error.InvalidLength, builder.update("b"));
}

test "Merkle v2: layer root equals the streamed file root across partial pieces" {
    var data: [5 * 16384 + 7]u8 = undefined;
    for (&data, 0..) |*byte, index| byte.* = @truncate(index * 31);
    const piece_bytes: u64 = 2 * 16384;
    var hashes: [3 * 32]u8 = undefined;
    for (0..3) |index| {
        const start = index * piece_bytes;
        const end = @min(start + piece_bytes, data.len);
        hashes[index * 32 ..][0..32].* = try piece_root(.{
            .bytes = data[start..end],
            .file_length_bytes = data.len,
            .piece_length_bytes = piece_bytes,
            .piece_index = index,
        });
    }
    const expected = try root(&data);
    const actual = try layer_root(.{ .piece_length_bytes = piece_bytes, .hashes = &hashes });
    try std.testing.expectEqualSlices(u8, &expected, &actual);
    try std.testing.expectError(error.InvalidMerkleLayer, layer_root(.{
        .piece_length_bytes = piece_bytes,
        .hashes = hashes[0..31],
    }));
}
