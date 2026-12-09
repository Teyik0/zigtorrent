const std = @import("std");
const testing_io = @import("../io/testing.zig").io();
const Io = std.Io;
const tcp = @import("../net/tcp.zig");
const wire = @import("../peer/message.zig");
const piece_module = @import("../torrent/piece.zig");
const torrent_module = @import("../torrent/metainfo.zig");
const files_module = @import("../storage/files.zig");
const piece_stage = @import("../storage/piece_stage.zig");
const transfer_deadline = @import("transfer_deadline.zig");

pub const Workspace = struct {
    bytes: [tcp.piece_bytes_max]u8 = undefined,
    cached_index: ?u32 = null,
    cached_len: usize = 0,
    stage_workspace: piece_stage.Workspace,
    stage_cache: ?piece_stage.Stage,

    pub fn reset(self: *Workspace) void {
        self.cached_index = null;
        self.cached_len = 0;
        self.stage_cache = null;
    }

    pub fn deinit(self: *Workspace) void {
        if (self.stage_cache) |*stage| stage.close();
        self.stage_cache = null;
        self.cached_index = null;
        self.cached_len = 0;
    }
};

pub const Options = struct {
    request: wire.Request,
    verified_piece: bool,
    deadline_ms: ?i64 = null,
};

pub fn read_block(
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    options: Options,
    output: []u8,
    workspace: *Workspace,
) ![]const u8 {
    const info = try piece_module.info(torrent, options.request.piece_index);
    const layout = try tcp.layout_for(torrent);
    _ = try wire.validated_length(.{ .request = options.request }, layout);
    if (output.len < options.request.length_bytes) return error.BufferTooSmall;
    if (!options.verified_piece) return error.UploadPieceUnavailable;
    if (info.length_bytes > workspace.bytes.len) {
        workspace.cached_index = null;
        workspace.cached_len = 0;
        return read_staged_block(io, storage, torrent, options, output, workspace);
    }
    if (workspace.cached_index != info.index or workspace.cached_len != info.length_bytes) {
        workspace.cached_index = null;
        workspace.cached_len = 0;
        const bytes = workspace.bytes[0..info.length_bytes];
        const offset = @as(u64, info.index) * torrent.piece_length_bytes;
        if (try storage.read(io, bytes, offset) != bytes.len) return error.FileLengthMismatch;
        piece_module.verify(info, bytes) catch |err| {
            return if (err == error.HashMismatch) error.UploadIntegrityMismatch else err;
        };
        workspace.cached_index = info.index;
        workspace.cached_len = bytes.len;
    }
    const block = workspace.bytes[options.request.begin_bytes..][0..options.request.length_bytes];
    @memcpy(output[0..block.len], block);
    return output[0..block.len];
}

fn read_staged_block(
    io: Io,
    storage: files_module.Storage,
    torrent: torrent_module.Torrent,
    options: Options,
    output: []u8,
    workspace: *Workspace,
) ![]const u8 {
    const request = options.request;
    const info = try piece_module.info(torrent, request.piece_index);
    if (workspace.stage_cache == null) {
        workspace.stage_cache = try piece_stage.Stage.open(io, &workspace.stage_workspace);
    }
    const stage = &workspace.stage_cache.?;
    const read_finish_ms = try transfer_deadline.finish_ms(.{
        .now_ms = Io.Clock.awake.now(io).toMilliseconds(),
        .timeout_ms = 30000,
    });
    const finish_ms = @min(read_finish_ms, options.deadline_ms orelse read_finish_ms);
    if (!stage.ready() or stage.expected.piece_index != info.index) {
        stage.load_verified(storage, @as(u64, info.index) * torrent.piece_length_bytes, .{
            .piece_index = info.index,
            .data_length_bytes = info.length_bytes,
            .sha1 = info.hash,
        }, finish_ms) catch |err| {
            return if (err == error.HashMismatch) error.UploadIntegrityMismatch else err;
        };
    }
    return stage.read_verified_block(request, output, finish_ms);
}

const TestTorrent = struct {
    hashes: [40]u8,

    fn init() TestTorrent {
        var result: TestTorrent = undefined;
        std.crypto.hash.Sha1.hash("abc", result.hashes[0..20], .{});
        std.crypto.hash.Sha1.hash("de", result.hashes[20..40], .{});
        return result;
    }

    fn torrent(self: *const TestTorrent) torrent_module.Torrent {
        return .{
            .source = &self.hashes,
            .files = &.{},
            .path_components = &.{},
            .announce = .{},
            .info = .{},
            .name = .{},
            .pieces = .{ .start = 0, .end = self.hashes.len },
            .length_bytes = 5,
            .piece_length_bytes = 3,
            .info_hash = @splat(0),
        };
    }
};

fn test_options(index: u32, begin: u32, length: u32) Options {
    return .{
        .request = .{ .piece_index = index, .begin_bytes = begin, .length_bytes = length },
        .verified_piece = true,
    };
}

test "download upload: verified blocks own output across cache hits eviction and external writes" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    const storage = files_module.Storage{ .single = file };
    try file.writePositionalAll(io, "abcde", 0);
    const fixture = TestTorrent.init();
    const torrent = fixture.torrent();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.reset();
    var first_output: [2]u8 = undefined;
    var next_output: [3]u8 = undefined;
    const first = try read_block(
        io,
        storage,
        torrent,
        test_options(0, 0, 2),
        &first_output,
        workspace,
    );
    try std.testing.expectEqualStrings("ab", first);
    try std.testing.expectEqual(@intFromPtr(&first_output), @intFromPtr(first.ptr));
    var unavailable = test_options(0, 0, 2);
    unavailable.verified_piece = false;
    @memset(&next_output, 0x5a);
    try std.testing.expectError(
        error.UploadPieceUnavailable,
        read_block(io, storage, torrent, unavailable, &next_output, workspace),
    );
    try std.testing.expect(std.mem.allEqual(u8, &next_output, 0x5a));
    try file.writePositionalAll(io, "XYZ", 0);
    try std.testing.expectEqualStrings(
        "bc",
        try read_block(io, storage, torrent, test_options(0, 1, 2), &next_output, workspace),
    );
    try std.testing.expectEqualStrings(
        "de",
        try read_block(io, storage, torrent, test_options(1, 0, 2), &next_output, workspace),
    );
    try std.testing.expectEqualStrings("ab", first);
    try std.testing.expectError(
        error.UploadIntegrityMismatch,
        read_block(io, storage, torrent, test_options(0, 0, 3), &next_output, workspace),
    );
    try std.testing.expect(workspace.cached_index == null);
    try std.testing.expectEqual(@as(usize, 0), workspace.cached_len);
    try file.writePositionalAll(io, "abc", 0);
    try std.testing.expectEqualStrings(
        "abc",
        try read_block(io, storage, torrent, test_options(0, 0, 3), &next_output, workspace),
    );
    workspace.reset();
    try std.testing.expect(workspace.cached_index == null);
    try std.testing.expectEqual(@as(usize, 0), workspace.cached_len);
}

test "download upload: unavailable pieces hostile requests and short output cannot populate cache" {
    const io = testing_io;
    const fixture = TestTorrent.init();
    const torrent = fixture.torrent();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.reset();
    var empty_storage: files_module.Workspace = .{};
    const storage = files_module.Storage{ .multi = &empty_storage };
    var output: [3]u8 = @splat(0x5a);
    var options = test_options(0, 0, 3);
    options.verified_piece = false;
    try std.testing.expectError(
        error.UploadPieceUnavailable,
        read_block(io, storage, torrent, options, &output, workspace),
    );
    for ([_]Options{
        test_options(0, 0, 0),
        test_options(0, 0, wire.block_bytes_max + 1),
        test_options(0, std.math.maxInt(u32), 1),
        test_options(1, 1, 2),
    }) |invalid| {
        try std.testing.expectError(
            error.InvalidBlockRange,
            read_block(io, storage, torrent, invalid, &output, workspace),
        );
    }
    try std.testing.expectError(
        error.InvalidPieceIndex,
        read_block(
            io,
            storage,
            torrent,
            test_options(std.math.maxInt(u32), 0, 1),
            &output,
            workspace,
        ),
    );
    try std.testing.expectError(
        error.BufferTooSmall,
        read_block(io, storage, torrent, test_options(0, 0, 3), output[0..2], workspace),
    );
    var oversized = torrent;
    oversized.piece_length_bytes = tcp.piece_length_bytes_max + 1;
    oversized.length_bytes = 2 * oversized.piece_length_bytes;
    try std.testing.expectError(
        error.PieceTooLarge,
        read_block(io, storage, oversized, test_options(0, 0, 1), &output, workspace),
    );
    try std.testing.expectEqualSlices(u8, &.{ 0x5a, 0x5a, 0x5a }, &output);
    try std.testing.expect(workspace.cached_index == null);
}

test "download upload: truncated piece invalidates an earlier cache without touching output" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const file = try temporary.dir.createFile(io, "source", .{ .read = true });
    defer file.close(io);
    const storage = files_module.Storage{ .single = file };
    try file.writePositionalAll(io, "abcde", 0);
    const fixture = TestTorrent.init();
    const torrent = fixture.torrent();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.reset();
    var output: [3]u8 = undefined;
    _ = try read_block(
        io,
        storage,
        torrent,
        test_options(0, 0, 3),
        &output,
        workspace,
    );
    try file.setLength(io, 4);
    @memset(&output, 0x5a);
    try std.testing.expectError(
        error.FileLengthMismatch,
        read_block(io, storage, torrent, test_options(1, 0, 2), &output, workspace),
    );
    try std.testing.expect(workspace.cached_index == null);
    try std.testing.expectEqual(@as(usize, 0), workspace.cached_len);
    try std.testing.expectEqualSlices(u8, &.{ 0x5a, 0x5a, 0x5a }, &output);
}

const ReadFailure = struct {
    failure: Io.File.ReadPositionalError,

    fn fail(
        userdata: ?*anyopaque,
        _: Io.File,
        _: []const []u8,
        _: u64,
    ) Io.File.ReadPositionalError!usize {
        const self: *const ReadFailure = @ptrCast(@alignCast(userdata orelse
            return error.Unexpected));
        return self.failure;
    }
};

test "download upload: cancellation and disk resource failures propagate with invalidated cache" {
    const base_io = testing_io;
    const storage = files_module.Storage{ .single = .stdin() };
    const fixture = TestTorrent.init();
    const torrent = fixture.torrent();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    var output: [3]u8 = @splat(0x5a);
    const failures = [_]Io.File.ReadPositionalError{
        error.Canceled,
        error.InputOutput,
        error.SystemResources,
    };
    for (failures) |failure| {
        workspace.cached_index = 0;
        workspace.cached_len = 3;
        var context = ReadFailure{ .failure = failure };
        var vtable = base_io.vtable.*;
        vtable.fileReadPositional = ReadFailure.fail;
        const io = Io{ .userdata = &context, .vtable = &vtable };
        try std.testing.expectError(
            failure,
            read_block(io, storage, torrent, test_options(1, 0, 2), &output, workspace),
        );
        try std.testing.expect(workspace.cached_index == null);
        try std.testing.expectEqual(@as(usize, 0), workspace.cached_len);
    }
    try std.testing.expectEqualSlices(u8, &.{ 0x5a, 0x5a, 0x5a }, &output);
}

test "download upload: verified piece reading crosses files and empty entries" {
    const io = testing_io;
    var temporary = std.testing.tmpDir(.{});
    defer temporary.cleanup();
    const left = try temporary.dir.createFile(io, "left", .{ .read = true });
    defer left.close(io);
    const empty = try temporary.dir.createFile(io, "empty", .{ .read = true });
    defer empty.close(io);
    const right = try temporary.dir.createFile(io, "right", .{ .read = true });
    defer right.close(io);
    try left.writePositionalAll(io, "ab", 0);
    try right.writePositionalAll(io, "cde", 0);
    var files: files_module.Workspace = .{};
    files.entries[0] = .{ .file = left, .offset_bytes = 0, .length_bytes = 2 };
    files.entries[1] = .{ .file = empty, .offset_bytes = 2, .length_bytes = 0 };
    files.entries[2] = .{ .file = right, .offset_bytes = 2, .length_bytes = 3 };
    files.count = 3;
    files.total_bytes = 5;
    const storage = files_module.Storage{ .multi = &files };
    const fixture = TestTorrent.init();
    const torrent = fixture.torrent();
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.reset();
    var output: [3]u8 = undefined;
    try std.testing.expectEqualStrings(
        "bc",
        try read_block(io, storage, torrent, test_options(0, 1, 2), &output, workspace),
    );
    try std.testing.expectEqualStrings(
        "de",
        try read_block(io, storage, torrent, test_options(1, 0, 2), &output, workspace),
    );
}

const FuzzContext = struct { workspace: *Workspace };

test "download upload: fuzz hostile requests never disclose bytes from unavailable pieces" {
    const workspace = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(workspace);
    workspace.reset();
    try std.testing.fuzz(FuzzContext{ .workspace = workspace }, fuzz_requests, .{});
}

fn fuzz_requests(context: FuzzContext, smith: *std.testing.Smith) !void {
    const fixture = TestTorrent.init();
    const torrent = fixture.torrent();
    var storage: files_module.Workspace = .{};
    var output: [wire.block_bytes_max]u8 = @splat(0x5a);
    const request = wire.Request{
        .piece_index = @intCast(smith.index(4)),
        .begin_bytes = if (smith.value(bool)) smith.value(u32) else @intCast(smith.index(5)),
        .length_bytes = if (smith.value(bool)) smith.value(u32) else @intCast(smith.index(5)),
    };
    if (read_block(testing_io, .{ .multi = &storage }, torrent, .{
        .request = request,
        .verified_piece = false,
    }, &output, context.workspace)) |_| return error.TestUnexpectedResult else |err| {
        switch (err) {
            error.InvalidPieceIndex,
            error.InvalidBlockRange,
            error.UploadPieceUnavailable,
            error.BufferTooSmall,
            => {},
            else => return err,
        }
    }
    try std.testing.expect(std.mem.allEqual(u8, &output, 0x5a));
    try std.testing.expect(context.workspace.cached_index == null);
}
