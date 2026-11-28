const std = @import("std");
const listener = @import("../session/incoming_listener.zig");
const errors = @import("errors.zig");
const association_state = @import("../net/proxy/association_state.zig");

pub const header_bytes = 40;
pub const result_header_bytes = 80;
pub const request_bytes_max = header_bytes + 128;
pub const output_bytes_max = result_header_bytes + 128;
pub const Request = struct {
    operation: u32,
    session: u32,
    address: ?std.Io.net.IpAddress = null,
};

pub fn decode(bytes: []const u8) !Request {
    if (bytes.len < header_bytes or bytes.len > request_bytes_max or
        !std.mem.eql(u8, bytes[0..4], "ZTE1")) return error.InvalidEngineRequest;
    const operation = read_u32(bytes, 4);
    if (operation < 48 or operation > 50) return error.InvalidEngineOperation;
    for ([_]usize{ 8, 16, 20, 24, 28, 32 }) |offset|
        if (read_u32(bytes, offset) != 0) return error.InvalidEngineRequest;
    const length = read_u32(bytes, 12);
    if (bytes.len != header_bytes + length) return error.InvalidEngineRequest;
    var result: Request = .{ .operation = operation, .session = read_u32(bytes, 36) };
    if (operation != 48) {
        if (length != 0) return error.InvalidEngineRequest;
        return result;
    }
    if (length == 0 or length > 128) return error.InvalidListenAddress;
    const address = std.Io.net.IpAddress.parseLiteral(bytes[header_bytes..]) catch
        return error.InvalidListenAddress;
    try @import("../net/utp/address.zig").validate_listen(address);
    result.address = address;
    return result;
}

pub const proxy_offset = 68;

pub fn encode(output: []u8, session: u32, status: listener.Snapshot) ![]const u8 {
    return encode_with_proxy(output, session, status, .{});
}

pub fn encode_with_proxy(
    output: []u8,
    session: u32,
    status: listener.Snapshot,
    association: association_state.Status,
) ![]const u8 {
    const name = if (status.failure) |failure| @errorName(failure) else "";
    if (name.len > 128 or status.dispatched > status.accepted or
        status.rejected > status.accepted - status.dispatched)
        return error.InvalidTcpListenerSnapshot;
    if (output.len < result_header_bytes + name.len) return error.OutputTooSmall;
    @memset(output[0..result_header_bytes], 0);
    @memcpy(output[0..4], "ZTLC");
    write_u32(output, 4, session);
    if (status.address) |address| {
        if (address.getPort() == 0) return error.InvalidTcpListenerSnapshot;
        write_u32(output, 8, 1);
        write_u32(output, 16, address.getPort());
        switch (address) {
            .ip4 => |value| {
                write_u32(output, 20, 4);
                @memcpy(output[24..28], &value.bytes);
            },
            .ip6 => |value| {
                if (value.interface.index != 0) return error.InvalidTcpListenerSnapshot;
                write_u32(output, 20, 6);
                @memcpy(output[24..40], &value.bytes);
            },
        }
    }
    if (status.failure != null)
        write_u32(output, 12, @backingInt(errors.from_name(name)) + 1);
    for ([_]u64{ status.accepted, status.dispatched, status.rejected }, 0..) |counter, index|
        std.mem.writeInt(u64, output[40 + index * 8 ..][0..8], counter, .little);
    write_u32(output, 64, @intCast(name.len));
    @import("dht_listener.zig").encode_association(output[proxy_offset..][0..12], association);
    @memcpy(output[result_header_bytes..][0..name.len], name);
    return output[0 .. result_header_bytes + name.len];
}

fn read_u32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

fn write_u32(bytes: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes[offset..][0..4], value, .little);
}

fn test_request(bytes: []u8, address: []const u8) []u8 {
    const length = header_bytes + address.len;
    @memset(bytes[0..length], 0);
    @memcpy(bytes[0..4], "ZTE1");
    write_u32(bytes, 4, 48);
    write_u32(bytes, 12, @intCast(address.len));
    write_u32(bytes, 36, 7);
    @memcpy(bytes[40..length], address);
    return bytes[0..length];
}

test "native ABI TCP listener: bounded owned addresses and reserved control fields" {
    var storage: [request_bytes_max]u8 = undefined;
    const bytes = test_request(&storage, "127.0.0.1:0");
    const request = try decode(bytes);
    for (0..bytes.len) |length| try std.testing.expectError(
        error.InvalidEngineRequest,
        decode(bytes[0..length]),
    );
    for ([_]usize{ 8, 16, 20, 24, 28, 32 }) |offset| {
        write_u32(bytes, offset, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(bytes));
        write_u32(bytes, offset, 0);
    }
    @memset(&storage, 0xff);
    try std.testing.expectEqual(@as(u32, 7), request.session);
    try std.testing.expectEqualSlices(u8, &.{ 127, 0, 0, 1 }, &request.address.?.ip4.bytes);
    for ([_]u32{ 49, 50 }) |operation| {
        const control = test_request(&storage, "");
        write_u32(control, 4, operation);
        try std.testing.expect((try decode(control)).address == null);
        write_u32(control, 12, 1);
        try std.testing.expectError(error.InvalidEngineRequest, decode(control));
    }
    const ipv6 = try decode(test_request(&storage, "[::1]:0"));
    try std.testing.expect(ipv6.address.? == .ip6);
    try std.testing.expectError(error.InvalidListenAddress, decode(test_request(&storage, "host:0")));
}

test "native ABI TCP listener: exact counters failure code and canonical address payload" {
    var bytes: [output_bytes_max]u8 = undefined;
    const encoded = try encode(&bytes, 7, .{
        .address = .{ .ip4 = .loopback(6881) },
        .accepted = 9007199254740993,
        .dispatched = 9007199254740992,
        .rejected = 1,
        .failure = error.SystemResources,
    });
    try std.testing.expectEqualStrings("ZTLC", encoded[0..4]);
    try std.testing.expectEqual(@as(u32, 6881), read_u32(encoded, 16));
    try std.testing.expectEqual(@as(u32, 4), read_u32(encoded, 20));
    try std.testing.expectEqualSlices(u8, &(@as([12]u8, @splat(0))), encoded[28..40]);
    try std.testing.expectEqualStrings("SystemResources", encoded[result_header_bytes..]);
    try std.testing.expectEqual(
        @backingInt(errors.Code.SystemResources) + 1,
        read_u32(encoded, 12),
    );
    try std.testing.expectEqual(@as(u64, 9007199254740993), std.mem.readInt(
        u64,
        encoded[40..48],
        .little,
    ));
    try std.testing.expectError(error.InvalidTcpListenerSnapshot, encode(&bytes, 7, .{
        .accepted = 1,
        .dispatched = 1,
        .rejected = 1,
    }));
    const stopped = try encode(&bytes, 7, .{});
    try std.testing.expectEqual(@as(usize, result_header_bytes), stopped.len);
    try std.testing.expectEqualSlices(u8, &(@as([32]u8, @splat(0))), stopped[8..40]);
}

test "native ABI TCP listener: shared uTP relay association rides in reserved words" {
    var bytes: [output_bytes_max]u8 = undefined;
    const stopped = try encode(&bytes, 7, .{});
    try std.testing.expect(std.mem.allEqual(u8, stopped[proxy_offset..result_header_bytes], 0));
    const retrying = try encode_with_proxy(&bytes, 7, .{}, .{
        .state = .retrying,
        .last_error = error.AssociationClosed,
        .retries = 5,
    });
    try std.testing.expectEqual(@as(usize, result_header_bytes), retrying.len);
    try std.testing.expectEqual(@as(u32, 2), read_u32(retrying, proxy_offset));
    try std.testing.expectEqual(
        @backingInt(errors.Code.AssociationClosed) + 1,
        read_u32(retrying, proxy_offset + 4),
    );
    try std.testing.expectEqual(@as(u32, 5), read_u32(retrying, proxy_offset + 8));
}
