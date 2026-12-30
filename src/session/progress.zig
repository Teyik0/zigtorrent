const std = @import("std");
const Io = std.Io;
const torrent_module = @import("../torrent/metainfo.zig");
const resume_module = @import("../storage/resume.zig");

pub const Phase = enum(u8) { discovering, verifying, transferring, flushing, completed, seeding };

pub const Snapshot = struct {
    phase: Phase,
    total_bytes: u64,
    verified_bytes: u64,
    written_bytes: u64,
    piece_count: u32,
    output_opened: bool,
};

pub const Progress = struct {
    phase: std.atomic.Value(Phase) = .init(.discovering),
    total_bytes: std.atomic.Value(u64) = .init(0),
    verified_bytes: std.atomic.Value(u64) = .init(0),
    written_bytes: std.atomic.Value(u64) = .init(0),
    flushed_bytes: std.atomic.Value(u64) = .init(0),
    piece_count: std.atomic.Value(u32) = .init(0),
    output_opened: std.atomic.Value(bool) = .init(false),
    check_ended: ?*std.atomic.Value(u32) = null,

    pub fn init() Progress {
        return .{};
    }

    pub fn reset(self: *Progress) void {
        self.* = .{ .check_ended = self.check_ended };
    }

    pub fn signal_check_ended(self: *const Progress) void {
        const signal = self.check_ended orelse return;
        _ = signal.fetchAdd(1, .acq_rel);
        const io = Io.Threaded.global_single_threaded.io();
        io.futexWake(u32, &signal.raw, 1);
    }

    fn enter(self: *Progress, phase: Phase) void {
        if (self.phase.swap(phase, .acq_rel) != .verifying) return;
        if (phase != .verifying) self.signal_check_ended();
    }

    pub fn metadata(self: *Progress, total_bytes: u64, piece_count: u32) void {
        self.total_bytes.store(total_bytes, .release);
        self.piece_count.store(piece_count, .release);
    }

    pub fn verifying(self: *Progress) void {
        self.enter(.verifying);
    }

    pub fn verified(self: *Progress, torrent: torrent_module.Torrent, bits: []const u8) void {
        var bytes: u64 = 0;
        for (0..torrent.piece_count()) |index| {
            if (!resume_module.has_piece(bits, @intCast(index))) continue;
            const offset = @as(u64, @intCast(index)) * torrent.piece_length_bytes;
            bytes += @min(torrent.piece_length_bytes, torrent.length_bytes - offset);
        }
        self.verified_bytes.store(bytes, .release);
    }

    pub fn set_verified_bytes(self: *Progress, bytes: u64) void {
        self.verified_bytes.store(@min(bytes, self.total_bytes.load(.monotonic)), .release);
    }

    pub fn transferring(self: *Progress) void {
        self.enter(.transferring);
    }

    pub fn written(self: *Progress, bytes: u64) void {
        const verified_bytes = self.verified_bytes.load(.monotonic);
        const written_bytes = self.written_bytes.load(.monotonic);
        self.written_bytes.store(written_bytes +| bytes, .release);
        self.set_verified_bytes(verified_bytes +| bytes);
    }

    pub fn flushing(self: *Progress) void {
        self.enter(.flushing);
    }

    pub fn begin_flush(self: *Progress) u64 {
        const written_bytes = self.written_bytes.load(.acquire);
        if (written_bytes != self.flushed_bytes.load(.acquire)) self.flushing();
        return written_bytes;
    }

    pub fn flushed(self: *Progress, written_bytes: u64) void {
        self.flushed_bytes.store(written_bytes, .release);
    }

    pub fn seeding(self: *Progress) void {
        self.enter(.seeding);
    }

    pub fn completed(self: *Progress) void {
        self.enter(.completed);
    }

    pub fn snapshot(self: *const Progress) Snapshot {
        const phase = self.phase.load(.acquire);
        const verified_bytes = self.verified_bytes.load(.acquire);
        return .{
            .phase = phase,
            .total_bytes = self.total_bytes.load(.acquire),
            .verified_bytes = verified_bytes,
            .written_bytes = self.written_bytes.load(.acquire),
            .piece_count = self.piece_count.load(.acquire),
            .output_opened = self.output_opened.load(.acquire),
        };
    }
};

test "progress: resumed bytes differ from newly written bytes and completion follows flush" {
    var progress = Progress.init();
    progress.metadata(5, 2);
    progress.verifying();
    progress.set_verified_bytes(3);
    progress.transferring();
    progress.written(2);
    progress.flushing();
    const pending = progress.snapshot();
    try std.testing.expectEqual(Phase.flushing, pending.phase);
    try std.testing.expectEqual(@as(u64, 5), pending.verified_bytes);
    try std.testing.expectEqual(@as(u64, 2), pending.written_bytes);
    try std.testing.expectEqual(@as(u32, 2), pending.piece_count);
    progress.completed();
    try std.testing.expectEqual(Phase.completed, progress.snapshot().phase);
    progress.reset();
    const cleared = progress.snapshot();
    try std.testing.expectEqual(Phase.discovering, cleared.phase);
    try std.testing.expectEqual(@as(u64, 0), cleared.total_bytes);
    try std.testing.expectEqual(@as(u64, 0), cleared.verified_bytes);
    try std.testing.expectEqual(@as(u64, 0), cleared.written_bytes);
    try std.testing.expect(!cleared.output_opened);
}

test "progress: a flush shows the flushing phase only for bytes written since the last flush" {
    var progress = Progress.init();
    progress.metadata(5, 2);
    progress.verifying();
    const checked_bytes = progress.begin_flush();
    try std.testing.expectEqual(Phase.verifying, progress.snapshot().phase);
    progress.flushed(checked_bytes);
    progress.completed();
    try std.testing.expectEqual(Phase.completed, progress.snapshot().phase);
    _ = progress.begin_flush();
    try std.testing.expectEqual(Phase.completed, progress.snapshot().phase);
    progress.transferring();
    progress.written(2);
    const written_bytes = progress.begin_flush();
    try std.testing.expectEqual(Phase.flushing, progress.snapshot().phase);
    try std.testing.expectEqual(@as(u64, 2), written_bytes);
    progress.flushed(written_bytes);
    progress.completed();
    _ = progress.begin_flush();
    try std.testing.expectEqual(Phase.completed, progress.snapshot().phase);
}

test "progress: counters saturate without wrapping" {
    var progress = Progress.init();
    progress.metadata(std.math.maxInt(u64), 1);
    progress.written(std.math.maxInt(u64));
    progress.written(1);
    try std.testing.expectEqual(std.math.maxInt(u64), progress.snapshot().verified_bytes);
    try std.testing.expectEqual(std.math.maxInt(u64), progress.snapshot().written_bytes);
}

test "progress: verified bytes account for sparse pieces and the short last piece" {
    const source: [40]u8 = @splat(0);
    const torrent = torrent_module.Torrent{
        .source = &source,
        .files = &.{},
        .path_components = &.{},
        .announce = .{ .start = 0, .end = 0 },
        .info = .{ .start = 0, .end = 0 },
        .name = .{ .start = 0, .end = 0 },
        .pieces = .{ .start = 0, .end = 40 },
        .length_bytes = 5,
        .piece_length_bytes = 3,
        .info_hash = @splat(0),
    };
    var progress = Progress.init();
    progress.metadata(5, 2);
    progress.verified(torrent, &.{0x40});
    try std.testing.expectEqual(@as(u64, 2), progress.snapshot().verified_bytes);
    progress.verified(torrent, &.{0xc0});
    try std.testing.expectEqual(@as(u64, 5), progress.snapshot().verified_bytes);
    progress.verified(torrent, &.{});
    try std.testing.expectEqual(@as(u64, 0), progress.snapshot().verified_bytes);
    try std.testing.expectEqual(@as(u64, 0), progress.snapshot().written_bytes);
}

test "progress: leaving the verifying phase signals the end of a check once" {
    var signal: std.atomic.Value(u32) = .init(0);
    var progress: Progress = .{ .check_ended = &signal };
    progress.verifying();
    try std.testing.expectEqual(@as(u32, 0), signal.load(.acquire));
    progress.transferring();
    progress.completed();
    try std.testing.expectEqual(@as(u32, 1), signal.load(.acquire));
    progress.reset();
    progress.verifying();
    progress.seeding();
    try std.testing.expectEqual(@as(u32, 2), signal.load(.acquire));
}
