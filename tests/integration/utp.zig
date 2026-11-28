const std = @import("std");
const context = @import("context.zig");
const process = @import("process.zig");
const options = @import("integration_options");
const relay = @import("utp_relay.zig");

fn spawn(state: *context.Context) !std.process.Child {
    return std.process.spawn(std.testing.io, .{
        .argv = &.{ options.utp_reference, "seed", "data.torrent", "." },
        .cwd = .{ .dir = state.directory.dir },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });
}

fn cleanup(child: *std.process.Child) void {
    if (child.stdin) |input| {
        input.close(std.testing.io);
        child.stdin = null;
    }
    if (child.id != null) child.kill(std.testing.io);
}

fn stop(state: *context.Context, child: *std.process.Child) !u64 {
    try child.stdin.?.writeStreamingAll(std.testing.io, "stop\n");
    child.stdin.?.close(std.testing.io);
    child.stdin = null;
    const result = try process.finish(
        std.testing.io,
        child,
        3000,
        &state.stdout,
        &state.stderr,
    );
    try context.expect_result(result, null);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "\"utp_only\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stderr, "\"version\":\"2.1.2.") != null);
    const marker = "\"uploaded_bytes\":";
    const index = std.mem.indexOf(u8, result.stderr, marker) orelse return error.MissingStats;
    const remaining = result.stderr[index + marker.len ..];
    const length = std.mem.indexOfScalar(u8, remaining, '}') orelse return error.InvalidStats;
    const uploaded = try std.fmt.parseInt(u64, remaining[0..length], 10);
    if (uploaded != 0) {
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, "\"incoming_utp\":true") != null);
    }
    return uploaded;
}

fn run(resume_bytes: ?usize) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try state.write("data", &state.data.data);
    if (resume_bytes) |length| try state.write("download", state.data.data[0..length]);
    var reference = try spawn(&state);
    defer cleanup(&reference);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&reference, &ready);
    var endpoint: [64]u8 = undefined;
    const result = try state.invoke(&.{
        if (resume_bytes != null) "resume-utp" else "fetch-utp",
        "data.torrent",
        try std.fmt.bufPrint(&endpoint, "{f}", .{address}),
        "download",
        "7000",
    });
    if (result.stderr.len != 0) std.debug.print("uTP CLI: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
    try state.expect_file("download", &state.data.data);
    const uploaded = try stop(&state, &reference);
    const expected = state.data.data.len - (resume_bytes orelse 0);
    try std.testing.expect(uploaded >= expected);
}

test "integration utp: independent libtorrent uTP-only seeder downloads exact v1 bytes" {
    try run(null);
}

test "integration utp: independent uTP seeder resumes a verified first piece" {
    try run(32768);
}

test "integration utp: complete resume needs no data packets" {
    try run(40001);
}

test "integration utp: unavailable UDP endpoint times out without TCP fallback" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try state.write("data", &state.data.data);
    var reference = try spawn(&state);
    defer cleanup(&reference);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&reference, &ready);
    _ = try stop(&state, &reference);
    var endpoint: [64]u8 = undefined;
    const result = try state.invoke(&.{
        "fetch-utp",
        "data.torrent",
        try std.fmt.bufPrint(&endpoint, "{f}", .{address}),
        "download",
        "300",
    });
    try context.expect_result(result, "Timeout");
}

fn relayed(mode: relay.Mode) !void {
    const io = std.testing.io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try state.write("data", &state.data.data);
    var reference = try spawn(&state);
    defer cleanup(&reference);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&reference, &ready);
    var proxy = try relay.Relay.init(address, mode);
    defer proxy.socket.close(io);
    var worker = try io.concurrent(relay.Relay.serve, .{&proxy});
    defer _ = worker.cancel(io) catch {};
    var endpoint: [64]u8 = undefined;
    const result = try state.invoke(&.{
        "fetch-utp",
        "data.torrent",
        try std.fmt.bufPrint(&endpoint, "{f}", .{proxy.socket.address}),
        "download",
        "7000",
    });
    if (result.stderr.len != 0) std.debug.print("uTP relay CLI: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
    _ = worker.cancel(io) catch |err| switch (err) {
        error.Canceled => {},
        else => return err,
    };
    try state.expect_file("download", &state.data.data);
    try std.testing.expect(proxy.forwarded > 10);
    if (mode == .loss) {
        try std.testing.expectEqual(@as(usize, 1), proxy.dropped);
        try std.testing.expectEqual(@as(usize, 1), proxy.duplicated);
    } else try std.testing.expectEqual(@as(usize, 3), proxy.injected);
    _ = try stop(&state, &reference);
}

test "integration utp: libtorrent recovers a lost DATA packet and duplicate delivery" {
    try relayed(.loss);
}

test "integration utp: malformed wrong CID and spoofed datagrams do not abort download" {
    try relayed(.noise);
}

test "integration utp: independent libtorrent downloads from the Zig uTP seeder" {
    const io = std.testing.io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try state.write("data", &state.data.data);
    try state.directory.dir.createDir(io, "download", .default_dir);
    var seeder = try state.spawn(&.{ "seed-utp", "data.torrent", "127.0.0.1:0", "data", "7000" });
    defer cleanup(&seeder);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&seeder, &ready);
    var endpoint: [64]u8 = undefined;
    const result = try process.run(io, .{
        .argv = &.{
            options.utp_reference,
            "download",
            "data.torrent",
            "download",
            try std.fmt.bufPrint(&endpoint, "{f}", .{address}),
        },
        .cwd = .{ .dir = state.directory.dir },
        .timeout_ms = 9000,
    }, &state.stdout, &state.stderr);
    if (result.stderr.len != 0) std.debug.print("uTP reference: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
    try std.testing.expect(std.mem.indexOf(
        u8,
        result.stdout,
        "\"downloaded_bytes\":40001",
    ) != null);
    try state.expect_file("download/data", &state.data.data);
    const finished = try process.finish(io, &seeder, 3000, &state.stdout, &state.stderr);
    if (finished.stderr.len != 0) std.debug.print("uTP seed: {s}\n", .{finished.stderr});
    try context.expect_result(finished, null);
    try state.expect_file("data", &state.data.data);
}

fn start_download(
    state: *context.Context,
    directory: []const u8,
    endpoint: []const u8,
) !std.process.Child {
    return std.process.spawn(std.testing.io, .{
        .argv = &.{ options.utp_reference, "download", "data.torrent", directory, endpoint },
        .cwd = .{ .dir = state.directory.dir },
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
}

fn finish_download(state: *context.Context, child: *std.process.Child, length: usize) !void {
    const result = process.finish(
        std.testing.io,
        child,
        25000,
        &state.stdout,
        &state.stderr,
    ) catch |err| {
        std.debug.print("paired uTP finish failed: {s}\n", .{@errorName(err)});
        return err;
    };
    check_download(result, length) catch |err| {
        std.debug.print("paired uTP result term={any} stdout={s} stderr={s}\n", .{
            result.term, result.stdout, result.stderr,
        });
        return err;
    };
}

fn check_download(result: process.Result, length: usize) !void {
    try context.expect_result(result, null);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\"utp_only\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\"utp_drained\":true") != null);
    var marker: [80]u8 = undefined;
    const expected = try std.fmt.bufPrint(&marker, "\"downloaded_bytes\":{d}", .{length});
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, expected) != null);
}

fn expect_payload(state: *context.Context, path: []const u8, expected: []const u8) !void {
    const file = try state.directory.dir.openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    try std.testing.expectEqual(expected.len, (try file.stat(std.testing.io)).size);
    var bytes: [65536]u8 = undefined;
    var offset: usize = 0;
    while (offset < expected.len) {
        const block = bytes[0..@min(bytes.len, expected.len - offset)];
        try std.testing.expectEqual(block.len, try file.readPositionalAll(
            std.testing.io,
            block,
            offset,
        ));
        try std.testing.expectEqualSlices(u8, expected[offset..][0..block.len], block);
        offset += block.len;
    }
}

fn paired_reference(state: *context.Context, payload: []const u8) !void {
    const io = std.testing.io;
    try state.write("data", payload);
    try state.directory.dir.createDir(io, "first", .default_dir);
    try state.directory.dir.createDir(io, "second", .default_dir);
    var seeder = try state.spawn(&.{
        "seed-utp", "data.torrent", "127.0.0.1:0", "data", "30000", "2",
    });
    defer cleanup(&seeder);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&seeder, &ready);
    var first_proxy = try relay.Relay.init(address, .observe);
    defer first_proxy.socket.close(io);
    var first_route = try io.concurrent(relay.Relay.serve, .{&first_proxy});
    defer _ = first_route.cancel(io) catch {};
    var second_proxy = try relay.Relay.init(address, .observe);
    defer second_proxy.socket.close(io);
    var second_route = try io.concurrent(relay.Relay.serve, .{&second_proxy});
    defer _ = second_route.cancel(io) catch {};
    errdefer {
        _ = first_route.cancel(io) catch {};
        _ = second_route.cancel(io) catch {};
        first_proxy.report();
        second_proxy.report();
    }
    var first_buffer: [64]u8 = undefined;
    var second_buffer: [64]u8 = undefined;
    var first = try start_download(
        state,
        "first",
        try std.fmt.bufPrint(&first_buffer, "{f}", .{first_proxy.socket.address}),
    );
    defer cleanup(&first);
    var second = try start_download(
        state,
        "second",
        try std.fmt.bufPrint(&second_buffer, "{f}", .{second_proxy.socket.address}),
    );
    defer cleanup(&second);
    finish_download(state, &first, payload.len) catch |err| {
        std.debug.print("paired uTP first length={d} failed={s}\n", .{
            payload.len, @errorName(err),
        });
        return err;
    };
    finish_download(state, &second, payload.len) catch |err| {
        std.debug.print("paired uTP second length={d} failed={s}\n", .{
            payload.len, @errorName(err),
        });
        return err;
    };
    try expect_payload(state, "first/data", payload);
    try expect_payload(state, "second/data", payload);
    try expect_payload(state, "data", payload);
    const finished = process.finish(io, &seeder, 4000, &state.stdout, &state.stderr) catch |err| {
        std.debug.print("paired uTP seed finish length={d} failed={s}\n", .{
            payload.len, @errorName(err),
        });
        return err;
    };
    if (finished.stderr.len != 0) std.debug.print("paired uTP seed: {s}\n", .{finished.stderr});
    try context.expect_result(finished, null);
}

test "integration utp: two independent libtorrent peers download from one Zig UDP port" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try paired_reference(&state, &state.data.data);
}

fn large_metadata(state: *context.Context, payload: []const u8) !void {
    const piece_bytes = 4 * 1024 * 1024;
    var hashes: [40]u8 = undefined;
    std.crypto.hash.Sha1.hash(payload[0..piece_bytes], hashes[0..20], .{});
    std.crypto.hash.Sha1.hash(payload[piece_bytes..], hashes[20..40], .{});
    var bytes: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&bytes);
    try writer.print(
        "d4:infod6:lengthi{d}e4:name4:data12:piece lengthi{d}e6:pieces40:",
        .{ payload.len, piece_bytes },
    );
    try writer.writeAll(&hashes);
    try writer.writeAll("ee");
    try state.write("data.torrent", writer.buffered());
}

test "integration utp: two libtorrent peers verify independent large-piece staging" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const payload = try std.testing.allocator.alloc(u8, 4 * 1024 * 1024 + 123);
    defer std.testing.allocator.free(payload);
    for (payload, 0..) |*byte, index| byte.* = @intCast(index % 251);
    try large_metadata(&state, payload);
    try paired_reference(&state, payload);
}
