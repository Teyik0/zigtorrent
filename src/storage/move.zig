const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const files = @import("files.zig");
const file_paths = @import("file_paths.zig");
const part_file = @import("part_file.zig");
const metainfo = @import("../torrent/metainfo.zig");

pub const MoveFlags = enum { always_replace_files, fail_if_exist, dont_replace };

pub const Options = struct {
    torrent: metainfo.Torrent,
    file_paths: ?*const file_paths.Mapping = null,
    source_path: []const u8,
    target_path: []const u8,
    flags: MoveFlags = .always_replace_files,
    order: []u32 = &.{},
};

pub const Report = struct {
    moved_files: u32 = 0,
    copied_files: u32 = 0,
    kept_files: u32 = 0,
    missing_files: u32 = 0,
};

const Roots = struct {
    source: Io.Dir,
    target: Io.Dir,
    source_owned: bool,
    target_owned: bool,

    fn close(self: Roots, io: Io) void {
        if (self.source_owned) self.source.close(io);
        if (self.target_owned) self.target.close(io);
    }
};

const Names = struct {
    count: usize,
    source: [extra_names_max][name_bytes_max]u8,
    source_lengths: [extra_names_max]usize,
    target: [extra_names_max][name_bytes_max]u8,
    target_lengths: [extra_names_max]usize,

    fn source_name(self: *const Names, index: usize) []const u8 {
        return self.source[index][0..self.source_lengths[index]];
    }

    fn target_name(self: *const Names, index: usize) []const u8 {
        return self.target[index][0..self.target_lengths[index]];
    }
};

const Item = struct { source: []const u8, target: []const u8 };
const extra_names_max = 4;
const name_bytes_max = 128;
const path_bytes_max = files.path_bytes_max;

pub fn move_storage(io: Io, options: Options) !Report {
    try validate(options);
    try files.validate_scaled(options.torrent, options.order);
    if (options.file_paths) |mapping| try mapping.validate_layout(options.torrent);
    var report: Report = .{};
    const roots = try open_roots(io, options);
    defer roots.close(io);
    var names: Names = undefined;
    try collect_names(options, &names);
    const total = options.torrent.files.len + names.count;
    if (options.flags == .fail_if_exist) try reject_existing(io, roots, options, &names, total);
    for (0..total) |index| {
        var bytes: [path_bytes_max]u8 = undefined;
        const item = try item_paths(options, &names, index, &bytes);
        move_item(io, roots, item, options.flags, &report) catch |err| {
            try rollback(io, roots, options, &names, index);
            return err;
        };
    }
    try remove_source_tree(io, roots, options, &names, total);
    return report;
}

fn validate(options: Options) !void {
    for ([_][]const u8{ options.source_path, options.target_path }) |path| {
        if (path.len == 0 or path.len > path_bytes_max or !std.fs.path.isAbsolute(path) or
            std.mem.indexOfScalar(u8, path, 0) != null or
            !std.unicode.utf8ValidateSlice(path)) return error.InvalidOutputPath;
        var components = std.mem.tokenizeScalar(u8, path, '/');
        while (components.next()) |component| {
            if (std.mem.eql(u8, component, "..") or std.mem.eql(u8, component, "."))
                return error.InvalidOutputPath;
        }
    }
    const source = std.mem.trimEnd(u8, options.source_path, "/");
    const target = std.mem.trimEnd(u8, options.target_path, "/");
    if (source.len == 0 or target.len == 0) return error.InvalidOutputPath;
    if (std.mem.eql(u8, source, target)) return error.SamePath;
    if (nested(source, target) or nested(target, source)) return error.NestedPath;
}

fn nested(outer: []const u8, inner: []const u8) bool {
    return inner.len > outer.len and std.mem.startsWith(u8, inner, outer) and
        inner[outer.len] == '/';
}

fn open_roots(io: Io, options: Options) !Roots {
    if (!options.torrent.multi_file) {
        const source_parent = std.fs.path.dirname(options.source_path) orelse "/";
        const target_parent = std.fs.path.dirname(options.target_path) orelse "/";
        const source = try Io.Dir.cwd().openDir(io, source_parent, .{ .follow_symlinks = false });
        errdefer source.close(io);
        try Io.Dir.cwd().createDirPath(io, target_parent);
        const target = try Io.Dir.cwd().openDir(io, target_parent, .{ .follow_symlinks = false });
        return .{ .source = source, .target = target, .source_owned = true, .target_owned = true };
    }
    const source = try Io.Dir.cwd().openDir(io, options.source_path, .{ .follow_symlinks = false });
    errdefer source.close(io);
    try Io.Dir.cwd().createDirPath(io, options.target_path);
    const target = try Io.Dir.cwd().openDir(io, options.target_path, .{ .follow_symlinks = false });
    return .{ .source = source, .target = target, .source_owned = true, .target_owned = true };
}

fn collect_names(options: Options, names: *Names) !void {
    names.count = 0;
    const torrent = options.torrent;
    if (!torrent.multi_file) {
        var source_bytes: [96]u8 = undefined;
        var target_bytes: [96]u8 = undefined;
        append_name(names, try files.single_sidecar_name(
            torrent,
            std.fs.path.basename(options.source_path),
            &source_bytes,
        ), try files.single_sidecar_name(
            torrent,
            std.fs.path.basename(options.target_path),
            &target_bytes,
        ));
        return;
    }
    append_name(names, files.sidecar_name, files.sidecar_name);
    var hashed: [96]u8 = undefined;
    const mapped = try files.mapped_sidecar_name(torrent, options.file_paths, &hashed);
    if (!std.mem.eql(u8, mapped, files.sidecar_name)) append_name(names, mapped, mapped);
    const part_name = part_file.name(torrent.info_hash);
    append_name(names, &part_name, &part_name);
}

fn append_name(names: *Names, source: []const u8, target: []const u8) void {
    std.debug.assert(names.count < extra_names_max);
    std.debug.assert(source.len <= name_bytes_max and target.len <= name_bytes_max);
    @memcpy(names.source[names.count][0..source.len], source);
    names.source_lengths[names.count] = source.len;
    @memcpy(names.target[names.count][0..target.len], target);
    names.target_lengths[names.count] = target.len;
    names.count += 1;
}

fn item_paths(options: Options, names: *const Names, index: usize, output: []u8) !Item {
    const torrent = options.torrent;
    if (index >= torrent.files.len) {
        const extra = index - torrent.files.len;
        return .{ .source = names.source_name(extra), .target = names.target_name(extra) };
    }
    if (!torrent.multi_file) return .{
        .source = std.fs.path.basename(options.source_path),
        .target = std.fs.path.basename(options.target_path),
    };
    const relative = try file_paths.resolve(torrent, index, options.file_paths, output);
    return .{ .source = relative, .target = relative };
}

fn reject_existing(
    io: Io,
    roots: Roots,
    options: Options,
    names: *const Names,
    total: usize,
) !void {
    for (0..total) |index| {
        var bytes: [path_bytes_max]u8 = undefined;
        const item = try item_paths(options, names, index, &bytes);
        if (!try exists(io, roots.source, item.source)) continue;
        if (try exists(io, roots.target, item.target)) return error.PathAlreadyExists;
    }
}

fn exists(io: Io, root: Io.Dir, relative: []const u8) !bool {
    const parent = files.open_parent_mode(io, root, relative, false) catch |err| {
        if (err == error.FileNotFound or err == error.NotDir) return false;
        return err;
    };
    defer parent.close(io);
    _ = parent.dir.statFile(io, parent.name, .{ .follow_symlinks = false }) catch |err| {
        if (err == error.FileNotFound) return false;
        return err;
    };
    return true;
}

fn move_item(io: Io, roots: Roots, item: Item, flags: MoveFlags, report: *Report) !void {
    const source = files.open_parent_mode(io, roots.source, item.source, false) catch |err| {
        if (err != error.FileNotFound) return err;
        report.missing_files += 1;
        return;
    };
    defer source.close(io);
    const stat = source.dir.statFile(io, source.name, .{ .follow_symlinks = false }) catch |err| {
        if (err != error.FileNotFound) return err;
        report.missing_files += 1;
        return;
    };
    if (stat.kind != .file and stat.kind != .sym_link) return error.InvalidFileKind;
    const target = try files.open_parent_mode(io, roots.target, item.target, true);
    defer target.close(io);
    if (try target_exists(io, target)) switch (flags) {
        .dont_replace => {
            report.kept_files += 1;
            return;
        },
        .fail_if_exist => return error.PathAlreadyExists,
        .always_replace_files => {},
    };
    Io.Dir.rename(source.dir, source.name, target.dir, target.name, io) catch |err| {
        if (err != error.CrossDevice) return err;
        try copy_entry(io, source, target, stat.kind);
        if (stat.kind == .file) try sync_copied(io, target);
        try source.dir.deleteFile(io, source.name);
        report.copied_files += 1;
        return;
    };
    report.moved_files += 1;
}

fn target_exists(io: Io, target: files.Parent) !bool {
    const stat = target.dir.statFile(io, target.name, .{ .follow_symlinks = false }) catch |err| {
        if (err == error.FileNotFound) return false;
        return err;
    };
    if (stat.kind == .directory) return error.IsDir;
    return true;
}

fn copy_entry(io: Io, source: files.Parent, target: files.Parent, kind: Io.File.Kind) !void {
    if (kind == .sym_link) {
        var link: [path_bytes_max]u8 = undefined;
        const length = try source.dir.readLink(io, source.name, &link);
        target.dir.deleteFile(io, target.name) catch |err| {
            if (err != error.FileNotFound) return err;
        };
        return target.dir.symLink(io, link[0..length], target.name, .{});
    }
    try Io.Dir.copyFile(source.dir, source.name, target.dir, target.name, io, .{
        .replace = true,
    });
}

fn sync_copied(io: Io, target: files.Parent) !void {
    const file = try target.dir.openFile(io, target.name, .{
        .mode = .read_write,
        .follow_symlinks = false,
    });
    defer file.close(io);
    try file.sync(io);
}

fn ErrorSetOf(comptime function: anytype) type {
    const return_type = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
    return @typeInfo(return_type).error_union.error_set;
}

const RollbackError = ErrorSetOf(item_paths) || ErrorSetOf(exists) || ErrorSetOf(move_item);

fn rollback(
    io: Io,
    roots: Roots,
    options: Options,
    names: *const Names,
    failed: usize,
) RollbackError!void {
    const reverse: Roots = .{
        .source = roots.target,
        .target = roots.source,
        .source_owned = false,
        .target_owned = false,
    };
    var first_failure: ?RollbackError = null;
    var index = failed;
    while (index > 0) {
        index -= 1;
        rollback_item(io, roots, reverse, options, names, index) catch |err| {
            if (first_failure == null) first_failure = err;
        };
    }
    if (first_failure) |err| return err;
}

fn rollback_item(
    io: Io,
    roots: Roots,
    reverse: Roots,
    options: Options,
    names: *const Names,
    index: usize,
) RollbackError!void {
    var bytes: [path_bytes_max]u8 = undefined;
    const item = try item_paths(options, names, index, &bytes);
    if (try exists(io, roots.source, item.source)) return;
    var ignored: Report = .{};
    const back: Item = .{ .source = item.target, .target = item.source };
    try move_item(io, reverse, back, .fail_if_exist, &ignored);
}

fn remove_source_tree(
    io: Io,
    roots: Roots,
    options: Options,
    names: *const Names,
    total: usize,
) !void {
    if (!options.torrent.multi_file) return;
    for (0..total) |index| {
        var bytes: [path_bytes_max]u8 = undefined;
        const relative = (try item_paths(options, names, index, &bytes)).source;
        var end = relative.len;
        while (std.mem.lastIndexOfScalar(u8, relative[0..end], '/')) |separator| {
            roots.source.deleteDir(io, relative[0..separator]) catch break;
            end = separator;
        }
    }
    Io.Dir.cwd().deleteDir(io, options.source_path) catch {};
}

const test_source = "dirleftemptyright";
const test_paths = [_]@import("../bencode.zig").Span{
    .{ .start = 0, .end = 3 },
    .{ .start = 3, .end = 7 },
    .{ .start = 7, .end = 12 },
    .{ .start = 0, .end = 3 },
    .{ .start = 12, .end = 17 },
};
const test_files = [_]metainfo.File{
    .{ .length_bytes = 2, .path_components_start = 0, .path_components_count = 2 },
    .{ .length_bytes = 0, .path_components_start = 2, .path_components_count = 1 },
    .{ .length_bytes = 3, .path_components_start = 3, .path_components_count = 2 },
};

fn test_torrent() metainfo.Torrent {
    return .{
        .source = test_source,
        .files = &test_files,
        .path_components = &test_paths,
        .announce = .{},
        .info = .{},
        .name = .{},
        .pieces = .{},
        .length_bytes = 5,
        .piece_length_bytes = 4,
        .info_hash = @splat(3),
        .multi_file = true,
    };
}

fn absolute(dir: Io.Dir, name: []const u8, output: []u8) ![]const u8 {
    var parent: [path_bytes_max]u8 = undefined;
    const length = try dir.realPath(testing_io, &parent);
    return std.fmt.bufPrint(output, "{s}/{s}", .{ parent[0..length], name });
}

fn populate(dir: Io.Dir, name: []const u8, options: files.Options) !void {
    const io = testing_io;
    var path: [path_bytes_max]u8 = undefined;
    var effective = options;
    effective.path = try absolute(dir, name, &path);
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, test_torrent(), effective, &workspace);
    defer storage.close(io);
    try storage.write(io, "abcde", 0);
}

fn expect_contents(dir: Io.Dir, path: []const u8, expected: []const u8) !void {
    var bytes: [16]u8 = undefined;
    try std.testing.expectEqualStrings(expected, try dir.readFile(testing_io, path, &bytes));
}

test "move storage: relocates every file and the sidecar and removes the source tree" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try populate(temporary.dir, "old", .{ .path = "", .selected_files = 0b001 });
    var source: [path_bytes_max]u8 = undefined;
    var target: [path_bytes_max]u8 = undefined;
    const report = try move_storage(io, .{
        .torrent = test_torrent(),
        .source_path = try absolute(temporary.dir, "old", &source),
        .target_path = try absolute(temporary.dir, "nested/new", &target),
    });
    try std.testing.expectEqual(@as(u32, 2), report.moved_files);
    try expect_contents(temporary.dir, "nested/new/dir/left", "ab");
    _ = try temporary.dir.statFile(io, "nested/new/" ++ files.sidecar_name, .{});
    try std.testing.expectError(error.FileNotFound, temporary.dir.statFile(io, "old", .{}));
    var workspace: files.Workspace = .{};
    const reopened = try files.open(io, test_torrent(), .{
        .path = try absolute(temporary.dir, "nested/new", &target),
        .resume_existing = true,
        .selected_files = 0b001,
    }, &workspace);
    defer reopened.close(io);
    var bytes: [5]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 5), try reopened.read(io, &bytes, 0));
    try std.testing.expectEqualStrings("abcde", &bytes);
}

test "move storage: replacement flags decide existing target files" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    var source: [path_bytes_max]u8 = undefined;
    var target: [path_bytes_max]u8 = undefined;
    const source_path = try absolute(temporary.dir, "old", &source);
    try populate(temporary.dir, "old", .{ .path = "" });
    try temporary.dir.createDirPath(io, "new/dir");
    try temporary.dir.writeFile(io, .{ .sub_path = "new/dir/right", .data = "KEEP" });
    const target_path = try absolute(temporary.dir, "new", &target);
    try std.testing.expectError(error.PathAlreadyExists, move_storage(io, .{
        .torrent = test_torrent(),
        .source_path = source_path,
        .target_path = target_path,
        .flags = .fail_if_exist,
    }));
    try expect_contents(temporary.dir, "old/dir/left", "ab");
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.statFile(io, "new/dir/left", .{}),
    );
    const kept = try move_storage(io, .{
        .torrent = test_torrent(),
        .source_path = source_path,
        .target_path = target_path,
        .flags = .dont_replace,
    });
    try std.testing.expectEqual(@as(u32, 1), kept.kept_files);
    try expect_contents(temporary.dir, "new/dir/right", "KEEP");
    try expect_contents(temporary.dir, "old/dir/right", "cde");
    try expect_contents(temporary.dir, "new/dir/left", "ab");
    const replaced = try move_storage(io, .{
        .torrent = test_torrent(),
        .source_path = source_path,
        .target_path = target_path,
    });
    try std.testing.expectEqual(@as(u32, 1), replaced.moved_files);
    try std.testing.expectEqual(@as(u32, 4), replaced.missing_files);
    try expect_contents(temporary.dir, "new/dir/right", "cde");
}

const RenameFault = struct {
    base_rename: *const fn (
        ?*anyopaque,
        Io.Dir,
        []const u8,
        Io.Dir,
        []const u8,
    ) Io.Dir.RenameError!void,
    calls: u32 = 0,
    fail_call: u32,
    repeat: bool = false,
    failure: Io.Dir.RenameError,

    threadlocal var active: ?*RenameFault = null;

    fn rename(
        userdata: ?*anyopaque,
        old_dir: Io.Dir,
        old_path: []const u8,
        new_dir: Io.Dir,
        new_path: []const u8,
    ) Io.Dir.RenameError!void {
        const self = active orelse return error.Unexpected;
        if (old_dir.handle == new_dir.handle)
            return self.base_rename(userdata, old_dir, old_path, new_dir, new_path);
        self.calls += 1;
        if (self.calls == self.fail_call or (self.repeat and self.calls > self.fail_call))
            return self.failure;
        return self.base_rename(userdata, old_dir, old_path, new_dir, new_path);
    }
};

fn faulty_io(fault: *RenameFault, vtable: *Io.VTable) Io {
    const base = testing_io;
    vtable.* = base.vtable.*;
    fault.base_rename = base.vtable.dirRename;
    vtable.dirRename = RenameFault.rename;
    RenameFault.active = fault;
    return .{ .userdata = base.userdata, .vtable = vtable };
}

test "move storage: cross-device renames fall back to copy and delete" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try populate(temporary.dir, "old", .{ .path = "" });
    var fault: RenameFault = .{
        .base_rename = undefined,
        .fail_call = 1,
        .repeat = true,
        .failure = error.CrossDevice,
    };
    var vtable: Io.VTable = undefined;
    var source: [path_bytes_max]u8 = undefined;
    var target: [path_bytes_max]u8 = undefined;
    const report = try move_storage(faulty_io(&fault, &vtable), .{
        .torrent = test_torrent(),
        .source_path = try absolute(temporary.dir, "old", &source),
        .target_path = try absolute(temporary.dir, "other", &target),
    });
    try std.testing.expectEqual(@as(u32, 3), report.copied_files);
    try expect_contents(temporary.dir, "other/dir/left", "ab");
    try expect_contents(temporary.dir, "other/dir/right", "cde");
    try std.testing.expectError(error.FileNotFound, temporary.dir.statFile(io, "old", .{}));
}

test "move storage: a failed rename rolls moved files back to the source" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try populate(temporary.dir, "old", .{ .path = "" });
    var fault: RenameFault = .{
        .base_rename = undefined,
        .fail_call = 2,
        .failure = error.AccessDenied,
    };
    var vtable: Io.VTable = undefined;
    var source: [path_bytes_max]u8 = undefined;
    var target: [path_bytes_max]u8 = undefined;
    const faulty = faulty_io(&fault, &vtable);
    try std.testing.expectError(error.AccessDenied, move_storage(faulty, .{
        .torrent = test_torrent(),
        .source_path = try absolute(temporary.dir, "old", &source),
        .target_path = try absolute(temporary.dir, "other", &target),
    }));
    try std.testing.expect(fault.calls >= 2);
    try std.testing.expectError(
        error.FileNotFound,
        temporary.dir.statFile(io, "other/dir/left", .{}),
    );
    try expect_contents(temporary.dir, "old/dir/right", "cde");
}

test "move storage: invalid nested relative and identical paths are rejected" {
    const io = testing_io;
    const torrent = test_torrent();
    const cases = [_][2][]const u8{
        .{ "relative", "/tmp/x" },
        .{ "/tmp/a", "/tmp/a/b" },
        .{ "/tmp/a/b", "/tmp/a" },
        .{ "/tmp/a", "/tmp/a/" },
        .{ "/tmp/a", "/tmp/../a" },
        .{ "/tmp/a", "" },
    };
    for (cases) |case| {
        if (move_storage(io, .{
            .torrent = torrent,
            .source_path = case[0],
            .target_path = case[1],
        })) |_| return error.TestUnexpectedResult else |_| {}
    }
}

test "move storage: single file torrents carry their dynamic sidecar" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const single_files = [_]metainfo.File{.{
        .length_bytes = 4,
        .path_components_start = 0,
        .path_components_count = 1,
    }};
    var torrent = test_torrent();
    torrent.multi_file = false;
    torrent.files = &single_files;
    torrent.length_bytes = 4;
    var source: [path_bytes_max]u8 = undefined;
    var target: [path_bytes_max]u8 = undefined;
    const source_path = try absolute(temporary.dir, "one.bin", &source);
    var workspace: files.Workspace = .{};
    const storage = try files.open(io, torrent, .{
        .path = source_path,
        .dynamic_selection = true,
    }, &workspace);
    try storage.write(io, "wxyz", 0);
    storage.close(io);
    try temporary.dir.createDir(io, "dest", .default_dir);
    const target_path = try absolute(temporary.dir, "dest/two.bin", &target);
    const report = try move_storage(io, .{
        .torrent = torrent,
        .source_path = source_path,
        .target_path = target_path,
    });
    try std.testing.expectEqual(@as(u32, 2), report.moved_files);
    try expect_contents(temporary.dir, "dest/two.bin", "wxyz");
    const reopened = try files.open(io, torrent, .{
        .path = target_path,
        .dynamic_selection = true,
        .resume_existing = true,
    }, &workspace);
    reopened.close(io);
}
