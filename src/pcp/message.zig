const std = @import("std");

pub const Protocol = enum(u8) { tcp = 6, udp = 17 };
pub const Request = struct {
    client_address: [16]u8,
    nonce: [12]u8,
    protocol: Protocol,
    internal_port: u16,
    external_port: u16 = 0,
    external_address: [16]u8 = @splat(0),
    lifetime_seconds: u32 = 3600,
};
pub const Response = struct {
    result_code: u8,
    lifetime_seconds: u32,
    epoch_seconds: u32,
    external_port: u16,
    external_address: [16]u8,
};

pub fn encode(request: Request, output: *[60]u8) ![]const u8 {
    if (request.internal_port == 0 or std.mem.allEqual(u8, &request.nonce, 0))
        return error.InvalidRequest;
    output.* = @splat(0);
    output[0] = 2;
    output[1] = 1;
    std.mem.writeInt(u32, output[4..8], request.lifetime_seconds, .big);
    output[8..24].* = request.client_address;
    output[24..36].* = request.nonce;
    output[36] = @backingInt(request.protocol);
    std.mem.writeInt(u16, output[40..42], request.internal_port, .big);
    std.mem.writeInt(u16, output[42..44], request.external_port, .big);
    output[44..60].* = request.external_address;
    return output;
}

pub fn decode(bytes: []const u8, request: Request) !Response {
    if (bytes.len >= 4 and bytes.len <= 16 and bytes[0] == 0 and bytes[1] >= 128)
        return error.PcpVersionUnsupported;
    if (bytes.len < 24 or bytes.len > 1100 or bytes.len % 4 != 0)
        return error.InvalidResponse;
    if (bytes[0] != 2 or bytes[1] != 129) return error.InvalidResponse;
    const result = bytes[3];
    if (result != 0 and bytes.len == 24) return .{
        .result_code = result,
        .lifetime_seconds = std.mem.readInt(u32, bytes[4..8], .big),
        .epoch_seconds = std.mem.readInt(u32, bytes[8..12], .big),
        .external_port = 0,
        .external_address = @splat(0),
    };
    if (bytes.len < 60) return error.InvalidResponse;
    if (!std.mem.eql(u8, bytes[24..36], &request.nonce) or
        bytes[36] != @backingInt(request.protocol) or
        std.mem.readInt(u16, bytes[40..42], .big) != request.internal_port)
        return error.UncorrelatedResponse;
    try validate_options(bytes[60..]);
    const lifetime = std.mem.readInt(u32, bytes[4..8], .big);
    const port = std.mem.readInt(u16, bytes[42..44], .big);
    if (result == 0 and request.lifetime_seconds != 0 and (lifetime == 0 or port == 0))
        return error.InvalidGrant;
    if (result == 0 and request.lifetime_seconds == 0 and lifetime != 0)
        return error.InvalidDeletion;
    return .{
        .result_code = result,
        .lifetime_seconds = lifetime,
        .epoch_seconds = std.mem.readInt(u32, bytes[8..12], .big),
        .external_port = port,
        .external_address = bytes[44..60].*,
    };
}

fn validate_options(bytes: []const u8) !void {
    var offset: usize = 0;
    while (offset < bytes.len) {
        if (bytes.len - offset < 4) return error.InvalidOption;
        const length = std.mem.readInt(u16, bytes[offset + 2 ..][0..2], .big);
        const padded = (@as(usize, length) + 3) & ~@as(usize, 3);
        if (padded > bytes.len - offset - 4) return error.InvalidOption;
        if (bytes[offset] < 128) return error.UnsupportedMandatoryOption;
        offset += 4 + padded;
    }
}

test "MAP request and correlation reject forged nonce and truncation" {
    const request: Request = .{
        .client_address = @splat(0),
        .nonce = @splat(1),
        .protocol = .tcp,
        .internal_port = 6881,
    };
    var bytes: [60]u8 = undefined;
    _ = try encode(request, &bytes);
    try std.testing.expectEqual(@as(u8, 6), bytes[36]);
    bytes[1] = 129;
    bytes[42] = 0x1a;
    bytes[43] = 0xe1;
    _ = try decode(&bytes, request);
    bytes[24] ^= 1;
    try std.testing.expectError(error.UncorrelatedResponse, decode(&bytes, request));
    try std.testing.expectError(error.InvalidResponse, decode(bytes[0..23], request));
    const natpmp_reply = [_]u8{ 0, 129, 0, 1, 0, 0, 0, 9 };
    try std.testing.expectError(error.PcpVersionUnsupported, decode(&natpmp_reply, request));
}
