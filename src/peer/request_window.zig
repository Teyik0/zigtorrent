const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const state = @import("state.zig");
const piece = @import("../torrent/piece.zig");
const wire = @import("message.zig");
const rates = @import("../session/transfer_rates.zig");
const Block = @import("../torrent/block_picker.zig").Block;

pub const requests_max = 8;
pub const requests_per_send_max = 64;
pub const queue_depth_max = 2048;
pub const queue_depth_default = 2000;
pub const queue_depth_unannounced_max = 500;
pub const queue_depth_shallow_max = 64;
pub const queue_depth_initial = 32;
pub const queue_depth_min = 2;
pub const request_queue_time_ms_default = 3000;
pub const deep_queue_time_ms_max = 500;
const drain_timeouts_max = 10;

pub const QueueDepth = struct {
    download_rate_bytes_s: ?u64,
    latest_rate_bytes_s: ?u64 = null,
    received_bytes: u64 = 0,
    request_queue_time_ms: u32 = request_queue_time_ms_default,
    block_bytes: u32 = wire.block_bytes_max,
    depth_initial: u32 = queue_depth_initial,
    depth_max: u32 = queue_depth_max,
};

pub fn queue_depth(options: QueueDepth) error{InvalidRequestQueue}!u32 {
    if (options.block_bytes == 0 or options.request_queue_time_ms == 0) {
        return error.InvalidRequestQueue;
    }
    if (options.depth_max < queue_depth_min or options.depth_max > queue_depth_max) {
        return error.InvalidRequestQueue;
    }
    const rate = options.download_rate_bytes_s orelse {
        const ramp = options.received_bytes / options.block_bytes +| options.depth_initial;
        return @intCast(std.math.clamp(ramp, queue_depth_min, options.depth_max));
    };
    const latest_rate = options.latest_rate_bytes_s orelse rate;
    const time_ms = options.request_queue_time_ms;
    const shallow = @min(
        rate *| time_ms / 1000 / options.block_bytes,
        queue_depth_shallow_max,
    );
    const deep_time_ms = @min(time_ms, deep_queue_time_ms_max);
    const deep = latest_rate *| deep_time_ms / 1000 / options.block_bytes;
    return @intCast(std.math.clamp(@max(shallow, deep), queue_depth_min, options.depth_max));
}

pub fn drainable_blocks(rate_bytes_s: ?u64, timeout_ms: u32) u32 {
    const rate = rate_bytes_s orelse return queue_depth_max;
    const bytes_len = rate *| timeout_ms *| drain_timeouts_max / std.time.ms_per_s;
    const blocks = bytes_len / wire.block_bytes_max;
    return @intCast(std.math.clamp(blocks, queue_depth_initial, queue_depth_max));
}

pub fn resize_pending(
    storage: []?state.Pending,
    current_len: usize,
    depth: u32,
) error{InvalidRequestQueue}![]?state.Pending {
    if (current_len > storage.len or depth > storage.len or storage.len > queue_depth_max) {
        return error.InvalidRequestQueue;
    }
    if (depth == current_len) return storage[0..current_len];
    var live: usize = 0;
    for (storage[0..current_len], 0..) |*slot, index| {
        if (slot.* == null) continue;
        if (live != index) storage[live] = slot.*;
        live += 1;
    }
    const length = @max(live, depth);
    @memset(storage[live..@max(length, current_len)], null);
    return storage[0..length];
}

pub fn next(peer: *const state.Peer, assembler: *const piece.Assembler) !?wire.Request {
    if (peer.pending.len > queue_depth_max) return error.RequestsFull;
    var available = false;
    for (peer.pending) |pending| {
        if (pending == null) available = true;
    }
    if (!available) return null;
    for (assembler.received, 0..) |received, index| {
        if (received) continue;
        const request = try assembler.request(@intCast(index));
        if (!contains(peer.pending, request)) return request;
    }
    return null;
}

pub fn reserve(
    peer: *state.Peer,
    assembler: *const piece.Assembler,
    timing: state.Timing,
    output: []wire.Request,
) ![]const wire.Request {
    var gate: rates.Gate = .{};
    return reserve_limited(peer, assembler, timing, output, &gate);
}

pub fn reserve_limited(
    peer: *state.Peer,
    assembler: *const piece.Assembler,
    timing: state.Timing,
    output: []wire.Request,
    gate: *rates.Gate,
) ![]const wire.Request {
    if (peer.pending.len > queue_depth_max) return error.RequestsFull;
    if (try peer.expire(timing.now_ms) != 0) return error.Timeout;
    var count: usize = 0;
    for (output[0..@min(output.len, requests_max)]) |*entry| {
        const request = (try next(peer, assembler)) orelse break;
        if (!try start_limited(peer, request, timing, gate)) break;
        entry.* = request;
        count += 1;
    }
    return output[0..count];
}

pub fn next_excluding(
    peer: *const state.Peer,
    assembler: *const piece.Assembler,
    excluded: u64,
) !?wire.Request {
    if (!has_free_slot(peer)) return null;
    var fallback: ?wire.Request = null;
    for (assembler.received, 0..) |received, index| {
        if (received) continue;
        const request = try assembler.request(@intCast(index));
        if (contains(peer.pending, request)) continue;
        if (index >= 64 or excluded & (@as(u64, 1) << @intCast(index)) == 0) return request;
        if (fallback == null) fallback = request;
    }
    return fallback;
}

pub fn reserve_excluding(
    peer: *state.Peer,
    assembler: *const piece.Assembler,
    timing: state.Timing,
    output: []wire.Request,
    options: struct { gate: *rates.Gate, excluded: u64 },
) ![]const wire.Request {
    if (peer.pending.len > queue_depth_max) return error.RequestsFull;
    if (try peer.expire(timing.now_ms) != 0) return error.Timeout;
    var count: usize = 0;
    for (output[0..@min(output.len, requests_max)]) |*entry| {
        const request = (try next_excluding(peer, assembler, options.excluded)) orelse break;
        if (!try start_limited(peer, request, timing, options.gate)) break;
        entry.* = request;
        count += 1;
    }
    return output[0..count];
}

pub const MaskRequest = struct {
    info: piece.Info,
    wanted: u64,
    limit: usize,
    gate: *rates.Gate,
};

pub fn reserve_mask_reverse(
    peer: *state.Peer,
    options: MaskRequest,
    timing: state.Timing,
    output: []wire.Request,
) ![]const wire.Request {
    if (peer.pending.len > queue_depth_max) return error.RequestsFull;
    if (try peer.expire(timing.now_ms) != 0) return error.Timeout;
    const blocks = piece.block_count(options.info.length_bytes);
    if (blocks == 0 or blocks > 64) return error.InvalidBlock;
    var count: usize = 0;
    const capacity = @min(output.len, requests_max, options.limit);
    var offset: u32 = blocks;
    while (offset > 0 and count < capacity) {
        offset -= 1;
        if (options.wanted & (@as(u64, 1) << @intCast(offset)) == 0) continue;
        if (!has_free_slot(peer)) break;
        const begin = offset * wire.block_bytes_max;
        const request: wire.Request = .{
            .piece_index = options.info.index,
            .begin_bytes = begin,
            .length_bytes = @min(wire.block_bytes_max, options.info.length_bytes - begin),
        };
        if (contains(peer.pending, request)) continue;
        if (!try start_limited(peer, request, timing, options.gate)) break;
        output[count] = request;
        count += 1;
    }
    return output[0..count];
}

pub fn pending_mask(peer: *const state.Peer, piece_index: u32) u64 {
    var mask: u64 = 0;
    for (peer.pending) |slot| {
        const pending = slot orelse continue;
        if (pending.request.piece_index != piece_index) continue;
        const index = pending.request.begin_bytes / wire.block_bytes_max;
        if (index < 64) mask |= @as(u64, 1) << @intCast(index);
    }
    return mask;
}

pub fn reserve_stage(
    peer: *state.Peer,
    stage: anytype,
    cursor: *u32,
    timing: state.Timing,
    output: []wire.Request,
) ![]const wire.Request {
    var gate: rates.Gate = .{};
    return reserve_stage_limited(peer, stage, cursor, timing, output, &gate);
}

pub fn reserve_stage_limited(
    peer: *state.Peer,
    stage: anytype,
    cursor: *u32,
    timing: state.Timing,
    output: []wire.Request,
    gate: *rates.Gate,
) ![]const wire.Request {
    if (peer.pending.len > queue_depth_max) return error.RequestsFull;
    if (try peer.expire(timing.now_ms) != 0) return error.Timeout;
    if (!peer.can_request_piece(stage.expected.piece_index)) return output[0..0];
    const blocks = stage.block_count();
    if (blocks == 0 or blocks > 4096) return error.InvalidMetadata;
    var count: usize = 0;
    for (output[0..@min(output.len, requests_max)]) |*entry| {
        if (!has_free_slot(peer)) break;
        var found = false;
        for (0..blocks) |_| {
            const index = cursor.* % blocks;
            cursor.* = (index + 1) % blocks;
            if (try stage.has_block(index)) continue;
            const request = try stage.request(index);
            if (contains(peer.pending, request)) continue;
            const admitted = start_limited(peer, request, timing, gate) catch |err| {
                if (err == error.RequestsFull) return output[0..count];
                return err;
            };
            if (!admitted) return output[0..count];
            entry.* = request;
            count += 1;
            found = true;
            break;
        }
        if (!found) break;
    }
    return output[0..count];
}

pub fn start_limited(
    peer: *state.Peer,
    request: wire.Request,
    timing: state.Timing,
    gate: *rates.Gate,
) !bool {
    if (contains(peer.pending, request)) return error.DuplicateRequest;
    return start_distinct_limited(peer, request, timing, gate);
}

pub const Duplicates = std.StaticBitSet(queue_depth_max);

pub fn duplicates_of(pending: []const ?state.Pending, blocks: []const Block) Duplicates {
    std.debug.assert(blocks.len <= queue_depth_max);
    var found: Duplicates = .empty;
    var first: usize = 0;
    while (first < blocks.len) {
        const run = block_run(blocks[first..]);
        const begin = blocks[first].block_index;
        for (pending) |slot| {
            const entry = slot orelse continue;
            if (entry.request.piece_index != blocks[first].piece_index) continue;
            const offset = entry.request.begin_bytes / wire.block_bytes_max -% begin;
            if (offset < run) found.set(first + offset);
        }
        first += run;
    }
    return found;
}

fn block_run(blocks: []const Block) usize {
    var count: usize = 1;
    while (count < blocks.len) : (count += 1) {
        if (blocks[count].piece_index != blocks[0].piece_index) break;
        if (blocks[count].block_index != blocks[0].block_index + count) break;
    }
    return count;
}

pub fn start_distinct_limited(
    peer: *state.Peer,
    request: wire.Request,
    timing: state.Timing,
    gate: *rates.Gate,
) !bool {
    try peer.start_distinct(request, timing);
    var admitted = false;
    defer if (!admitted) {
        _ = peer.remove_request(request);
    };
    admitted = try gate.admit(request.length_bytes);
    return admitted;
}

fn has_free_slot(peer: *const state.Peer) bool {
    for (peer.pending) |slot| if (slot == null) return true;
    return false;
}

fn contains(pending: []const ?state.Pending, request: wire.Request) bool {
    for (pending) |slot| {
        if (slot) |value| {
            if (value.request.piece_index == request.piece_index and
                value.request.begin_bytes == request.begin_bytes and
                value.request.length_bytes == request.length_bytes) return true;
        }
    }
    return false;
}

const source_bytes_max = wire.block_bytes_max * 9 + 3;

const Fixture = struct {
    source: [source_bytes_max]u8 = undefined,
    output: [source_bytes_max]u8 = undefined,
    received: [10]bool = undefined,
    available: [1]u8 = undefined,
    pending: [requests_max]?state.Pending = undefined,
    assembler: piece.Assembler = undefined,
    peer: state.Peer = undefined,

    fn init(self: *Fixture, length: u32) !void {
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
    }

    fn fill(self: *Fixture) !u32 {
        var count: u32 = 0;
        for (0..requests_max) |_| {
            const request = (try next(&self.peer, &self.assembler)) orelse break;
            try self.peer.start_request(request, .{ .now_ms = 0, .timeout_ms = 1000 });
            count += 1;
        }
        return count;
    }

    fn respond(self: *Fixture, request: wire.Request) !state.Event {
        const message = wire.Piece{
            .piece_index = request.piece_index,
            .begin_bytes = request.begin_bytes,
            .block = self.source[request.begin_bytes..][0..request.length_bytes],
        };
        const event = try self.peer.receive(.{ .piece = message });
        if (event == .block) _ = try self.assembler.accept(event.block);
        return event;
    }
};

fn fixture_create(length: u32) !*Fixture {
    const fixture = try std.testing.allocator.create(Fixture);
    errdefer std.testing.allocator.destroy(fixture);
    try fixture.init(length);
    return fixture;
}

test "request window: only a queue the peer can drain soon keeps its deadlines" {
    try std.testing.expectEqual(queue_depth_max, drainable_blocks(null, 3000));
    try std.testing.expectEqual(queue_depth_initial, drainable_blocks(5461, 3000));
    try std.testing.expectEqual(@as(u32, 192), drainable_blocks(1 << 20, 300));
    try std.testing.expectEqual(queue_depth_max, drainable_blocks(std.math.maxInt(u64), 3000));
}

test "request window: eight requests bound admission and refill without duplicates" {
    const fixture = try fixture_create(source_bytes_max);
    defer std.testing.allocator.destroy(fixture);
    try std.testing.expectEqual(@as(u32, 8), try fixture.fill());
    try std.testing.expect((try next(&fixture.peer, &fixture.assembler)) == null);
    const seventh = fixture.pending[7].?.request;
    try std.testing.expect((try fixture.respond(seventh)) == .block);
    try std.testing.expect((try fixture.respond(seventh)) == .ignored_block);
    const replacement = (try next(&fixture.peer, &fixture.assembler)).?;
    try std.testing.expectEqual(@as(u32, wire.block_bytes_max * 8), replacement.begin_bytes);
    try std.testing.expectEqual(@as(u32, 1), try fixture.fill());
    const sixth = fixture.pending[6].?.request;
    _ = try fixture.respond(sixth);
    const final = (try next(&fixture.peer, &fixture.assembler)).?;
    try std.testing.expectEqual(@as(u32, 3), final.length_bytes);
    try std.testing.expectEqual(@as(u32, 1), try fixture.fill());
    for (0..requests_max) |offset| {
        const slot = requests_max - offset - 1;
        _ = try fixture.respond(fixture.pending[slot].?.request);
    }
    try std.testing.expectEqualSlices(u8, &fixture.source, fixture.assembler.verified_bytes().?);
    try std.testing.expect((try next(&fixture.peer, &fixture.assembler)) == null);
}

test "request window: choke releases pending holes while keeping verified blocks" {
    const fixture = try fixture_create(wire.block_bytes_max * 3 + 7);
    defer std.testing.allocator.destroy(fixture);
    _ = try fixture.fill();
    _ = try fixture.respond(fixture.pending[2].?.request);
    const stale = fixture.pending[0].?.request;
    _ = try fixture.peer.receive(.choke);
    try std.testing.expect((try fixture.respond(stale)) == .ignored_block);
    _ = try fixture.peer.receive(.unchoke);
    try std.testing.expectEqual(@as(u32, 3), try fixture.fill());
    for (fixture.pending) |slot| {
        if (slot) |pending| {
            try std.testing.expect(pending.request.begin_bytes != wire.block_bytes_max * 2);
            _ = try fixture.respond(pending.request);
        }
    }
    try std.testing.expect(fixture.assembler.verified);
}

test "request window: capacity and exact request identity do not mutate caller state" {
    const fixture = try fixture_create(wire.block_bytes_max + 1);
    defer std.testing.allocator.destroy(fixture);
    var oversized: [queue_depth_max + 1]?state.Pending = @splat(null);
    fixture.peer.pending = &oversized;
    try std.testing.expectError(error.RequestsFull, next(&fixture.peer, &fixture.assembler));
    fixture.peer.pending = &fixture.pending;
    fixture.pending[0] = .{
        .request = .{ .piece_index = 1, .begin_bytes = 0, .length_bytes = wire.block_bytes_max },
        .deadline_ms = 1,
    };
    try std.testing.expectEqual(
        @as(u32, 0),
        (try next(&fixture.peer, &fixture.assembler)).?.begin_bytes,
    );
    fixture.pending[0].?.request.piece_index = 0;
    fixture.pending[0].?.request.length_bytes = 1;
    try std.testing.expectEqual(
        @as(u32, 0),
        (try next(&fixture.peer, &fixture.assembler)).?.begin_bytes,
    );
    fixture.peer.pending = &.{};
    try std.testing.expect((try next(&fixture.peer, &fixture.assembler)) == null);
}

test "request window: bounded fuzz preserves progress across choke and reordered responses" {
    try std.testing.fuzz({}, fuzz_window, .{});
}

fn fuzz_window(_: void, smith: *std.testing.Smith) !void {
    const length: u32 = @intCast(smith.index(source_bytes_max) + 1);
    const fixture = try fixture_create(length);
    defer std.testing.allocator.destroy(fixture);
    for (0..64) |_| {
        if (fixture.assembler.verified) break;
        if (smith.value(bool)) {
            _ = try fixture.peer.receive(.choke);
            _ = try fixture.peer.receive(.unchoke);
        }
        _ = try fixture.fill();
        const selected = smith.index(requests_max);
        if (fixture.pending[selected]) |pending| {
            const count = fixture.assembler.received_count;
            try std.testing.expect(!fixture.received[
                pending.request.begin_bytes / wire.block_bytes_max
            ]);
            try std.testing.expect((try fixture.respond(pending.request)) == .block);
            try std.testing.expectEqual(count + 1, fixture.assembler.received_count);
            try std.testing.expect((try fixture.respond(pending.request)) == .ignored_block);
        }
    }
    if (fixture.assembler.verified) {
        try std.testing.expectEqualSlices(u8, fixture.source[0..length], fixture.output[0..length]);
    }
}

test "request window: reservation respects caller output and remaining peer capacity" {
    const fixture = try fixture_create(source_bytes_max);
    defer std.testing.allocator.destroy(fixture);
    var output: [requests_max + 1]wire.Request = undefined;
    const timing = state.Timing{ .now_ms = 0, .timeout_ms = 1000 };
    try std.testing.expectEqual(@as(usize, 0), (try reserve(
        &fixture.peer,
        &fixture.assembler,
        timing,
        output[0..0],
    )).len);
    const first = try reserve(&fixture.peer, &fixture.assembler, timing, output[0..2]);
    try std.testing.expectEqual(@as(usize, 2), first.len);
    try std.testing.expectEqual(@as(u32, 0), first[0].begin_bytes);
    try std.testing.expectEqual(@as(u32, wire.block_bytes_max), first[1].begin_bytes);
    try std.testing.expectEqual(@as(usize, 6), (try reserve(
        &fixture.peer,
        &fixture.assembler,
        timing,
        &output,
    )).len);
    try std.testing.expectEqual(@as(usize, 0), (try reserve(
        &fixture.peer,
        &fixture.assembler,
        timing,
        &output,
    )).len);
    _ = try fixture.peer.receive(.choke);
    try std.testing.expectError(error.PeerChoking, reserve(
        &fixture.peer,
        &fixture.assembler,
        timing,
        &output,
    ));
    for (fixture.pending) |pending| try std.testing.expect(pending == null);
    _ = try fixture.peer.receive(.unchoke);
    try std.testing.expectEqual(@as(usize, 8), (try reserve(
        &fixture.peer,
        &fixture.assembler,
        timing,
        &output,
    )).len);
}

test "request window: virtual deadline expires eight requests without reissuing" {
    const fixture = try fixture_create(source_bytes_max);
    defer std.testing.allocator.destroy(fixture);
    var output: [requests_max]wire.Request = undefined;
    const first = try reserve(&fixture.peer, &fixture.assembler, .{
        .now_ms = 0,
        .timeout_ms = 1000,
    }, &output);
    try std.testing.expectEqual(@as(usize, 8), first.len);
    const previous = output;
    try std.testing.expectEqual(@as(usize, 0), (try reserve(
        &fixture.peer,
        &fixture.assembler,
        .{ .now_ms = 999, .timeout_ms = 1000 },
        &output,
    )).len);
    try std.testing.expectError(error.Timeout, reserve(
        &fixture.peer,
        &fixture.assembler,
        .{ .now_ms = 1000, .timeout_ms = 1000 },
        &output,
    ));
    try std.testing.expectEqualDeep(previous, output);
    for (fixture.pending) |pending| try std.testing.expect(pending == null);
    try std.testing.expectEqual(@as(u32, 0), fixture.assembler.received_count);
}

test "request window: expired older requests stop a partly refreshed window" {
    const fixture = try fixture_create(source_bytes_max);
    defer std.testing.allocator.destroy(fixture);
    var output: [requests_max]wire.Request = undefined;
    _ = try reserve(&fixture.peer, &fixture.assembler, .{
        .now_ms = 0,
        .timeout_ms = 1000,
    }, &output);
    _ = try fixture.respond(output[6]);
    _ = try fixture.respond(output[7]);
    try std.testing.expectEqual(@as(usize, 2), (try reserve(
        &fixture.peer,
        &fixture.assembler,
        .{ .now_ms = 500, .timeout_ms = 1000 },
        &output,
    )).len);
    const previous = output;
    try std.testing.expectError(error.Timeout, reserve(
        &fixture.peer,
        &fixture.assembler,
        .{ .now_ms = 1000, .timeout_ms = 1000 },
        &output,
    ));
    try std.testing.expectEqualDeep(previous, output);
    var remaining: usize = 0;
    for (fixture.pending) |slot| {
        if (slot) |pending| {
            try std.testing.expect(pending.request.begin_bytes >= wire.block_bytes_max * 8);
            try std.testing.expectEqual(@as(u64, 1500), pending.deadline_ms);
            remaining += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), remaining);
    try std.testing.expectEqual(@as(u32, 2), fixture.assembler.received_count);
}

const TestStage = struct {
    expected: struct { piece_index: u32 } = .{ .piece_index = 0 },
    received: [10]bool = @splat(false),

    fn block_count(_: *const TestStage) u32 {
        return 10;
    }

    fn has_block(self: *const TestStage, index: u32) !bool {
        return self.received[index];
    }

    fn request(_: *const TestStage, index: u32) !wire.Request {
        return .{
            .piece_index = 0,
            .begin_bytes = index * wire.block_bytes_max,
            .length_bytes = wire.block_bytes_max,
        };
    }
};

test "request window: staged backpressure preserves cursor and refills out of order" {
    var stage: TestStage = .{};
    var available: [1]u8 = undefined;
    var pending: [requests_max]?state.Pending = undefined;
    var peer = try state.Peer.init(.{
        .piece_count = 1,
        .piece_length_bytes = 10 * wire.block_bytes_max,
        .last_piece_length_bytes = 10 * wire.block_bytes_max,
    }, &available, &pending);
    _ = try peer.receive(.{ .bitfield = "\x80" });
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
    var cursor: u32 = 0;
    var requests: [requests_max]wire.Request = undefined;
    const timing: state.Timing = .{ .now_ms = 0, .timeout_ms = 3000 };
    const filled = try reserve_stage(&peer, &stage, &cursor, timing, &requests);
    try std.testing.expectEqual(@as(usize, 8), filled.len);
    try std.testing.expectEqual(@as(u32, 8), cursor);
    const full = try reserve_stage(&peer, &stage, &cursor, timing, &requests);
    try std.testing.expectEqual(@as(usize, 0), full.len);
    try std.testing.expectEqual(@as(u32, 8), cursor);
    stage.received[7] = true;
    peer.pending[7] = null;
    const next_requests = try reserve_stage(&peer, &stage, &cursor, timing, &requests);
    try std.testing.expectEqual(@as(usize, 1), next_requests.len);
    try std.testing.expectEqual(@as(u32, 8 * wire.block_bytes_max), next_requests[0].begin_bytes);
    const expired = state.Timing{ .now_ms = 3000, .timeout_ms = 3000 };
    const expired_result = reserve_stage(&peer, &stage, &cursor, expired, &requests);
    try std.testing.expectError(error.Timeout, expired_result);
}

test "rate requests: denial and validation preserve pending slots and quota" {
    const io = testing_io;
    const fixture = try fixture_create(wire.block_bytes_max * 2);
    defer std.testing.allocator.destroy(fixture);
    var controller: rates.Controller = .{};
    try controller.configure(io, 0, .{ .download_limit_bytes_s = 0 });
    var gate: rates.Gate = .{ .io = io, .scope = .{ .controller = &controller, .index = 1 } };
    const timing: state.Timing = .{ .now_ms = 0, .timeout_ms = 1000 };
    var requests: [requests_max]wire.Request = undefined;
    try std.testing.expectEqual(
        @as(usize, 0),
        (try reserve_limited(&fixture.peer, &fixture.assembler, timing, &requests, &gate)).len,
    );
    try std.testing.expect(gate.idle(fixture.pending));
    try controller.configure(io, 0, .{ .download_limit_bytes_s = 1 });
    fixture.peer.local_interested = false;
    try std.testing.expectError(
        error.NotInterested,
        reserve_limited(&fixture.peer, &fixture.assembler, timing, &requests, &gate),
    );
    fixture.peer.local_interested = true;
    const reserved = try reserve_limited(
        &fixture.peer,
        &fixture.assembler,
        timing,
        &requests,
        &gate,
    );
    try std.testing.expectEqual(@as(usize, 1), reserved.len);
    try std.testing.expect(!gate.idle(fixture.pending));
    try std.testing.expect(gate.waiting);
    _ = try fixture.respond(reserved[0]);
    try std.testing.expect(gate.idle(fixture.pending));
    try controller.configure(io, 0, .{});
    try std.testing.expectEqual(
        @as(usize, 1),
        (try reserve_limited(&fixture.peer, &fixture.assembler, timing, &requests, &gate)).len,
    );
    try std.testing.expect(!gate.waiting);
}

test "rate requests: staged cursors and memory blocks share one global burst" {
    const io = testing_io;
    const fixture = try fixture_create(wire.block_bytes_max * 2);
    defer std.testing.allocator.destroy(fixture);
    var controller: rates.Controller = .{};
    try controller.configure(io, 0, .{ .download_limit_bytes_s = 1 });
    var gate: rates.Gate = .{ .io = io, .scope = .{ .controller = &controller, .index = 1 } };
    var stage: TestStage = .{};
    var available: [1]u8 = undefined;
    var pending: [requests_max]?state.Pending = undefined;
    var peer = try state.Peer.init(.{
        .piece_count = 1,
        .piece_length_bytes = 10 * wire.block_bytes_max,
        .last_piece_length_bytes = 10 * wire.block_bytes_max,
    }, &available, &pending);
    _ = try peer.receive(.{ .bitfield = "\x80" });
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
    var cursor: u32 = 0;
    var requests: [requests_max]wire.Request = undefined;
    const timing: state.Timing = .{ .now_ms = 0, .timeout_ms = 3000 };
    const reserved = try reserve_stage_limited(
        &peer,
        &stage,
        &cursor,
        timing,
        &requests,
        &gate,
    );
    try std.testing.expectEqual(@as(usize, 1), reserved.len);
    const sent = reserved[0];
    gate.scope.?.index = 2;
    try std.testing.expectEqual(
        @as(usize, 0),
        (try reserve_limited(&fixture.peer, &fixture.assembler, timing, &requests, &gate)).len,
    );
    try std.testing.expect(gate.idle(fixture.pending));
    try controller.configure(io, 0, .{});
    const next_requests = try reserve_stage_limited(
        &peer,
        &stage,
        &cursor,
        timing,
        &requests,
        &gate,
    );
    try std.testing.expectEqual(@as(usize, 7), next_requests.len);
    for (next_requests) |request| try std.testing.expect(request.begin_bytes != sent.begin_bytes);
}

test "request queue: depth follows rate times queue time over block size within bounds" {
    try std.testing.expectEqual(@as(u32, queue_depth_initial), try queue_depth(.{
        .download_rate_bytes_s = null,
    }));
    try std.testing.expectEqual(@as(u32, queue_depth_min), try queue_depth(.{
        .download_rate_bytes_s = 0,
    }));
    try std.testing.expectEqual(@as(u32, 18), try queue_depth(.{
        .download_rate_bytes_s = 100_000,
    }));
    try std.testing.expectEqual(@as(u32, queue_depth_max), try queue_depth(.{
        .download_rate_bytes_s = std.math.maxInt(u64),
    }));
    try std.testing.expectEqual(@as(u32, 12), try queue_depth(.{
        .download_rate_bytes_s = 1_000_000,
        .depth_max = 12,
    }));
    try std.testing.expectEqual(@as(u32, 36), try queue_depth(.{
        .download_rate_bytes_s = 100_000,
        .request_queue_time_ms = 6000,
    }));
    try std.testing.expectError(error.InvalidRequestQueue, queue_depth(.{
        .download_rate_bytes_s = 1,
        .block_bytes = 0,
    }));
    try std.testing.expectError(error.InvalidRequestQueue, queue_depth(.{
        .download_rate_bytes_s = 1,
        .depth_max = queue_depth_max + 1,
    }));
}

test "request queue: depth ramps with received bytes before the first measured second" {
    const received_bytes = 24 * wire.block_bytes_max;
    try std.testing.expectEqual(@as(u32, queue_depth_initial + 24), try queue_depth(.{
        .download_rate_bytes_s = null,
        .received_bytes = received_bytes,
    }));
    try std.testing.expectEqual(@as(u32, requests_max), try queue_depth(.{
        .download_rate_bytes_s = null,
        .received_bytes = received_bytes,
        .depth_max = requests_max,
    }));
    try std.testing.expectEqual(@as(u32, queue_depth_max), try queue_depth(.{
        .download_rate_bytes_s = null,
        .received_bytes = std.math.maxInt(u64),
    }));
}

test "request queue: beyond the shallow depth a peer queues at most half a second" {
    try std.testing.expectEqual(queue_depth_shallow_max, try queue_depth(.{
        .download_rate_bytes_s = 64 * 2 * wire.block_bytes_max,
    }));
    try std.testing.expectEqual(@as(u32, 100), try queue_depth(.{
        .download_rate_bytes_s = 100 * 2 * wire.block_bytes_max,
    }));
    try std.testing.expectEqual(@as(u32, 200), try queue_depth(.{
        .download_rate_bytes_s = 100 * 2 * wire.block_bytes_max,
        .latest_rate_bytes_s = 200 * 2 * wire.block_bytes_max,
    }));
    try std.testing.expectEqual(queue_depth_shallow_max, try queue_depth(.{
        .download_rate_bytes_s = 200 * 2 * wire.block_bytes_max,
        .latest_rate_bytes_s = 0,
    }));
    try std.testing.expectEqual(@as(u32, 20), try queue_depth(.{
        .download_rate_bytes_s = 200 * wire.block_bytes_max,
        .request_queue_time_ms = 100,
    }));
}

test "request queue: resizing compacts live requests and never drops one" {
    var storage: [queue_depth_max]?state.Pending = @splat(null);
    const pending = state.Pending{
        .request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 1 },
        .deadline_ms = 9,
    };
    storage[5] = pending;
    storage[7] = pending;
    storage[7].?.deadline_ms = 10;
    const shrunk = try resize_pending(&storage, 8, 1);
    try std.testing.expectEqual(@as(usize, 2), shrunk.len);
    try std.testing.expectEqual(@as(u64, 9), shrunk[0].?.deadline_ms);
    try std.testing.expectEqual(@as(u64, 10), shrunk[1].?.deadline_ms);
    for (storage[2..]) |slot| try std.testing.expect(slot == null);
    storage[40] = pending;
    const grown = try resize_pending(&storage, shrunk.len, 48);
    try std.testing.expectEqual(@as(usize, 48), grown.len);
    try std.testing.expect(grown[40] == null);
    try std.testing.expectError(
        error.InvalidRequestQueue,
        resize_pending(&storage, queue_depth_max + 1, 2),
    );
}

test "request queue: a deeper pending view lets one peer pipeline beyond eight requests" {
    const fixture = try fixture_create(source_bytes_max);
    defer std.testing.allocator.destroy(fixture);
    var storage: [queue_depth_max]?state.Pending = @splat(null);
    fixture.peer.pending = try resize_pending(&storage, 0, 10);
    var output: [requests_max]wire.Request = undefined;
    const timing = state.Timing{ .now_ms = 0, .timeout_ms = 1000 };
    const first = try reserve(&fixture.peer, &fixture.assembler, timing, &output);
    try std.testing.expectEqual(@as(usize, requests_max), first.len);
    const second = try reserve(&fixture.peer, &fixture.assembler, timing, &output);
    try std.testing.expectEqual(@as(usize, 2), second.len);
    try std.testing.expectEqual(@as(u32, 3), second[1].length_bytes);
    fixture.peer.pending = try resize_pending(&storage, fixture.peer.pending.len, 2);
    try std.testing.expectEqual(@as(usize, 10), fixture.peer.pending.len);
}

test "request window: owner skips helper blocks until only they remain" {
    const fixture = try fixture_create(wire.block_bytes_max * 4);
    defer std.testing.allocator.destroy(fixture);
    var gate: rates.Gate = .{};
    var output: [requests_max]wire.Request = undefined;
    const timing = state.Timing{ .now_ms = 0, .timeout_ms = 1000 };
    const first = try reserve_excluding(&fixture.peer, &fixture.assembler, timing, &output, .{
        .gate = &gate,
        .excluded = 0b1010,
    });
    try std.testing.expectEqual(@as(usize, 4), first.len);
    try std.testing.expectEqual(@as(u32, 0), first[0].begin_bytes);
    try std.testing.expectEqual(@as(u32, 2 * wire.block_bytes_max), first[1].begin_bytes);
    try std.testing.expectEqual(@as(u32, wire.block_bytes_max), first[2].begin_bytes);
    try std.testing.expectEqual(@as(u64, 0b1111), pending_mask(&fixture.peer, 0));
    try std.testing.expectEqual(@as(u64, 0), pending_mask(&fixture.peer, 1));
}

test "request window: helpers request wanted blocks from the end within a limit" {
    const fixture = try fixture_create(wire.block_bytes_max * 3 + 5);
    defer std.testing.allocator.destroy(fixture);
    var gate: rates.Gate = .{};
    var output: [requests_max]wire.Request = undefined;
    const timing = state.Timing{ .now_ms = 0, .timeout_ms = 1000 };
    const options: MaskRequest = .{
        .info = fixture.assembler.piece_info,
        .wanted = 0b1101,
        .limit = 2,
        .gate = &gate,
    };
    const reserved = try reserve_mask_reverse(&fixture.peer, options, timing, &output);
    try std.testing.expectEqual(@as(usize, 2), reserved.len);
    try std.testing.expectEqual(@as(u32, 3 * wire.block_bytes_max), reserved[0].begin_bytes);
    try std.testing.expectEqual(@as(u32, 5), reserved[0].length_bytes);
    try std.testing.expectEqual(@as(u32, 2 * wire.block_bytes_max), reserved[1].begin_bytes);
    var again = options;
    again.limit = 8;
    const rest = try reserve_mask_reverse(&fixture.peer, again, timing, &output);
    try std.testing.expectEqual(@as(usize, 1), rest.len);
    try std.testing.expectEqual(@as(u32, 0), rest[0].begin_bytes);
}

test "request window: a batch finds its blocks that already wait for an answer" {
    var pending: [4]?state.Pending = @splat(null);
    for ([_][2]u32{ .{ 1, 4 }, .{ 2, 0 }, .{ 3, 7 } }, pending[1..]) |entry, *slot| slot.* = .{
        .request = .{
            .piece_index = entry[0],
            .begin_bytes = entry[1] * wire.block_bytes_max,
            .length_bytes = wire.block_bytes_max,
        },
        .deadline_ms = 1,
    };
    const blocks = [_]Block{
        .{ .piece_index = 1, .block_index = 3 },
        .{ .piece_index = 1, .block_index = 4 },
        .{ .piece_index = 1, .block_index = 5 },
        .{ .piece_index = 2, .block_index = 1 },
        .{ .piece_index = 2, .block_index = 0 },
    };
    const found = duplicates_of(&pending, &blocks);
    try std.testing.expectEqual(@as(usize, 2), found.count());
    try std.testing.expect(found.isSet(1) and found.isSet(4));
}
