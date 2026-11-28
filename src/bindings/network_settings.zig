const std = @import("std");
const network_settings = @import("../session/network_settings.zig");
const ssl_cert = @import("../torrent/ssl_cert.zig");
const i2p_peers = @import("../session/i2p_peers.zig");
const i2p_destination = @import("../net/i2p/destination.zig");
const errors = @import("errors.zig");

pub const header_bytes = 40;
pub const output_header_bytes = 16;
pub const operation_save_state = 73;
pub const operation_load_state = 74;
pub const operation_set_ssl_certificate = 75;
pub const operation_i2p_start = 76;
pub const operation_i2p_snapshot = 77;
pub const operation_i2p_stop = 78;
pub const operation_connect_i2p_peer = 79;
pub const operation_first = operation_save_state;
pub const operation_last = operation_connect_i2p_peer;
pub const i2p_snapshot_bytes = 96;
pub const i2p_nickname_bytes_max = @import("../net/i2p/session.zig").id_bytes_max;
pub const i2p_peer_bytes_max = i2p_destination.destination_text_bytes_max;
pub const certificate_bytes_max = ssl_cert.pem_bytes_max;
pub const request_bytes_max = header_bytes +
    @max(2 * certificate_bytes_max, network_settings.state_bytes_max);
pub const output_bytes_max = output_header_bytes + network_settings.state_bytes_max;

pub const Certificate = struct { certificate_pem: []const u8, private_key_pem: []const u8 };

pub const Command = union(enum) {
    save_state,
    load_state: []const u8,
    set_ssl_certificate: Certificate,
    i2p_start: []const u8,
    i2p_snapshot,
    i2p_stop,
    connect_i2p_peer: []const u8,
};

pub const Request = struct {
    operation: u32,
    handle: u32,
    session: u32,
    command: Command,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < operation_first or operation > operation_last)
        return error.InvalidEngineOperation;
    for ([_]usize{ 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const handle = read_u32(bytes, 8);
    try validate_handle(operation, handle);
    const first_len = read_u32(bytes, 12);
    const second_len = read_u32(bytes, 16);
    const payload = bytes[header_bytes..];
    if (@as(u64, first_len) + second_len != payload.len) return error.InvalidEngineRequest;
    return .{
        .operation = operation,
        .handle = handle,
        .session = read_u32(bytes, 36),
        .command = try decode_command(operation, payload, first_len, second_len),
    };
}

fn validate_handle(operation: u32, handle: u32) !void {
    const required = operation == operation_set_ssl_certificate or
        operation == operation_connect_i2p_peer;
    const optional = operation == operation_i2p_snapshot;
    if (optional) return;
    if (required != (handle != 0)) return error.InvalidEngineRequest;
}

fn decode_i2p(operation: u32, payload: []const u8, second_len: u32) !Command {
    if (second_len != 0) return error.InvalidEngineRequest;
    switch (operation) {
        operation_i2p_start => {
            if (payload.len == 0 or payload.len > i2p_nickname_bytes_max)
                return error.InvalidEngineText;
            return .{ .i2p_start = payload };
        },
        operation_connect_i2p_peer => {
            if (payload.len == 0 or payload.len > i2p_peer_bytes_max)
                return error.InvalidEngineText;
            return .{ .connect_i2p_peer = payload };
        },
        operation_i2p_snapshot, operation_i2p_stop => {
            if (payload.len != 0) return error.InvalidEngineRequest;
            return if (operation == operation_i2p_stop) .i2p_stop else .i2p_snapshot;
        },
        else => return error.InvalidEngineOperation,
    }
}

fn decode_command(operation: u32, payload: []const u8, first_len: u32, second_len: u32) !Command {
    if (operation >= operation_i2p_start) return decode_i2p(operation, payload, second_len);
    switch (operation) {
        operation_save_state => {
            if (payload.len != 0) return error.InvalidEngineRequest;
            return .save_state;
        },
        operation_load_state => {
            if (second_len != 0) return error.InvalidEngineRequest;
            if (first_len > network_settings.state_bytes_max) return error.InputTooLarge;
            return .{ .load_state = payload };
        },
        operation_set_ssl_certificate => {
            if (first_len == 0 or second_len == 0) return error.InvalidEngineRequest;
            if (first_len > certificate_bytes_max or second_len > certificate_bytes_max)
                return error.InputTooLarge;
            return .{ .set_ssl_certificate = .{
                .certificate_pem = payload[0..first_len],
                .private_key_pem = payload[first_len..],
            } };
        },
        else => return error.InvalidEngineOperation,
    }
}

pub fn encode_header(output: []u8, session: u32, handle: u32, length: usize) []const u8 {
    std.debug.assert(output.len >= output_header_bytes + length);
    std.debug.assert(length <= network_settings.state_bytes_max);
    @memset(output[0..output_header_bytes], 0);
    @memcpy(output[0..4], "ZTSS");
    write_u32(output, 4, session);
    write_u32(output, 8, handle);
    write_u32(output, 12, @intCast(length));
    return output[0 .. output_header_bytes + length];
}

pub const I2pStatus = struct {
    snapshot: i2p_peers.Snapshot,
    torrent_is_i2p: ?bool = null,
};

pub fn encode_i2p(output: []u8, session: u32, handle: u32, status: I2pStatus) []const u8 {
    std.debug.assert(output.len >= i2p_snapshot_bytes);
    const bytes = output[0..i2p_snapshot_bytes];
    @memset(bytes, 0);
    @memcpy(bytes[0..4], "ZTI2");
    write_u32(bytes, 4, session);
    write_u32(bytes, 8, handle);
    const flags = @as(u32, @intFromBool(status.snapshot.active)) |
        @as(u32, @intFromBool(status.torrent_is_i2p orelse false)) << 1 |
        @as(u32, @intFromBool(status.torrent_is_i2p != null)) << 2;
    write_u32(bytes, 12, flags);
    write_u64(bytes, 16, status.snapshot.accepted);
    write_u32(bytes, 24, failure_code(status.snapshot.failure));
    const relays = status.snapshot.relays;
    write_u32(bytes, 28, failure_code(relays.last_failure));
    write_u32(bytes, 32, relays.reserved);
    write_u32(bytes, 36, relays.establishing);
    write_u32(bytes, 40, relays.piping);
    const counters = [_]u64{
        relays.started, relays.failed,         relays.completed,
        relays.expired, relays.bytes_outbound, relays.bytes_inbound,
    };
    for (counters, 0..) |value, index| write_u64(bytes, 48 + index * 8, value);
    return bytes;
}

fn failure_code(failure: ?anyerror) u32 {
    const value = failure orelse return 0;
    return @backingInt(errors.from_name(@errorName(value))) + 1;
}

fn write_u64(bytes: []u8, offset: usize, value: u64) void {
    std.mem.writeInt(u64, bytes[offset..][0..8], value, .little);
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn request(operation: u32, handle: u32, first: []const u8, second: []const u8, out: []u8) []u8 {
    @memset(out[0..header_bytes], 0);
    @memcpy(out[0..4], "ZTE1");
    write_u32(out, 4, operation);
    write_u32(out, 8, handle);
    write_u32(out, 12, @intCast(first.len));
    write_u32(out, 16, @intCast(second.len));
    write_u32(out, 36, 7);
    @memcpy(out[header_bytes..][0..first.len], first);
    @memcpy(out[header_bytes + first.len ..][0..second.len], second);
    return out[0 .. header_bytes + first.len + second.len];
}

test "network settings ABI: frames decode exact payloads and reject hostile lengths" {
    var buffer: [256]u8 = undefined;
    const saved = try decode(request(operation_save_state, 0, "", "", &buffer));
    try std.testing.expectEqual(Command.save_state, saved.command);
    try std.testing.expectEqual(@as(u32, 7), saved.session);
    const loaded = try decode(request(operation_load_state, 0, "de", "", &buffer));
    try std.testing.expectEqualStrings("de", loaded.command.load_state);
    const pair = try decode(request(operation_set_ssl_certificate, 3, "cert", "key", &buffer));
    try std.testing.expectEqualStrings("cert", pair.command.set_ssl_certificate.certificate_pem);
    try std.testing.expectEqualStrings("key", pair.command.set_ssl_certificate.private_key_pem);
    try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(request(operation_set_ssl_certificate, 0, "cert", "key", &buffer)),
    );
    try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(request(operation_save_state, 0, "x", "", &buffer)),
    );
    const frame = request(operation_load_state, 0, "de", "", &buffer);
    write_u32(frame, 12, 9);
    try std.testing.expectError(error.InvalidEngineRequest, decode(frame));
    write_u32(frame, 12, 2);
    write_u32(frame, 24, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(frame));
    write_u32(frame, 24, 0);
    write_u32(frame, 4, operation_last + 1);
    try std.testing.expectError(error.InvalidEngineOperation, decode(frame));
    try std.testing.expectError(error.InvalidEngineRequest, decode(buffer[0..12]));
    var output: [output_header_bytes + 4]u8 = undefined;
    const header = encode_header(&output, 7, 0, 4);
    try std.testing.expectEqualStrings("ZTSS", header[0..4]);
    try std.testing.expectEqual(@as(u32, 4), read_u32(header, 12));
}

test "network settings ABI: I2P frames carry bounded text and exact snapshot counters" {
    var buffer: [256]u8 = undefined;
    const started = try decode(request(operation_i2p_start, 0, "zigtorrent", "", &buffer));
    try std.testing.expectEqualStrings("zigtorrent", started.command.i2p_start);
    const connect = try decode(request(operation_connect_i2p_peer, 4, "abc.b32.i2p", "", &buffer));
    try std.testing.expectEqualStrings("abc.b32.i2p", connect.command.connect_i2p_peer);
    try std.testing.expectEqual(Command.i2p_snapshot, (try decode(
        request(operation_i2p_snapshot, 3, "", "", &buffer),
    )).command);
    _ = try decode(request(operation_i2p_snapshot, 0, "", "", &buffer));
    try std.testing.expectEqual(Command.i2p_stop, (try decode(
        request(operation_i2p_stop, 0, "", "", &buffer),
    )).command);
    const invalid = [_]struct { u32, u32, []const u8, []const u8, anyerror }{
        .{ operation_i2p_start, 0, "", "", error.InvalidEngineText },
        .{ operation_i2p_start, 1, "a", "", error.InvalidEngineRequest },
        .{ operation_i2p_start, 0, "a", "b", error.InvalidEngineRequest },
        .{ operation_connect_i2p_peer, 0, "a", "", error.InvalidEngineRequest },
        .{ operation_connect_i2p_peer, 1, "", "", error.InvalidEngineText },
        .{ operation_i2p_stop, 0, "x", "", error.InvalidEngineRequest },
    };
    for (invalid) |case| try std.testing.expectError(
        case[4],
        decode(request(case[0], case[1], case[2], case[3], &buffer)),
    );
    const long: [i2p_nickname_bytes_max + 1]u8 = @splat('n');
    try std.testing.expectError(
        error.InvalidEngineText,
        decode(request(operation_i2p_start, 0, &long, "", &buffer)),
    );
    var output: [i2p_snapshot_bytes]u8 = undefined;
    const frame = encode_i2p(&output, 7, 3, .{ .snapshot = .{
        .active = true,
        .accepted = 5,
        .failure = error.I2pSessionBusy,
        .relays = .{ .piping = 2, .bytes_inbound = 9 },
    }, .torrent_is_i2p = true });
    try std.testing.expectEqualStrings("ZTI2", frame[0..4]);
    try std.testing.expectEqual(@as(u32, 7), read_u32(frame, 12));
    try std.testing.expectEqual(@as(u32, 590), read_u32(frame, 24));
    try std.testing.expectEqual(@as(u32, 2), read_u32(frame, 40));
    try std.testing.expectEqual(@as(u64, 9), std.mem.readInt(u64, frame[88..96], .little));
}
