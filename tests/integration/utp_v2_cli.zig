const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const options = @import("integration_options");

const names = [_][]const u8{ "a", "nested/c", "nested/empty" };
const Topic = enum { btmh, dual, btih };

fn cleanup(child: *std.process.Child) void {
    if (child.id != null) child.kill(testing_io);
}

fn fixture(state: *context.Context, hybrid: bool) !void {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try Io.Dir.cwd().realPathFile(
        testing_io,
        if (hybrid) "sdk/tests/hybrid_peer.ts" else "sdk/tests/v2_peer.ts",
        &buffer,
    );
    const result = try process.run(testing_io, .{
        .argv = &.{ "node", buffer[0..length], "fixture" },
        .cwd = .{ .dir = state.directory.dir },
    }, &state.stdout, &state.stderr);
    try context.expect_result(result, null);
}

fn source(state: *context.Context, count: []const u8) !std.process.Child {
    return state.spawn(&.{
        "seed-v2",
        "v2.torrent",
        "127.0.0.1:0",
        "expected",
        "7000",
        count,
        "--transport=utp",
    });
}

fn finish(state: *context.Context, child: *std.process.Child) !void {
    const result = try process.finish(testing_io, child, 4000, &state.stdout, &state.stderr);
    if (result.term != .exited or result.term.exited != 0)
        std.debug.print("uTP v2 CLI child: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
}

fn absent(state: *context.Context, path: []const u8) !void {
    try std.testing.expectError(
        error.FileNotFound,
        state.directory.dir.access(testing_io, path, .{}),
    );
}

fn compare_file(state: *context.Context, root: []const u8, name: []const u8) !void {
    const io = testing_io;
    var source_path: [256]u8 = undefined;
    var output_path: [256]u8 = undefined;
    const expected = try state.directory.dir.openFile(
        io,
        try std.fmt.bufPrint(&source_path, "expected/{s}", .{name}),
        .{},
    );
    defer expected.close(io);
    const actual = try state.directory.dir.openFile(
        io,
        try std.fmt.bufPrint(&output_path, "{s}/{s}", .{ root, name }),
        .{},
    );
    defer actual.close(io);
    const size = (try expected.stat(io)).size;
    try std.testing.expectEqual(size, (try actual.stat(io)).size);
    var source_bytes: [16384]u8 = undefined;
    var output_bytes: [16384]u8 = undefined;
    var offset: u64 = 0;
    while (offset < size) {
        const length: usize = @intCast(@min(source_bytes.len, size - offset));
        try std.testing.expectEqual(
            length,
            try expected.readPositionalAll(io, source_bytes[0..length], offset),
        );
        try std.testing.expectEqual(
            length,
            try actual.readPositionalAll(io, output_bytes[0..length], offset),
        );
        try std.testing.expectEqualSlices(u8, source_bytes[0..length], output_bytes[0..length]);
        offset += length;
    }
}

fn compare(state: *context.Context, root: []const u8) !void {
    for (names) |name| try compare_file(state, root, name);
    var padding: [256]u8 = undefined;
    try absent(state, try std.fmt.bufPrint(&padding, "{s}/.pad", .{root}));
}

fn endpoint(address: Io.net.IpAddress, buffer: []u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{f}", .{address});
}

fn digest(state: *context.Context, legacy: bool, buffer: []u8) ![]const u8 {
    return state.directory.dir.readFile(
        testing_io,
        if (legacy) "v1.hash" else "v2.hash",
        buffer,
    );
}

fn transfer(state: *context.Context, resume_existing: bool, path: []const u8) !void {
    var server = try source(state, "1");
    defer cleanup(&server);
    var ready: [128]u8 = undefined;
    var peer: [64]u8 = undefined;
    const address = try context.ready(&server, &ready);
    try context.expect_result(try state.invoke(&.{
        if (resume_existing) "resume-v2" else "fetch-v2", "v2.torrent",
        try endpoint(address, &peer),                     path,
        context.transfer_ms,                              "--transport=utp",
    }), null);
    try compare(state, path);
    try finish(state, &server);
}

fn repair(state: *context.Context) !void {
    var bytes: [65536]u8 = undefined;
    const content = try state.directory.dir.readFile(testing_io, "download/a", &bytes);
    bytes[0] +%= 1;
    try state.write("download/a", content);
    try transfer(state, true, "download");
    try context.expect_result(try state.invoke(&.{
        "resume-v2",
        "v2.torrent",
        "127.0.0.1:1",
        "download",
        "1000",
        "--transport=utp",
    }), null);
    try compare(state, "download");
}

fn direct(hybrid: bool) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, hybrid);
    try transfer(&state, false, "download");
    try repair(&state);
}

test "integration utp v2 cli: pure fetch repairs corrupt resume and completes offline" {
    try direct(false);
}

test "integration utp v2 cli: hybrid fetch repairs corrupt resume without physical padding" {
    try direct(true);
}

fn metadata(
    state: *context.Context,
    hash: []const u8,
    address: []const u8,
    legacy: bool,
    path: []const u8,
    expected: ?[]const u8,
) !void {
    try context.expect_result(try state.invoke(&.{
        if (legacy) "metadata" else "metadata-v2", hash,              address, path,
        context.transfer_ms,                       "--transport=utp",
    }), expected);
}

fn metadata_transfer(hybrid: bool) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, hybrid);
    var server = try source(&state, if (hybrid) "3" else "2");
    defer cleanup(&server);
    var ready: [128]u8 = undefined;
    var peer: [64]u8 = undefined;
    const address = try endpoint(try context.ready(&server, &ready), &peer);
    var hash: [64]u8 = undefined;
    const text = try digest(&state, false, &hash);
    try metadata(&state, text, address, false, "info", null);
    var expected: [4096]u8 = undefined;
    const raw = try state.directory.dir.readFile(testing_io, "expected.info", &expected);
    try state.expect_file("info", raw);
    var actual_hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(raw, &actual_hash, .{});
    var decoded: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&decoded, text);
    try std.testing.expectEqualSlices(u8, &decoded, &actual_hash);
    try metadata(&state, text, address, false, "info", "PathAlreadyExists");
    try state.expect_file("info", raw);
    if (hybrid) {
        var legacy: [40]u8 = undefined;
        try metadata(&state, try digest(&state, true, &legacy), address, true, "legacy-info", null);
        try state.expect_file("legacy-info", raw);
    }
    try finish(&state, &server);
}

test "integration utp v2 cli: authenticated raw metadata and exclusive output pure and hybrid" {
    try metadata_transfer(false);
    try metadata_transfer(true);
}

fn uri(state: *context.Context, address: []const u8, topic: Topic, buffer: []u8) ![]const u8 {
    var first: [40]u8 = undefined;
    var second: [64]u8 = undefined;
    if (topic == .btih) return std.fmt.bufPrint(
        buffer,
        "magnet:?xt=urn:btih:{s}&x.pe={s}",
        .{ try digest(state, true, &first), address },
    );
    const v2 = try digest(state, false, &second);
    if (topic == .btmh) return std.fmt.bufPrint(
        buffer,
        "magnet:?xt=urn:btmh:1220{s}&x.pe={s}",
        .{ v2, address },
    );
    return std.fmt.bufPrint(buffer, "magnet:?xt=urn:btmh:1220{s}&xt=urn:btih:{s}&x.pe={s}", .{
        v2, try digest(state, true, &first), address,
    });
}

fn magnet_transfer(hybrid: bool, topic: Topic) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, hybrid);
    var server = try source(&state, "3");
    defer cleanup(&server);
    var ready: [128]u8 = undefined;
    var peer: [64]u8 = undefined;
    var text: [512]u8 = undefined;
    const address = try endpoint(try context.ready(&server, &ready), &peer);
    const command = if (topic == .btih) "magnet" else "magnet-v2";
    const magnet = try uri(&state, address, topic, &text);
    try context.expect_result(try state.invoke(&.{
        command,
        magnet,
        "download",
        context.transfer_ms,
        "--transport=utp",
    }), null);
    try compare(&state, "download");
    try finish(&state, &server);
    try magnet_resume(&state, topic);
}

fn magnet_resume(state: *context.Context, topic: Topic) !void {
    var server = try source(state, "2");
    defer cleanup(&server);
    var ready: [128]u8 = undefined;
    var peer: [64]u8 = undefined;
    var text: [512]u8 = undefined;
    const address = try endpoint(try context.ready(&server, &ready), &peer);
    const magnet = try uri(state, address, topic, &text);
    try context.expect_result(try state.invoke(&.{
        if (topic == .btih) "magnet-resume" else "magnet-v2-resume", magnet,
        "download",                                                  context.transfer_ms,
        "--transport=utp",
    }), null);
    try compare(state, "download");
    try finish(state, &server);
}

test "integration utp v2 cli: btmh dual and BTIH hybrid metadata layers and payload use UDP" {
    try magnet_transfer(false, .btmh);
    try magnet_transfer(true, .dual);
    try magnet_transfer(true, .btih);
}

fn rejected(state: *context.Context, args: []const []const u8, expected: []const u8) !void {
    try context.expect_result(try state.invoke(args), expected);
    try absent(state, "download");
    try absent(state, "info");
}

test "integration utp v2 cli: invalid duplicate misplaced and unsupported flags fail closed" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, false);
    const cases = [_][]const []const u8{
        &.{ "fetch-v2", "v2.torrent", "127.0.0.1:1", "download", "--transport=udp" },
        &.{ "fetch-v2", "v2.torrent", "127.0.0.1:1", "download", "--transport" },
        &.{
            "fetch-v2",
            "v2.torrent",
            "127.0.0.1:1",
            "download",
            "--transport=utp",
            "--transport=tcp",
        },
        &.{ "fetch-v2", "v2.torrent", "127.0.0.1:1", "download", "--transport=utp", "1000" },
        &.{
            "fetch-v2",
            "v2.torrent",
            "127.0.0.1:1",
            "download",
            "1000",
            "--transport=utp",
            "--transport=utp",
        },
    };
    for (cases) |args| try rejected(&state, args, "InvalidTransportOption");
    try rejected(&state, &.{
        "get",
        "data.torrent",
        "127.0.0.1:1",
        "download",
        "--transport=utp",
    }, "UnsupportedTransport");
    try rejected(&state, &.{
        "fetch-utp",
        "data.torrent",
        "127.0.0.1:1",
        "download",
        "--transport=tcp",
    }, "UnsupportedTransport");
}

test "integration utp v2 cli: mandatory flag-looking output path remains literal" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, false);
    try transfer(&state, false, "--transport=utp");
}

test "integration utp v2 cli: unsafe IPv6 fails before output and seed zero remains invalid" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, false);
    try rejected(&state, &.{
        "fetch-v2",
        "v2.torrent",
        "[fe80::1]:1",
        "download",
        "--transport=utp",
    }, "ScopedAddressUnsupported");
    var hash: [64]u8 = undefined;
    try rejected(&state, &.{
        "metadata-v2",
        try digest(&state, false, &hash),
        "[::ffff:127.0.0.1]:1",
        "info",
        "--transport=utp",
    }, "UnsupportedPeerAddress");
    for ([_][]const u8{ "seed-v2", "seed-v2-trackers" }) |command| {
        try rejected(&state, &.{
            command,
            "missing",
            "127.0.0.1:0",
            "missing",
            "1000",
            "0",
            "--transport=utp",
        }, "InvalidConnectionLimit");
    }
}

test "integration utp v2 cli: corrupt source fails authentication before listening" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, true);
    var bytes: [65536]u8 = undefined;
    const payload = try state.directory.dir.readFile(testing_io, "expected/a", &bytes);
    bytes[0] +%= 1;
    try state.write("expected/a", payload);
    const result = try state.invoke(&.{
        "seed-v2",
        "v2.torrent",
        "127.0.0.1:0",
        "expected",
        "1000",
        "1",
        "--transport=utp",
    });
    try context.expect_result(result, "HashMismatch");
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "listening:") == null);
    var actual: [65536]u8 = undefined;
    try std.testing.expectEqualSlices(
        u8,
        payload,
        try state.directory.dir.readFile(testing_io, "expected/a", &actual),
    );
}

fn reference_transfer(hybrid: bool) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, hybrid);
    try state.directory.dir.createDir(testing_io, "reference", .default_dir);
    var server = try source(&state, "1");
    defer cleanup(&server);
    var ready: [128]u8 = undefined;
    var peer: [64]u8 = undefined;
    const address = try endpoint(try context.ready(&server, &ready), &peer);
    const result = try process.run(testing_io, .{
        .argv = &.{ options.utp_reference, "download", "v2.torrent", "reference", address },
        .cwd = .{ .dir = state.directory.dir },
        .timeout_ms = 25000,
    }, &state.stdout, &state.stderr);
    if (result.stderr.len != 0) std.debug.print("uTP v2 CLI reference: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\"utp_only\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\"utp_drained\":true") != null);
    try compare(&state, if (hybrid) "reference/hybrid" else "reference/v2");
    try finish(&state, &server);
}

test "integration utp v2 cli: independent libtorrent downloads pure and hybrid UDP seeds" {
    if (options.utp_reference.len == 0) return error.SkipZigTest;
    try reference_transfer(false);
    try reference_transfer(true);
}

const Copy = struct { source: []const u8, output: []const u8 };

fn copy_file(state: *context.Context, paths: Copy) !void {
    const io = testing_io;
    const input = try state.directory.dir.openFile(io, paths.source, .{});
    defer input.close(io);
    const output = try state.directory.dir.createFile(io, paths.output, .{ .exclusive = true });
    defer output.close(io);
    const size = (try input.stat(io)).size;
    var bytes: [16384]u8 = undefined;
    var offset: u64 = 0;
    while (offset < size) {
        const length: usize = @intCast(@min(bytes.len, size - offset));
        try std.testing.expectEqual(
            length,
            try input.readPositionalAll(io, bytes[0..length], offset),
        );
        try output.writePositionalAll(io, bytes[0..length], offset);
        offset += length;
    }
}

fn reference_source_files(state: *context.Context, hybrid: bool) !void {
    var source_path: [128]u8 = undefined;
    var target_path: [128]u8 = undefined;
    const root = if (hybrid) "hybrid" else "v2";
    try state.directory.dir.createDirPath(
        testing_io,
        try std.fmt.bufPrint(&target_path, "{s}/nested", .{root}),
    );
    for (names) |name| try copy_file(state, .{
        .source = try std.fmt.bufPrint(&source_path, "expected/{s}", .{name}),
        .output = try std.fmt.bufPrint(&target_path, "{s}/{s}", .{ root, name }),
    });
}

fn reference_stopped(state: *context.Context, server: *std.process.Child) !void {
    const io = testing_io;
    try server.stdin.?.writeStreamingAll(io, "stop\n");
    server.stdin.?.close(io);
    server.stdin = null;
    const result = try process.finish(io, server, 4000, &state.stdout, &state.stderr);
    if (result.term != .exited or result.term.exited != 0)
        std.debug.print("uTP v2 CLI reference seed: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
    for ([_][]const u8{
        "\"version\":\"2.1.2.0\"", "\"utp_only\":true", "\"incoming_utp\":true",
    }) |marker| try std.testing.expect(std.mem.indexOf(u8, result.stderr, marker) != null);
    const marker = "\"uploaded_bytes\":";
    const index = std.mem.indexOf(u8, result.stderr, marker) orelse return error.MissingStats;
    const remaining = result.stderr[index + marker.len ..];
    const end = std.mem.indexOfScalar(u8, remaining, '}') orelse return error.InvalidStats;
    try std.testing.expect(try std.fmt.parseInt(u64, remaining[0..end], 10) >= 72770);
}

fn from_reference(hybrid: bool) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, hybrid);
    try reference_source_files(&state, hybrid);
    var server = try std.process.spawn(testing_io, .{
        .argv = &.{ options.utp_reference, "seed", "v2.torrent", "." },
        .cwd = .{ .dir = state.directory.dir },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer {
        if (server.stdin) |input| input.close(testing_io);
        cleanup(&server);
    }
    var ready: [128]u8 = undefined;
    var peer: [64]u8 = undefined;
    const address = try endpoint(try context.ready(&server, &ready), &peer);
    try context.expect_result(try state.invoke(&.{
        "fetch-v2",
        "v2.torrent",
        address,
        "download",
        context.transfer_ms,
        "--transport=utp",
    }), null);
    try compare(&state, "download");
    try reference_stopped(&state, &server);
}

test "integration utp v2 cli: pure and hybrid fetch from independent UDP-only libtorrent" {
    if (options.utp_reference.len == 0) return error.SkipZigTest;
    try from_reference(false);
    try from_reference(true);
}

test "integration utp v2 cli: explicit TCP suffix preserves native TCP transfer" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, false);
    var server = try state.spawn(&.{
        "seed-v2",
        "v2.torrent",
        "127.0.0.1:0",
        "expected",
        "7000",
        "1",
        "--transport=tcp",
    });
    defer cleanup(&server);
    var ready: [128]u8 = undefined;
    var peer: [64]u8 = undefined;
    const address = try endpoint(try context.ready(&server, &ready), &peer);
    try context.expect_result(try state.invoke(&.{
        "fetch-v2",
        "v2.torrent",
        address,
        "download",
        context.transfer_ms,
        "--transport=tcp",
    }), null);
    try compare(&state, "download");
    try finish(&state, &server);
}
