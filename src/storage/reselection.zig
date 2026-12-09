const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const files = @import("files.zig");
const metainfo = @import("../torrent/metainfo.zig");
const piece = @import("../torrent/piece.zig");
const stage_module = @import("piece_stage.zig");
const resume_module = @import("resume.zig");

pub const pieces_max = 65536;
pub const Buffers = struct {
    verified: []u8,
    piece: []u8,
    stage: *stage_module.Workspace,
};
pub const Report = struct {
    selected_files: u64 = 0,
    created_mask: u64 = 0,
    created_count: u32 = 0,
    invalidated_pieces: u32 = 0,
    recovered_pieces: u32 = 0,
};
pub const Options = struct { deadline_ms: i64, report: ?*Report = null };

const Transaction = struct {
    io: Io,
    torrent: metainfo.Torrent,
    source: *files.Workspace,
    target: files.Workspace,
    buffers: Buffers,
    options: Options,
    report: Report,
    verified: [pieces_max / 8]u8 = undefined,

    fn changed(self: *Transaction, index: usize) bool {
        const before = self.source.active_entries()[index].selected;
        return before != self.target.active_entries()[index].selected;
    }

    fn prepare(self: *Transaction, selected: []const u64) !void {
        for (self.target.active_entries(), 0..) |*entry, index| {
            entry.selected = has_word(selected, index);
            if (!entry.selected or entry.materialized) continue;
            try check(self.io, self.options.deadline_ms);
            var created = false;
            files.materialize_staged(
                self.io,
                self.torrent,
                self.source,
                &self.target,
                index,
                &created,
            ) catch |err| {
                if (created) self.record_created(index);
                return err;
            };
            if (created) self.record_created(index);
        }
    }

    fn record_created(self: *Transaction, index: usize) void {
        self.report.created_count += 1;
        if (index < 64) self.report.created_mask |= bit(index);
    }

    fn migrate(self: *Transaction) !void {
        var stage: ?stage_module.Stage = null;
        defer if (stage) |*active| active.close();
        for (0..self.torrent.piece_count()) |index| {
            const info = try piece.info(self.torrent, @intCast(index));
            if (!self.touches(info)) continue;
            try check(self.io, self.options.deadline_ms);
            const existing = resume_module.has_piece(self.buffers.verified, info.index);
            const storage: files.Storage = .{
                .multi = if (existing) self.source else &self.target,
            };
            const captured = self.capture(storage, info, &stage) catch |err| {
                if (!corruption(err)) return err;
                clear(self.verified[0..], info.index);
                if (existing) {
                    clear(self.buffers.verified, info.index);
                    self.report.invalidated_pieces += 1;
                }
                continue;
            };
            if (existing) try self.copy_changed(info, captured, &stage);
            mark(&self.verified, info.index);
            if (!existing) self.report.recovered_pieces += 1;
        }
    }

    fn touches(self: *Transaction, info: piece.Info) bool {
        const start = @as(u64, info.index) * self.torrent.piece_length_bytes;
        const end = start + info.length_bytes;
        const entries = self.target.active_entries();
        var index = files.first_entry_at(entries, start);
        while (index < entries.len and entries[index].offset_bytes < end) : (index += 1) {
            const entry = entries[index];
            if (entry.length_bytes != 0 and self.changed(index) and
                start < entry.offset_bytes + entry.length_bytes) return true;
        }
        return false;
    }

    fn capture(
        self: *Transaction,
        storage: files.Storage,
        info: piece.Info,
        stage: *?stage_module.Stage,
    ) !?[]const u8 {
        const start = @as(u64, info.index) * self.torrent.piece_length_bytes;
        if (info.length_bytes <= self.buffers.piece.len) {
            const bytes = self.buffers.piece[0..info.length_bytes];
            if (try storage.read(self.io, bytes, start) != bytes.len)
                return error.FileLengthMismatch;
            try check(self.io, self.options.deadline_ms);
            try piece.verify(info, bytes);
            return bytes;
        }
        if (stage.* == null) stage.* = try stage_module.Stage.open(self.io, self.buffers.stage);
        try stage.*.?.load_verified(storage, start, .{
            .piece_index = info.index,
            .data_length_bytes = info.length_bytes,
            .sha1 = info.hash,
            .sha1_length_bytes = info.length_bytes,
        }, self.options.deadline_ms);
        return null;
    }

    fn copy_changed(
        self: *Transaction,
        info: piece.Info,
        captured: ?[]const u8,
        stage: *?stage_module.Stage,
    ) !void {
        const start = @as(u64, info.index) * self.torrent.piece_length_bytes;
        const end = start + info.length_bytes;
        const entries = self.target.active_entries();
        var index = files.first_entry_at(entries, start);
        while (index < entries.len and entries[index].offset_bytes < end) : (index += 1) {
            if (!self.changed(index)) continue;
            const entry = entries[index];
            const first = @max(start, entry.offset_bytes);
            const last = @min(end, entry.offset_bytes + entry.length_bytes);
            if (first >= last) continue;
            const span: Span = .{ .start = start, .first = first, .last = last };
            try self.copy_range(index, span, captured, stage);
        }
    }

    const Span = struct { start: u64, first: u64, last: u64 };

    fn copy_range(
        self: *Transaction,
        index: usize,
        span: Span,
        captured: ?[]const u8,
        stage: *?stage_module.Stage,
    ) !void {
        const entry = self.target.active_entries()[index];
        var position = span.first;
        while (position < span.last) {
            try check(self.io, self.options.deadline_ms);
            const remaining = span.last - position;
            const count: usize = @intCast(@min(remaining, stage_module.range_bytes_max));
            const offset: usize = @intCast(position - span.start);
            const bytes = if (captured) |snapshot|
                snapshot[offset..][0..count]
            else
                try stage.*.?.read_verified_range(
                    @intCast(offset),
                    self.buffers.piece[0..count],
                    self.options.deadline_ms,
                );
            if (entry.selected) {
                try files.write_entry(
                    self.io,
                    &self.target,
                    index,
                    bytes,
                    position - entry.offset_bytes,
                );
            } else try files.write_unselected(self.io, &self.target, bytes, position);
            position += count;
        }
    }
};

pub fn reselect(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    selected: u64,
    buffers: Buffers,
    options: Options,
) !Report {
    if (torrent.files.len > 64) return error.TooManyFiles;
    const words = [1]u64{selected};
    return reselect_set(io, storage, torrent, &words, buffers, options);
}

pub fn reselect_set(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    selected: []const u64,
    buffers: Buffers,
    options: Options,
) !Report {
    const workspace = switch (storage) {
        .single => return error.DynamicSelectionUnsupported,
        .multi => |workspace| workspace,
    };
    try validate(workspace, torrent, selected, buffers);
    var transaction: Transaction = .{
        .io = io,
        .torrent = torrent,
        .source = workspace,
        .target = undefined,
        .buffers = buffers,
        .options = options,
        .report = .{ .selected_files = legacy_mask(workspace.active_entries()) },
    };
    defer {
        if (options.report) |report| report.* = transaction.report;
    }
    if (!differs(workspace.active_entries(), selected)) return transaction.report;
    try files.begin_transaction(io, workspace, &transaction.target);
    errdefer files.abort_transaction(io, workspace, &transaction.target);
    const length = (torrent.piece_count() + 7) / 8;
    @memcpy(transaction.verified[0..length], buffers.verified[0..length]);
    try transaction.prepare(selected);
    try transaction.migrate();
    try check(io, options.deadline_ms);
    try (files.Storage{ .multi = &transaction.target }).sync(io);
    try check(io, options.deadline_ms);
    files.commit_transaction(workspace, &transaction.target);
    @memcpy(buffers.verified[0..length], transaction.verified[0..length]);
    transaction.report.selected_files = legacy_mask(workspace.active_entries());
    return transaction.report;
}

fn differs(entries: []const files.Entry, selected: []const u64) bool {
    for (entries, 0..) |entry, index| {
        if (entry.selected != has_word(selected, index)) return true;
    }
    return false;
}

pub fn legacy_mask(entries: []const files.Entry) u64 {
    var mask: u64 = 0;
    var all = true;
    for (entries, 0..) |entry, index| {
        if (!entry.selected) all = false else if (index < 64) mask |= bit(index);
    }
    if (entries.len > 64 and all) return std.math.maxInt(u64);
    return mask;
}

fn has_word(words: []const u64, index: usize) bool {
    return words[index / 64] & bit(index % 64) != 0;
}

fn validate_words(count: usize, words: []const u64) !void {
    if (words.len < (count + 63) / 64) return error.InvalidFileIndex;
    for (words, 0..) |word, index| {
        const base = index * 64;
        const valid: u64 = if (base >= count)
            0
        else if (count - base >= 64)
            std.math.maxInt(u64)
        else
            (@as(u64, 1) << @as(u6, @intCast(count - base))) - 1;
        if (word & ~valid != 0) return error.InvalidFileIndex;
    }
}

fn validate(
    workspace: *files.Workspace,
    torrent: metainfo.Torrent,
    selected: []const u64,
    buffers: Buffers,
) !void {
    const unselected_store = workspace.sidecar != null or workspace.part != null;
    if (!workspace.dynamic_selection or !unselected_store or workspace.root == null)
        return error.DynamicSelectionUnsupported;
    if (workspace.pooled() and !workspace.large) return error.InvalidStorage;
    try files.validate_scaled(torrent, workspace.order);
    if (workspace.count != torrent.files.len or workspace.total_bytes != torrent.length_bytes)
        return error.InvalidStorage;
    try validate_words(workspace.count, selected);
    if (torrent.pieces.start > torrent.pieces.end or torrent.pieces.end > torrent.source.len or
        (torrent.pieces.end - torrent.pieces.start) % 20 != 0) return error.InvalidMetadata;
    if (torrent.piece_count() > pieces_max) return error.TooManyPieces;
    if (torrent.piece_length_bytes == 0 or
        torrent.piece_length_bytes > stage_module.piece_bytes_max)
        return error.PieceTooLarge;
    if (buffers.verified.len < (torrent.piece_count() + 7) / 8 or
        buffers.piece.len < stage_module.range_bytes_max) return error.BufferTooSmall;
    if (overlaps(buffers.verified, torrent.source) or
        overlaps(buffers.piece, torrent.source) or overlaps(buffers.piece, buffers.verified) or
        overlaps(buffers.piece, std.mem.asBytes(buffers.stage)) or
        overlaps(buffers.verified, std.mem.asBytes(buffers.stage))) return error.OverlappingBuffers;
    const expected = torrent.length_bytes / torrent.piece_length_bytes +
        @intFromBool(torrent.length_bytes % torrent.piece_length_bytes != 0);
    if (torrent.piece_count() != expected) return error.InvalidMetadata;
    if (torrent.piece_count() != 0) _ = try piece.info(torrent, 0);
}

fn check(io: Io, deadline_ms: i64) !void {
    try io.checkCancel();
    if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return error.Timeout;
}

fn corruption(err: anyerror) bool {
    return err == error.HashMismatch or err == error.FileLengthMismatch;
}

fn bit(index: usize) u64 {
    return @as(u64, 1) << @as(u6, @intCast(index));
}

fn mark(bits: []u8, index: u32) void {
    bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
}

fn clear(bits: []u8, index: u32) void {
    bits[index / 8] &= ~(@as(u8, 0x80) >> @as(u3, @intCast(index % 8)));
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const a = @intFromPtr(left.ptr);
    const b = @intFromPtr(right.ptr);
    return if (a <= b) b - a < left.len else a - b < right.len;
}

const Fixture = struct {
    source: [47]u8 = undefined,
    entries: [3]metainfo.File = .{
        .{ .length_bytes = 2, .path_components_start = 0, .path_components_count = 1 },
        .{ .length_bytes = 0, .path_components_start = 1, .path_components_count = 1 },
        .{ .length_bytes = 3, .path_components_start = 2, .path_components_count = 1 },
    },
    paths: [3]@import("../bencode.zig").Span = .{
        .{ .start = 40, .end = 41 }, .{ .start = 41, .end = 46 }, .{ .start = 46, .end = 47 },
    },

    fn torrent(self: *Fixture) metainfo.Torrent {
        std.crypto.hash.Sha1.hash("abc", self.source[0..20], .{});
        std.crypto.hash.Sha1.hash("de", self.source[20..40], .{});
        @memcpy(self.source[40..], "aemptyc");
        return .{
            .source = &self.source,
            .files = &self.entries,
            .path_components = &self.paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = 0, .end = 40 },
            .length_bytes = 5,
            .piece_length_bytes = 3,
            .info_hash = @splat(7),
            .multi_file = true,
        };
    }
};

const TestBuffers = struct {
    bytes: [65536]u8 = undefined,
    stage: stage_module.Workspace = undefined,
    verified: [1]u8 = .{0xc0},

    fn buffers(self: *TestBuffers) Buffers {
        return .{ .verified = &self.verified, .piece = &self.bytes, .stage = &self.stage };
    }
};

fn test_path(dir: Io.Dir, name: []const u8, buffer: []u8) ![]const u8 {
    var parent: [files.path_bytes_max]u8 = undefined;
    const length = try dir.realPath(testing_io, &parent);
    return std.fmt.bufPrint(buffer, "{s}/{s}", .{ parent[0..length], name });
}

fn test_options() Options {
    return .{ .deadline_ms = Io.Clock.awake.now(testing_io).toMilliseconds() + 60000 };
}

fn expect_file(dir: Io.Dir, path: []const u8, expected: []const u8) !void {
    const file = try dir.openFile(testing_io, path, .{});
    defer file.close(testing_io);
    var bytes: [32]u8 = undefined;
    const length = try file.readPositionalAll(testing_io, &bytes, 0);
    try std.testing.expectEqualStrings(expected, bytes[0..length]);
}

test "reselection: boundary snapshots preserve excluded files and empty activation" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, torrent, .{
        .path = try test_path(temporary.dir, "output", &path),
        .selected_files = 1,
        .dynamic_selection = true,
    }, &workspace);
    defer storage.close(io);
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(@TypeOf(buffers.*), buffers);
    try storage.write(io, "abcde", 0);
    const moved = try reselect(io, storage, torrent, 4, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u64, 4), moved.created_mask);
    try expect_file(temporary.dir, "output/a", "ab");
    try expect_file(temporary.dir, "output/c", "cde");
    _ = try reselect(io, storage, torrent, 0, buffers.buffers(), test_options());
    try storage.write(io, "X", 0);
    try expect_file(temporary.dir, "output/a", "ab");
    try expect_file(temporary.dir, "output/c", "cde");
    const activated = try reselect(io, storage, torrent, 2, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u64, 2), activated.created_mask);
    try expect_file(temporary.dir, "output/empty", "");
    try std.testing.expect(workspace.entries[0].materialized and !workspace.entries[0].selected);
}

test "reselection: dynamic libtorrent part file holds and exports boundary bytes" {
    const io = testing_io;
    const allocator = std.testing.allocator;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    var memory = try files.Memory.init(allocator, .{ .files_capacity = 64, .pieces_capacity = 16 });
    defer memory.deinit(allocator);
    const tuning: files.Tuning = .{ .memory = memory, .use_part_file = true };
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, torrent, tuning.apply(true, .{
        .path = try test_path(temporary.dir, "output", &path),
        .selected_files = 4,
        .dynamic_selection = true,
    }), &workspace);
    defer storage.close(io);
    try std.testing.expect(workspace.part != null and workspace.sidecar == null);
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(@TypeOf(buffers.*), buffers);
    try storage.write(io, "abcde", 0);
    try std.testing.expectError(error.FileNotFound, temporary.dir.statFile(io, "output/a", .{}));
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.statFile(io, "output/.zigtorrent.parts", .{}),
    );
    const name = @import("part_file.zig").name(torrent.info_hash);
    var part_path: [96]u8 = undefined;
    const relative = try std.fmt.bufPrint(&part_path, "output/{s}", .{&name});
    _ = try temporary.dir.statFile(io, relative, .{});
    const moved = try reselect(io, storage, torrent, 1, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u64, 1), moved.created_mask);
    try expect_file(temporary.dir, "output/a", "ab");
    try expect_file(temporary.dir, "output/c", "cde");
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
    try std.testing.expectEqual(@as(u8, 0xc0), buffers.verified[0]);
}

test "reselection: zero selection materializes verified bytes without a network" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, torrent, .{
        .path = try test_path(temporary.dir, "output", &path),
        .selected_files = 0,
        .dynamic_selection = true,
    }, &workspace);
    defer storage.close(io);
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(@TypeOf(buffers.*), buffers);
    try storage.write(io, "abcde", 0);
    try std.testing.expectError(error.FileNotFound, temporary.dir.statFile(io, "output/a", .{}));
    _ = try reselect(io, storage, torrent, 7, buffers.buffers(), test_options());
    try expect_file(temporary.dir, "output/a", "ab");
    try expect_file(temporary.dir, "output/c", "cde");
    try expect_file(temporary.dir, "output/empty", "");
    try std.testing.expectEqual(@as(u8, 0xc0), buffers.verified[0]);
}

test "reselection: corrupted pieces are invalidated before materialization" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, torrent, .{
        .path = try test_path(temporary.dir, "output", &path),
        .selected_files = 0,
        .dynamic_selection = true,
    }, &workspace);
    defer storage.close(io);
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(@TypeOf(buffers.*), buffers);
    try storage.write(io, "abXde", 0);
    const report = try reselect(io, storage, torrent, 4, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u32, 1), report.invalidated_pieces);
    try std.testing.expectEqual(@as(u8, 0x40), buffers.verified[0]);
    try std.testing.expectEqual(@as(u64, 3), (try workspace.entries[2].file.stat(io)).size);
}

const FailedSync = struct {
    fn sync(_: ?*anyopaque, _: Io.File) Io.File.SyncError!void {
        return error.NoSpaceLeft;
    }
};

test "reselection: flush failure rolls back routing closes new handles and reports created paths" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: files.Workspace = .{};
    const output = try test_path(temporary.dir, "output", &path);
    var storage = try files.open(io, torrent, .{
        .path = output,
        .selected_files = 0,
        .dynamic_selection = true,
    }, &workspace);
    defer storage.close(io);
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(@TypeOf(buffers.*), buffers);
    try storage.write(io, "abcde", 0);
    var vtable = io.vtable.*;
    vtable.fileSync = FailedSync.sync;
    const failing_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    var report: Report = .{};
    var options = test_options();
    options.report = &report;
    try std.testing.expectError(
        error.NoSpaceLeft,
        reselect(failing_io, storage, torrent, 4, buffers.buffers(), options),
    );
    try std.testing.expectEqual(@as(u64, 4), report.created_mask);
    try std.testing.expectEqual(@as(u64, 0), report.selected_files);
    try std.testing.expect(!workspace.entries[2].materialized);
    try expect_file(temporary.dir, "output/c", "cde");
    storage.close(io);
    storage = try files.open(io, torrent, .{
        .path = output,
        .selected_files = 0,
        .dynamic_selection = true,
        .resume_existing = true,
    }, &workspace);
    buffers.verified[0] = 0;
    _ = try resume_module.scan_storage(io, storage, torrent, .{
        .piece = &buffers.bytes,
        .verified = &buffers.verified,
    });
    _ = try reselect(io, storage, torrent, 4, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u8, 0xc0), buffers.verified[0]);
}

test "reselection: single file remains absent until activation and Stage handles large pieces" {
    const io = testing_io;
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    for ([_]u32{ 4 * 1024 * 1024, 64 * 1024 * 1024 }) |length| {
        var temporary = std.testing.tmpDir(.{});
        defer temporary.cleanup();
        var fixture: Fixture = .{};
        var torrent = fixture.torrent();
        fixture.entries[0].length_bytes = length;
        torrent.files = fixture.entries[0..1];
        torrent.multi_file = false;
        torrent.length_bytes = length;
        torrent.piece_length_bytes = length;
        torrent.pieces.end = 20;
        var path: [files.path_bytes_max]u8 = undefined;
        var workspace: files.Workspace = .{};
        const storage = try files.open(io, torrent, .{
            .path = try test_path(temporary.dir, "single", &path),
            .selected_files = 0,
            .dynamic_selection = true,
        }, &workspace);
        defer storage.close(io);
        try std.testing.expectError(error.FileNotFound, temporary.dir.statFile(io, "single", .{}));
        in_place.assign_defaults(@TypeOf(buffers.*), buffers);
        buffers.verified[0] = 0x80;
        @memset(&buffers.bytes, 0x5a);
        var sha1 = std.crypto.hash.Sha1.init(.{});
        var position: u64 = 0;
        while (position < length) {
            try storage.write(io, &buffers.bytes, position);
            sha1.update(&buffers.bytes);
            position += buffers.bytes.len;
        }
        sha1.final(fixture.source[0..20]);
        const report = try reselect(io, storage, torrent, 1, buffers.buffers(), test_options());
        try std.testing.expectEqual(@as(u64, 1), report.created_mask);
        try std.testing.expectEqual(
            @as(u64, length),
            (try workspace.entries[0].file.stat(io)).size,
        );
        try std.testing.expectEqual(@as(u32, 1), try resume_module.scan_storage(
            io,
            storage,
            torrent,
            .{ .piece = &buffers.bytes, .verified = &buffers.verified },
        ));
        _ = try reselect(io, storage, torrent, 0, buffers.buffers(), test_options());
        try storage.write(io, "X", 0);
        var first: [1]u8 = undefined;
        _ = try workspace.entries[0].file.readPositionalAll(io, &first, 0);
        try std.testing.expectEqual(@as(u8, 0x5a), first[0]);
    }
}

test "reselection: hostile activation rolls back and never removes created paths" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, torrent, .{
        .path = try test_path(temporary.dir, "output", &path),
        .selected_files = 0,
        .dynamic_selection = true,
    }, &workspace);
    defer storage.close(io);
    const outside = try temporary.dir.createFile(io, "outside", .{ .read = true });
    defer outside.close(io);
    try outside.writePositionalAll(io, "KEEP", 0);
    try temporary.dir.symLink(io, "../outside", "output/c", .{});
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(@TypeOf(buffers.*), buffers);
    try storage.write(io, "abcde", 0);
    var report: Report = .{};
    var options = test_options();
    options.report = &report;
    try std.testing.expectError(
        error.InvalidFileKind,
        reselect(io, storage, torrent, 7, buffers.buffers(), options),
    );
    try std.testing.expectEqual(@as(u64, 3), report.created_mask);
    try std.testing.expectEqual(@as(u64, 0), report.selected_files);
    try std.testing.expect(!workspace.entries[0].materialized);
    try expect_file(temporary.dir, "output/a", "");
    try expect_file(temporary.dir, "outside", "KEEP");
}

test "reselection: existing activated files can recover authenticated pieces" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, torrent, .{
        .path = try test_path(temporary.dir, "output", &path),
        .selected_files = 0,
        .dynamic_selection = true,
    }, &workspace);
    defer storage.close(io);
    const first = try temporary.dir.createFile(io, "output/a", .{});
    try first.writePositionalAll(io, "ab", 0);
    first.close(io);
    const last = try temporary.dir.createFile(io, "output/c", .{});
    try last.writePositionalAll(io, "cde", 0);
    last.close(io);
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(@TypeOf(buffers.*), buffers);
    buffers.verified[0] = 0;
    const report = try reselect(io, storage, torrent, 5, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u32, 2), report.recovered_pieces);
    try std.testing.expectEqual(@as(u64, 0), report.created_mask);
    try std.testing.expectEqual(@as(u8, 0xc0), buffers.verified[0]);
}

test "reselection: hard linked activation preserves the outside inode and rolls back" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, torrent, .{
        .path = try test_path(temporary.dir, "output", &path),
        .selected_files = 0,
        .dynamic_selection = true,
    }, &workspace);
    defer storage.close(io);
    const outside = try temporary.dir.createFile(io, "outside", .{ .read = true });
    defer outside.close(io);
    try outside.writePositionalAll(io, "KEEP", 0);
    try temporary.dir.hardLink("outside", temporary.dir, "output/c", io, .{});
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(@TypeOf(buffers.*), buffers);
    try storage.write(io, "abcde", 0);
    var report: Report = .{};
    var options = test_options();
    options.report = &report;
    try std.testing.expectError(
        error.HardLinkUnsupported,
        reselect(io, storage, torrent, 7, buffers.buffers(), options),
    );
    try std.testing.expectEqual(@as(u64, 3), report.created_mask);
    try std.testing.expectEqual(@as(u64, 0), report.selected_files);
    try std.testing.expect(!workspace.entries[0].materialized);
    try expect_file(temporary.dir, "output/a", "");
    try expect_file(temporary.dir, "outside", "KEEP");
}

test "reselection: truncated sidecar invalidates only the incomplete piece" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, torrent, .{
        .path = try test_path(temporary.dir, "output", &path),
        .selected_files = 0,
        .dynamic_selection = true,
    }, &workspace);
    defer storage.close(io);
    var buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(@TypeOf(buffers.*), buffers);
    try storage.write(io, "abcde", 0);
    try workspace.sidecar.?.setLength(io, files.sidecar_header_bytes + 4);
    const report = try reselect(io, storage, torrent, 4, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u32, 1), report.invalidated_pieces);
    try std.testing.expectEqual(@as(u8, 0x80), buffers.verified[0]);
    try expect_file(temporary.dir, "output/c", "c");
}
