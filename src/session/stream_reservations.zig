const std = @import("std");

pub const entries_max = 64;
pub const Mask = @Int(.unsigned, entries_max);
pub const Shift = std.math.Log2Int(Mask);
pub const files_max = 65536;
pub const pieces_max = 65536;
pub const ttl_ms_default = 30000;
pub const ttl_ms_max = 300000;
pub const generation_max = std.math.maxInt(u64) >> 8;

pub const Status = enum { pending, active, released, expired, failed };
pub const Options = struct {
    file_index: u32,
    required_first_piece: u32,
    required_end_piece: u32,
    urgent_first_piece: u32,
    urgent_end_piece: u32,
    offset_bytes: u64,
    length_bytes: u64,
    now_ms: i64,
    ttl_ms: u32 = ttl_ms_default,
    revision: u64,
};
pub const Snapshot = struct {
    token: u64 = 0,
    status: Status = .released,
    file_index: u32 = 0,
    required_first_piece: u32 = 0,
    required_end_piece: u32 = 0,
    urgent_first_piece: u32 = 0,
    urgent_end_piece: u32 = 0,
    offset_bytes: u64 = 0,
    length_bytes: u64 = 0,
    expires_ms: i64 = 0,
    revision: u64 = 0,
    applied_revision: u64 = 0,
    failure: ?anyerror = null,
};
const Entry = struct {
    generation: u64 = 0,
    changed_revision: u64 = 0,
    value: Snapshot = .{},
};

pub const Pool = struct {
    entries: [entries_max]Entry = @splat(.{}),

    pub fn admit(self: *Pool, options: Options) !u64 {
        const expires_ms = try validate_options(options);
        var exhausted = false;
        for (&self.entries, 0..) |*entry, index| {
            if (entry.value.status != .released and entry.value.status != .expired) continue;
            if (entry.generation == generation_max) {
                exhausted = true;
                continue;
            }
            entry.generation += 1;
            entry.changed_revision = options.revision;
            const token = (entry.generation << 8) | @as(u64, @intCast(index + 1));
            entry.value = .{
                .token = token,
                .status = .pending,
                .file_index = options.file_index,
                .required_first_piece = options.required_first_piece,
                .required_end_piece = options.required_end_piece,
                .urgent_first_piece = options.urgent_first_piece,
                .urgent_end_piece = options.urgent_end_piece,
                .offset_bytes = options.offset_bytes,
                .length_bytes = options.length_bytes,
                .expires_ms = expires_ms,
                .revision = options.revision,
            };
            return token;
        }
        return if (exhausted)
            error.StreamReservationGenerationExhausted
        else
            error.StreamReservationLimit;
    }

    pub fn snapshot(self: *const Pool, token: u64, now_ms: i64) !Snapshot {
        if (now_ms < 0) return error.InvalidDeadline;
        const index = try token_index(token);
        const entry = self.entries[index];
        const generation = token >> 8;
        if (generation < entry.generation) return error.StaleStreamReservation;
        if (generation != entry.generation) return error.InvalidStreamReservation;
        var value = entry.value;
        if (expirable(value.status) and now_ms >= value.expires_ms) value.status = .expired;
        return value;
    }

    pub fn release(self: *Pool, token: u64, revision: u64) !bool {
        const index = try token_index(token);
        const entry = &self.entries[index];
        const generation = token >> 8;
        if (generation < entry.generation) return false;
        if (generation != entry.generation) return error.InvalidStreamReservation;
        if (!expirable(entry.value.status)) return false;
        if (revision <= entry.changed_revision) return error.InvalidStreamReservationRevision;
        entry.value.status = .released;
        entry.changed_revision = revision;
        return true;
    }

    pub fn release_all(self: *Pool, revision: u64) !Mask {
        var changed: Mask = 0;
        for (self.entries, 0..) |entry, index| {
            if (!expirable(entry.value.status)) continue;
            if (revision <= entry.changed_revision) return error.InvalidStreamReservationRevision;
            changed |= @as(Mask, 1) << @as(Shift, @intCast(index));
        }
        for (&self.entries, 0..) |*entry, index| {
            if (changed & (@as(Mask, 1) << @as(Shift, @intCast(index))) == 0) continue;
            entry.value.status = .released;
            entry.changed_revision = revision;
        }
        return changed;
    }

    pub fn expire(self: *Pool, now_ms: i64, revision: u64) !Mask {
        if (now_ms < 0) return error.InvalidDeadline;
        var changed: Mask = 0;
        for (self.entries, 0..) |entry, index| {
            if (!expirable(entry.value.status) or now_ms < entry.value.expires_ms) continue;
            if (revision <= entry.changed_revision) return error.InvalidStreamReservationRevision;
            changed |= @as(Mask, 1) << @as(Shift, @intCast(index));
        }
        for (&self.entries, 0..) |*entry, index| {
            if (changed & (@as(Mask, 1) << @as(Shift, @intCast(index))) == 0) continue;
            entry.value.status = .expired;
            entry.changed_revision = revision;
        }
        return changed;
    }

    pub fn mark_applied(self: *Pool, cutoff_revision: u64) !void {
        for (&self.entries) |*entry| {
            if (entry.value.status == .pending and entry.value.revision <= cutoff_revision) {
                entry.value.status = .active;
                entry.value.applied_revision = cutoff_revision;
                entry.changed_revision = cutoff_revision;
            }
        }
    }

    pub fn mark_failed(self: *Pool, cutoff_revision: u64, failure: anyerror) !void {
        for (&self.entries) |*entry| {
            if (entry.value.status != .pending or entry.value.revision > cutoff_revision) continue;
            entry.value.status = .failed;
            entry.value.failure = failure;
            entry.changed_revision = cutoff_revision;
        }
    }

    pub fn next_expiry(self: *const Pool) ?i64 {
        var earliest: ?i64 = null;
        for (self.entries) |entry| {
            if (!expirable(entry.value.status)) continue;
            earliest = if (earliest) |value|
                @min(value, entry.value.expires_ms)
            else
                entry.value.expires_ms;
        }
        return earliest;
    }

    pub fn active_mask(self: *const Pool) u64 {
        var mask: u64 = 0;
        for (self.entries) |entry| {
            if (wanted(entry.value.status) and entry.value.file_index < 64)
                mask |= @as(u64, 1) << @as(u6, @intCast(entry.value.file_index));
        }
        return mask;
    }

    pub fn merge_active(self: *const Pool, words: []u64) !void {
        for (self.entries) |entry| {
            if (!wanted(entry.value.status)) continue;
            const index = entry.value.file_index;
            if (index / 64 >= words.len) return error.InvalidFileIndex;
            words[index / 64] |= @as(u64, 1) << @as(u6, @intCast(index % 64));
        }
    }

    pub fn required(self: *const Pool, output: []u8, count: u32) !void {
        if (count > pieces_max) return error.TooManyPieces;
        const length = (count + 7) / 8;
        if (output.len < length) return error.BufferTooSmall;
        const bits = output[0..length];
        if (overlap(bits, std.mem.asBytes(self))) return error.BufferOverlap;
        try validate_padding(bits, count);
        for (self.entries) |entry| {
            if (wanted(entry.value.status) and entry.value.required_end_piece > count)
                return error.InvalidPieceIndex;
        }
        for (self.entries) |entry| {
            if (!wanted(entry.value.status)) continue;
            for (entry.value.required_first_piece..entry.value.required_end_piece) |index| {
                bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
            }
        }
    }

    pub fn overlay(self: *const Pool, output: []u8, urgent: []u8, count: u32) !void {
        if (count > pieces_max) return error.TooManyPieces;
        const length = (count + 7) / 8;
        if (output.len < length or urgent.len < length) return error.BufferTooSmall;
        const selected = output[0..length];
        const priority = urgent[0..length];
        const memory = std.mem.asBytes(self);
        if (overlap(selected, priority) or overlap(selected, memory) or overlap(priority, memory))
            return error.BufferOverlap;
        try validate_padding(selected, count);
        try validate_padding(priority, count);
        for (self.entries) |entry| {
            if (wanted(entry.value.status) and entry.value.urgent_end_piece > count)
                return error.InvalidPieceIndex;
        }
        for (self.entries) |entry| {
            if (!wanted(entry.value.status)) continue;
            for (entry.value.urgent_first_piece..entry.value.urgent_end_piece) |index| {
                const bit = @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
                selected[index / 8] |= bit;
                priority[index / 8] |= bit;
            }
        }
    }
};

fn validate_options(options: Options) !i64 {
    if (options.revision == 0) return error.InvalidStreamReservationRevision;
    if (options.file_index >= files_max) return error.InvalidFileIndex;
    if (options.required_first_piece >= options.required_end_piece or
        options.urgent_first_piece > options.required_first_piece or
        options.urgent_end_piece < options.required_end_piece or
        options.urgent_end_piece > pieces_max) return error.InvalidRange;
    if (options.length_bytes == 0) return error.InvalidRange;
    _ = try std.math.add(u64, options.offset_bytes, options.length_bytes);
    if (options.ttl_ms == 0 or options.ttl_ms > ttl_ms_max) return error.InvalidTimeout;
    if (options.now_ms < 0) return error.InvalidDeadline;
    return std.math.add(i64, options.now_ms, options.ttl_ms) catch error.TimerOverflow;
}

fn token_index(token: u64) !usize {
    const index: u8 = @truncate(token);
    if (index == 0 or index > entries_max or token >> 8 == 0)
        return error.InvalidStreamReservation;
    return index - 1;
}

fn wanted(status: Status) bool {
    return status == .pending or status == .active;
}

fn expirable(status: Status) bool {
    return wanted(status) or status == .failed;
}

fn validate_padding(bits: []const u8, count: u32) !void {
    if (count % 8 == 0) return;
    const unused: u3 = @intCast(8 - count % 8);
    if (bits[bits.len - 1] & ((@as(u8, 1) << unused) - 1) != 0)
        return error.InvalidBitfield;
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

test "stream reservations: admission application and idempotent release preserve public status" {
    var pool: Pool = .{};
    const token = try pool.admit(.{
        .file_index = 5,
        .required_first_piece = 2,
        .required_end_piece = 3,
        .urgent_first_piece = 1,
        .urgent_end_piece = 5,
        .offset_bytes = 100,
        .length_bytes = 200,
        .now_ms = 1000,
        .revision = 1,
    });
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(token, 1000)).status);
    try std.testing.expectEqual(@as(i64, 31000), pool.next_expiry().?);
    try std.testing.expectEqual(@as(u64, 1) << 5, pool.active_mask());
    try std.testing.expectEqual(@as(u64, 0), (try pool.snapshot(token, 1000)).applied_revision);
    try pool.mark_applied(1);
    try std.testing.expectEqual(@as(u64, 1), (try pool.snapshot(token, 1000)).applied_revision);
    try std.testing.expectEqual(Status.active, (try pool.snapshot(token, 1000)).status);
    try std.testing.expect(try pool.release(token, 2));
    try std.testing.expectEqual(Status.released, (try pool.snapshot(token, 1001)).status);
    try std.testing.expect(!try pool.release(token, 3));
    try std.testing.expectEqual(@as(u64, 0), pool.active_mask());
    try std.testing.expect(pool.next_expiry() == null);
}

fn test_options(revision: u64) Options {
    return .{
        .file_index = 0,
        .required_first_piece = 0,
        .required_end_piece = 1,
        .urgent_first_piece = 0,
        .urgent_end_piece = 1,
        .offset_bytes = 0,
        .length_bytes = 1,
        .now_ms = 0,
        .revision = revision,
    };
}

test "stream reservations: expiration batches pending and applied tokens at the exact boundary" {
    var pool: Pool = .{};
    var options = test_options(1);
    options.ttl_ms = 10;
    const first = try pool.admit(options);
    options.now_ms = 1;
    options.ttl_ms = 20;
    options.revision = 2;
    const second = try pool.admit(options);
    try pool.mark_applied(1);
    try std.testing.expectEqual(Status.active, (try pool.snapshot(first, 9)).status);
    try std.testing.expectEqual(Status.expired, (try pool.snapshot(first, 10)).status);
    try std.testing.expectEqual(@as(Mask, 1), try pool.expire(10, 3));
    try std.testing.expectEqual(@as(Mask, 0), try pool.expire(10, 4));
    try std.testing.expect(!try pool.release(first, 4));
    try std.testing.expectEqual(@as(i64, 21), pool.next_expiry().?);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(second, 20)).status);
    try std.testing.expectEqual(@as(Mask, 2), try pool.expire(21, 5));
    try std.testing.expectEqual(Status.expired, (try pool.snapshot(second, 21)).status);
    try std.testing.expectEqual(@as(u64, 0), pool.active_mask());
    try std.testing.expect(pool.next_expiry() == null);
}

test "stream reservations: stale releases cannot affect replacement tokens and capacity is fixed" {
    var pool: Pool = .{};
    const previous = try pool.admit(test_options(1));
    try std.testing.expect(try pool.release(previous, 2));
    const replacement = try pool.admit(test_options(3));
    try std.testing.expect(previous != replacement);
    try std.testing.expectEqual(@as(u8, @truncate(previous)), @as(u8, @truncate(replacement)));
    try std.testing.expect(!try pool.release(previous, 4));
    try std.testing.expectError(error.StaleStreamReservation, pool.snapshot(previous, 0));
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(replacement, 0)).status);
    var tokens: [entries_max]u64 = undefined;
    tokens[0] = replacement;
    for (tokens[1..], 0..) |*token, index| token.* = try pool.admit(test_options(index + 4));
    try std.testing.expectError(error.StreamReservationLimit, pool.admit(test_options(100)));
    for (tokens) |token| try std.testing.expect(try pool.release(token, 100));
    try std.testing.expectEqual(@as(u64, 0), pool.active_mask());
}

test "stream reservations: invalid revisions leave admission and applied intent unchanged" {
    var pool: Pool = .{};
    try std.testing.expectError(
        error.InvalidStreamReservationRevision,
        pool.admit(test_options(0)),
    );
    const token = try pool.admit(test_options(1));
    try pool.mark_applied(4);
    try std.testing.expectError(error.InvalidStreamReservationRevision, pool.release(token, 3));
    try std.testing.expectError(error.InvalidStreamReservationRevision, pool.release(token, 4));
    try std.testing.expectError(error.InvalidStreamReservationRevision, pool.expire(30000, 4));
    try std.testing.expectEqual(Status.active, (try pool.snapshot(token, 0)).status);
    try std.testing.expect(try pool.release(token, 5));
    try std.testing.expectEqual(@as(u64, 1), (try pool.snapshot(token, 0)).revision);
    var options = test_options(6);
    options.ttl_ms = 1;
    const next = try pool.admit(options);
    try std.testing.expectError(error.InvalidStreamReservationRevision, pool.expire(1, 6));
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(next, 0)).status);
    _ = try pool.expire(1, 7);
    try std.testing.expectEqual(@as(u64, 6), (try pool.snapshot(next, 1)).revision);
}

test "stream reservations: failed barriers preserve previous active entries and newer admissions" {
    var pool: Pool = .{};
    var options = test_options(1);
    const active = try pool.admit(options);
    try pool.mark_applied(1);
    options.file_index = 1;
    options.revision = 2;
    const failed = try pool.admit(options);
    options.file_index = 2;
    options.revision = 3;
    const newer = try pool.admit(options);
    try pool.mark_failed(2, error.NoSpaceLeft);
    const failure = try pool.snapshot(failed, 0);
    try std.testing.expectEqual(Status.failed, failure.status);
    try std.testing.expectEqual(error.NoSpaceLeft, failure.failure.?);
    try std.testing.expectEqual(@as(u64, 0), failure.applied_revision);
    try std.testing.expectEqual(Status.active, (try pool.snapshot(active, 0)).status);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(newer, 0)).status);
    try std.testing.expectEqual(@as(u64, 5), pool.active_mask());
    try pool.mark_applied(2);
    try std.testing.expectEqual(Status.failed, (try pool.snapshot(failed, 0)).status);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(newer, 0)).status);
    try pool.mark_applied(4);
    try std.testing.expectEqual(@as(u64, 4), (try pool.snapshot(newer, 0)).applied_revision);
    try std.testing.expectEqual(@as(u64, 3), (try pool.snapshot(newer, 0)).revision);
    try std.testing.expect(try pool.release(failed, 5));
    try std.testing.expectEqual(error.NoSpaceLeft, (try pool.snapshot(failed, 0)).failure.?);
    try std.testing.expect(try pool.release(active, 5));
    const replacement = try pool.admit(test_options(6));
    try pool.mark_failed(4, error.AccessDenied);
    try pool.mark_applied(4);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(replacement, 0)).status);
    try std.testing.expect((try pool.snapshot(replacement, 0)).failure == null);
}

test "stream reservations: hostile admission bounds and unknown tokens leave the pool untouched" {
    var pool: Pool = .{};
    const failures = [_]anyerror{
        error.InvalidFileIndex, error.InvalidRange,   error.InvalidRange,
        error.InvalidRange,     error.InvalidRange,   error.InvalidRange,
        error.Overflow,         error.InvalidTimeout, error.InvalidTimeout,
        error.InvalidDeadline,  error.TimerOverflow,  error.InvalidStreamReservationRevision,
    };
    for (failures, 0..) |failure, index| {
        var options = test_options(1);
        switch (index) {
            0 => options.file_index = files_max,
            1 => options.required_first_piece = 1,
            2 => options.required_end_piece = 0,
            3 => options.urgent_first_piece = 1,
            4 => options.urgent_end_piece = pieces_max + 1,
            5 => options.length_bytes = 0,
            6 => options.offset_bytes = std.math.maxInt(u64),
            7 => options.ttl_ms = 0,
            8 => options.ttl_ms = ttl_ms_max + 1,
            9 => options.now_ms = -1,
            10 => options.now_ms = std.math.maxInt(i64),
            11 => options.revision = 0,
            else => return error.InvalidTestCase,
        }
        try std.testing.expectError(failure, pool.admit(options));
        try std.testing.expectEqual(@as(u64, 0), pool.active_mask());
        try std.testing.expect(pool.next_expiry() == null);
    }
    const token = try pool.admit(test_options(1));
    const before = try pool.snapshot(token, 0);
    for ([_]u64{ 0, 1, 256, 273, token + 256 }) |invalid| {
        try std.testing.expectError(error.InvalidStreamReservation, pool.snapshot(invalid, 0));
        try std.testing.expectError(error.InvalidStreamReservation, pool.release(invalid, 2));
    }
    try std.testing.expectError(error.InvalidDeadline, pool.snapshot(token, -1));
    try std.testing.expectError(error.InvalidDeadline, pool.expire(-1, 2));
    try std.testing.expectEqual(before, try pool.snapshot(token, 0));
}

test "stream reservations: disjoint urgent overlays preserve persistent bits and holes" {
    var pool: Pool = .{};
    var options = test_options(1);
    options.file_index = 63;
    options.required_first_piece = 2;
    options.required_end_piece = 3;
    options.urgent_first_piece = 1;
    options.urgent_end_piece = 5;
    const first = try pool.admit(options);
    options = test_options(2);
    options.required_first_piece = 7;
    options.required_end_piece = 8;
    options.urgent_first_piece = 6;
    options.urgent_end_piece = 8;
    _ = try pool.admit(options);
    var selected: [1]u8 = .{0x80};
    var urgent: [1]u8 = .{0};
    try pool.overlay(&selected, &urgent, 8);
    try std.testing.expectEqual(@as(u8, 0xfb), selected[0]);
    try std.testing.expectEqual(@as(u8, 0x7b), urgent[0]);
    try std.testing.expectEqual((@as(u64, 1) << 63) | 1, pool.active_mask());
    try pool.mark_applied(2);
    try std.testing.expect(try pool.release(first, 3));
    selected[0] = 0x80;
    urgent[0] = 0;
    try pool.overlay(&selected, &urgent, 8);
    try std.testing.expectEqual(@as(u8, 0x83), selected[0]);
    try std.testing.expectEqual(@as(u8, 0x03), urgent[0]);
}

test "stream reservations: pause releases the whole batch without resetting token generations" {
    var pool: Pool = .{};
    const first = try pool.admit(test_options(1));
    try pool.mark_applied(1);
    const failed = try pool.admit(test_options(2));
    try pool.mark_failed(2, error.NoSpaceLeft);
    const pending = try pool.admit(test_options(3));
    try std.testing.expectError(error.InvalidStreamReservationRevision, pool.release_all(2));
    try std.testing.expectEqual(Status.active, (try pool.snapshot(first, 0)).status);
    try std.testing.expectEqual(Status.failed, (try pool.snapshot(failed, 0)).status);
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(pending, 0)).status);
    try std.testing.expectEqual(@as(Mask, 7), try pool.release_all(4));
    try std.testing.expectEqual(@as(Mask, 0), try pool.release_all(4));
    for ([_]u64{ first, failed, pending }) |token| {
        try std.testing.expectEqual(Status.released, (try pool.snapshot(token, 0)).status);
    }
    const replacement = try pool.admit(test_options(5));
    try std.testing.expect(replacement != first);
    try std.testing.expect(!try pool.release(first, 0));
    try std.testing.expectEqual(Status.pending, (try pool.snapshot(replacement, 0)).status);
}

test "stream reservations: required keeps ahead independent and unions independent readers" {
    var pool: Pool = .{};
    var options = test_options(1);
    options.required_first_piece = 2;
    options.required_end_piece = 3;
    options.urgent_first_piece = 1;
    options.urgent_end_piece = 8;
    const first = try pool.admit(options);
    options.required_first_piece = 6;
    options.required_end_piece = 7;
    options.revision = 2;
    _ = try pool.admit(options);
    var bits: [1]u8 = .{0x80};
    try pool.required(&bits, 8);
    try std.testing.expectEqual(@as(u8, 0xa2), bits[0]);
    _ = try pool.release(first, 3);
    bits[0] = 0;
    try pool.required(&bits, 8);
    try std.testing.expectEqual(@as(u8, 0x02), bits[0]);
}
test "stream reservations: bitmap validation and aliases fail before touching either output" {
    var pool: Pool = .{};
    var options = test_options(1);
    options.required_first_piece = 3;
    options.required_end_piece = 4;
    options.urgent_first_piece = 2;
    options.urgent_end_piece = 8;
    _ = try pool.admit(options);
    var selected: [1]u8 = .{0x80};
    var urgent: [1]u8 = .{0};
    try std.testing.expectError(error.BufferTooSmall, pool.overlay(&.{}, &urgent, 8));
    try std.testing.expectError(error.BufferTooSmall, pool.overlay(&selected, &.{}, 8));
    try std.testing.expectError(
        error.TooManyPieces,
        pool.overlay(&selected, &urgent, pieces_max + 1),
    );
    try std.testing.expectError(error.BufferOverlap, pool.overlay(&selected, &selected, 8));
    const before = pool;
    try std.testing.expectError(
        error.BufferOverlap,
        pool.overlay(std.mem.asBytes(&pool)[0..1], &urgent, 8),
    );
    try std.testing.expectEqualDeep(before, pool);
    try std.testing.expectError(error.BufferTooSmall, pool.required(&.{}, 8));
    try std.testing.expectError(error.TooManyPieces, pool.required(&selected, pieces_max + 1));
    try std.testing.expectError(
        error.BufferOverlap,
        pool.required(std.mem.asBytes(&pool)[0..1], 8),
    );
    try std.testing.expectEqualDeep(before, pool);
    try std.testing.expectError(error.InvalidPieceIndex, pool.required(&selected, 3));
    try std.testing.expectError(error.InvalidPieceIndex, pool.overlay(&selected, &urgent, 7));
    selected[0] = 0x81;
    try std.testing.expectError(error.InvalidBitfield, pool.required(&selected, 7));
    try std.testing.expectError(error.InvalidBitfield, pool.overlay(&selected, &urgent, 7));
    selected[0] = 0x80;
    urgent[0] = 0x01;
    try std.testing.expectError(error.InvalidBitfield, pool.overlay(&selected, &urgent, 7));
    try std.testing.expectEqual(@as(u8, 0x80), selected[0]);
    try std.testing.expectEqual(@as(u8, 0x01), urgent[0]);
}

test "stream reservations: full native bitmap and maximum lifetime stay bounded" {
    var pool: Pool = .{};
    var options = test_options(1);
    options.file_index = 63;
    options.required_first_piece = pieces_max - 1;
    options.required_end_piece = pieces_max;
    options.urgent_first_piece = pieces_max - 1;
    options.urgent_end_piece = pieces_max;
    options.offset_bytes = std.math.maxInt(u64) - 1;
    options.now_ms = std.math.maxInt(i64) - ttl_ms_max;
    options.ttl_ms = ttl_ms_max;
    const token = try pool.admit(options);
    var selected: [pieces_max / 8]u8 = @splat(0);
    var urgent: [pieces_max / 8]u8 = @splat(0);
    try pool.overlay(&selected, &urgent, pieces_max);
    try std.testing.expectEqual(@as(u8, 1), selected[selected.len - 1]);
    try std.testing.expectEqualSlices(u8, &selected, &urgent);
    try std.testing.expect(std.mem.allEqual(u8, selected[0 .. selected.len - 1], 0));
    try std.testing.expectEqual(std.math.maxInt(i64), pool.next_expiry().?);
    _ = try pool.expire(std.math.maxInt(i64), 2);
    try std.testing.expectEqual(
        Status.expired,
        (try pool.snapshot(token, std.math.maxInt(i64))).status,
    );
    try std.testing.expectEqual(@as(u64, 0), pool.active_mask());
}

const ModelEntry = struct {
    options: Options,
    token: u64,
    status: Status = .pending,
    applied_revision: u64 = 0,
    failure: ?anyerror = null,
    superseded: bool = false,
};

const Model = struct {
    pool: Pool = .{},
    history: [64]ModelEntry = undefined,
    length: usize = 0,
    now_ms: i64 = 0,
    revision: u64 = 0,

    fn add(self: *Model, smith: *std.testing.Smith) !void {
        var count: usize = 0;
        for (self.history[0..self.length]) |entry| {
            if (!entry.superseded and model_live(entry.status)) count += 1;
        }
        var options = test_options(self.revision);
        options.now_ms = self.now_ms;
        options.ttl_ms = 1 + @as(u32, @intCast(smith.index(60)));
        options.file_index = @intCast(smith.index(files_max));
        options.required_first_piece = @intCast(smith.index(32));
        options.required_end_piece = options.required_first_piece + 1;
        const first: u32 = @intCast(smith.index(32));
        options.urgent_first_piece = @min(options.required_first_piece, first);
        const end: u32 = 1 + @as(u32, @intCast(smith.index(32)));
        options.urgent_end_piece = @max(options.required_end_piece, end);
        if (count == entries_max) {
            try std.testing.expectError(error.StreamReservationLimit, self.pool.admit(options));
            return;
        }
        const token = try self.pool.admit(options);
        for (self.history[0..self.length]) |*entry| {
            if (@as(u8, @truncate(entry.token)) == @as(u8, @truncate(token))) {
                try std.testing.expect(!model_live(entry.status) or entry.superseded);
                entry.superseded = true;
            }
        }
        self.history[self.length] = .{ .options = options, .token = token };
        self.length += 1;
    }

    fn step(self: *Model, smith: *std.testing.Smith) !void {
        self.revision += 1;
        self.now_ms += @intCast(smith.index(20));
        const operation = smith.index(7);
        if (operation <= 1) return self.add(smith);
        const cutoff = smith.index(@intCast(self.revision + 1));
        if (operation == 2 or operation == 3) {
            if (operation == 2)
                try self.pool.mark_applied(cutoff)
            else
                try self.pool.mark_failed(cutoff, error.NoSpaceLeft);
            for (self.history[0..self.length]) |*entry| {
                if (entry.superseded or entry.status != .pending or
                    entry.options.revision > cutoff) continue;
                entry.status = if (operation == 2) .active else .failed;
                if (operation == 2)
                    entry.applied_revision = cutoff
                else
                    entry.failure = error.NoSpaceLeft;
            }
        } else if (operation == 4 and self.length != 0) {
            const entry = &self.history[smith.index(self.length)];
            const changed = !entry.superseded and model_live(entry.status);
            try std.testing.expectEqual(changed, try self.pool.release(entry.token, self.revision));
            if (changed) entry.status = .released;
        } else if (operation >= 5) {
            const actual = if (operation == 5)
                try self.pool.expire(self.now_ms, self.revision)
            else
                try self.pool.release_all(self.revision);
            var expected: Mask = 0;
            for (self.history[0..self.length]) |*entry| {
                const expires = entry.options.now_ms + entry.options.ttl_ms;
                if (entry.superseded or !model_live(entry.status) or
                    (operation == 5 and self.now_ms < expires)) continue;
                expected |= @as(Mask, 1) << @as(Shift, @intCast((entry.token & 255) - 1));
                entry.status = if (operation == 5) .expired else .released;
            }
            try std.testing.expectEqual(expected, actual);
        }
    }

    fn verify(self: *const Model) !void {
        var expected_mask: u64 = 0;
        var next: ?i64 = null;
        var selected: [4]u8 = .{ 0x80, 0, 0, 0 };
        var urgent: [4]u8 = @splat(0);
        var expected_selected = selected;
        var expected_urgent = urgent;
        var required: [4]u8 = @splat(0);
        var expected_required = required;
        for (self.history[0..self.length]) |entry| {
            if (entry.superseded) {
                try std.testing.expectError(
                    error.StaleStreamReservation,
                    self.pool.snapshot(entry.token, self.now_ms),
                );
                continue;
            }
            const expires = entry.options.now_ms + entry.options.ttl_ms;
            const actual = try self.pool.snapshot(entry.token, self.now_ms);
            const status = if (model_live(entry.status) and self.now_ms >= expires)
                Status.expired
            else
                entry.status;
            try std.testing.expectEqual(status, actual.status);
            try std.testing.expectEqual(entry.failure, actual.failure);
            try std.testing.expectEqual(entry.options.revision, actual.revision);
            try std.testing.expectEqual(entry.applied_revision, actual.applied_revision);
            try std.testing.expectEqual(expires, actual.expires_ms);
            if (model_live(entry.status))
                next = if (next) |value| @min(value, expires) else expires;
            if (entry.status != .pending and entry.status != .active) continue;
            expected_mask |= @as(u64, 1) << @as(u6, @intCast(entry.options.file_index));
            for (entry.options.required_first_piece..entry.options.required_end_piece) |index| {
                expected_required[index / 8] |= @as(u8, 128) >> @as(u3, @intCast(index % 8));
            }
            for (entry.options.urgent_first_piece..entry.options.urgent_end_piece) |index| {
                expected_selected[index / 8] |= @as(u8, 128) >> @as(u3, @intCast(index % 8));
                expected_urgent[index / 8] |= @as(u8, 128) >> @as(u3, @intCast(index % 8));
            }
        }
        try self.pool.overlay(&selected, &urgent, 32);
        try self.pool.required(&required, 32);
        try std.testing.expectEqualSlices(u8, &expected_required, &required);
        try std.testing.expectEqualSlices(u8, &expected_selected, &selected);
        try std.testing.expectEqualSlices(u8, &expected_urgent, &urgent);
        try std.testing.expectEqual(expected_mask, self.pool.active_mask());
        try std.testing.expectEqual(next, self.pool.next_expiry());
    }
};

fn model_live(status: Status) bool {
    return status != .released and status != .expired;
}

fn fuzz_pool(_: void, smith: *std.testing.Smith) !void {
    var model: Model = .{};
    for (0..64) |_| {
        try model.step(smith);
        try model.verify();
    }
}

test "stream reservations: seeded lifetime model and fuzz preserve bounded independent intents" {
    try std.testing.fuzz({}, fuzz_pool, .{});
    var random = std.Random.Xoshiro256.init(0x571e_a061_1630_0026);
    var input: [4096]u8 = undefined;
    for (0..256) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_pool({}, &smith);
    }
}

test "stream reservations: exhausted generations never alias an ancient token" {
    var pool: Pool = .{};
    for (&pool.entries) |*entry| entry.generation = generation_max;
    const before = pool;
    try std.testing.expectError(
        error.StreamReservationGenerationExhausted,
        pool.admit(test_options(1)),
    );
    try std.testing.expectEqualDeep(before, pool);
    pool.entries[0].generation = generation_max - 1;
    const token = try pool.admit(test_options(1));
    try std.testing.expectEqual(generation_max, token >> 8);
    try std.testing.expect(try pool.release(token, 2));
    try std.testing.expectError(
        error.StreamReservationGenerationExhausted,
        pool.admit(test_options(3)),
    );
    try std.testing.expectEqual(Status.released, (try pool.snapshot(token, 0)).status);
}
