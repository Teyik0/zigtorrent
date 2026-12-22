const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const metadata = @import("metadata_peer.zig");
const tcp = @import("tcp_peer.zig");

const magnet = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567";

fn invalid_root(test_context: *context.Context, path: []const u8, expected: []const u8) !void {
    for ([_][]const u8{ "magnet-tls", "magnet-tls-resume" }) |command| {
        try context.expect_result(
            try test_context.invoke(&.{ command, magnet, "download", path }),
            expected,
        );
    }
    try context.expect_result(try test_context.invoke(&.{
        "seed-tls", "data.torrent", "127.0.0.1:0", "source", path,
    }), expected);
}

test "integration HTTPS CLI: malformed arguments are rejected before file access" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    for ([_][]const u8{ "magnet-tls", "magnet-tls-resume", "seed-tls" }) |command| {
        try context.expect_result(try test_context.invoke(&.{command}), "InvalidArguments");
        try context.expect_result(try test_context.invoke(&.{
            command, "a", "b", "c", "d", "e", "f", "g",
        }), "InvalidArguments");
    }
}

test "integration HTTPS CLI: missing empty malformed oversized and directory trust fail closed" {
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try invalid_root(&test_context, "missing.der", "FileNotFound");
    try test_context.write("root.der", "");
    try invalid_root(&test_context, "root.der", "InvalidCertificateEncoding");
    try test_context.write("root.der", "invalid");
    try invalid_root(&test_context, "root.der", "InvalidDer");
    const oversized: [256 * 1024 + 1]u8 = @splat(0);
    try test_context.write("root.der", &oversized);
    try invalid_root(&test_context, "root.der", "CertificateInputTooLarge");
    try test_context.directory.dir.createDir(testing_io, "root-directory", .default_dir);
    try invalid_root(&test_context, "root-directory", "IsDir");
}

fn root(test_context: *context.Context) !void {
    var buffer: [16384]u8 = undefined;
    const bytes = try Io.Dir.cwd().readFile(
        testing_io,
        "sdk/tests/fixtures/root.der",
        &buffer,
    );
    try test_context.write("root.der", bytes);
}

fn peer_run(test_context: *context.Context, server: *Io.net.Server, resume_existing: bool) !void {
    try metadata.serve(
        testing_io,
        server,
        .valid,
        test_context.data.info[0..test_context.data.info_len],
        null,
    );
    if (!resume_existing) try tcp.serve(testing_io, server, .valid, &test_context.data);
}

fn tracker(
    test_context: *context.Context,
    peer: Io.net.IpAddress,
    mode: []const u8,
) !std.process.Child {
    var script_buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try Io.Dir.cwd().realPathFile(
        testing_io,
        "sdk/tests/https_tracker_cli.ts",
        &script_buffer,
    );
    var hash: [40]u8 = undefined;
    const hash_text = try std.fmt.bufPrint(&hash, "{x}", .{test_context.data.info_hash});
    var port: [5]u8 = undefined;
    const port_text = try std.fmt.bufPrint(&port, "{d}", .{peer.getPort()});
    return std.process.spawn(testing_io, .{
        .argv = &.{
            "node", script_buffer[0..length], hash_text, port_text,
            mode,
        },
        .cwd = .{ .dir = test_context.directory.dir },
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
}

fn wait_tracker(child: *std.process.Child) !void {
    const term = try child.wait(testing_io);
    switch (term) {
        .exited => |code| try std.testing.expectEqual(@as(u8, 0), code),
        else => return error.UnexpectedTermination,
    }
}

const DownloadOptions = struct { resume_existing: bool = false, multiple_roots: bool = false };

fn multiple_roots(test_context: *context.Context) !void {
    var bytes: [16384]u8 = undefined;
    const unrelated = try Io.Dir.cwd().readFile(
        testing_io,
        "src/crypto/testing/public_roots/godaddy-g2.der",
        &bytes,
    );
    const matching = try Io.Dir.cwd().readFile(
        testing_io,
        "sdk/tests/fixtures/root.der",
        bytes[unrelated.len..],
    );
    try test_context.write("root.der", bytes[0 .. unrelated.len + matching.len]);
}

fn download(options: DownloadOptions) !void {
    const resume_existing = options.resume_existing;
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    if (options.multiple_roots) try multiple_roots(&test_context) else try root(&test_context);
    if (resume_existing) try test_context.write("download", &test_context.data.data);
    var peer = try (Io.net.IpAddress{ .ip4 = .loopback(0) }).listen(io, .{});
    defer peer.deinit(io);
    var serving = try io.concurrent(peer_run, .{ &test_context, &peer, resume_existing });
    defer _ = serving.cancel(io) catch {};
    var tracking = try tracker(
        &test_context,
        peer.socket.address,
        if (resume_existing) "resume" else "download",
    );
    defer tracking.kill(io);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&tracking, &ready);
    var uri_buffer: [1024]u8 = undefined;
    const uri = try std.fmt.bufPrint(
        &uri_buffer,
        "magnet:?xt=urn:btih:{x}&tr=https://{f}/announce?token=cli",
        .{ test_context.data.info_hash, address },
    );
    const command = if (resume_existing) "magnet-tls-resume" else "magnet-tls";
    const result = try test_context.invoke(&.{ command, uri, "download", "root.der", "5000" });
    context.expect_result(result, null) catch |err| {
        std.debug.print("HTTPS CLI stderr: {s}\n", .{result.stderr});
        return err;
    };
    try serving.await(io);
    try network.bounded(io, wait_tracker, .{&tracking}, 3000);
    try test_context.expect_file("download", &test_context.data.data);
    var events: [128]u8 = undefined;
    const actual = try test_context.directory.dir.readFile(io, "tracker.events", &events);
    const expected = if (resume_existing) "started\nstopped" else "started\ncompleted\nstopped";
    try std.testing.expectEqualStrings(expected, actual);
}

test "integration HTTPS CLI: real encrypted tracker downloads verifies flushes and announces" {
    try download(.{});
}

test "integration HTTPS CLI: encrypted tracker resume preserves verified existing bytes" {
    try download(.{ .resume_existing = true });
}

test "integration HTTPS CLI: unrelated root preceding matching authority allows encrypted tracker" {
    try download(.{ .multiple_roots = true });
}

fn wait_started(test_context: *context.Context) !void {
    const io = testing_io;
    var buffer: [128]u8 = undefined;
    for (0..1000) |_| {
        const bytes = test_context.directory.dir.readFile(
            io,
            "tracker.events",
            &buffer,
        ) catch |err| {
            if (err != error.FileNotFound) return err;
            try io.sleep(.fromMilliseconds(2), .awake);
            continue;
        };
        try std.testing.expectEqualStrings("started", bytes);
        return;
    }
    return error.TrackerAnnounceDeadline;
}

test "integration HTTPS CLI: seed advertises listener uploads and sends stopped over TLS" {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    try root(&test_context);
    try test_context.write("source", &test_context.data.data);
    var tracking = try tracker(&test_context, .{ .ip4 = .loopback(1) }, "seed");
    defer tracking.kill(io);
    var ready: [128]u8 = undefined;
    const tracker_address = try context.ready(&tracking, &ready);
    var url_buffer: [256]u8 = undefined;
    const url = try std.fmt.bufPrint(
        &url_buffer,
        "https://{f}/announce?token=cli",
        .{tracker_address},
    );
    var torrent_buffer: [1024]u8 = undefined;
    const torrent = try std.fmt.bufPrint(&torrent_buffer, "d8:announce{d}:{s}4:info{s}e", .{
        url.len, url, test_context.data.info[0..test_context.data.info_len],
    });
    try test_context.write("source.torrent", torrent);
    var seeding = try test_context.spawn(&.{
        "seed-tls", "source.torrent", "127.0.0.1:0", "source", "root.der", "5000",
    });
    defer seeding.kill(io);
    var seed_ready: [128]u8 = undefined;
    const address = try context.ready(&seeding, &seed_ready);
    try network.bounded(io, wait_started, .{&test_context}, 3000);
    var address_buffer: [128]u8 = undefined;
    const address_text = try std.fmt.bufPrint(&address_buffer, "{f}", .{address});
    const result = try test_context.invoke(&.{
        "fetch", "source.torrent", address_text, "download", context.transfer_ms,
    });
    try context.expect_result(result, null);
    try network.bounded(io, wait_tracker, .{&seeding}, 3000);
    try network.bounded(io, wait_tracker, .{&tracking}, 3000);
    try test_context.expect_file("download", &test_context.data.data);
    var events: [128]u8 = undefined;
    const actual = try test_context.directory.dir.readFile(io, "tracker.events", &events);
    try std.testing.expectEqualStrings("started\nstopped", actual);
}
