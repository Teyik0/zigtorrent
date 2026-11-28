const std = @import("std");
const merkle = @import("../torrent/merkle.zig");

pub const hashes_max = 512;
pub const proof_layers_max = 50;
pub const header_bytes = 53;
pub const frame_bytes_max = header_bytes + (hashes_max + proof_layers_max) * 32;

pub const Request = struct {
    root: merkle.Hash,
    base_layer: u32,
    index: u32,
    length: u32,
    proof_layers: u32,
};

pub const Hashes = struct { request: Request, hashes: []const u8 };
pub const File = struct { length_bytes: u64, pieces_root: merkle.Hash };
pub const Message = union(enum) { request: Request, hashes: Hashes, reject: Request };

pub fn validate(request: Request) !void {
    try validate_syntax(request);
    if (request.length > hashes_max) return error.InvalidHashRequest;
}

pub fn validate_syntax(request: Request) !void {
    if (request.base_layer > proof_layers_max or request.proof_layers > proof_layers_max or
        request.length < 2 or
        !std.math.isPowerOfTwo(request.length) or
        request.index % request.length != 0) return error.InvalidHashRequest;
    if (@as(u64, request.index) + request.length > @as(u64, 1) << 32)
        return error.InvalidHashRequest;
}

pub fn hash_count(request: Request) !u32 {
    try validate(request);
    const omitted: u32 = @ctz(request.length) - 1;
    return request.length + request.proof_layers - @min(request.proof_layers, omitted);
}

pub fn validate_file(request: Request, file: File) !void {
    try validate(request);
    if (!std.mem.eql(u8, &request.root, &file.pieces_root)) return error.UnknownPiecesRoot;
    const height = try file_height(file.length_bytes);
    if (request.base_layer >= height or request.proof_layers >= height - request.base_layer)
        return error.InvalidHashRequest;
    const width = @as(u64, 1) << @intCast(height - request.base_layer);
    if (@as(u64, request.index) + request.length > width) return error.InvalidHashRequest;
}

pub fn decode(frame: []const u8) !Message {
    if (frame.len < header_bytes) return error.InvalidMessageLength;
    if (frame.len > frame_bytes_max) return error.MessageTooLarge;
    if (read_u32(frame, 0) != frame.len - 4) return error.InvalidMessageLength;
    const request: Request = .{
        .root = frame[5..37].*,
        .base_layer = read_u32(frame, 37),
        .index = read_u32(frame, 41),
        .length = read_u32(frame, 45),
        .proof_layers = read_u32(frame, 49),
    };
    return switch (frame[4]) {
        21, 23 => blk: {
            if (frame.len != header_bytes) return error.InvalidMessageLength;
            try validate_syntax(request);
            break :blk if (frame[4] == 21) .{ .request = request } else .{ .reject = request };
        },
        22 => blk: {
            if (frame.len != header_bytes + 32 * try hash_count(request))
                return error.InvalidHashCount;
            break :blk .{ .hashes = .{ .request = request, .hashes = frame[header_bytes..] } };
        },
        else => error.UnsupportedMessage,
    };
}

pub fn encode(message: Message, output: []u8) ![]const u8 {
    const request = switch (message) {
        .request, .reject => |value| value,
        .hashes => |value| value.request,
    };
    if (message == .reject) try validate_syntax(request) else try validate(request);
    const bytes: []const u8 = if (message == .hashes) message.hashes.hashes else &.{};
    if (message == .hashes and bytes.len != 32 * try hash_count(request))
        return error.InvalidHashCount;
    const required = header_bytes + bytes.len;
    if (output.len < required) return error.BufferTooSmall;
    copy_payload(output[header_bytes..required], bytes);
    write_u32(output, 0, @intCast(required - 4));
    output[4] = switch (message) {
        .request => 21,
        .hashes => 22,
        .reject => 23,
    };
    @memcpy(output[5..37], &request.root);
    write_u32(output, 37, request.base_layer);
    write_u32(output, 41, request.index);
    write_u32(output, 45, request.length);
    write_u32(output, 49, request.proof_layers);
    return output[0..required];
}

fn copy_payload(output: []u8, source: []const u8) void {
    if (source.len == 0) return;
    if (@intFromPtr(output.ptr) == @intFromPtr(source.ptr)) return;
    if (@intFromPtr(output.ptr) < @intFromPtr(source.ptr)) {
        std.mem.copyForwards(u8, output, source);
    } else {
        std.mem.copyBackwards(u8, output, source);
    }
}

pub fn verify(response: Hashes, file: File) !void {
    try validate_file(response.request, file);
    if (response.hashes.len != 32 * try hash_count(response.request))
        return error.InvalidHashCount;
    const request = response.request;
    const subtree_height: u6 = @intCast(@ctz(request.length));
    const height = try file_height(file.length_bytes);
    const proof_count = try hash_count(request) - request.length;
    if (request.base_layer + subtree_height + proof_count != height)
        return error.IncompleteHashProof;
    try validate_padding(response, file);
    var current = try base_root(response.hashes[0 .. request.length * 32]);
    var position = @as(u64, request.index) >> subtree_height;
    for (0..proof_count) |index| {
        const offset = (@as(usize, request.length) + index) * 32;
        const sibling: merkle.Hash = response.hashes[offset..][0..32].*;
        current = if (position & 1 == 0)
            merkle.parent(current, sibling)
        else
            merkle.parent(sibling, current);
        position >>= 1;
    }
    if (!std.mem.eql(u8, &current, &file.pieces_root)) return error.MerkleRootMismatch;
}

fn validate_padding(response: Hashes, file: File) !void {
    const request = response.request;
    const blocks = file.length_bytes / merkle.block_bytes +
        @intFromBool(file.length_bytes % merkle.block_bytes != 0);
    const stride = @as(u64, 1) << @intCast(request.base_layer);
    const hashes_count = blocks / stride + @intFromBool(blocks % stride != 0);
    const zero = merkle.zero_hash(@intCast(request.base_layer));
    for (0..request.length) |index| {
        if (@as(u64, request.index) + index < hashes_count) continue;
        if (!std.mem.eql(u8, &zero, response.hashes[index * 32 ..][0..32]))
            return error.InvalidMerklePadding;
    }
}

fn base_root(hashes: []const u8) !merkle.Hash {
    var stack: [10]merkle.Hash = undefined;
    var count: usize = 0;
    for (0..hashes.len / 32) |index| {
        var current: merkle.Hash = hashes[index * 32 ..][0..32].*;
        var occupied = index;
        while (occupied & 1 != 0) {
            if (count == 0) return error.InvalidHashCount;
            count -= 1;
            current = merkle.parent(stack[count], current);
            occupied >>= 1;
        }
        if (count == stack.len) return error.InvalidHashCount;
        stack[count] = current;
        count += 1;
    }
    if (count != 1) return error.InvalidHashCount;
    return stack[0];
}

fn file_height(length_bytes: u64) !u6 {
    if (length_bytes == 0) return error.MerkleEmptyFile;
    const blocks = length_bytes / merkle.block_bytes +
        @intFromBool(length_bytes % merkle.block_bytes != 0);
    if (blocks > merkle.leaves_max) return error.MerkleFileTooLarge;
    return if (blocks == 1) 0 else @intCast(64 - @clz(blocks - 1));
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .big);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .big);
}

const leaf_hex = [_][]const u8{
    "4fe7b59af6de3b665b67788cc2f99892ab827efae3a467342b3bb4e3bc8e5bfe",
    "111ce3c2a38d83a2e4706bde4abddd509d7f8248116c6832b06745bdc349e09f",
    "746664dba900c81ef311c8456e15b02a5efeee3736a4f3827ce1eb1e0c24d8da",
    "467cc9ea2a7a0e20a11a77ba37179a42ca9de21d8155c14ca5325d56dba1e2c4",
};
const left_hex = "bb3d7ed87517034230008512a51a4bdc428c7cc128ef619425e01d124030c7b6";
const right_hex = "ca93ba2c3a43211ef471fc52d1e6bac03c02b31ece8e8ba560cb487253d5e0e9";
const root_hex = "c8370a13184041b3299b5822a2f92ccac9d87427d736b0e7dfe433d28387e7ab";
const short_hex = "2d711642b726b04401627ca9fbac32f5c8530fb1903cc4db02258717921a4881";
const padded_hex = "ffa195139fce5ed1b35401a2f1814ad9a79cd0f9639b0f4c324a1e2e6ae22afc";

fn test_hash(hex: []const u8) !merkle.Hash {
    var result: merkle.Hash = undefined;
    _ = try std.fmt.hexToBytes(&result, hex);
    return result;
}

fn test_request() !Request {
    return .{
        .root = try test_hash(root_hex),
        .base_layer = 0,
        .index = 0,
        .length = 2,
        .proof_layers = 1,
    };
}

fn test_proof() ![96]u8 {
    var bytes: [96]u8 = undefined;
    bytes[0..32].* = try test_hash(leaf_hex[0]);
    bytes[32..64].* = try test_hash(leaf_hex[1]);
    bytes[64..96].* = try test_hash(right_hex);
    return bytes;
}

test "hash wire: exact request response reject lengths and borrowed hashes" {
    const request = try test_request();
    const proof = try test_proof();
    var buffer: [frame_bytes_max]u8 = undefined;
    const request_bytes = try encode(.{ .request = request }, &buffer);
    try std.testing.expectEqual(header_bytes, request_bytes.len);
    try std.testing.expectEqual(@as(u8, 21), request_bytes[4]);
    try std.testing.expectEqualDeep(request, (try decode(request_bytes)).request);
    const response = try encode(.{ .hashes = .{ .request = request, .hashes = &proof } }, &buffer);
    try std.testing.expectEqual(header_bytes + proof.len, response.len);
    const decoded = (try decode(response)).hashes;
    try std.testing.expectEqualSlices(u8, &proof, decoded.hashes);
    try std.testing.expectEqual(
        @intFromPtr(buffer[header_bytes..].ptr),
        @intFromPtr(decoded.hashes.ptr),
    );
    const rejected = try encode(.{ .reject = request }, &buffer);
    try std.testing.expectEqual(@as(u8, 23), rejected[4]);
    try std.testing.expectEqualDeep(request, (try decode(rejected)).reject);
}

test "hash wire: independent four block proof verifies left right and complete subtrees" {
    var request = try test_request();
    const file: File = .{ .length_bytes = 4 * 16384, .pieces_root = request.root };
    var proof = try test_proof();
    try verify(.{ .request = request, .hashes = &proof }, file);
    request.index = 2;
    proof[0..32].* = try test_hash(leaf_hex[2]);
    proof[32..64].* = try test_hash(leaf_hex[3]);
    proof[64..96].* = try test_hash(left_hex);
    try verify(.{ .request = request, .hashes = &proof }, file);
    request.index = 0;
    request.length = 4;
    var leaves: [128]u8 = undefined;
    for (leaf_hex, 0..) |hex, index| leaves[index * 32 ..][0..32].* = try test_hash(hex);
    try std.testing.expectEqual(@as(u32, 4), try hash_count(request));
    try verify(.{ .request = request, .hashes = &leaves }, file);
    request.proof_layers = 0;
    try verify(.{ .request = request, .hashes = &leaves }, file);
    request.length = 2;
    request.base_layer = 1;
    var parents: [64]u8 = undefined;
    parents[0..32].* = try test_hash(left_hex);
    parents[32..64].* = try test_hash(right_hex);
    try verify(.{ .request = request, .hashes = &parents }, file);
}

test "hash wire: padding short file proof and hostile untrusted roots fail closed" {
    var request = try test_request();
    request.root = try test_hash(padded_hex);
    request.index = 2;
    const file: File = .{ .length_bytes = 2 * 16384 + 1, .pieces_root = request.root };
    var proof: [96]u8 = @splat(0);
    proof[0..32].* = try test_hash(short_hex);
    proof[64..96].* = try test_hash(left_hex);
    try verify(.{ .request = request, .hashes = &proof }, file);
    proof[32] = 1;
    try std.testing.expectError(
        error.InvalidMerklePadding,
        verify(.{ .request = request, .hashes = &proof }, file),
    );
    proof[32] = 0;
    proof[64] ^= 1;
    try std.testing.expectError(
        error.MerkleRootMismatch,
        verify(.{ .request = request, .hashes = &proof }, file),
    );
    request.root[0] ^= 1;
    try std.testing.expectError(
        error.UnknownPiecesRoot,
        verify(.{ .request = request, .hashes = &proof }, file),
    );
}

test "hash wire: omitted proof layers and file boundaries are checked exactly" {
    var request = try test_request();
    const file: File = .{ .length_bytes = 4 * 16384, .pieces_root = request.root };
    const proof = try test_proof();
    request.proof_layers = 0;
    try std.testing.expectError(
        error.IncompleteHashProof,
        verify(.{ .request = request, .hashes = proof[0..64] }, file),
    );
    request.proof_layers = 2;
    try std.testing.expectError(error.InvalidHashRequest, validate_file(request, file));
    request.proof_layers = 1;
    request.index = 4;
    try std.testing.expectError(error.InvalidHashRequest, validate_file(request, file));
    request.index = 0;
    request.base_layer = 2;
    try std.testing.expectError(error.InvalidHashRequest, validate_file(request, file));
    request.base_layer = 0;
    var empty = file;
    empty.length_bytes = 0;
    try std.testing.expectError(error.MerkleEmptyFile, validate_file(request, empty));
    empty.length_bytes = 1;
    try std.testing.expectError(error.InvalidHashRequest, validate_file(request, empty));
}

test "hash wire: malformed frames output exhaustion and integer bounds reject" {
    var request = try test_request();
    const proof = try test_proof();
    var buffer: [frame_bytes_max]u8 = undefined;
    const frame = try encode(.{ .hashes = .{ .request = request, .hashes = &proof } }, &buffer);
    for (0..frame.len) |length| {
        if (decode(frame[0..length])) |_| return error.TruncatedFrameAccepted else |_| {}
    }
    const incomplete: Hashes = .{ .request = request, .hashes = proof[0..64] };
    try std.testing.expectError(error.InvalidHashCount, encode(.{ .hashes = incomplete }, &buffer));
    try std.testing.expectError(
        error.BufferTooSmall,
        encode(.{ .request = request }, buffer[0..52]),
    );
    for ([_]u32{ 0, 1, 3, 513, std.math.maxInt(u32) }) |length| {
        request.length = length;
        try std.testing.expectError(error.InvalidHashRequest, validate(request));
    }
    request.length = 2;
    request.index = std.math.maxInt(u32);
    try std.testing.expectError(error.InvalidHashRequest, validate(request));
    request.index = 1;
    try std.testing.expectError(error.InvalidHashRequest, validate(request));
    request.index = 0;
    request.base_layer = 51;
    try std.testing.expectError(error.InvalidHashRequest, validate(request));
    request.base_layer = 0;
    request.proof_layers = 51;
    try std.testing.expectError(error.InvalidHashRequest, validate(request));
}

test "hash wire: terminal u32 range endpoint is validated in u64 without wrapping" {
    var request = try test_request();
    request.index = std.math.maxInt(u32) - 1;
    request.proof_layers = 31;
    const file: File = .{ .length_bytes = @as(u64, 1) << 46, .pieces_root = request.root };
    try validate_file(request, file);
    var shorter = file;
    shorter.length_bytes = @as(u64, 1) << 45;
    try std.testing.expectError(error.InvalidHashRequest, validate_file(request, shorter));
}

test "hash wire: maximum response capacity and overlapping payloads are safe" {
    var request = try test_request();
    var buffer: [frame_bytes_max]u8 = undefined;
    const proof = try test_proof();
    @memcpy(buffer[0..proof.len], &proof);
    const response: Hashes = .{ .request = request, .hashes = buffer[0..proof.len] };
    const frame = try encode(.{ .hashes = response }, &buffer);
    const decoded = (try decode(frame)).hashes;
    try std.testing.expectEqualSlices(u8, &proof, decoded.hashes);
    const repeated = try encode(.{ .hashes = decoded }, &buffer);
    try std.testing.expectEqualSlices(u8, &proof, (try decode(repeated)).hashes.hashes);
    request.length = hashes_max;
    request.proof_layers = proof_layers_max;
    const payload_length = 32 * try hash_count(request);
    @memset(buffer[header_bytes..][0..payload_length], 77);
    const maximum: Hashes = .{
        .request = request,
        .hashes = buffer[header_bytes..][0..payload_length],
    };
    const encoded = try encode(.{ .hashes = maximum }, &buffer);
    try std.testing.expectEqual(header_bytes + payload_length, encoded.len);
    try std.testing.expectEqual(payload_length, (try decode(encoded)).hashes.hashes.len);
    try std.testing.expectError(
        error.BufferTooSmall,
        encode(.{ .hashes = maximum }, buffer[0 .. encoded.len - 1]),
    );
}

test "hash wire: unsupported large requests receive fixed size rejects without hashing" {
    var request = try test_request();
    request.length = 1024;
    var buffer: [header_bytes]u8 = undefined;
    _ = try encode(.{ .reject = request }, &buffer);
    buffer[4] = 21;
    const received = (try decode(&buffer)).request;
    try std.testing.expectEqual(@as(u32, 1024), received.length);
    const rejected = try encode(.{ .reject = received }, &buffer);
    try std.testing.expectEqual(header_bytes, rejected.len);
    try std.testing.expectEqualDeep(request, (try decode(rejected)).reject);
    try std.testing.expectError(error.InvalidHashRequest, hash_count(request));
    try std.testing.expectError(error.InvalidHashRequest, encode(.{ .request = request }, &buffer));
    try std.testing.expectError(error.InvalidHashRequest, encode(.{
        .hashes = .{ .request = request, .hashes = &.{} },
    }, &buffer));
    buffer[4] = 22;
    try std.testing.expectError(error.InvalidHashRequest, decode(&buffer));
    request.length = @as(u32, 1) << 31;
    request.index = request.length;
    _ = try encode(.{ .reject = request }, &buffer);
    buffer[4] = 21;
    try std.testing.expectEqualDeep(request, (try decode(&buffer)).request);
}

test "hash wire: bounded structured and raw frame fuzz preserves verified roots" {
    try std.testing.fuzz({}, fuzz_messages, .{});
    var random = std.Random.Xoshiro256.init(0x0052_2122_2350_0512);
    var bytes: [256]u8 = undefined;
    for (0..1000) |_| {
        random.random().bytes(&bytes);
        var smith: std.testing.Smith = .{ .in = &bytes };
        try fuzz_messages({}, &smith);
    }
}

fn fuzz_messages(_: void, smith: *std.testing.Smith) !void {
    var request = try test_request();
    var proof = try test_proof();
    switch (smith.index(8)) {
        0 => {},
        1 => request.index = smith.value(u32),
        2 => request.length = smith.value(u32),
        3 => request.proof_layers = smith.value(u32),
        4 => request.base_layer = smith.value(u32),
        5 => request.root[smith.index(32)] ^= smith.value(u8),
        6 => proof[smith.index(proof.len)] ^= smith.value(u8),
        7 => {
            var bytes: [256]u8 = undefined;
            for (&bytes) |*byte| byte.* = smith.value(u8);
            const message = decode(bytes[0..smith.index(bytes.len + 1)]) catch return;
            var encoded: [frame_bytes_max]u8 = undefined;
            const outgoing: Message = if (message == .request and message.request.length >
                hashes_max) .{ .reject = message.request } else message;
            _ = try encode(outgoing, &encoded);
            return;
        },
        else => return error.TestUnexpectedResult,
    }
    var buffer: [frame_bytes_max]u8 = undefined;
    const encoded = encode(.{ .hashes = .{ .request = request, .hashes = &proof } }, &buffer) catch
        return;
    const decoded = (try decode(encoded)).hashes;
    try std.testing.expectEqualDeep(request, decoded.request);
    const file: File = .{ .length_bytes = 4 * 16384, .pieces_root = try test_hash(root_hex) };
    verify(decoded, file) catch return;
    try std.testing.expectEqualSlices(u8, &file.pieces_root, &decoded.request.root);
    try std.testing.expectEqual(@as(u32, 0), request.index);
    try std.testing.expectEqual(@as(u32, 2), request.length);
    try std.testing.expectEqual(@as(u32, 0), request.base_layer);
    try std.testing.expectEqual(@as(u32, 1), request.proof_layers);
}
