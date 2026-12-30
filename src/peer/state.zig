const std = @import("std");
const wire = @import("message.zig");
const fast = @import("fast.zig");
const handshake = @import("handshake.zig");

pub const Error = wire.Error || fast.Error || fast.UploadError || error{
    BitfieldOutOfOrder,
    UnexpectedExtension,
    PeerChoking,
    NotInterested,
    PieceUnavailable,
    DuplicateRequest,
    RequestsFull,
    InvalidTimeout,
    TimeOverflow,
    ClockWentBackwards,
    UnexpectedFastExtension,
    MissingInitialAvailability,
    UnexpectedPiece,
    UnexpectedReject,
    FastNegotiationStarted,
};

pub const Pending = struct {
    request: wire.Request,
    deadline_ms: u64,
    order: u32 = 0,
    canceled: bool = false,
};

const progress_scans_per_timeout = 16;
const canceled_max = 32;

pub const Timing = struct { now_ms: u64, timeout_ms: u32 };

pub const InterestInput = struct { local_upload_only: bool, wanted: []const u8 };
pub const Interest = enum { interested, not_interested, disconnect };

pub const Event = union(enum) {
    none,
    choked,
    block: wire.Piece,
    ignored_block,
    late_block: u64,
    upload_request: wire.Request,
    upload_cancel: wire.Request,
    upload_reject: wire.Request,
    request_rejected: wire.Request,
    extended: wire.Extended,
};

pub const Peer = struct {
    layout: wire.Layout,
    available: []u8,
    pending: []?Pending,
    pending_live: u32 = 0,
    pending_cursor: u32 = 0,
    pending_free: u32 = 0,
    sent_order: u32 = 0,
    answered_order: u32 = 0,
    canceled: [canceled_max]?Pending = @splat(null),
    canceled_next: u8 = 0,
    progress_scan_ms: u64 = 0,
    extensions_enabled: bool = false,
    fast_enabled: bool = false,
    fast_allowed: fast.Set = .{},
    upload_allowed: fast.Set = .{},
    upload_pending: [fast.uploads_max]?fast.Upload = @splat(null),
    remote_choking: bool = true,
    remote_interested: bool = false,
    local_choking: bool = true,
    local_interested: bool = false,
    received_message: bool = false,
    remote_upload_only: bool = false,
    clock_ms: u64 = 0,

    pub fn init(layout: wire.Layout, available: []u8, pending: []?Pending) Error!Peer {
        try layout.validate();
        const length = layout.bitfield_bytes_len();
        if (available.len < length) return error.BufferTooSmall;
        @memset(available[0..length], 0);
        @memset(pending, null);
        return .{ .layout = layout, .available = available[0..length], .pending = pending };
    }

    fn clear_pending(self: *Peer) void {
        @memset(self.pending, null);
        self.canceled = @splat(null);
        self.pending_live = 0;
        self.pending_cursor = 0;
        self.pending_free = 0;
    }

    pub fn reorder_pending(self: *Peer, pending: []?Pending) void {
        self.pending = pending;
        self.pending_cursor = 0;
        self.pending_free = 0;
    }

    pub fn adopt_pending(self: *Peer, pending: []?Pending) void {
        self.pending = pending;
        self.clear_pending();
    }

    pub fn clear_request(self: *Peer, slot: *?Pending) void {
        if (slot.* == null) return;
        const index = (@intFromPtr(slot) - @intFromPtr(self.pending.ptr)) / @sizeOf(?Pending);
        self.pending_free = @min(self.pending_free, @as(u32, @intCast(index)));
        slot.* = null;
        self.pending_live -|= 1;
    }

    pub fn has_piece(self: Peer, index: u32) bool {
        if (index >= self.layout.piece_count) return false;
        const shift: u3 = @intCast(index % 8);
        return self.available[index / 8] & (@as(u8, 0x80) >> shift) != 0;
    }

    pub fn receive(self: *Peer, message: wire.Message) Error!Event {
        _ = try wire.validated_length(message, self.layout);
        if (message == .keepalive) return .none;
        if (fast.is_fast(message) and !self.fast_enabled) return error.UnexpectedFastExtension;
        const initial = message == .bitfield or message == .have_all or message == .have_none;
        const extended = message == .extended;
        if (self.fast_enabled and !self.received_message and !initial and !extended)
            return error.MissingInitialAvailability;
        if (initial and self.received_message) return error.BitfieldOutOfOrder;
        if (message == .extended) {
            if (!self.extensions_enabled) return error.UnexpectedExtension;
            return .{ .extended = message.extended };
        }
        self.received_message = true;
        switch (message) {
            .choke => {
                self.remote_choking = true;
                if (!self.fast_enabled) self.clear_pending();
                return .choked;
            },
            .unchoke => self.remote_choking = false,
            .interested => self.remote_interested = true,
            .not_interested => self.remote_interested = false,
            .have => |index| {
                const shift: u3 = @intCast(index % 8);
                self.available[index / 8] |= @as(u8, 0x80) >> shift;
            },
            .bitfield => |bits| @memcpy(self.available, bits),
            .have_all => self.have_all(),
            .have_none => @memset(self.available, 0),
            .allowed_fast => |index| try self.fast_allowed.add(index),
            .suggest_piece => {},
            .reject_request => |request| {
                if (!self.remove_request(request)) return error.UnexpectedReject;
                return .{ .request_rejected = request };
            },
            .piece => |piece| return self.receive_piece(piece),
            .request => |request| {
                const can_serve = (!self.local_choking and self.remote_interested) or
                    (self.fast_enabled and self.upload_allowed.contains(request.piece_index));
                if (self.fast_enabled) {
                    var ledger = self.upload_ledger();
                    try ledger.request(self.layout, request, can_serve);
                }
                if (can_serve) return .{ .upload_request = request };
                if (self.fast_enabled) return .{ .upload_reject = request };
            },
            .cancel => |request| {
                if (self.fast_enabled) {
                    var ledger = self.upload_ledger();
                    ledger.cancel(request);
                }
                return .{ .upload_cancel = request };
            },
            .keepalive, .extended => {},
        }
        return .none;
    }

    pub fn upload_ledger(self: *Peer) fast.UploadLedger {
        return .{ .slots = &self.upload_pending, .allowed = self.upload_allowed };
    }

    pub fn upload_response_sent(self: *Peer, request: wire.Request, is_piece: bool) Error!void {
        if (!self.fast_enabled) return;
        var ledger = self.upload_ledger();
        try ledger.complete(request, is_piece);
    }

    pub fn upload_choke(self: *Peer) void {
        self.local_choking = true;
        if (self.fast_enabled) {
            var ledger = self.upload_ledger();
            ledger.choke();
        }
    }

    pub fn send_upload_response(self: *Peer, channel: anytype, message: wire.Message) !void {
        const request: wire.Request = switch (message) {
            .piece => |value| .{
                .piece_index = value.piece_index,
                .begin_bytes = value.begin_bytes,
                .length_bytes = std.math.cast(u32, value.block.len) orelse
                    return error.InvalidBlockRange,
            },
            .reject_request => |value| value,
            else => return error.UnexpectedUploadResponse,
        };
        if (!self.fast_enabled and message == .reject_request)
            return error.UnexpectedFastExtension;
        _ = try wire.validated_length(message, self.layout);
        if (self.fast_enabled) {
            const ledger = self.upload_ledger();
            try ledger.validate_response(request, message == .piece);
        }
        try channel.send(message);
        try self.upload_response_sent(request, message == .piece);
    }

    pub fn send_upload_rejects(self: *Peer, channel: anytype) !void {
        if (!self.fast_enabled) return;
        const ledger = self.upload_ledger();
        for (0..fast.uploads_max) |_| {
            const request = ledger.next_reject() orelse break;
            try self.send_upload_response(channel, .{ .reject_request = request });
        }
    }

    pub const FastNegotiation = struct { local: [8]u8, remote: [8]u8 };

    pub fn negotiate_fast(self: *Peer, options: FastNegotiation) Error!void {
        if (self.received_message) return error.FastNegotiationStarted;
        for (self.pending) |entry| if (entry != null) return error.FastNegotiationStarted;
        self.fast_enabled = handshake.negotiates_fast(options.local, options.remote);
        self.fast_allowed = .{};
    }

    fn have_all(self: *Peer) void {
        @memset(self.available, 0xff);
        const remainder: u3 = @intCast(self.layout.piece_count % 8);
        if (remainder != 0) self.available[self.available.len - 1] &=
            ~(@as(u8, 0xff) >> remainder);
    }

    fn receive_piece(self: *Peer, piece: wire.Piece) Error!Event {
        const request = wire.Request{
            .piece_index = piece.piece_index,
            .begin_bytes = piece.begin_bytes,
            .length_bytes = @intCast(piece.block.len),
        };
        if (self.take_request(request)) |entry| {
            self.answered(entry);
            return .{ .block = piece };
        }
        if (self.fast_enabled) return error.UnexpectedPiece;
        const index = find_request(&self.canceled, request) orelse return .ignored_block;
        const late = self.canceled[index].?;
        self.canceled[index] = null;
        self.answered(late);
        return .{ .late_block = late.deadline_ms };
    }

    fn answered(self: *Peer, entry: Pending) void {
        const newer: i32 = @bitCast(entry.order -% self.answered_order);
        if (newer > 0) self.answered_order = entry.order;
    }

    pub fn is_seed(self: *const Peer) bool {
        const full_bytes_len = self.layout.piece_count / 8;
        for (self.available[0..full_bytes_len]) |byte| if (byte != 0xff) return false;
        const remainder: u3 = @intCast(self.layout.piece_count % 8);
        if (remainder == 0) return true;
        const mask = ~(@as(u8, 0xff) >> remainder);
        return self.available[full_bytes_len] & mask == mask;
    }

    pub fn has_wanted(self: *const Peer, wanted: []const u8) Error!bool {
        if (wanted.len != self.available.len) return error.BufferTooSmall;
        for (self.available, wanted) |available, want| if (available & want != 0) return true;
        return false;
    }

    pub fn interest(self: *const Peer, input: InterestInput) Error!Interest {
        if (input.local_upload_only) {
            if (self.remote_upload_only or self.is_seed()) return .disconnect;
            return .not_interested;
        }
        return if (try self.has_wanted(input.wanted)) .interested else .not_interested;
    }

    pub fn can_request_piece(self: *const Peer, piece_index: u32) bool {
        return self.has_piece(piece_index) and (!self.remote_choking or
            (self.fast_enabled and self.fast_allowed.contains(piece_index)));
    }

    pub fn dont_have(self: *Peer, index: u32) Error!void {
        if (index >= self.layout.piece_count) return error.InvalidPieceIndex;
        const shift: u3 = @intCast(index % 8);
        self.available[index / 8] &= ~(@as(u8, 0x80) >> shift);
        for (self.pending) |*slot| {
            if (slot.*) |entry| {
                if (entry.request.piece_index == index and !self.fast_enabled)
                    self.clear_request(slot);
            }
        }
    }

    pub fn start_request(self: *Peer, request: wire.Request, timing: Timing) Error!void {
        try self.validate_request(request, timing);
        if (find_request(self.pending, request) != null) return error.DuplicateRequest;
        return self.insert_request(request, timing);
    }

    pub fn start_distinct(self: *Peer, request: wire.Request, timing: Timing) Error!void {
        try self.validate_request(request, timing);
        return self.insert_request(request, timing);
    }

    fn validate_request(self: *const Peer, request: wire.Request, timing: Timing) Error!void {
        _ = try wire.validated_length(.{ .request = request }, self.layout);
        if (timing.now_ms < self.clock_ms) return error.ClockWentBackwards;
        if (timing.timeout_ms == 0) return error.InvalidTimeout;
        _ = std.math.add(u64, timing.now_ms, timing.timeout_ms) catch return error.TimeOverflow;
        if (self.remote_choking and
            !(self.fast_enabled and self.fast_allowed.contains(request.piece_index)))
            return error.PeerChoking;
        if (!self.local_interested) return error.NotInterested;
        if (!self.has_piece(request.piece_index)) return error.PieceUnavailable;
    }

    fn insert_request(self: *Peer, request: wire.Request, timing: Timing) Error!void {
        const start = @min(self.pending_free, self.pending.len);
        const index = for (self.pending[start..], start..) |slot, index| {
            if (slot == null) break index;
        } else for (self.pending[0..start], 0..) |slot, index| {
            if (slot == null) break index;
        } else return error.RequestsFull;
        const deadline = timing.now_ms + timing.timeout_ms;
        self.sent_order +%= 1;
        self.pending[index] = .{
            .request = request,
            .deadline_ms = deadline,
            .order = self.sent_order,
        };
        self.pending_free = @intCast(index + 1);
        self.pending_live += 1;
        self.clock_ms = timing.now_ms;
    }

    pub fn remove_request(self: *Peer, request: wire.Request) bool {
        return self.take_request(request) != null;
    }

    fn take_request(self: *Peer, request: wire.Request) ?Pending {
        const start = @min(self.pending_cursor, self.pending.len);
        const index = find_request(self.pending[start..], request);
        const position = if (index) |offset|
            start + offset
        else
            find_request(self.pending[0..start], request) orelse return null;
        const entry = self.pending[position];
        self.clear_request(&self.pending[position]);
        self.pending_cursor = @intCast(position + 1);
        return entry;
    }

    pub fn cancel_request(self: *Peer, request: wire.Request) bool {
        if (!self.fast_enabled) {
            self.canceled[self.canceled_next] = self.take_request(request) orelse return false;
            self.canceled_next = (self.canceled_next + 1) % canceled_max;
            return true;
        }
        for (self.pending) |*slot| {
            if (slot.*) |*entry| {
                if (!same_request(entry.request, request)) continue;
                entry.canceled = true;
                return true;
            }
        }
        return false;
    }

    pub fn canceled_count(self: *const Peer) u32 {
        var count: u32 = 0;
        for (self.pending) |slot| if (slot) |entry| {
            count += @intFromBool(entry.canceled);
        };
        return count;
    }

    pub fn was_canceled(self: *const Peer, request: wire.Request) bool {
        const index = find_request(self.pending, request) orelse return false;
        return self.pending[index].?.canceled;
    }

    pub fn expire(self: *Peer, now_ms: u64) Error!usize {
        if (now_ms < self.clock_ms) return error.ClockWentBackwards;
        var count: usize = 0;
        for (self.pending) |*slot| {
            if (slot.*) |entry| {
                if (now_ms >= entry.deadline_ms) {
                    if (!self.fast_enabled) self.clear_request(slot);
                    count += 1;
                }
            }
        }
        self.clock_ms = now_ms;
        return count;
    }

    pub fn extend_deadlines(self: *Peer, elapsed_ms: u64) void {
        for (self.pending) |*slot| {
            if (slot.*) |*entry| entry.deadline_ms +|= elapsed_ms;
        }
    }

    pub const Extension = struct { now_ms: u64, timeout_ms: u32, blocks_max: u32 };

    pub fn extend_queued(self: *Peer, extension: Extension) void {
        const now_ms = extension.now_ms;
        if (now_ms < self.progress_scan_ms) return;
        self.progress_scan_ms = now_ms +| extension.timeout_ms / progress_scans_per_timeout;
        const deadline_ms = now_ms +| extension.timeout_ms;
        for ([_][]?Pending{ self.pending, &self.canceled }) |slots| for (slots) |*slot| {
            if (slot.*) |*entry| {
                const queued: i32 = @bitCast(entry.order -% self.answered_order);
                if (queued <= 0 or queued > extension.blocks_max) continue;
                entry.deadline_ms = @max(entry.deadline_ms, deadline_ms);
            }
        };
    }
};

fn find_request(pending: []const ?Pending, request: wire.Request) ?usize {
    for (pending, 0..) |slot, index| {
        const entry = slot orelse continue;
        if (same_request(entry.request, request)) return index;
    }
    return null;
}

fn same_request(a: wire.Request, b: wire.Request) bool {
    return a.piece_index == b.piece_index and a.begin_bytes == b.begin_bytes and
        a.length_bytes == b.length_bytes;
}

const test_layout = wire.Layout{
    .piece_count = 2,
    .piece_length_bytes = 32768,
    .last_piece_length_bytes = 3,
};
const test_request = wire.Request{ .piece_index = 1, .begin_bytes = 0, .length_bytes = 3 };
const test_timing = Timing{ .now_ms = 10, .timeout_ms = 20 };

fn prepare_fast(peer: *Peer) !void {
    var reserved: [8]u8 = @splat(0);
    reserved[7] = 0x04;
    try peer.negotiate_fast(.{ .local = reserved, .remote = reserved });
    peer.local_interested = true;
}

test "fast extension: messages require bilateral negotiation and initial availability" {
    var bits: [1]u8 = undefined;
    var pending: [2]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    const messages = [_]wire.Message{
        .have_all,              .have_none,                          .{ .suggest_piece = 1 },
        .{ .allowed_fast = 1 }, .{ .reject_request = test_request },
    };
    for (messages) |message| {
        try std.testing.expectError(error.UnexpectedFastExtension, peer.receive(message));
    }
    try prepare_fast(&peer);
    try std.testing.expectError(error.MissingInitialAvailability, peer.receive(.unchoke));
    try std.testing.expect(!peer.received_message);
    _ = try peer.receive(.keepalive);
    _ = try peer.receive(.have_all);
    try std.testing.expectEqual(@as(u8, 0xc0), bits[0]);
    for ([_]wire.Message{ .have_all, .have_none, .{ .bitfield = "\xc0" } }) |message| {
        try std.testing.expectError(error.BitfieldOutOfOrder, peer.receive(message));
    }
    try std.testing.expectError(error.FastNegotiationStarted, prepare_fast(&peer));
}

test "fast extension: allowed messages are advisory and choke retains exact obligations" {
    var bits: [1]u8 = undefined;
    var pending: [2]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare_fast(&peer);
    _ = try peer.receive(.have_none);
    _ = try peer.receive(.{ .allowed_fast = 1 });
    try std.testing.expect(!peer.has_piece(1));
    try std.testing.expect(!peer.can_request_piece(1));
    try std.testing.expectError(
        error.PieceUnavailable,
        peer.start_request(test_request, test_timing),
    );
    _ = try peer.receive(.{ .have = 1 });
    try std.testing.expect(peer.can_request_piece(1));
    try peer.start_request(test_request, test_timing);
    _ = try peer.receive(.choke);
    try std.testing.expect(pending[0] != null);
    try std.testing.expect(peer.cancel_request(test_request));
    try std.testing.expect(pending[0] != null);
    const event = try peer.receive(.{ .reject_request = test_request });
    try std.testing.expectEqualDeep(test_request, event.request_rejected);
    try std.testing.expect(pending[0] == null);
    try std.testing.expectError(error.UnexpectedReject, peer.receive(.{
        .reject_request = test_request,
    }));
    try std.testing.expectError(error.UnexpectedPiece, peer.receive(.{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "abc",
    } }));
}

test "fast extension: cancelled requests can complete once and denied uploads need reject" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare_fast(&peer);
    _ = try peer.receive(.have_all);
    _ = try peer.receive(.unchoke);
    try peer.start_request(test_request, test_timing);
    try std.testing.expect(peer.cancel_request(test_request));
    const block: wire.Message = .{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "abc",
    } };
    try std.testing.expect((try peer.receive(block)) == .block);
    try std.testing.expectError(error.UnexpectedPiece, peer.receive(block));
    const event = try peer.receive(.{ .request = test_request });
    try std.testing.expectEqualDeep(test_request, event.upload_reject);
    try std.testing.expectError(error.UnexpectedReject, peer.receive(.{
        .reject_request = test_request,
    }));
}

fn prepare(peer: *Peer) !void {
    _ = try peer.receive(.{ .bitfield = "\xc0" });
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
}

test "peer state: initial choke, interest and first bitfield rules" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try std.testing.expect(peer.remote_choking and peer.local_choking);
    try std.testing.expect(!peer.remote_interested and !peer.local_interested);
    try std.testing.expectError(error.PeerChoking, peer.start_request(test_request, test_timing));
    _ = try peer.receive(.keepalive);
    _ = try peer.receive(.{ .bitfield = "\x40" });
    try std.testing.expect(peer.has_piece(1));
    try std.testing.expect(!peer.has_piece(0));
    try std.testing.expect(!peer.has_piece(2));
    try std.testing.expectError(error.BitfieldOutOfOrder, peer.receive(.{ .bitfield = "\xc0" }));
    try std.testing.expectEqual(@as(u8, 0x40), bits[0]);
    _ = try peer.receive(.unchoke);
    try std.testing.expectError(error.NotInterested, peer.start_request(test_request, test_timing));
    peer.local_interested = true;
    try peer.start_request(test_request, test_timing);
}

test "peer state: bounded requests, cancellation and exact block association" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare(&peer);
    try peer.start_request(test_request, test_timing);
    try std.testing.expectError(
        error.DuplicateRequest,
        peer.start_request(test_request, test_timing),
    );
    const other = wire.Request{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    try std.testing.expectError(error.RequestsFull, peer.start_request(other, test_timing));
    const wrong = try peer.receive(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = "abc",
    } });
    try std.testing.expect(wrong == .ignored_block);
    try std.testing.expect(pending[0] != null);
    try std.testing.expect((try peer.receive(.{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "ab",
    } })) == .ignored_block);
    try std.testing.expect(pending[0] != null);
    const event = try peer.receive(.{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "abc",
    } });
    try std.testing.expect(event == .block);
    try std.testing.expect(pending[0] == null);
    try peer.start_request(other, test_timing);
    try std.testing.expect(peer.remove_request(other));
    try std.testing.expect(!peer.remove_request(other));
}

test "peer state: deterministic timeouts, clock boundaries and choke" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare(&peer);
    try peer.start_request(test_request, test_timing);
    try std.testing.expectEqual(@as(usize, 0), try peer.expire(29));
    try std.testing.expectEqual(@as(usize, 1), try peer.expire(30));
    try std.testing.expectError(error.ClockWentBackwards, peer.expire(29));
    try std.testing.expect((try peer.receive(.{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "abc",
    } })) == .ignored_block);
    try peer.start_request(test_request, .{ .now_ms = 30, .timeout_ms = 1 });
    try std.testing.expect((try peer.receive(.choke)) == .choked);
    try std.testing.expect(pending[0] == null);
    try std.testing.expectError(error.PeerChoking, peer.start_request(test_request, .{
        .now_ms = 30,
        .timeout_ms = 1,
    }));
    _ = try peer.receive(.unchoke);
    try std.testing.expectError(error.TimeOverflow, peer.start_request(test_request, .{
        .now_ms = std.math.maxInt(u64),
        .timeout_ms = 1,
    }));
    try std.testing.expectError(error.InvalidTimeout, peer.start_request(test_request, .{
        .now_ms = 30,
        .timeout_ms = 0,
    }));
}

test "peer state: extended deadlines exclude local work and saturate" {
    var bits: [1]u8 = undefined;
    var pending: [2]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare(&peer);
    try peer.start_request(test_request, test_timing);
    peer.extend_deadlines(100);
    try std.testing.expect(pending[1] == null);
    try std.testing.expectEqual(@as(usize, 0), try peer.expire(129));
    try std.testing.expectEqual(@as(usize, 1), try peer.expire(130));
    try peer.start_request(test_request, .{ .now_ms = 130, .timeout_ms = 1 });
    peer.extend_deadlines(std.math.maxInt(u64));
    try std.testing.expectEqual(std.math.maxInt(u64), pending[0].?.deadline_ms);
}

test "peer state: seeding requests respect choking and interest" {
    var bits: [1]u8 = undefined;
    var pending: [0]?Pending = .{};
    var peer = try Peer.init(test_layout, &bits, &pending);
    try std.testing.expect((try peer.receive(.{ .request = test_request })) == .none);
    peer.local_choking = false;
    try std.testing.expect((try peer.receive(.{ .request = test_request })) == .none);
    _ = try peer.receive(.interested);
    try std.testing.expect((try peer.receive(.{ .request = test_request })) == .upload_request);
    try std.testing.expect((try peer.receive(.{ .cancel = test_request })) == .upload_cancel);
    _ = try peer.receive(.not_interested);
    try std.testing.expect((try peer.receive(.{ .request = test_request })) == .none);
}

test "peer state: only requested data reaches verified assembly" {
    const piece_module = @import("../torrent/piece.zig");
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abc", &hash, .{});
    var destination: [3]u8 = @splat(0xa5);
    var received: [1]bool = undefined;
    var assembler = try piece_module.Assembler.init(.{
        .index = 1,
        .length_bytes = 3,
        .hash = hash,
    }, &destination, &received);
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare(&peer);
    const data = wire.Message{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "abc",
    } };
    try std.testing.expect((try peer.receive(data)) == .ignored_block);
    try std.testing.expectEqual(@as(u8, 0xa5), destination[0]);
    try peer.start_request(try assembler.request(0), test_timing);
    const event = try peer.receive(data);
    try std.testing.expectEqual(
        piece_module.Assembler.Result.verified,
        try assembler.accept(event.block),
    );
    try std.testing.expectEqualStrings("abc", assembler.verified_bytes().?);
    try std.testing.expect((try peer.receive(data)) == .ignored_block);
}

test "peer state: availability, hostile input and zero request capacity" {
    var bits: [1]u8 = .{0xa5};
    var pending: [0]?Pending = .{};
    try std.testing.expectError(error.BufferTooSmall, Peer.init(test_layout, bits[0..0], &pending));
    try std.testing.expectEqual(@as(u8, 0xa5), bits[0]);
    var peer = try Peer.init(test_layout, &bits, &pending);
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
    try std.testing.expectError(
        error.PieceUnavailable,
        peer.start_request(test_request, test_timing),
    );
    _ = try peer.receive(.{ .have = 1 });
    try std.testing.expectError(error.RequestsFull, peer.start_request(test_request, test_timing));
    try std.testing.expectError(error.InvalidPieceIndex, peer.receive(.{ .have = 2 }));
    try std.testing.expectEqual(@as(u8, 0x40), bits[0]);
    try std.testing.expectError(error.InvalidBitfield, peer.receive(.{ .bitfield = "\xff" }));
    try std.testing.expectEqual(@as(u8, 0x40), bits[0]);
}

test "peer state: fuzz bounded transition sequences" {
    try std.testing.fuzz({}, fuzz_transitions, .{});
}

fn fuzz_transitions(_: void, smith: *std.testing.Smith) !void {
    var bits: [1]u8 = undefined;
    var pending: [4]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    for (0..64) |step| {
        const request = wire.Request{
            .piece_index = @intCast(smith.index(3)),
            .begin_bytes = @intCast(smith.index(4)),
            .length_bytes = 3,
        };
        switch (smith.index(10)) {
            0 => _ = try peer.receive(.choke),
            1 => _ = try peer.receive(.unchoke),
            2 => peer.local_interested = smith.value(bool),
            3 => peer.start_request(request, .{
                .now_ms = step,
                .timeout_ms = 1 + @as(u32, @intCast(smith.index(10))),
            }) catch {},
            4 => _ = peer.remove_request(request),
            5 => _ = try peer.expire(step),
            6 => _ = peer.receive(.{ .have = request.piece_index }) catch Event.none,
            7 => _ = peer.receive(.{ .bitfield = "\xc0" }) catch Event.none,
            8 => _ = peer.receive(.{ .piece = .{
                .piece_index = request.piece_index,
                .begin_bytes = request.begin_bytes,
                .block = "abc",
            } }) catch Event.none,
            9 => _ = try peer.receive(.interested),
            else => return error.TestUnexpectedResult,
        }
        try check_pending(peer);
    }
}

fn check_pending(peer: Peer) !void {
    try std.testing.expect(peer.available[0] & 0x3f == 0);
    for (peer.pending, 0..) |slot, index| {
        if (slot) |entry| {
            try std.testing.expect(!peer.remote_choking);
            try std.testing.expect(peer.has_piece(entry.request.piece_index));
            _ = try wire.validated_length(.{ .request = entry.request }, peer.layout);
            for (peer.pending[index + 1 ..]) |other| {
                if (other) |value| {
                    try std.testing.expect(!same_request(entry.request, value.request));
                }
            }
        }
    }
}

test "peer state: extension messages require negotiation and preserve bitfield position" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    const message = wire.Message{ .extended = .{ .id = 0, .payload = "de" } };
    try std.testing.expectError(error.UnexpectedExtension, peer.receive(message));
    try std.testing.expect(!peer.received_message);
    peer.extensions_enabled = true;
    const event = try peer.receive(message);
    try std.testing.expectEqualDeep(message.extended, event.extended);
    _ = try peer.receive(.{ .bitfield = "\xc0" });
    try std.testing.expect(peer.has_piece(0) and peer.has_piece(1));
}

test "peer state: DontHave cancels only its piece without changing choke or interest" {
    var bits: [1]u8 = undefined;
    var pending: [3]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare(&peer);
    const other: wire.Request = .{ .piece_index = 0, .begin_bytes = 0, .length_bytes = 3 };
    try peer.start_request(test_request, test_timing);
    try peer.start_request(other, test_timing);
    try peer.dont_have(1);
    try peer.dont_have(1);
    try std.testing.expect(!peer.has_piece(1));
    try std.testing.expect(peer.has_piece(0));
    try std.testing.expect(!peer.remote_choking and peer.local_interested);
    try std.testing.expect(pending[0] == null and pending[1] != null);
    try std.testing.expectError(
        error.PieceUnavailable,
        peer.start_request(test_request, test_timing),
    );
    try std.testing.expect((try peer.receive(.{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "abc",
    } })) == .ignored_block);
    _ = try peer.receive(.{ .have = 1 });
    try peer.start_request(test_request, test_timing);
    try std.testing.expect((try peer.receive(.{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "abc",
    } })) == .block);
    const before = pending;
    try std.testing.expectError(error.InvalidPieceIndex, peer.dont_have(2));
    try std.testing.expectEqualSlices(u8, &.{0xc0}, peer.available);
    try std.testing.expectEqualDeep(before, pending);
}

test "fast extension: upload state integrates allowed choke cancel and exact completion" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare_fast(&peer);
    _ = try peer.receive(.have_none);
    try peer.upload_allowed.add(1);
    const event = try peer.receive(.{ .request = test_request });
    try std.testing.expectEqual(test_request, event.upload_request);
    try std.testing.expectError(error.DuplicateUpload, peer.receive(.{ .request = test_request }));
    peer.upload_choke();
    var ledger = peer.upload_ledger();
    try std.testing.expectEqual(null, ledger.next_reject());
    _ = try peer.receive(.{ .cancel = test_request });
    try std.testing.expectEqual(test_request, ledger.next_reject().?);
    try std.testing.expectError(
        error.UploadRequiresReject,
        peer.upload_response_sent(test_request, true),
    );
    try peer.upload_response_sent(test_request, false);
    try std.testing.expectError(
        error.UnexpectedUploadResponse,
        peer.upload_response_sent(test_request, false),
    );
}

test "fast extension: expiry and dont-have preserve response obligations" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare_fast(&peer);
    _ = try peer.receive(.have_all);
    _ = try peer.receive(.unchoke);
    try peer.start_request(test_request, test_timing);
    try std.testing.expectEqual(@as(usize, 1), try peer.expire(30));
    try peer.dont_have(1);
    try std.testing.expect(pending[0] != null);
    _ = try peer.receive(.{ .reject_request = test_request });
    try std.testing.expect(pending[0] == null);
}

test "fast extension: failed response write retains ledger and duplicate send fails" {
    const Sink = struct {
        fail: bool = true,
        count: usize = 0,

        pub fn send(self: *@This(), message: wire.Message) !void {
            _ = message;
            if (self.fail) return error.WriteFailed;
            self.count += 1;
        }
    };
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare_fast(&peer);
    _ = try peer.receive(.have_none);
    _ = try peer.receive(.{ .request = test_request });
    var sink: Sink = .{};
    try std.testing.expectError(error.WriteFailed, peer.send_upload_rejects(&sink));
    try std.testing.expect(peer.upload_pending[0] != null);
    sink.fail = false;
    try peer.send_upload_rejects(&sink);
    try peer.send_upload_rejects(&sink);
    try std.testing.expectEqual(@as(usize, 1), sink.count);
    try std.testing.expectError(
        error.UnexpectedUploadResponse,
        peer.send_upload_response(&sink, .{ .reject_request = test_request }),
    );
    try std.testing.expectEqual(@as(usize, 1), sink.count);
}

test "fast extension: upload queue saturation fails closed without losing rejects" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare_fast(&peer);
    _ = try peer.receive(.have_none);
    for (0..fast.uploads_max) |index| {
        const request: wire.Request = .{
            .piece_index = 0,
            .begin_bytes = @intCast(index),
            .length_bytes = 1,
        };
        try std.testing.expect((try peer.receive(.{ .request = request })) == .upload_reject);
    }
    try std.testing.expectError(error.UploadsFull, peer.receive(.{ .request = test_request }));
    for (peer.upload_pending) |slot| try std.testing.expect(slot.?.reject);
    try std.testing.expectError(error.InvalidBlockRange, peer.receive(.{ .request = .{
        .piece_index = 1,
        .begin_bytes = 2,
        .length_bytes = 2,
    } }));
    for (peer.upload_pending) |slot| try std.testing.expect(slot.?.reject);
}

test "fast extension: piece send validates before write and commits after success" {
    const Sink = struct {
        fail: bool = true,
        count: usize = 0,

        pub fn send(self: *@This(), message: wire.Message) !void {
            if (message != .piece) return error.InvalidMessage;
            if (self.fail) return error.WriteFailed;
            self.count += 1;
        }
    };
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare_fast(&peer);
    _ = try peer.receive(.have_none);
    try peer.upload_allowed.add(1);
    _ = try peer.receive(.{ .request = test_request });
    const message: wire.Message = .{ .piece = .{
        .piece_index = 1,
        .begin_bytes = 0,
        .block = "abc",
    } };
    var sink: Sink = .{};
    try std.testing.expectError(error.WriteFailed, peer.send_upload_response(&sink, message));
    try std.testing.expect(peer.upload_pending[0] != null);
    sink.fail = false;
    try peer.send_upload_response(&sink, message);
    try std.testing.expectEqual(@as(usize, 1), sink.count);
    try std.testing.expect(peer.upload_pending[0] == null);
    try std.testing.expectError(
        error.UnexpectedUploadResponse,
        peer.send_upload_response(&sink, message),
    );
    try std.testing.expectEqual(@as(usize, 1), sink.count);
}

test "fast extension: extended messages precede required initial availability" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(test_layout, &bits, &pending);
    try prepare_fast(&peer);
    const hello = wire.Message{ .extended = .{ .id = 0, .payload = "de" } };
    try std.testing.expectError(error.UnexpectedExtension, peer.receive(hello));
    peer.extensions_enabled = true;
    try std.testing.expectEqualDeep(hello.extended, (try peer.receive(hello)).extended);
    try std.testing.expect(!peer.received_message);
    try std.testing.expectError(error.MissingInitialAvailability, peer.receive(.interested));
    const metadata_request = wire.Message{ .extended = .{ .id = 1, .payload = "de" } };
    _ = try peer.receive(metadata_request);
    try std.testing.expect(!peer.received_message);
    _ = try peer.receive(.have_none);
    try std.testing.expect(peer.received_message);
    try std.testing.expectError(error.BitfieldOutOfOrder, peer.receive(.have_all));
}

test "peer state: BEP 21 upload_only drives interest and seed to seed disconnect" {
    var bits: [1]u8 = undefined;
    var pending: [1]?Pending = undefined;
    var peer = try Peer.init(.{
        .piece_count = 3,
        .piece_length_bytes = 32768,
        .last_piece_length_bytes = 3,
    }, &bits, &pending);
    _ = try peer.receive(.{ .bitfield = "\xa0" });
    try std.testing.expect(!peer.is_seed());
    try std.testing.expectEqual(Interest.interested, try peer.interest(.{
        .local_upload_only = false,
        .wanted = "\x20",
    }));
    try std.testing.expectEqual(Interest.not_interested, try peer.interest(.{
        .local_upload_only = false,
        .wanted = "\x40",
    }));
    try std.testing.expectEqual(Interest.not_interested, try peer.interest(.{
        .local_upload_only = true,
        .wanted = "\x00",
    }));
    peer.remote_upload_only = true;
    try std.testing.expectEqual(Interest.disconnect, try peer.interest(.{
        .local_upload_only = true,
        .wanted = "\x00",
    }));
    try std.testing.expectEqual(Interest.interested, try peer.interest(.{
        .local_upload_only = false,
        .wanted = "\x80",
    }));
    peer.remote_upload_only = false;
    _ = try peer.receive(.{ .have = 1 });
    try std.testing.expect(peer.is_seed());
    try std.testing.expectEqual(Interest.disconnect, try peer.interest(.{
        .local_upload_only = true,
        .wanted = "\x00",
    }));
    try std.testing.expectError(error.BufferTooSmall, peer.interest(.{
        .local_upload_only = false,
        .wanted = "",
    }));
}

test "peer request deadlines: progress extends queued requests but not the ones it skipped" {
    const layout = wire.Layout{
        .piece_count = 1,
        .piece_length_bytes = 4 * wire.block_bytes_max,
        .last_piece_length_bytes = 4 * wire.block_bytes_max,
    };
    var bits: [1]u8 = undefined;
    var pending: [4]?Pending = undefined;
    var peer = try Peer.init(layout, &bits, &pending);
    _ = try peer.receive(.{ .bitfield = "\x80" });
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
    peer.sent_order = std.math.maxInt(u32) - 1;
    for (0..4) |index| try peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = @intCast(index * wire.block_bytes_max),
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = 0, .timeout_ms = 3000 });
    const block: [wire.block_bytes_max]u8 = @splat(0);
    _ = try peer.receive(.{ .piece = .{
        .piece_index = 0,
        .begin_bytes = wire.block_bytes_max,
        .block = &block,
    } });
    peer.extend_queued(.{ .now_ms = 2000, .timeout_ms = 3000, .blocks_max = 4 });
    try std.testing.expectEqual(@as(u64, 3000), pending[0].?.deadline_ms);
    try std.testing.expect(pending[1] == null);
    try std.testing.expectEqual(@as(u64, 5000), pending[2].?.deadline_ms);
    try std.testing.expectEqual(@as(u64, 5000), pending[3].?.deadline_ms);
    peer.extend_queued(.{ .now_ms = 2100, .timeout_ms = 3000, .blocks_max = 4 });
    try std.testing.expectEqual(@as(u64, 5000), pending[2].?.deadline_ms);
    peer.extend_queued(.{ .now_ms = 2200, .timeout_ms = 1000, .blocks_max = 4 });
    try std.testing.expectEqual(@as(u64, 5000), pending[2].?.deadline_ms);
    try std.testing.expectEqual(@as(usize, 1), try peer.expire(3000));
    try std.testing.expectEqual(@as(usize, 0), try peer.expire(4999));
}

test "peer request deadlines: a trickling peer only renews what it can drain" {
    const layout = wire.Layout{
        .piece_count = 1,
        .piece_length_bytes = 4 * wire.block_bytes_max,
        .last_piece_length_bytes = 4 * wire.block_bytes_max,
    };
    var bits: [1]u8 = undefined;
    var pending: [4]?Pending = undefined;
    var peer = try Peer.init(layout, &bits, &pending);
    _ = try peer.receive(.{ .bitfield = "\x80" });
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
    for (0..4) |index| try peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = @intCast(index * wire.block_bytes_max),
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = 0, .timeout_ms = 3000 });
    const block: [wire.block_bytes_max]u8 = @splat(0);
    const answer: wire.Piece = .{ .piece_index = 0, .begin_bytes = 0, .block = &block };
    _ = try peer.receive(.{ .piece = answer });
    peer.extend_queued(.{ .now_ms = 2000, .timeout_ms = 3000, .blocks_max = 2 });
    try std.testing.expectEqual(@as(u64, 5000), pending[1].?.deadline_ms);
    try std.testing.expectEqual(@as(u64, 5000), pending[2].?.deadline_ms);
    try std.testing.expectEqual(@as(u64, 3000), pending[3].?.deadline_ms);
    try std.testing.expectEqual(@as(usize, 1), try peer.expire(3000));
}

test "peer request deadlines: a late answer does not renew the requests skipped before it" {
    const layout = wire.Layout{
        .piece_count = 1,
        .piece_length_bytes = 4 * wire.block_bytes_max,
        .last_piece_length_bytes = 4 * wire.block_bytes_max,
    };
    var bits: [1]u8 = undefined;
    var pending: [4]?Pending = undefined;
    var peer = try Peer.init(layout, &bits, &pending);
    _ = try peer.receive(.{ .bitfield = "\x80" });
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
    for (0..4) |index| try peer.start_request(.{
        .piece_index = 0,
        .begin_bytes = @intCast(index * wire.block_bytes_max),
        .length_bytes = wire.block_bytes_max,
    }, .{ .now_ms = 0, .timeout_ms = 3000 });
    const block: [wire.block_bytes_max]u8 = @splat(0);
    for ([_]u32{ 2, 0 }, [_]u64{ 1000, 2000 }) |index, now_ms| {
        _ = try peer.receive(.{ .piece = .{
            .piece_index = 0,
            .begin_bytes = index * wire.block_bytes_max,
            .block = &block,
        } });
        peer.extend_queued(.{ .now_ms = now_ms, .timeout_ms = 3000, .blocks_max = 4 });
    }
    try std.testing.expectEqual(@as(u64, 3000), pending[1].?.deadline_ms);
    try std.testing.expectEqual(@as(u64, 5000), pending[3].?.deadline_ms);
}

test "peer request deadlines: a canceled block that still arrives counts once as progress" {
    const layout = wire.Layout{
        .piece_count = 1,
        .piece_length_bytes = 4 * wire.block_bytes_max,
        .last_piece_length_bytes = 4 * wire.block_bytes_max,
    };
    var bits: [1]u8 = undefined;
    var pending: [4]?Pending = undefined;
    var peer = try Peer.init(layout, &bits, &pending);
    _ = try peer.receive(.{ .bitfield = "\x80" });
    _ = try peer.receive(.unchoke);
    peer.local_interested = true;
    var requests: [4]wire.Request = undefined;
    for (&requests, 0..) |*request, index| {
        request.* = .{
            .piece_index = 0,
            .begin_bytes = @intCast(index * wire.block_bytes_max),
            .length_bytes = wire.block_bytes_max,
        };
        try peer.start_request(request.*, .{ .now_ms = 0, .timeout_ms = 3000 });
    }
    for (requests[0..2]) |request| try std.testing.expect(peer.cancel_request(request));
    try std.testing.expect(!peer.cancel_request(requests[0]));
    try std.testing.expectEqual(@as(u32, 2), peer.pending_live);
    const block: [wire.block_bytes_max]u8 = @splat(0);
    const first: wire.Message = .{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = &block,
    } };
    const short: wire.Message = .{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 0,
        .block = block[0..1],
    } };
    try std.testing.expect(try peer.receive(short) == .ignored_block);
    try std.testing.expectEqual(@as(u64, 3000), (try peer.receive(first)).late_block);
    peer.extend_queued(.{ .now_ms = 2000, .timeout_ms = 3000, .blocks_max = 4 });
    for (pending[2..4]) |entry| try std.testing.expectEqual(@as(u64, 5000), entry.?.deadline_ms);
    try std.testing.expect(try peer.receive(first) == .ignored_block);
    const second: wire.Message = .{ .piece = .{
        .piece_index = 0,
        .begin_bytes = wire.block_bytes_max,
        .block = &block,
    } };
    try std.testing.expectEqual(@as(u64, 5000), (try peer.receive(second)).late_block);
    try std.testing.expect(peer.cancel_request(requests[2]));
    _ = try peer.receive(.choke);
    const third: wire.Message = .{ .piece = .{
        .piece_index = 0,
        .begin_bytes = 2 * wire.block_bytes_max,
        .block = &block,
    } };
    try std.testing.expect(try peer.receive(third) == .ignored_block);
}
