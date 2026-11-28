const std = @import("std");
const reservation = @import("stream_reservations.zig");

pub const pieces_max = reservation.pieces_max;
pub const bytes_max = pieces_max / 8;
pub const Buffers = struct {
    wanted: []u8,
    required: []u8,
    urgent: []u8,
    verified: []const u8,
};
pub const Options = struct { piece_count: u32, buffers: Buffers };
pub const Scan = struct { mask: []const u8, verified: []const u8, piece_count: u32 };

pub const Plan = struct {
    piece_count: u32,
    buffers: Buffers,
    revision: u64 = 1,
    reservations: reservation.Pool = .{},

    pub fn init(options: Options) !Plan {
        try validate_layout(options.buffers, options.piece_count);
        @memset(options.buffers.required, 0);
        @memset(options.buffers.urgent, 0);
        return .{ .piece_count = options.piece_count, .buffers = options.buffers };
    }

    pub fn rebuild(self: *Plan, pool: *const reservation.Pool, revision: u64) !void {
        try self.validate();
        if (revision == 0 or revision < self.revision)
            return error.InvalidStreamReservationRevision;
        try validate_pool(pool, self.piece_count, revision);
        for (outputs(self.buffers)) |output| {
            if (overlap(output, std.mem.asBytes(pool))) return error.OverlappingBuffers;
        }
        var stage: [bytes_max * 3]u8 = undefined;
        const length = self.buffers.wanted.len;
        const wanted = stage[0..length];
        const required = stage[bytes_max..][0..length];
        const urgent = stage[bytes_max * 2 ..][0..length];
        @memcpy(wanted, self.buffers.wanted);
        @memset(required, 0);
        @memset(urgent, 0);
        try pool.required(required, self.piece_count);
        try pool.overlay(wanted, urgent, self.piece_count);
        @memcpy(self.buffers.wanted, wanted);
        @memcpy(self.buffers.required, required);
        @memcpy(self.buffers.urgent, urgent);
        self.reservations = pool.*;
        self.revision = revision;
    }

    pub fn remaining(self: *const Plan) !u32 {
        try self.validate();
        var count: u32 = 0;
        for (self.buffers.wanted, self.buffers.verified) |wanted, verified| {
            count += @popCount(wanted & ~verified);
        }
        return count;
    }

    fn validate(self: *const Plan) !void {
        try validate_layout(self.buffers, self.piece_count);
        try validate_bits(self.buffers.wanted, self.piece_count);
        try validate_bits(self.buffers.verified, self.piece_count);
        for (outputs(self.buffers)) |output| {
            if (overlap(output, std.mem.asBytes(self))) return error.OverlappingBuffers;
        }
    }
};

pub fn next_in_mask(options: Scan, cursor: *u32) !?u32 {
    try validate_bits(options.mask, options.piece_count);
    try validate_bits(options.verified, options.piece_count);
    const cursor_bytes = std.mem.asBytes(cursor);
    if (overlap(cursor_bytes, options.mask) or overlap(cursor_bytes, options.verified))
        return error.OverlappingBuffers;
    if (cursor.* > options.piece_count) return error.InvalidPieceIndex;
    while (cursor.* < options.piece_count) {
        const piece = cursor.*;
        cursor.* += 1;
        const byte = piece / 8;
        const bit = @as(u8, 0x80) >> @as(u3, @intCast(piece % 8));
        if (options.mask[byte] & bit != 0 and options.verified[byte] & bit == 0) return piece;
    }
    return null;
}

fn outputs(buffers: Buffers) [3][]u8 {
    return .{ buffers.wanted, buffers.required, buffers.urgent };
}

fn validate_layout(buffers: Buffers, piece_count: u32) !void {
    if (piece_count > pieces_max) return error.TooManyPieces;
    const length = (piece_count + 7) / 8;
    if (buffers.verified.len < length) return error.BufferTooSmall;
    if (buffers.verified.len != length) return error.InvalidBuffers;
    const mutable = outputs(buffers);
    for (mutable, 0..) |output, index| {
        if (output.len < length) return error.BufferTooSmall;
        if (output.len != length) return error.InvalidBuffers;
        if (overlap(output, buffers.verified)) return error.OverlappingBuffers;
        for (mutable[index + 1 ..]) |other| {
            if (overlap(output, other)) return error.OverlappingBuffers;
        }
    }
}

fn validate_bits(bits: []const u8, piece_count: u32) !void {
    if (piece_count > pieces_max) return error.TooManyPieces;
    const length = (piece_count + 7) / 8;
    if (bits.len < length) return error.BufferTooSmall;
    if (bits.len != length) return error.InvalidBuffers;
    if (piece_count % 8 != 0) {
        const unused: u3 = @intCast(8 - piece_count % 8);
        if (bits[length - 1] & ((@as(u8, 1) << unused) - 1) != 0)
            return error.InvalidBitfield;
    }
}

fn validate_pool(pool: *const reservation.Pool, piece_count: u32, revision: u64) !void {
    for (pool.entries) |entry| {
        const value = entry.value;
        if (value.status != .pending and value.status != .active) continue;
        if (value.required_first_piece >= value.required_end_piece or
            value.urgent_first_piece > value.required_first_piece or
            value.urgent_end_piece < value.required_end_piece or
            value.urgent_end_piece > piece_count) return error.InvalidPieceIndex;
        if (value.revision == 0 or value.revision > revision)
            return error.InvalidStreamReservationRevision;
    }
}

fn overlap(first: []const u8, second: []const u8) bool {
    if (first.len == 0 or second.len == 0) return false;
    const a = @intFromPtr(first.ptr);
    const b = @intFromPtr(second.ptr);
    return if (a <= b) b - a < first.len else a - b < second.len;
}

test "stream plan: an ignored file becomes required and urgent with bounded anticipation" {
    var wanted: [1]u8 = .{0};
    var required: [1]u8 = .{0};
    var urgent: [1]u8 = .{0};
    var verified: [1]u8 = .{0};
    var plan = try Plan.init(.{
        .piece_count = 8,
        .buffers = .{
            .wanted = &wanted,
            .required = &required,
            .urgent = &urgent,
            .verified = &verified,
        },
    });
    var pool: reservation.Pool = .{};
    _ = try pool.admit(.{
        .file_index = 0,
        .required_first_piece = 2,
        .required_end_piece = 3,
        .urgent_first_piece = 2,
        .urgent_end_piece = 4,
        .offset_bytes = 0,
        .length_bytes = 1,
        .now_ms = 0,
        .revision = 1,
    });
    try plan.rebuild(&pool, 1);
    try std.testing.expectEqualSlices(u8, &.{0x20}, &required);
    try std.testing.expectEqualSlices(u8, &.{0x30}, &urgent);
    try std.testing.expectEqualSlices(u8, &.{0x30}, &wanted);
    try std.testing.expectEqual(@as(u32, 2), try plan.remaining());
    verified[0] = 0x20;
    try std.testing.expectEqual(@as(u32, 1), try plan.remaining());
    var cursor: u32 = 0;
    try std.testing.expectEqual(@as(?u32, 3), try next_in_mask(.{
        .mask = &urgent,
        .verified = &verified,
        .piece_count = 8,
    }, &cursor));
    try std.testing.expectEqual(@as(u32, 4), cursor);
    try std.testing.expectEqual(@as(?u32, null), try next_in_mask(.{
        .mask = &urgent,
        .verified = &verified,
        .piece_count = 8,
    }, &cursor));
    try std.testing.expectEqual(@as(u32, 8), cursor);
}

test "stream plan: init reads no source bitmap and initializes only discarded outputs" {
    var wanted: [1]u8 = undefined;
    var required: [1]u8 = undefined;
    var urgent: [1]u8 = undefined;
    var verified: [1]u8 = undefined;
    const plan = try Plan.init(.{
        .piece_count = 1,
        .buffers = .{
            .wanted = &wanted,
            .required = &required,
            .urgent = &urgent,
            .verified = &verified,
        },
    });
    try std.testing.expectEqualSlices(u8, &.{0}, &required);
    try std.testing.expectEqualSlices(u8, &.{0}, &urgent);
    wanted[0] = 0x80;
    verified[0] = 0;
    try std.testing.expectEqual(@as(u32, 1), try plan.remaining());
}

fn range(revision: u64, first: u32, end: u32, urgent_end: u32) reservation.Options {
    return .{
        .file_index = 0,
        .required_first_piece = first,
        .required_end_piece = end,
        .urgent_first_piece = first,
        .urgent_end_piece = urgent_end,
        .offset_bytes = 0,
        .length_bytes = 1,
        .now_ms = 0,
        .revision = revision,
    };
}

const Fixture = struct {
    wanted: [1]u8 = .{0x80},
    required: [1]u8 = .{0},
    urgent: [1]u8 = .{0},
    verified: [1]u8 = .{0},

    fn plan(self: *Fixture, count: u32) !Plan {
        return Plan.init(.{
            .piece_count = count,
            .buffers = .{
                .wanted = &self.wanted,
                .required = &self.required,
                .urgent = &self.urgent,
                .verified = &self.verified,
            },
        });
    }
};

test "stream plan: an invalid reservation range leaves every output and revision unchanged" {
    var fixture: Fixture = .{};
    var plan = try fixture.plan(8);
    fixture.required[0] = 0xff;
    fixture.urgent[0] = 0xff;
    var pool: reservation.Pool = .{};
    const ticket = try pool.admit(range(1, 2, 3, 9));
    const before = plan;
    const before_buffers = fixture;
    try std.testing.expectError(error.InvalidPieceIndex, plan.rebuild(&pool, 1));
    try std.testing.expectEqualDeep(before, plan);
    try std.testing.expectEqualDeep(before_buffers, fixture);
    try std.testing.expect(try pool.release(ticket, 2));
    try plan.rebuild(&pool, 2);
    try std.testing.expectEqualSlices(u8, &.{0x80}, &fixture.wanted);
    try std.testing.expectEqualSlices(u8, &.{0}, &fixture.required);
    try std.testing.expectEqualSlices(u8, &.{0}, &fixture.urgent);
}

test "stream plan: Table base survives overlays and caller rebuilding removes released ranges" {
    var fixture: Fixture = .{};
    var plan = try fixture.plan(8);
    var pool: reservation.Pool = .{};
    const ticket = try pool.admit(range(1, 2, 3, 4));
    try plan.rebuild(&pool, 1);
    try std.testing.expectEqualSlices(u8, &.{0xb0}, &fixture.wanted);
    try std.testing.expect(try pool.release(ticket, 2));
    fixture.wanted[0] = 0x80;
    try plan.rebuild(&pool, 2);
    try std.testing.expectEqualSlices(u8, &.{0x80}, &fixture.wanted);
    try std.testing.expectEqualSlices(u8, &.{0}, &fixture.required);
    try std.testing.expectEqualSlices(u8, &.{0}, &fixture.urgent);
    _ = try pool.admit(range(3, 4, 5, 6));
    try plan.rebuild(&pool, 3);
    const before = fixture;
    try plan.rebuild(&plan.reservations, 3);
    try std.testing.expectEqualDeep(before, fixture);
    try std.testing.expectEqualSlices(u8, &.{0x8c}, &fixture.wanted);
}

test "stream plan: padding is checked only for read inputs and dirty outputs are discarded" {
    var fixture: Fixture = .{};
    fixture.wanted[0] = 0xff;
    fixture.verified[0] = 0xff;
    var plan = try fixture.plan(1);
    var pool: reservation.Pool = .{};
    var before = fixture;
    try std.testing.expectError(error.InvalidBitfield, plan.rebuild(&pool, 1));
    try std.testing.expectEqualDeep(before, fixture);
    fixture.wanted[0] = 0x80;
    before = fixture;
    try std.testing.expectError(error.InvalidBitfield, plan.rebuild(&pool, 1));
    try std.testing.expectEqualDeep(before, fixture);
    fixture.verified[0] = 0;
    fixture.required[0] = 0xff;
    fixture.urgent[0] = 0xff;
    try plan.rebuild(&pool, 1);
    try std.testing.expectEqualSlices(u8, &.{0x80}, &fixture.wanted);
    try std.testing.expectEqualSlices(u8, &.{0}, &fixture.required);
    try std.testing.expectEqualSlices(u8, &.{0}, &fixture.urgent);
}

test "stream plan: aliased outputs and verified views fail init without modifying either" {
    var bytes: [4]u8 = @splat(0x55);
    const before = bytes;
    const base: Buffers = .{
        .wanted = bytes[0..1],
        .required = bytes[1..2],
        .urgent = bytes[2..3],
        .verified = bytes[3..4],
    };
    var invalid = base;
    invalid.required = invalid.wanted;
    try std.testing.expectError(error.OverlappingBuffers, Plan.init(.{
        .piece_count = 8,
        .buffers = invalid,
    }));
    invalid = base;
    invalid.urgent = invalid.required;
    try std.testing.expectError(error.OverlappingBuffers, Plan.init(.{
        .piece_count = 8,
        .buffers = invalid,
    }));
    invalid = base;
    invalid.verified = invalid.urgent;
    try std.testing.expectError(error.OverlappingBuffers, Plan.init(.{
        .piece_count = 8,
        .buffers = invalid,
    }));
    try std.testing.expectEqualSlices(u8, &before, &bytes);
}

test "stream plan: outputs may alias neither the input pool nor the plan itself" {
    var fixture: Fixture = .{};
    var plan = try fixture.plan(8);
    var pool: reservation.Pool = .{};
    _ = try pool.admit(range(1, 2, 3, 4));
    const saved_wanted = plan.buffers.wanted;
    plan.buffers.wanted = std.mem.asBytes(&pool)[0..1];
    const before_pool = pool;
    const before = fixture;
    try std.testing.expectError(error.OverlappingBuffers, plan.rebuild(&pool, 1));
    try std.testing.expectEqualDeep(before_pool, pool);
    try std.testing.expectEqualDeep(before, fixture);
    plan.buffers.wanted = saved_wanted;
    plan.buffers.urgent = std.mem.asBytes(&plan.reservations)[0..1];
    const self_before = plan;
    try std.testing.expectError(error.OverlappingBuffers, plan.rebuild(&pool, 1));
    try std.testing.expectEqualDeep(self_before, plan);
    try std.testing.expectEqualDeep(before, fixture);
}

test "stream plan: geometry requires exact bounded views and rejects overflowing counts" {
    var bytes: [4]u8 = .{ 0x80, 1, 2, 0 };
    const before = bytes;
    const buffers: Buffers = .{
        .wanted = bytes[0..1],
        .required = bytes[1..2],
        .urgent = bytes[2..3],
        .verified = bytes[3..4],
    };
    try std.testing.expectError(error.TooManyPieces, Plan.init(.{
        .piece_count = std.math.maxInt(u32),
        .buffers = buffers,
    }));
    try std.testing.expectError(error.BufferTooSmall, Plan.init(.{
        .piece_count = 9,
        .buffers = buffers,
    }));
    var excessive = buffers;
    excessive.wanted = bytes[0..2];
    try std.testing.expectError(error.InvalidBuffers, Plan.init(.{
        .piece_count = 8,
        .buffers = excessive,
    }));
    try std.testing.expectEqualSlices(u8, &before, &bytes);
}

test "stream plan: bit 65535 remains addressable and verified pieces never become candidates" {
    var wanted: [bytes_max]u8 = @splat(0);
    var required: [bytes_max]u8 = @splat(0);
    var urgent: [bytes_max]u8 = @splat(0);
    var verified: [bytes_max]u8 = @splat(0);
    var plan = try Plan.init(.{
        .piece_count = pieces_max,
        .buffers = .{
            .wanted = &wanted,
            .required = &required,
            .urgent = &urgent,
            .verified = &verified,
        },
    });
    var pool: reservation.Pool = .{};
    var options = range(1, 65535, 65536, 65536);
    options.urgent_first_piece = 65534;
    _ = try pool.admit(options);
    try plan.rebuild(&pool, 1);
    try std.testing.expectEqual(@as(u8, 1), required[bytes_max - 1]);
    try std.testing.expectEqual(@as(u8, 3), urgent[bytes_max - 1]);
    try std.testing.expectEqual(@as(u8, 3), wanted[bytes_max - 1]);
    try std.testing.expectEqual(@as(u32, 2), try plan.remaining());
    verified[bytes_max - 1] = 1;
    try std.testing.expectEqual(@as(u32, 1), try plan.remaining());
    var cursor: u32 = 65534;
    const scan: Scan = .{ .mask = &urgent, .verified = &verified, .piece_count = pieces_max };
    try std.testing.expectEqual(@as(?u32, 65534), try next_in_mask(scan, &cursor));
    try std.testing.expectEqual(@as(?u32, null), try next_in_mask(scan, &cursor));
    try std.testing.expectEqual(@as(u32, 65536), cursor);
}

test "stream plan: scanners reject bad padding cursors and aliases without advancing" {
    var mask: [1]u8 = .{0x81};
    const verified: [1]u8 = .{0};
    var cursor: u32 = 0;
    var scan: Scan = .{ .mask = &mask, .verified = &verified, .piece_count = 1 };
    try std.testing.expectError(error.InvalidBitfield, next_in_mask(scan, &cursor));
    try std.testing.expectEqual(@as(u32, 0), cursor);
    mask[0] = 0x80;
    cursor = 2;
    try std.testing.expectError(error.InvalidPieceIndex, next_in_mask(scan, &cursor));
    try std.testing.expectEqual(@as(u32, 2), cursor);
    cursor = 0;
    scan.mask = std.mem.asBytes(&cursor)[0..1];
    try std.testing.expectError(error.OverlappingBuffers, next_in_mask(scan, &cursor));
    try std.testing.expectEqual(@as(u32, 0), cursor);
}

test "stream plan: empty geometry needs no bitmap bytes and completes scanning immediately" {
    var bytes: [0]u8 = .{};
    var plan = try Plan.init(.{
        .piece_count = 0,
        .buffers = .{ .wanted = &bytes, .required = &bytes, .urgent = &bytes, .verified = &bytes },
    });
    var pool: reservation.Pool = .{};
    try plan.rebuild(&pool, 1);
    try std.testing.expectEqual(@as(u32, 0), try plan.remaining());
    var cursor: u32 = 0;
    try std.testing.expectEqual(@as(?u32, null), try next_in_mask(.{
        .mask = &bytes,
        .verified = &bytes,
        .piece_count = 0,
    }, &cursor));
    try std.testing.expectEqual(@as(u32, 0), cursor);
}

test "stream plan: rejected revisions preserve outputs and the applied reservation snapshot" {
    var fixture: Fixture = .{};
    var plan = try fixture.plan(8);
    var pool: reservation.Pool = .{};
    _ = try pool.admit(range(2, 2, 3, 4));
    const before = fixture;
    const before_plan = plan;
    try std.testing.expectError(error.InvalidStreamReservationRevision, plan.rebuild(&pool, 1));
    try std.testing.expectEqualDeep(before, fixture);
    try std.testing.expectEqualDeep(before_plan, plan);
    try plan.rebuild(&pool, 2);
    const applied = plan;
    const applied_buffers = fixture;
    try std.testing.expectError(error.InvalidStreamReservationRevision, plan.rebuild(&pool, 1));
    try std.testing.expectError(error.InvalidStreamReservationRevision, plan.rebuild(&pool, 0));
    try std.testing.expectEqualDeep(applied, plan);
    try std.testing.expectEqualDeep(applied_buffers, fixture);
}

const ModelEntry = struct {
    token: u64 = 0,
    status: reservation.Status = .released,
    first: u32 = 0,
    end: u32 = 0,
    urgent_first: u32 = 0,
    urgent_end: u32 = 0,
    expires_ms: i64 = 0,
};
const Model = struct {
    pool: reservation.Pool = .{},
    entries: [reservation.entries_max]ModelEntry = @splat(.{}),
    base: [16]bool = @splat(false),
    verified: [16]bool = @splat(false),
    wanted_bytes: [2]u8 = @splat(0),
    required_bytes: [2]u8 = @splat(0),
    urgent_bytes: [2]u8 = @splat(0),
    verified_bytes: [2]u8 = @splat(0),
    revision: u64 = 1,
    now_ms: i64 = 0,

    fn admit(self: *Model, smith: *std.testing.Smith) !void {
        var free: ?usize = null;
        for (self.entries, 0..) |entry, index| {
            if (entry.status == .released or entry.status == .expired) {
                free = index;
                break;
            }
        }
        const index = free orelse {
            try std.testing.expectError(
                error.StreamReservationLimit,
                self.pool.admit(range(self.revision, 0, 1, 1)),
            );
            return;
        };
        const first = smith.index(16);
        const end = first + 1 + smith.index(16 - first);
        var options = range(
            self.revision,
            @intCast(first),
            @intCast(end),
            @intCast(end + smith.index(17 - end)),
        );
        options.urgent_first_piece = @intCast(smith.index(first + 1));
        options.now_ms = self.now_ms;
        options.ttl_ms = 100;
        self.entries[index] = .{
            .token = try self.pool.admit(options),
            .status = .pending,
            .first = options.required_first_piece,
            .end = options.required_end_piece,
            .urgent_first = options.urgent_first_piece,
            .urgent_end = options.urgent_end_piece,
            .expires_ms = self.now_ms + 100,
        };
    }

    fn release(self: *Model, smith: *std.testing.Smith) !void {
        const entry = &self.entries[smith.index(self.entries.len)];
        if (entry.token == 0) return;
        const expected = model_expirable(entry.status);
        try std.testing.expectEqual(expected, try self.pool.release(entry.token, self.revision));
        if (expected) entry.status = .released;
    }

    fn expire(self: *Model) !void {
        self.now_ms += 50;
        _ = try self.pool.expire(self.now_ms, self.revision);
        for (&self.entries) |*entry| {
            if (model_expirable(entry.status) and entry.expires_ms <= self.now_ms)
                entry.status = .expired;
        }
    }

    fn mark(self: *Model, failed: bool) !void {
        if (failed) {
            try self.pool.mark_failed(self.revision, error.InputOutput);
        } else {
            try self.pool.mark_applied(self.revision);
        }
        for (&self.entries) |*entry| {
            if (entry.status == .pending) entry.status = if (failed) .failed else .active;
        }
    }

    fn release_all(self: *Model) !void {
        _ = try self.pool.release_all(self.revision);
        for (&self.entries) |*entry| {
            if (model_expirable(entry.status)) entry.status = .released;
        }
    }

    fn check(self: *Model, plan: *Plan, self_source: bool) !void {
        var expected_wanted = self.base;
        var expected_required: [16]bool = @splat(false);
        var expected_urgent: [16]bool = @splat(false);
        for (0..16) |piece| {
            for (self.entries) |entry| {
                if (entry.status != .pending and entry.status != .active) continue;
                if (entry.first <= piece and piece < entry.end) expected_required[piece] = true;
                if (entry.urgent_first <= piece and piece < entry.urgent_end) {
                    expected_urgent[piece] = true;
                    expected_wanted[piece] = true;
                }
            }
        }
        self.wanted_bytes = model_bits(self.base);
        self.verified_bytes = model_bits(self.verified);
        try plan.rebuild(&self.pool, self.revision);
        if (self_source) try plan.rebuild(&plan.reservations, self.revision);
        try std.testing.expectEqual(self.revision, plan.revision);
        try std.testing.expectEqualDeep(self.pool, plan.reservations);
        try std.testing.expectEqualSlices(u8, &model_bits(expected_wanted), &self.wanted_bytes);
        try std.testing.expectEqualSlices(u8, &model_bits(expected_required), &self.required_bytes);
        try std.testing.expectEqualSlices(u8, &model_bits(expected_urgent), &self.urgent_bytes);
        var remaining: u32 = 0;
        for (expected_wanted, self.verified) |wanted, verified| {
            if (wanted and !verified) remaining += 1;
        }
        try std.testing.expectEqual(remaining, try plan.remaining());
        try model_scan(&self.wanted_bytes, expected_wanted, self.verified);
        try model_scan(&self.required_bytes, expected_required, self.verified);
        try model_scan(&self.urgent_bytes, expected_urgent, self.verified);
    }
};

fn model_expirable(status: reservation.Status) bool {
    return status == .pending or status == .active or status == .failed;
}

fn model_bits(values: [16]bool) [2]u8 {
    var result: [2]u8 = @splat(0);
    for (values, 0..) |value, index| {
        if (value) result[index / 8] |= @as(u8, 1) << @as(u3, @intCast(7 - index % 8));
    }
    return result;
}

fn model_scan(mask: []const u8, wanted: [16]bool, verified: [16]bool) !void {
    const bits = model_bits(verified);
    const scan: Scan = .{ .mask = mask, .verified = &bits, .piece_count = 16 };
    var cursor: u32 = 0;
    for (wanted, verified, 0..) |selected, present, index| {
        if (!selected or present) continue;
        try std.testing.expectEqual(@as(?u32, @intCast(index)), try next_in_mask(scan, &cursor));
        try std.testing.expectEqual(@as(u32, @intCast(index + 1)), cursor);
    }
    try std.testing.expectEqual(@as(?u32, null), try next_in_mask(scan, &cursor));
    try std.testing.expectEqual(@as(u32, 16), cursor);
}

fn fuzz_plan(_: void, smith: *std.testing.Smith) !void {
    var model: Model = .{};
    for (&model.base, &model.verified) |*wanted, *verified| {
        wanted.* = smith.value(bool);
        verified.* = smith.value(bool);
    }
    var plan = try Plan.init(.{
        .piece_count = 16,
        .buffers = .{
            .wanted = &model.wanted_bytes,
            .required = &model.required_bytes,
            .urgent = &model.urgent_bytes,
            .verified = &model.verified_bytes,
        },
    });
    for (0..64) |_| {
        model.revision += 1;
        switch (smith.index(8)) {
            0 => try model.admit(smith),
            1 => try model.release(smith),
            2 => model.base[smith.index(16)] = smith.value(bool),
            3 => model.verified[smith.index(16)] = smith.value(bool),
            4 => try model.expire(),
            5 => try model.mark(false),
            6 => try model.mark(true),
            else => try model.release_all(),
        }
        try model.check(&plan, smith.value(bool));
    }
}

test "stream plan: seeded independent bool model preserves base ranges and scan order" {
    try std.testing.fuzz({}, fuzz_plan, .{});
    var random = std.Random.Xoshiro256.init(0x57ea_91a0_5afe_2026);
    var input: [1024]u8 = undefined;
    for (0..256) |_| {
        random.random().bytes(&input);
        var smith: std.testing.Smith = .{ .in = &input };
        try fuzz_plan({}, &smith);
    }
}
