const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const stage_module = @import("../storage/piece_stage.zig");
const piece_module = @import("../torrent/piece.zig");
const state = @import("../peer/state.zig");
const wire = @import("../peer/message.zig");
const window = @import("../peer/request_window.zig");
const deadlines = @import("transfer_deadline.zig");
const transfer_rates = @import("transfer_rates.zig");

pub const Options = struct {
    global_finish_ms: i64,
    peer_timeout_ms: ?u32 = null,
    now_ms: i64,
};

pub const Piece = struct {
    info: piece_module.Info,
    global_finish_ms: i64,
    useful_finish_ms: i64,
    timeout_ms: u32,
    cursor: u32 = 0,

    pub fn begin(stage: *stage_module.Stage, info: piece_module.Info, options: Options) !Piece {
        const timeout = @max(options.peer_timeout_ms orelse 30000, 3000);
        const finish = try deadlines.operation_finish_ms(.{
            .now_ms = options.now_ms,
            .finish_ms = options.global_finish_ms,
            .timeout_ms = timeout,
        });
        try stage.begin(.{
            .piece_index = info.index,
            .data_length_bytes = info.length_bytes,
            .sha1 = info.hash,
        });
        return .{
            .info = info,
            .global_finish_ms = options.global_finish_ms,
            .useful_finish_ms = finish,
            .timeout_ms = timeout,
        };
    }

    pub fn check(self: *const Piece, peer: *state.Peer, current_ms: i64) !void {
        if (try peer.expire(@intCast(@max(current_ms, 0))) != 0) return error.Timeout;
        if (current_ms >= self.active_finish_ms(peer)) return error.Timeout;
    }

    pub fn active_finish_ms(self: *const Piece, peer: *const state.Peer) i64 {
        var finish: i96 = @min(self.global_finish_ms, self.useful_finish_ms);
        for (peer.pending) |slot| {
            if (slot) |pending| finish = @min(finish, pending.deadline_ms);
        }
        return @intCast(finish);
    }

    pub fn reserve(
        self: *Piece,
        peer: *state.Peer,
        stage: *stage_module.Stage,
        current_ms: i64,
        output: []wire.Request,
    ) ![]const wire.Request {
        var gate: transfer_rates.Gate = .{};
        return self.reserve_limited(peer, stage, current_ms, output, &gate);
    }

    pub fn reserve_limited(
        self: *Piece,
        peer: *state.Peer,
        stage: *stage_module.Stage,
        current_ms: i64,
        output: []wire.Request,
        gate: *transfer_rates.Gate,
    ) ![]const wire.Request {
        try self.check(peer, current_ms);
        return window.reserve_stage_limited(peer, stage, &self.cursor, .{
            .now_ms = @intCast(@max(current_ms, 0)),
            .timeout_ms = self.timeout_ms,
        }, output, gate);
    }

    pub fn accept(self: *Piece, stage: *stage_module.Stage, block: wire.Piece) !bool {
        if (block.piece_index != self.info.index or
            block.begin_bytes % wire.block_bytes_max != 0) return error.UnsolicitedBlock;
        const index = block.begin_bytes / wire.block_bytes_max;
        const duplicate = try stage.has_block(index);
        const requested: wire.Request = .{
            .piece_index = block.piece_index,
            .begin_bytes = block.begin_bytes,
            .length_bytes = @intCast(block.block.len),
        };
        try stage.write_block(requested, block.block, self.global_finish_ms);
        if (!duplicate) {
            self.useful_finish_ms = try deadlines.operation_finish_ms(.{
                .now_ms = now_ms(stage.io),
                .finish_ms = self.global_finish_ms,
                .timeout_ms = self.timeout_ms,
            });
        }
        if (stage.received_count != stage.block_count()) return false;
        try stage.verify(self.global_finish_ms);
        return true;
    }
};

pub fn download(
    channel: anytype,
    peer: *state.Peer,
    stage: *stage_module.Stage,
    info: piece_module.Info,
    options: Options,
) !void {
    var piece = try Piece.begin(stage, info, options);
    var transport = channel;
    const previous_us: ?u64 = if (transport.utp) |utp| utp.finish_us else null;
    defer {
        if (transport.utp) |utp| utp.finish_us = previous_us;
    }
    while (!stage.ready()) {
        try stage.io.checkCancel();
        var requests: [window.requests_max]wire.Request = undefined;
        const reserved = try piece.reserve(peer, stage, now_ms(stage.io), &requests);
        apply_deadline(&transport, piece.active_finish_ms(peer), previous_us);
        try transport.send_requests(reserved);
        const message = try transport.receive();
        try piece.check(peer, now_ms(stage.io));
        const event = try peer.receive(message);
        if (event == .block) _ = try piece.accept(stage, event.block);
    }
}

fn apply_deadline(channel: anytype, finish_ms: i64, previous_us: ?u64) void {
    if (channel.network) |*network| network.timeout = .{ .deadline = .{
        .clock = .awake,
        .raw = .fromNanoseconds(@as(i96, finish_ms) * std.time.ns_per_ms),
    } };
    if (channel.utp) |utp| {
        const finish_us = @as(u128, @intCast(@max(finish_ms, 0))) * 1000;
        utp.finish_us = @intCast(if (previous_us) |prior| @min(prior, finish_us) else finish_us);
    }
}

fn now_ms(io: Io) i64 {
    return Io.Clock.awake.now(io).toMilliseconds();
}

const TestNetwork = struct { timeout: Io.Timeout };
const TestTransport = struct { finish_us: ?u64 };
const TestChannel = struct {
    source: *TestSource,
    network: ?TestNetwork = null,
    utp: ?*TestTransport = null,

    fn send_requests(self: TestChannel, requests: []const wire.Request) !void {
        if (self.source.count + requests.len > window.requests_max) return error.RequestsFull;
        @memcpy(self.source.queue[self.source.count..][0..requests.len], requests);
        self.source.count += requests.len;
    }

    fn receive(self: TestChannel) !wire.Message {
        if (self.source.controls == 0) {
            self.source.controls = 1;
            return .{ .bitfield = "\x80" };
        }
        if (self.source.controls == 1) {
            self.source.controls = 2;
            return .unchoke;
        }
        if (self.source.count == 0) return error.NoRequests;
        const index = if (self.source.responses % 2 == 0) self.source.count - 1 else 0;
        const requested = self.source.queue[index];
        self.source.count -= 1;
        const remaining = self.source.queue[index + 1 .. self.source.count + 1];
        std.mem.copyForwards(wire.Request, self.source.queue[index..self.source.count], remaining);
        self.source.responses += 1;
        return .{ .piece = .{
            .piece_index = requested.piece_index,
            .begin_bytes = requested.begin_bytes,
            .block = self.source.bytes[0..requested.length_bytes],
        } };
    }
};

const TestSource = struct {
    bytes: [wire.block_bytes_max]u8 = @splat(0x51),
    queue: [window.requests_max]wire.Request = undefined,
    count: usize = 0,
    controls: u8 = 0,
    responses: u32 = 0,
};

fn test_staged_transfer(length_bytes: u32, corrupted: bool) !void {
    const io = testing_io;
    const scratch = try std.testing.allocator.create(stage_module.Workspace);
    defer std.testing.allocator.destroy(scratch);
    var stage = try stage_module.Stage.open(io, scratch);
    defer stage.close();
    var source: TestSource = .{};
    var digest = std.crypto.hash.Sha1.init(.{});
    var remaining = length_bytes;
    while (remaining != 0) {
        const count = @min(remaining, source.bytes.len);
        digest.update(source.bytes[0..count]);
        remaining -= @intCast(count);
    }
    var expected: [20]u8 = undefined;
    digest.final(&expected);
    if (corrupted) expected[0] ^= 1;
    const layout: wire.Layout = .{
        .piece_count = 1,
        .piece_length_bytes = length_bytes,
        .last_piece_length_bytes = length_bytes,
    };
    var available: [1]u8 = undefined;
    var pending: [window.requests_max]?state.Pending = undefined;
    var peer = try state.Peer.init(layout, &available, &pending);
    peer.local_interested = true;
    const result = download(TestChannel{ .source = &source }, &peer, &stage, .{
        .index = 0,
        .length_bytes = length_bytes,
        .hash = expected,
    }, .{ .global_finish_ms = now_ms(io) + 30000, .now_ms = now_ms(io) });
    if (corrupted) {
        try std.testing.expectError(error.HashMismatch, result);
        try std.testing.expect(!stage.ready());
    } else {
        try result;
        try std.testing.expect(stage.ready());
        var output: [33]u8 = undefined;
        const begin_bytes = length_bytes - @as(u32, output.len);
        const bytes = try stage.read_verified_range(begin_bytes, &output, now_ms(io) + 30000);
        try std.testing.expect(std.mem.allEqual(u8, bytes, 0x51));
    }
    try std.testing.expectEqual(piece_module.block_count(length_bytes), source.responses);
}

test "staged download: four MiB and sixty four MiB transfer through eight bounded requests" {
    try test_staged_transfer(4 * 1024 * 1024, false);
    try test_staged_transfer(64 * 1024 * 1024, false);
}

test "staged download: corrupt data never becomes a verified commit source" {
    try test_staged_transfer(4 * 1024 * 1024, true);
}

test "staged download: an old request expires despite newer useful progress and controls" {
    var available: [1]u8 = undefined;
    var pending: [2]?state.Pending = undefined;
    var peer = try state.Peer.init(.{
        .piece_count = 1,
        .piece_length_bytes = 32768,
        .last_piece_length_bytes = 32768,
    }, &available, &pending);
    _ = try peer.receive(.{ .bitfield = "\x80" });
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
    try peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = 0,
        .length_bytes = 16384,
    }, .{ .now_ms = 0, .timeout_ms = 3000 });
    const active: Piece = .{
        .info = .{ .index = 0, .length_bytes = 32768, .hash = @splat(0) },
        .global_finish_ms = std.math.maxInt(i64),
        .useful_finish_ms = 5000,
        .timeout_ms = 3000,
    };
    _ = try peer.receive(.keepalive);
    _ = try peer.receive(.{ .have = 0 });
    try active.check(&peer, 2999);
    try std.testing.expectEqual(@as(i64, 3000), active.active_finish_ms(&peer));
    try std.testing.expectError(error.Timeout, active.check(&peer, 3000));
    try std.testing.expectEqual(@as(i64, 5000), active.active_finish_ms(&peer));
}

test "staged download: per-piece bounds preserve finite and persistent transport lifetimes" {
    var source: TestSource = .{};
    var utp: TestTransport = .{ .finish_us = null };
    var channel: TestChannel = .{ .source = &source, .utp = &utp };
    apply_deadline(&channel, 123, null);
    try std.testing.expectEqual(@as(?u64, 123000), utp.finish_us);
    apply_deadline(&channel, 123, 100000);
    try std.testing.expectEqual(@as(?u64, 100000), utp.finish_us);
    apply_deadline(&channel, 123, 200000);
    try std.testing.expectEqual(@as(?u64, 123000), utp.finish_us);
}
