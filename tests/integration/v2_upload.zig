const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const transfer = @import("v2_transfer.zig");

fn start_peer(state: *context.Context, mode: []const u8, hybrid: bool) !std.process.Child {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const length = try Io.Dir.cwd().realPathFile(
        testing_io,
        "sdk/tests/v2_upload_peer.ts",
        &path,
    );
    return std.process.spawn(testing_io, .{
        .argv = &.{ "node", path[0..length], mode, if (hybrid) "hybrid" else "pure" },
        .cwd = .{ .dir = state.directory.dir },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });
}

fn prepare_resume(state: *context.Context) !void {
    const io = testing_io;
    try state.directory.dir.createDirPath(io, "download/nested");
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name| {
        var path: [128]u8 = undefined;
        var bytes: [200000]u8 = undefined;
        const data = try state.directory.dir.readFile(
            io,
            try std.fmt.bufPrint(&path, "expected/{s}", .{name}),
            &bytes,
        );
        const start: usize = if (std.mem.eql(u8, name, "a")) 32768 else 0;
        @memset(bytes[start..data.len], 0);
        try state.write(try std.fmt.bufPrint(&path, "download/{s}", .{name}), data);
    }
}

fn mutate_after_have(state: *context.Context, peer: *std.process.Child) !void {
    const io = testing_io;
    for (0..3000) |_| {
        state.directory.dir.access(io, "peer.mutate", .{}) catch |err| {
            if (err != error.FileNotFound) return err;
            try io.sleep(.fromMilliseconds(1), .awake);
            continue;
        };
        const file = try state.directory.dir.openFile(io, "download/a", .{ .mode = .read_write });
        defer file.close(io);
        var byte: [1]u8 = undefined;
        try std.testing.expectEqual(@as(usize, 1), try file.readPositionalAll(io, &byte, 0));
        byte[0] ^= 1;
        try file.writePositionalAll(io, &byte, 0);
        try peer.stdin.?.writeStreamingAll(io, "mutated\n");
        return;
    }
    return error.Timeout;
}

const Options = struct { hybrid: bool = false, mode: []const u8 = "roundtrip" };

fn close_peer(peer: *std.process.Child) void {
    if (peer.stdin) |input| {
        input.close(testing_io);
        peer.stdin = null;
    }
    peer.kill(testing_io);
}

fn run(options: Options) !void {
    const io = testing_io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    var peer = try start_peer(&state, options.mode, options.hybrid);
    defer close_peer(&peer);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&peer, &ready);
    const resume_existing = std.mem.eql(u8, options.mode, "resume");
    const corrupt = std.mem.eql(u8, options.mode, "corrupt");
    const bad_sha1 = std.mem.eql(u8, options.mode, "bad_sha1");
    if (resume_existing) try prepare_resume(&state);
    var text: [128]u8 = undefined;
    var child = try state.spawn(&.{
        if (resume_existing) "resume-v2" else "fetch-v2",
        "v2.torrent",
        try std.fmt.bufPrint(&text, "{f}", .{address}),
        "download",
        "5000",
    });
    defer child.kill(io);
    if (corrupt) try mutate_after_have(&state, &peer);
    const result = try process.finish(io, &child, 7000, &state.stdout, &state.stderr);
    const expected: ?[]const u8 = if (corrupt)
        "HashMismatch"
    else if (bad_sha1)
        "HybridInconsistent"
    else
        null;
    try context.expect_result(result, expected);
    if (!corrupt and !bad_sha1) {
        try transfer.compare_file(&state, "a");
        try transfer.compare_file(&state, "nested/c");
        try transfer.compare_file(&state, "nested/empty");
    }
    const remote = try process.finish(io, &peer, 3000, &state.stdout, &state.stderr);
    try context.expect_result(remote, null);
}

test "integration v2 upload: pure v2 exchanges blocks and leaf proofs while receiving" {
    try run(.{});
}

test "integration v2 upload: hybrid exchanges blocks and leaf proofs while receiving" {
    try run(.{ .hybrid = true });
}

test "integration v2 upload: pure v2 resumes advertised verified pieces" {
    try run(.{ .mode = "resume" });
}

test "integration v2 upload: hybrid resumes advertised verified pieces" {
    try run(.{ .hybrid = true, .mode = "resume" });
}

test "integration v2 upload: modified verified disk fails before upload" {
    try run(.{ .mode = "corrupt" });
}

test "integration v2 upload: hybrid modified disk fails before upload" {
    try run(.{ .hybrid = true, .mode = "corrupt" });
}

test "integration v2 upload: correct SHA256 cannot bypass wrong hybrid SHA1" {
    try run(.{ .hybrid = true, .mode = "bad_sha1" });
}
