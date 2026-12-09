const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const transfer = @import("v2_transfer.zig");

const Route = enum { btmh, dual, btih };
const Options = struct {
    route: Route,
    hybrid: bool = false,
    real_indices: []const u8 = "1",
    uri_indices: []const u8 = "1",
    selected: u3 = 2,
    expected: ?[]const u8 = null,
};

fn spawn(state: *context.Context, options: Options) !std.process.Child {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const length = try Io.Dir.cwd().realPathFile(
        testing_io,
        "sdk/tests/v2_selection_peer.ts",
        &path,
    );
    return std.process.spawn(testing_io, .{
        .argv = &.{
            "node",
            path[0..length],
            "serve",
            if (options.hybrid) "hybrid" else "pure",
            options.real_indices,
            @tagName(options.route),
        },
        .cwd = .{ .dir = state.directory.dir },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });
}

fn magnet(
    state: *context.Context,
    address: Io.net.IpAddress,
    options: Options,
    output: []u8,
) ![]const u8 {
    var hash1: [40]u8 = undefined;
    var hash2: [64]u8 = undefined;
    const first = try state.directory.dir.readFile(testing_io, "v1.hash", &hash1);
    const second = try state.directory.dir.readFile(testing_io, "v2.hash", &hash2);
    if (options.route == .btih) {
        return std.fmt.bufPrint(output, "magnet:?xt=urn:btih:{s}&x.pe={f}&so={s}", .{
            first, address, options.uri_indices,
        });
    }
    if (options.route == .dual) {
        const format = "magnet:?xt=urn:btmh:1220{s}&xt=urn:btih:{s}" ++ "&x.pe={f}&so={s}";
        return std.fmt.bufPrint(output, format, .{
            second, first, address, options.uri_indices,
        });
    }
    return std.fmt.bufPrint(output, "magnet:?xt=urn:btmh:1220{s}&x.pe={f}&so={s}", .{
        second, address, options.uri_indices,
    });
}

fn check_files(state: *context.Context, selected: u3) !void {
    const io = testing_io;
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }, 0..) |name, index| {
        const bit = @as(u3, 1) << @as(u2, @intCast(index));
        if (selected & bit != 0) {
            try transfer.compare_file(state, name);
        } else {
            var path: [128]u8 = undefined;
            try std.testing.expectError(error.FileNotFound, state.directory.dir.openFile(
                io,
                try std.fmt.bufPrint(&path, "download/{s}", .{name}),
                .{},
            ));
        }
    }
    try std.testing.expectError(error.FileNotFound, state.directory.dir.openDir(
        io,
        "download/.pad",
        .{},
    ));
    var root = try state.directory.dir.openDir(io, "download", .{ .iterate = true });
    defer root.close(io);
    var iterator = root.iterate();
    while (try iterator.next(io)) |entry| {
        try std.testing.expect(std.mem.eql(u8, entry.name, "a") or
            std.mem.eql(u8, entry.name, "nested"));
    }
}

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
    var peer = try spawn(&state, options);
    defer close_peer(&peer);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&peer, &ready);
    var uri: [512]u8 = undefined;
    const result = try state.invoke(&.{
        if (options.route == .btih) "magnet" else "magnet-v2",
        try magnet(&state, address, options, &uri),
        "download",
        "7000",
    });
    try context.expect_result(result, options.expected);
    if (options.expected != null) {
        try std.testing.expectError(error.FileNotFound, state.directory.dir.openDir(
            io,
            "download",
            .{},
        ));
    } else {
        try check_files(&state, options.selected);
    }
    if (options.selected == 0 or options.selected == 4 or options.expected != null) {
        try peer.stdin.?.writeStreamingAll(io, "stop\n");
    }
    const finished = try process.finish(io, &peer, 3000, &state.stdout, &state.stderr);
    try context.expect_result(finished, null);
    var stats: [4096]u8 = undefined;
    const recorded = try state.directory.dir.readFile(io, "peer.stats", &stats);
    if (options.expected != null) {
        try std.testing.expect(std.mem.indexOf(u8, recorded, "\"hash_queries\":0") != null);
        try std.testing.expect(std.mem.indexOf(u8, recorded, "\"connections\":1") != null);
    }
    if (options.selected == 0 or options.selected == 4 or options.expected != null) {
        try std.testing.expect(std.mem.indexOf(u8, recorded, "\"requests\":[]") != null);
        try std.testing.expect(std.mem.indexOf(u8, recorded, "\"initial\":[]") != null);
    }
}

test "integration v2 selection: btmh selects only the second real file" {
    try run(.{ .route = .btmh });
}

test "integration v2 selection: dual hybrid translates v1 file indices across padding" {
    try run(.{ .route = .dual, .hybrid = true, .uri_indices = "2" });
}

test "integration v2 selection: btih hybrid translates v1 file indices across padding" {
    try run(.{ .route = .btih, .hybrid = true, .uri_indices = "2" });
}

test "integration v2 selection: btmh supports an empty file without a data connection" {
    try run(.{ .route = .btmh, .real_indices = "2", .uri_indices = "2", .selected = 4 });
}

test "integration v2 selection: hybrid empty file uses its v1 index" {
    try run(.{
        .route = .dual,
        .hybrid = true,
        .real_indices = "2",
        .uri_indices = "3",
        .selected = 4,
    });
}

test "integration v2 selection: padding only never selects a real file" {
    try run(.{ .route = .btih, .hybrid = true, .real_indices = "none", .selected = 0 });
}

test "integration v2 selection: hybrid comma list selects a and empty without c" {
    try run(.{
        .route = .btih,
        .hybrid = true,
        .real_indices = "0,2",
        .uri_indices = "0,3",
        .selected = 5,
    });
}

test "integration v2 selection: invalid v2 index fails before output and layers" {
    try run(.{
        .route = .btmh,
        .real_indices = "3",
        .uri_indices = "3",
        .selected = 0,
        .expected = "InvalidFileIndex",
    });
}

test "integration v2 selection: invalid hybrid v1 index fails before output and layers" {
    try run(.{
        .route = .btih,
        .hybrid = true,
        .real_indices = "3",
        .uri_indices = "4",
        .selected = 0,
        .expected = "InvalidFileIndex",
    });
}
