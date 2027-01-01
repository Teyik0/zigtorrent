const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const files = @import("files.zig");
const metainfo = @import("../torrent/metainfo.zig");
const piece = @import("../torrent/piece.zig");
const stage_module = @import("piece_stage.zig");
const resume_module = @import("resume.zig");
const part_file = @import("part_file.zig");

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
    shared_only: bool = false,
    verified: [pieces_max / 8]u8 = undefined,

    fn changed(self: *Transaction, index: usize) bool {
        const before = self.source.active_entries()[index].selected;
        return before != self.target.active_entries()[index].selected;
    }

    fn prepare(self: *Transaction, selected: []const u64) !void {
        for (self.target.active_entries(), 0..) |*entry, index| {
            if (entry.virtual) continue;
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
            if (self.shared_only and !holds_selected(self.torrent, &self.target, info)) continue;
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
    if (excludes_data(workspace.active_entries(), selected))
        try files.ensure_unselected_store(io, torrent, workspace);
    const store_bytes = try files.unselected_store_bytes(io, workspace);
    errdefer undo_store(io, torrent, workspace, store_bytes);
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
    release_store(io, torrent, workspace);
    return transaction.report;
}

pub fn keep_selected(storage: files.Storage, selected: []u64) void {
    const workspace = switch (storage) {
        .single => return,
        .multi => |workspace| workspace,
    };
    for (workspace.active_entries(), 0..) |entry, index| {
        if (entry.selected and !entry.virtual) selected[index / 64] |= bit(index % 64);
    }
}

pub fn save_shared(
    io: Io,
    storage: files.Storage,
    torrent: metainfo.Torrent,
    selected: []const u64,
    buffers: Buffers,
    options: Options,
) !bool {
    const workspace = switch (storage) {
        .single => return error.DynamicSelectionUnsupported,
        .multi => |workspace| workspace,
    };
    try validate(workspace, torrent, selected, buffers);
    if (!differs(workspace.active_entries(), selected)) {
        release_store(io, torrent, workspace);
        return false;
    }
    const opened = workspace.sidecar == null and workspace.part == null;
    try files.ensure_unselected_store(io, torrent, workspace);
    errdefer if (opened) release_store(io, torrent, workspace);
    var transaction: Transaction = .{
        .io = io,
        .torrent = torrent,
        .source = workspace,
        .target = undefined,
        .buffers = buffers,
        .options = options,
        .report = .{},
        .shared_only = true,
    };
    try files.begin_transaction(io, workspace, &transaction.target);
    defer files.abort_transaction(io, workspace, &transaction.target);
    try transaction.prepare(selected);
    try transaction.migrate();
    try (files.Storage{ .multi = &transaction.target }).sync(io);
    return true;
}

pub fn drop_in_place(
    workspace: *files.Workspace,
    torrent: metainfo.Torrent,
    priorities: []const u8,
    pieces: []u8,
) void {
    if (workspace.unselected_store == .omit or priorities.len != workspace.count) return;
    for (workspace.active_entries(), priorities) |entry, priority| {
        if (priority != 0 or !entry.selected or entry.virtual or entry.length_bytes == 0) continue;
        const piece_bytes: u64 = torrent.piece_length_bytes;
        const last = (entry.offset_bytes + entry.length_bytes - 1) / piece_bytes;
        var index = entry.offset_bytes / piece_bytes;
        while (index <= last and index < pieces.len) : (index += 1) {
            const start = index * piece_bytes;
            if (!wants_bytes(workspace, priorities, start, start + piece_bytes)) pieces[index] = 0;
        }
    }
}

fn wants_bytes(
    workspace: *files.Workspace,
    priorities: []const u8,
    start: u64,
    end: u64,
) bool {
    const entries = workspace.active_entries();
    var index = files.first_entry_at(entries, start);
    while (index < entries.len and entries[index].offset_bytes < end) : (index += 1) {
        const entry = entries[index];
        if (entry.virtual or entry.length_bytes == 0) continue;
        if (priorities[index] != 0) return true;
    }
    return false;
}

fn holds_selected(torrent: metainfo.Torrent, workspace: *files.Workspace, info: piece.Info) bool {
    const start = @as(u64, info.index) * torrent.piece_length_bytes;
    const end = start + info.length_bytes;
    const entries = workspace.active_entries();
    var index = files.first_entry_at(entries, start);
    while (index < entries.len and entries[index].offset_bytes < end) : (index += 1) {
        const entry = entries[index];
        if (entry.selected and !entry.virtual and entry.length_bytes != 0) return true;
    }
    return false;
}

fn undo_store(
    io: Io,
    torrent: metainfo.Torrent,
    workspace: *files.Workspace,
    store_bytes: u64,
) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    files.trim_unselected_store(io, workspace, store_bytes) catch {};
    files.release_unselected_store(io, torrent, workspace) catch {};
}

fn release_store(io: Io, torrent: metainfo.Torrent, workspace: *files.Workspace) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    files.release_unselected_store(io, torrent, workspace) catch {};
}

fn excludes_data(entries: []const files.Entry, selected: []const u64) bool {
    for (entries, 0..) |entry, index| {
        if (entry.length_bytes != 0 and !entry.virtual and !has_word(selected, index)) return true;
    }
    return false;
}

fn differs(entries: []const files.Entry, selected: []const u64) bool {
    for (entries, 0..) |entry, index| {
        if (!entry.virtual and entry.selected != has_word(selected, index)) return true;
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
    if (!workspace.dynamic_selection or !files.holds_unselected_store(workspace) or
        workspace.root == null)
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

const StoreOptions = struct { memory: ?files.Memory = null, selected_files: u64 };

fn open_store(
    dir: Io.Dir,
    torrent: metainfo.Torrent,
    options: StoreOptions,
    workspace: *files.Workspace,
) !files.Storage {
    var path: [files.path_bytes_max]u8 = undefined;
    const tuning: files.Tuning = .{
        .memory = options.memory,
        .use_part_file = options.memory != null,
    };
    return files.open(testing_io, torrent, tuning.apply(true, .{
        .path = try test_path(dir, "output", &path),
        .selected_files = options.selected_files,
        .dynamic_selection = true,
        .resume_existing = true,
    }), workspace);
}

fn store_found(dir: Io.Dir, torrent: metainfo.Torrent, part: bool) !bool {
    var bytes: [96]u8 = undefined;
    const name = part_file.name(torrent.info_hash);
    const relative = if (part)
        try std.fmt.bufPrint(&bytes, "output/{s}", .{&name})
    else
        "output/" ++ files.sidecar_name;
    _ = dir.statFile(testing_io, relative, .{}) catch |err| {
        if (err == error.FileNotFound) return false;
        return err;
    };
    return true;
}

fn expect_read(storage: files.Storage, expected: []const u8) !void {
    var bytes: [8]u8 = undefined;
    const length = try storage.read(testing_io, bytes[0..expected.len], 0);
    try std.testing.expectEqualStrings(expected, bytes[0..length]);
}

fn expect_slot(dir: Io.Dir, torrent: metainfo.Torrent, piece_index: u32, slot: u32) !void {
    var bytes: [96]u8 = undefined;
    const name = part_file.name(torrent.info_hash);
    const file = try dir.openFile(testing_io, try std.fmt.bufPrint(&bytes, "output/{s}", .{
        &name,
    }), .{});
    defer file.close(testing_io);
    var entry: [4]u8 = undefined;
    _ = try file.readPositionalAll(testing_io, &entry, 8 + @as(u64, piece_index) * 4);
    try std.testing.expectEqual(slot, std.mem.readInt(u32, &entry, .big));
}

const FailingStore = struct {
    fn sync(_: ?*anyopaque, _: Io.File) Io.File.SyncError!void {
        return error.NoSpaceLeft;
    }

    fn delete(_: ?*anyopaque, _: Io.Dir, _: []const u8) Io.Dir.DeleteFileError!void {
        return error.AccessDenied;
    }
};

const StoreCase = struct {
    temporary: std.testing.TmpDir,
    fixture: Fixture = .{},
    memory: files.Memory,
    buffers: *TestBuffers,

    fn init(self: *StoreCase) !void {
        self.fixture = .{};
        self.temporary = std.testing.tmpDir(.{});
        errdefer self.temporary.cleanup();
        self.memory = try files.Memory.init(std.testing.allocator, .{
            .files_capacity = 64,
            .pieces_capacity = 16,
        });
        errdefer self.memory.deinit(std.testing.allocator);
        self.buffers = try std.testing.allocator.create(TestBuffers);
        in_place.assign_defaults(TestBuffers, self.buffers);
    }

    fn deinit(self: *StoreCase) void {
        std.testing.allocator.destroy(self.buffers);
        self.memory.deinit(std.testing.allocator);
        self.temporary.cleanup();
    }

    fn open(self: *StoreCase, selected: u64, workspace: *files.Workspace) !files.Storage {
        return open_store(self.temporary.dir, self.fixture.torrent(), .{
            .memory = self.memory,
            .selected_files = selected,
        }, workspace);
    }

    fn reselect_to(self: *StoreCase, storage: files.Storage, selected: u64) !void {
        const torrent = self.fixture.torrent();
        _ = try reselect(testing_io, storage, torrent, selected, self.buffers.buffers(), .{
            .deadline_ms = test_options().deadline_ms,
        });
    }
};

test "reselection: part file frees imported slots and is removed once every file is selected" {
    const io = testing_io;
    var case: StoreCase = undefined;
    try case.init();
    defer case.deinit();
    const torrent = case.fixture.torrent();
    var workspace: files.Workspace = .{};
    const storage = try case.open(0, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    try std.testing.expect(workspace.part.?.contains(0) and workspace.part.?.contains(1));
    try case.reselect_to(storage, 4);
    try std.testing.expect(workspace.part.?.contains(0) and !workspace.part.?.contains(1));
    try std.testing.expectEqual(@as(u32, 1), workspace.part.?.allocated_count);
    try expect_slot(case.temporary.dir, torrent, 1, part_file.slot_unallocated);
    try case.reselect_to(storage, 7);
    try std.testing.expect(workspace.part == null);
    try std.testing.expect(!try store_found(case.temporary.dir, torrent, true));
    try expect_read(storage, "abcde");
    try expect_file(case.temporary.dir, "output/a", "ab");
    try expect_file(case.temporary.dir, "output/c", "cde");
    try case.reselect_to(storage, 4);
    try std.testing.expect(try store_found(case.temporary.dir, torrent, true));
    try std.testing.expect(workspace.part.?.contains(0) and !workspace.part.?.contains(1));
    try expect_read(storage, "abcde");
    try case.reselect_to(storage, 7);
    try std.testing.expect(!try store_found(case.temporary.dir, torrent, true));
}

test "reselection: a whole selection resumes without a part file and recreates it to narrow" {
    const io = testing_io;
    var case: StoreCase = undefined;
    try case.init();
    defer case.deinit();
    const torrent = case.fixture.torrent();
    {
        var workspace: files.Workspace = .{};
        const storage = try case.open(0, &workspace);
        defer storage.close(io);
        try storage.write(io, "abcde", 0);
        try case.reselect_to(storage, 7);
    }
    var workspace: files.Workspace = .{};
    const storage = try case.open(7, &workspace);
    defer storage.close(io);
    try std.testing.expect(workspace.part == null);
    try std.testing.expect(!try store_found(case.temporary.dir, torrent, true));
    try expect_read(storage, "abcde");
    try case.reselect_to(storage, 1);
    try std.testing.expect(try store_found(case.temporary.dir, torrent, true));
    try std.testing.expect(workspace.part.?.contains(0) and workspace.part.?.contains(1));
    try expect_read(storage, "abcde");
}

test "reselection: a sync failure before commit keeps every part file slot" {
    const io = testing_io;
    var case: StoreCase = undefined;
    try case.init();
    defer case.deinit();
    const torrent = case.fixture.torrent();
    var workspace: files.Workspace = .{};
    const storage = try case.open(0, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var vtable = io.vtable.*;
    vtable.fileSync = FailingStore.sync;
    const failing_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    try std.testing.expectError(error.NoSpaceLeft, reselect(
        failing_io,
        storage,
        torrent,
        7,
        case.buffers.buffers(),
        test_options(),
    ));
    try std.testing.expect(workspace.part.?.contains(0) and workspace.part.?.contains(1));
    try std.testing.expect(try store_found(case.temporary.dir, torrent, true));
    try std.testing.expect(!workspace.entries[0].selected and !workspace.entries[2].selected);
    try expect_read(storage, "abcde");
    try case.reselect_to(storage, 7);
    try std.testing.expect(!try store_found(case.temporary.dir, torrent, true));
    try expect_read(storage, "abcde");
}

test "reselection: an interrupted part file removal leaves data readable under either selection" {
    const io = testing_io;
    var case: StoreCase = undefined;
    try case.init();
    defer case.deinit();
    const torrent = case.fixture.torrent();
    {
        var workspace: files.Workspace = .{};
        const storage = try case.open(0, &workspace);
        defer storage.close(io);
        try storage.write(io, "abcde", 0);
        var vtable = io.vtable.*;
        vtable.dirDeleteFile = FailingStore.delete;
        const failing_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
        _ = try reselect(failing_io, storage, torrent, 7, case.buffers.buffers(), test_options());
        try std.testing.expect(workspace.part == null);
        try expect_read(storage, "abcde");
    }
    try std.testing.expect(try store_found(case.temporary.dir, torrent, true));
    {
        var workspace: files.Workspace = .{};
        const storage = try case.open(0, &workspace);
        defer storage.close(io);
        try std.testing.expect(workspace.part.?.contains(0) and workspace.part.?.contains(1));
        try expect_read(storage, "abcde");
    }
    var workspace: files.Workspace = .{};
    const storage = try case.open(7, &workspace);
    defer storage.close(io);
    try expect_read(storage, "abcde");
    try case.reselect_to(storage, 4);
    try case.reselect_to(storage, 7);
    try std.testing.expect(!try store_found(case.temporary.dir, torrent, true));
    try expect_read(storage, "abcde");
}

test "reselection: sidecar is removed once every file is selected and recreated to narrow" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = fixture.torrent();
    const buffers = try std.testing.allocator.create(TestBuffers);
    defer std.testing.allocator.destroy(buffers);
    in_place.assign_defaults(TestBuffers, buffers);
    {
        var workspace: files.Workspace = .{};
        const options: StoreOptions = .{ .selected_files = 0 };
        const storage = try open_store(temporary.dir, torrent, options, &workspace);
        defer storage.close(io);
        try storage.write(io, "abcde", 0);
        _ = try reselect(io, storage, torrent, 7, buffers.buffers(), test_options());
        try std.testing.expect(workspace.sidecar == null);
        try std.testing.expect(!try store_found(temporary.dir, torrent, false));
        try expect_read(storage, "abcde");
    }
    var workspace: files.Workspace = .{};
    const storage = try open_store(temporary.dir, torrent, .{ .selected_files = 7 }, &workspace);
    defer storage.close(io);
    try std.testing.expect(workspace.sidecar == null);
    try std.testing.expect(!try store_found(temporary.dir, torrent, false));
    _ = try reselect(io, storage, torrent, 1, buffers.buffers(), test_options());
    try std.testing.expect(workspace.sidecar != null);
    try std.testing.expect(try store_found(temporary.dir, torrent, false));
    try expect_read(storage, "abcde");
    try expect_file(temporary.dir, "output/c", "cde");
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
        try std.testing.expectEqual(
            @as(u64, files.sidecar_header_bytes),
            try workspace.sidecar.?.length(io),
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
