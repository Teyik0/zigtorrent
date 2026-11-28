const std = @import("std");
const state = @import("state.zig");
const piece = @import("../torrent/piece.zig");
const window = @import("request_window.zig");
const wire = @import("message.zig");

pub const requests_max = window.requests_max;
pub const piece_bytes_max = 1024 * 1024;
pub const pieces_max = 65536;

pub const Machine = struct {
    peer: *state.Peer,
    assembler: *piece.Assembler,

    pub fn init_from_parts(peer: *state.Peer, assembler: *piece.Assembler) !Machine {
        try peer.layout.validate();
        if (peer.layout.piece_count > pieces_max) return error.TooManyPieces;
        if (peer.layout.piece_length_bytes > piece_bytes_max) return error.PieceTooLarge;
        if (peer.pending.len > requests_max) return error.RequestsFull;
        if (peer.pending.len == 0 or peer.available.len < peer.layout.bitfield_bytes_len())
            return error.BufferTooSmall;
        const info = assembler.piece_info;
        if (info.index >= peer.layout.piece_count) return error.InvalidPieceIndex;
        const length = if (info.index + 1 == peer.layout.piece_count)
            peer.layout.last_piece_length_bytes
        else
            peer.layout.piece_length_bytes;
        if (info.length_bytes != length or assembler.bytes.len != length or
            assembler.received.len != piece.block_count(length)) return error.InvalidMetadata;
        var received_count: u32 = 0;
        for (assembler.received) |received| received_count += @intFromBool(received);
        if (received_count != assembler.received_count) return error.InvalidMetadata;
        if (assembler.verified) {
            if (received_count != assembler.received.len) return error.InvalidMetadata;
            try piece.verify(info, assembler.bytes);
        }
        return .{ .peer = peer, .assembler = assembler };
    }

    pub fn reserve(
        self: Machine,
        timing: state.Timing,
        output: []wire.Request,
    ) ![]const wire.Request {
        if (timing.timeout_ms == 0) return error.InvalidTimeout;
        if (timing.now_ms < self.peer.clock_ms) return error.ClockWentBackwards;
        _ = std.math.add(u64, timing.now_ms, timing.timeout_ms) catch return error.TimeOverflow;
        if (self.peer.pending.len > requests_max) return error.RequestsFull;
        if (self.verified()) return output[0..0];
        if (!self.peer.can_request_piece(self.index())) {
            if (try self.peer.expire(timing.now_ms) != 0) return error.Timeout;
            return output[0..0];
        }
        return window.reserve(self.peer, self.assembler, timing, output);
    }

    pub fn receive(self: Machine, message: wire.Message) !state.Event {
        const event = try self.peer.receive(message);
        if (event == .block) _ = try self.assembler.accept(event.block);
        return event;
    }

    pub fn verified_bytes(self: Machine) ?[]const u8 {
        return self.assembler.verified_bytes();
    }

    pub fn index(self: Machine) u32 {
        return self.assembler.piece_info.index;
    }

    pub fn verified(self: Machine) bool {
        return self.assembler.verified;
    }
};

const data_bytes_max = wire.block_bytes_max * 9 + 3;
const Fixture = struct {
    source: [data_bytes_max]u8 = undefined,
    output: [data_bytes_max]u8 = undefined,
    received: [10]bool = undefined,
    available: [1]u8 = undefined,
    pending: [requests_max]?state.Pending = undefined,
    assembler: piece.Assembler = undefined,
    peer: state.Peer = undefined,

    fn init(self: *Fixture, length: u32) !Machine {
        for (self.source[0..length], 0..) |*byte, index| byte.* = @intCast(index % 251);
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(self.source[0..length], &hash, .{});
        self.assembler = try piece.Assembler.init(.{
            .index = 0,
            .length_bytes = length,
            .hash = hash,
        }, &self.output, &self.received);
        self.peer = try state.Peer.init(.{
            .piece_count = 1,
            .piece_length_bytes = length,
            .last_piece_length_bytes = length,
        }, &self.available, &self.pending);
        _ = try self.peer.receive(.{ .bitfield = "\x80" });
        _ = try self.peer.receive(.unchoke);
        self.peer.local_interested = true;
        return Machine.init_from_parts(&self.peer, &self.assembler);
    }

    fn respond(self: *Fixture, machine: Machine, request: wire.Request) !state.Event {
        return machine.receive(.{ .piece = .{
            .piece_index = request.piece_index,
            .begin_bytes = request.begin_bytes,
            .block = self.source[request.begin_bytes..][0..request.length_bytes],
        } });
    }
};

fn fixture_create() !*Fixture {
    return std.testing.allocator.create(Fixture);
}

const test_timing: state.Timing = .{ .now_ms = 10, .timeout_ms = 1000 };

test "fast extension: download pipeline requests allowed pieces through choke and retries reject" {
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const machine = try fixture.init(wire.block_bytes_max + 3);
    fixture.peer = try state.Peer.init(fixture.peer.layout, &fixture.available, &fixture.pending);
    var reserved: [8]u8 = @splat(0);
    reserved[7] = 0x04;
    try fixture.peer.negotiate_fast(.{ .local = reserved, .remote = reserved });
    fixture.peer.local_interested = true;
    _ = try machine.receive(.have_all);
    var requests: [requests_max]wire.Request = undefined;
    try std.testing.expectEqual(@as(usize, 0), (try machine.reserve(test_timing, &requests)).len);
    _ = try machine.receive(.{ .allowed_fast = 0 });
    try std.testing.expectEqual(@as(usize, 2), (try machine.reserve(test_timing, &requests)).len);
    const rejected = requests[0];
    const cancelled = requests[1];
    _ = try machine.receive(.choke);
    try std.testing.expect(fixture.peer.cancel_request(cancelled));
    const event = try machine.receive(.{ .reject_request = rejected });
    try std.testing.expectEqualDeep(rejected, event.request_rejected);
    const retry = try machine.reserve(test_timing, &requests);
    try std.testing.expectEqual(@as(usize, 1), retry.len);
    try std.testing.expectEqualDeep(rejected, retry[0]);
    _ = try fixture.respond(machine, cancelled);
    _ = try fixture.respond(machine, rejected);
    try std.testing.expect(machine.verified());
    try std.testing.expectEqualSlices(
        u8,
        fixture.source[0 .. wire.block_bytes_max + 3],
        machine.verified_bytes().?,
    );
}

test "download machine: pipeline eight reserves refills and verifies reordered exact bytes" {
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const machine = try fixture.init(data_bytes_max);
    var output: [requests_max]wire.Request = undefined;
    try std.testing.expectEqual(@as(usize, 8), (try machine.reserve(test_timing, &output)).len);
    try std.testing.expectEqual(@as(usize, 0), (try machine.reserve(test_timing, &output)).len);
    const seventh = fixture.pending[7].?.request;
    try std.testing.expect((try fixture.respond(machine, seventh)) == .block);
    try std.testing.expect((try fixture.respond(machine, seventh)) == .ignored_block);
    const refill = try machine.reserve(test_timing, &output);
    try std.testing.expectEqual(@as(usize, 1), refill.len);
    try std.testing.expectEqual(@as(u32, wire.block_bytes_max * 8), refill[0].begin_bytes);
    _ = try fixture.respond(machine, fixture.pending[6].?.request);
    const final = try machine.reserve(test_timing, &output);
    try std.testing.expectEqual(@as(usize, 1), final.len);
    try std.testing.expectEqual(@as(u32, 3), final[0].length_bytes);
    for (0..requests_max) |offset| {
        const slot = requests_max - offset - 1;
        _ = try fixture.respond(machine, fixture.pending[slot].?.request);
    }
    try std.testing.expect(machine.verified());
    try std.testing.expectEqual(@as(u32, 0), machine.index());
    try std.testing.expectEqualSlices(u8, &fixture.source, machine.verified_bytes().?);
    try std.testing.expectEqual(@as(usize, 0), (try machine.reserve(test_timing, &output)).len);
}

test "download machine: choke retains accepted blocks and ignores stale or unsolicited data" {
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const machine = try fixture.init(wire.block_bytes_max * 3 + 7);
    const first = try fixture.assembler.request(0);
    try std.testing.expect((try fixture.respond(machine, first)) == .ignored_block);
    try std.testing.expectEqual(@as(u32, 0), fixture.assembler.received_count);
    var output: [requests_max]wire.Request = undefined;
    _ = try machine.reserve(test_timing, &output);
    _ = try fixture.respond(machine, fixture.pending[2].?.request);
    try std.testing.expect((try machine.receive(.choke)) == .choked);
    try std.testing.expect((try fixture.respond(machine, first)) == .ignored_block);
    try std.testing.expectEqual(@as(usize, 0), (try machine.reserve(test_timing, &output)).len);
    _ = try machine.receive(.unchoke);
    try std.testing.expectEqual(@as(usize, 3), (try machine.reserve(test_timing, &output)).len);
    for (fixture.pending) |slot| if (slot) |entry| {
        try std.testing.expect(entry.request.begin_bytes != wire.block_bytes_max * 2);
        _ = try fixture.respond(machine, entry.request);
    };
    try std.testing.expect(machine.verified());
    try std.testing.expectEqualSlices(
        u8,
        fixture.source[0 .. wire.block_bytes_max * 3 + 7],
        machine.verified_bytes().?,
    );
}

test "download machine: hash failure clears receipt and retries before exposing bytes" {
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const machine = try fixture.init(3);
    var output: [requests_max]wire.Request = undefined;
    _ = try machine.reserve(test_timing, &output);
    try std.testing.expectError(error.HashMismatch, machine.receive(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = "bad",
    } }));
    try std.testing.expect(machine.verified_bytes() == null);
    try std.testing.expectEqual(@as(u32, 0), fixture.assembler.received_count);
    try std.testing.expectEqual(@as(usize, 1), (try machine.reserve(test_timing, &output)).len);
    _ = try fixture.respond(machine, output[0]);
    try std.testing.expectEqualSlices(u8, fixture.source[0..3], machine.verified_bytes().?);
}

test "download machine: timing validation and saturation are explicit and bounded" {
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const machine = try fixture.init(data_bytes_max);
    var output: [requests_max]wire.Request = undefined;
    try std.testing.expectError(error.InvalidTimeout, machine.reserve(.{
        .now_ms = 10,
        .timeout_ms = 0,
    }, &output));
    try std.testing.expectError(error.TimeOverflow, machine.reserve(.{
        .now_ms = std.math.maxInt(u64),
        .timeout_ms = 1,
    }, &output));
    try std.testing.expectEqual(@as(u64, 0), fixture.peer.clock_ms);
    _ = try machine.reserve(test_timing, &output);
    const before = fixture.pending;
    try std.testing.expectError(error.ClockWentBackwards, machine.reserve(.{
        .now_ms = 9,
        .timeout_ms = 1,
    }, &output));
    try std.testing.expectEqualDeep(before, fixture.pending);
    try std.testing.expectError(error.Timeout, machine.reserve(.{
        .now_ms = 1010,
        .timeout_ms = 1,
    }, &output));
    for (fixture.pending) |slot| try std.testing.expect(slot == null);
    var oversized: [requests_max + 1]?state.Pending = @splat(null);
    fixture.peer.pending = &oversized;
    try std.testing.expectError(
        error.RequestsFull,
        Machine.init_from_parts(&fixture.peer, &fixture.assembler),
    );
    fixture.peer.pending = &.{};
    try std.testing.expectError(
        error.BufferTooSmall,
        Machine.init_from_parts(&fixture.peer, &fixture.assembler),
    );
}

test "download machine: segmented wire input preserves pending until a complete decoded frame" {
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const machine = try fixture.init(3);
    var output: [requests_max]wire.Request = undefined;
    _ = try machine.reserve(test_timing, &output);
    var bytes: [32]u8 = undefined;
    const frame = try wire.encode(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = fixture.source[0..3],
    } }, fixture.peer.layout, &bytes);
    for (0..frame.len) |length| {
        try std.testing.expectError(
            error.UnexpectedEof,
            wire.decode(frame[0..length], fixture.peer.layout),
        );
        try std.testing.expectEqual(@as(u32, 0), fixture.assembler.received_count);
        try std.testing.expect(fixture.pending[0] != null);
    }
    const message = (try wire.decode(frame, fixture.peer.layout)).message;
    try std.testing.expect((try machine.receive(message)) == .block);
    try std.testing.expect(machine.verified());
}

test "download machine: constructor rejects mismatched capacities and unverified completion flags" {
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    _ = try fixture.init(3);
    fixture.peer.layout.piece_count = pieces_max + 1;
    try std.testing.expectError(
        error.TooManyPieces,
        Machine.init_from_parts(&fixture.peer, &fixture.assembler),
    );
    fixture.peer.layout.piece_count = 1;
    fixture.peer.layout.piece_length_bytes = piece_bytes_max + 1;
    try std.testing.expectError(
        error.PieceTooLarge,
        Machine.init_from_parts(&fixture.peer, &fixture.assembler),
    );
    fixture.peer.layout.piece_length_bytes = 3;
    fixture.assembler.received_count = 1;
    try std.testing.expectError(
        error.InvalidMetadata,
        Machine.init_from_parts(&fixture.peer, &fixture.assembler),
    );
    fixture.received[0] = true;
    fixture.assembler.verified = true;
    @memcpy(fixture.output[0..3], "bad");
    try std.testing.expectError(
        error.HashMismatch,
        Machine.init_from_parts(&fixture.peer, &fixture.assembler),
    );
    try std.testing.expectEqual(@as(usize, @sizeOf(usize) * 2), @sizeOf(Machine));
}

test "download machine: reinitializing an assembler reuses buffers across a short final piece" {
    var bytes: [3]u8 = undefined;
    var received: [1]bool = undefined;
    var available: [1]u8 = undefined;
    var pending: [requests_max]?state.Pending = undefined;
    var peer = try state.Peer.init(.{
        .piece_count = 2,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 2,
    }, &available, &pending);
    _ = try peer.receive(.{ .bitfield = "\xc0" });
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
    var assembler: piece.Assembler = undefined;
    for ([_][]const u8{ "abc", "de" }, 0..) |source, index| {
        var hash: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(source, &hash, .{});
        assembler = try piece.Assembler.init(.{
            .index = @intCast(index),
            .length_bytes = @intCast(source.len),
            .hash = hash,
        }, &bytes, &received);
        const machine = try Machine.init_from_parts(&peer, &assembler);
        var output: [requests_max]wire.Request = undefined;
        try std.testing.expectEqual(@as(usize, 1), (try machine.reserve(test_timing, &output)).len);
        _ = try machine.receive(.{ .piece = .{
            .piece_index = @intCast(index),
            .begin_bytes = 0,
            .block = source,
        } });
        try std.testing.expectEqualSlices(u8, source, machine.verified_bytes().?);
        try std.testing.expectEqual(
            @intFromPtr(&bytes),
            @intFromPtr(machine.verified_bytes().?.ptr),
        );
    }
}

test "download machine: unnegotiated reject frames cannot alter pending requests" {
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const machine = try fixture.init(3);
    var output: [requests_max]wire.Request = undefined;
    _ = try machine.reserve(test_timing, &output);
    const before = fixture.pending;
    var frame: [17]u8 = @splat(0);
    std.mem.writeInt(u32, frame[0..4], 13, .big);
    frame[4] = 16;
    try std.testing.expectError(
        error.UnexpectedFastExtension,
        wire.decode(&frame, fixture.peer.layout),
    );
    try std.testing.expectError(error.InvalidBlockRange, wire.decode_with_options(
        &frame,
        fixture.peer.layout,
        .{ .fast_enabled = true },
    ));
    std.mem.writeInt(u32, frame[13..17], 3, .big);
    const decoded = try wire.decode_with_options(
        &frame,
        fixture.peer.layout,
        .{ .fast_enabled = true },
    );
    try std.testing.expectError(error.UnexpectedFastExtension, machine.receive(decoded.message));
    try std.testing.expectEqualDeep(before, fixture.pending);
    try std.testing.expect(!machine.verified());
}

test "download machine: bounded control and reordered data fuzz reaches verified bytes" {
    try std.testing.fuzz({}, fuzz_machine, .{});
}

fn fuzz_machine(_: void, smith: *std.testing.Smith) !void {
    const fixture = try fixture_create();
    defer std.testing.allocator.destroy(fixture);
    const length: u32 = @intCast(smith.index(data_bytes_max) + 1);
    const machine = try fixture.init(length);
    var output: [requests_max]wire.Request = undefined;
    for (0..64) |_| {
        if (machine.verified()) break;
        if (smith.value(bool)) {
            _ = try machine.receive(.choke);
            _ = try machine.receive(.unchoke);
        }
        _ = try machine.reserve(test_timing, &output);
        const slot = smith.index(requests_max);
        if (fixture.pending[slot]) |entry| {
            _ = try fixture.respond(machine, entry.request);
            if (smith.value(bool)) {
                const duplicate = try fixture.respond(machine, entry.request);
                try std.testing.expect(duplicate == .ignored_block);
            }
        }
    }
    for (0..10) |_| {
        if (machine.verified()) break;
        const requests = try machine.reserve(test_timing, &output);
        _ = requests;
        for (fixture.pending) |slot| if (slot) |entry| {
            _ = try fixture.respond(machine, entry.request);
        };
    }
    try std.testing.expect(machine.verified());
    try std.testing.expectEqualSlices(u8, fixture.source[0..length], machine.verified_bytes().?);
}
