const std = @import("std");
const ranges = @import("stream_ranges.zig");
const reservations = @import("stream_reservations.zig");
const fences = @import("stream_fences.zig");

pub const Configuration = struct { file_count: u32, piece_count: u32 };
pub const Admission = struct {
    geometry: ranges.Geometry,
    now_ms: i64,
    ttl_ms: u32 = reservations.ttl_ms_default,
};
pub const ReadAccess = struct {
    reservation: u64,
    fence: u64,
    offset_bytes: u64,
    length_bytes: u64,
    now_ms: i64,
};
pub const Work = struct { revision: u64, reservations: reservations.Pool };

pub const Control = struct {
    file_count: u32,
    piece_count: u32,
    requested_revision: u64 = 1,
    processed_revision: u64 = 1,
    remaining_pieces: u32 = 0,
    flush_requested: bool = false,
    flush_pending: bool = false,
    progress_serial: u64 = 0,
    captured_progress_serial: u64 = 0,
    captured_fence_serial: u64 = 0,
    reservations: reservations.Pool = .{},
    fences: fences.Pool = .{},

    pub fn init(configuration: Configuration) !Control {
        if (configuration.file_count == 0) return error.FilePriorityCountMismatch;
        if (configuration.file_count > reservations.files_max) return error.TooManyFiles;
        if (configuration.piece_count > reservations.pieces_max) return error.InvalidPieceCount;
        return .{
            .file_count = configuration.file_count,
            .piece_count = configuration.piece_count,
        };
    }

    pub fn reserve(self: *Control, options: Admission) !reservations.Snapshot {
        const geometry = options.geometry;
        if (geometry.file_index >= self.file_count) return error.InvalidFileIndex;
        if (geometry.piece_count != self.piece_count or
            geometry.urgent_end_piece > self.piece_count) return error.InvalidPieceCount;
        const revision = try self.next_revision();
        var candidate = self.reservations;
        const expired = try candidate.expire(options.now_ms, revision);
        const token = try candidate.admit(.{
            .file_index = geometry.file_index,
            .required_first_piece = geometry.required_first_piece,
            .required_end_piece = geometry.required_end_piece,
            .urgent_first_piece = geometry.urgent_first_piece,
            .urgent_end_piece = geometry.urgent_end_piece,
            .offset_bytes = geometry.offset_bytes,
            .length_bytes = geometry.length_bytes,
            .now_ms = options.now_ms,
            .ttl_ms = options.ttl_ms,
            .revision = revision,
        });
        self.cancel_expired(expired);
        self.reservations = candidate;
        self.requested_revision = revision;
        return self.reservations.snapshot(token, options.now_ms);
    }

    pub fn take_work(self: *Control, now_ms: i64) !?Work {
        _ = try self.expire(now_ms);
        if (self.requested_revision == self.processed_revision) return null;
        return .{ .revision = self.requested_revision, .reservations = self.reservations };
    }

    pub fn applied(self: *Control, revision: u64) !void {
        if (revision <= self.processed_revision or revision > self.requested_revision)
            return error.InvalidStreamReservationRevision;
        const serial = try self.next_progress_serial();
        try self.reservations.mark_applied(revision);
        self.processed_revision = revision;
        self.progress_serial = serial;
        self.flush_pending = true;
    }

    pub fn touch(self: *Control) !void {
        self.requested_revision = try self.next_revision();
    }

    pub fn failed(self: *Control, revision: u64, failure: anyerror) !void {
        if (revision <= self.processed_revision or revision > self.requested_revision)
            return error.InvalidStreamReservationRevision;
        const serial = try self.next_progress_serial();
        try self.reservations.mark_failed(revision, failure);
        for (self.reservations.entries) |entry| {
            if (entry.value.status == .failed) self.fences.cancel_owner(entry.value.token);
        }
        self.processed_revision = revision;
        self.progress_serial = serial;
        self.flush_pending = true;
    }

    pub fn view(self: *const Control) reservations.Pool {
        var result = self.reservations;
        for (&result.entries) |*entry| {
            if (entry.value.status == .pending and entry.value.revision > self.processed_revision)
                entry.value.status = .released;
        }
        return result;
    }

    pub fn progress(
        self: *Control,
        revision: u64,
        remaining_pieces: u32,
        verified: []const u8,
    ) !void {
        if (revision != self.processed_revision or remaining_pieces > self.piece_count)
            return error.InvalidStreamReservationRevision;
        const serial = try self.next_progress_serial();
        const ready = try self.fences.ready_mask(revision, verified, self.piece_count);
        self.remaining_pieces = remaining_pieces;
        self.progress_serial = serial;
        self.flush_pending = true;
        self.flush_requested = self.flush_requested or ready != 0 or remaining_pieces == 0;
    }

    pub fn request_fence(self: *Control, token: u64, now_ms: i64) !fences.Snapshot {
        const owner = try self.reservations.snapshot(token, now_ms);
        if (owner.status == .expired) return error.StreamReservationExpired;
        if (owner.status != .pending and owner.status != .active)
            return owner.failure orelse error.InvalidStreamReservation;
        const revision = try self.next_revision();
        const ticket = try self.fences.request(.{
            .owner_reservation = token,
            .revision = revision,
            .required_first_piece = owner.required_first_piece,
            .required_end_piece = owner.required_end_piece,
            .piece_count = self.piece_count,
        });
        self.requested_revision = revision;
        return self.fences.snapshot(ticket);
    }

    pub fn release(self: *Control, token: u64) !bool {
        const owner = self.reservations.snapshot(token, 0) catch |err| {
            if (err == error.StaleStreamReservation) return false;
            return err;
        };
        if (owner.status == .released or owner.status == .expired) return false;
        const revision = try self.next_revision();
        const changed = try self.reservations.release(token, revision);
        if (changed) {
            self.fences.cancel_owner(token);
            self.requested_revision = revision;
        }
        return changed;
    }

    pub fn release_all(self: *Control) !bool {
        var occupied = false;
        for (self.reservations.entries) |entry| {
            occupied = occupied or entry.value.status == .pending or
                entry.value.status == .active or entry.value.status == .failed;
        }
        for (self.fences.entries) |entry| occupied = occupied or entry.occupied;
        if (!occupied) return false;
        const revision = try self.next_revision();
        _ = try self.reservations.release_all(revision);
        self.fences.cancel_all();
        self.flush_requested = false;
        self.remaining_pieces = 0;
        self.requested_revision = revision;
        return true;
    }

    pub fn invalidate(self: *Control) void {
        self.fences.cancel_all();
        self.flush_pending = true;
        self.captured_fence_serial = 0;
        self.flush_requested = false;
    }

    pub fn fail_flush(self: *Control, captured: fences.Capture, failure: anyerror) void {
        self.fences.fail(captured, failure);
        if (self.matches_flush(captured)) {
            self.flush_pending = true;
            self.flush_requested = false;
            self.captured_fence_serial = 0;
        }
    }

    pub fn validate_read(self: *const Control, access: ReadAccess) !u32 {
        const reservation = try self.reservations.snapshot(access.reservation, access.now_ms);
        if (reservation.status == .expired) return error.StreamReservationExpired;
        if (reservation.status != .active)
            return reservation.failure orelse error.StreamNotReady;
        const acknowledged = try self.fences.snapshot(access.fence);
        if (acknowledged.owner_reservation != access.reservation) return error.InvalidStreamFence;
        if (acknowledged.status != .ready)
            return acknowledged.failure orelse error.StreamNotReady;
        if (access.length_bytes == 0 or access.offset_bytes < reservation.offset_bytes)
            return error.InvalidRange;
        const end = try std.math.add(u64, access.offset_bytes, access.length_bytes);
        const required_end = try std.math.add(
            u64,
            reservation.offset_bytes,
            reservation.length_bytes,
        );
        if (end > required_end) return error.InvalidRange;
        return reservation.file_index;
    }

    pub fn fence(self: *const Control, ticket: u64) !fences.Snapshot {
        return self.fences.snapshot(ticket);
    }

    pub fn prepare_flush(self: *Control, now_ms: i64, verified: []const u8) !fences.Capture {
        _ = try self.expire(now_ms);
        const captured = try self.fences.capture(
            self.processed_revision,
            verified,
            self.piece_count,
        );
        self.captured_fence_serial = captured.serial;
        self.captured_progress_serial = self.progress_serial;
        return captured;
    }

    pub fn complete_flush(self: *Control, captured: fences.Capture, now_ms: i64) !void {
        if (captured.revision > self.processed_revision)
            return error.InvalidStreamReservationRevision;
        _ = try self.expire(now_ms);
        self.fences.complete(captured);
        if (self.matches_flush(captured)) {
            self.flush_pending = false;
            self.flush_requested = false;
            self.captured_fence_serial = 0;
        }
    }

    pub fn expire(self: *Control, now_ms: i64) !reservations.Mask {
        if (now_ms < 0) return error.InvalidDeadline;
        const deadline = self.reservations.next_expiry() orelse return 0;
        if (now_ms < deadline) return 0;
        const revision = try self.next_revision();
        const changed = try self.reservations.expire(now_ms, revision);
        self.cancel_expired(changed);
        if (changed != 0) self.requested_revision = revision;
        return changed;
    }

    fn cancel_expired(self: *Control, changed: reservations.Mask) void {
        for (self.reservations.entries, 0..) |entry, index| {
            if (changed & (@as(reservations.Mask, 1) << @as(reservations.Shift, @intCast(index))) != 0)
                self.fences.cancel_owner(entry.value.token);
        }
    }

    pub fn needs_barrier(self: *const Control) bool {
        return self.flush_requested or self.requested_revision != self.processed_revision;
    }

    pub fn data_pending(self: *const Control) bool {
        return self.remaining_pieces != 0 or self.requested_revision != self.processed_revision or
            self.flush_pending or self.flush_requested;
    }

    fn matches_flush(self: *const Control, captured: fences.Capture) bool {
        return captured.serial != 0 and captured.serial == self.captured_fence_serial and
            captured.revision == self.processed_revision and
            self.captured_progress_serial == self.progress_serial;
    }

    fn next_progress_serial(self: *const Control) !u64 {
        if (self.progress_serial == std.math.maxInt(u64))
            return error.StreamWorkRevisionExhausted;
        return self.progress_serial + 1;
    }

    fn next_revision(self: *const Control) !u64 {
        if (self.requested_revision == std.math.maxInt(u64))
            return error.StreamWorkRevisionExhausted;
        return self.requested_revision + 1;
    }
};

test "stream control: a read fence completes before unrelated anticipation finishes" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    const admitted = try control.reserve(.{
        .geometry = .{
            .file_index = 1,
            .piece_count = 4,
            .offset_bytes = 0,
            .length_bytes = 1,
            .required_first_piece = 2,
            .required_end_piece = 3,
            .urgent_first_piece = 2,
            .urgent_end_piece = 4,
        },
        .now_ms = 0,
    });
    try std.testing.expectEqual(reservations.Status.pending, admitted.status);
    const first_work = (try control.take_work(0)) orelse return error.TestMissingWork;
    try control.applied(first_work.revision);
    try control.progress(first_work.revision, 2, &.{0});
    const ticket = try control.request_fence(admitted.token, 1);
    const fence_work = (try control.take_work(1)) orelse return error.TestMissingWork;
    try control.applied(fence_work.revision);
    try control.progress(fence_work.revision, 1, &.{0x20});
    try std.testing.expect(control.needs_barrier());
    const captured = try control.prepare_flush(1, &.{0x20});
    try std.testing.expectEqual(fences.Status.pending, (try control.fence(ticket.ticket)).status);
    try control.complete_flush(captured, 2);
    try std.testing.expectEqual(fences.Status.ready, (try control.fence(ticket.ticket)).status);
    try std.testing.expect(control.data_pending());
}

fn test_admission(now_ms: i64) Admission {
    return .{
        .geometry = .{
            .file_index = 1,
            .piece_count = 4,
            .offset_bytes = 0,
            .length_bytes = 1,
            .required_first_piece = 2,
            .required_end_piece = 3,
            .urgent_first_piece = 2,
            .urgent_end_piece = 4,
        },
        .now_ms = now_ms,
    };
}

test "stream control: a cancelled reader cannot acknowledge its replacement during flush" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    const first = try control.reserve(test_admission(0));
    try control.applied(control.requested_revision);
    const first_fence = try control.request_fence(first.token, 1);
    try control.applied(control.requested_revision);
    const captured = try control.prepare_flush(2, &.{0x20});
    try std.testing.expect(try control.release(first.token));
    const second = try control.reserve(test_admission(3));
    const second_fence = try control.request_fence(second.token, 4);
    try std.testing.expect(first.token != second.token);
    try std.testing.expect(first_fence.ticket != second_fence.ticket);
    try control.complete_flush(captured, 5);
    try std.testing.expectEqual(
        fences.Status.pending,
        (try control.fence(second_fence.ticket)).status,
    );
    try std.testing.expect(!try control.release(first.token));
    const work = (try control.take_work(6)) orelse return error.TestMissingWork;
    try control.applied(work.revision);
    const second_capture = try control.prepare_flush(7, &.{0x20});
    try control.complete_flush(second_capture, 8);
    try std.testing.expectEqual(
        fences.Status.ready,
        (try control.fence(second_fence.ticket)).status,
    );
}

test "stream control: failed work preserves newer admissions and previously active owners" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    const active = try control.reserve(test_admission(0));
    try control.applied(control.requested_revision);
    const failed = try control.reserve(test_admission(1));
    const ticket = try control.request_fence(failed.token, 1);
    const work = (try control.take_work(1)).?;
    const newer = try control.reserve(test_admission(2));
    try control.failed(work.revision, error.NoSpaceLeft);
    const view = control.view();
    try std.testing.expectEqual(
        reservations.Status.active,
        (try view.snapshot(active.token, 2)).status,
    );
    try std.testing.expectEqual(
        reservations.Status.failed,
        (try view.snapshot(failed.token, 2)).status,
    );
    try std.testing.expectEqual(
        reservations.Status.released,
        (try view.snapshot(newer.token, 2)).status,
    );
    try std.testing.expectEqual(fences.Status.cancelled, (try control.fence(ticket.ticket)).status);
    try std.testing.expectEqual(work.revision, control.processed_revision);
    try std.testing.expect(control.needs_barrier());
}

test "stream control: expiry during sync cannot grant a read or survive admission reclaim" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    var options = test_admission(0);
    options.ttl_ms = 10;
    const owner = try control.reserve(options);
    try control.applied(control.requested_revision);
    const ticket = try control.request_fence(owner.token, 0);
    try control.applied(control.requested_revision);
    const captured = try control.prepare_flush(9, &.{0x20});
    try control.complete_flush(captured, 10);
    try std.testing.expectError(
        error.StreamReservationExpired,
        control.validate_read(.{
            .reservation = owner.token,
            .fence = ticket.ticket,
            .offset_bytes = 0,
            .length_bytes = 1,
            .now_ms = 10,
        }),
    );
    try std.testing.expectEqual(fences.Status.cancelled, (try control.fence(ticket.ticket)).status);
    const replacement = try control.reserve(test_admission(10));
    try std.testing.expect(replacement.token != owner.token);
    try std.testing.expect(!try control.release(owner.token));
}

test "stream control: a read requires the matching flushed ticket and required byte bounds" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    var options = test_admission(0);
    options.geometry.offset_bytes = 100;
    options.geometry.length_bytes = 20;
    const owner = try control.reserve(options);
    const ticket = try control.request_fence(owner.token, 0);
    try std.testing.expectError(
        error.StreamNotReady,
        control.validate_read(.{
            .reservation = owner.token,
            .fence = ticket.ticket,
            .offset_bytes = 100,
            .length_bytes = 1,
            .now_ms = 0,
        }),
    );
    try control.applied(control.requested_revision);
    const captured = try control.prepare_flush(0, &.{0x20});
    try control.complete_flush(captured, 0);
    try std.testing.expectEqual(@as(u32, 1), try control.validate_read(.{
        .reservation = owner.token,
        .fence = ticket.ticket,
        .offset_bytes = 100,
        .length_bytes = 20,
        .now_ms = 0,
    }));
    for ([_][2]u64{ .{ 99, 1 }, .{ 100, 0 }, .{ 120, 1 }, .{ 100, 21 } }) |span| {
        try std.testing.expectError(
            error.InvalidRange,
            control.validate_read(.{
                .reservation = owner.token,
                .fence = ticket.ticket,
                .offset_bytes = span[0],
                .length_bytes = span[1],
                .now_ms = 0,
            }),
        );
    }
    const other = try control.reserve(test_admission(0));
    try control.applied(control.requested_revision);
    try std.testing.expectError(
        error.InvalidStreamFence,
        control.validate_read(.{
            .reservation = other.token,
            .fence = ticket.ticket,
            .offset_bytes = 0,
            .length_bytes = 1,
            .now_ms = 0,
        }),
    );
}

test "stream control: saturated revisions preserve idempotence and reject new mutations" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    const old = try control.reserve(test_admission(0));
    try std.testing.expect(try control.release(old.token));
    const current = try control.reserve(test_admission(0));
    control.requested_revision = std.math.maxInt(u64);
    try std.testing.expect(!try control.release(old.token));
    try std.testing.expectError(error.StreamWorkRevisionExhausted, control.touch());
    try std.testing.expectError(error.StreamWorkRevisionExhausted, control.release(current.token));
    try std.testing.expectError(error.StreamWorkRevisionExhausted, control.release_all());
    try std.testing.expectError(
        error.StreamWorkRevisionExhausted,
        control.reserve(test_admission(0)),
    );
}

test "stream control: invalid admission cannot expire or cancel existing owners" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    var options = test_admission(0);
    options.ttl_ms = 1;
    const owner = try control.reserve(options);
    const ticket = try control.request_fence(owner.token, 0);
    const before = control;
    options.now_ms = 2;
    options.ttl_ms = 0;
    try std.testing.expectError(error.InvalidTimeout, control.reserve(options));
    try std.testing.expectEqualDeep(before, control);
    const replacement = try control.reserve(test_admission(2));
    try std.testing.expect(replacement.token != owner.token);
    try std.testing.expectEqual(fences.Status.cancelled, (try control.fence(ticket.ticket)).status);
}

test "stream control: pause releases both pools while preserving token generations" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    const owner = try control.reserve(test_admission(0));
    const ticket = try control.request_fence(owner.token, 0);
    const revision = control.requested_revision;
    try std.testing.expect(try control.release_all());
    try std.testing.expectEqual(revision + 1, control.requested_revision);
    try std.testing.expect(!try control.release_all());
    const newer = try control.reserve(test_admission(1));
    const new_ticket = try control.request_fence(newer.token, 1);
    try std.testing.expect(newer.token != owner.token);
    try std.testing.expect(new_ticket.ticket != ticket.ticket);
    try std.testing.expect(!try control.release(owner.token));
    try std.testing.expectError(error.StaleStreamFence, control.fence(ticket.ticket));
}

test "stream control: invalidation and failed sync cannot acknowledge a later capture" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    const owner = try control.reserve(test_admission(0));
    const ticket = try control.request_fence(owner.token, 0);
    try control.applied(control.requested_revision);
    const captured = try control.prepare_flush(0, &.{0x20});
    control.invalidate();
    control.fail_flush(captured, error.InputOutput);
    try std.testing.expectEqual(fences.Status.cancelled, (try control.fence(ticket.ticket)).status);
    const replacement = try control.request_fence(owner.token, 0);
    try control.applied(control.requested_revision);
    const current = try control.prepare_flush(0, &.{0x20});
    control.fail_flush(current, error.NoSpaceLeft);
    try std.testing.expectError(
        error.NoSpaceLeft,
        control.validate_read(.{
            .reservation = owner.token,
            .fence = replacement.ticket,
            .offset_bytes = 0,
            .length_bytes = 1,
            .now_ms = 0,
        }),
    );
}

test "stream control: bounded pools reject excess readers and preserve captured work" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    var owners: [reservations.entries_max]u64 = undefined;
    for (&owners) |*owner| owner.* = (try control.reserve(test_admission(0))).token;
    const work = (try control.take_work(0)).?;
    try std.testing.expectError(error.StreamReservationLimit, control.reserve(test_admission(0)));
    var tickets: [fences.entries_max]u64 = undefined;
    for (&tickets) |*ticket| ticket.* = (try control.request_fence(owners[0], 0)).ticket;
    const before = control.requested_revision;
    try std.testing.expectError(error.StreamFenceLimit, control.request_fence(owners[0], 0));
    try std.testing.expectEqual(before, control.requested_revision);
    try std.testing.expectEqual(work.revision, work.reservations.entries[reservations.entries_max - 1].value.revision);
    try control.applied(work.revision);
    try std.testing.expect(control.needs_barrier());
    try std.testing.expectEqual(work.revision, control.processed_revision);
}

test "stream control: all reserved data stays incomplete until the matching disk sync returns" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    _ = try control.reserve(test_admission(0));
    try control.applied(control.requested_revision);
    try control.progress(control.processed_revision, 2, &.{0});
    try control.progress(control.processed_revision, 0, &.{0x30});
    const captured = try control.prepare_flush(1, &.{0x30});
    try std.testing.expect(control.data_pending());
    try control.complete_flush(captured, 2);
    try std.testing.expect(!control.data_pending());
}

test "stream control: disk invalidation revokes a ready fence while retaining its owner" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    const owner = try control.reserve(test_admission(0));
    const old = try control.request_fence(owner.token, 0);
    try control.applied(control.requested_revision);
    try control.progress(control.processed_revision, 1, &.{0x20});
    const captured = try control.prepare_flush(0, &.{0x20});
    try control.complete_flush(captured, 0);
    try std.testing.expectEqual(fences.Status.ready, (try control.fence(old.ticket)).status);
    control.invalidate();
    try std.testing.expectEqual(fences.Status.cancelled, (try control.fence(old.ticket)).status);
    const owner_view = control.view();
    try std.testing.expectEqual(
        reservations.Status.active,
        (try owner_view.snapshot(owner.token, 0)).status,
    );
    const current = try control.request_fence(owner.token, 0);
    try control.applied(control.requested_revision);
    try control.progress(control.processed_revision, 2, &.{0});
    const absent = try control.prepare_flush(0, &.{0});
    try control.complete_flush(absent, 0);
    try std.testing.expectEqual(fences.Status.pending, (try control.fence(current.ticket)).status);
    try control.progress(control.processed_revision, 1, &.{0x20});
    const rewritten = try control.prepare_flush(0, &.{0x20});
    try std.testing.expectEqual(fences.Status.pending, (try control.fence(current.ticket)).status);
    try control.complete_flush(rewritten, 0);
    try std.testing.expectEqual(fences.Status.ready, (try control.fence(current.ticket)).status);
}

test "stream control: applying work cannot publish completion before progress and sync" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    _ = try control.reserve(test_admission(0));
    try control.applied(control.requested_revision);
    try std.testing.expect(control.data_pending());
    try control.progress(control.processed_revision, 0, &.{0x30});
    const captured = try control.prepare_flush(0, &.{0x30});
    try control.complete_flush(captured, 0);
    try std.testing.expect(!control.data_pending());
}

test "stream control: progress during disk sync requires a later acknowledgement" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    _ = try control.reserve(test_admission(0));
    try control.applied(control.requested_revision);
    try control.progress(control.processed_revision, 1, &.{0x20});
    const earlier = try control.prepare_flush(0, &.{0x20});
    try control.progress(control.processed_revision, 0, &.{0x30});
    try control.complete_flush(earlier, 0);
    try std.testing.expect(control.data_pending());
    try std.testing.expect(control.needs_barrier());
    const current = try control.prepare_flush(0, &.{0x30});
    control.fail_flush(earlier, error.InputOutput);
    try std.testing.expect(control.needs_barrier());
    try control.complete_flush(current, 0);
    try std.testing.expect(!control.data_pending());
}

test "stream control: failed disk sync keeps completion pending until successful retry" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    _ = try control.reserve(test_admission(0));
    try control.applied(control.requested_revision);
    try control.progress(control.processed_revision, 0, &.{0x30});
    const failed = try control.prepare_flush(0, &.{0x30});
    control.fail_flush(failed, error.InputOutput);
    try std.testing.expect(control.data_pending());
    const retry = try control.prepare_flush(0, &.{0x30});
    try control.complete_flush(failed, 0);
    try std.testing.expect(control.data_pending());
    try control.complete_flush(retry, 0);
    try std.testing.expect(!control.data_pending());
}

test "stream control: progress serial exhaustion preserves state before publication" {
    var control = try Control.init(.{ .file_count = 2, .piece_count = 4 });
    _ = try control.reserve(test_admission(0));
    control.progress_serial = std.math.maxInt(u64);
    const before = control;
    try std.testing.expectError(
        error.StreamWorkRevisionExhausted,
        control.applied(control.requested_revision),
    );
    try std.testing.expectEqualDeep(before, control);
    try std.testing.expectError(
        error.StreamWorkRevisionExhausted,
        control.failed(control.requested_revision, error.InputOutput),
    );
    try std.testing.expectEqualDeep(before, control);
    try std.testing.expectError(
        error.StreamWorkRevisionExhausted,
        control.progress(control.processed_revision, 0, &.{0x30}),
    );
    try std.testing.expectEqualDeep(before, control);
}
