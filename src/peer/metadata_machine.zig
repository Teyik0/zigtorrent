const std = @import("std");
const bencode = @import("../bencode.zig");
const extension = @import("extension.zig");
const metadata = @import("metadata.zig");
const wire = @import("message.zig");

pub const local_id: u8 = 1;
pub const frames_max: u32 = 4096;
pub const blocks_limit = metadata.metadata_bytes_limit / metadata.block_bytes;
pub const Options = struct {
    info_hash: [20]u8,
    info_hash_v2: ?[32]u8 = null,
    now_ms: u64,
    deadline_ms: u64,
};
pub const Buffers = struct { bytes: []u8, received: []bool, nodes: []bencode.Node };
pub const Event = enum { ignored, progress, complete };

pub const Machine = struct {
    info_hash: [20]u8,
    info_hash_v2: ?[32]u8 = null,
    buffers: Buffers,
    deadline_ms: u64,
    last_ms: u64,
    remote: extension.State = .{},
    assembler: ?metadata.Assembler = null,
    pending: ?u32 = null,
    reject_piece: ?u32 = null,
    hello_sent: bool = false,
    frames: u32 = 0,
    failure: ?anyerror = null,

    pub fn init(options: Options, buffers: Buffers) !Machine {
        if (options.deadline_ms <= options.now_ms) return error.InvalidTimeout;
        if (buffers.bytes.len == 0 or buffers.bytes.len > metadata.metadata_bytes_limit or
            buffers.received.len == 0 or buffers.received.len > blocks_limit or
            buffers.nodes.len < 2)
            return error.InvalidMetadataBuffers;
        return .{
            .info_hash = options.info_hash,
            .info_hash_v2 = options.info_hash_v2,
            .buffers = buffers,
            .deadline_ms = options.deadline_ms,
            .last_ms = options.now_ms,
        };
    }

    pub fn next_message(self: *Machine, now_ms: u64, output: []u8) !?wire.Extended {
        try self.tick(now_ms);
        if (!self.hello_sent) {
            const payload = try extension.encode_handshake(.{ .metadata_id = local_id }, output);
            self.hello_sent = true;
            return .{ .id = 0, .payload = payload };
        }
        if (self.reject_piece) |piece| {
            const payload = try metadata.encode(.{ .reject = piece }, output);
            self.reject_piece = null;
            return .{ .id = self.remote.metadata_id, .payload = payload };
        }
        if (self.pending != null) return null;
        const assembler = if (self.assembler) |*value| value else return null;
        if (assembler.verified) return null;
        for (assembler.received, 0..) |received, index| {
            if (received) continue;
            const piece: u32 = @intCast(index);
            const payload = try metadata.encode(.{ .request = piece }, output);
            self.pending = piece;
            return .{ .id = self.remote.metadata_id, .payload = payload };
        }
        return self.poison(error.InvalidMetadataState);
    }

    pub fn receive(self: *Machine, message: wire.Extended, now_ms: u64) !Event {
        try self.tick(now_ms);
        if (message.payload.len > wire.extension_bytes_max)
            return self.poison(error.MessageTooLarge);
        if (self.frames == frames_max) return self.poison(error.MetadataFrameLimit);
        self.frames += 1;
        return self.receive_inner(message) catch |err| return self.poison(err);
    }

    fn receive_inner(self: *Machine, message: wire.Extended) !Event {
        if (message.id == 0) return self.apply_handshake(message.payload);
        if (message.id != local_id) return .ignored;
        if (self.remote.metadata_id == 0) return error.MetadataNotNegotiated;
        switch (try metadata.decode(message.payload, self.buffers.nodes)) {
            .unknown => return .ignored,
            .request => |piece| {
                if (self.reject_piece != null) return error.MetadataQueueFull;
                self.reject_piece = piece;
                return .progress;
            },
            .reject => |piece| {
                if (self.pending != piece) return error.UnsolicitedMetadata;
                return error.MetadataRejected;
            },
            .data => |data| return self.accept_data(data),
        }
    }

    fn accept_data(self: *Machine, data: metadata.Data) !Event {
        if (self.assembler == null) return error.MetadataNotNegotiated;
        const assembler = &self.assembler.?;
        if (data.total_size != assembler.bytes.len) return error.SizeMismatch;
        if (data.piece >= assembler.received.len) return error.InvalidPieceIndex;
        if (self.pending != data.piece) {
            if (!assembler.received[data.piece]) return error.UnsolicitedMetadata;
            const start = data.piece * metadata.block_bytes;
            if (!std.mem.eql(u8, assembler.bytes[start..][0..data.block.len], data.block))
                return error.ConflictingBlock;
            return .ignored;
        }
        const result = try assembler.accept(data, self.buffers.nodes);
        self.pending = null;
        return if (result == .verified) .complete else .progress;
    }

    fn apply_handshake(self: *Machine, payload: []const u8) !Event {
        const previous = self.remote;
        try self.remote.apply(payload, self.buffers.nodes);
        if (self.remote.metadata_id == 0 and
            (previous.metadata_id != 0 or try self.explicitly_disabled(payload)))
            return error.MetadataDisabled;
        if (previous.metadata_size != null and
            previous.metadata_size != self.remote.metadata_size) return error.SizeMismatch;
        if (self.assembler) |assembler| {
            if (self.remote.metadata_id == 0) return error.MetadataDisabled;
            const size: u32 = @intCast(assembler.bytes.len);
            if (self.remote.metadata_size != size) return error.SizeMismatch;
        } else if (self.remote.metadata_id != 0) {
            const size = self.remote.metadata_size orelse return .progress;
            const buffers: metadata.Buffers = .{
                .bytes = self.buffers.bytes,
                .received = self.buffers.received,
            };
            self.assembler = if (self.info_hash_v2) |hash|
                try metadata.Assembler.init_hybrid(size, self.info_hash, hash, buffers)
            else
                try metadata.Assembler.init(size, self.info_hash, buffers);
        }
        return .progress;
    }

    fn explicitly_disabled(self: *Machine, payload: []const u8) !bool {
        const tree = try bencode.parse_with_buffer(
            payload,
            self.buffers.nodes,
            bencode.peer_message_options,
        );
        const mapping = tree.get(tree.root_index, "m") orelse return false;
        const index = tree.get(mapping, "ut_metadata") orelse return false;
        const node = tree.get_node(index) orelse return error.InvalidMetadataState;
        return node.data == .integer and node.data.integer == 0;
    }

    pub fn verified_bytes(self: *const Machine) ?[]const u8 {
        if (self.failure != null) return null;
        const assembler = self.assembler orelse return null;
        return assembler.verified_bytes();
    }

    pub fn tick(self: *Machine, now_ms: u64) !void {
        if (self.failure) |err| return err;
        if (now_ms < self.last_ms) return self.poison(error.ClockWentBackwards);
        if (now_ms >= self.deadline_ms) return self.poison(error.Timeout);
        self.last_ms = now_ms;
    }

    fn poison(self: *Machine, failure: anyerror) anyerror {
        if (self.failure == null) self.failure = failure;
        return self.failure.?;
    }
};

const Fixture = struct {
    bytes: [metadata.block_bytes + 128]u8 = undefined,
    received: [2]bool = undefined,
    nodes: [32]bencode.Node = undefined,
    output: [metadata.block_bytes + 256]u8 = undefined,
    machine: Machine = undefined,

    fn init(self: *Fixture, source: []const u8) !void {
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(source, &hash, .{});
        self.machine = try Machine.init(.{
            .info_hash = hash,
            .now_ms = 100,
            .deadline_ms = 1000,
        }, .{ .bytes = &self.bytes, .received = &self.received, .nodes = &self.nodes });
    }

    fn negotiate(self: *Fixture, size: u32) !void {
        const hello = (try self.machine.next_message(100, &self.output)).?;
        try std.testing.expectEqual(@as(u8, 0), hello.id);
        var remote: extension.State = .{};
        try remote.apply(hello.payload, &self.nodes);
        try std.testing.expectEqual(@as(u8, local_id), remote.metadata_id);
        try std.testing.expectEqual(@as(?u32, null), remote.metadata_size);
        const payload = try extension.encode_handshake(.{
            .metadata_id = 7,
            .metadata_size = size,
        }, &self.output);
        _ = try self.machine.receive(.{ .id = 0, .payload = payload }, 101);
    }

    fn data(self: *Fixture, index: u32, source: []const u8) !Event {
        const begin = index * metadata.block_bytes;
        const payload = try metadata.encode(.{ .data = .{
            .piece = index,
            .total_size = @intCast(source.len),
            .block = source[begin..@min(source.len, begin + metadata.block_bytes)],
        } }, &self.output);
        return self.machine.receive(
            .{ .id = local_id, .payload = payload },
            @max(105, self.machine.last_ms),
        );
    }
};

test "metadata machine: negotiated direction SHA1 authentication and owned request buffers" {
    var fixture: Fixture = .{};
    try fixture.init("d1:ai1ee");
    try fixture.negotiate(8);
    const request = (try fixture.machine.next_message(102, &fixture.output)).?;
    try std.testing.expectEqual(@as(u8, 7), request.id);
    try std.testing.expectEqual(
        metadata.Message{ .request = 0 },
        try metadata.decode(request.payload, &fixture.nodes),
    );
    try std.testing.expectEqual(null, try fixture.machine.next_message(103, &fixture.output));
    try std.testing.expect(fixture.machine.verified_bytes() == null);
    try std.testing.expectEqual(Event.complete, try fixture.data(0, "d1:ai1ee"));
    try std.testing.expectEqualStrings("d1:ai1ee", fixture.machine.verified_bytes().?);
    try std.testing.expectEqual(null, try fixture.machine.next_message(106, &fixture.output));
    try std.testing.expectEqual(Event.ignored, try fixture.data(0, "d1:ai1ee"));
}

test "metadata machine: request encoding exhaustion does not advance pending state" {
    var fixture: Fixture = .{};
    try fixture.init("de");
    var short: [1]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, fixture.machine.next_message(100, &short));
    try std.testing.expect(!fixture.machine.hello_sent);
    try fixture.negotiate(2);
    try std.testing.expectError(error.BufferTooSmall, fixture.machine.next_message(102, &short));
    try std.testing.expectEqual(null, fixture.machine.pending);
    _ = try fixture.machine.next_message(102, &fixture.output);
    try std.testing.expectEqual(Event.complete, try fixture.data(0, "de"));
}

test "metadata machine: remapping is additive disabling and sizes fail closed" {
    var fixture: Fixture = .{};
    try fixture.init("de");
    try fixture.negotiate(2);
    _ = try fixture.machine.receive(.{ .id = 0, .payload = "d1:md11:ut_metadatai9eee" }, 101);
    const request = (try fixture.machine.next_message(102, &fixture.output)).?;
    try std.testing.expectEqual(@as(u8, 9), request.id);
    try std.testing.expectError(error.MetadataDisabled, fixture.machine.receive(.{
        .id = 0,
        .payload = "d1:md11:ut_metadatai0eee",
    }, 103));
    try std.testing.expect(fixture.machine.verified_bytes() == null);
    try fixture.init("de");
    try fixture.negotiate(2);
    try std.testing.expectError(error.SizeMismatch, fixture.machine.receive(.{
        .id = 0,
        .payload = "d13:metadata_sizei3ee",
    }, 102));
}

test "metadata machine: two blocks preserve pending across old duplicates and reject reordering" {
    var source_buffer: [metadata.block_bytes + 128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&source_buffer);
    try writer.print("d1:x{d}:", .{metadata.block_bytes + 1});
    try writer.splatByteAll('a', metadata.block_bytes + 1);
    try writer.writeByte('e');
    const source = writer.buffered();
    var fixture: Fixture = .{};
    try fixture.init(source);
    try fixture.negotiate(@intCast(source.len));
    _ = try fixture.machine.next_message(102, &fixture.output);
    try std.testing.expectError(error.UnsolicitedMetadata, fixture.data(1, source));
    try fixture.init(source);
    try fixture.negotiate(@intCast(source.len));
    _ = try fixture.machine.next_message(102, &fixture.output);
    try std.testing.expectEqual(Event.progress, try fixture.data(0, source));
    _ = try fixture.machine.next_message(105, &fixture.output);
    try std.testing.expectEqual(Event.ignored, try fixture.data(0, source));
    try std.testing.expectEqual(@as(?u32, 1), fixture.machine.pending);
    try std.testing.expectEqual(Event.complete, try fixture.data(1, source));
    try std.testing.expectEqualSlices(u8, source, fixture.machine.verified_bytes().?);
    fixture.output[0] = 'x';
    try std.testing.expectEqualSlices(u8, source, fixture.machine.verified_bytes().?);
}

test "metadata machine: metadata requests are rejected and unknown types ignored" {
    var fixture: Fixture = .{};
    try fixture.init("de");
    try fixture.negotiate(2);
    _ = try fixture.machine.receive(.{
        .id = local_id,
        .payload = "d8:msg_typei0e5:piecei0ee",
    }, 102);
    const reply = (try fixture.machine.next_message(103, &fixture.output)).?;
    try std.testing.expectEqual(@as(u8, 7), reply.id);
    try std.testing.expectEqual(
        metadata.Message{ .reject = 0 },
        try metadata.decode(reply.payload, &fixture.nodes),
    );
    try std.testing.expect(fixture.machine.verified_bytes() == null);
    try std.testing.expectEqual(Event.ignored, try fixture.machine.receive(.{
        .id = local_id,
        .payload = "d8:msg_typei99ee",
    }, 104));
    try std.testing.expectEqual(Event.ignored, try fixture.machine.receive(.{
        .id = 99,
        .payload = "unrecognized extension",
    }, 104));
    _ = try fixture.machine.next_message(104, &fixture.output);
    try std.testing.expectError(error.MetadataRejected, fixture.machine.receive(.{
        .id = local_id,
        .payload = "d8:msg_typei2e5:piecei0ee",
    }, 104));
    try std.testing.expectError(error.MetadataRejected, fixture.machine.tick(105));
}

test "metadata machine: integrity clocks quotas and workspace exhaustion are terminal" {
    var fixture: Fixture = .{};
    try fixture.init("de");
    try fixture.negotiate(2);
    _ = try fixture.machine.next_message(102, &fixture.output);
    try std.testing.expectError(error.HashMismatch, fixture.data(0, "le"));
    try std.testing.expect(fixture.machine.verified_bytes() == null);
    try fixture.init("de");
    try std.testing.expectError(error.ClockWentBackwards, fixture.machine.tick(99));
    try std.testing.expectError(error.ClockWentBackwards, fixture.machine.tick(100));
    try fixture.init("de");
    try std.testing.expectError(error.Timeout, fixture.machine.tick(1000));
    try fixture.init("de");
    try fixture.negotiate(2);
    fixture.machine.frames = frames_max;
    try std.testing.expectError(
        error.MetadataFrameLimit,
        fixture.machine.receive(.{ .id = 99, .payload = "" }, 102),
    );
    try fixture.init("de");
    try std.testing.expectError(error.MetadataTooLarge, fixture.negotiate(fixture.bytes.len + 1));
    try std.testing.expect(fixture.machine.verified_bytes() == null);
}

fn fuzz_machine(_: void, smith: *std.testing.Smith) !void {
    var fixture: Fixture = .{};
    try fixture.init("de");
    try fixture.negotiate(2);
    _ = try fixture.machine.next_message(102, &fixture.output);
    var payload: [512]u8 = undefined;
    const bytes = payload[0..smith.slice(&payload)];
    const id = smith.value(u8);
    const now: u64 = smith.value(u16);
    _ = fixture.machine.receive(.{ .id = id, .payload = bytes }, now) catch {
        try std.testing.expect(fixture.machine.verified_bytes() == null);
        return;
    };
    if (fixture.machine.verified_bytes()) |verified| {
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(verified, &hash, .{});
        try std.testing.expectEqualSlices(u8, &fixture.machine.info_hash, &hash);
    }
}

test "metadata machine: bounded hostile messages fuzz" {
    try std.testing.fuzz({}, fuzz_machine, .{});
}

test "metadata machine: handshakes from real clients may list keys in any order" {
    var fixture: Fixture = .{};
    try fixture.init("de");
    try std.testing.expectError(error.MetadataDisabled, fixture.machine.receive(.{
        .id = 0,
        .payload = "d1:v4:test1:md11:ut_metadatai0eee",
    }, 101));
    try fixture.init("de");
    _ = try fixture.machine.receive(.{
        .id = 0,
        .payload = "d13:metadata_sizei2e1:v4:test1:md11:ut_metadatai7eee",
    }, 101);
    try std.testing.expect(fixture.machine.assembler != null);
    try fixture.init("de");
    try std.testing.expectError(error.DuplicateKey, fixture.machine.receive(.{
        .id = 0,
        .payload = "d1:md11:ut_metadatai7ee1:md11:ut_metadatai0eee",
    }, 101));
}

test "metadata machine: handshakes beyond the peer message key limit are refused" {
    const keys_len = bencode.peer_message_dict_keys_max + 1;
    var payload: [2 + keys_len * 11]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&payload);
    try writer.writeByte('d');
    for (0..keys_len) |index| try writer.print("4:k{d:0>3}i0e", .{index});
    try writer.writeByte('e');
    var bytes: [64]u8 = undefined;
    var received: [1]bool = undefined;
    var nodes: [2 * keys_len + 2]bencode.Node = undefined;
    var machine = try Machine.init(.{
        .info_hash = @splat(0),
        .now_ms = 100,
        .deadline_ms = 1000,
    }, .{ .bytes = &bytes, .received = &received, .nodes = &nodes });
    try std.testing.expectError(error.TooManyKeys, machine.receive(.{
        .id = 0,
        .payload = writer.buffered(),
    }, 101));
}

test "metadata machine: initial disable incomplete negotiation and contradictory sizes" {
    var fixture: Fixture = .{};
    try fixture.init("de");
    try std.testing.expectError(error.MetadataDisabled, fixture.machine.receive(.{
        .id = 0,
        .payload = "d1:md11:ut_metadatai0eee",
    }, 101));
    try fixture.init("de");
    _ = try fixture.machine.receive(.{
        .id = 0,
        .payload = "d13:metadata_sizei2ee",
    }, 101);
    try std.testing.expect(fixture.machine.assembler == null);
    try std.testing.expectError(error.SizeMismatch, fixture.machine.receive(.{
        .id = 0,
        .payload = "d1:md11:ut_metadatai7ee13:metadata_sizei3ee",
    }, 102));
    try fixture.init("de");
    _ = try fixture.machine.receive(.{
        .id = 0,
        .payload = "d1:md11:ut_metadatai7eee",
    }, 101);
    try std.testing.expect(fixture.machine.assembler == null);
    try std.testing.expectError(error.MetadataDisabled, fixture.machine.receive(.{
        .id = 0,
        .payload = "d1:md11:ut_metadatai0eee",
    }, 102));
}

test "metadata machine: conflicting old blocks clocks after verification and oversized frames" {
    var fixture: Fixture = .{};
    try fixture.init("de");
    try fixture.negotiate(2);
    _ = try fixture.machine.next_message(102, &fixture.output);
    _ = try fixture.data(0, "de");
    try std.testing.expectError(error.ConflictingBlock, fixture.data(0, "le"));
    try std.testing.expect(fixture.machine.verified_bytes() == null);
    try fixture.init("de");
    try fixture.negotiate(2);
    _ = try fixture.machine.next_message(102, &fixture.output);
    _ = try fixture.data(0, "de");
    try std.testing.expectError(error.Timeout, fixture.machine.tick(1000));
    try std.testing.expect(fixture.machine.verified_bytes() == null);
    try fixture.init("de");
    const oversized: [wire.extension_bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(error.MessageTooLarge, fixture.machine.receive(.{
        .id = 99,
        .payload = &oversized,
    }, 101));
}

test "metadata machine: hybrid topics authenticate both SHA-1 and SHA-256" {
    const source = "d1:ai1ee";
    var sha256: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(source, &sha256, .{});
    var wrong = sha256;
    wrong[0] ^= 1;
    for ([_][32]u8{ wrong, sha256 }) |hash| {
        var fixture: Fixture = .{};
        try fixture.init(source);
        fixture.machine.info_hash_v2 = hash;
        try fixture.negotiate(source.len);
        _ = (try fixture.machine.next_message(102, &fixture.output)).?;
        if (std.mem.eql(u8, &hash, &wrong)) {
            try std.testing.expectError(error.HashMismatch, fixture.data(0, source));
            try std.testing.expect(fixture.machine.verified_bytes() == null);
        } else {
            try std.testing.expectEqual(Event.complete, try fixture.data(0, source));
            try std.testing.expectEqualStrings(source, fixture.machine.verified_bytes().?);
        }
    }
}
