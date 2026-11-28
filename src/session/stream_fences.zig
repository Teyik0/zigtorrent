const std = @import("std");

pub const entries_max = 255;
pub const Mask = @Int(.unsigned, entries_max);
pub const Shift = std.math.Log2Int(Mask);
pub const pieces_max = 65536;
pub const bitmap_bytes_max = pieces_max / 8;
pub const generation_max = std.math.maxInt(u64) >> 8;
pub const Status = enum { pending, ready, cancelled, failed };
pub const Request = struct {
    owner_reservation: u64,
    revision: u64,
    required_first_piece: u32,
    required_end_piece: u32,
    piece_count: u32,
};
pub const Snapshot = struct {
    ticket: u64 = 0,
    owner_reservation: u64 = 0,
    revision: u64 = 0,
    status: Status = .cancelled,
    failure: ?anyerror = null,
};
pub const Capture = struct {
    revision: u64,
    serial: u64,
    tickets: [entries_max]u64 = @splat(0),
};
const Entry = struct {
    generation: u64 = 0,
    occupied: bool = false,
    value: Snapshot = .{},
    first_piece: u32 = 0,
    end_piece: u32 = 0,
    piece_count: u32 = 0,
    cursor: u32 = 0,
    captured_serial: u64 = 0,
};

pub const Pool = struct {
    entries: [entries_max]Entry = @splat(.{}),
    capture_serial: u64 = 0,

    pub fn request(self: *Pool, options: Request) !u64 {
        try validate_request(options);
        var exhausted = false;
        for (&self.entries, 0..) |*entry, index| {
            if (entry.occupied) continue;
            if (entry.generation == generation_max) {
                exhausted = true;
                continue;
            }
            const generation = entry.generation + 1;
            const ticket = (generation << 8) | @as(u64, @intCast(index + 1));
            entry.* = .{
                .generation = generation,
                .occupied = true,
                .value = .{
                    .ticket = ticket,
                    .owner_reservation = options.owner_reservation,
                    .revision = options.revision,
                    .status = .pending,
                },
                .first_piece = options.required_first_piece,
                .end_piece = options.required_end_piece,
                .piece_count = options.piece_count,
                .cursor = options.required_first_piece,
            };
            return ticket;
        }
        return if (exhausted) error.StreamFenceGenerationExhausted else error.StreamFenceLimit;
    }

    pub fn snapshot(self: *const Pool, ticket: u64) !Snapshot {
        return self.entries[try self.ticket_index(ticket)].value;
    }

    pub fn capture(
        self: *Pool,
        cutoff_revision: u64,
        verified: []const u8,
        piece_count: u32,
    ) !Capture {
        try self.validate_ready(verified, piece_count);
        if (self.capture_serial == std.math.maxInt(u64)) return error.StreamFenceCaptureExhausted;
        const ready = self.advance_ready(cutoff_revision, verified);
        self.capture_serial += 1;
        var result: Capture = .{ .revision = cutoff_revision, .serial = self.capture_serial };
        for (&self.entries, 0..) |*entry, index| {
            if (ready & (@as(Mask, 1) << @as(Shift, @intCast(index))) == 0) continue;
            entry.captured_serial = result.serial;
            result.tickets[index] = entry.value.ticket;
        }
        return result;
    }

    pub fn ready_mask(
        self: *Pool,
        cutoff_revision: u64,
        verified: []const u8,
        piece_count: u32,
    ) !Mask {
        try self.validate_ready(verified, piece_count);
        return self.advance_ready(cutoff_revision, verified);
    }

    pub fn complete(self: *Pool, captured: Capture) void {
        self.finish(captured, null);
    }

    pub fn fail(self: *Pool, captured: Capture, failure: anyerror) void {
        self.finish(captured, failure);
    }

    pub fn cancel_owner(self: *Pool, owner_reservation: u64) void {
        for (&self.entries) |*entry| {
            if (!entry.occupied or entry.value.owner_reservation != owner_reservation) continue;
            cancel(entry);
        }
    }

    pub fn cancel_all(self: *Pool) void {
        for (&self.entries) |*entry| {
            if (entry.occupied) cancel(entry);
        }
    }

    pub fn release(self: *Pool, ticket: u64) !bool {
        const slot = self.ticket_index(ticket) catch |err| {
            if (err == error.StaleStreamFence) return false;
            return err;
        };
        const entry = &self.entries[slot];
        if (!entry.occupied) return false;
        cancel(entry);
        return true;
    }

    pub fn reset_pending(self: *Pool) void {
        for (&self.entries) |*entry| {
            if (!entry.occupied or entry.value.status != .pending) continue;
            entry.cursor = entry.first_piece;
            entry.captured_serial = 0;
        }
    }

    fn validate_ready(self: *const Pool, verified: []const u8, piece_count: u32) !void {
        try validate_bitmap(verified, piece_count);
        for (self.entries) |entry| {
            if (entry.occupied and entry.value.status == .pending and
                entry.piece_count != piece_count) return error.InvalidPieceCount;
        }
    }

    fn advance_ready(self: *Pool, cutoff_revision: u64, verified: []const u8) Mask {
        var result: Mask = 0;
        for (&self.entries, 0..) |*entry, index| {
            if (!entry.occupied or entry.value.status != .pending or
                entry.value.revision > cutoff_revision) continue;
            while (entry.cursor < entry.end_piece and has_piece(verified, entry.cursor)) {
                entry.cursor += 1;
            }
            if (entry.cursor == entry.end_piece) result |= @as(Mask, 1) << @as(Shift, @intCast(index));
        }
        return result;
    }

    fn ticket_index(self: *const Pool, ticket: u64) !usize {
        const slot: u8 = @truncate(ticket);
        const generation = ticket >> 8;
        if (slot == 0 or slot > entries_max or generation == 0) return error.InvalidStreamFence;
        const entry = self.entries[slot - 1];
        if (generation < entry.generation) return error.StaleStreamFence;
        if (generation != entry.generation or entry.value.ticket != ticket)
            return error.InvalidStreamFence;
        return slot - 1;
    }

    fn finish(self: *Pool, captured: Capture, failure: ?anyerror) void {
        if (captured.serial == 0) return;
        for (&self.entries, captured.tickets) |*entry, ticket| {
            if (ticket == 0 or !entry.occupied or entry.value.ticket != ticket or
                entry.value.status != .pending or entry.captured_serial != captured.serial or
                entry.value.revision > captured.revision) continue;
            entry.value.status = if (failure == null) .ready else .failed;
            entry.value.failure = failure;
            entry.captured_serial = 0;
        }
    }
};

fn cancel(entry: *Entry) void {
    entry.occupied = false;
    entry.value.status = .cancelled;
    entry.value.failure = null;
    entry.captured_serial = 0;
}

fn validate_request(options: Request) !void {
    if (options.owner_reservation == 0) return error.InvalidStreamReservation;
    if (options.revision == 0) return error.InvalidStreamFenceRevision;
    if (options.piece_count == 0 or options.piece_count > pieces_max) {
        return error.InvalidPieceCount;
    }
    if (options.required_first_piece >= options.required_end_piece or
        options.required_end_piece > options.piece_count) return error.InvalidRange;
}

fn validate_bitmap(verified: []const u8, piece_count: u32) !void {
    if (piece_count > pieces_max) return error.InvalidPieceCount;
    const bytes_len = (piece_count + 7) / 8;
    if (verified.len < bytes_len or verified.len > bitmap_bytes_max) return error.InvalidBitmap;
    if (piece_count % 8 != 0) {
        const shift: u3 = @intCast(8 - piece_count % 8);
        const mask = @as(u8, 0xff) << shift;
        if (verified[bytes_len - 1] & ~mask != 0) return error.InvalidBitmap;
    }
    for (verified[bytes_len..]) |byte| {
        if (byte != 0) return error.InvalidBitmap;
    }
}

fn has_piece(bits: []const u8, piece: u32) bool {
    const shift: u3 = @intCast(piece % 8);
    return bits[piece / 8] & (@as(u8, 0x80) >> shift) != 0;
}

fn one(owner: u64, revision: u64) Request {
    return .{
        .owner_reservation = owner,
        .revision = revision,
        .required_first_piece = 0,
        .required_end_piece = 1,
        .piece_count = 1,
    };
}

test "stream fences: a capture before sync cannot acknowledge a ticket created during sync" {
    var pool: Pool = .{};
    const a = try pool.request(one(1, 1));
    const before_sync = try pool.capture(1, &.{0x80}, 1);
    const b = try pool.request(one(2, 1));
    pool.complete(before_sync);
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(a)).status);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(b)).status);
    const after_sync = try pool.capture(1, &.{0x80}, 1);
    pool.complete(after_sync);
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(b)).status);
}

test "stream fences: a cancelled released slot never receives its earlier sync acknowledgement" {
    var pool: Pool = .{};
    const a = try pool.request(one(11, 1));
    const captured = try pool.capture(1, &.{0x80}, 1);
    pool.cancel_owner(11);
    try std.testing.expectEqual(Status.cancelled, (try pool.snapshot(a)).status);
    try std.testing.expect(!try pool.release(a));
    const b = try pool.request(one(22, 1));
    try std.testing.expectEqual(@as(u8, @truncate(a)), @as(u8, @truncate(b)));
    try std.testing.expect(a != b);
    pool.complete(captured);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(b)).status);
    try std.testing.expectError(error.StaleStreamFence, pool.snapshot(a));
    try std.testing.expect(!try pool.release(a));
    try std.testing.expectEqual(@as(u64, 22), (try pool.snapshot(b)).owner_reservation);
}

test "stream fences: failed sync fails only the captured tickets and never becomes ready" {
    var pool: Pool = .{};
    const a = try pool.request(one(1, 1));
    const captured = try pool.capture(1, &.{0x80}, 1);
    const b = try pool.request(one(1, 1));
    pool.fail(captured, error.NoSpaceLeft);
    try std.testing.expectEqual(Status.failed, (try pool.snapshot(a)).status);
    try std.testing.expectEqual(error.NoSpaceLeft, (try pool.snapshot(a)).failure.?);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(b)).status);
    pool.complete(captured);
    try std.testing.expectEqual(Status.failed, (try pool.snapshot(a)).status);
    pool.complete(try pool.capture(1, &.{0x80}, 1));
    try std.testing.expectEqual(Status.failed, (try pool.snapshot(a)).status);
}

test "stream fences: cutoff revisions exclude newer work even when every piece is verified" {
    var pool: Pool = .{};
    const a = try pool.request(one(1, 1));
    const b = try pool.request(one(2, 2));
    const empty = try pool.capture(0, &.{0x80}, 1);
    pool.complete(empty);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(a)).status);
    const first = try pool.capture(1, &.{0x80}, 1);
    pool.complete(first);
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(a)).status);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(b)).status);
    pool.complete(try pool.capture(2, &.{0x80}, 1));
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(b)).status);
    try std.testing.expectEqual(@as(u64, 2), (try pool.snapshot(b)).revision);
}

test "stream fences: invalidation rewinds verified prefixes and invalidates the earlier capture" {
    var pool: Pool = .{};
    const ticket = try pool.request(.{
        .owner_reservation = 1,
        .revision = 1,
        .required_first_piece = 2,
        .required_end_piece = 12,
        .piece_count = 12,
    });
    const partial = try pool.capture(1, &.{ 0x3e, 0 }, 12);
    pool.complete(partial);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(ticket)).status);
    const before_invalidation = try pool.capture(1, &.{ 0x3f, 0xf0 }, 12);
    pool.reset_pending();
    const missing_prefix = try pool.capture(1, &.{ 0x1f, 0xf0 }, 12);
    pool.complete(before_invalidation);
    pool.complete(missing_prefix);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(ticket)).status);
    pool.complete(try pool.capture(1, &.{ 0x3f, 0xf0 }, 12));
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(ticket)).status);
}

test "stream fences: an old sync cannot acknowledge or fail a recaptured pending ticket" {
    var pool: Pool = .{};
    const ticket = try pool.request(one(1, 1));
    const a = try pool.capture(1, &.{0x80}, 1);
    pool.reset_pending();
    const b = try pool.capture(1, &.{0x80}, 1);
    try std.testing.expect(a.serial != b.serial);
    pool.complete(a);
    pool.fail(a, error.InputOutput);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(ticket)).status);
    pool.complete(b);
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(ticket)).status);
}

test "stream fences: malformed bitmaps never mutate cursors or capture serials" {
    var pool: Pool = .{};
    _ = try pool.request(one(1, 1));
    const before = pool;
    for ([_][]const u8{ &.{}, &.{0x81}, &.{ 0x80, 1 } }) |invalid| {
        try std.testing.expectError(error.InvalidBitmap, pool.capture(1, invalid, 1));
        try std.testing.expectEqualDeep(before, pool);
    }
    const oversized: [bitmap_bytes_max + 1]u8 = @splat(0);
    try std.testing.expectError(error.InvalidBitmap, pool.capture(1, &oversized, 1));
    try std.testing.expectError(error.InvalidPieceCount, pool.capture(1, &.{}, pieces_max + 1));
    try std.testing.expectEqualDeep(before, pool);
}

test "stream fences: every pending piece count is validated before any cursor advances" {
    var pool: Pool = .{};
    _ = try pool.request(one(1, 1));
    var future = one(2, 2);
    future.piece_count = 2;
    _ = try pool.request(future);
    const before = pool;
    try std.testing.expectError(error.InvalidPieceCount, pool.capture(1, &.{0x80}, 1));
    try std.testing.expectEqualDeep(before, pool);
}

test "stream fences: minimal padded and fixed size canonical bitmaps share readiness" {
    var pool: Pool = .{};
    const a = try pool.request(one(1, 1));
    var verified: [bitmap_bytes_max]u8 = @splat(0);
    verified[0] = 0x80;
    pool.complete(try pool.capture(1, &verified, 1));
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(a)).status);
    const b = try pool.request(one(2, 1));
    pool.complete(try pool.capture(1, verified[0..1], 1));
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(b)).status);
    pool.cancel_all();
    _ = try pool.capture(0, &.{}, 0);
    _ = try pool.capture(0, &.{0}, 0);
    try std.testing.expectError(error.InvalidBitmap, pool.capture(0, &.{1}, 0));
}

test "stream fences: hostile ranges owners and revisions are rejected before admission" {
    var pool: Pool = .{};
    const before = pool;
    try std.testing.expectError(error.InvalidStreamReservation, pool.request(one(0, 1)));
    try std.testing.expectError(error.InvalidStreamFenceRevision, pool.request(one(1, 0)));
    var options = one(1, 1);
    options.piece_count = 0;
    try std.testing.expectError(error.InvalidPieceCount, pool.request(options));
    options.piece_count = pieces_max + 1;
    try std.testing.expectError(error.InvalidPieceCount, pool.request(options));
    options.piece_count = 1;
    options.required_first_piece = 1;
    try std.testing.expectError(error.InvalidRange, pool.request(options));
    options.required_first_piece = 0;
    options.required_end_piece = 2;
    try std.testing.expectError(error.InvalidRange, pool.request(options));
    options.required_end_piece = std.math.maxInt(u32);
    try std.testing.expectError(error.InvalidRange, pool.request(options));
    try std.testing.expectEqualDeep(before, pool);
}

test "stream fences: owner cancellation recycles all sixty four ready tickets" {
    var pool: Pool = .{};
    var old: [entries_max]u64 = undefined;
    for (&old) |*ticket| ticket.* = try pool.request(one(1, 1));
    try std.testing.expectError(error.StreamFenceLimit, pool.request(one(2, 1)));
    const captured = try pool.capture(1, &.{0x80}, 1);
    pool.complete(captured);
    try std.testing.expectError(error.StreamFenceLimit, pool.request(one(2, 1)));
    pool.cancel_owner(1);
    for (old) |ticket| {
        try std.testing.expectEqual(Status.cancelled, (try pool.snapshot(ticket)).status);
        try std.testing.expect(!try pool.release(ticket));
    }
    var current: [entries_max]u64 = undefined;
    for (&current) |*ticket| ticket.* = try pool.request(one(2, 2));
    pool.complete(captured);
    for (current, old) |ticket, stale| {
        try std.testing.expectEqual(Status.pending, (try pool.snapshot(ticket)).status);
        try std.testing.expectError(error.StaleStreamFence, pool.snapshot(stale));
        try std.testing.expect(!try pool.release(stale));
    }
}

test "stream fences: release cancels ready and failed tickets and is idempotent" {
    var pool: Pool = .{};
    const ready = try pool.request(one(1, 1));
    pool.complete(try pool.capture(1, &.{0x80}, 1));
    try std.testing.expect(try pool.release(ready));
    try std.testing.expectEqual(Status.cancelled, (try pool.snapshot(ready)).status);
    try std.testing.expect(!try pool.release(ready));
    const failed = try pool.request(one(2, 1));
    pool.fail(try pool.capture(1, &.{0x80}, 1), error.InputOutput);
    try std.testing.expect(try pool.release(failed));
    try std.testing.expectEqual(Status.cancelled, (try pool.snapshot(failed)).status);
    try std.testing.expect((try pool.snapshot(failed)).failure == null);
    try std.testing.expectError(error.StaleStreamFence, pool.snapshot(ready));
}

test "stream fences: pause cancellation preserves generation safety across resume" {
    var pool: Pool = .{};
    const old = try pool.request(one(1, 1));
    const captured = try pool.capture(1, &.{0x80}, 1);
    pool.cancel_all();
    try std.testing.expectEqual(Status.cancelled, (try pool.snapshot(old)).status);
    const resumed = try pool.request(one(1, 2));
    pool.complete(captured);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(resumed)).status);
    try std.testing.expectError(error.StaleStreamFence, pool.snapshot(old));
    pool.complete(try pool.capture(2, &.{0x80}, 1));
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(resumed)).status);
}

test "stream fences: exhausted ticket generations never wrap or alias an earlier token" {
    var pool: Pool = .{};
    for (&pool.entries) |*entry| entry.generation = generation_max - 1;
    var tickets: [entries_max]u64 = undefined;
    for (&tickets) |*ticket| ticket.* = try pool.request(one(1, 1));
    for (tickets) |ticket| {
        try std.testing.expectEqual(generation_max, ticket >> 8);
        try std.testing.expect(try pool.release(ticket));
    }
    const before = pool;
    try std.testing.expectError(error.StreamFenceGenerationExhausted, pool.request(one(1, 2)));
    try std.testing.expectEqualDeep(before, pool);
}

test "stream fences: exhausted capture serials reject work without changing pending tickets" {
    var pool: Pool = .{};
    const ticket = try pool.request(one(1, 1));
    pool.capture_serial = std.math.maxInt(u64) - 1;
    const final = try pool.capture(1, &.{0x80}, 1);
    const before = pool;
    try std.testing.expectError(error.StreamFenceCaptureExhausted, pool.capture(1, &.{0x80}, 1));
    try std.testing.expectEqualDeep(before, pool);
    pool.complete(final);
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(ticket)).status);
}

test "stream fences: malformed and future tokens are rejected without touching other owners" {
    var pool: Pool = .{};
    const ticket = try pool.request(one(1, 1));
    const before = pool;
    for ([_]u64{ 0, 1, 255, 256, 321, std.math.maxInt(u64), 513 }) |invalid| {
        try std.testing.expectError(error.InvalidStreamFence, pool.snapshot(invalid));
        try std.testing.expectError(error.InvalidStreamFence, pool.release(invalid));
    }
    var forged: Capture = .{ .revision = 1, .serial = 1 };
    forged.tickets[0] = ticket;
    pool.complete(forged);
    pool.fail(forged, error.InputOutput);
    pool.cancel_owner(0);
    try std.testing.expectEqualDeep(before, pool);
}

test "stream fences: readiness probing neither captures new tickets nor invalidates older sync" {
    var pool: Pool = .{};
    const a = try pool.request(one(1, 1));
    const captured = try pool.capture(1, &.{0x80}, 1);
    const b = try pool.request(one(2, 1));
    try std.testing.expectEqual(@as(Mask, 3), try pool.ready_mask(1, &.{0x80}, 1));
    pool.complete(captured);
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(a)).status);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(b)).status);
    var forged = captured;
    forged.tickets[1] = b;
    pool.complete(forged);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(b)).status);
    try std.testing.expectEqual(@as(Mask, 2), try pool.ready_mask(1, &.{0x80}, 1));
    pool.complete(try pool.capture(1, &.{0x80}, 1));
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(b)).status);
}

test "stream fences: readiness masks validate before mutation and do not consume capture serials" {
    var pool: Pool = .{};
    const ticket = try pool.request(one(1, 1));
    const before = pool;
    try std.testing.expectError(error.InvalidBitmap, pool.ready_mask(1, &.{0x81}, 1));
    try std.testing.expectError(error.InvalidPieceCount, pool.ready_mask(1, &.{0xc0}, 2));
    try std.testing.expectEqualDeep(before, pool);
    pool.capture_serial = std.math.maxInt(u64) - 1;
    try std.testing.expectEqual(@as(Mask, 1), try pool.ready_mask(1, &.{0x80}, 1));
    const captured = try pool.capture(1, &.{0x80}, 1);
    try std.testing.expectEqual(std.math.maxInt(u64), captured.serial);
    try std.testing.expectEqual(@as(Mask, 1), try pool.ready_mask(1, &.{0x80}, 1));
    pool.complete(captured);
    try std.testing.expectEqual(Status.ready, (try pool.snapshot(ticket)).status);
}

test "stream fences: readiness masks preserve the highest slot and exclude unapplied revisions" {
    var pool: Pool = .{};
    var tickets: [entries_max]u64 = undefined;
    for (&tickets, 0..) |*ticket, index| ticket.* = try pool.request(one(1, index + 1));
    try std.testing.expectEqual(@as(Mask, 0), try pool.ready_mask(0, &.{0x80}, 1));
    try std.testing.expectEqual(@as(Mask, 1), try pool.ready_mask(1, &.{0x80}, 1));
    const all = try pool.ready_mask(entries_max, &.{0x80}, 1);
    try std.testing.expectEqual(std.math.maxInt(Mask), all);
    try std.testing.expect(entries_max > 64);
    try std.testing.expectError(error.StreamFenceLimit, pool.request(one(1, 1)));
    for (tickets[0 .. entries_max - 1]) |ticket| _ = try pool.release(ticket);
    const highest = @as(Mask, 1) << (entries_max - 1);
    try std.testing.expectEqual(highest, try pool.ready_mask(entries_max, &.{0x80}, 1));
}

const ModelEntry = struct {
    ticket: u64 = 0,
    options: Request = .{
        .owner_reservation = 0,
        .revision = 0,
        .required_first_piece = 0,
        .required_end_piece = 0,
        .piece_count = 16,
    },
    status: Status = .cancelled,
    occupied: bool = false,
    captured_id: u64 = 0,
    failed: bool = false,
};
const ModelCapture = struct {
    actual: Capture = .{ .revision = 0, .serial = 0 },
    tickets: [entries_max]u64 = @splat(0),
    id: u64 = 0,
};
const Model = struct {
    entries: [32]ModelEntry = @splat(.{}),
    count: usize = 0,
    captures: [4]ModelCapture = @splat(.{}),
    next_capture: u64 = 0,
    verified: [16]bool = @splat(false),

    fn ready_mask(self: *Model, pool: *Pool, smith: *std.testing.Smith) !void {
        const cutoff: u64 = smith.index(5);
        var bits: [2]u8 = @splat(0);
        for (self.verified, 0..) |verified, index| {
            if (verified) bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
        }
        var expected: Mask = 0;
        for (self.entries[0..self.count]) |entry| {
            if (!entry.occupied or entry.status != .pending or entry.options.revision > cutoff)
                continue;
            var ready = true;
            const first = entry.options.required_first_piece;
            const end = entry.options.required_end_piece;
            for (self.verified[first..end]) |verified| ready = ready and verified;
            if (ready) {
                const slot: u8 = @truncate(entry.ticket);
                expected |= @as(Mask, 1) << @as(Shift, @intCast(slot - 1));
            }
        }
        try std.testing.expectEqual(expected, try pool.ready_mask(cutoff, &bits, 16));
    }

    fn request(self: *Model, pool: *Pool, smith: *std.testing.Smith) !void {
        if (self.count == self.entries.len) return;
        const first = smith.index(16);
        const options: Request = .{
            .owner_reservation = 1 + smith.index(4),
            .revision = 1 + smith.index(4),
            .required_first_piece = @intCast(first),
            .required_end_piece = @intCast(first + 1 + smith.index(16 - first)),
            .piece_count = 16,
        };
        const ticket = try pool.request(options);
        const slot: u8 = @truncate(ticket);
        try std.testing.expect(slot > 0 and slot <= entries_max and ticket >> 8 > 0);
        for (self.entries[0..self.count]) |entry| {
            try std.testing.expect(ticket != entry.ticket);
        }
        self.entries[self.count] = .{
            .ticket = ticket,
            .options = options,
            .status = .pending,
            .occupied = true,
        };
        self.count += 1;
    }

    fn capture(self: *Model, pool: *Pool, smith: *std.testing.Smith) !void {
        const cutoff: u64 = smith.index(5);
        const capture_slot = smith.index(self.captures.len);
        var bits: [2]u8 = @splat(0);
        for (self.verified, 0..) |verified, index| {
            if (verified) bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
        }
        self.next_capture += 1;
        var expected: ModelCapture = .{
            .actual = try pool.capture(cutoff, &bits, 16),
            .id = self.next_capture,
        };
        for (self.entries[0..self.count]) |*entry| {
            if (!entry.occupied or entry.status != .pending or entry.options.revision > cutoff)
                continue;
            var ready = true;
            const first = entry.options.required_first_piece;
            const end = entry.options.required_end_piece;
            for (self.verified[first..end]) |verified| ready = ready and verified;
            if (!ready) continue;
            const slot: u8 = @truncate(entry.ticket);
            expected.tickets[slot - 1] = entry.ticket;
            entry.captured_id = expected.id;
        }
        try std.testing.expectEqual(cutoff, expected.actual.revision);
        try std.testing.expect(expected.actual.serial != 0);
        try std.testing.expectEqualSlices(u64, &expected.tickets, &expected.actual.tickets);
        self.captures[capture_slot] = expected;
    }

    fn finish(self: *Model, pool: *Pool, smith: *std.testing.Smith, failed: bool) void {
        const captured = self.captures[smith.index(self.captures.len)];
        if (failed) {
            pool.fail(captured.actual, error.InputOutput);
        } else {
            pool.complete(captured.actual);
        }
        if (captured.id == 0) return;
        for (self.entries[0..self.count]) |*entry| {
            if (!entry.occupied or entry.status != .pending or entry.captured_id != captured.id)
                continue;
            const slot: u8 = @truncate(entry.ticket);
            if (captured.tickets[slot - 1] != entry.ticket) continue;
            entry.status = if (failed) .failed else .ready;
            entry.failed = failed;
            entry.captured_id = 0;
        }
    }

    fn reset_pending(self: *Model, pool: *Pool) void {
        pool.reset_pending();
        for (self.entries[0..self.count]) |*entry| {
            if (entry.occupied and entry.status == .pending) entry.captured_id = 0;
        }
    }

    fn change_piece(self: *Model, pool: *Pool, smith: *std.testing.Smith) void {
        const piece = smith.index(self.verified.len);
        const verified = smith.value(bool);
        self.verified[piece] = verified;
        if (!verified) self.reset_pending(pool);
    }

    fn cancel_owner(self: *Model, pool: *Pool, smith: *std.testing.Smith) void {
        const owner: u64 = smith.index(5);
        pool.cancel_owner(owner);
        for (self.entries[0..self.count]) |*entry| {
            if (entry.occupied and entry.options.owner_reservation == owner) model_cancel(entry);
        }
    }

    fn cancel_all(self: *Model, pool: *Pool) void {
        pool.cancel_all();
        for (self.entries[0..self.count]) |*entry| {
            if (entry.occupied) model_cancel(entry);
        }
    }

    fn release(self: *Model, pool: *Pool, smith: *std.testing.Smith) !void {
        if (self.count == 0) return;
        const entry = &self.entries[smith.index(self.count)];
        try std.testing.expectEqual(entry.occupied, try pool.release(entry.ticket));
        model_cancel(entry);
    }

    fn check(self: *const Model, pool: *const Pool) !void {
        for (self.entries[0..self.count], 0..) |entry, index| {
            var stale = false;
            for (self.entries[index + 1 .. self.count]) |newer| {
                stale = stale or @as(u8, @truncate(newer.ticket)) ==
                    @as(u8, @truncate(entry.ticket));
            }
            if (stale) {
                try std.testing.expectError(error.StaleStreamFence, pool.snapshot(entry.ticket));
                continue;
            }
            try std.testing.expectEqualDeep(Snapshot{
                .ticket = entry.ticket,
                .owner_reservation = entry.options.owner_reservation,
                .revision = entry.options.revision,
                .status = entry.status,
                .failure = if (entry.failed) error.InputOutput else null,
            }, try pool.snapshot(entry.ticket));
        }
    }
};

fn model_cancel(entry: *ModelEntry) void {
    entry.status = .cancelled;
    entry.failed = false;
    entry.occupied = false;
    entry.captured_id = 0;
}

fn fuzz_fences(_: void, smith: *std.testing.Smith) !void {
    var pool: Pool = .{};
    var model: Model = .{};
    for (&model.verified) |*verified| verified.* = smith.value(bool);
    for (0..96) |_| {
        switch (smith.index(10)) {
            0 => try model.request(&pool, smith),
            1 => model.change_piece(&pool, smith),
            2 => try model.capture(&pool, smith),
            3 => model.finish(&pool, smith, false),
            4 => model.finish(&pool, smith, true),
            5 => model.cancel_owner(&pool, smith),
            6 => try model.release(&pool, smith),
            7 => model.reset_pending(&pool),
            8 => model.cancel_all(&pool),
            else => try model.ready_mask(&pool, smith),
        }
        try model.check(&pool);
    }
}

test "stream fences: seeded independent bitmap model preserves sync and owner boundaries" {
    try std.testing.fuzz({}, fuzz_fences, .{});
    var random = std.Random.Xoshiro256.init(0xf3ce_510c_5afe_2026);
    var input: [1024]u8 = undefined;
    for (0..256) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_fences({}, &smith);
    }
}
