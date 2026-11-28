const std = @import("std");
const Io = std.Io;
const metainfo = @import("../torrent/metainfo_v2.zig");
const legacy = @import("../torrent/metainfo.zig");
const layout = @import("../torrent/v2_layout.zig");
const files = @import("files.zig");
const builtin = @import("builtin");

pub const Workspace = struct {
    translated: [files.files_inline_max]legacy.File = undefined,
    files: files.Workspace = .{},

    pub fn translation(self: *Workspace, options: files.Options) []legacy.File {
        if (options.memory) |memory| if (memory.translated.len > self.translated.len)
            return memory.translated;
        return &self.translated;
    }

    pub fn translation_for(self: *Workspace, storage: files.Storage) []legacy.File {
        if (storage == .multi and storage.multi == &self.files and
            self.files.translated_memory.len > self.translated.len)
            return self.files.translated_memory;
        return &self.translated;
    }
};

pub fn open(
    io: Io,
    torrent: metainfo.Torrent,
    options: files.Options,
    workspace: *Workspace,
) !files.Storage {
    if (torrent.files.len > files.capacity_of(options)) return error.TooManyFiles;
    try layout.validate(torrent);
    return open_validated(io, torrent, options, workspace);
}

pub fn validate_native(torrent: metainfo.Torrent) !void {
    try layout.validate_native(torrent);
    if (torrent.piece_length_bytes > layout.piece_bytes_max and
        builtin.os.tag != .macos and builtin.os.tag != .linux)
        return error.StagePlatformUnsupported;
}

pub fn open_native(
    io: Io,
    torrent: metainfo.Torrent,
    options: files.Options,
    workspace: *Workspace,
) !files.Storage {
    if (torrent.files.len > files.capacity_of(options)) return error.TooManyFiles;
    try validate_native(torrent);
    return open_validated(io, torrent, options, workspace);
}

fn open_validated(
    io: Io,
    torrent: metainfo.Torrent,
    options: files.Options,
    workspace: *Workspace,
) !files.Storage {
    const memory = options.memory orelse files.Memory{};
    const view = try file_view_scaled(torrent, workspace.translation(options), memory.order);
    var effective = options;
    effective.unselected_storage = .omit;
    const storage = try files.open(io, view, effective, &workspace.files);
    errdefer storage.close(io);
    if (options.dynamic_selection and options.resume_existing)
        try files.reopen_materialized(io, view, &workspace.files);
    return storage;
}

pub fn file_view(torrent: metainfo.Torrent, translated: []legacy.File) !legacy.Torrent {
    return file_view_scaled(torrent, translated, &.{});
}

pub fn file_view_scaled(
    torrent: metainfo.Torrent,
    translated: []legacy.File,
    order: []u32,
) !legacy.Torrent {
    if (torrent.files.len > files.files_capacity_max) return error.TooManyFiles;
    if (translated.len < torrent.files.len) return error.BufferTooSmall;
    const output = std.mem.sliceAsBytes(translated[0..torrent.files.len]);
    if (overlaps(output, torrent.source) or
        overlaps(output, std.mem.sliceAsBytes(torrent.files)) or
        overlaps(output, std.mem.sliceAsBytes(torrent.path_components)))
        return error.OverlappingBuffers;
    for (torrent.files, 0..) |file, index| translated[index] = .{
        .length_bytes = file.length_bytes,
        .path_components_start = file.path_components_start,
        .path_components_count = file.path_components_count,
        .attributes = file.attributes,
        .sha1 = file.sha1,
        .symlink_path = file.symlink_path,
    };
    const view: legacy.Torrent = .{
        .source = torrent.source,
        .files = translated[0..torrent.files.len],
        .path_components = torrent.path_components,
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{},
        .length_bytes = torrent.length_bytes,
        .piece_length_bytes = torrent.piece_length_bytes,
        .info_hash = @splat(0),
        .multi_file = true,
        .private_torrent = torrent.private_torrent,
    };
    try files.validate_scaled(view, order);
    return view;
}

pub fn apply_attributes(
    io: Io,
    torrent: metainfo.Torrent,
    storage: files.Storage,
    workspace: *Workspace,
) !files.AttributeReport {
    const view = try file_view_scaled(
        torrent,
        workspace.translation_for(storage),
        workspace.files.order,
    );
    return files.apply_attributes(io, view, storage);
}

fn overlaps(left: []const u8, right: []const u8) bool {
    if (left.len == 0 or right.len == 0) return false;
    const first = @intFromPtr(left.ptr);
    const second = @intFromPtr(right.ptr);
    return if (first <= second) second - first < left.len else first - second < right.len;
}

const Fixture = struct {
    source: [75]u8 = undefined,
    entries: [3]metainfo.File = undefined,
    paths: [4]@import("../bencode.zig").Span = .{
        .{ .start = 64, .end = 65 }, .{ .start = 66, .end = 67 },
        .{ .start = 68, .end = 69 }, .{ .start = 70, .end = 75 },
    },

    fn init(self: *Fixture) !metainfo.Torrent {
        const merkle = @import("../torrent/merkle.zig");
        self.source[0..32].* = try merkle.root("abc");
        self.source[32..64].* = try merkle.root("de");
        @memcpy(self.source[64..], "a_d_b_empty");
        self.entries = .{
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
                .path_components_start = 3,
                .path_components_count = 1,
                .pieces_root = null,
            },
            .{
                .length_bytes = 2,
                .piece_start = 1,
                .piece_count = 1,
                .path_components_start = 1,
                .path_components_count = 2,
                .pieces_root = .{ .start = 32, .end = 64 },
            },
        };
        return .{
            .source = &self.source,
            .files = &self.entries,
            .path_components = &self.paths,
            .info = .{},
            .name = .{},
            .announce = .{},
            .info_hash = @splat(0),
            .piece_length_bytes = 16384,
            .length_bytes = 5,
            .aligned_length_bytes = 32768,
            .piece_count = 2,
            .private_torrent = false,
        };
    }
};

fn output_path(dir: Io.Dir, output: []u8) ![]const u8 {
    var parent: [files.path_bytes_max]u8 = undefined;
    const length = try dir.realPath(std.testing.io, &parent);
    return std.fmt.bufPrint(output, "{s}/output", .{parent[0..length]});
}

test "v2 storage: native large geometry keeps portable rejection and packed payload offsets" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    var torrent = try fixture.init();
    torrent.piece_length_bytes = 64 * 1024 * 1024;
    torrent.aligned_length_bytes = 2 * torrent.piece_length_bytes;
    var workspace: Workspace = .{};
    var path: [files.path_bytes_max]u8 = undefined;
    const output = try output_path(temporary.dir, &path);
    try std.testing.expectError(
        error.PieceTooLarge,
        open(io, torrent, .{ .path = output }, &workspace),
    );
    const storage = try open_native(io, torrent, .{ .path = output }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
    try std.testing.expectEqual(@as(u64, 3), workspace.files.entries[2].offset_bytes);
}

test "v2 storage: rootless nested and empty files use packed payload offsets and resume" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    var path: [files.path_bytes_max]u8 = undefined;
    const output = try output_path(temporary.dir, &path);
    var workspace: Workspace = .{};
    {
        const storage = try open(io, torrent, .{ .path = output }, &workspace);
        defer storage.close(io);
        try storage.write(io, "abcde", 0);
        try storage.sync(io);
        try std.testing.expectEqual(@as(u64, 5), workspace.files.total_bytes);
        try std.testing.expectEqual(@as(u64, 3), workspace.files.entries[2].offset_bytes);
    }
    const storage = try open(io, torrent, .{
        .path = output,
        .read_only = true,
    }, &workspace);
    defer storage.close(io);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try storage.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
    try std.testing.expectEqual(@as(u64, 0), (try workspace.files.entries[1].file.stat(io)).size);
}

test "v2 storage: paths collisions and invalid selection reject before root creation" {
    const io = std.testing.io;
    var fixture: Fixture = .{};
    var torrent = try fixture.init();
    var workspace: Workspace = .{};
    try std.testing.expectError(error.InvalidFileIndex, open(io, torrent, .{
        .path = "unused-v2-storage-root",
        .selected_files = 8,
    }, &workspace));
    fixture.paths[3] = fixture.paths[0];
    try std.testing.expectError(error.ConflictingPaths, open(io, torrent, .{
        .path = "unused-v2-storage-root",
    }, &workspace));
    _ = try fixture.init();
    torrent.path_components = &.{.{ .start = 90, .end = 91 }};
    try std.testing.expectError(error.InvalidPath, open(io, torrent, .{
        .path = "unused-v2-storage-root",
    }, &workspace));
}

test "v2 storage: resume rejects a symlink in a nested output directory" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "output", .default_dir);
    try temporary.dir.createDir(io, "outside", .default_dir);
    try temporary.dir.symLink(io, "../outside", "output/d", .{ .is_directory = true });
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    var path: [files.path_bytes_max]u8 = undefined;
    var workspace: Workspace = .{};
    if (open(io, torrent, .{
        .path = try output_path(temporary.dir, &path),
        .resume_existing = true,
    }, &workspace)) |storage| {
        storage.close(io);
        return error.UnsafeSymlinkAccepted;
    } else |_| {}
    try std.testing.expectEqual(@as(usize, 0), workspace.files.count);
    try std.testing.expect(workspace.files.root == null);
}

test "v2 storage: writable resume refuses multiply linked files" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    var path: [files.path_bytes_max]u8 = undefined;
    const output = try output_path(temporary.dir, &path);
    var workspace: Workspace = .{};
    const created = try open(io, torrent, .{ .path = output }, &workspace);
    created.close(io);
    try temporary.dir.hardLink("output/a", temporary.dir, "alias", io, .{});
    try std.testing.expectError(error.HardLinkUnsupported, open(io, torrent, .{
        .path = output,
        .resume_existing = true,
    }, &workspace));
    try std.testing.expectEqual(@as(usize, 0), workspace.files.count);
    try std.testing.expect(workspace.files.root == null);
}

test "v2 storage: omitted files retain packed offsets without sidecar or partial I O mutation" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    var workspace: Workspace = .{};
    var path: [files.path_bytes_max]u8 = undefined;
    const storage = try open(io, torrent, .{
        .path = try output_path(temporary.dir, &path),
        .selected_files = 1,
    }, &workspace);
    defer storage.close(io);
    try storage.write(io, "abc", 0);
    try std.testing.expect(workspace.files.sidecar == null);
    try std.testing.expectEqual(@as(u64, 3), workspace.files.entries[2].offset_bytes);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "output/.zigtorrent.parts", .{}),
    );
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openDir(io, "output/d", .{}),
    );
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.openFile(io, "output/empty", .{}),
    );
    try std.testing.expectError(error.FileNotSelected, storage.write(io, "XX", 2));
    var actual: [5]u8 = @splat(0xa5);
    try std.testing.expectError(error.FileNotSelected, storage.read(io, &actual, 0));
    try std.testing.expectEqual(@as([5]u8, @splat(0xa5)), actual);
    try std.testing.expectEqual(@as(usize, 3), try storage.read(io, actual[0..3], 0));
    try std.testing.expectEqualStrings("abc", actual[0..3]);
    try std.testing.expectError(error.FileNotSelected, storage.read(io, actual[0..1], 3));
    try storage.validate_lengths(io);
    try storage.sync(io);
}

test "v2 storage: selecting later or empty files opens only real selected catalogue entries" {
    const io = std.testing.io;
    for ([_]u64{ 0, 2, 4 }) |selected| {
        var temporary = std.testing.tmpDir(.{});
        defer temporary.cleanup();
        var fixture: Fixture = .{};
        const torrent = try fixture.init();
        var workspace: Workspace = .{};
        var path: [files.path_bytes_max]u8 = undefined;
        const storage = try open(io, torrent, .{
            .path = try output_path(temporary.dir, &path),
            .selected_files = selected,
        }, &workspace);
        defer storage.close(io);
        try std.testing.expect(workspace.files.sidecar == null);
        try std.testing.expectEqual(@as(u64, 5), workspace.files.total_bytes);
        try std.testing.expectError(
            error.FileNotFound,
            temporary.dir.openFile(io, "output/a", .{}),
        );
        if (selected == 4) {
            try storage.write(io, "de", 3);
            var actual: [2]u8 = undefined;
            try std.testing.expectEqual(@as(usize, 2), try storage.read(io, &actual, 3));
            try std.testing.expectEqualStrings("de", &actual);
        } else {
            try std.testing.expectError(error.FileNotSelected, storage.write(io, "de", 3));
            try std.testing.expectError(
                error.FileNotFound,
                temporary.dir.openDir(io, "output/d", .{}),
            );
        }
        if (selected == 2) {
            const file = try temporary.dir.openFile(io, "output/empty", .{});
            defer file.close(io);
            try std.testing.expectEqual(@as(u64, 0), (try file.stat(io)).size);
        }
        try storage.sync(io);
        try storage.validate_lengths(io);
    }
}

test "v2 storage: resume never probes excluded symlinks or changes excluded existing data" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "output", .default_dir);
    try temporary.dir.createDir(io, "outside", .default_dir);
    try temporary.dir.writeFile(io, .{ .sub_path = "output/a", .data = "abc" });
    try temporary.dir.writeFile(io, .{ .sub_path = "outside/b", .data = "outside" });
    try temporary.dir.symLink(io, "../outside", "output/d", .{ .is_directory = true });
    try temporary.dir.symLink(io, "../outside/b", "output/empty", .{});
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    var workspace: Workspace = .{};
    var path: [files.path_bytes_max]u8 = undefined;
    const output = try output_path(temporary.dir, &path);
    const storage = try open(io, torrent, .{
        .path = output,
        .selected_files = 1,
        .resume_existing = true,
    }, &workspace);
    try storage.write(io, "ABC", 0);
    storage.close(io);
    const readonly = try open(io, torrent, .{
        .path = output,
        .selected_files = 1,
        .read_only = true,
    }, &workspace);
    defer readonly.close(io);
    var bytes: [16]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 3), try readonly.read(io, bytes[0..3], 0));
    try std.testing.expectEqualStrings("ABC", bytes[0..3]);
    const outside = try temporary.dir.readFile(io, "outside/b", &bytes);
    try std.testing.expectEqualStrings("outside", outside);
    try std.testing.expect(workspace.files.sidecar == null);
}

test "v2 storage: unsafe excluded metadata still fails before creating output root" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    fixture.source[66..68].* = "..".*;
    fixture.paths[1] = .{ .start = 66, .end = 68 };
    var workspace: Workspace = .{};
    var path: [files.path_bytes_max]u8 = undefined;
    try std.testing.expectError(error.InvalidPath, open(io, torrent, .{
        .path = try output_path(temporary.dir, &path),
        .selected_files = 1,
    }, &workspace));
    try std.testing.expectError(error.FileNotFound, temporary.dir.openDir(io, "output", .{}));
}

test "v2 storage: mapped rootless files preserve packed offsets and dynamic reopen" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: Fixture = .{};
    const torrent = try fixture.init();
    const original_source = fixture.source;
    var path: [files.path_bytes_max]u8 = undefined;
    const output = try output_path(temporary.dir, &path);
    var mapping: @import("file_paths.zig").Mapping = .{};
    try mapping.prepare(&.{
        .{ .file_index = 0, .path = "moved/first" },
        .{ .file_index = 2, .path = "moved/last" },
    });
    var workspace: Workspace = .{};
    {
        const storage = try open_native(io, torrent, .{
            .path = output,
            .file_paths = &mapping,
        }, &workspace);
        defer storage.close(io);
        try storage.write(io, "abcde", 0);
        try storage.sync(io);
        try std.testing.expectEqual(@as(u64, 3), workspace.files.entries[2].offset_bytes);
    }
    {
        const readonly = try open_native(io, torrent, .{
            .path = output,
            .file_paths = &mapping,
            .read_only = true,
        }, &workspace);
        defer readonly.close(io);
        var bytes: [5]u8 = undefined;
        try std.testing.expectEqual(@as(usize, 5), try readonly.read(io, &bytes, 0));
        try std.testing.expectEqualStrings("abcde", &bytes);
    }
    const resumed = try open_native(io, torrent, .{
        .path = output,
        .file_paths = &mapping,
        .resume_existing = true,
        .dynamic_selection = true,
        .selected_files = 0,
    }, &workspace);
    defer resumed.close(io);
    for (workspace.files.entries[0..workspace.files.count]) |entry|
        try std.testing.expect(entry.materialized);
    try std.testing.expectEqual(@as(u64, 0), (try workspace.files.entries[1].file.stat(io)).size);
    try std.testing.expectEqualSlices(u8, &original_source, &fixture.source);
}

const AttributeFixture = struct {
    source: [512]u8 = undefined,
    nodes: [64]@import("../bencode.zig").Node = undefined,
    files: [4]metainfo.File = undefined,
    paths: [8]@import("../bencode.zig").Span = undefined,

    fn parse(self: *AttributeFixture) !metainfo.Torrent {
        const root = try @import("../torrent/merkle.zig").root("abc");
        const source = try std.fmt.bufPrint(&self.source, "d4:infod9:file treed" ++
            "3:bind1:ad0:d4:attr1:x6:lengthi3e11:pieces root32:{s}eee" ++
            "4:linkd0:d4:attr1:l12:symlink pathl3:bin1:aeeee" ++
            "12:meta versioni2e4:name4:root12:piece lengthi16384ee" ++
            "12:piece layersdee", .{&root});
        return metainfo.parse(source, .{
            .nodes = &self.nodes,
            .files = &self.files,
            .path_components = &self.paths,
        });
    }
};

test "v2 storage: completion applies executable bits and creates relative symlinks" {
    const io = std.testing.io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var fixture: AttributeFixture = .{};
    const torrent = try fixture.parse();
    try std.testing.expect(torrent.files[1].attributes.symlink);
    var path: [files.path_bytes_max]u8 = undefined;
    const output = try output_path(temporary.dir, &path);
    var workspace: Workspace = .{};
    const storage = try open(io, torrent, .{ .path = output }, &workspace);
    try storage.write(io, "abc", 0);
    const report = try apply_attributes(io, torrent, storage, &workspace);
    storage.close(io);
    try std.testing.expectEqual(@as(u32, 1), report.executable_files);
    try std.testing.expectEqual(@as(u32, 1), report.symlinks_created);
    var link: [64]u8 = undefined;
    const length = try temporary.dir.readLink(io, "output/link", &link);
    try std.testing.expectEqualStrings("bin/a", link[0..length]);
    const executable = try temporary.dir.statFile(io, "output/bin/a", .{});
    if (comptime @hasDecl(Io.File.Permissions, "has_executable_bit") and
        Io.File.Permissions.has_executable_bit)
        try std.testing.expect(executable.permissions.toMode() & 0o100 != 0);
    const readonly = try open(io, torrent, .{ .path = output, .read_only = true }, &workspace);
    defer readonly.close(io);
    try std.testing.expect(workspace.files.entries[1].virtual);
    const again = try apply_attributes(io, torrent, readonly, &workspace);
    try std.testing.expectEqual(@as(u32, 1), again.symlinks_existing);
    try std.testing.expectEqual(@as(u32, 0), again.symlinks_created);
}

test "v2 storage: sparse files beyond four GiB keep packed u64 payload offsets" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    const merkle = @import("../torrent/merkle.zig");
    const large_bytes: u64 = (5 << 30) + 3;
    const piece_bytes: u64 = 1 << 20;
    const large_pieces: u32 = @intCast(large_bytes / piece_bytes + 1);
    const layer_bytes = @as(usize, large_pieces) * 32;
    const source = try allocator.alloc(u8, 64 + layer_bytes + 10);
    defer allocator.free(source);
    var prng = std.Random.DefaultPrng.init(0x5350_4152_5345);
    prng.random().bytes(source[64..][0..layer_bytes]);
    const layer = source[64..][0..layer_bytes];
    source[0..32].* = try merkle.layer_root(.{
        .piece_length_bytes = piece_bytes,
        .hashes = layer,
    });
    source[32..64].* = try merkle.root("0123456789");
    @memcpy(source[64 + layer_bytes ..], "largesmall");
    const names = 64 + layer_bytes;
    const paths = [_]@import("../bencode.zig").Span{
        .{ .start = @intCast(names), .end = @intCast(names + 5) },
        .{ .start = @intCast(names + 5), .end = @intCast(names + 10) },
    };
    const entries = [_]metainfo.File{
        .{
            .length_bytes = large_bytes,
            .piece_start = 0,
            .piece_count = large_pieces,
            .path_components_start = 0,
            .path_components_count = 1,
            .pieces_root = .{ .start = 0, .end = 32 },
            .piece_layer = .{ .start = 64, .end = @intCast(64 + layer_bytes) },
        },
        .{
            .length_bytes = 10,
            .piece_start = large_pieces,
            .piece_count = 1,
            .path_components_start = 1,
            .path_components_count = 1,
            .pieces_root = .{ .start = 32, .end = 64 },
        },
    };
    const torrent: metainfo.Torrent = .{
        .source = source,
        .files = &entries,
        .path_components = &paths,
        .info = .{},
        .name = .{},
        .announce = .{},
        .info_hash = @splat(0),
        .piece_length_bytes = piece_bytes,
        .length_bytes = large_bytes + 10,
        .aligned_length_bytes = (large_pieces + 1) * piece_bytes,
        .piece_count = large_pieces + 1,
        .private_torrent = false,
    };
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var path: [files.path_bytes_max]u8 = undefined;
    const output = try output_path(temporary.dir, &path);
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    workspace.* = .{};
    const storage = try open(io, torrent, .{ .path = output }, workspace);
    defer storage.close(io);
    const tail = try layout.info(torrent, large_pieces - 1);
    try std.testing.expectEqual(@as(u64, 5 << 30), tail.storage_offset_bytes);
    try storage.write(io, "xyz", tail.storage_offset_bytes);
    const next = try layout.info(torrent, large_pieces);
    try storage.write(io, "0123456789", next.storage_offset_bytes);
    var bytes: [13]u8 = undefined;
    const received = try storage.read(io, &bytes, tail.storage_offset_bytes);
    try std.testing.expectEqual(@as(usize, 13), received);
    try std.testing.expectEqualStrings("xyz0123456789", &bytes);
    try std.testing.expectEqual(large_bytes, workspace.files.entries[1].offset_bytes);
    try std.testing.expectEqual(large_bytes, (try workspace.files.entries[0].file.stat(io)).size);
}
