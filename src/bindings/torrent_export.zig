const std = @import("std");
const engine = @import("../session/engine.zig");
const envelope = @import("../session/torrent_envelope.zig");

pub const header_bytes = 24;
pub const request_bytes_max = 72 + envelope.inline_bytes_max + 65536 + 4096 + 256 +
    engine.tls_root_bytes_max;
pub const Request = struct {
    operation: u32,
    session: u32,
    handle: u32,
    options: engine.Start = .{ .magnet = "", .output_path = "" },
    staged_torrent: bool = false,
};

pub const flag_staged_torrent = 128;

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < 40 or !std.mem.eql(u8, bytes[0..4], "ZTE1"))
        return error.InvalidEngineRequest;
    const operation = read(bytes, 4);
    if (operation == 31) return decode_import(bytes);
    if (operation != 30) return error.InvalidEngineOperation;
    if (bytes.len != 40) return error.InvalidEngineRequest;
    for ([_]usize{ 12, 16, 20, 24, 28, 32 }) |offset|
        if (read(bytes, offset) != 0) return error.InvalidEngineRequest;
    return .{ .operation = 30, .session = read(bytes, 36), .handle = read(bytes, 8) };
}

fn decode_import(bytes: []const u8) !Request {
    if (bytes.len < 72 or read(bytes, 8) != 0 or read(bytes, 64) != 0 or read(bytes, 68) != 0)
        return error.InvalidEngineRequest;
    const flags = read(bytes, 24);
    const uri: usize = read(bytes, 28);
    const path: usize = read(bytes, 32);
    const torrent: usize = read(bytes, 40);
    const listen: usize = read(bytes, 44);
    const bootstrap: usize = read(bytes, 48);
    const root: usize = read(bytes, 52);
    const staged = flags & flag_staged_torrent != 0;
    if (flags > 255 or flags & 66 == 66 or uri == 0 or uri > 65536 or path == 0 or
        path > engine.path_bytes_max or (torrent == 0) != staged or
        torrent > envelope.inline_bytes_max or listen > 128 or bootstrap > 128 or
        root > engine.tls_root_bytes_max) return error.InvalidEngineRequest;
    const auto = flags & 8 != 0;
    if ((!auto and (listen != 0 or read(bytes, 56) != 0 or read(bytes, 60) != 0)) or
        (auto and listen == 0)) return error.InvalidEngineRequest;
    const torrent_start = 72 + uri;
    const path_start = torrent_start + torrent;
    const listen_start = path_start + path;
    const bootstrap_start = listen_start + listen;
    const root_start = bootstrap_start + bootstrap;
    if (bytes.len != root_start + root) return error.InvalidEngineRequest;
    return .{
        .operation = 31,
        .session = read(bytes, 36),
        .handle = 0,
        .staged_torrent = staged,
        .options = .{
            .magnet = bytes[72..torrent_start],
            .torrent = bytes[torrent_start..path_start],
            .output_path = bytes[path_start..listen_start],
            .timeout_ms = read(bytes, 12),
            .peer_timeout_ms = read(bytes, 16),
            .source_timeout_ms = read(bytes, 20),
            .resume_existing = flags & 1 != 0,
            .transport = if (flags & 2 != 0) .utp else .tcp,
            .transport_fallback = flags & 64 != 0,
            .dynamic_selection = flags & 4 != 0,
            .defer_storage = flags & 16 != 0,
            .keep_discovering = flags & 32 != 0,
            .tls_root_der = bytes[root_start..],
            .dht_bootstrap = try bootstrap_address(bytes[bootstrap_start..root_start]),
            .seed_after_download = if (!auto) null else .{
                .address = std.Io.net.IpAddress.parseLiteral(
                    bytes[listen_start..bootstrap_start],
                ) catch return error.InvalidListenAddress,
                .peer_timeout_ms = read(bytes, 56),
                .tracker_timeout_ms = read(bytes, 60),
            },
        },
    };
}

fn bootstrap_address(bytes: []const u8) !?std.Io.net.IpAddress {
    if (bytes.len == 0) return null;
    return std.Io.net.IpAddress.parseLiteral(bytes) catch return error.InvalidDhtBootstrap;
}

pub fn encode(output: []u8, options: Header, torrent: []const u8) ![]const u8 {
    if (options.session == 0) return error.InvalidEngineSession;
    if (options.handle == 0) return error.InvalidTransferHandle;
    if (options.format > 1) return error.UnsupportedFormat;
    if (torrent.len == 0 or torrent.len > envelope.bytes_max) return error.InputTooLarge;
    const length = header_bytes + torrent.len;
    if (output.len < length) return error.OutputTooSmall;
    @memmove(output[header_bytes..length], torrent);
    @memset(output[0..header_bytes], 0);
    @memcpy(output[0..4], "ZTT1");
    write(output, 4, options.session);
    write(output, 8, options.handle);
    write(output, 12, options.format);
    write(output, 16, @intCast(torrent.len));
    return output[0..length];
}

pub const Header = struct { session: u32, handle: u32, format: u32 };

fn read(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

test "torrent envelope: binary import header validates each optional field before payload slices" {
    var bytes: [75]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write(&bytes, 4, 31);
    write(&bytes, 12, 3000);
    write(&bytes, 16, 1000);
    write(&bytes, 20, 1000);
    write(&bytes, 28, 1);
    write(&bytes, 32, 1);
    write(&bytes, 36, 7);
    write(&bytes, 40, 1);
    @memcpy(bytes[72..], "abc");
    const command = try decode(&bytes);
    try std.testing.expectEqualStrings("a", command.options.magnet);
    try std.testing.expectEqualStrings("b", command.options.torrent.?);
    try std.testing.expectEqualStrings("c", command.options.output_path);
    try std.testing.expectEqual(@as(u32, 7), command.session);
    for (0..bytes.len) |length|
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..length]));
    for ([_]usize{ 8, 44, 48, 52, 56, 60, 64, 68 }) |offset| {
        write(&bytes, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
        write(&bytes, offset, 0);
    }
    write(&bytes, 24, 16);
    try std.testing.expect((try decode(&bytes)).options.defer_storage);
    write(&bytes, 24, 48);
    try std.testing.expect((try decode(&bytes)).options.keep_discovering);
    try std.testing.expect((try decode(&bytes)).options.defer_storage);
    write(&bytes, 24, 64);
    try std.testing.expect((try decode(&bytes)).options.transport_fallback);
    try std.testing.expectEqual(
        @import("../net/tcp.zig").Transport.tcp,
        (try decode(&bytes)).options.transport,
    );
    for ([_]u32{ 8, 66, 128, std.math.maxInt(u32) }) |flags| {
        write(&bytes, 24, flags);
        try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
    }
    try std.testing.expectEqual(@as(usize, 1415649), request_bytes_max);
}

test "torrent envelope: binary export lease format preserves borrowed bytes in place" {
    var bytes: [28]u8 = @splat(0xa5);
    @memcpy(bytes[24..28], "data");
    const output = try encode(&bytes, .{ .session = 3, .handle = 7, .format = 1 }, bytes[24..28]);
    try std.testing.expectEqualStrings("ZTT1", output[0..4]);
    try std.testing.expectEqual(@as(u32, 3), read(output, 4));
    try std.testing.expectEqual(@as(u32, 7), read(output, 8));
    try std.testing.expectEqual(@as(u32, 1), read(output, 12));
    try std.testing.expectEqual(@as(u32, 4), read(output, 16));
    try std.testing.expectEqual(@as(u32, 0), read(output, 20));
    try std.testing.expectEqualStrings("data", output[24..]);
    try std.testing.expectError(error.OutputTooSmall, encode(bytes[0..27], .{
        .session = 3,
        .handle = 7,
        .format = 1,
    }, "data"));
}
