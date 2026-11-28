const std = @import("std");
const service = @import("../natpmp/service.zig");
const addresses = @import("../net/utp/address.zig");
const errors = @import("errors.zig");

pub const header_bytes = 40;
pub const result_header_bytes = 128;
pub const request_bytes_max = header_bytes + 256;
pub const output_bytes_max = result_header_bytes + 256;
pub const Request = struct {
    operation: u32,
    session: u32,
    config: ?service.Config = null,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < 52 or operation > 54) return error.InvalidEngineOperation;
    if (read_u32(bytes, 8) != 0 or read_u32(bytes, 32) != 0)
        return error.InvalidEngineRequest;
    var result: Request = .{ .operation = operation, .session = read_u32(bytes, 36) };
    if (operation != 52) {
        for ([_]usize{ 12, 16, 20, 24, 28 }) |offset|
            if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
        if (bytes.len != header_bytes) return error.InvalidEngineRequest;
        return result;
    }
    const gateway_len = read_u32(bytes, 12);
    const local_len = read_u32(bytes, 16);
    const tcp_port = read_u32(bytes, 20);
    const udp_port = read_u32(bytes, 24);
    const lifetime_seconds = read_u32(bytes, 28);
    if (gateway_len == 0 or gateway_len > 128 or local_len > 128 or
        tcp_port > 65535 or udp_port > 65535 or lifetime_seconds == 0 or
        (tcp_port == 0 and udp_port == 0)) return error.InvalidNatPmpOptions;
    if (bytes.len != header_bytes + gateway_len + local_len) return error.InvalidEngineRequest;
    const gateway_end = header_bytes + gateway_len;
    var config: service.Config = .{
        .gateway = std.Io.net.IpAddress.parseLiteral(bytes[header_bytes..gateway_end]) catch
            return error.InvalidNatPmpOptions,
        .tcp_port = @intCast(tcp_port),
        .udp_port = @intCast(udp_port),
        .lifetime_seconds = lifetime_seconds,
    };
    if (local_len != 0) config.local_address =
        std.Io.net.IpAddress.parseLiteral(bytes[gateway_end..]) catch
            return error.InvalidNatPmpOptions;
    if (config.gateway != .ip4 or config.local_address != .ip4)
        return error.AddressFamilyUnsupported;
    try addresses.validate_peer(config.gateway);
    try addresses.validate_listen(config.local_address);
    result.config = config;
    return result;
}

fn validate_status(status: service.Snapshot) !void {
    var mapped: bool = false;
    for (status.mappings, 0..) |optional, index| if (optional) |mapping| {
        if (@backingInt(mapping.protocol) != index + 1 or mapping.internal_port == 0 or
            mapping.external_port == 0 or mapping.expires_at_boot_ms < 0)
            return error.InvalidNatPmpSnapshot;
        mapped = true;
    };
    if ((status.phase == .stopped and status.external_address != null) or
        ((status.phase == .stopped or status.phase == .failed) and mapped) or
        (status.phase == .mapped and (!mapped or status.external_address == null)) or
        (mapped and status.external_address == null) or
        (status.phase == .failed and status.failure == null)) return error.InvalidNatPmpSnapshot;
}

pub fn encode(output: []u8, session: u32, status: service.Snapshot) ![]const u8 {
    if (session == 0) return error.InvalidEngineSession;
    try validate_status(status);
    const failures: [2]?anyerror = .{ status.failure, status.cleanup_failure };
    var total: usize = result_header_bytes;
    for (failures) |failure| if (failure) |value| {
        if (@errorName(value).len > 128) return error.InvalidNatPmpSnapshot;
        total += @errorName(value).len;
    };
    if (output.len < total) return error.OutputTooSmall;
    @memset(output[0..result_header_bytes], 0);
    @memcpy(output[0..4], "ZTNP");
    write_u32(output, 4, session);
    write_u32(output, 8, @backingInt(status.phase));
    if (status.external_address) |address| {
        write_u32(output, 12, 1);
        @memcpy(output[16..20], &address);
    }
    write_u32(output, 20, if (status.gateway_result) |code| code else 65536);
    write_u32(output, 24, if (status.cleanup_gateway_result) |code| code else 65536);
    const counters = [_]u64{
        status.traffic.requests_sent,   status.traffic.packets_received,
        status.traffic.packets_ignored, status.restarts,
    };
    for (counters, 0..) |value, index|
        std.mem.writeInt(u64, output[32 + index * 8 ..][0..8], value, .little);
    var cursor: usize = result_header_bytes;
    for (failures, 0..) |failure, index| if (failure) |value| {
        const name = @errorName(value);
        write_u32(output, 64 + index * 8, @backingInt(errors.from_name(name)) + 1);
        write_u32(output, 68 + index * 8, @intCast(name.len));
        @memcpy(output[cursor..][0..name.len], name);
        cursor += name.len;
    };
    for (status.mappings, 0..) |optional, index| if (optional) |mapping| {
        const offset = 80 + index * 24;
        write_u32(output, offset, 1);
        write_u32(output, offset + 4, mapping.internal_port);
        write_u32(output, offset + 8, mapping.external_port);
        std.mem.writeInt(i64, output[offset + 16 ..][0..8], mapping.expires_at_boot_ms, .little);
    };
    return output[0..cursor];
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn test_request(bytes: []u8, gateway: []const u8, local: []const u8) []u8 {
    const end = header_bytes + gateway.len + local.len;
    @memset(bytes[0..end], 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, 52);
    write_u32(bytes, 12, @intCast(gateway.len));
    write_u32(bytes, 16, @intCast(local.len));
    write_u32(bytes, 20, 6882);
    write_u32(bytes, 24, 6881);
    write_u32(bytes, 28, 7200);
    write_u32(bytes, 36, 7);
    @memcpy(bytes[header_bytes..][0..gateway.len], gateway);
    @memcpy(bytes[header_bytes + gateway.len .. end], local);
    return bytes[0..end];
}

test "native ABI NAT-PMP: framing owns numeric addresses and refuses hidden control fields" {
    var storage: [request_bytes_max]u8 = undefined;
    const bytes = test_request(&storage, "127.0.0.1:5351", "127.0.0.2:0");
    const parsed = try decode(bytes);
    for (0..bytes.len) |length| try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(bytes[0..length]),
    );
    for ([_]usize{ 8, 32 }) |offset| {
        write_u32(bytes, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes));
        write_u32(bytes, offset, 0);
    }
    @memset(&storage, 0xff);
    try std.testing.expectEqual(@as(u32, 7), parsed.session);
    try std.testing.expectEqual(@as(u16, 6882), parsed.config.?.tcp_port);
    try std.testing.expectEqual(@as(u16, 6881), parsed.config.?.udp_port);
    try std.testing.expectEqual(@as(u32, 7200), parsed.config.?.lifetime_seconds);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &parsed.config.?.gateway.ip4.bytes);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 127, 0, 0, 2 },
        &parsed.config.?.local_address.ip4.bytes,
    );
    for ([_]u32{ 53, 54 }) |operation| {
        const control = test_request(&storage, "", "");
        write_u32(control, 4, operation);
        for ([_]usize{ 12, 16, 20, 24, 28 }) |offset| write_u32(control, offset, 0);
        try std.testing.expect((try decode(control)).config == null);
        for ([_]usize{ 12, 16, 20, 24, 28 }) |offset| {
            write_u32(control, offset, 1);
            try std.testing.expectError(error.InvalidEngineRequest, decode(control));
            write_u32(control, offset, 0);
        }
    }
}

test "native ABI NAT-PMP: unsafe gateways invalid lease values and families are rejected" {
    var storage: [request_bytes_max]u8 = undefined;
    try std.testing.expectError(error.InvalidNatPmpOptions, decode(
        test_request(&storage, "gateway.invalid:5351", ""),
    ));
    try std.testing.expectError(error.AddressFamilyUnsupported, decode(
        test_request(&storage, "[::1]:5351", ""),
    ));
    try std.testing.expectError(error.InvalidPort, decode(
        test_request(&storage, "127.0.0.1:0", ""),
    ));
    for ([_]usize{ 20, 24 }) |offset| {
        const bytes = test_request(&storage, "127.0.0.1:5351", "");
        write_u32(bytes, offset, 65536);
        try std.testing.expectError(error.InvalidNatPmpOptions, decode(bytes));
    }
    const bytes = test_request(&storage, "127.0.0.1:5351", "");
    write_u32(bytes, 28, 0);
    try std.testing.expectError(error.InvalidNatPmpOptions, decode(bytes));
    write_u32(bytes, 28, 1);
    write_u32(bytes, 20, 0);
    write_u32(bytes, 24, 0);
    try std.testing.expectError(error.InvalidNatPmpOptions, decode(bytes));
}

test "native ABI NAT-PMP: full counters lease expiry and separate failures retain exact bits" {
    var bytes: [output_bytes_max]u8 = undefined;
    var status: service.Snapshot = .{
        .phase = .mapped,
        .external_address = .{ 203, 0, 113, 9 },
        .traffic = .{ .requests_sent = 9007199254740993 },
        .restarts = std.math.maxInt(u64),
    };
    status.mappings[0] = .{
        .protocol = .udp,
        .internal_port = 6881,
        .external_port = 16881,
        .expires_at_boot_ms = 9007199254740993,
    };
    const encoded = try encode(&bytes, 7, status);
    try std.testing.expectEqual(result_header_bytes, encoded.len);
    try std.testing.expectEqualStrings("ZTNP", encoded[0..4]);
    try std.testing.expectEqual(
        status.traffic.requests_sent,
        std.mem.readInt(u64, bytes[32..40], .little),
    );
    try std.testing.expectEqual(status.restarts, std.mem.readInt(u64, bytes[56..64], .little));
    try std.testing.expectEqual(
        status.mappings[0].?.expires_at_boot_ms,
        std.mem.readInt(i64, bytes[96..104], .little),
    );
    try std.testing.expectEqual(@as(u32, 0), read_u32(&bytes, 104));
    try std.testing.expectError(error.OutputTooSmall, encode(bytes[0..127], 7, status));
    status.mappings[0].?.internal_port = 0;
    try std.testing.expectError(error.InvalidNatPmpSnapshot, encode(&bytes, 7, status));
    const stopped = try encode(&bytes, 7, .{
        .failure = error.NatPmpGatewayRefused,
        .cleanup_failure = error.NatPmpNoResponse,
        .gateway_result = 2,
        .cleanup_gateway_result = 4,
    });
    try std.testing.expectEqual(@as(u32, 2), read_u32(&bytes, 20));
    try std.testing.expectEqual(@as(u32, 4), read_u32(&bytes, 24));
    try std.testing.expectEqualStrings(
        "NatPmpGatewayRefusedNatPmpNoResponse",
        stopped[result_header_bytes..],
    );
}
