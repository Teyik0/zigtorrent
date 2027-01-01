const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const in_place = @import("../io/in_place.zig");
const Io = std.Io;
const files = @import("files.zig");
const storage_v2 = @import("v2.zig");
const v2_piece = @import("v2_piece.zig");
const metainfo = @import("../torrent/metainfo_v2.zig");
const legacy = @import("../torrent/metainfo.zig");
const layout = @import("../torrent/v2_layout.zig");
const resume_module = @import("resume.zig");

pub const pieces_max = metainfo.pieces_max;
pub const Buffers = struct { verified: []u8, piece: []u8 };
pub const Report = struct {
    selected_files: u64 = 0,
    created_mask: u64 = 0,
    created_count: u32 = 0,
    invalidated_pieces: u32 = 0,
    recovered_pieces: u32 = 0,
};
pub const Options = struct {
    deadline_ms: i64,
    report: ?*Report = null,
    activation_wanted: ?[]const u8 = null,
};

const Transaction = struct {
    io: Io,
    torrent: metainfo.Torrent,
    view: legacy.Torrent,
    source: *files.Workspace,
    target: files.Workspace,
    buffers: Buffers,
    options: Options,
    report: Report,
    verified: [pieces_max / 8]u8 = undefined,

    fn prepare(self: *Transaction, selected: []const u64) !void {
        for (self.target.active_entries(), 0..) |*entry, index| {
            try check(self.io, self.options.deadline_ms);
            entry.selected = has_word(selected, index);
            if (!entry.selected or entry.materialized) continue;
            var created = false;
            files.materialize_staged(
                self.io,
                self.view,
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

    fn opened(self: *Transaction, index: usize) bool {
        return self.target.active_entries()[index].materialized and
            !self.source.active_entries()[index].materialized;
    }

    fn skip_activation(self: *Transaction, index: usize) bool {
        if (self.options.activation_wanted == null) return false;
        if (!self.opened(index)) return true;
        return index < 64 and self.report.created_mask & bit(index) != 0;
    }

    fn verify(self: *Transaction) !void {
        const storage: files.Storage = .{ .multi = &self.target };
        for (self.torrent.files, 0..) |file, file_index| {
            if (!self.target.active_entries()[file_index].materialized) continue;
            if (self.skip_activation(file_index)) continue;
            for (file.piece_start..file.piece_start + file.piece_count) |index| {
                const piece_index: u32 = @intCast(index);
                if (self.options.activation_wanted) |wanted| {
                    if (!resume_module.has_piece(wanted, piece_index)) continue;
                }
                const existing = resume_module.has_piece(self.buffers.verified, piece_index);
                self.verify_piece(storage, piece_index) catch |err| {
                    if (err != error.HashMismatch and err != error.FileLengthMismatch) return err;
                    clear(&self.verified, piece_index);
                    if (existing) {
                        clear(self.buffers.verified, piece_index);
                        self.report.invalidated_pieces += 1;
                    }
                    continue;
                };
                mark(&self.verified, piece_index);
                if (!existing) self.report.recovered_pieces += 1;
            }
        }
    }

    fn verify_piece(self: *Transaction, storage: files.Storage, index: u32) !void {
        const info = try layout.info_native(self.torrent, index);
        if (self.torrent.piece_length_bytes > layout.piece_bytes_max or
            info.length_bytes > self.buffers.piece.len)
            return v2_piece.verify_storage(
                self.io,
                storage,
                self.torrent,
                index,
                self.buffers.piece,
                self.options.deadline_ms,
            );
        try check(self.io, self.options.deadline_ms);
        const bytes = self.buffers.piece[0..info.length_bytes];
        if (try storage.read(self.io, bytes, info.storage_offset_bytes) != bytes.len)
            return error.FileLengthMismatch;
        try layout.verify(self.torrent, info, bytes);
        try check(self.io, self.options.deadline_ms);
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
        .multi => |value| value,
    };
    try validate(workspace, torrent, selected, buffers);
    if (options.activation_wanted) |wanted|
        try validate_activation_wanted(workspace, torrent, selected, buffers, wanted);
    var translated: [files.files_inline_max]legacy.File = undefined;
    const view = try storage_v2.file_view_scaled(
        torrent,
        if (workspace.large) workspace.translated_memory else &translated,
        &.{},
    );
    var transaction: Transaction = .{
        .io = io,
        .torrent = torrent,
        .view = view,
        .source = workspace,
        .target = undefined,
        .buffers = buffers,
        .options = options,
        .report = .{ .selected_files = legacy_mask(workspace.active_entries()) },
    };
    defer if (options.report) |report| {
        report.* = transaction.report;
    };
    try files.begin_transaction(io, workspace, &transaction.target);
    errdefer files.abort_transaction(io, workspace, &transaction.target);
    const length = (torrent.piece_count + 7) / 8;
    @memcpy(transaction.verified[0..length], buffers.verified[0..length]);
    try transaction.prepare(selected);
    try transaction.verify();
    try check(io, options.deadline_ms);
    try (files.Storage{ .multi = &transaction.target }).sync(io);
    try check(io, options.deadline_ms);
    files.commit_transaction(io, workspace, &transaction.target);
    @memcpy(buffers.verified[0..length], transaction.verified[0..length]);
    transaction.report.selected_files = legacy_mask(workspace.active_entries());
    return transaction.report;
}

fn legacy_mask(entries: []const files.Entry) u64 {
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
    if (!workspace.dynamic_selection or workspace.sidecar != null or workspace.root == null)
        return error.DynamicSelectionUnsupported;
    if (workspace.pooled() and !workspace.large) return error.InvalidStorage;
    try storage_v2.validate_native(torrent);
    if (workspace.count != torrent.files.len or workspace.count > files.files_capacity_max or
        workspace.total_bytes != torrent.length_bytes) return error.InvalidStorage;
    if (workspace.large and workspace.translated_memory.len < workspace.count)
        return error.BufferTooSmall;
    try validate_words(workspace.count, selected);
    const byte_count = (torrent.piece_count + 7) / 8;
    if (buffers.verified.len < byte_count or buffers.piece.len < v2_piece.block_bytes_max)
        return error.BufferTooSmall;
    if (torrent.piece_count % 8 != 0 and buffers.verified[byte_count - 1] &
        ((@as(u8, 1) << @as(u3, @intCast(8 - torrent.piece_count % 8))) - 1) != 0)
        return error.InvalidBitfield;
    const metadata = [_][]const u8{
        torrent.source,                                std.mem.sliceAsBytes(torrent.files),
        std.mem.sliceAsBytes(torrent.path_components), std.mem.asBytes(workspace),
    };
    for (metadata) |bytes| {
        if (overlaps(buffers.verified, bytes) or overlaps(buffers.piece, bytes))
            return error.OverlappingBuffers;
    }
    if (overlaps(buffers.verified, buffers.piece)) return error.OverlappingBuffers;
    var offset_bytes: u64 = 0;
    for (workspace.active_entries(), torrent.files) |entry, file| {
        if (entry.offset_bytes != offset_bytes or entry.length_bytes != file.length_bytes or
            (entry.selected and !entry.materialized)) return error.InvalidStorage;
        if (!entry.materialized) {
            for (file.piece_start..file.piece_start + file.piece_count) |index| {
                if (resume_module.has_piece(buffers.verified, @intCast(index)))
                    return error.InvalidBitfield;
            }
        }
        offset_bytes += file.length_bytes;
    }
}

fn validate_activation_wanted(
    workspace: *files.Workspace,
    torrent: metainfo.Torrent,
    selected: []const u64,
    buffers: Buffers,
    wanted: []const u8,
) !void {
    const byte_count = (torrent.piece_count + 7) / 8;
    if (wanted.len < byte_count) return error.BufferTooSmall;
    if (wanted.len > pieces_max / 8) return error.InvalidBitfield;
    if (overlaps(wanted, buffers.verified) or overlaps(wanted, buffers.piece))
        return error.OverlappingBuffers;
    const metadata = [_][]const u8{
        torrent.source,                                std.mem.sliceAsBytes(torrent.files),
        std.mem.sliceAsBytes(torrent.path_components), std.mem.asBytes(workspace),
    };
    for (metadata) |bytes| {
        if (overlaps(wanted, bytes)) return error.OverlappingBuffers;
    }
    if (!std.mem.allEqual(u8, wanted[byte_count..], 0)) return error.InvalidBitfield;
    if (torrent.piece_count % 8 != 0 and wanted[byte_count - 1] &
        ((@as(u8, 1) << @as(u3, @intCast(8 - torrent.piece_count % 8))) - 1) != 0)
        return error.InvalidBitfield;
    for (torrent.files, workspace.active_entries(), 0..) |file, entry, index| {
        if (entry.materialized or has_word(selected, index)) continue;
        for (file.piece_start..file.piece_start + file.piece_count) |piece_index| {
            if (resume_module.has_piece(wanted, @intCast(piece_index)))
                return error.InvalidBitfield;
        }
    }
}

fn check(io: Io, deadline_ms: i64) !void {
    try io.checkCancel();
    if (Io.Clock.awake.now(io).toMilliseconds() >= deadline_ms) return error.Timeout;
}

fn bit(index: usize) u64 {
    return @as(u64, 1) << @as(u6, @intCast(index));
}

fn clear(bits: []u8, index: u32) void {
    bits[index / 8] &= ~(@as(u8, 0x80) >> @as(u3, @intCast(index % 8)));
}

fn mark(bits: []u8, index: u32) void {
    bits[index / 8] |= @as(u8, 0x80) >> @as(u3, @intCast(index % 8));
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const first = @intFromPtr(left.ptr);
    const second = @intFromPtr(right.ptr);
    return if (first <= second) second - first < left.len else first - second < right.len;
}

const TestFixture = struct {
    source: [111]u8 = undefined,
    entries: [3]metainfo.File = .{
        .{
            .length_bytes = 3,
            .piece_start = 0,
            .piece_count = 1,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
        },
        .{
            .length_bytes = 0,
            .piece_start = 1,
            .piece_count = 0,
            .path_components_start = 1,
            .path_components_count = 1,
            .pieces_root = null,
        },
        .{
            .length_bytes = 2,
            .piece_start = 1,
            .piece_count = 1,
            .path_components_start = 2,
            .path_components_count = 1,
            .pieces_root = .{ .start = 32, .end = 64 },
        },
    },
    paths: [3]@import("../bencode.zig").Span = .{
        .{ .start = 104, .end = 105 }, .{ .start = 105, .end = 110 },
        .{ .start = 110, .end = 111 },
    },

    fn torrent(self: *TestFixture, hybrid: bool) !metainfo.Torrent {
        const merkle = @import("../torrent/merkle.zig");
        self.source[0..32].* = try merkle.root("abc");
        self.source[32..64].* = try merkle.root("de");
        var sha1 = std.crypto.hash.Sha1.init(.{});
        sha1.update("abc");
        const zeros: [16381]u8 = @splat(0);
        sha1.update(&zeros);
        sha1.final(self.source[64..84]);
        std.crypto.hash.Sha1.hash("de", self.source[84..104], .{});
        @memcpy(self.source[104..], "aemptyc");
        return .{
            .source = &self.source,
            .files = &self.entries,
            .path_components = &self.paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .length_bytes = 5,
            .aligned_length_bytes = 32768,
            .piece_length_bytes = 16384,
            .piece_count = 2,
            .info_hash = @splat(7),
            .private_torrent = false,
            .hybrid = if (hybrid) .{
                .info_hash = @splat(8),
                .pieces = .{ .start = 64, .end = 104 },
                .length_bytes = 16386,
                .files_count = 4,
            } else null,
        };
    }
};

const TestBuffers = struct {
    piece: [65536]u8 = undefined,
    verified: [1]u8 = .{0},

    fn buffers(self: *TestBuffers) Buffers {
        return .{ .piece = &self.piece, .verified = &self.verified };
    }
};

fn test_path(dir: Io.Dir, buffer: []u8) ![]const u8 {
    const io = testing_io;
    var parent: [files.path_bytes_max]u8 = undefined;
    const length = try dir.realPath(io, &parent);
    return std.fmt.bufPrint(buffer, "{s}/output", .{parent[0..length]});
}

fn test_options() Options {
    return .{ .deadline_ms = Io.Clock.awake.now(testing_io).toMilliseconds() + 60000 };
}

fn expect_bytes(storage: files.Storage, expected: []const u8) !void {
    var bytes: [8]u8 = undefined;
    const received = try storage.read(testing_io, bytes[0..expected.len], 0);
    try std.testing.expectEqualStrings(expected, bytes[0..received]);
}

fn test_retained_files(hybrid: bool) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(hybrid);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    const original = workspace.files.entries[0].file.handle;
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    buffers.verified[0] = 0x80;
    const activated = try reselect(io, storage, torrent, 4, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u64, 4), activated.created_mask);
    try std.testing.expectEqual(original, workspace.files.entries[0].file.handle);
    try std.testing.expect(workspace.files.entries[0].materialized);
    try std.testing.expect(!workspace.files.entries[0].selected);
    try expect_bytes(storage, "abc");
    try storage.write(io, "de", 3);
    const omitted = try reselect(io, storage, torrent, 0, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u32, 1), omitted.recovered_pieces);
    try std.testing.expectEqual(@as(u8, 0xc0), buffers.verified[0]);
    try expect_bytes(storage, "abcde");
    const empty = try reselect(io, storage, torrent, 2, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u64, 2), empty.created_mask);
    try std.testing.expectEqual(@as(u8, 0xc0), buffers.verified[0]);
    try std.testing.expect(workspace.files.sidecar == null);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(
        io,
        "output/.zigtorrent.parts",
        .{},
    ));
    const file = try temporary.dir.openFile(io, "output/empty", .{});
    defer file.close(io);
    try std.testing.expectEqual(@as(u64, 0), (try file.stat(io)).size);
}

test "v2 reselection: pure and hybrid retain deselected descriptors and verified data" {
    try test_retained_files(false);
    try test_retained_files(true);
}

fn test_reselect_writes_nothing(hybrid: bool) !void {
    const WriteSpy = @import("reselect_write_test.zig").WriteSpy;
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(hybrid);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    const old: Io.Timestamp = .{
        .nanoseconds = @as(i96, 1_700_000_000) * std.time.ns_per_s,
    };
    try workspace.files.entries[0].file.setTimestamps(io, .{
        .modify_timestamp = .{ .new = old },
    });
    const before = (try temporary.dir.statFile(io, "output/a", .{})).mtime.nanoseconds;
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    buffers.verified[0] = 0x80;
    _ = try reselect(io, storage, torrent, 4, buffers.buffers(), test_options());
    try std.testing.expectEqual(
        before,
        (try temporary.dir.statFile(io, "output/a", .{})).mtime.nanoseconds,
    );
    const observed = WriteSpy.observe(io);
    _ = try reselect(observed, storage, torrent, 1, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u64, 0), WriteSpy.file_bytes);
    try std.testing.expectEqual(@as(u64, 0), WriteSpy.store_bytes);
    try std.testing.expectEqual(
        before,
        (try temporary.dir.statFile(io, "output/a", .{})).mtime.nanoseconds,
    );
    try std.testing.expect(workspace.files.entries[0].selected);
    try expect_bytes(storage, "abc");
}

test "v2 reselection: pure and hybrid write nothing when a complete file is selected again" {
    try test_reselect_writes_nothing(false);
    try test_reselect_writes_nothing(true);
}

test "v2 reselection: resume reopens retained omitted paths without creating missing paths" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(false);
    var path: [4096]u8 = undefined;
    const output = try test_path(temporary.dir, &path);
    var workspace: storage_v2.Workspace = .{};
    var storage = try storage_v2.open_native(io, torrent, .{
        .path = output,
        .dynamic_selection = true,
        .selected_files = 5,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    _ = try reselect(io, storage, torrent, 0, buffers.buffers(), test_options());
    storage.close(io);
    storage = try storage_v2.open_native(io, torrent, .{
        .path = output,
        .dynamic_selection = true,
        .resume_existing = true,
        .selected_files = 0,
    }, &workspace);
    try expect_bytes(storage, "abcde");
    try std.testing.expect(!workspace.files.entries[1].materialized);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(
        io,
        "output/empty",
        .{},
    ));
    buffers.verified[0] = 0;
    const recovered = try reselect(io, storage, torrent, 0, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u32, 2), recovered.recovered_pieces);
    try std.testing.expectEqual(@as(u8, 0xc0), buffers.verified[0]);
    for (workspace.files.entries[0..workspace.files.count]) |entry|
        try std.testing.expect(!entry.selected);
}

const FailedSync = struct {
    var failure: Io.File.SyncError = error.NoSpaceLeft;

    fn sync(_: ?*anyopaque, _: Io.File) Io.File.SyncError!void {
        return failure;
    }
};

fn test_sync_failure(failure: Io.File.SyncError) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(true);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "bad", 0);
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    buffers.verified[0] = 0x80;
    var vtable = io.vtable.*;
    vtable.fileSync = FailedSync.sync;
    FailedSync.failure = failure;
    const failing_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    var report: Report = .{};
    var options = test_options();
    options.report = &report;
    try std.testing.expectError(
        failure,
        reselect(failing_io, storage, torrent, 4, buffers.buffers(), options),
    );
    try std.testing.expectEqual(@as(u64, 1), report.selected_files);
    try std.testing.expectEqual(@as(u64, 4), report.created_mask);
    try std.testing.expectEqual(@as(u32, 1), report.invalidated_pieces);
    try std.testing.expectEqual(@as(u8, 0), buffers.verified[0]);
    try std.testing.expect(workspace.files.entries[0].selected);
    try std.testing.expect(!workspace.files.entries[2].materialized);
    const file = try temporary.dir.openFile(io, "output/c", .{ .mode = .read_write });
    defer file.close(io);
    try file.writePositionalAll(io, "de", 0);
    const retried = try reselect(io, storage, torrent, 4, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u64, 0), retried.created_mask);
    try std.testing.expectEqual(@as(u32, 1), retried.recovered_pieces);
    try std.testing.expectEqual(@as(u8, 0x40), buffers.verified[0]);
}

test "v2 reselection: failed sync and cancellation retain routing and invalidation reports" {
    try test_sync_failure(error.NoSpaceLeft);
    try test_sync_failure(error.Canceled);
}

test "v2 reselection: hostile activation preserves created paths and cannot follow a symlink" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(false);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    const outside = try temporary.dir.createFile(io, "outside", .{ .read = true });
    defer outside.close(io);
    try outside.writePositionalAll(io, "KEEP", 0);
    try temporary.dir.symLink(io, "../outside", "output/c", .{});
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    buffers.verified[0] = 0x80;
    var report: Report = .{};
    var options = test_options();
    options.report = &report;
    try std.testing.expectError(
        error.InvalidFileKind,
        reselect(io, storage, torrent, 7, buffers.buffers(), options),
    );
    try std.testing.expectEqual(@as(u64, 2), report.created_mask);
    try std.testing.expectEqual(@as(u64, 1), report.selected_files);
    try std.testing.expect(!workspace.files.entries[1].materialized);
    try expect_bytes(storage, "abc");
    const empty = try temporary.dir.openFile(io, "output/empty", .{});
    defer empty.close(io);
    var bytes: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), try outside.readPositionalAll(io, &bytes, 0));
    try std.testing.expectEqualStrings("KEEP", &bytes);
}

fn prepare_large(fixture: *TestFixture, piece_bytes: u64) !metainfo.Torrent {
    const merkle = @import("../torrent/merkle.zig");
    var torrent = try fixture.torrent(true);
    const length_bytes = piece_bytes - 3;
    var builder = try merkle.Builder.init(length_bytes);
    var sha1 = std.crypto.hash.Sha1.init(.{});
    const block: [16384]u8 = @splat(0x5a);
    var position: u64 = 0;
    while (position < length_bytes) {
        const count: usize = @intCast(@min(block.len, length_bytes - position));
        try builder.update(block[0..count]);
        sha1.update(block[0..count]);
        position += count;
    }
    fixture.source[0..32].* = try builder.finish();
    sha1.update(&.{ 0, 0, 0 });
    sha1.final(fixture.source[64..84]);
    fixture.entries[0].length_bytes = length_bytes;
    torrent.length_bytes = length_bytes + 2;
    torrent.piece_length_bytes = piece_bytes;
    torrent.aligned_length_bytes = piece_bytes * 2;
    torrent.hybrid.?.length_bytes = piece_bytes + 2;
    return torrent;
}

fn write_pattern(file: Io.File, length_bytes: u64) !void {
    const block: [16384]u8 = @splat(0x5a);
    var offset_bytes: u64 = 0;
    while (offset_bytes < length_bytes) {
        const count: usize = @intCast(@min(block.len, length_bytes - offset_bytes));
        try file.writePositionalAll(testing_io, block[0..count], offset_bytes);
        offset_bytes += count;
    }
}

fn test_large(piece_bytes: u64) !void {
    const builtin = @import("builtin");
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try prepare_large(&fixture, piece_bytes);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 0,
    }, &workspace);
    defer storage.close(io);
    const file = try temporary.dir.createFile(io, "output/a", .{ .read = true });
    write_pattern(file, torrent.files[0].length_bytes) catch |err| {
        file.close(io);
        return err;
    };
    file.close(io);
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    const activated = try reselect(io, storage, torrent, 1, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u32, 1), activated.recovered_pieces);
    try std.testing.expectEqual(@as(u8, 0x80), buffers.verified[0]);
    _ = try reselect(io, storage, torrent, 0, buffers.buffers(), test_options());
    try expect_bytes(storage, "ZZZ");
    fixture.source[64] ^= 1;
    const corrupted = try reselect(io, storage, torrent, 1, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u32, 1), corrupted.invalidated_pieces);
    try std.testing.expectEqual(@as(u8, 0), buffers.verified[0]);
    try std.testing.expect(workspace.files.sidecar == null);
}

test "v2 reselection: 4 and 64 MiB pieces stream verification with hybrid padding authentication" {
    try test_large(4 * 1024 * 1024);
    try test_large(64 * 1024 * 1024);
}

test "v2 reselection: bitmap geometry masks overlaps and deadline fail before materialization" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(false);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    const options = test_options();
    try std.testing.expectError(error.InvalidFileIndex, reselect(
        io,
        storage,
        torrent,
        8,
        buffers.buffers(),
        options,
    ));
    buffers.verified[0] = 0x40;
    try std.testing.expectError(error.InvalidBitfield, reselect(
        io,
        storage,
        torrent,
        4,
        buffers.buffers(),
        options,
    ));
    buffers.verified[0] = 1;
    try std.testing.expectError(error.InvalidBitfield, reselect(
        io,
        storage,
        torrent,
        4,
        buffers.buffers(),
        options,
    ));
    buffers.verified[0] = 0;
    buffers.piece[0] = 0;
    try std.testing.expectError(error.OverlappingBuffers, reselect(io, storage, torrent, 4, .{
        .verified = buffers.piece[0..1],
        .piece = &buffers.piece,
    }, options));
    try std.testing.expectError(error.Timeout, reselect(
        io,
        storage,
        torrent,
        4,
        buffers.buffers(),
        .{ .deadline_ms = 0 },
    ));
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(io, "output/c", .{}));
    try std.testing.expect(!workspace.files.entries[2].materialized);
}

const SyncClock = struct {
    var base_io: Io = undefined;
    var milliseconds: i64 = 0;

    fn now(_: ?*anyopaque, _: Io.Clock) Io.Timestamp {
        return .fromNanoseconds(@as(i96, milliseconds) * std.time.ns_per_ms);
    }

    fn sync(_: ?*anyopaque, file: Io.File) Io.File.SyncError!void {
        try file.sync(base_io);
        milliseconds = 100;
    }
};

test "v2 reselection: sync crossing its deadline cannot publish the new file route" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(false);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    buffers.verified[0] = 0x80;
    SyncClock.base_io = io;
    SyncClock.milliseconds = 0;
    var vtable = io.vtable.*;
    vtable.now = SyncClock.now;
    vtable.fileSync = SyncClock.sync;
    const timed_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    var report: Report = .{};
    try std.testing.expectError(error.Timeout, reselect(
        timed_io,
        storage,
        torrent,
        4,
        buffers.buffers(),
        .{ .deadline_ms = 100, .report = &report },
    ));
    try std.testing.expectEqual(@as(u64, 4), report.created_mask);
    try std.testing.expectEqual(@as(u64, 1), report.selected_files);
    try std.testing.expect(workspace.files.entries[0].selected);
    try std.testing.expect(!workspace.files.entries[2].materialized);
    try std.testing.expectEqual(@as(u8, 0x80), buffers.verified[0]);
}

test "v2 reselection: all mask transitions preserve descriptors and verified real-file pieces" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(true);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 7,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    const first = workspace.files.entries[0].file.handle;
    const last = workspace.files.entries[2].file.handle;
    for (0..8) |before| {
        _ = try reselect(io, storage, torrent, before, buffers.buffers(), test_options());
        for (0..8) |after| {
            const report = try reselect(
                io,
                storage,
                torrent,
                after,
                buffers.buffers(),
                test_options(),
            );
            try std.testing.expectEqual(@as(u64, after), report.selected_files);
            try std.testing.expectEqual(@as(u64, 0), report.created_mask);
            try std.testing.expectEqual(@as(u8, 0xc0), buffers.verified[0]);
            try std.testing.expectEqual(first, workspace.files.entries[0].file.handle);
            try std.testing.expectEqual(last, workspace.files.entries[2].file.handle);
            for (workspace.files.entries[0..3], 0..) |entry, index|
                try std.testing.expectEqual(after & bit(index) != 0, entry.selected);
        }
    }
}

test "v2 reselection: all sixty four materialized files fit the fixed descriptor pool" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var source: [128]u8 = undefined;
    var entries: [64]metainfo.File = undefined;
    var paths: [64]@import("../bencode.zig").Span = undefined;
    const digits = "0123456789abcdef";
    for (&entries, &paths, 0..) |*entry, *path, index| {
        source[index * 2] = digits[index / 16];
        source[index * 2 + 1] = digits[index % 16];
        path.* = .{ .start = @intCast(index * 2), .end = @intCast(index * 2 + 2) };
        entry.* = .{
            .length_bytes = 0,
            .piece_start = 0,
            .piece_count = 0,
            .path_components_start = @intCast(index),
            .path_components_count = 1,
            .pieces_root = null,
        };
    }
    const torrent: metainfo.Torrent = .{
        .source = &source,
        .files = &entries,
        .path_components = &paths,
        .announce = .{},
        .info = .{},
        .name = .{},
        .length_bytes = 0,
        .aligned_length_bytes = 0,
        .piece_length_bytes = 16384,
        .piece_count = 0,
        .info_hash = @splat(0),
        .private_torrent = false,
    };
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 0,
    }, &workspace);
    defer storage.close(io);
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    const report = try reselect(
        io,
        storage,
        torrent,
        std.math.maxInt(u64),
        buffers.buffers(),
        test_options(),
    );
    try std.testing.expectEqual(std.math.maxInt(u64), report.created_mask);
    try std.testing.expectEqual(@as(usize, 64), workspace.files.count);
    for (workspace.files.entries) |entry| try std.testing.expect(entry.materialized);
    const retained = try reselect(io, storage, torrent, 0, buffers.buffers(), test_options());
    try std.testing.expectEqual(@as(u64, 0), retained.created_mask);
    for (workspace.files.entries) |entry|
        try std.testing.expect(entry.materialized and !entry.selected);
}

test "v2 reselection: hostile paths at resume stop only the selection that needs them" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(false);
    var path: [4096]u8 = undefined;
    const output = try test_path(temporary.dir, &path);
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = output,
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    try storage.write(io, "abc", 0);
    storage.close(io);
    const outside = try temporary.dir.createFile(io, "outside", .{ .read = true });
    defer outside.close(io);
    try outside.writePositionalAll(io, "KEEP", 0);
    try temporary.dir.symLink(io, "../outside", "output/c", .{});
    try std.testing.expectError(error.InvalidFileKind, storage_v2.open_native(io, torrent, .{
        .path = output,
        .dynamic_selection = true,
        .resume_existing = true,
        .selected_files = 5,
    }, &workspace));
    try std.testing.expectEqual(@as(usize, 0), workspace.files.count);
    try std.testing.expect(workspace.files.root == null);
    const omitted = try storage_v2.open_native(io, torrent, .{
        .path = output,
        .dynamic_selection = true,
        .resume_existing = true,
        .selected_files = 1,
    }, &workspace);
    try std.testing.expect(workspace.files.entries[0].materialized);
    try std.testing.expect(!workspace.files.entries[2].materialized);
    try expect_bytes(omitted, "abc");
    try omitted.sync(io);
    omitted.close(io);
    const legacy_storage = try storage_v2.open_native(io, torrent, .{
        .path = output,
        .resume_existing = true,
        .selected_files = 1,
    }, &workspace);
    defer legacy_storage.close(io);
    try expect_bytes(legacy_storage, "abc");
    var bytes: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), try outside.readPositionalAll(io, &bytes, 0));
    try std.testing.expectEqualStrings("KEEP", &bytes);
}

const ActivationFixture = struct {
    const retained_pieces = 256;
    const new_pieces = 3;
    const block_bytes = 16384;
    const retained_layer_end = 64 + retained_pieces * 32;
    const metadata_bytes = retained_layer_end + new_pieces * 32 + 2;
    const bitmap_bytes = (retained_pieces + new_pieces + 7) / 8;

    source: [metadata_bytes]u8 = undefined,
    entries: [2]metainfo.File = .{
        .{
            .length_bytes = retained_pieces * block_bytes,
            .piece_start = 0,
            .piece_count = retained_pieces,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
            .piece_layer = .{ .start = 64, .end = retained_layer_end },
        },
        .{
            .length_bytes = 2 * block_bytes + 3,
            .piece_start = retained_pieces,
            .piece_count = new_pieces,
            .path_components_start = 1,
            .path_components_count = 1,
            .pieces_root = .{ .start = 32, .end = 64 },
            .piece_layer = .{ .start = retained_layer_end, .end = metadata_bytes - 2 },
        },
    },
    paths: [2]@import("../bencode.zig").Span = .{
        .{ .start = metadata_bytes - 2, .end = metadata_bytes - 1 },
        .{ .start = metadata_bytes - 1, .end = metadata_bytes },
    },
    verified: [bitmap_bytes]u8 = @splat(0),
    wanted: [bitmap_bytes]u8 = @splat(0),
    scratch: [65536]u8 = undefined,

    fn catalogue(self: *ActivationFixture) !metainfo.Torrent {
        const merkle = @import("../torrent/merkle.zig");
        const retained_block: [block_bytes]u8 = @splat(0x5a);
        var retained = try merkle.Builder.init(retained_pieces * block_bytes);
        var leaf: merkle.Hash = undefined;
        std.crypto.hash.sha2.Sha256.hash(&retained_block, &leaf, .{});
        for (0..retained_pieces) |index| {
            try retained.update(&retained_block);
            self.source[64 + index * 32 ..][0..32].* = leaf;
        }
        self.source[0..32].* = try retained.finish();
        var added = try merkle.Builder.init(2 * block_bytes + 3);
        const first: [block_bytes]u8 = @splat(0x31);
        const second: [block_bytes]u8 = @splat(0x32);
        try added.update(&first);
        try added.update(&second);
        try added.update("end");
        self.source[32..64].* = try added.finish();
        std.crypto.hash.sha2.Sha256.hash(&first, self.source[retained_layer_end..][0..32], .{});
        std.crypto.hash.sha2.Sha256.hash(
            &second,
            self.source[retained_layer_end + 32 ..][0..32],
            .{},
        );
        std.crypto.hash.sha2.Sha256.hash(
            "end",
            self.source[retained_layer_end + 64 ..][0..32],
            .{},
        );
        @memcpy(self.source[metadata_bytes - 2 ..], "ab");
        return .{
            .source = &self.source,
            .files = &self.entries,
            .path_components = &self.paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .length_bytes = retained_pieces * block_bytes + 2 * block_bytes + 3,
            .aligned_length_bytes = (retained_pieces + new_pieces) * block_bytes,
            .piece_length_bytes = block_bytes,
            .piece_count = retained_pieces + new_pieces,
            .info_hash = @splat(1),
            .private_torrent = false,
        };
    }

    fn buffers(self: *ActivationFixture) Buffers {
        return .{ .verified = &self.verified, .piece = &self.scratch };
    }

    fn write_existing(dir: Io.Dir) !void {
        const io = testing_io;
        const file = try dir.createFile(io, "output/b", .{ .read = true });
        defer file.close(io);
        const first: [block_bytes]u8 = @splat(0x31);
        const second: [block_bytes]u8 = @splat(0x32);
        try file.writePositionalAll(io, &first, 0);
        try file.writePositionalAll(io, &second, block_bytes);
        try file.writePositionalAll(io, "end", block_bytes * 2);
    }
};

const ActivationReadSpy = struct {
    var base_io: Io = undefined;
    var retained_file: Io.File = undefined;
    var retained_reads: u32 = 0;
    var added_reads: u32 = 0;
    var read_bytes: u64 = 0;
    var begin_bytes: u64 = 0;
    var end_bytes: u64 = 0;
    var unexpected_read: bool = false;

    fn reset(file: Io.File, range_begin_bytes: u64, range_end_bytes: u64) void {
        base_io = testing_io;
        retained_file = file;
        retained_reads = 0;
        added_reads = 0;
        read_bytes = 0;
        begin_bytes = range_begin_bytes;
        end_bytes = range_end_bytes;
        unexpected_read = false;
    }

    fn read(
        _: ?*anyopaque,
        file: Io.File,
        data: []const []u8,
        offset_bytes: u64,
    ) Io.File.ReadPositionalError!usize {
        const count = try file.readPositional(base_io, data, offset_bytes);
        read_bytes += count;
        if (file.handle == retained_file.handle) {
            retained_reads += 1;
        } else {
            added_reads += 1;
            if (offset_bytes < begin_bytes or offset_bytes > end_bytes or
                count > end_bytes - offset_bytes) unexpected_read = true;
        }
        return count;
    }
};

test "v2 activation: retained FD is unread and only the wanted preexisting piece is authenticated" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: ActivationFixture = undefined;
    in_place.assign_defaults(ActivationFixture, &fixture);
    const torrent = try fixture.catalogue();
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    const retained = workspace.files.entries[0].file;
    try write_pattern(retained, torrent.files[0].length_bytes);
    @memset(fixture.verified[0..32], 0xff);
    mark(&fixture.wanted, 257);
    try ActivationFixture.write_existing(temporary.dir);
    ActivationReadSpy.reset(retained, 16384, 32768);
    var vtable = io.vtable.*;
    vtable.fileReadPositional = ActivationReadSpy.read;
    const observed_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    const report = try reselect(observed_io, storage, torrent, 3, fixture.buffers(), .{
        .deadline_ms = test_options().deadline_ms,
        .activation_wanted = &fixture.wanted,
    });
    try std.testing.expectEqual(@as(u32, 0), ActivationReadSpy.retained_reads);
    try std.testing.expectEqual(@as(u32, 1), ActivationReadSpy.added_reads);
    try std.testing.expectEqual(@as(u64, 16384), ActivationReadSpy.read_bytes);
    try std.testing.expect(!ActivationReadSpy.unexpected_read);
    try std.testing.expectEqual(@as(u32, 1), report.recovered_pieces);
    try std.testing.expectEqual(@as(u64, 0), report.created_mask);
    try std.testing.expectEqual(@as(u8, 0x40), fixture.verified[32]);
    for (fixture.verified[0..32]) |value| try std.testing.expectEqual(@as(u8, 0xff), value);
    @memset(&fixture.wanted, 0);
    mark(&fixture.wanted, 258);
    ActivationReadSpy.reset(retained, 32768, 32771);
    _ = try reselect(observed_io, storage, torrent, 3, fixture.buffers(), .{
        .deadline_ms = test_options().deadline_ms,
        .activation_wanted = &fixture.wanted,
    });
    try std.testing.expectEqual(@as(u32, 0), ActivationReadSpy.retained_reads);
    try std.testing.expectEqual(@as(u32, 0), ActivationReadSpy.added_reads);
    try std.testing.expectEqual(@as(u8, 0x40), fixture.verified[32]);
}

test "v2 activation: newly created files retain zero proofs without any data read" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(false);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    buffers.verified[0] = 0x80;
    const wanted = [_]u8{ 0x40, 0 };
    ActivationReadSpy.reset(workspace.files.entries[0].file, 0, 2);
    var vtable = io.vtable.*;
    vtable.fileReadPositional = ActivationReadSpy.read;
    const observed_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    const report = try reselect(observed_io, storage, torrent, 4, buffers.buffers(), .{
        .deadline_ms = test_options().deadline_ms,
        .activation_wanted = &wanted,
    });
    try std.testing.expectEqual(@as(u32, 0), ActivationReadSpy.retained_reads);
    try std.testing.expectEqual(@as(u32, 0), ActivationReadSpy.added_reads);
    try std.testing.expectEqual(@as(u64, 0), ActivationReadSpy.read_bytes);
    try std.testing.expectEqual(@as(u64, 4), report.created_mask);
    try std.testing.expectEqual(@as(u32, 0), report.recovered_pieces);
    try std.testing.expectEqual(@as(u8, 0x80), buffers.verified[0]);
    try std.testing.expect(workspace.files.entries[2].materialized);
}

fn test_activation_sync_failure(failure: Io.File.SyncError) !void {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(false);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "BAD", 0);
    {
        const file = try temporary.dir.createFile(io, "output/c", .{ .read = true });
        defer file.close(io);
        try file.writePositionalAll(io, "de", 0);
    }
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    const wanted = [_]u8{0x40};
    var vtable = io.vtable.*;
    vtable.fileSync = FailedSync.sync;
    FailedSync.failure = failure;
    const failing_io: Io = .{ .userdata = io.userdata, .vtable = &vtable };
    var report: Report = .{};
    const options: Options = .{
        .deadline_ms = test_options().deadline_ms,
        .report = &report,
        .activation_wanted = &wanted,
    };
    try std.testing.expectError(
        failure,
        reselect(failing_io, storage, torrent, 4, buffers.buffers(), options),
    );
    try std.testing.expectEqual(@as(u32, 1), report.recovered_pieces);
    try std.testing.expectEqual(@as(u32, 0), report.invalidated_pieces);
    try std.testing.expectEqual(@as(u64, 1), report.selected_files);
    try std.testing.expectEqual(@as(u8, 0), buffers.verified[0]);
    try std.testing.expect(workspace.files.entries[0].selected);
    try std.testing.expect(!workspace.files.entries[2].materialized);
    const retried = try reselect(io, storage, torrent, 4, buffers.buffers(), .{
        .deadline_ms = test_options().deadline_ms,
        .activation_wanted = &wanted,
    });
    try std.testing.expectEqual(@as(u32, 1), retried.recovered_pieces);
    try std.testing.expectEqual(@as(u8, 0x40), buffers.verified[0]);
}

test "v2 activation: sync failure keeps staged recovery private and earlier invalidations intact" {
    try test_activation_sync_failure(error.NoSpaceLeft);
    try test_activation_sync_failure(error.Canceled);
}

const RejectedActivation = struct {
    failure: anyerror,
    wanted: []const u8,
    selected: u64 = 4,
};

fn expect_activation_rejected(
    storage: files.Storage,
    torrent: metainfo.Torrent,
    buffers: Buffers,
    rejected: RejectedActivation,
) !void {
    const sentinel: Report = .{ .selected_files = 19, .created_mask = 12, .recovered_pieces = 7 };
    var report = sentinel;
    const result = reselect(testing_io, storage, torrent, rejected.selected, buffers, .{
        .deadline_ms = test_options().deadline_ms,
        .report = &report,
        .activation_wanted = rejected.wanted,
    });
    try std.testing.expectError(rejected.failure, result);
    try std.testing.expectEqualDeep(sentinel, report);
}

test "v2 activation: malformed wanted geometry namespaces and aliases fail before mutation" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestFixture = .{};
    const torrent = try fixture.torrent(false);
    var path: [4096]u8 = undefined;
    var workspace: storage_v2.Workspace = .{};
    const storage = try storage_v2.open_native(io, torrent, .{
        .path = try test_path(temporary.dir, &path),
        .dynamic_selection = true,
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    var buffers: TestBuffers = undefined;
    in_place.assign_defaults(TestBuffers, &buffers);
    buffers.verified[0] = 0x80;
    const valid = [_]u8{0x40};
    const overflow: [pieces_max / 8 + 1]u8 = @splat(0);
    const cases = [_]RejectedActivation{
        .{ .failure = error.BufferTooSmall, .wanted = &.{} },
        .{ .failure = error.InvalidBitfield, .wanted = &overflow },
        .{ .failure = error.InvalidBitfield, .wanted = &.{0x01} },
        .{ .failure = error.InvalidBitfield, .wanted = &.{ 0x40, 1 } },
        .{ .failure = error.InvalidBitfield, .wanted = &valid, .selected = 1 },
        .{ .failure = error.OverlappingBuffers, .wanted = &buffers.verified },
        .{ .failure = error.OverlappingBuffers, .wanted = buffers.piece[0..1] },
        .{
            .failure = error.OverlappingBuffers,
            .wanted = std.mem.asBytes(&workspace.files)[0..1],
        },
        .{ .failure = error.OverlappingBuffers, .wanted = torrent.source[0..1] },
        .{
            .failure = error.OverlappingBuffers,
            .wanted = std.mem.sliceAsBytes(torrent.files)[0..1],
        },
        .{
            .failure = error.OverlappingBuffers,
            .wanted = std.mem.sliceAsBytes(torrent.path_components)[0..1],
        },
    };
    for (cases) |rejected|
        try expect_activation_rejected(storage, torrent, buffers.buffers(), rejected);
    var invalid = torrent;
    invalid.piece_count += 1;
    try expect_activation_rejected(storage, invalid, buffers.buffers(), .{
        .failure = error.InvalidMetadata,
        .wanted = &valid,
    });
    buffers.verified[0] = 0x40;
    try expect_activation_rejected(storage, torrent, buffers.buffers(), .{
        .failure = error.InvalidBitfield,
        .wanted = &valid,
    });
    try std.testing.expectError(error.FileNotFound, temporary.dir.openFile(io, "output/c", .{}));
    try std.testing.expect(!workspace.files.entries[2].materialized);
}
