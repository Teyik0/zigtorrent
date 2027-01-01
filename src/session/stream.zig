const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const lazy_memory = @import("../io/lazy_memory.zig");
const file_selection = @import("../torrent/selection.zig");
const Io = std.Io;
const torrent_module = @import("../torrent/metainfo.zig");
const torrent_v2_module = @import("../torrent/metainfo_v2.zig");
const files_module = @import("../storage/files.zig");
const file_records = @import("../storage/file_records.zig");
const transfer_rates = @import("transfer_rates.zig");
const alerts = @import("alerts.zig");
pub const piece_controls = @import("piece_controls.zig");

pub const pieces_max = 65536;
pub const lookahead_bytes = 16 * 1024 * 1024;
pub const Range = struct { offset_bytes: u64, length_bytes: u64 };

pub const Format = enum { v1, v2 };

fn clamp_piece(value: u64) u32 {
    return @intCast(@min(value, std.math.maxInt(u32)));
}

pub const InboxRecords = struct {
    peers: @import("peer_inbox.zig").Records = undefined,
    seed_peers: @import("peer_inbox.zig").Records = undefined,
};

pub const Live = struct {
    super_seed_mode: @import("super_seed.zig").Mode = .{},
    rate_scope: ?transfer_rates.Scope = null,
    peers: @import("peer_inbox.zig").Inbox = .{},
    seed_peers: @import("peer_inbox.zig").Inbox = .{},
    admission_required: bool = false,
    keep_discovering: bool = false,
    admission: Io.Event = .unset,
    storage_mutex: Io.Mutex = .init,
    metadata_ready: std.atomic.Value(bool) = .init(false),
    storage_ready: std.atomic.Value(bool) = .init(false),
    format: Format = .v1,
    torrent: torrent_module.Torrent = undefined,
    torrent_v2: torrent_v2_module.Torrent = undefined,
    storage: files_module.Storage = undefined,
    verified: [pieces_max / 8]std.atomic.Value(u8) =
        @splat(std.atomic.Value(u8).init(0)),
    window: std.atomic.Value(u64) = .init(0),
    selected_files: std.atomic.Value(u64) = .init(std.math.maxInt(u64)),
    selected_set: []std.atomic.Value(u64) = &.{},
    pieces: piece_controls.Controls = .{},
    alert_sink: ?*const alerts.Sink = null,
    files_alerted: [alerts.files_tracked_max / 8]std.atomic.Value(u8) =
        @splat(std.atomic.Value(u8).init(0)),
    verified_publications: std.atomic.Value(u32) = .init(0),
    direct_alerts_in_flight: std.atomic.Value(u32) = .init(0),
    metadata_alerted: std.atomic.Value(bool) = .init(false),
    verified_bytes_used: std.atomic.Value(u32) = .init(0),
    pieces_checked: std.atomic.Value(u32) = .init(0),
    files_alerted_bytes_used: std.atomic.Value(u32) = .init(0),
    limits: @import("torrent_limits.zig").Limits = .{},
    file_records: file_records.Records = .{},

    pub fn bind_inboxes(self: *Live, records: *InboxRecords) void {
        self.peers.bind(&records.peers);
        self.seed_peers.bind(&records.seed_peers);
    }

    pub fn reset(self: *Live) void {
        const memory = self.pieces.memory;
        const sink = self.alert_sink;
        const limits = self.limits;
        const peer_records = self.peers.records;
        const seed_peer_records = self.seed_peers.records;
        lazy_memory.reset_defaults(Live, self);
        self.peers.records = peer_records;
        self.seed_peers.records = seed_peer_records;
        self.limits = limits;
        self.pieces.attach(memory);
        self.alert_sink = sink;
    }

    pub fn reset_for_resume(self: *Live, io: Io) !void {
        var addresses: [@import("peer_inbox.zig").peers_max]Io.net.IpAddress = undefined;
        var revision: u64 = 0;
        const peers = try self.peers.copy_since(io, &revision, &addresses);
        var seed_addresses: [@import("peer_inbox.zig").peers_max]Io.net.IpAddress = undefined;
        var seed_revision: u64 = 0;
        const seed_peers = try self.seed_peers.copy_since(io, &seed_revision, &seed_addresses);
        const admission_required = self.admission_required;
        const admitted = self.admission.isSet();
        const keep_discovering = self.keep_discovering;
        const rate_scope = self.rate_scope;
        const super_seed_revision = self.super_seed_mode.current();
        const pieces = self.pieces;
        self.reset();
        self.pieces = pieces;
        self.rate_scope = rate_scope;
        self.super_seed_mode.revision.store(super_seed_revision, .release);
        self.admission_required = admission_required;
        self.keep_discovering = keep_discovering;
        if (admitted) self.admission.set(io);
        for (peers) |address| try self.peers.push(io, address);
        for (seed_peers) |address| try self.seed_peers.push(io, address);
    }

    pub fn verified_complete(self: *const Live) bool {
        if (!self.storage_ready.load(.acquire)) return false;
        const count = switch (self.metadata_format() catch return false) {
            .v1 => self.torrent.piece_count(),
            .v2 => self.torrent_v2.piece_count,
        };
        if (count == 0 or count > pieces_max) return false;
        for (self.verified[0 .. count / 8]) |*byte|
            if (byte.load(.acquire) != 0xff) return false;
        const remainder: u3 = @intCast(count % 8);
        if (remainder == 0) return true;
        const mask = ~(@as(u8, 0xff) >> remainder);
        return self.verified[count / 8].load(.acquire) & mask == mask;
    }

    pub fn wait_for_admission(self: *Live, io: Io, deadline_ms: i64) !void {
        if (!self.admission_required) return;
        _ = try self.metadata_format();
        while (!self.admission.isSet()) {
            try io.checkCancel();
            if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return error.Timeout;
            self.admission.waitTimeout(io, .{ .deadline = .{
                .clock = .awake,
                .raw = .fromNanoseconds(@as(i96, deadline_ms) * std.time.ns_per_ms),
            } }) catch |err| {
                if (err != error.Timeout) return err;
            };
        }
        try io.checkCancel();
        if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return error.Timeout;
    }

    pub fn publish_metadata(self: *Live, torrent: torrent_module.Torrent) void {
        if (self.metadata_ready.load(.acquire)) return;
        self.format = .v1;
        self.torrent = torrent;
        self.metadata_ready.store(true, .release);
    }

    pub fn publish_metadata_v2(self: *Live, torrent: torrent_v2_module.Torrent) void {
        self.publish_metadata_v2_selected(torrent, std.math.maxInt(u64));
    }

    pub fn publish_metadata_v2_selected(
        self: *Live,
        torrent: torrent_v2_module.Torrent,
        selected: u64,
    ) void {
        if (self.metadata_ready.load(.acquire)) return;
        self.selected_files.store(selected, .release);
        self.format = .v2;
        self.torrent_v2 = torrent;
        self.metadata_ready.store(true, .release);
    }

    pub fn attach_selection(
        self: *Live,
        words: []std.atomic.Value(u64),
        legacy: u64,
        selected: []const u64,
    ) void {
        self.selected_set = words;
        self.publish_selection(legacy, selected);
    }

    pub fn publish_selection(self: *Live, legacy: u64, selected: []const u64) void {
        for (self.selected_set, 0..) |*word, index| {
            word.store(if (index < selected.len) selected[index] else 0, .release);
        }
        self.selected_files.store(legacy, .release);
    }

    pub fn file_selected(self: *const Live, index: usize) bool {
        if (self.selected_set.len != 0) {
            if (index / 64 >= self.selected_set.len) return false;
            const word = self.selected_set[index / 64].load(.acquire);
            return word & (@as(u64, 1) << @as(u6, @intCast(index % 64))) != 0;
        }
        return file_selection.mask_selects(self.selected_files.load(.acquire), index);
    }

    pub fn metadata_format(self: *const Live) error{MetadataNotReady}!Format {
        if (!self.metadata_ready.load(.acquire)) return error.MetadataNotReady;
        return self.format;
    }

    pub fn metadata_v2(self: *const Live) !torrent_v2_module.Torrent {
        if (try self.metadata_format() != .v2) return error.UnsupportedFormat;
        return self.torrent_v2;
    }

    pub fn publish_storage(self: *Live, storage: files_module.Storage) void {
        self.storage = storage;
        self.storage_ready.store(true, .release);
    }

    pub fn publish_verified(self: *Live, bits: []const u8) error{BufferTooSmall}!void {
        if (bits.len > self.verified.len) return error.BufferTooSmall;
        const verified_used = @max(bits.len, self.verified_bytes_used.load(.acquire));
        for (self.verified[0..verified_used], 0..) |*byte, index| {
            byte.store(if (index < bits.len) bits[index] else 0, .release);
        }
        self.verified_bytes_used.store(@intCast(bits.len), .release);
        const alerted_used = self.files_alerted_bytes_used.swap(0, .acq_rel);
        for (self.files_alerted[0..alerted_used]) |*byte| byte.store(0, .release);
        _ = self.verified_publications.fetchAdd(1, .acq_rel);
    }

    pub fn begin_check(self: *Live) void {
        self.pieces_checked.store(0, .release);
    }

    pub fn count_checked(self: *Live) void {
        _ = self.pieces_checked.fetchAdd(1, .acq_rel);
    }

    pub fn mark_verified(self: *Live, index: u32) error{InvalidPieceIndex}!void {
        if (index >= pieces_max) return error.InvalidPieceIndex;
        const shift: u3 = @intCast(index % 8);
        _ = self.verified_bytes_used.fetchMax(index / 8 + 1, .acq_rel);
        _ = self.verified[index / 8].fetchOr(@as(u8, 0x80) >> shift, .release);
    }

    pub fn mark_downloaded(self: *Live, io: Io, index: u32) error{InvalidPieceIndex}!void {
        if (index >= pieces_max) return error.InvalidPieceIndex;
        const mask = @as(u8, 0x80) >> @intCast(index % 8);
        _ = self.direct_alerts_in_flight.fetchAdd(1, .acq_rel);
        defer _ = self.direct_alerts_in_flight.fetchSub(1, .release);
        _ = self.verified_bytes_used.fetchMax(index / 8 + 1, .acq_rel);
        const previous = self.verified[index / 8].fetchOr(mask, .acq_rel);
        if (previous & mask != 0) return;
        const sink = self.alert_sink orelse return;
        if (alerts.claim_once(&self.metadata_alerted)) sink.post(io, .metadata_received, .none);
        sink.post(io, .piece_finished, .{ .piece = index });
        const format = self.metadata_format() catch return;
        switch (format) {
            .v1 => self.post_completed_v1(io, sink, index),
            .v2 => self.post_completed_v2(io, sink, index),
        }
    }

    fn post_completed_v1(self: *Live, io: Io, sink: *const alerts.Sink, piece: u32) void {
        const piece_bytes = @max(self.torrent.piece_length_bytes, 1);
        const piece_start = @as(u64, piece) * piece_bytes;
        const piece_end = piece_start +| piece_bytes;
        const count = @min(self.torrent.files.len, alerts.files_tracked_max);
        var offset_bytes: u64 = 0;
        for (self.torrent.files[0..count], 0..) |file, index| {
            const start_bytes = offset_bytes;
            offset_bytes +|= file.length_bytes;
            if (start_bytes >= piece_end) return;
            if (file.length_bytes == 0 or offset_bytes <= piece_start) continue;
            self.post_if_complete(io, sink, index, .{
                .first_piece = clamp_piece(start_bytes / piece_bytes),
                .end_piece = clamp_piece((offset_bytes - 1) / piece_bytes + 1),
            });
        }
    }

    fn post_completed_v2(self: *Live, io: Io, sink: *const alerts.Sink, piece: u32) void {
        const files = self.torrent_v2.files;
        for (files[0..@min(files.len, alerts.files_tracked_max)], 0..) |file, index| {
            if (piece < file.piece_start or piece - file.piece_start >= file.piece_count) continue;
            self.post_if_complete(io, sink, index, .{
                .first_piece = file.piece_start,
                .end_piece = file.piece_start +| file.piece_count,
            });
        }
    }

    fn post_if_complete(
        self: *Live,
        io: Io,
        sink: *const alerts.Sink,
        file_index: usize,
        span: alerts.FileSpan,
    ) void {
        if (span.end_piece > pieces_max) return;
        var piece = span.first_piece;
        while (piece < span.end_piece) : (piece += 1) {
            const mask = @as(u8, 0x80) >> @intCast(piece % 8);
            if (self.verified[piece / 8].load(.acquire) & mask == 0) return;
        }
        const mask = @as(u8, 0x80) >> @intCast(file_index % 8);
        _ = self.files_alerted_bytes_used.fetchMax(@intCast(file_index / 8 + 1), .acq_rel);
        const previous = self.files_alerted[file_index / 8].fetchOr(mask, .acq_rel);
        if (previous & mask != 0) return;
        self.record_file(io, file_index);
        sink.post(io, .file_completed, .{ .file = @intCast(file_index) });
    }

    fn record_file(self: *Live, io: Io, index: usize) void {
        if (!self.storage_ready.load(.acquire)) return;
        if (self.format == .v1 and self.torrent.files[index].attributes.padding) return;
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        const stat = files_module.file_stat(io, self.storage, index) catch return;
        self.file_records.add(index, stat);
    }

    pub fn metadata(self: *const Live) !torrent_module.Torrent {
        if (try self.metadata_format() != .v1) return error.UnsupportedFormat;
        return self.torrent;
    }

    pub fn range(self: *const Live, file_index: u32, offset: u64, length: u64) !Range {
        const torrent = try self.metadata();
        if (file_index >= torrent.files.len) return error.InvalidFileIndex;
        if (!self.file_selected(file_index)) return error.FileNotSelected;
        return range_for_file(torrent, file_index, offset, length);
    }

    pub fn prioritize(self: *Live, file_index: u32, offset: u64, length: u64) !void {
        const requested = try self.range(file_index, offset, length);
        const torrent = try self.metadata();
        _ = try checked_piece_count(torrent);
        const remaining = torrent.files[file_index].length_bytes - offset - length;
        const end_bytes = requested.offset_bytes + requested.length_bytes +
            @min(remaining, lookahead_bytes);
        const first: u32 = @intCast(requested.offset_bytes / torrent.piece_length_bytes);
        const end: u32 = @intCast(end_bytes / torrent.piece_length_bytes +
            @intFromBool(end_bytes % torrent.piece_length_bytes != 0));
        self.window.store((@as(u64, first) << 32) | end, .release);
    }

    pub fn range_verified(self: *const Live, requested: Range) !void {
        const torrent = try self.metadata();
        const count = try checked_piece_count(torrent);
        if (!self.storage_ready.load(.acquire)) return error.StorageNotReady;
        if (requested.length_bytes == 0 or requested.offset_bytes > torrent.length_bytes or
            requested.length_bytes > torrent.length_bytes - requested.offset_bytes)
        {
            return error.InvalidRange;
        }
        const first = requested.offset_bytes / torrent.piece_length_bytes;
        const last = (requested.offset_bytes + requested.length_bytes - 1) /
            torrent.piece_length_bytes;
        if (last >= count) return error.InvalidRange;
        for (first..last + 1) |index| {
            const shift: u3 = @intCast(index % 8);
            if (self.verified[index / 8].load(.acquire) & (@as(u8, 0x80) >> shift) == 0) {
                return error.RangeNotReady;
            }
        }
    }

    pub fn close(self: *Live, io: Io) void {
        if (self.storage_ready.swap(false, .acq_rel)) self.storage.close(io);
    }
};

pub fn range_for_file(
    torrent: torrent_module.Torrent,
    file_index: u32,
    offset: u64,
    length: u64,
) !Range {
    if (file_index >= torrent.files.len) return error.InvalidFileIndex;
    const file = torrent.files[file_index];
    if (length == 0 or offset > file.length_bytes or length > file.length_bytes - offset)
        return error.InvalidRange;
    var base: u64 = 0;
    for (torrent.files[0..file_index]) |previous| {
        const sum = @addWithOverflow(base, previous.length_bytes);
        if (sum[1] != 0) return error.Overflow;
        base = sum[0];
    }
    if (base > torrent.length_bytes or file.length_bytes > torrent.length_bytes - base)
        return error.InvalidMetadata;
    const absolute = @addWithOverflow(base, offset);
    if (absolute[1] != 0 or absolute[0] > torrent.length_bytes or
        length > torrent.length_bytes - absolute[0]) return error.InvalidRange;
    return .{ .offset_bytes = absolute[0], .length_bytes = length };
}

pub fn checked_piece_count(torrent: torrent_module.Torrent) !u32 {
    if (torrent.piece_length_bytes == 0 or torrent.pieces.start > torrent.pieces.end or
        torrent.pieces.end > torrent.source.len or (torrent.pieces.end - torrent.pieces.start) %
        torrent_module.hash_bytes_len != 0) return error.InvalidMetadata;
    const count = torrent.piece_count();
    const expected = torrent.length_bytes / torrent.piece_length_bytes +
        @intFromBool(torrent.length_bytes % torrent.piece_length_bytes != 0);
    if (count > pieces_max or count != expected) return error.InvalidMetadata;
    return count;
}

const test_source: [64 * 20]u8 = @splat(0);
const test_files = [_]torrent_module.File{
    .{ .length_bytes = 32 * 1024 * 1024, .path_components_start = 0, .path_components_count = 0 },
    .{ .length_bytes = 32 * 1024 * 1024, .path_components_start = 0, .path_components_count = 0 },
};

fn test_torrent() torrent_module.Torrent {
    return .{
        .source = &test_source,
        .files = &test_files,
        .path_components = &.{},
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{ .start = 0, .end = test_source.len },
        .length_bytes = 64 * 1024 * 1024,
        .piece_length_bytes = 1024 * 1024,
        .info_hash = @splat(0),
        .multi_file = true,
    };
}

test "storage admission: metadata permission and absolute deadline are required" {
    const io = testing_io;
    var live: Live = .{ .admission_required = true };
    const expired_ms = Io.Clock.awake.now(io).toMilliseconds() - 1;
    try std.testing.expectError(error.MetadataNotReady, live.wait_for_admission(io, expired_ms));
    live.publish_metadata(test_torrent());
    try std.testing.expectError(error.Timeout, live.wait_for_admission(io, expired_ms));
    live.admission.set(io);
    try std.testing.expectError(error.Timeout, live.wait_for_admission(io, expired_ms));
    try live.wait_for_admission(io, Io.Clock.awake.now(io).toMilliseconds() + 1000);
    try std.testing.expect(!live.storage_ready.load(.acquire));
    live.reset();
    try std.testing.expect(!live.admission_required);
    try std.testing.expect(!live.admission.isSet());
}

test "storage admission: pending permission expires at the absolute deadline" {
    const io = testing_io;
    var live: Live = .{ .admission_required = true };
    live.publish_metadata(test_torrent());
    const deadline_ms = Io.Clock.awake.now(io).toMilliseconds() + 20;
    try std.testing.expectError(error.Timeout, live.wait_for_admission(io, deadline_ms));
    try std.testing.expect(Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms);
    try std.testing.expect(!live.admission.isSet());
    try std.testing.expect(!live.storage_ready.load(.acquire));
}

test "stream: file-local ranges gain sixteen MiB lookahead without crossing their file" {
    var live: Live = .{};
    try std.testing.expectError(error.MetadataNotReady, live.metadata());
    live.publish_metadata(test_torrent());
    try live.prioritize(1, 1024 * 1024, 1);
    try std.testing.expectEqual((@as(u64, 33) << 32) | 50, live.window.load(.acquire));
    try live.prioritize(1, 31 * 1024 * 1024, 1);
    try std.testing.expectEqual((@as(u64, 63) << 32) | 64, live.window.load(.acquire));
    const requested = try live.range(1, 0, 2);
    try std.testing.expectEqual(@as(u64, 32 * 1024 * 1024), requested.offset_bytes);
    try std.testing.expectEqual(@as(u64, 2), requested.length_bytes);
}

test "stream: piece controls survive resume resets and keep attached memory on reset" {
    const io = testing_io;
    var live: Live = undefined;
    in_place.assign_defaults(Live, &live);
    var priorities: [4]u8 = undefined;
    var deadlines: [4]piece_controls.Deadline = undefined;
    var deadline_alerts: [4]bool = undefined;
    live.pieces.attach(.{
        .priorities = &priorities,
        .deadlines = &deadlines,
        .deadline_alerts = &deadline_alerts,
    });
    live.pieces.set_sequential(true);
    try live.pieces.set_priorities(io, &.{ 1, 2 });
    try live.pieces.set_deadline(io, .{ .piece_index = 1, .deadline_ms = 9 }, true);
    try live.reset_for_resume(io);
    try std.testing.expect(live.pieces.sequential_download());
    var output: [4]u8 = undefined;
    const kept = try live.pieces.explicit_priorities(io, &output);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2 }, kept);
    var copied: [4]piece_controls.Deadline = undefined;
    try std.testing.expectEqual(@as(usize, 1), (try live.pieces.copy_deadlines(
        io,
        &copied,
    )).len);
    live.reset();
    try std.testing.expect(!live.pieces.sequential_download());
    try std.testing.expectEqual(@as(usize, 4), live.pieces.memory.priorities.len);
    const cleared = try live.pieces.explicit_priorities(io, &output);
    try std.testing.expectEqual(@as(usize, 0), cleared.len);
}

test "stream: verification is published only for complete pieces and clears on reset" {
    var live: Live = .{};
    live.publish_metadata(test_torrent());
    const requested = try live.range(0, 0, 1);
    try std.testing.expectError(error.StorageNotReady, live.range_verified(requested));
    live.storage_ready.store(true, .release);
    try std.testing.expectError(error.RangeNotReady, live.range_verified(requested));
    try live.mark_verified(0);
    try live.range_verified(requested);
    try live.mark_verified(32);
    try live.range_verified(try live.range(1, 0, 1));
    try live.publish_verified(&.{0x80});
    try std.testing.expectError(error.RangeNotReady, live.range_verified(try live.range(1, 0, 1)));
    try live.range_verified(requested);
    live.reset();
    try std.testing.expectError(error.MetadataNotReady, live.metadata());
    try std.testing.expectEqual(@as(u64, 0), live.window.load(.acquire));
    try std.testing.expectEqual(@as(u8, 0), live.verified[0].load(.acquire));
}

test "stream: empty invalid overflowing and cross-file requests fail explicitly" {
    var live: Live = .{};
    live.publish_metadata(test_torrent());
    try std.testing.expectError(error.InvalidFileIndex, live.range(2, 0, 1));
    try std.testing.expectError(error.InvalidRange, live.range(0, 0, 0));
    try std.testing.expectError(error.InvalidRange, live.range(0, 32 * 1024 * 1024, 1));
    try std.testing.expectError(
        error.InvalidRange,
        live.range(0, 1, std.math.maxInt(u64)),
    );
    try std.testing.expectError(error.InvalidPieceIndex, live.mark_verified(pieces_max));
    var large_bits: [pieces_max / 8 + 1]u8 = @splat(0);
    try std.testing.expectError(
        error.BufferTooSmall,
        live.publish_verified(&large_bits),
    );
}

test "stream: bounded file-range fuzz preserves exact validated byte offsets" {
    try std.testing.fuzz({}, fuzz_ranges, .{});
}

fn fuzz_ranges(_: void, smith: *std.testing.Smith) !void {
    var live: Live = .{};
    live.publish_metadata(test_torrent());
    const index: u32 = if (smith.value(bool)) @intCast(smith.index(3)) else smith.value(u32);
    const offset_limit = 32 * 1024 * 1024 + 1;
    const offset: u64 = if (smith.value(bool)) smith.index(offset_limit) else smith.value(u64);
    const length: u64 = if (smith.value(bool)) smith.index(1025) else smith.value(u64);
    const requested = live.range(index, offset, length) catch return;
    try std.testing.expect(index < test_files.len);
    try std.testing.expect(length != 0 and offset + length <= test_files[index].length_bytes);
    try std.testing.expectEqual(
        @as(u64, index) * 32 * 1024 * 1024 + offset,
        requested.offset_bytes,
    );
    try std.testing.expectEqual(length, requested.length_bytes);
    try live.prioritize(index, offset, length);
    const window = live.window.load(.acquire);
    try std.testing.expect(window >> 32 < @as(u32, @truncate(window)));
    try std.testing.expect(@as(u32, @truncate(window)) <= 64);
}

test "stream: excluded files reject reads and priority even when their boundary is verified" {
    var live: Live = .{};
    live.selected_files.store(2, .release);
    live.publish_metadata(test_torrent());
    live.storage_ready.store(true, .release);
    try live.mark_verified(0);
    try live.mark_verified(32);
    try std.testing.expectError(error.FileNotSelected, live.range(0, 0, 1));
    try std.testing.expectError(error.FileNotSelected, live.prioritize(0, 0, 1));
    try live.range_verified(try live.range(1, 0, 1));
    try live.prioritize(1, 0, 1);
    live.reset();
    live.publish_metadata(test_torrent());
    _ = try live.range(0, 0, 1);
    try std.testing.expectEqual(std.math.maxInt(u64), live.selected_files.load(.acquire));
}

test "stream: format and catalogue publish once before ready and remain immutable until reset" {
    const source = "d4:infod9:file treed1:ad0:d6:lengthi0eeee" ++
        "12:meta versioni2e4:name1:t12:piece lengthi16384ee12:piece layersdee";
    const bencode = @import("../bencode.zig");
    var nodes: [64]bencode.Node = undefined;
    var files: [2]torrent_v2_module.File = undefined;
    var paths: [2]bencode.Span = undefined;
    const catalogue = try torrent_v2_module.parse(source, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    var live: Live = .{};
    try std.testing.expectError(error.MetadataNotReady, live.metadata_format());
    try std.testing.expectError(error.MetadataNotReady, live.metadata());
    try std.testing.expectError(error.MetadataNotReady, live.metadata_v2());
    live.publish_metadata_v2(catalogue);
    try std.testing.expectEqual(Format.v2, try live.metadata_format());
    try std.testing.expectError(error.UnsupportedFormat, live.metadata());
    live.publish_metadata(test_torrent());
    var changed = catalogue;
    changed.info_hash[0] ^= 1;
    live.publish_metadata_v2(changed);
    const retained = try live.metadata_v2();
    try std.testing.expectEqualSlices(u8, &catalogue.info_hash, &retained.info_hash);
    try std.testing.expectEqual(Format.v2, try live.metadata_format());
    live.reset();
    try std.testing.expectError(error.MetadataNotReady, live.metadata_v2());
    live.publish_metadata(test_torrent());
    live.publish_metadata_v2(catalogue);
    try std.testing.expectEqual(Format.v1, try live.metadata_format());
    try std.testing.expectError(error.UnsupportedFormat, live.metadata_v2());
    try std.testing.expectEqual(@as(u64, 64 * 1024 * 1024), (try live.metadata()).length_bytes);
}

test "live stream: resume preserves admitted peers and storage permission without metadata" {
    const io = testing_io;
    var live: Live = .{ .admission_required = true };
    var live_inboxes: InboxRecords = .{};
    live.bind_inboxes(&live_inboxes);
    live.admission.set(io);
    try live.peers.push(io, .{ .ip4 = .loopback(1234) });
    try live.seed_peers.push(io, .{ .ip4 = .loopback(4321) });
    live.metadata_ready.store(true, .release);
    try std.testing.expect(try live.super_seed_mode.set(io, true));
    const mode_revision = live.super_seed_mode.current();
    try live.reset_for_resume(io);
    try std.testing.expect(live.super_seed_mode.enabled(false));
    try std.testing.expectEqual(mode_revision, live.super_seed_mode.current());
    try std.testing.expect(live.admission_required);
    try std.testing.expect(live.admission.isSet());
    try std.testing.expect(!live.metadata_ready.load(.acquire));
    var output: [1]Io.net.IpAddress = undefined;
    var revision: u64 = 0;
    const peers = try live.peers.copy_since(io, &revision, &output);
    try std.testing.expectEqual(@as(usize, 1), peers.len);
    try std.testing.expectEqual(@as(u16, 1234), peers[0].getPort());
    var seed_revision: u64 = 0;
    const seed_peers = try live.seed_peers.copy_since(io, &seed_revision, &output);
    try std.testing.expectEqual(@as(usize, 1), seed_peers.len);
    try std.testing.expectEqual(@as(u16, 4321), seed_peers[0].getPort());
}

test "live stream: complete proof requires global verified data and bounds every bitfield read" {
    for ([_]u32{ 0, 1, 7, 8, 9, 64, pieces_max, pieces_max + 1 }) |count| {
        var live: Live = .{};
        var torrent = test_torrent();
        torrent.pieces = .{ .start = 0, .end = count * 20 };
        live.publish_metadata(torrent);
        for (&live.verified) |*byte| byte.store(0xff, .release);
        try std.testing.expect(!live.verified_complete());
        live.storage_ready.store(true, .release);
        if (count == 0 or count > pieces_max) {
            try std.testing.expect(!live.verified_complete());
            continue;
        }
        try std.testing.expect(live.verified_complete());
        live.verified[(count - 1) / 8].store(0x7f, .release);
        try std.testing.expect(!live.verified_complete());
        live.verified[(count - 1) / 8].store(0xff, .release);
        live.selected_files.store(0, .release);
        try std.testing.expect(live.verified_complete());
    }
}

test "stream: downloaded pieces post piece and file completion once at the source" {
    const io = testing_io;
    const queue = try std.testing.allocator.create(alerts.Queue);
    defer std.testing.allocator.destroy(queue);
    queue.reset();
    try queue.configure(io, 128, alerts.mask_all);
    const sink: alerts.Sink = .{ .queue = queue, .handle = 3 };
    const live = try std.testing.allocator.create(Live);
    defer std.testing.allocator.destroy(live);
    in_place.assign_defaults(Live, live);
    live.alert_sink = &sink;
    live.reset();
    try std.testing.expectEqual(@as(?*const alerts.Sink, &sink), live.alert_sink);
    live.publish_metadata(test_torrent());
    for (0..31) |index| try live.mark_downloaded(io, @intCast(index));
    try live.mark_downloaded(io, 63);
    try live.mark_downloaded(io, 31);
    try live.mark_downloaded(io, 31);
    try std.testing.expectError(error.InvalidPieceIndex, live.mark_downloaded(io, pieces_max));
    var output: [64]alerts.Alert = undefined;
    const popped = queue.pop(io, &output).alerts;
    try std.testing.expectEqual(@as(usize, 35), popped.len);
    try std.testing.expectEqual(alerts.Kind.metadata_received, popped[0].kind);
    try std.testing.expectEqual(alerts.Kind.piece_finished, popped[1].kind);
    try std.testing.expectEqual(alerts.Kind.piece_finished, popped[33].kind);
    try std.testing.expectEqual(@as(u32, 31), popped[33].payload.piece);
    try std.testing.expectEqual(alerts.Kind.file_completed, popped[34].kind);
    try std.testing.expectEqual(@as(u32, 0), popped[34].payload.file);
    try std.testing.expectEqual(@as(u32, 3), popped[34].handle);
    try live.mark_verified(40);
    try std.testing.expectEqual(@as(usize, 0), queue.pop(io, &output).alerts.len);
}
