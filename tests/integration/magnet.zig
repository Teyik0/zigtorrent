const std = @import("std");
const testing_io = @import("io_testing").io();
const Io = std.Io;
const context = @import("context.zig");
const network = @import("network.zig");
const metadata = @import("metadata_peer.zig");
const tcp = @import("tcp_peer.zig");
const fixture = @import("fixture.zig");

pub const Modes = struct {
    metadata_mode: ?metadata.Mode = .valid,
    data_mode: ?tcp.Mode = .valid,
    after_previous_peer: bool = false,
};

pub const Options = struct {
    modes: []const Modes = &.{.{}},
    base32: bool = false,
    escaped: bool = false,
    duplicate: bool = false,
    initial: ?[]const u8 = null,
    resume_existing: bool = false,
    expected: ?[]const u8 = null,
    custom_info: ?[]const u8 = null,
};

pub fn serve(
    io: Io,
    listener: *Io.net.Server,
    modes: Modes,
    info: []const u8,
    data: *const fixture.Fixture,
    identity: *metadata.Identity,
    record: *tcp.Observations,
    previous: ?*tcp.Observations,
) anyerror!void {
    defer record.finished.set(io);
    if (modes.metadata_mode) |mode| try metadata.serve(io, listener, mode, info, identity);
    if (modes.data_mode) |mode| {
        try identity.ready.waitTimeout(io, network.deadline(io, 5000));
        record.identity = identity.bytes;
        if (previous) |peer| try peer.finished.waitTimeout(io, network.deadline(io, 5000));
        try tcp.serve_observed(io, listener, mode, data, record);
    }
}

fn topic(digest: [20]u8, base32: bool, buffer: []u8) []const u8 {
    if (!base32) {
        const hex = std.fmt.bytesToHex(digest, .lower);
        @memcpy(buffer[0..40], &hex);
        return buffer[0..40];
    }
    const alphabet = "abcdefghijklmnopqrstuvwxyz234567";
    for (0..32) |index| {
        const bit = index * 5;
        const position = bit / 8;
        const word = (@as(u16, digest[position]) << 8) |
            @as(u16, if (position + 1 < digest.len) digest[position + 1] else 0);
        const shift: u4 = @intCast(11 - bit % 8);
        buffer[index] = alphabet[(word >> shift) & 31];
    }
    return buffer[0..32];
}

pub fn transfer(options: Options) ![2]u8 {
    const io = testing_io;
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const info = options.custom_info orelse test_context.data.info[0..test_context.data.info_len];
    var digest: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(info, &digest, .{});
    var topic_buffer: [40]u8 = undefined;
    var uri_buffer: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&uri_buffer);
    try writer.print(
        "magnet:?xt=urn:btih:{s}&dn=untrusted-display-name",
        .{topic(digest, options.base32, &topic_buffer)},
    );
    var listeners: [2]Io.net.Server = undefined;
    var listeners_len: usize = 0;
    defer for (listeners[0..listeners_len]) |*listener| listener.deinit(io);
    var workers: [2]Io.Future(anyerror!void) = undefined;
    var workers_len: usize = 0;
    defer for (workers[0..workers_len]) |*worker| {
        _ = worker.cancel(io) catch {};
    };
    var identity: metadata.Identity = .{};
    var records: [2]tcp.Observations = .{ .{}, .{} };
    if (options.modes.len > listeners.len) return error.TooManyPeers;
    for (options.modes, 0..) |modes, index| {
        const address: Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        listeners[index] = try address.listen(io, .{ .kernel_backlog = 2 });
        listeners_len += 1;
        const port = listeners[index].socket.address.getPort();
        const separator = if (options.escaped) "%3A" else ":";
        try writer.print("&x.pe=127.0.0.1{s}{d}", .{ separator, port });
        if (options.duplicate) try writer.print("&x.pe=127.0.0.1:{d}", .{port});
        workers[index] = try io.concurrent(serve, .{
            io,
            &listeners[index],
            modes,
            info,
            &test_context.data,
            &identity,
            &records[index],
            if (modes.after_previous_peer) &records[index - 1] else null,
        });
        workers_len += 1;
    }
    try invoke(&test_context, options, writer.buffered());
    for (workers[0..workers_len]) |*worker| try worker.await(io);
    return .{ records[0].pieces, records[1].pieces };
}

fn invoke(test_context: *context.Context, options: Options, uri: []const u8) !void {
    if (options.initial) |bytes| try test_context.write("download", bytes);
    const result = try test_context.invoke(&.{
        if (options.resume_existing) "magnet-resume" else "magnet", uri, "download", "2000",
    });
    try context.expect_result(result, options.expected);
    if (options.expected == null) {
        try test_context.expect_file("download", &test_context.data.data);
        try std.testing.expect(
            std.mem.indexOf(u8, result.stdout, "magnet download complete") != null,
        );
    } else if (options.initial) |bytes| {
        try test_context.expect_file("download", bytes);
    } else {
        try std.testing.expectError(
            error.FileNotFound,
            test_context.directory.dir.openFile(testing_io, "download", .{}),
        );
    }
}

test "integration magnet: test_hex_magnet_downloads_and_flushes_verified_data" {
    _ = try transfer(.{});
}
test "integration magnet: test_lowercase_base32_hash" {
    _ = try transfer(.{ .base32 = true });
}
test "integration magnet: test_percent_encoded_peer" {
    _ = try transfer(.{ .escaped = true });
}
test "integration magnet: test_duplicate_peer_is_not_contacted_twice" {
    _ = try transfer(.{ .duplicate = true });
}
test "integration magnet: test_metadata_failover_then_data_from_donor" {
    _ = try transfer(.{ .modes = &.{
        .{ .metadata_mode = .wrong_hash, .data_mode = null }, .{},
    } });
}
test "integration magnet: test_data_failover_preserves_verified_pieces" {
    const masks = try transfer(.{ .modes = &.{
        .{ .data_mode = .partial },
        .{ .metadata_mode = null, .after_previous_peer = true },
    } });
    try std.testing.expect(masks[0] != 0);
    try std.testing.expectEqual(@as(u8, 3), masks[0] | masks[1]);
}
test "integration magnet: test_resume_skips_valid_first_piece" {
    const data = fixture.Fixture.init();
    const masks = try transfer(.{ .initial = data.data[0..32768], .resume_existing = true });
    try std.testing.expectEqual(@as(u8, 2), masks[0]);
}
test "integration magnet: test_complete_resume_does_not_open_data_connection" {
    const data = fixture.Fixture.init();
    _ = try transfer(.{
        .initial = &data.data,
        .resume_existing = true,
        .modes = &.{.{ .data_mode = null }},
    });
}
test "integration magnet: test_existing_file_is_preserved" {
    _ = try transfer(.{
        .initial = "preserve",
        .expected = "PathAlreadyExists",
        .modes = &.{.{ .data_mode = null }},
    });
}
test "integration magnet: test_missing_resume_file" {
    _ = try transfer(.{
        .resume_existing = true,
        .expected = "FileNotFound",
        .modes = &.{.{ .data_mode = null }},
    });
}
test "integration magnet: test_unverified_metadata_never_creates_output" {
    _ = try transfer(.{
        .expected = "HashMismatch",
        .modes = &.{.{ .metadata_mode = .corrupt, .data_mode = null }},
    });
}
test "integration magnet: test_verified_info_still_requires_a_valid_torrent_schema" {
    _ = try transfer(.{
        .custom_info = "de",
        .expected = "InvalidFileMode",
        .modes = &.{.{ .data_mode = null }},
    });
}
test "integration magnet: test_v2_info_inside_a_btih_magnet_is_not_misclassified_as_v1" {
    _ = try transfer(.{
        .custom_info = "d12:meta versioni2ee",
        .expected = "UnsupportedFormat",
        .modes = &.{.{ .data_mode = null }},
    });
}
test "integration magnet: test_unsupported_requirements_fail_before_network_or_output" {
    const variants = [_][2][]const u8{
        .{ "&so=bad&x.pe=127.0.0.1:1", "InvalidParameter" },
        .{ "&tr=https://127.0.0.1:80", "UnsupportedTrackerScheme" },
        .{ "", "PeerDiscoveryUnsupported" },
        .{ "&x.pe=bad/name:1", "UnsupportedPeerAddress" },
        .{ "&xt=urn:btmh:1220" ++ "00000000000000000000000000000000" ++
            "00000000000000000000000000000000", "UnsupportedFormat" },
    };
    var test_context: context.Context = undefined;
    try test_context.init();
    defer test_context.deinit();
    const hash = std.fmt.bytesToHex(test_context.data.info_hash, .lower);
    for (variants) |variant| {
        var uri: [512]u8 = undefined;
        const text = try std.fmt.bufPrint(
            &uri,
            "magnet:?xt=urn:btih:{s}{s}",
            .{ hash, variant[0] },
        );
        const result = try test_context.invoke(&.{ "magnet", text, "download" });
        try context.expect_result(result, variant[1]);
        try std.testing.expectError(
            error.FileNotFound,
            test_context.directory.dir.openFile(testing_io, "download", .{}),
        );
    }
}
