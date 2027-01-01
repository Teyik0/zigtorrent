const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const file_look = @import("../storage/file_look.zig");

pub const pieces_max = 65536;

pub const Error = error{
    TooManyPieces,
    InvalidPieceIndex,
};

pub const Outcome = enum { serve, drop };

pub const Lazy = struct {
    piece_count: u32 = 0,
    bitmaps: [pieces_max / 4]u8 = undefined,
    checked_count: u32 = 0,
    failed_count: u32 = 0,

    pub fn reset(self: *Lazy, piece_count: u32) Error!void {
        if (piece_count > pieces_max) return error.TooManyPieces;
        self.piece_count = piece_count;
        @memset(self.bitmaps[0 .. 2 * self.failed_offset()], 0);
        self.checked_count = 0;
        self.failed_count = 0;
    }

    fn failed_offset(self: *const Lazy) usize {
        return (@as(usize, self.piece_count) + 7) / 8;
    }

    pub fn needs_check(self: *const Lazy, index: u32) Error!bool {
        if (index >= self.piece_count) return error.InvalidPieceIndex;
        return !has_bit(&self.bitmaps, 0, index);
    }

    pub fn servable(self: *const Lazy, index: u32) Error!bool {
        if (index >= self.piece_count) return error.InvalidPieceIndex;
        return !has_bit(&self.bitmaps, self.failed_offset(), index);
    }

    pub fn record(self: *Lazy, index: u32, passed: bool) Error!Outcome {
        if (try self.needs_check(index)) {
            set_bit(&self.bitmaps, 0, index);
            self.checked_count += 1;
        }
        if (!try self.servable(index)) return .drop;
        if (passed) return .serve;
        set_bit(&self.bitmaps, self.failed_offset(), index);
        self.failed_count += 1;
        return .drop;
    }

    pub fn recheck_required(self: *const Lazy) bool {
        return self.failed_count != 0;
    }

    pub fn complete(self: *const Lazy) bool {
        return self.checked_count == self.piece_count and self.failed_count == 0;
    }
};

pub const Shared = struct {
    mutex: Io.Mutex = .init,
    lazy: Lazy = .{},
    recheck: std.atomic.Value(bool) align(@alignOf(u32)) = .init(false),

    pub fn reset(self: *Shared, piece_count: u32) Error!void {
        try self.lazy.reset(piece_count);
        self.mutex = .init;
        self.recheck.store(false, .release);
    }

    pub fn servable(self: *Shared, io: Io, index: u32) !bool {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        return self.lazy.servable(index);
    }

    pub fn needs_check(self: *Shared, io: Io, index: u32) !bool {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        return self.lazy.needs_check(index);
    }

    pub fn record(self: *Shared, io: Io, index: u32, passed: bool) !Outcome {
        try self.mutex.lock(io);
        defer self.mutex.unlock(io);
        const outcome = try self.lazy.record(index, passed);
        if (outcome == .drop) self.recheck.store(true, .release);
        return outcome;
    }

    pub fn recheck_required(self: *const Shared) bool {
        return self.recheck.load(.acquire);
    }
};

pub const source_change_margin_ns = 2 * std.time.ns_per_s;

pub const PieceRange = struct { start: u32, end: u32 };

pub const Verified = struct {
    bits: [pieces_max / 8]std.atomic.Value(u8),
    mutex: Io.Mutex,
    revision: std.atomic.Value(u32),
    single: file_look.Look,

    pub fn reset(self: *Verified, piece_count: u32) Error!void {
        if (piece_count > pieces_max) return error.TooManyPieces;
        for (self.bits[0 .. (@as(usize, piece_count) + 7) / 8]) |*byte| byte.store(0, .release);
        self.mutex = .init;
        self.revision = .init(0);
        self.single = .{};
    }

    pub fn mark(self: *Verified, io: Io, index: u32, revision: u32) void {
        std.debug.assert(index < pieces_max);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.revision.load(.acquire) != revision) return;
        _ = self.bits[index / 8].fetchOr(bit_mask(index), .acq_rel);
    }

    pub fn forget(self: *Verified, pieces: PieceRange) void {
        std.debug.assert(pieces.end <= pieces_max);
        for (pieces.start..pieces.end) |index|
            _ = self.bits[index / 8].fetchAnd(~bit_mask(@intCast(index)), .acq_rel);
        _ = self.revision.fetchAdd(1, .acq_rel);
    }

    pub fn has(self: *const Verified, index: u32) bool {
        if (index >= pieces_max) return false;
        return self.bits[index / 8].load(.acquire) & bit_mask(index) != 0;
    }
};

fn bit_mask(index: u32) u8 {
    return @as(u8, 0x80) >> @intCast(index % 8);
}

fn has_bit(bits: []const u8, offset: usize, index: u32) bool {
    return bits[offset + index / 8] & (@as(u8, 0x80) >> @intCast(index % 8)) != 0;
}

fn set_bit(bits: []u8, offset: usize, index: u32) void {
    bits[offset + index / 8] |= @as(u8, 0x80) >> @intCast(index % 8);
}

test "seed mode: pieces are checked once and a failure drops only that piece" {
    var lazy: Lazy = .{};
    try lazy.reset(3);
    try std.testing.expect(try lazy.needs_check(1));
    try std.testing.expectEqual(Outcome.serve, try lazy.record(1, true));
    try std.testing.expect(!try lazy.needs_check(1));
    try std.testing.expectEqual(Outcome.serve, try lazy.record(1, true));
    try std.testing.expectEqual(@as(u32, 1), lazy.checked_count);
    try std.testing.expectEqual(Outcome.drop, try lazy.record(2, false));
    try std.testing.expect(!try lazy.servable(2));
    try std.testing.expect(try lazy.servable(0));
    try std.testing.expect(lazy.recheck_required());
    try std.testing.expect(!lazy.complete());
    try std.testing.expectError(error.InvalidPieceIndex, lazy.needs_check(3));
    try std.testing.expectError(error.TooManyPieces, lazy.reset(pieces_max + 1));
}

test "seed mode: shared ledger drops a piece whose later read no longer verifies" {
    const io = testing_io;
    const shared = try std.testing.allocator.create(Shared);
    defer std.testing.allocator.destroy(shared);
    shared.* = .{};
    try shared.reset(2);
    try std.testing.expectEqual(Outcome.serve, try shared.record(io, 0, true));
    try std.testing.expectEqual(Outcome.serve, try shared.record(io, 1, true));
    try std.testing.expect(shared.lazy.complete() and !shared.recheck_required());
    try std.testing.expectEqual(Outcome.drop, try shared.record(io, 1, false));
    try std.testing.expectEqual(Outcome.drop, try shared.record(io, 1, true));
    try std.testing.expect(shared.recheck_required());
    try std.testing.expect(!try shared.servable(io, 1));
    try std.testing.expect(try shared.servable(io, 0));
    try std.testing.expectEqual(@as(u32, 1), shared.lazy.failed_count);
}

test "seed mode: verified pieces stay known until a reset clears only the used bytes" {
    const io = testing_io;
    const verified = try std.testing.allocator.create(Verified);
    defer std.testing.allocator.destroy(verified);
    for (&verified.bits) |*byte| byte.raw = 0xff;
    try verified.reset(9);
    try std.testing.expect(!verified.has(0) and !verified.has(8));
    try std.testing.expect(verified.has(16));
    verified.mark(io, 8, 0);
    try std.testing.expect(verified.has(8) and !verified.has(7));
    try std.testing.expect(!verified.has(pieces_max));
    try std.testing.expectError(error.TooManyPieces, verified.reset(pieces_max + 1));
}

test "seed mode: a changed file forgets its own pieces and refuses a check begun before" {
    const io = testing_io;
    const verified = try std.testing.allocator.create(Verified);
    defer std.testing.allocator.destroy(verified);
    try verified.reset(20);
    for (0..20) |index| verified.mark(io, @intCast(index), 0);
    verified.forget(.{ .start = 3, .end = 17 });
    for (0..20) |index| {
        const kept = index < 3 or index >= 17;
        try std.testing.expectEqual(kept, verified.has(@intCast(index)));
    }
    verified.mark(io, 5, 0);
    try std.testing.expect(!verified.has(5));
    verified.mark(io, 5, verified.revision.load(.acquire));
    try std.testing.expect(verified.has(5));
}

test "seed mode: reset clears only the bitmap bytes its pieces use" {
    var lazy: Lazy = .{};
    @memset(&lazy.bitmaps, 0xff);
    try lazy.reset(9);
    try std.testing.expect(try lazy.needs_check(8));
    try std.testing.expect(try lazy.servable(8));
    try std.testing.expectEqual(@as(u8, 0), lazy.bitmaps[3]);
    try std.testing.expectEqual(@as(u8, 0xff), lazy.bitmaps[4]);
    try std.testing.expectEqual(Outcome.drop, try lazy.record(8, false));
    try std.testing.expect(try lazy.needs_check(7));
    try std.testing.expect(!try lazy.servable(8));
    try std.testing.expect(try lazy.servable(7));
}
