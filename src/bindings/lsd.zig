const std = @import("std");
const service = @import("../lsd/service.zig");
const policy = @import("../lsd/policy.zig");
const errors = @import("errors.zig");

pub const header_bytes = 40;
pub const result_header_bytes = 112;
pub const request_bytes_max = header_bytes + policy.interfaces_max * 144;
pub const output_bytes_max = result_header_bytes + 3 * 128;
pub const Request = struct {
    operation: u32,
    session: u32,
    enabled: bool = true,
    networks: [policy.interfaces_max]policy.Network = undefined,
    networks_len: u8 = 0,

    pub fn config(self: *const Request) service.Config {
        return .{
            .networks = self.networks[0..self.networks_len],
            .access = .{ .enabled = self.enabled },
        };
    }
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < 45 or operation > 47) return error.InvalidEngineOperation;
    for ([_]usize{ 8, 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const flags = read_u32(bytes, 12);
    const count = read_u32(bytes, 16);
    if (flags > 1 or count > policy.interfaces_max) return error.InvalidEngineRequest;
    if (operation != 45 and (flags != 0 or count != 0 or bytes.len != header_bytes))
        return error.InvalidEngineRequest;
    var result: Request = .{
        .operation = operation,
        .session = read_u32(bytes, 36),
        .enabled = flags == 1,
        .networks_len = @intCast(count),
    };
    var cursor: usize = header_bytes;
    for (result.networks[0..count]) |*network| {
        if (bytes.len - cursor < 16) return error.InvalidEngineRequest;
        const length = read_u32(bytes, cursor);
        const prefix = read_u32(bytes, cursor + 4);
        const index = read_u32(bytes, cursor + 8);
        if (length == 0 or length > 128 or prefix > 128 or
            read_u32(bytes, cursor + 12) != 0) return error.InvalidEngineRequest;
        cursor += 16;
        if (length > bytes.len - cursor) return error.InvalidEngineRequest;
        const text = bytes[cursor..][0..length];
        cursor += length;
        if (std.mem.indexOfScalar(u8, text, '%') != null) return error.InvalidLsdNetwork;
        var address = std.Io.net.IpAddress.parseLiteral(text) catch return error.InvalidLsdNetwork;
        if (address.getPort() != 0) return error.InvalidLsdNetwork;
        if (address == .ip6) {
            address.ip6.interface.index = index;
        } else if (index != 0) return error.InvalidLsdNetwork;
        network.* = .{ .address = address, .prefix_bits = @intCast(prefix) };
        try network.validate();
    }
    if (cursor != bytes.len) return error.InvalidEngineRequest;
    return result;
}

pub fn encode(output: []u8, session: u32, status: service.Status) ![]const u8 {
    const failures: [3]?anyerror = .{
        status.failure, status.last_send_error, status.last_peer_error,
    };
    var total: usize = result_header_bytes;
    for (failures) |failure| if (failure) |value| {
        if (@errorName(value).len > 128) return error.InvalidLsdStatus;
        total += @errorName(value).len;
    };
    if (output.len < total) return error.OutputTooSmall;
    @memset(output[0..result_header_bytes], 0);
    @memcpy(output[0..4], "ZTLD");
    write_u32(output, 4, session);
    write_u32(output, 8, @backingInt(status.phase));
    write_u32(output, 12, status.interfaces_active);
    const counters = [_]u64{
        status.received_packets,   status.malformed_packets,
        status.sent_packets,       status.failed_sends,
        status.delivered_contacts, status.dropped_contacts,
        status.poll_cycles,
    };
    for (counters, 0..) |counter, index|
        std.mem.writeInt(u64, output[32 + index * 8 ..][0..8], counter, .little);
    var cursor: usize = result_header_bytes;
    for (failures, 0..) |failure, index| if (failure) |value| {
        const name = @errorName(value);
        write_u32(output, 16 + index * 4, @backingInt(errors.from_name(name)) + 1);
        write_u32(output, 88 + index * 4, @intCast(name.len));
        @memcpy(output[cursor..][0..name.len], name);
        cursor += name.len;
    };
    return output[0..cursor];
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn test_request(bytes: []u8, address: []const u8) []u8 {
    const end = header_bytes + 16 + address.len;
    @memset(bytes[0..end], 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, 45);
    write_u32(bytes, 12, 1);
    write_u32(bytes, 16, 1);
    write_u32(bytes, 36, 7);
    write_u32(bytes, 40, @intCast(address.len));
    write_u32(bytes, 44, 8);
    @memcpy(bytes[56..end], address);
    return bytes[0..end];
}

test "native ABI LSD: owned interfaces and exact reserved payload bounds" {
    var bytes: [256]u8 = undefined;
    const request = test_request(&bytes, "127.0.0.1:0");
    var parsed = try decode(request);
    @memset(&bytes, 0xff);
    try std.testing.expectEqual(@as(u32, 7), parsed.session);
    try std.testing.expectEqual(@as(u8, 1), parsed.networks_len);
    try std.testing.expectEqualSlices(
        u8,
        &.{ 127, 0, 0, 1 },
        &parsed.networks[0].address.ip4.bytes,
    );
    try std.testing.expectEqual(@as(u8, 8), parsed.config().networks[0].prefix_bits);
    _ = test_request(&bytes, "127.0.0.1:0");
    for (0..request.len) |length|
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..length]));
    for ([_]usize{ 8, 20, 24, 28, 32, 52 }) |offset| {
        write_u32(&bytes, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(request));
        write_u32(&bytes, offset, 0);
    }
    write_u32(&bytes, 44, 33);
    try std.testing.expectError(error.InvalidLsdNetwork, decode(request));
}

test "native ABI LSD: IPv6 requires explicit interface and control requests have no payload" {
    var bytes: [256]u8 = undefined;
    const request = test_request(&bytes, "[::1]:0");
    write_u32(&bytes, 44, 128);
    try std.testing.expectError(error.LsdInterfaceRequired, decode(request));
    write_u32(&bytes, 48, 1);
    const parsed = try decode(request);
    try std.testing.expectEqual(@as(u32, 1), parsed.networks[0].address.ip6.interface.index);
    for ([_]u32{ 46, 47 }) |operation| {
        @memset(bytes[0..40], 0);
        @memcpy(bytes[0..4], "ZTE1");
        write_u32(&bytes, 4, operation);
        write_u32(&bytes, 36, 7);
        _ = try decode(bytes[0..40]);
        write_u32(&bytes, 12, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes[0..40]));
    }
}

test "native ABI LSD: empty enabled startup selects cached interfaces without control payloads" {
    var bytes: [40]u8 = @splat(0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(&bytes, 4, 45);
    write_u32(&bytes, 12, 1);
    write_u32(&bytes, 36, 7);
    const request = try decode(&bytes);
    try std.testing.expect(request.enabled);
    try std.testing.expectEqual(@as(u8, 0), request.networks_len);
    try std.testing.expectEqual(@as(usize, 0), request.config().networks.len);
    write_u32(&bytes, 16, 1);
    try std.testing.expectError(error.InvalidEngineRequest, decode(&bytes));
}

test "native ABI LSD: counters and all typed failures retain distinct lengths" {
    var output: [output_bytes_max]u8 = @splat(0xaa);
    const encoded = try encode(&output, 7, .{
        .phase = .failed,
        .received_packets = std.math.maxInt(u64),
        .failure = error.NetworkDown,
        .last_send_error = error.SystemResources,
        .last_peer_error = error.TooManyPeers,
    });
    try std.testing.expectEqualStrings("ZTLD", encoded[0..4]);
    try std.testing.expectEqual(@as(u32, 7), read_u32(encoded, 4));
    try std.testing.expectEqual(
        std.math.maxInt(u64),
        std.mem.readInt(u64, output[32..40], .little),
    );
    try std.testing.expectEqualStrings("NetworkDownSystemResourcesTooManyPeers", encoded[112..]);
    @memset(&output, 0xaa);
    try std.testing.expectError(error.OutputTooSmall, encode(output[0..111], 7, .{}));
    try std.testing.expect(std.mem.allEqual(u8, &output, 0xaa));
}
