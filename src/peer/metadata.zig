const std = @import("std");
const lazy_memory = @import("../io/lazy_memory.zig");
const bencode = @import("../bencode.zig");
const extension = @import("extension.zig");

pub const block_bytes = 16384;
pub const header_bytes_max = 256;
pub const metadata_bytes_max = extension.metadata_bytes_max;
pub const metadata_bytes_default = extension.metadata_bytes_default;
pub const metadata_bytes_limit = extension.metadata_bytes_limit;
pub const nodes_per_byte_divisor = 8;

pub const Error = bencode.ParseError || error{
    HeaderTooLarge,
    MessageTooLarge,
    InvalidFieldType,
    MissingField,
    InvalidPieceIndex,
    InvalidMetadataSize,
    MetadataTooLarge,
    InvalidBlock,
    UnexpectedPayload,
    UnsupportedMessageType,
    SizeMismatch,
    ConflictingBlock,
    AlreadyVerified,
    HashMismatch,
    InvalidMetadata,
};

pub const Data = struct { piece: u32, total_size: u32, block: []const u8 };
pub const Message = union(enum) { request: u32, data: Data, reject: u32, unknown };

pub fn decode(source: []const u8, nodes: []bencode.Node) Error!Message {
    if (source.len > header_bytes_max + block_bytes) return error.MessageTooLarge;
    const header = source[0..@min(source.len, header_bytes_max)];
    const tree = bencode.parse_prefix_with_buffer(
        header,
        nodes,
        bencode.peer_message_options,
    ) catch |err| {
        if (err == error.UnexpectedEof and source.len > header_bytes_max) {
            return error.HeaderTooLarge;
        }
        return err;
    };
    const root = tree.root() orelse return error.InvalidFieldType;
    if (root.data != .dict) return error.InvalidFieldType;
    const kind = try integer(tree, "msg_type");
    if (kind < 0 or kind > 2) return .unknown;
    const piece = try piece_index(try integer(tree, "piece"));
    const payload = source[tree.source.len..];
    if (kind != 1) {
        if (payload.len != 0) return error.UnexpectedPayload;
        return if (kind == 0) .{ .request = piece } else .{ .reject = piece };
    }
    const size = try integer(tree, "total_size");
    if (size <= 0 or size > metadata_bytes_limit) return error.InvalidMetadataSize;
    const data = Data{ .piece = piece, .total_size = @intCast(size), .block = payload };
    try validate_data(data);
    return .{ .data = data };
}

fn integer(tree: bencode.Tree, key: []const u8) Error!i64 {
    const index = tree.get(tree.root_index, key) orelse return error.MissingField;
    const node = tree.get_node(index) orelse return error.InvalidFieldType;
    if (node.data != .integer) return error.InvalidFieldType;
    return node.data.integer;
}

fn piece_index(value: i64) Error!u32 {
    if (value < 0 or value > std.math.maxInt(u32)) return error.InvalidPieceIndex;
    return @intCast(value);
}

fn validate_data(data: Data) Error!void {
    if (data.total_size == 0 or data.total_size > metadata_bytes_limit) {
        return error.InvalidMetadataSize;
    }
    if (data.piece >= block_count(data.total_size)) return error.InvalidPieceIndex;
    const start = data.piece * block_bytes;
    const length = @min(block_bytes, data.total_size - start);
    if (data.block.len != length) return error.InvalidBlock;
}

pub fn block_count(size: u32) u32 {
    return size / block_bytes + @intFromBool(size % block_bytes != 0);
}

pub fn encode(message: Message, output: []u8) Error![]const u8 {
    var writer: std.Io.Writer = .fixed(output);
    switch (message) {
        .request, .reject => |piece| {
            const kind: u8 = if (message == .request) 0 else 2;
            writer.print("d8:msg_typei{d}e5:piecei{d}ee", .{ kind, piece }) catch
                return error.BufferTooSmall;
        },
        .data => |data| {
            try validate_data(data);
            writer.print(
                "d8:msg_typei1e5:piecei{d}e10:total_sizei{d}ee",
                .{ data.piece, data.total_size },
            ) catch return error.BufferTooSmall;
            writer.writeAll(data.block) catch return error.BufferTooSmall;
        },
        .unknown => return error.UnsupportedMessageType,
    }
    return writer.buffered();
}

pub const Assembler = struct {
    bytes: []u8,
    received: []bool,
    expected_hash: [20]u8,
    expected_hash_v2: ?[32]u8 = null,
    verify_sha1: bool = true,
    received_count: u32 = 0,
    verified: bool = false,

    pub const Result = enum { pending, duplicate, verified };

    pub fn init(size: u32, expected_hash: [20]u8, buffers: Buffers) Error!Assembler {
        if (size == 0 or size > metadata_bytes_limit) return error.InvalidMetadataSize;
        const count = block_count(size);
        if (buffers.bytes.len < size) return error.MetadataTooLarge;
        if (buffers.received.len < count) return error.BufferTooSmall;
        @memset(buffers.received[0..count], false);
        return .{
            .bytes = buffers.bytes[0..size],
            .received = buffers.received[0..count],
            .expected_hash = expected_hash,
        };
    }

    pub fn init_v2(size: u32, expected_hash: [32]u8, buffers: Buffers) Error!Assembler {
        var assembler = try init(size, expected_hash[0..20].*, buffers);
        assembler.expected_hash_v2 = expected_hash;
        assembler.verify_sha1 = false;
        return assembler;
    }

    pub fn init_hybrid(
        size: u32,
        expected_hash: [20]u8,
        expected_hash_v2: [32]u8,
        buffers: Buffers,
    ) Error!Assembler {
        var assembler = try init(size, expected_hash, buffers);
        assembler.expected_hash_v2 = expected_hash_v2;
        assembler.verify_sha1 = !std.mem.eql(u8, &expected_hash, expected_hash_v2[0..20]);
        return assembler;
    }

    pub fn accept(self: *Assembler, data: Data, nodes: []bencode.Node) Error!Result {
        if (self.verified) return error.AlreadyVerified;
        try validate_data(data);
        if (data.total_size != self.bytes.len) return error.SizeMismatch;
        const destination = self.bytes[data.piece * block_bytes ..][0..data.block.len];
        if (self.received[data.piece]) {
            if (!std.mem.eql(u8, destination, data.block)) return error.ConflictingBlock;
            return .duplicate;
        }
        @memcpy(destination, data.block);
        self.received[data.piece] = true;
        self.received_count += 1;
        if (self.received_count != self.received.len) return .pending;
        self.validate_complete(nodes) catch |err| {
            @memset(self.received, false);
            self.received_count = 0;
            return err;
        };
        self.verified = true;
        return .verified;
    }

    fn validate_complete(self: Assembler, nodes: []bencode.Node) Error!void {
        if (self.expected_hash_v2 == null and !self.verify_sha1) return error.InvalidMetadata;
        if (self.expected_hash_v2) |expected| {
            var hash: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(self.bytes, &hash, .{});
            if (!std.mem.eql(u8, &hash, &expected)) return error.HashMismatch;
        }
        if (self.verify_sha1) {
            var hash: [20]u8 = undefined;
            std.crypto.hash.Sha1.hash(self.bytes, &hash, .{});
            if (!std.mem.eql(u8, &hash, &self.expected_hash)) return error.HashMismatch;
        }
        const tree = try bencode.parse_with_buffer(self.bytes, nodes, .{
            .dict_keys_max = bencode.dict_keys_limit,
        });
        const root = tree.root() orelse return error.InvalidMetadata;
        if (root.data != .dict) return error.InvalidMetadata;
    }

    pub fn verified_bytes(self: Assembler) ?[]const u8 {
        return if (self.verified) self.bytes else null;
    }
};

pub const Buffers = struct { bytes: []u8, received: []bool };

pub const MemoryOptions = struct {
    bytes_max: u32 = metadata_bytes_default,
    nodes_max: u32 = 0,

    fn nodes(self: MemoryOptions) usize {
        if (self.nodes_max != 0) return self.nodes_max;
        return self.bytes_max / nodes_per_byte_divisor + 64;
    }
};

pub const Memory = struct {
    bytes: []u8 = &.{},
    received: []bool = &.{},
    nodes: []bencode.Node = &.{},

    pub fn init(allocator: std.mem.Allocator, options: MemoryOptions) !Memory {
        try validate_memory_options(options);
        const bytes = try lazy_memory.alloc(allocator, u8, options.bytes_max);
        errdefer lazy_memory.free(allocator, bytes);
        const received = try lazy_memory.alloc(allocator, bool, block_count(options.bytes_max));
        errdefer lazy_memory.free(allocator, received);
        const nodes = try lazy_memory.alloc(allocator, bencode.Node, options.nodes());
        return .{ .bytes = bytes, .received = received, .nodes = nodes };
    }

    pub fn deinit(self: *Memory, allocator: std.mem.Allocator) void {
        lazy_memory.free(allocator, self.nodes);
        lazy_memory.free(allocator, self.received);
        lazy_memory.free(allocator, self.bytes);
        self.* = .{};
    }

    pub fn discard(self: Memory) void {
        lazy_memory.discard(self.nodes);
        lazy_memory.discard(self.received);
        lazy_memory.discard(self.bytes);
    }

    pub fn bytes_required(options: MemoryOptions) usize {
        return options.bytes_max + block_count(options.bytes_max) +
            options.nodes() * @sizeOf(bencode.Node);
    }

    pub fn buffers(self: Memory) Buffers {
        return .{ .bytes = self.bytes, .received = self.received };
    }
};

fn validate_memory_options(options: MemoryOptions) !void {
    if (options.bytes_max < block_bytes or options.bytes_max > metadata_bytes_limit)
        return error.InvalidCapacity;
    if (options.nodes() < 2) return error.InvalidCapacity;
}

test "metadata: known request reject vectors and zero copy binary payload" {
    var nodes: [16]bencode.Node = undefined;
    var output: [256]u8 = undefined;
    try std.testing.expectEqualStrings(
        "d8:msg_typei0e5:piecei0ee",
        try encode(.{ .request = 0 }, &output),
    );
    try std.testing.expectEqualStrings(
        "d8:msg_typei2e5:piecei42ee",
        try encode(.{ .reject = 42 }, &output),
    );
    const source = "d8:msg_typei1e5:piecei0e10:total_sizei4ee\x00\xffi0";
    const data = (try decode(source, &nodes)).data;
    try std.testing.expectEqualStrings("\x00\xffi0", data.block);
    try std.testing.expectEqual(
        @intFromPtr(source.ptr) + source.len - 4,
        @intFromPtr(data.block.ptr),
    );
    try std.testing.expectEqualStrings(source, try encode(.{ .data = data }, &output));
    try std.testing.expect((try decode("d8:msg_typei99eeignored", &nodes)) == .unknown);
}

test "metadata: peer message headers accept unordered keys and reject duplicates" {
    var nodes: [16]bencode.Node = undefined;
    const unordered = try decode("d5:piecei3e8:msg_typei0ee", &nodes);
    try std.testing.expectEqual(@as(u32, 3), unordered.request);
    const data = (try decode("d10:total_sizei2e8:msg_typei1e5:piecei0eede", &nodes)).data;
    try std.testing.expectEqualStrings("de", data.block);
    try std.testing.expectError(
        error.DuplicateKey,
        decode("d8:msg_typei0e5:piecei0e8:msg_typei2ee", &nodes),
    );
}

test "metadata: hash failure resets receipt and canonical dictionary is required" {
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("de", &hash, .{});
    var bytes: [2]u8 = undefined;
    var seen: [1]bool = undefined;
    var nodes: [16]bencode.Node = undefined;
    var assembler = try Assembler.init(2, hash, .{ .bytes = &bytes, .received = &seen });
    try std.testing.expectError(error.HashMismatch, assembler.accept(.{
        .piece = 0,
        .total_size = 2,
        .block = "le",
    }, &nodes));
    try std.testing.expectEqual(@as(u32, 0), assembler.received_count);
    try std.testing.expect(assembler.verified_bytes() == null);
    try std.testing.expectEqual(Assembler.Result.verified, try assembler.accept(.{
        .piece = 0,
        .total_size = 2,
        .block = "de",
    }, &nodes));
    try std.testing.expectEqualStrings("de", assembler.verified_bytes().?);
    std.crypto.hash.Sha1.hash("le", &hash, .{});
    assembler = try Assembler.init(2, hash, .{ .bytes = &bytes, .received = &seen });
    try std.testing.expectError(error.InvalidMetadata, assembler.accept(.{
        .piece = 0,
        .total_size = 2,
        .block = "le",
    }, &nodes));
}

test "metadata: reordered blocks, duplicate conflict and final hash verification" {
    var source_buffer: [block_bytes + 128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source_buffer);
    var payload: [block_bytes + 7]u8 = @splat(0xff);
    try writer.print("d1:x{d}:", .{payload.len});
    try writer.writeAll(&payload);
    try writer.writeByte('e');
    const source = writer.buffered();
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source, &hash, .{});
    var bytes: [source_buffer.len]u8 = undefined;
    var seen: [2]bool = undefined;
    var nodes: [16]bencode.Node = undefined;
    var assembler = try Assembler.init(@intCast(source.len), hash, .{
        .bytes = &bytes,
        .received = &seen,
    });
    const tail = Data{
        .piece = 1,
        .total_size = @intCast(source.len),
        .block = source[block_bytes..],
    };
    try std.testing.expectEqual(Assembler.Result.pending, try assembler.accept(tail, &nodes));
    try std.testing.expectEqual(Assembler.Result.duplicate, try assembler.accept(tail, &nodes));
    var corrupted: [128]u8 = undefined;
    @memcpy(corrupted[0..tail.block.len], tail.block);
    corrupted[0] ^= 1;
    try std.testing.expectError(error.ConflictingBlock, assembler.accept(.{
        .piece = 1,
        .total_size = tail.total_size,
        .block = corrupted[0..tail.block.len],
    }, &nodes));
    try std.testing.expectEqual(Assembler.Result.verified, try assembler.accept(.{
        .piece = 0,
        .total_size = tail.total_size,
        .block = source[0..block_bytes],
    }, &nodes));
    try std.testing.expectEqualSlices(u8, source, assembler.verified_bytes().?);
    try std.testing.expectError(error.AlreadyVerified, assembler.accept(tail, &nodes));
}

test "metadata: hostile header fields, block bounds and resource limits" {
    const invalid = [_][]const u8{
        "de",
        "le",
        "d8:msg_type1:xe",
        "d8:msg_typei0ee",
        "d8:msg_typei0e5:piecei-1ee",
        "d8:msg_typei0e5:piecei4294967296ee",
        "d8:msg_typei0e5:piecei0eetail",
        "d8:msg_typei1e5:piecei0ee",
        "d8:msg_typei1e5:piecei0e10:total_sizei0ee",
        "d8:msg_typei1e5:piecei0e10:total_sizei1048577ee",
        "d8:msg_typei1e5:piecei1e10:total_sizei2eede",
        "d8:msg_typei1e5:piecei0e10:total_sizei3eede",
    };
    var nodes: [16]bencode.Node = undefined;
    for (invalid) |source| {
        if (decode(source, &nodes)) |_| return error.TestUnexpectedResult else |_| {}
    }
    const request = "d8:msg_typei0e5:piecei0ee";
    for (0..request.len) |length| {
        try std.testing.expectError(error.UnexpectedEof, decode(request[0..length], &nodes));
    }
    try std.testing.expectError(error.BufferTooSmall, decode(request, nodes[0..2]));
    var output: [1]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, encode(.{ .request = 0 }, &output));
    var bytes: [2]u8 = undefined;
    var seen: [1]bool = .{true};
    try std.testing.expectError(error.MetadataTooLarge, Assembler.init(3, @splat(0), .{
        .bytes = &bytes,
        .received = &seen,
    }));
    try std.testing.expect(seen[0]);
    try std.testing.expectError(error.InvalidMetadataSize, Assembler.init(0, @splat(0), .{
        .bytes = &bytes,
        .received = &seen,
    }));
    const large = "d8:msg_typei0e5:piecei0e1:x300:" ++ [_]u8{0} ++ "e";
    try std.testing.expectError(error.UnexpectedEof, decode(large, &nodes));
}

test "metadata: fuzz bounded headers with binary tails" {
    try std.testing.fuzz({}, fuzz_messages, .{});
}

fn fuzz_messages(_: void, smith: *std.testing.Smith) !void {
    var buffer: [512]u8 = undefined;
    const source = buffer[0..smith.index(buffer.len + 1)];
    for (source) |*byte| byte.* = smith.value(u8);
    if (smith.value(bool)) {
        const message: Message = switch (smith.index(3)) {
            0 => .{ .request = smith.value(u32) },
            1 => .{ .reject = smith.value(u32) },
            else => .{ .data = .{ .piece = 0, .total_size = 2, .block = "de" } },
        };
        _ = try encode(message, &buffer);
    }
    var nodes: [16]bencode.Node = undefined;
    const message = decode(source, &nodes) catch return;
    if (message == .unknown) return;
    var encoded_buffer: [512 + header_bytes_max]u8 = undefined;
    const encoded = try encode(message, &encoded_buffer);
    const reparsed = try decode(encoded, &nodes);
    try std.testing.expectEqualDeep(message, reparsed);
}

test "metadata: oversized headers and completion scratch exhaustion fail closed" {
    var nodes: [16]bencode.Node = undefined;
    var source: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source);
    try writer.writeAll("d8:msg_typei0e5:piecei0e1:x300:");
    var padding: [300]u8 = @splat(0);
    try writer.writeAll(&padding);
    try writer.writeByte('e');
    try std.testing.expectError(error.HeaderTooLarge, decode(writer.buffered(), &nodes));
    var oversized: [header_bytes_max + block_bytes + 1]u8 = undefined;
    try std.testing.expectError(error.MessageTooLarge, decode(&oversized, &nodes));
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("de", &hash, .{});
    var bytes: [2]u8 = undefined;
    var seen: [1]bool = undefined;
    var assembler = try Assembler.init(2, hash, .{ .bytes = &bytes, .received = &seen });
    const data = Data{ .piece = 0, .total_size = 2, .block = "de" };
    try std.testing.expectError(error.BufferTooSmall, assembler.accept(data, nodes[0..1]));
    try std.testing.expectEqual(@as(u32, 0), assembler.received_count);
    try std.testing.expect(assembler.verified_bytes() == null);
    try std.testing.expectEqual(Assembler.Result.verified, try assembler.accept(data, &nodes));
}

test "metadata: v2 verifies all thirty two hash bytes and resets after failure" {
    const source = "d1:ai1ee";
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(source, &hash, .{});
    var wrong = hash;
    wrong[31] ^= 1;
    var bytes: [source.len]u8 = undefined;
    var seen: [1]bool = undefined;
    var nodes: [16]bencode.Node = undefined;
    var assembler = try Assembler.init_v2(source.len, wrong, .{
        .bytes = &bytes,
        .received = &seen,
    });
    const data: Data = .{ .piece = 0, .total_size = source.len, .block = source };
    try std.testing.expectError(error.HashMismatch, assembler.accept(data, &nodes));
    try std.testing.expectEqual(@as(u32, 0), assembler.received_count);
    try std.testing.expect(assembler.verified_bytes() == null);
    assembler = try Assembler.init_v2(source.len, hash, .{ .bytes = &bytes, .received = &seen });
    try std.testing.expectEqual(Assembler.Result.verified, try assembler.accept(data, &nodes));
    try std.testing.expectEqualStrings(source, assembler.verified_bytes().?);
    try std.testing.expectEqual(@intFromPtr(&bytes), @intFromPtr(assembler.verified_bytes().?.ptr));
    try std.testing.expectError(error.AlreadyVerified, assembler.accept(data, &nodes));
}

test "metadata: v2 requires canonical dictionary and bounded assembly buffers" {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("le", &hash, .{});
    var bytes: [2]u8 = undefined;
    var seen: [1]bool = undefined;
    var nodes: [16]bencode.Node = undefined;
    var assembler = try Assembler.init_v2(2, hash, .{ .bytes = &bytes, .received = &seen });
    try std.testing.expectError(error.InvalidMetadata, assembler.accept(.{
        .piece = 0,
        .total_size = 2,
        .block = "le",
    }, &nodes));
    try std.testing.expect(assembler.verified_bytes() == null);
    try std.testing.expectError(error.InvalidMetadataSize, Assembler.init_v2(
        metadata_bytes_limit + 1,
        hash,
        .{ .bytes = &bytes, .received = &seen },
    ));
    try std.testing.expectError(error.MetadataTooLarge, Assembler.init_v2(
        3,
        hash,
        .{ .bytes = &bytes, .received = &seen },
    ));
}

test "metadata: v2 reordered multi block assembly verifies only after the last missing block" {
    var source_buffer: [block_bytes + 128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source_buffer);
    var payload: [block_bytes + 7]u8 = @splat(0xff);
    try writer.print("d1:x{d}:", .{payload.len});
    try writer.writeAll(&payload);
    try writer.writeByte('e');
    const source = writer.buffered();
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(source, &hash, .{});
    var bytes: [source_buffer.len]u8 = undefined;
    var seen: [2]bool = undefined;
    var nodes: [16]bencode.Node = undefined;
    var assembler = try Assembler.init_v2(@intCast(source.len), hash, .{
        .bytes = &bytes,
        .received = &seen,
    });
    const last: Data = .{
        .piece = 1,
        .total_size = @intCast(source.len),
        .block = source[block_bytes..],
    };
    try std.testing.expectEqual(Assembler.Result.pending, try assembler.accept(last, &nodes));
    try std.testing.expect(assembler.verified_bytes() == null);
    try std.testing.expectEqual(Assembler.Result.duplicate, try assembler.accept(last, &nodes));
    try std.testing.expectEqual(Assembler.Result.verified, try assembler.accept(.{
        .piece = 0,
        .total_size = @intCast(source.len),
        .block = source[0..block_bytes],
    }, &nodes));
    try std.testing.expectEqualStrings(source, assembler.verified_bytes().?);
}

test "metadata: hybrid assembly requires both SHA-1 and SHA-256 of the info dictionary" {
    const source = "d1:ai1ee";
    var sha1: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(source, &sha1, .{});
    var sha256: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(source, &sha256, .{});
    var bytes: [source.len]u8 = undefined;
    var seen: [1]bool = undefined;
    var nodes: [16]bencode.Node = undefined;
    const buffers: Buffers = .{ .bytes = &bytes, .received = &seen };
    const data: Data = .{ .piece = 0, .total_size = source.len, .block = source };
    var wrong_sha1 = sha1;
    wrong_sha1[19] ^= 1;
    var assembler = try Assembler.init_hybrid(source.len, wrong_sha1, sha256, buffers);
    try std.testing.expect(assembler.verify_sha1);
    try std.testing.expectError(error.HashMismatch, assembler.accept(data, &nodes));
    try std.testing.expect(assembler.verified_bytes() == null);
    var wrong_sha256 = sha256;
    wrong_sha256[31] ^= 1;
    assembler = try Assembler.init_hybrid(source.len, sha1, wrong_sha256, buffers);
    try std.testing.expectError(error.HashMismatch, assembler.accept(data, &nodes));
    try std.testing.expectEqual(@as(u32, 0), assembler.received_count);
    assembler = try Assembler.init_hybrid(source.len, sha1, sha256, buffers);
    try std.testing.expectEqual(Assembler.Result.verified, try assembler.accept(data, &nodes));
    try std.testing.expectEqualStrings(source, assembler.verified_bytes().?);
}

test "metadata: hybrid assembly with a truncated v2 topic verifies SHA-256 only" {
    const source = "d1:bi2ee";
    var sha256: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(source, &sha256, .{});
    var bytes: [source.len]u8 = undefined;
    var seen: [1]bool = undefined;
    var nodes: [16]bencode.Node = undefined;
    var assembler = try Assembler.init_hybrid(source.len, sha256[0..20].*, sha256, .{
        .bytes = &bytes,
        .received = &seen,
    });
    try std.testing.expect(!assembler.verify_sha1);
    try std.testing.expectEqual(Assembler.Result.verified, try assembler.accept(.{
        .piece = 0,
        .total_size = source.len,
        .block = source,
    }, &nodes));
}
