const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const Sha1 = @import("../crypto/sha1.zig").Sha1;
const Sha256 = std.crypto.hash.sha2.Sha256;
const torrent_module = @import("../torrent/metainfo.zig");
const piece_module = @import("../torrent/piece.zig");
const file_paths = @import("file_paths.zig");
const files_module = @import("files.zig");
const torrent_v2 = @import("../torrent/metainfo_v2.zig");
const merkle = @import("../torrent/merkle.zig");
const bencode = @import("../bencode.zig");
const selection = @import("../torrent/selection.zig");
const v2_selection = @import("../torrent/v2_selection.zig");

pub const block_bytes_max = 16384;

pub const Request = struct {
    torrent: torrent_module.Torrent,
    root_path: []const u8,
    file_paths: ?*const file_paths.Mapping = null,
    selected_files: ?[]const u64 = null,
    verified: []u8,
    scratch: []u8,
    observer: ?Observer = null,
};

pub const Observer = struct {
    context: *anyopaque,
    piece_checked: *const fn (context: *anyopaque) void,
    piece_verified: *const fn (context: *anyopaque, index: u32, verified_bytes: u64) void,
};

pub const Result = struct {
    piece_count: u32,
    pieces_verified: u32,
    verified_bytes: u64,

    pub fn complete(self: Result) bool {
        return self.pieces_verified == self.piece_count;
    }
};

const missing_errors = [_]anyerror{
    error.FileNotFound,
    error.NotDir,
    error.IsDir,
    error.SymLinkLoop,
};

pub fn scan(io: Io, request: Request) !Result {
    const torrent = request.torrent;
    const count = torrent.piece_count();
    if (request.scratch.len < block_bytes_max) return error.BufferTooSmall;
    if (request.root_path.len == 0 or request.root_path.len > files_module.path_bytes_max)
        return error.InvalidOutputPath;
    const verified = if (request.selected_files) |words|
        try selection.whole_pieces(torrent, words, request.verified)
    else
        try selection.every_piece(count, request.verified);
    errdefer @memset(verified, 0);
    var reader: Reader = .{ .io = io, .request = request };
    defer reader.close();
    try reader.open_root();
    var result: Result = .{ .piece_count = 0, .pieces_verified = 0, .verified_bytes = 0 };
    for (0..count) |index_usize| {
        const index: u32 = @intCast(index_usize);
        if (!selection.has_piece(verified, index)) continue;
        result.piece_count += 1;
        const info = try piece_module.info(torrent, index);
        const offset_bytes = @as(u64, index) * torrent.piece_length_bytes;
        const matches = try reader.piece_matches(info, offset_bytes);
        if (request.observer) |observer| observer.piece_checked(observer.context);
        if (!matches) {
            selection.clear_piece(verified, index);
            continue;
        }
        result.pieces_verified += 1;
        result.verified_bytes += info.length_bytes;
        if (request.observer) |observer|
            observer.piece_verified(observer.context, index, result.verified_bytes);
    }
    return result;
}

pub const RequestV2 = struct {
    torrent: torrent_v2.Torrent,
    view: torrent_module.Torrent,
    root_path: []const u8,
    file_paths: ?*const file_paths.Mapping = null,
    selected_files: ?[]const u64 = null,
    verified: []u8,
    scratch: []u8,
    observer: ?Observer = null,
};

const PieceV2 = struct {
    index: u32,
    offset_bytes: u64,
    length_bytes: u64,
    root: merkle.Hash,
    height: u6,
    sha1: ?[20]u8,
    sha1_length_bytes: u64,
};

pub fn scan_v2(io: Io, request: RequestV2) !Result {
    const torrent = request.torrent;
    const count = torrent.piece_count;
    if (request.scratch.len < block_bytes_max) return error.BufferTooSmall;
    if (request.root_path.len == 0 or request.root_path.len > files_module.path_bytes_max)
        return error.InvalidOutputPath;
    if (request.view.files.len != torrent.files.len) return error.InvalidMetadata;
    const verified = if (request.selected_files) |words|
        try v2_selection.whole_pieces(torrent, words, request.verified)
    else
        try selection.every_piece(count, request.verified);
    errdefer @memset(verified, 0);
    var reader: Reader = .{ .io = io, .request = .{
        .torrent = request.view,
        .root_path = request.root_path,
        .file_paths = request.file_paths,
        .verified = request.verified,
        .scratch = request.scratch,
    } };
    defer reader.close();
    try reader.open_root();
    var result: Result = .{ .piece_count = 0, .pieces_verified = 0, .verified_bytes = 0 };
    var file_offset_bytes: u64 = 0;
    for (torrent.files) |file| {
        defer file_offset_bytes += file.length_bytes;
        for (0..file.piece_count) |local| {
            const piece = try piece_v2(torrent, file, .{
                .local = local,
                .file_offset_bytes = file_offset_bytes,
            });
            if (!selection.has_piece(verified, piece.index)) continue;
            result.piece_count += 1;
            const matches = try reader.piece_matches_v2(piece);
            if (request.observer) |observer| observer.piece_checked(observer.context);
            if (!matches) {
                selection.clear_piece(verified, piece.index);
                continue;
            }
            result.pieces_verified += 1;
            result.verified_bytes += piece.length_bytes;
            if (request.observer) |observer|
                observer.piece_verified(observer.context, piece.index, result.verified_bytes);
        }
    }
    return result;
}

const PieceAt = struct { local: usize, file_offset_bytes: u64 };

fn piece_v2(torrent: torrent_v2.Torrent, file: torrent_v2.File, at: PieceAt) !PieceV2 {
    const piece_bytes = torrent.piece_length_bytes;
    const local_offset = std.math.mul(u64, at.local, piece_bytes) catch return error.Overflow;
    if (local_offset >= file.length_bytes) return error.InvalidMetadata;
    const index = std.math.add(u32, file.piece_start, @intCast(at.local)) catch
        return error.InvalidPieceIndex;
    if (index >= torrent.piece_count) return error.InvalidPieceIndex;
    const length = @min(piece_bytes, file.length_bytes - local_offset);
    const layered = file.length_bytes > piece_bytes;
    const blocks = length / block_bytes_max + @intFromBool(length % block_bytes_max != 0);
    const height: u6 = if (layered)
        try merkle.piece_height(piece_bytes)
    else if (blocks <= 1) 0 else @intCast(64 - @clz(blocks - 1));
    const root_span = file.pieces_root orelse return error.InvalidMetadata;
    const root_span_used = if (layered) layer_span(file, at.local) else root_span;
    const root_bytes = try span_bytes(torrent.source, root_span_used);
    if (root_bytes.len != 32) return error.InvalidMerkleLayer;
    var piece: PieceV2 = .{
        .index = index,
        .offset_bytes = at.file_offset_bytes + local_offset,
        .length_bytes = length,
        .root = root_bytes[0..32].*,
        .height = height,
        .sha1 = null,
        .sha1_length_bytes = length,
    };
    if (torrent.hybrid) |hybrid| try attach_sha1(torrent, hybrid, &piece);
    return piece;
}

fn layer_span(file: torrent_v2.File, local: usize) bencode.Span {
    const start = @as(u64, file.piece_layer.start) + @as(u64, local) * 32;
    if (start + 32 > file.piece_layer.end) return .{ .start = 1, .end = 0 };
    return .{ .start = @intCast(start), .end = @intCast(start + 32) };
}

fn span_bytes(source: []const u8, span: bencode.Span) ![]const u8 {
    if (span.start > span.end or span.end > source.len) return error.InvalidMerkleLayer;
    return source[span.start..span.end];
}

fn attach_sha1(torrent: torrent_v2.Torrent, hybrid: torrent_v2.Hybrid, piece: *PieceV2) !void {
    const first = @as(u64, hybrid.pieces.start) + @as(u64, piece.index) * 20;
    if (first + 20 > hybrid.pieces.end or hybrid.pieces.end > torrent.source.len)
        return error.InvalidMetadata;
    const offset_bytes = @as(u64, piece.index) * torrent.piece_length_bytes;
    if (offset_bytes >= hybrid.length_bytes) return error.InvalidMetadata;
    const sha1_length = @min(torrent.piece_length_bytes, hybrid.length_bytes - offset_bytes);
    if (sha1_length < piece.length_bytes) return error.InvalidMetadata;
    piece.sha1 = torrent.source[@intCast(first)..][0..20].*;
    piece.sha1_length_bytes = sha1_length;
}

const zero_block: [block_bytes_max]u8 = @splat(0);

pub const Identity = [Sha256.digest_length]u8;

pub const IdentityRequest = struct {
    torrent: torrent_module.Torrent,
    root_path: []const u8,
    file_paths: ?*const file_paths.Mapping = null,
    selected_files: ?[]const u64 = null,
    unchanged_since: Io.Timestamp,
};

pub fn identity(io: Io, request: IdentityRequest) !?Identity {
    const torrent = request.torrent;
    if (request.root_path.len == 0 or request.root_path.len > files_module.path_bytes_max)
        return error.InvalidOutputPath;
    var reader: Reader = .{ .io = io, .request = .{
        .torrent = torrent,
        .root_path = request.root_path,
        .file_paths = request.file_paths,
        .verified = &.{},
        .scratch = &.{},
    } };
    defer reader.close();
    try reader.open_root();
    var digest = Sha256.init(.{});
    const files_count = if (torrent.multi_file) torrent.files.len else 1;
    for (0..files_count) |index| {
        try io.checkCancel();
        if (request.selected_files) |words| {
            if (!selection.word_selects(words, index)) continue;
        }
        if (torrent.multi_file) {
            const file = torrent.files[index];
            if (file.length_bytes == 0 or file.attributes.padding) continue;
            if (file.attributes.symlink) return null;
        }
        const file = try reader.file_for(index) orelse return null;
        const stat = try file.stat(io);
        if (!identifiable(stat, request.unchanged_since)) return null;
        const record = [_]i128{
            stat.inode,
            stat.size,
            stat.mtime.nanoseconds,
            stat.ctime.nanoseconds,
        };
        digest.update(std.mem.asBytes(&record));
    }
    return digest.finalResult();
}

fn identifiable(stat: Io.File.Stat, unchanged_since: Io.Timestamp) bool {
    return stat.inode != 0 and stat.mtime.nanoseconds < unchanged_since.nanoseconds and
        stat.ctime.nanoseconds < unchanged_since.nanoseconds;
}

const Reader = struct {
    io: Io,
    request: Request,
    root: ?Io.Dir = null,
    root_missing: bool = false,
    file: ?Io.File = null,
    file_index: usize = 0,
    file_missing: bool = false,
    cursor_index: usize = 0,
    cursor_start_bytes: u64 = 0,

    fn open_root(self: *Reader) !void {
        if (!self.request.torrent.multi_file and !self.mapped_single()) return;
        const path = if (self.request.torrent.multi_file)
            self.request.root_path
        else
            std.fs.path.dirname(self.request.root_path) orelse ".";
        self.root = Io.Dir.cwd().openDir(self.io, path, .{ .follow_symlinks = false }) catch |err| {
            if (!is_missing(err)) return err;
            self.root_missing = true;
            return;
        };
    }

    fn mapped_single(self: *const Reader) bool {
        const mapping = self.request.file_paths orelse return false;
        return (mapping.get(0) catch null) != null;
    }

    fn close(self: *Reader) void {
        if (self.file) |file| file.close(self.io);
        self.file = null;
        if (self.root) |*dir| dir.close(self.io);
        self.root = null;
    }

    fn piece_matches(self: *Reader, info: piece_module.Info, offset_bytes: u64) !bool {
        var sha1 = Sha1.init(.{});
        var cursor_bytes: u64 = offset_bytes;
        const end_bytes = offset_bytes + info.length_bytes;
        while (cursor_bytes < end_bytes) {
            try self.io.checkCancel();
            const span = self.span_at(cursor_bytes) orelse return false;
            const block_end_bytes = cursor_bytes + block_bytes_max;
            const length: usize = @intCast(@min(block_end_bytes, span.end_bytes, end_bytes) -
                cursor_bytes);
            const bytes = self.request.scratch[0..length];
            if (!try self.read_span(span, bytes, cursor_bytes - span.start_bytes)) return false;
            sha1.update(bytes);
            cursor_bytes += length;
        }
        var actual: [20]u8 = undefined;
        sha1.final(&actual);
        return std.mem.eql(u8, &actual, &info.hash);
    }

    fn piece_matches_v2(self: *Reader, piece: PieceV2) !bool {
        var builder = try merkle.Builder.init(piece.length_bytes);
        var sha1 = Sha1.init(.{});
        var cursor_bytes: u64 = piece.offset_bytes;
        const end_bytes = piece.offset_bytes + piece.length_bytes;
        while (cursor_bytes < end_bytes) {
            try self.io.checkCancel();
            const span = self.span_at(cursor_bytes) orelse return false;
            const block_end_bytes = cursor_bytes + block_bytes_max;
            const length: usize = @intCast(@min(block_end_bytes, span.end_bytes, end_bytes) -
                cursor_bytes);
            const bytes = self.request.scratch[0..length];
            if (!try self.read_span(span, bytes, cursor_bytes - span.start_bytes)) return false;
            try builder.update(bytes);
            if (piece.sha1 != null) sha1.update(bytes);
            cursor_bytes += length;
        }
        const actual = try builder.finish_at_height(piece.height);
        if (!std.mem.eql(u8, &actual, &piece.root)) return false;
        const expected_sha1 = piece.sha1 orelse return true;
        var padding_bytes = piece.sha1_length_bytes - piece.length_bytes;
        while (padding_bytes != 0) {
            const length: usize = @intCast(@min(padding_bytes, block_bytes_max));
            sha1.update(zero_block[0..length]);
            padding_bytes -= length;
        }
        var digest: [20]u8 = undefined;
        sha1.final(&digest);
        return std.mem.eql(u8, &digest, &expected_sha1);
    }

    const Span = struct { index: usize, start_bytes: u64, end_bytes: u64 };

    fn span_at(self: *Reader, offset_bytes: u64) ?Span {
        const files = self.request.torrent.files;
        if (!self.request.torrent.multi_file) return .{
            .index = 0,
            .start_bytes = 0,
            .end_bytes = self.request.torrent.length_bytes,
        };
        while (self.cursor_index < files.len) {
            const end_bytes = self.cursor_start_bytes + files[self.cursor_index].length_bytes;
            if (offset_bytes < end_bytes) return .{
                .index = self.cursor_index,
                .start_bytes = self.cursor_start_bytes,
                .end_bytes = end_bytes,
            };
            self.cursor_start_bytes = end_bytes;
            self.cursor_index += 1;
        }
        return null;
    }

    fn read_span(self: *Reader, span: Span, output: []u8, file_offset_bytes: u64) !bool {
        if (self.request.torrent.multi_file) {
            const attributes = self.request.torrent.files[span.index].attributes;
            if (attributes.padding) {
                @memset(output, 0);
                return true;
            }
            if (attributes.symlink) return false;
        }
        const file = try self.file_for(span.index) orelse return false;
        const read = try file.readPositionalAll(self.io, output, file_offset_bytes);
        return read == output.len;
    }

    fn file_for(self: *Reader, index: usize) !?Io.File {
        if (self.file != null and self.file_index == index) return self.file;
        if (self.file_missing and self.file_index == index) return null;
        if (self.file) |file| file.close(self.io);
        self.file = null;
        self.file_index = index;
        self.file_missing = false;
        self.file = self.open_file(index) catch |err| {
            if (!is_missing(err)) return err;
            self.file_missing = true;
            return null;
        };
        return self.file;
    }

    fn open_file(self: *Reader, index: usize) !Io.File {
        const options: Io.Dir.OpenFileOptions = .{
            .mode = .read_only,
            .allow_directory = false,
            .follow_symlinks = false,
        };
        if (self.root_missing) return error.FileNotFound;
        const dir = self.root orelse return Io.Dir.cwd().openFile(
            self.io,
            self.request.root_path,
            options,
        );
        var path_bytes: [files_module.path_bytes_max]u8 = undefined;
        const path = try file_paths.resolve(
            self.request.torrent,
            index,
            self.request.file_paths,
            &path_bytes,
        );
        const parent = try files_module.open_parent_mode(self.io, dir, path, false);
        defer parent.close(self.io);
        return parent.dir.openFile(self.io, parent.name, options);
    }
};

fn is_missing(err: anyerror) bool {
    for (missing_errors) |missing| if (err == missing) return true;
    return false;
}

const test_source = "dirleftright";
const test_paths = [_]@import("../bencode.zig").Span{
    .{ .start = 0, .end = 3 },
    .{ .start = 3, .end = 7 },
    .{ .start = 0, .end = 3 },
    .{ .start = 7, .end = 12 },
};
const test_files = [_]torrent_module.File{
    .{ .length_bytes = 4, .path_components_start = 0, .path_components_count = 2 },
    .{ .length_bytes = 4, .path_components_start = 2, .path_components_count = 2 },
};

const TestTorrent = struct {
    source: [test_source.len + 60]u8 = undefined,

    fn init(self: *TestTorrent, data: []const u8) torrent_module.Torrent {
        @memcpy(self.source[0..test_source.len], test_source);
        for (0..3) |index| {
            const piece = data[index * 3 .. @min(data.len, index * 3 + 3)];
            Sha1.hash(piece, self.source[test_source.len + index * 20 ..][0..20], .{});
        }
        return .{
            .source = &self.source,
            .files = &test_files,
            .path_components = &test_paths,
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = test_source.len, .end = test_source.len + 60 },
            .length_bytes = 8,
            .piece_length_bytes = 3,
            .info_hash = @splat(0),
            .multi_file = true,
        };
    }
};

fn test_root(dir: Io.Dir, output: []u8) ![]const u8 {
    var parent: [files_module.path_bytes_max]u8 = undefined;
    const length = try dir.realPath(testing_io, &parent);
    return std.fmt.bufPrint(output, "{s}/output", .{parent[0..length]});
}

fn write_test_file(dir: Io.Dir, path: []const u8, bytes: []const u8) !void {
    const file = try dir.createFile(testing_io, path, .{});
    defer file.close(testing_io);
    try file.writePositionalAll(testing_io, bytes, 0);
}

test "full check: every piece is verified read-only past corruption and missing files" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestTorrent = .{};
    const torrent = fixture.init("abcdefgh");
    try temporary.dir.createDirPath(io, "output/dir");
    try write_test_file(temporary.dir, "output/dir/left", "aXcd");
    try write_test_file(temporary.dir, "output/dir/right", "efgh");
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try test_root(temporary.dir, &path);
    var verified: [1]u8 = undefined;
    var scratch: [block_bytes_max]u8 = undefined;
    const result = try scan(io, .{
        .torrent = torrent,
        .root_path = root,
        .verified = &verified,
        .scratch = &scratch,
    });
    try std.testing.expectEqual(@as(u32, 3), result.piece_count);
    try std.testing.expectEqual(@as(u32, 2), result.pieces_verified);
    try std.testing.expectEqual(@as(u8, 0x60), verified[0]);
    try std.testing.expect(!result.complete());
    var check: [4]u8 = undefined;
    const left = try temporary.dir.openFile(io, "output/dir/left", .{});
    defer left.close(io);
    _ = try left.readPositionalAll(io, &check, 0);
    try std.testing.expectEqualStrings("aXcd", &check);
    try temporary.dir.deleteFile(io, "output/dir/right");
    const partial = try scan(io, .{
        .torrent = torrent,
        .root_path = root,
        .verified = &verified,
        .scratch = &scratch,
    });
    try std.testing.expectEqual(@as(u32, 0), partial.pieces_verified);
    try std.testing.expectEqual(@as(u8, 0), verified[0]);
}

test "full check: a symlinked intermediate directory is not followed" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestTorrent = .{};
    const torrent = fixture.init("abcdefgh");
    try temporary.dir.createDirPath(io, "elsewhere");
    try temporary.dir.createDirPath(io, "output");
    try write_test_file(temporary.dir, "elsewhere/left", "abcd");
    try write_test_file(temporary.dir, "elsewhere/right", "efgh");
    try temporary.dir.symLink(io, "../elsewhere", "output/dir", .{ .is_directory = true });
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try test_root(temporary.dir, &path);
    var verified: [1]u8 = undefined;
    var scratch: [block_bytes_max]u8 = undefined;
    const result = try scan(io, .{
        .torrent = torrent,
        .root_path = root,
        .verified = &verified,
        .scratch = &scratch,
    });
    try std.testing.expectEqual(@as(u32, 0), result.pieces_verified);
    try std.testing.expectEqual(@as(u8, 0), verified[0]);
}

test "full check: complete data verifies and a missing root reports no pieces" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestTorrent = .{};
    const torrent = fixture.init("abcdefgh");
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try test_root(temporary.dir, &path);
    var verified: [1]u8 = undefined;
    var scratch: [block_bytes_max]u8 = undefined;
    const missing = try scan(io, .{
        .torrent = torrent,
        .root_path = root,
        .verified = &verified,
        .scratch = &scratch,
    });
    try std.testing.expectEqual(@as(u32, 0), missing.pieces_verified);
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output", .{}));
    try temporary.dir.createDirPath(io, "output/dir");
    try write_test_file(temporary.dir, "output/dir/left", "abcd");
    try write_test_file(temporary.dir, "output/dir/right", "efgh");
    const complete = try scan(io, .{
        .torrent = torrent,
        .root_path = root,
        .verified = &verified,
        .scratch = &scratch,
    });
    try std.testing.expect(complete.complete());
    try std.testing.expectEqual(@as(u64, 8), complete.verified_bytes);
    try std.testing.expectEqual(@as(u8, 0xe0), verified[0]);
    var short: [0]u8 = .{};
    try std.testing.expectError(error.BufferTooSmall, scan(io, .{
        .torrent = torrent,
        .root_path = root,
        .verified = &short,
        .scratch = &scratch,
    }));
}

const later: Io.Timestamp = .fromNanoseconds(std.math.maxInt(i96));

fn expect_other_identity(before: Identity, after: ?Identity) !void {
    const found = after orelse return error.TestUnexpectedResult;
    try std.testing.expect(!std.mem.eql(u8, &before, &found));
}

test "full check: identity follows the size, date and number of every file" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: TestTorrent = .{};
    const torrent = fixture.init("abcdefgh");
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try test_root(temporary.dir, &path);
    const request: IdentityRequest = .{
        .torrent = torrent,
        .root_path = root,
        .unchanged_since = later,
    };
    try std.testing.expectEqual(null, try identity(io, request));
    try temporary.dir.createDirPath(io, "output/dir");
    try write_test_file(temporary.dir, "output/dir/left", "abcd");
    try std.testing.expectEqual(null, try identity(io, request));
    try write_test_file(temporary.dir, "output/dir/right", "efgh");
    const first = (try identity(io, request)).?;
    try std.testing.expectEqual(first, (try identity(io, request)).?);
    var recent = request;
    recent.unchanged_since = .fromNanoseconds(0);
    try std.testing.expectEqual(null, try identity(io, recent));
    const file = try temporary.dir.openFile(io, "output/dir/right", .{ .mode = .read_write });
    defer file.close(io);
    const day: Io.Timestamp = .fromNanoseconds(86400 * std.time.ns_per_s);
    try file.setTimestamps(io, .{ .modify_timestamp = .{ .new = day } });
    const dated = (try identity(io, request)).?;
    try expect_other_identity(first, dated);
    try file.writePositionalAll(io, "x", 4);
    try file.setTimestamps(io, .{ .modify_timestamp = .{ .new = day } });
    const longer = (try identity(io, request)).?;
    try expect_other_identity(dated, longer);
    try write_test_file(temporary.dir, "output/dir/next", "efghx");
    try temporary.dir.rename("output/dir/next", temporary.dir, "output/dir/right", io);
    try expect_other_identity(longer, try identity(io, request));
    try temporary.dir.deleteFile(io, "output/dir/right");
    try std.testing.expectEqual(null, try identity(io, request));
}

const V2Fixture = struct {
    source: [1024]u8 = undefined,
    nodes: [64]bencode.Node = undefined,
    files: [4]torrent_v2.File = undefined,
    paths: [8]bencode.Span = undefined,
    translated: [4]torrent_module.File = undefined,
    data: [32769]u8 = undefined,

    fn init(self: *V2Fixture) !torrent_v2.Torrent {
        for (&self.data, 0..) |*byte, index| byte.* = @intCast(index % 251);
        const root_a = try merkle.root(&self.data);
        const root_b = try merkle.root("abc");
        var writer: Io.Writer = .fixed(&self.source);
        try writer.writeAll("d4:infod9:file treed1:ad0:d6:lengthi32769e11:pieces root32:");
        try writer.writeAll(&root_a);
        try writer.writeAll("ee1:bd0:d6:lengthi3e11:pieces root32:");
        try writer.writeAll(&root_b);
        try writer.writeAll("eee12:meta versioni2e4:name1:t12:piece lengthi32768ee" ++
            "12:piece layersd32:");
        try writer.writeAll(&root_a);
        try writer.writeAll("64:");
        for (0..2) |index| {
            const begin = index * 32768;
            try writer.writeAll(&try merkle.piece_root(.{
                .bytes = self.data[begin..@min(self.data.len, begin + 32768)],
                .file_length_bytes = self.data.len,
                .piece_length_bytes = 32768,
                .piece_index = index,
            }));
        }
        try writer.writeAll("ee");
        return torrent_v2.parse(writer.buffered(), .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }

    fn write(self: *V2Fixture, dir: Io.Dir, torrent: torrent_v2.Torrent, root: []const u8) !void {
        const view = try @import("v2.zig").file_view(torrent, &self.translated);
        for (0..2) |index| {
            var path_bytes: [files_module.path_bytes_max]u8 = undefined;
            const relative = try file_paths.resolve(view, index, null, &path_bytes);
            var full_bytes: [files_module.path_bytes_max]u8 = undefined;
            const full = try std.fmt.bufPrint(&full_bytes, "{s}/{s}", .{ root, relative });
            try dir.createDirPath(testing_io, std.fs.path.dirname(full).?);
            const bytes: []const u8 = if (index == 0) &self.data else "abc";
            try write_test_file(dir, full, bytes);
        }
    }
};

test "full check v2: merkle pieces are verified read-only past corruption and missing files" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const fixture = try std.testing.allocator.create(V2Fixture);
    defer std.testing.allocator.destroy(fixture);
    fixture.* = .{};
    const torrent = try fixture.init();
    try std.testing.expectEqual(@as(u32, 3), torrent.piece_count);
    var path: [files_module.path_bytes_max]u8 = undefined;
    const root = try test_root(temporary.dir, &path);
    var verified: [1]u8 = undefined;
    var scratch: [block_bytes_max]u8 = undefined;
    const request: RequestV2 = .{
        .torrent = torrent,
        .view = try @import("v2.zig").file_view(torrent, &fixture.translated),
        .root_path = root,
        .verified = &verified,
        .scratch = &scratch,
    };
    const missing = try scan_v2(io, request);
    try std.testing.expectEqual(@as(u32, 0), missing.pieces_verified);
    try fixture.write(temporary.dir, torrent, root);
    const complete = try scan_v2(io, request);
    try std.testing.expect(complete.complete());
    try std.testing.expectEqual(@as(u64, 32772), complete.verified_bytes);
    try std.testing.expectEqual(@as(u8, 0xe0), verified[0]);
    fixture.data[100] ^= 0xff;
    try fixture.write(temporary.dir, torrent, root);
    const corrupt = try scan_v2(io, request);
    try std.testing.expectEqual(@as(u32, 2), corrupt.pieces_verified);
    try std.testing.expect(!corrupt.complete());
    const first_piece: u8 = @as(u8, 0x80) >> @intCast(torrent.files[0].piece_start);
    try std.testing.expectEqual(@as(u8, 0xe0 & ~first_piece), verified[0]);
}
