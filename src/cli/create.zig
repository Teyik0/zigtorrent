const std = @import("std");
const testing_io = @import("zigtorrent").io_testing.io();
const zigtorrent = @import("zigtorrent");
const Io = std.Io;
const creator = zigtorrent.torrent_create_files;

const Workspace = struct {
    creation: creator.Workspace = .{},
    output: [creator.output_bytes_max]u8 = undefined,
    cwd: [creator.path_bytes_max]u8 = undefined,
};

pub fn run(
    allocator: std.mem.Allocator,
    io: Io,
    args: []const []const u8,
    writer: *Io.Writer,
) !void {
    if (args.len < 4 or args.len > 6) return error.InvalidArguments;
    if (args[2].len == 0 or args[3].len == 0 or
        args[2].len > creator.path_bytes_max or args[3].len > creator.path_bytes_max)
        return error.InvalidPath;
    const workspace = try allocator.create(Workspace);
    defer allocator.destroy(workspace);
    zigtorrent.in_place.assign_defaults(Workspace, workspace);
    var memory = try creator.Memory.init(allocator, .{});
    defer memory.deinit(allocator);
    workspace.creation.attach(memory);
    const cwd_length = try Io.Dir.cwd().realPath(io, &workspace.cwd);
    const path = try std.fs.path.resolveAlloc(allocator, &.{
        workspace.cwd[0..cwd_length], args[2],
    });
    defer allocator.free(path);
    const piece_length_bytes = if (args.len >= 5)
        try std.fmt.parseInt(u32, args[4], 10)
    else
        256 * 1024;
    var catalog: zigtorrent.tracker_tiers.Catalog = .{};
    if (args.len == 6 and args[5].len != 0) try catalog.append(args[5], 0);
    const result = try creator.create(io, .{
        .path = path,
        .piece_length_bytes = piece_length_bytes,
        .catalog = catalog,
    }, .{
        .workspace = &workspace.creation,
        .output = &workspace.output,
    });
    const output = try Io.Dir.cwd().createFile(io, args[3], .{ .exclusive = true });
    defer output.close(io);
    try output.writePositionalAll(io, result.bytes, 0);
    try output.sync(io);
    try writer.print("torrent created: {d} bytes\ninfo hash: {x}\n", .{
        result.bytes.len, result.info_hash,
    });
    try writer.flush();
}

test "CLI creation: directory input uses sorted shared metadata and preserves source" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDirPath(io, "bundle/nested");
    try temporary.dir.writeFile(io, .{ .sub_path = "bundle/z", .data = "cde" });
    try temporary.dir.writeFile(io, .{ .sub_path = "bundle/nested/empty", .data = "" });
    try temporary.dir.writeFile(io, .{ .sub_path = "bundle/a", .data = "ab" });
    var parent_bytes: [creator.path_bytes_max]u8 = undefined;
    const parent_length = try temporary.dir.realPath(io, &parent_bytes);
    const parent = parent_bytes[0..parent_length];
    var source_bytes: [creator.path_bytes_max]u8 = undefined;
    var target_bytes: [creator.path_bytes_max]u8 = undefined;
    const source = try std.fmt.bufPrint(&source_bytes, "{s}/bundle/", .{parent});
    const target = try std.fmt.bufPrint(&target_bytes, "{s}/created.torrent", .{parent});
    var summary: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&summary);
    const args = [_][]const u8{
        "zt", "create", source, target, "16384", "https://tracker.example/announce",
    };
    try run(std.testing.allocator, io, &args, &writer);
    var output: [4096]u8 = undefined;
    const bytes = try temporary.dir.readFile(io, "created.torrent", &output);
    var nodes: [128]zigtorrent.bencode.Node = undefined;
    var files: [3]zigtorrent.torrent.File = undefined;
    var paths: [4]zigtorrent.bencode.Span = undefined;
    const torrent = try zigtorrent.torrent.parse(bytes, .{
        .nodes = &nodes,
        .files = &files,
        .path_components = &paths,
    });
    try std.testing.expect(torrent.multi_file);
    try std.testing.expectEqual(@as(usize, 3), torrent.files.len);
    try std.testing.expectEqual(@as(u64, 5), torrent.length_bytes);
    try std.testing.expectEqualStrings("bundle", bytes[torrent.name.start..torrent.name.end]);
    const catalog = try zigtorrent.tracker_tiers.Catalog.init(torrent, &nodes);
    try std.testing.expectEqual(@as(usize, 1), catalog.len);
    try std.testing.expectEqualStrings(args[5], catalog.entries[0].url);
    try std.testing.expectEqual(@as(u64, 2), torrent.files[0].length_bytes);
    try std.testing.expectEqual(@as(u64, 0), torrent.files[1].length_bytes);
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash("abcde", &hash, .{});
    try std.testing.expectEqualSlices(u8, &hash, bytes[torrent.pieces.start..torrent.pieces.end]);
    try std.testing.expectEqualStrings("ab", try temporary.dir.readFile(io, "bundle/a", &output));
    try std.testing.expectEqualStrings("cde", try temporary.dir.readFile(io, "bundle/z", &output));
    try std.testing.expect(std.mem.startsWith(u8, writer.buffered(), "torrent created: "));
    try std.testing.expectError(error.PathAlreadyExists, run(
        std.testing.allocator,
        io,
        &args,
        &writer,
    ));
}

test "CLI creation: symlink input fails before creating output and validates arguments" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(io, .{ .sub_path = "original", .data = "secret" });
    try temporary.dir.symLink(io, "original", "link", .{});
    var parent_bytes: [creator.path_bytes_max]u8 = undefined;
    const length = try temporary.dir.realPath(io, &parent_bytes);
    var source_bytes: [creator.path_bytes_max]u8 = undefined;
    var target_bytes: [creator.path_bytes_max]u8 = undefined;
    const source = try std.fmt.bufPrint(&source_bytes, "{s}/link", .{parent_bytes[0..length]});
    const target = try std.fmt.bufPrint(&target_bytes, "{s}/created.torrent", .{
        parent_bytes[0..length],
    });
    var summary: [256]u8 = undefined;
    var writer: Io.Writer = .fixed(&summary);
    var args = [_][]const u8{ "zt", "create", source, target, "16384" };
    try std.testing.expectError(error.InvalidFileKind, run(
        std.testing.allocator,
        io,
        &args,
        &writer,
    ));
    var output: [128]u8 = undefined;
    try std.testing.expectError(error.FileNotFound, temporary.dir.readFile(
        io,
        "created.torrent",
        &output,
    ));
    const original = try temporary.dir.readFile(io, "original", &output);
    try std.testing.expectEqualStrings("secret", original);
    args[4] = "16385";
    try std.testing.expectError(error.InvalidPieceLength, run(
        std.testing.allocator,
        io,
        &args,
        &writer,
    ));
    try std.testing.expectError(error.InvalidArguments, run(
        std.testing.allocator,
        io,
        args[0..3],
        &writer,
    ));
}
