const std = @import("std");
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const v2 = @import("v2_transfer.zig");

fn script_path(buffer: []u8) ![]const u8 {
    const length = try Io.Dir.cwd().realPathFile(
        std.testing.io,
        "sdk/tests/hybrid_peer.ts",
        buffer,
    );
    return buffer[0..length];
}

fn spawn(test_context: *context.Context, mode: []const u8) !std.process.Child {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    return std.process.spawn(std.testing.io, .{
        .argv = &.{ "node", try script_path(&path), mode },
        .cwd = .{ .dir = test_context.directory.dir },
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
}

fn generate(test_context: *context.Context, mode: []const u8) !void {
    var child = try spawn(test_context, mode);
    const result = try process.finish(
        std.testing.io,
        &child,
        3000,
        &test_context.stdout,
        &test_context.stderr,
    );
    try context.expect_result(result, null);
}

const Topic = enum { none, dual, btih, btih_selected, btih_wrong_hash };

fn magnet(
    test_context: *context.Context,
    address: Io.net.IpAddress,
    buffer: []u8,
    topic: Topic,
) ![]const u8 {
    var hash1: [40]u8 = undefined;
    var hash2: [64]u8 = undefined;
    const first = try test_context.directory.dir.readFile(std.testing.io, "v1.hash", &hash1);
    if (topic == .btih_wrong_hash) {
        var digest: [20]u8 = undefined;
        _ = try std.fmt.hexToBytes(&digest, first);
        digest[19] +%= 1;
        return std.fmt.bufPrint(buffer, "magnet:?xt=urn:btih:{x}&x.pe={f}", .{ digest, address });
    }
    if (topic == .btih or topic == .btih_selected) {
        return std.fmt.bufPrint(buffer, "magnet:?xt=urn:btih:{s}&x.pe={f}{s}", .{
            first, address, if (topic == .btih_selected) "&so=0" else "",
        });
    }
    const second = try test_context.directory.dir.readFile(std.testing.io, "v2.hash", &hash2);
    return std.fmt.bufPrint(buffer, "magnet:?xt=urn:btmh:1220{s}&xt=urn:btih:{s}&x.pe={f}", .{
        second, first, address,
    });
}

fn compare(test_context: *context.Context) !void {
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name|
        try v2.compare_file(test_context, name);
    try std.testing.expectError(error.FileNotFound, test_context.directory.dir.openDir(
        std.testing.io,
        "download/.pad",
        .{},
    ));
}

const TransferOptions = struct {
    topic: Topic = .none,
    peer_mode: []const u8 = "valid",
    expected: ?[]const u8 = null,
    output_absent: bool = false,
};

fn transfer(options: TransferOptions) !void {
    const io = std.testing.io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    var child = try spawn(&test_context, options.peer_mode);
    defer child.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&child, &ready);
    var text: [256]u8 = undefined;
    const result = if (options.topic != .none)
        try test_context.invoke(&.{
            if (options.topic == .dual) "magnet-v2" else "magnet",
            try magnet(&test_context, address, &text, options.topic),
            "download",
            "5000",
        })
    else
        try test_context.invoke(&.{
            "fetch-v2", "hybrid.torrent", try std.fmt.bufPrint(&text, "{f}", .{address}),
            "download", "5000",
        });
    try context.expect_result(result, options.expected);
    if (options.expected == null) {
        if (options.topic == .btih_selected)
            try compare_selected(&test_context)
        else
            try compare(&test_context);
    } else if (options.output_absent) {
        try std.testing.expectError(error.FileNotFound, test_context.directory.dir.openDir(
            io,
            "download",
            .{},
        ));
    } else {
        const output = try test_context.directory.dir.openFile(io, "download/a", .{});
        defer output.close(io);
        try std.testing.expectEqual(@as(u64, 0), (try output.stat(io)).size);
    }
    const finished = try process.finish(
        io,
        &child,
        3000,
        &test_context.stdout,
        &test_context.stderr,
    );
    try context.expect_result(finished, null);
}

fn compare_selected(test_context: *context.Context) !void {
    try v2.compare_file(test_context, "a");
    for ([_][]const u8{
        "download/nested/c", "download/nested/empty", "download/.zigtorrent.parts",
    }) |path| {
        try std.testing.expectError(
            error.FileNotFound,
            test_context.directory.dir.access(std.testing.io, path, .{}),
        );
    }
}

test "integration v2 hybrid: complete metadata verifies both hashes without physical padding" {
    try transfer(.{});
}

test "integration v2 hybrid: dual magnet resolves metadata layers and data" {
    try transfer(.{ .topic = .dual, .peer_mode = "magnet_valid" });
}

test "integration v2 hybrid: malformed padding fails before storage or peer access" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try generate(&test_context, "bad_pad");
    try context.expect_result(try test_context.invoke(&.{
        "fetch-v2", "hybrid.torrent", "127.0.0.1:1", "download", "1000",
    }), "HybridMismatch");
    try std.testing.expectError(error.FileNotFound, test_context.directory.dir.openDir(
        std.testing.io,
        "download",
        .{},
    ));
}

fn seed_transfer(topic: Topic) !void {
    const io = std.testing.io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try generate(&test_context, "fixture");
    var server = try test_context.spawn(&.{
        "seed-v2", "hybrid.torrent", "127.0.0.1:0", "expected", "7000", "3",
    });
    defer server.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&server, &ready);
    var uri: [256]u8 = undefined;
    try context.expect_result(try test_context.invoke(&.{
        if (topic == .dual) "magnet-v2" else "magnet",
        try magnet(&test_context, address, &uri, topic),
        "download",
        "5000",
    }), null);
    try compare(&test_context);
    const result = try process.finish(
        io,
        &server,
        8000,
        &test_context.stdout,
        &test_context.stderr,
    );
    try context.expect_result(result, null);
}

test "integration v2 hybrid: complete metadata falls back to a SHA1-only data peer" {
    try transfer(.{ .peer_mode = "v1_only" });
}

test "integration v2 hybrid: SHA1-only transfer still rejects an inconsistent piece hash" {
    try transfer(.{ .peer_mode = "wrong_sha1_v1", .expected = "HybridInconsistent" });
}

test "integration v2 hybrid: Zig seeding supplies a complete dual magnet" {
    try seed_transfer(.dual);
}

test "integration v2 hybrid: BTIH metadata resolves authenticated layers and data" {
    try transfer(.{ .topic = .btih, .peer_mode = "btih_valid" });
}

test "integration v2 hybrid: Zig seeding supplies a BTIH-only hybrid magnet" {
    try seed_transfer(.btih);
}

test "integration v2 hybrid: BTIH rejects wrong raw metadata before storage" {
    try transfer(.{
        .topic = .btih_wrong_hash,
        .peer_mode = "btih_wrong_hash",
        .expected = "HashMismatch",
        .output_absent = true,
    });
}

test "integration v2 hybrid: missing v2 layers never become trusted data" {
    try transfer(.{
        .topic = .btih,
        .peer_mode = "btih_no_layers",
        .expected = "HashRequestRejected",
        .output_absent = true,
    });
}

test "integration v2 hybrid: BTIH selects real file zero without padding or other files" {
    try transfer(.{
        .topic = .btih_selected,
        .peer_mode = "btih_selected",
    });
}

fn lower_hash_command(
    test_context: *context.Context,
    script_name: []const u8,
    args: []const []const u8,
) !process.Result {
    if (args.len > 6) return error.TooManyArguments;
    var script_relative: [128]u8 = undefined;
    const relative = try std.fmt.bufPrint(&script_relative, "sdk/tests/{s}", .{script_name});
    var script: [std.fs.max_path_bytes]u8 = undefined;
    const length = try Io.Dir.cwd().realPathFile(std.testing.io, relative, &script);
    var argv: [8][]const u8 = undefined;
    argv[0] = "node";
    argv[1] = script[0..length];
    @memcpy(argv[2..][0..args.len], args);
    return process.run(std.testing.io, .{
        .argv = argv[0 .. args.len + 2],
        .cwd = .{ .dir = test_context.directory.dir },
        .timeout_ms = 6000,
    }, &test_context.stdout, &test_context.stderr);
}

fn lower_hash_corrupt(test_context: *context.Context) !void {
    const io = std.testing.io;
    const file = try test_context.directory.dir.openFile(
        io,
        "expected/a",
        .{ .mode = .read_write },
    );
    defer file.close(io);
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 1), try file.readPositionalAll(io, &byte, 0));
    byte[0] ^= 1;
    try file.writePositionalAll(io, &byte, 0);
}

const LowerHashesOptions = struct { hybrid: bool = false, corrupt: bool = false };

fn lower_hashes(options: LowerHashesOptions) !void {
    const io = std.testing.io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const fixture_script = if (options.hybrid) "hybrid_peer.ts" else "v2_peer.ts";
    const fixture_mode = if (options.hybrid) "fixture" else "proof_fixture";
    try context.expect_result(try lower_hash_command(
        &test_context,
        fixture_script,
        &.{fixture_mode},
    ), null);
    var server = try test_context.spawn(&.{
        "seed-v2",     if (options.hybrid) "hybrid.torrent" else "v2.torrent",
        "127.0.0.1:0", "expected",
        "7000",        "1",
    });
    defer server.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&server, &ready);
    if (options.corrupt) try lower_hash_corrupt(&test_context);
    var peer_address: [128]u8 = undefined;
    const client = try lower_hash_command(&test_context, "lower_hash_client.ts", &.{
        try std.fmt.bufPrint(&peer_address, "{f}", .{address}),
        ".",
        if (options.corrupt) "corrupt" else "proofs",
    });
    try context.expect_result(client, null);
    const finished = try process.finish(
        io,
        &server,
        5000,
        &test_context.stdout,
        &test_context.stderr,
    );
    try context.expect_result(finished, if (options.corrupt) "HashMismatch" else null);
}

test "integration v2 lower hashes: pure v2 serves base zero offsets proofs and short tail" {
    try lower_hashes(.{});
}

test "integration v2 lower hashes: hybrid serves base zero offsets proofs and short tail" {
    try lower_hashes(.{ .hybrid = true });
}

test "integration v2 lower hashes: pure v2 corruption after listen closes without hashes" {
    try lower_hashes(.{ .corrupt = true });
}

test "integration v2 lower hashes: hybrid corruption after listen closes without hashes" {
    try lower_hashes(.{ .hybrid = true, .corrupt = true });
}
