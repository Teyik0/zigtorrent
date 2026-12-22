const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const process = @import("process.zig");
const network = @import("network.zig");
const options = @import("integration_options");

fn cleanup(child: *std.process.Child) void {
    if (child.id != null) child.kill(testing_io);
}

fn finish(state: *context.Context, child: *std.process.Child) !void {
    const result = try process.finish(testing_io, child, 4000, &state.stdout, &state.stderr);
    if (result.term != .exited or result.term.exited != 0)
        std.debug.print("IPv6 uTP child: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
}

fn fixture(state: *context.Context, hybrid: bool) !void {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const script = if (hybrid) "sdk/tests/hybrid_peer.ts" else "sdk/tests/v2_peer.ts";
    const length = try Io.Dir.cwd().realPathFile(testing_io, script, &path);
    const result = try process.run(testing_io, .{
        .argv = &.{ "node", path[0..length], "fixture" },
        .cwd = .{ .dir = state.directory.dir },
    }, &state.stdout, &state.stderr);
    try context.expect_result(result, null);
}

fn source(state: *context.Context, v2: bool, count: []const u8) !std.process.Child {
    if (v2) return state.spawn(&.{
        "seed-v2", "v2.torrent", "[::1]:0", "expected", "7000", count, "--transport=utp",
    });
    return state.spawn(&.{ "seed-utp", "data.torrent", "[::1]:0", "data", "7000", count });
}

fn endpoint(server: *std.process.Child, buffer: []u8) ![]const u8 {
    var ready: [128]u8 = undefined;
    const address = try context.ready(server, &ready);
    try std.testing.expect(address == .ip6);
    return std.fmt.bufPrint(buffer, "{f}", .{address});
}

fn compare_file(state: *context.Context, expected: []const u8, actual: []const u8) !void {
    const io = testing_io;
    const first = try state.directory.dir.openFile(io, expected, .{});
    defer first.close(io);
    const second = try state.directory.dir.openFile(io, actual, .{});
    defer second.close(io);
    const size = (try first.stat(io)).size;
    try std.testing.expectEqual(size, (try second.stat(io)).size);
    var before: [16384]u8 = undefined;
    var after: [16384]u8 = undefined;
    var offset: u64 = 0;
    while (offset < size) {
        const length: usize = @intCast(@min(before.len, size - offset));
        try std.testing.expectEqual(
            length,
            try first.readPositionalAll(io, before[0..length], offset),
        );
        try std.testing.expectEqual(
            length,
            try second.readPositionalAll(io, after[0..length], offset),
        );
        try std.testing.expectEqualSlices(u8, before[0..length], after[0..length]);
        offset += length;
    }
}

fn compare(state: *context.Context) !void {
    return compare_at(state, "download");
}

fn compare_at(state: *context.Context, root: []const u8) !void {
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name| {
        var before: [128]u8 = undefined;
        var after: [128]u8 = undefined;
        try compare_file(
            state,
            try std.fmt.bufPrint(&before, "expected/{s}", .{name}),
            try std.fmt.bufPrint(&after, "{s}/{s}", .{ root, name }),
        );
    }
    var padding: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&padding, "{s}/.pad", .{root});
    try std.testing.expectError(
        error.FileNotFound,
        state.directory.dir.access(testing_io, path, .{}),
    );
}

fn corrupt(state: *context.Context, path: []const u8) !void {
    var bytes: [65536]u8 = undefined;
    const content = try state.directory.dir.readFile(testing_io, path, &bytes);
    bytes[0] +%= 1;
    try state.write(path, content);
}

fn v1_transfer(state: *context.Context, resume_existing: bool) !void {
    var server = try source(state, false, "1");
    defer cleanup(&server);
    var peer: [96]u8 = undefined;
    try context.expect_result(try state.invoke(&.{
        if (resume_existing) "resume-utp" else "fetch-utp", "data.torrent",
        try endpoint(&server, &peer),                       "download",
        context.transfer_ms,
    }), null);
    try state.expect_file("download", &state.data.data);
    try finish(state, &server);
}

test "integration utp IPv6: CLI v1 downloads repairs resume and completes offline" {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try state.write("data", &state.data.data);
    try v1_transfer(&state, false);
    try corrupt(&state, "download");
    try v1_transfer(&state, true);
    try context.expect_result(try state.invoke(&.{
        "resume-utp", "data.torrent", "[::1]:1", "download", "1000",
    }), null);
    try state.expect_file("download", &state.data.data);
}

fn v2_transfer(state: *context.Context, resume_existing: bool) !void {
    var server = try source(state, true, "1");
    defer cleanup(&server);
    var peer: [96]u8 = undefined;
    try context.expect_result(try state.invoke(&.{
        if (resume_existing) "resume-v2" else "fetch-v2", "v2.torrent",
        try endpoint(&server, &peer),                     "download",
        context.transfer_ms,                              "--transport=utp",
    }), null);
    try compare(state);
    try finish(state, &server);
}

fn direct_v2(hybrid: bool) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try fixture(&state, hybrid);
    try v2_transfer(&state, false);
    try corrupt(&state, "download/a");
    try v2_transfer(&state, true);
    try context.expect_result(try state.invoke(&.{
        "resume-v2", "v2.torrent", "[::1]:1", "download", "1000", "--transport=utp",
    }), null);
    try compare(&state);
}

test "integration utp IPv6: CLI pure v2 and hybrid repair resume and preserve exact files" {
    try direct_v2(false);
    try direct_v2(true);
}

const Topic = enum { v1, btmh, dual, btih };

fn magnet_uri(state: *context.Context, topic: Topic, port: u16, buffer: []u8) ![]const u8 {
    const prefix = "magnet:?xt=urn:";
    const peer = "&x.pe=%5B%3A%3A1%5D%3A";
    if (topic == .v1) return std.fmt.bufPrint(
        buffer,
        prefix ++ "btih:{x}" ++ peer ++ "{d}",
        .{ state.data.info_hash, port },
    );
    var first: [40]u8 = undefined;
    var second: [64]u8 = undefined;
    if (topic == .btih) return std.fmt.bufPrint(buffer, prefix ++ "btih:{s}" ++ peer ++ "{d}", .{
        try state.directory.dir.readFile(testing_io, "v1.hash", &first), port,
    });
    const hash = try state.directory.dir.readFile(testing_io, "v2.hash", &second);
    if (topic == .btmh) return std.fmt.bufPrint(
        buffer,
        prefix ++ "btmh:1220{s}" ++ peer ++ "{d}",
        .{ hash, port },
    );
    return std.fmt.bufPrint(buffer, prefix ++ "btmh:1220{s}&xt=urn:btih:{s}" ++ peer ++ "{d}", .{
        hash, try state.directory.dir.readFile(testing_io, "v1.hash", &first), port,
    });
}

fn metadata_and_magnet(topic: Topic) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    const v2 = topic != .v1;
    if (v2) try fixture(&state, topic != .btmh) else try state.write("data", &state.data.data);
    var server = try source(&state, v2, if (v2) "4" else "3");
    defer cleanup(&server);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&server, &ready);
    var peer: [96]u8 = undefined;
    const text = try std.fmt.bufPrint(&peer, "{f}", .{address});
    var hash_buffer: [64]u8 = undefined;
    const legacy_hash = std.fmt.bytesToHex(state.data.info_hash, .lower);
    const hash = if (v2)
        try state.directory.dir.readFile(testing_io, "v2.hash", &hash_buffer)
    else
        &legacy_hash;
    try context.expect_result(try state.invoke(&.{
        if (v2) "metadata-v2" else "metadata",
        hash,
        text,
        "info",
        context.transfer_ms,
        "--transport=utp",
    }), null);
    if (v2) try compare_file(
        &state,
        "expected.info",
        "info",
    ) else try state.expect_file("info", state.data.info[0..state.data.info_len]);
    var uri: [512]u8 = undefined;
    try context.expect_result(try state.invoke(&.{
        if (topic == .btmh or topic == .dual) "magnet-v2" else "magnet",
        try magnet_uri(&state, topic, address.getPort(), &uri),
        "download",
        context.transfer_ms,
        "--transport=utp",
    }), null);
    if (v2) try compare(&state) else try state.expect_file("download", &state.data.data);
    try finish(&state, &server);
}

test "integration utp IPv6: escaped peer metadata and v1 btmh dual BTIH hybrid magnets" {
    for ([_]Topic{ .v1, .btmh, .dual, .btih }) |topic| try metadata_and_magnet(topic);
}

const Control = struct { kind: u8, id: u16, ack: u16 = 0 };

fn control(socket: Io.net.Socket, address: Io.net.IpAddress, request: Control) !void {
    var packet: [20]u8 = @splat(0);
    packet[0] = request.kind;
    std.mem.writeInt(u16, packet[2..4], request.id, .big);
    std.mem.writeInt(u32, packet[12..16], 65536, .big);
    std.mem.writeInt(u16, packet[16..18], 7, .big);
    std.mem.writeInt(u16, packet[18..20], request.ack, .big);
    try socket.sendTimeout(
        testing_io,
        &address,
        &packet,
        network.deadline(testing_io, 1000),
    );
}

fn state_reply(socket: Io.net.Socket, address: Io.net.IpAddress, id: u16) !u16 {
    const deadline = network.deadline(testing_io, 1000);
    var packet: [1501]u8 = undefined;
    for (0..16) |_| {
        const received = try socket.receiveTimeout(testing_io, &packet, deadline);
        try std.testing.expect(received.from.eql(&address));
        try std.testing.expect(received.data.len >= 20 and !received.flags.trunc);
        try std.testing.expectEqual(id, std.mem.readInt(u16, packet[2..4], .big));
        if (packet[0] == 0x01) continue;
        try std.testing.expectEqual(@as(u8, 0x21), packet[0]);
        try std.testing.expectEqual(@as(u16, 7), std.mem.readInt(u16, packet[18..20], .big));
        return std.mem.readInt(u16, packet[16..18], .big);
    }
    return error.HeldPeerStateMissing;
}

test "integration utp IPv6: wrong source RESET cannot close a held peer beside healthy transfer" {
    const io = testing_io;
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try state.write("data", &state.data.data);
    var server = try source(&state, false, "2");
    defer cleanup(&server);
    var ready: [128]u8 = undefined;
    const address = try context.ready(&server, &ready);
    const local = try Io.net.IpAddress.parseLiteral("[::1]:0");
    var held = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer held.close(io);
    var attacker = try local.bind(io, .{ .mode = .dgram, .protocol = .udp });
    defer attacker.close(io);
    try control(held, address, .{ .kind = 0x41, .id = 1000 });
    const sequence = try state_reply(held, address, 1000);
    try control(attacker, address, .{ .kind = 0x31, .id = 1001, .ack = sequence });
    try control(held, address, .{ .kind = 0x41, .id = 1000 });
    try std.testing.expectEqual(sequence, try state_reply(held, address, 1000));
    var peer: [96]u8 = undefined;
    try context.expect_result(try state.invoke(&.{
        "fetch-utp", "data.torrent",      try std.fmt.bufPrint(&peer, "{f}", .{address}),
        "download",  context.transfer_ms,
    }), null);
    try state.expect_file("download", &state.data.data);
    try control(held, address, .{ .kind = 0x31, .id = 1001, .ack = sequence });
    try finish(&state, &server);
}

const Format = enum { v1, v2, hybrid };

fn prepare(state: *context.Context, format: Format) !void {
    if (format == .v1) {
        try state.write("data", &state.data.data);
    } else {
        try fixture(state, format == .hybrid);
    }
}

fn counter(bytes: []const u8, marker: []const u8) !u64 {
    const index = std.mem.indexOf(u8, bytes, marker) orelse return error.MissingStats;
    const remaining = bytes[index + marker.len ..];
    var length: usize = 0;
    while (length < remaining.len and std.ascii.isDigit(remaining[length])) length += 1;
    if (length == 0 or length > 20) return error.InvalidStats;
    return std.fmt.parseInt(u64, remaining[0..length], 10);
}

fn reference_flags(bytes: []const u8) !void {
    for ([_][]const u8{ "\"utp_only\":true", "\"ipv6\":true" }) |flag|
        try std.testing.expect(std.mem.indexOf(u8, bytes, flag) != null);
}

fn to_reference(format: Format) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try prepare(&state, format);
    try state.directory.dir.createDir(testing_io, "reference", .default_dir);
    var server = try source(&state, format != .v1, "1");
    defer cleanup(&server);
    var peer: [96]u8 = undefined;
    const result = try process.run(testing_io, .{
        .argv = &.{
            options.utp_ipv6_reference,
            "download6",
            if (format == .v1) "data.torrent" else "v2.torrent",
            "reference",
            try endpoint(&server, &peer),
        },
        .cwd = .{ .dir = state.directory.dir },
        .timeout_ms = 25000,
    }, &state.stdout, &state.stderr);
    if (result.term != .exited or result.term.exited != 0)
        std.debug.print("IPv6 uTP reference download: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
    try reference_flags(result.stdout);
    try std.testing.expect(std.mem.indexOf(u8, result.stdout, "\"utp_drained\":true") != null);
    const bytes = try counter(result.stdout, "\"downloaded_bytes\":");
    try std.testing.expect(bytes >= @as(u64, if (format == .v1) 40001 else 72770));
    try std.testing.expect(bytes <= @as(u64, if (format == .v1) 65536 else 131072));
    if (format == .v1) {
        try compare_file(&state, "data", "reference/data");
    } else {
        try compare_at(&state, if (format == .hybrid) "reference/hybrid" else "reference/v2");
    }
    try finish(&state, &server);
}

fn copy_file(
    state: *context.Context,
    paths: struct { source: []const u8, target: []const u8 },
) !void {
    const io = testing_io;
    const input = try state.directory.dir.openFile(io, paths.source, .{});
    defer input.close(io);
    const output = try state.directory.dir.createFile(io, paths.target, .{ .exclusive = true });
    defer output.close(io);
    const size = (try input.stat(io)).size;
    var buffer: [16384]u8 = undefined;
    var offset: u64 = 0;
    while (offset < size) {
        const length: usize = @intCast(@min(buffer.len, size - offset));
        try std.testing.expectEqual(
            length,
            try input.readPositionalAll(io, buffer[0..length], offset),
        );
        try output.writePositionalAll(io, buffer[0..length], offset);
        offset += length;
    }
}

fn reference_files(state: *context.Context, format: Format) !void {
    if (format == .v1) return;
    const root = if (format == .hybrid) "hybrid" else "v2";
    var input: [128]u8 = undefined;
    var output: [128]u8 = undefined;
    try state.directory.dir.createDirPath(
        testing_io,
        try std.fmt.bufPrint(&output, "{s}/nested", .{root}),
    );
    for ([_][]const u8{ "a", "nested/c", "nested/empty" }) |name| try copy_file(state, .{
        .source = try std.fmt.bufPrint(&input, "expected/{s}", .{name}),
        .target = try std.fmt.bufPrint(&output, "{s}/{s}", .{ root, name }),
    });
}

fn reference_stop(state: *context.Context, child: *std.process.Child, format: Format) !void {
    const io = testing_io;
    try child.stdin.?.writeStreamingAll(io, "stop\n");
    child.stdin.?.close(io);
    child.stdin = null;
    const result = try process.finish(io, child, 4000, &state.stdout, &state.stderr);
    if (result.term != .exited or result.term.exited != 0)
        std.debug.print("IPv6 uTP reference seed: {s}\n", .{result.stderr});
    try context.expect_result(result, null);
    try reference_flags(result.stderr);
    for ([_][]const u8{ "\"version\":\"2.1.2.0\"", "\"incoming_utp\":true" }) |flag|
        try std.testing.expect(std.mem.indexOf(u8, result.stderr, flag) != null);
    const uploaded = try counter(result.stderr, "\"uploaded_bytes\":");
    try std.testing.expect(uploaded >= @as(u64, if (format == .v1) 40001 else 72770));
}

fn from_reference(format: Format) !void {
    var state: context.Context = undefined;
    try state.init();
    defer state.deinit();
    try prepare(&state, format);
    try reference_files(&state, format);
    var server = try std.process.spawn(testing_io, .{
        .argv = &.{
            options.utp_ipv6_reference,
            "seed6",
            if (format == .v1) "data.torrent" else "v2.torrent",
            ".",
        },
        .cwd = .{ .dir = state.directory.dir },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer {
        if (server.stdin) |input| input.close(testing_io);
        cleanup(&server);
    }
    var peer: [96]u8 = undefined;
    const address = try endpoint(&server, &peer);
    const result = if (format == .v1)
        try state.invoke(&.{
            "fetch-utp", "data.torrent", address, "download", context.transfer_ms,
        })
    else
        try state.invoke(&.{
            "fetch-v2",
            "v2.torrent",
            address,
            "download",
            context.transfer_ms,
            "--transport=utp",
        });
    try context.expect_result(result, null);
    if (format == .v1) try state.expect_file("download", &state.data.data) else try compare(&state);
    try reference_stop(&state, &server, format);
}

test "integration utp IPv6: libtorrent verifies IPv6-only v1 v2 hybrid UDP seeds" {
    if (options.utp_ipv6_reference.len == 0) return error.SkipZigTest;
    for ([_]Format{ .v1, .v2, .hybrid }) |format| try to_reference(format);
}

test "integration utp IPv6: CLI verifies v1 v2 hybrid from independent IPv6 UDP peers" {
    if (options.utp_ipv6_reference.len == 0) return error.SkipZigTest;
    for ([_]Format{ .v1, .v2, .hybrid }) |format| try from_reference(format);
}
