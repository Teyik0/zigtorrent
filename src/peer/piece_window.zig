const std = @import("std");
const piece = @import("../torrent/piece.zig");
const state = @import("state.zig");
const requests = @import("request_window.zig");
const wire = @import("message.zig");

pub const Window = struct {
    bytes: []u8,
    received: []bool,
    pieces: [2]?piece.Assembler = .{ null, null },

    pub fn init(bytes: []u8, received: []bool) !Window {
        if (bytes.len < 2 or received.len < 2) return error.BufferTooSmall;
        return .{ .bytes = bytes, .received = received };
    }

    pub fn add(self: *Window, info: piece.Info) !usize {
        for (self.pieces) |entry| {
            if (entry) |active| {
                if (active.piece_info.index == info.index) return error.DuplicatePiece;
            }
        }
        const bytes_per_slot = self.bytes.len / 2;
        const blocks_per_slot = self.received.len / 2;
        if (info.length_bytes > bytes_per_slot or
            piece.block_count(info.length_bytes) > blocks_per_slot) return error.BufferTooSmall;
        for (&self.pieces, 0..) |*entry, index| {
            if (entry.* != null) continue;
            entry.* = try piece.Assembler.init(
                info,
                self.bytes[index * bytes_per_slot ..][0..bytes_per_slot],
                self.received[index * blocks_per_slot ..][0..blocks_per_slot],
            );
            return index;
        }
        return error.PieceWindowFull;
    }

    pub fn reserve(
        self: *Window,
        peer: *state.Peer,
        timing: state.Timing,
        output: []wire.Request,
    ) ![]const wire.Request {
        if (timing.timeout_ms == 0) return error.InvalidTimeout;
        if (timing.now_ms < peer.clock_ms) return error.ClockWentBackwards;
        _ = std.math.add(u64, timing.now_ms, timing.timeout_ms) catch return error.TimeOverflow;
        var count: usize = 0;
        if (try peer.expire(timing.now_ms) != 0) return error.Timeout;
        if (peer.remote_choking) return output[0..0];
        for (&self.pieces) |*entry| {
            const active = if (entry.*) |*value| value else continue;
            if (active.verified or !peer.has_piece(active.piece_info.index)) continue;
            const added = try requests.reserve(peer, active, timing, output[count..]);
            count += added.len;
        }
        return output[0..count];
    }

    pub fn receive(self: *Window, peer: *state.Peer, message: wire.Message) !void {
        const event = try peer.receive(message);
        if (event != .block) return;
        for (&self.pieces) |*entry| {
            const active = if (entry.*) |*value| value else continue;
            if (active.piece_info.index != event.block.piece_index) continue;
            _ = try active.accept(event.block);
            return;
        }
        return error.UnexpectedPiece;
    }

    pub fn release(self: *Window, index: usize) !void {
        if (index >= self.pieces.len) return error.InvalidPieceSlot;
        const active = self.pieces[index] orelse return error.EmptyPieceSlot;
        if (!active.verified) return error.PieceNotVerified;
        self.pieces[index] = null;
    }
};

fn test_info(index: u32, bytes: []const u8) piece.Info {
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(bytes, &hash, .{});
    return .{ .index = index, .length_bytes = @intCast(bytes.len), .hash = hash };
}

test "piece window: two pieces share caller buffers and complete in reverse order" {
    var bytes: [6]u8 = undefined;
    var received: [2]bool = undefined;
    var window = try Window.init(&bytes, &received);
    const first = try window.add(test_info(0, "abc"));
    const second = try window.add(test_info(1, "xyz"));
    var pending: [requests.requests_max]?state.Pending = undefined;
    var available: [1]u8 = undefined;
    var peer = try state.Peer.init(.{
        .piece_count = 2,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 3,
    }, &available, &pending);
    try window.receive(&peer, .{ .bitfield = "\xc0" });
    try window.receive(&peer, .unchoke);
    peer.local_interested = true;
    var output: [requests.requests_max]wire.Request = undefined;
    const reserved = try window.reserve(&peer, .{ .now_ms = 0, .timeout_ms = 1000 }, &output);
    try std.testing.expectEqual(@as(usize, 2), reserved.len);
    try window.receive(&peer, .{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "xyz",
    } });
    try std.testing.expect(!window.pieces[first].?.verified);
    try std.testing.expectEqualStrings("xyz", window.pieces[second].?.verified_bytes().?);
    try std.testing.expectError(error.PieceNotVerified, window.release(first));
    try window.release(second);
    try window.receive(&peer, .{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = "abc",
    } });
    try std.testing.expectEqualStrings("abc", window.pieces[first].?.verified_bytes().?);
    try window.release(first);
}

test "piece window: bounds duplicate indices and unverified reuse fail explicitly" {
    var bytes: [6]u8 = undefined;
    var received: [2]bool = undefined;
    var window = try Window.init(&bytes, &received);
    try std.testing.expectError(error.BufferTooSmall, Window.init(bytes[0..1], &received));
    try std.testing.expectError(error.BufferTooSmall, window.add(test_info(0, "abcd")));
    _ = try window.add(test_info(0, "abc"));
    try std.testing.expectError(error.DuplicatePiece, window.add(test_info(0, "abc")));
    _ = try window.add(test_info(1, "xyz"));
    try std.testing.expectError(error.PieceWindowFull, window.add(test_info(2, "def")));
    try std.testing.expectError(error.InvalidPieceSlot, window.release(2));
    try std.testing.expectError(error.PieceNotVerified, window.release(0));
}

test "piece window: corrupted second piece cannot verify or damage the first" {
    var bytes: [6]u8 = undefined;
    var received: [2]bool = undefined;
    var window = try Window.init(&bytes, &received);
    const first = try window.add(test_info(0, "abc"));
    const second = try window.add(test_info(1, "xyz"));
    var pending: [requests.requests_max]?state.Pending = undefined;
    var available: [1]u8 = undefined;
    var peer = try state.Peer.init(.{
        .piece_count = 2,
        .piece_length_bytes = 3,
        .last_piece_length_bytes = 3,
    }, &available, &pending);
    try window.receive(&peer, .{ .bitfield = "\xc0" });
    try window.receive(&peer, .unchoke);
    peer.local_interested = true;
    var output: [requests.requests_max]wire.Request = undefined;
    try std.testing.expectError(error.InvalidTimeout, window.reserve(&peer, .{ .now_ms = 0, .timeout_ms = 0 }, &output));
    _ = try window.reserve(&peer, .{ .now_ms = 0, .timeout_ms = 1000 }, &output);
    try std.testing.expectError(error.HashMismatch, window.receive(&peer, .{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "bad",
    } }));
    try std.testing.expect(window.pieces[second].?.verified_bytes() == null);
    try std.testing.expectError(error.PieceNotVerified, window.release(second));
    try window.receive(&peer, .{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = "abc",
    } });
    try std.testing.expectEqualStrings("abc", window.pieces[first].?.verified_bytes().?);
}

test "piece window: bounded interleaving and choke recovery fuzz" {
    try std.testing.fuzz({}, fuzz_interleaving, .{});
}

fn fuzz_interleaving(_: void, smith: *std.testing.Smith) !void {
    var source: [2][32768]u8 = undefined;
    @memset(&source[0], 0x41);
    @memset(&source[1], 0x42);
    var bytes: [65536]u8 = undefined;
    var received: [4]bool = undefined;
    var window = try Window.init(&bytes, &received);
    const length: u32 = @intCast(1 + smith.index(32768));
    const tail: u32 = @intCast(1 + smith.index(length));
    _ = try window.add(test_info(0, source[0][0..length]));
    _ = try window.add(test_info(1, source[1][0..tail]));
    var pending: [requests.requests_max]?state.Pending = undefined;
    var available: [1]u8 = undefined;
    var peer = try state.Peer.init(.{
        .piece_count = 2,
        .piece_length_bytes = length,
        .last_piece_length_bytes = tail,
    }, &available, &pending);
    try window.receive(&peer, .{ .bitfield = "\xc0" });
    try window.receive(&peer, .unchoke);
    peer.local_interested = true;
    var output: [requests.requests_max]wire.Request = undefined;
    var count = (try window.reserve(&peer, .{ .now_ms = 0, .timeout_ms = 1000 }, &output)).len;
    try std.testing.expectEqual(piece.block_count(length) + piece.block_count(tail), count);
    if (smith.value(bool)) {
        try window.receive(&peer, .choke);
        for (output[0..count]) |request| try deliver_request(&window, &peer, &source, request);
        for (window.pieces) |active| try std.testing.expectEqual(@as(u32, 0), active.?.received_count);
        try window.receive(&peer, .unchoke);
        count = (try window.reserve(&peer, .{ .now_ms = 1, .timeout_ms = 1000 }, &output)).len;
    }
    while (count != 0) {
        const index = smith.index(count);
        const request = output[index];
        count -= 1;
        output[index] = output[count];
        try deliver_request(&window, &peer, &source, request);
    }
    try std.testing.expectEqualSlices(u8, source[0][0..length], window.pieces[0].?.verified_bytes() orelse return error.PieceNotVerified);
    try std.testing.expectEqualSlices(u8, source[1][0..tail], window.pieces[1].?.verified_bytes() orelse return error.PieceNotVerified);
    for (peer.pending) |entry| try std.testing.expect(entry == null);
}

fn deliver_request(
    window: *Window,
    peer: *state.Peer,
    source: *const [2][32768]u8,
    request: wire.Request,
) !void {
    try window.receive(peer, .{ .piece = .{
        .piece_index = request.piece_index,
        .begin_bytes = request.begin_bytes,
        .block = source[request.piece_index][request.begin_bytes..][0..request.length_bytes],
    } });
}
